use super::super::emit;
use super::hotkeys::MenuHotkeys;
use crate::api::tray::{TrayItem, TrayItemKind, TraySignalKind};
use block2::RcBlock;
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, Bool, ProtocolObject};
use objc2::{
    available, define_class, msg_send, sel, DefinedClass, MainThreadMarker, MainThreadOnly, Message,
};
use objc2_app_kit::{
    NSAccessibility, NSAccessibilityMenuItemRole, NSAutoresizingMaskOptions, NSBezierPath, NSColor,
    NSCompositingOperation, NSControlStateValueOff, NSControlStateValueOn, NSEvent, NSFont,
    NSFontAttributeName, NSFontWeight, NSFontWeightMedium, NSFontWeightRegular,
    NSFontWeightSemibold, NSForegroundColorAttributeName, NSImage, NSImageSymbolConfiguration,
    NSLineBreakMode, NSLineCapStyle, NSMenu, NSMenuDelegate, NSMenuItem, NSMutableParagraphStyle,
    NSParagraphStyleAttributeName, NSRectFillUsingOperation, NSResponder, NSStringDrawing,
    NSStringDrawingOptions, NSStringNSExtendedStringDrawing, NSView,
};
use objc2_foundation::{
    NSAttributedStringKey, NSDictionary, NSObject, NSObjectProtocol, NSPoint, NSRect, NSSize,
    NSString,
};
use std::cell::{Cell, RefCell};

const DETAIL_GAP: f64 = 20.0;
const COLUMN_GAP: f64 = 12.0;
const ARROW_GAP: f64 = 6.0;
const CHECK_GAP: f64 = 3.0;

pub(in super::super) struct MenuIvars {
    rows: RefCell<Vec<TrayItem>>,
    open: Cell<bool>,
    is_root: bool,
    hotkeys: Cell<Option<MenuHotkeys>>,
}

define_class!(
    #[unsafe(super(NSMenu, NSObject))]
    #[thread_kind = MainThreadOnly]
    #[name = "FlClashTrayMenu"]
    #[ivars = MenuIvars]
    pub(in super::super) struct TrayMenu;

    unsafe impl NSObjectProtocol for TrayMenu {}

    unsafe impl NSMenuDelegate for TrayMenu {
        #[unsafe(method(menuWillOpen:))]
        fn menu_will_open(&self, _menu: &NSMenu) {
            if self.ivars().is_root {
                self.ivars().hotkeys.set(MenuHotkeys::start(self.mtm()));
            }
        }

        // Measuring every hidden submenu on each delay result costs ~20x.
        #[unsafe(method(menuNeedsUpdate:))]
        fn menu_needs_update(&self, _menu: &NSMenu) {
            if !self.ivars().open.replace(true) {
                self.render_rows();
            }
        }

        // AppKit does not redraw an item's view when its highlight changes.
        #[unsafe(method(menu:willHighlightItem:))]
        fn will_highlight_item(&self, menu: &NSMenu, item: Option<&NSMenuItem>) {
            let previous = menu.highlightedItem();
            for item in previous.as_deref().into_iter().chain(item) {
                if let Some(view) = item.view() {
                    view.setNeedsDisplay(true);
                }
            }
        }

        #[unsafe(method(menuDidClose:))]
        fn menu_did_close(&self, _menu: &NSMenu) {
            self.ivars().open.set(false);
            if self.ivars().is_root {
                self.ivars().hotkeys.set(None);
                super::close_menu();
            }
        }
    }

    impl TrayMenu {
        #[unsafe(method(selectItem:))]
        fn select_item(&self, sender: &NSMenuItem) {
            if sender.isEnabled() {
                emit(TraySignalKind::ItemSelected, sender.tag() as u32);
            }
        }
    }
);

impl TrayMenu {
    pub fn new(mtm: MainThreadMarker, mut items: Vec<TrayItem>, is_root: bool) -> Retained<Self> {
        let this = Self::alloc(mtm).set_ivars(MenuIvars {
            rows: RefCell::new(Vec::new()),
            open: Cell::new(false),
            is_root,
            hotkeys: Cell::new(None),
        });
        let menu: Retained<Self> =
            unsafe { msg_send![super(this), initWithTitle: &*NSString::from_str("")] };
        menu.setAutoenablesItems(false);
        menu.setDelegate(Some(ProtocolObject::from_ref(&*menu)));
        for entry in &mut items {
            menu.addItem(&menu.make_item(mtm, entry));
        }
        *menu.ivars().rows.borrow_mut() = items;
        menu
    }

    pub fn refresh(&self, items: &[TrayItem]) -> bool {
        let Ok(mut rows) = self.ivars().rows.try_borrow_mut() else {
            return false;
        };
        if !same_targets(&rows, items) {
            return false;
        }
        let mut changed = false;
        for (index, (row, next)) in rows.iter_mut().zip(items).enumerate() {
            if row.kind == TrayItemKind::Submenu {
                let submenu = self
                    .itemAtIndex(index as isize)
                    .and_then(|item| item.submenu());
                let Some(submenu) = submenu
                    .as_deref()
                    .and_then(|menu| menu.downcast_ref::<Self>())
                else {
                    return false;
                };
                if !submenu.refresh(&next.items) {
                    return false;
                }
            }
            if row.enabled != next.enabled {
                row.enabled = next.enabled;
                if let Some(item) = self.itemAtIndex(index as isize) {
                    item.setEnabled(next.enabled);
                }
                changed = true;
            }
            if row.checked != next.checked
                || row.detail != next.detail
                || row.progress != next.progress
            {
                row.checked = next.checked;
                row.progress = next.progress;
                row.detail.clone_from(&next.detail);
                changed = true;
            }
        }
        drop(rows);
        if changed && self.ivars().open.get() {
            self.render_rows();
        }
        true
    }

    fn render_rows(&self) {
        let mut rows: Vec<_> = self
            .ivars()
            .rows
            .borrow()
            .iter()
            .map(ItemContent::of)
            .collect();
        STYLE.with(|style| {
            layout_details(&mut rows, |text| text_width(text, &style.detail_font));
        });
        for (item, content) in self.itemArray().iter().zip(rows) {
            let Some(content) = content else { continue };
            if let Some(view) = item
                .view()
                .and_then(|view| view.downcast::<ItemView>().ok())
            {
                view.update(content);
            } else {
                item.setView(Some(&ItemView::new(self.mtm(), content)));
            }
        }
    }

    fn make_item(&self, mtm: MainThreadMarker, entry: &mut TrayItem) -> Retained<NSMenuItem> {
        if entry.kind == TrayItemKind::Separator {
            return NSMenuItem::separatorItem(mtm);
        }
        let item = NSMenuItem::new(mtm);
        item.setTitle(&NSString::from_str(&entry.label));
        item.setTag(entry.id as isize);
        item.setEnabled(entry.enabled);
        let checked = entry.kind == TrayItemKind::Checkbox && entry.checked;
        item.setState(if checked {
            NSControlStateValueOn
        } else {
            NSControlStateValueOff
        });
        if entry.kind == TrayItemKind::Submenu {
            item.setSubmenu(Some(&TrayMenu::new(
                mtm,
                std::mem::take(&mut entry.items),
                false,
            )));
        } else {
            unsafe {
                item.setTarget(Some(self));
                item.setAction(Some(sel!(selectItem:)));
            }
        }
        item
    }
}

// The Dart callback table is replaced on every show. A reused tag must still
// point at the same command or proxy while AppKit tracks the menu.
fn same_targets(rows: &[TrayItem], items: &[TrayItem]) -> bool {
    rows.len() == items.len()
        && rows
            .iter()
            .zip(items)
            .all(|(a, b)| a.id == b.id && a.kind == b.kind && a.label == b.label)
}

#[derive(PartialEq)]
pub(super) struct ItemContent {
    label: String,
    selection: Option<String>,
    detail: Option<String>,
    progress: Option<u8>,
    detail_width: f64,
    columns_width: f64,
    checked: bool,
    enabled: bool,
    has_submenu: bool,
    keep_open: bool,
}

impl ItemContent {
    fn of(entry: &TrayItem) -> Option<Self> {
        if entry.kind == TrayItemKind::Separator {
            return None;
        }
        let has_submenu = entry.kind == TrayItemKind::Submenu;
        let text = entry.detail.as_deref().unwrap_or_default();
        let (selection, detail) = match text.rsplit_once('\t') {
            Some((name, value)) if has_submenu => (Some(name.to_owned()), value),
            _ => (None, text),
        };
        Some(Self {
            label: entry.label.clone(),
            selection,
            detail: (!detail.is_empty()).then(|| detail.to_owned()),
            progress: entry.progress,
            detail_width: 0.0,
            columns_width: 0.0,
            checked: entry.kind == TrayItemKind::Checkbox && entry.checked,
            enabled: entry.enabled,
            has_submenu,
            keep_open: entry.kind == TrayItemKind::KeepOpenAction,
        })
    }

    fn accessibility_label(&self) -> String {
        let mut label = self.label.clone();
        for part in self.selection.iter().chain(&self.detail) {
            label.push_str(", ");
            label.push_str(part);
        }
        if let Some(percent) = self.progress {
            label.push_str(&format!(", {percent}%"));
        }
        label
    }
}

fn layout_details(rows: &mut [Option<ItemContent>], measure: impl Fn(&str) -> f64) {
    let mut name_width: f64 = 0.0;
    let mut value_width: f64 = 0.0;
    for row in rows.iter_mut().flatten() {
        row.detail_width = row.detail.as_deref().map_or(0.0, &measure);
        if let Some(name) = &row.selection {
            name_width = name_width.max(measure(name));
            value_width = value_width.max(row.detail_width);
        }
    }
    if name_width > 0.0 {
        value_width = value_width.max(measure("000"));
    }
    for row in rows.iter_mut().flatten() {
        row.columns_width = if row.selection.is_some() {
            name_width + COLUMN_GAP + value_width
        } else {
            row.detail_width
        };
    }
}

/// The metrics copy the native menu so these rows line up with the separators
/// the menu still draws.
struct Style {
    height: f64,
    state_x: f64,
    title_x: f64,
    trailing: f64,
    highlight_inset: f64,
    highlight_radius: f64,
    font: Retained<NSFont>,
    detail_font: Retained<NSFont>,
    checkmark: Retained<NSImage>,
    arrow: Retained<NSImage>,
}

impl Style {
    fn current() -> Self {
        let modern = available!(macos = 26);
        let font = NSFont::menuFontOfSize(if modern { 13.0 } else { 0.0 });
        let size = font.pointSize();
        let detail_font =
            NSFont::monospacedDigitSystemFontOfSize_weight(size, unsafe { NSFontWeightRegular });
        let checkmark = symbol("checkmark", size, unsafe { NSFontWeightMedium });
        let arrow = symbol("chevron.right", size, unsafe { NSFontWeightSemibold });
        let (height, state_x, title_x, trailing, highlight_radius) = if modern {
            (24.0, 12.0, 30.0, 23.0, 8.0)
        } else {
            (22.0, 9.0, 21.0, 14.0, 4.0)
        };
        Self {
            height,
            state_x,
            title_x,
            trailing,
            highlight_inset: 5.0,
            highlight_radius,
            font,
            detail_font,
            checkmark,
            arrow,
        }
    }
}

thread_local! {
    static STYLE: Style = Style::current();
}

fn symbol(name: &str, size: f64, weight: NSFontWeight) -> Retained<NSImage> {
    let configuration = NSImageSymbolConfiguration::configurationWithPointSize_weight(size, weight);
    NSImage::imageWithSystemSymbolName_accessibilityDescription(&NSString::from_str(name), None)
        .and_then(|image| image.imageWithSymbolConfiguration(&configuration))
        .unwrap_or_default()
}

// A native item leaves a fixed gap before its submenu arrow, so rows are drawn
// here to keep a detail next to the arrow.
define_class!(
    #[unsafe(super(NSView, NSResponder, NSObject))]
    #[thread_kind = MainThreadOnly]
    #[name = "FlClashTrayMenuItemView"]
    #[ivars = RefCell<ItemContent>]
    struct ItemView;

    impl ItemView {
        #[unsafe(method(isFlipped))]
        fn is_flipped(&self) -> bool {
            true
        }

        #[unsafe(method(drawRect:))]
        fn draw_rect(&self, _dirty: NSRect) {
            STYLE.with(|style| self.draw(style));
        }

        #[unsafe(method(acceptsFirstMouse:))]
        fn accepts_first_mouse(&self, _event: Option<&NSEvent>) -> bool {
            true
        }

        // Makes the menu window key, as ClashX.Meta and HeliPort do for their menu rows.
        #[unsafe(method(viewDidMoveToWindow))]
        fn view_did_move_to_window(&self) {
            if let Some(window) = self.window().filter(|window| !window.isKeyWindow()) {
                window.becomeKeyWindow();
            }
        }

        #[unsafe(method(mouseUp:))]
        fn mouse_up(&self, _event: &NSEvent) {
            let content = self.ivars().borrow();
            if !content.enabled || content.has_submenu {
                return;
            }
            let keep_open = content.keep_open;
            drop(content);
            let Some(item) = self.enclosingMenuItem() else {
                return;
            };
            if !keep_open {
                let mut root = unsafe { item.menu() };
                while let Some(parent) = root.as_ref().and_then(|menu| unsafe { menu.supermenu() }) {
                    root = Some(parent);
                }
                if let Some(root) = root {
                    root.cancelTracking();
                }
            }
            emit(TraySignalKind::ItemSelected, item.tag() as u32);
        }
    }
);

impl ItemView {
    fn new(mtm: MainThreadMarker, content: ItemContent) -> Retained<Self> {
        let (width, height) = STYLE.with(|style| {
            let mut width =
                style.title_x + text_width(&content.label, &style.font) + style.trailing;
            if content.columns_width > 0.0 {
                width += DETAIL_GAP + content.columns_width;
            }
            if content.has_submenu {
                width += ARROW_GAP + style.arrow.size().width;
            }
            (width.ceil(), style.height)
        });
        let label = content.accessibility_label();
        let enabled = content.enabled;
        let this = Self::alloc(mtm).set_ivars(RefCell::new(content));
        let frame = NSRect::new(NSPoint::ZERO, NSSize::new(width, height));
        let view: Retained<Self> = unsafe { msg_send![super(this), initWithFrame: frame] };
        view.setAutoresizingMask(NSAutoresizingMaskOptions::ViewWidthSizable);
        unsafe {
            view.setAccessibilityElement(true);
            view.setAccessibilityRole(Some(NSAccessibilityMenuItemRole));
            view.setAccessibilityLabel(Some(&NSString::from_str(&label)));
        }
        view.setAccessibilityEnabled(enabled);
        view
    }

    fn update(&self, content: ItemContent) {
        if *self.ivars().borrow() == content {
            return;
        }
        let label = content.accessibility_label();
        self.setAccessibilityEnabled(content.enabled);
        if self.ivars().borrow().checked != content.checked {
            if let Some(item) = self.enclosingMenuItem() {
                item.setState(if content.checked {
                    NSControlStateValueOn
                } else {
                    NSControlStateValueOff
                });
            }
        }
        self.ivars().replace(content);
        self.setAccessibilityLabel(Some(&NSString::from_str(&label)));
        self.setNeedsDisplay(true);
    }

    fn draw(&self, style: &Style) {
        let content = self.ivars().borrow();
        let bounds = self.bounds();
        let highlighted = content.enabled
            && self
                .enclosingMenuItem()
                .is_some_and(|item| item.isHighlighted());
        if highlighted {
            NSColor::controlAccentColor().setFill();
            let inset = NSRect::new(
                NSPoint::new(bounds.origin.x + style.highlight_inset, bounds.origin.y),
                NSSize::new(
                    bounds.size.width - 2.0 * style.highlight_inset,
                    bounds.size.height,
                ),
            );
            NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(
                inset,
                style.highlight_radius,
                style.highlight_radius,
            )
            .fill();
        }

        let primary = if highlighted {
            NSColor::selectedMenuItemTextColor()
        } else if content.enabled {
            NSColor::labelColor()
        } else {
            NSColor::tertiaryLabelColor()
        };
        if let Some(progress) = content.progress {
            let center = NSPoint::new(style.title_x - CHECK_GAP - 6.0, bounds.size.height / 2.0);
            draw_progress(progress, center, highlighted);
        } else if content.checked {
            draw_symbol(
                &style.checkmark,
                style.state_x,
                &primary,
                style.title_x - style.state_x - CHECK_GAP,
                bounds,
            );
        }

        let mut trailing_x = bounds.size.width - style.trailing;
        if content.has_submenu {
            let arrow_width = style.arrow.size().width;
            draw_symbol(
                &style.arrow,
                trailing_x - arrow_width,
                &primary,
                f64::INFINITY,
                bounds,
            );
            trailing_x -= arrow_width + ARROW_GAP;
        }

        if content.columns_width > 0.0 {
            let color = if highlighted {
                NSColor::selectedMenuItemTextColor()
            } else if content.enabled {
                NSColor::secondaryLabelColor()
            } else {
                NSColor::tertiaryLabelColor()
            };
            let start = trailing_x - content.columns_width;
            if let Some(name) = &content.selection {
                draw_text(
                    name,
                    start,
                    content.columns_width - content.detail_width,
                    &color,
                    &style.detail_font,
                    bounds,
                );
            }
            if let Some(detail) = &content.detail {
                draw_text(
                    detail,
                    trailing_x - content.detail_width,
                    content.detail_width,
                    &color,
                    &style.detail_font,
                    bounds,
                );
            }
            trailing_x = start - DETAIL_GAP;
        }

        draw_text(
            &content.label,
            style.title_x,
            trailing_x - style.title_x,
            &primary,
            &style.font,
            bounds,
        );
    }
}

fn attributes(
    font: &NSFont,
    color: &NSColor,
    paragraph: Option<&NSMutableParagraphStyle>,
) -> Retained<NSDictionary<NSAttributedStringKey, AnyObject>> {
    let mut keys: Vec<&NSAttributedStringKey> =
        unsafe { vec![NSFontAttributeName, NSForegroundColorAttributeName] };
    let mut values: Vec<&AnyObject> = vec![font, color];
    if let Some(paragraph) = paragraph {
        keys.push(unsafe { NSParagraphStyleAttributeName });
        values.push(paragraph);
    }
    NSDictionary::from_slices(&keys, &values)
}

fn text_width(text: &str, font: &NSFont) -> f64 {
    let attributes = attributes(font, &NSColor::labelColor(), None);
    let size = unsafe { NSString::from_str(text).sizeWithAttributes(Some(&attributes)) };
    size.width.ceil()
}

fn draw_progress(percent: u8, center: NSPoint, highlighted: bool) {
    let arc = |end: f64| {
        let path = NSBezierPath::bezierPath();
        path.setLineWidth(1.75);
        path.setLineCapStyle(NSLineCapStyle::Round);
        path.appendBezierPathWithArcWithCenter_radius_startAngle_endAngle(center, 5.0, -90.0, end);
        path.stroke();
    };
    NSColor::tertiaryLabelColor().setStroke();
    arc(270.0);
    if percent > 0 {
        if highlighted {
            NSColor::selectedMenuItemTextColor().setStroke();
        } else {
            NSColor::controlAccentColor().setStroke();
        }
        arc(-90.0 + 3.6 * f64::from(percent));
    }
}

fn draw_text(text: &str, x: f64, width: f64, color: &NSColor, font: &NSFont, bounds: NSRect) {
    let paragraph = NSMutableParagraphStyle::new();
    paragraph.setLineBreakMode(NSLineBreakMode::ByTruncatingTail);
    let height = (font.ascender() - font.descender()).ceil();
    let rect = NSRect::new(
        NSPoint::new(x, (bounds.size.height - height) / 2.0),
        NSSize::new(width.max(0.0), height),
    );
    let attributes = attributes(font, color, Some(&paragraph));
    unsafe {
        NSString::from_str(text).drawWithRect_options_attributes_context(
            rect,
            NSStringDrawingOptions::UsesLineFragmentOrigin
                | NSStringDrawingOptions::TruncatesLastVisibleLine,
            Some(&attributes),
            None,
        );
    }
}

// Before macOS 26 the title starts closer to the state column than a
// checkmark at the menu font's size is wide, so the mark shrinks to fit.
fn draw_symbol(image: &NSImage, x: f64, color: &NSColor, max_width: f64, bounds: NSRect) {
    let natural = image.size();
    let scale = (max_width / natural.width).min(1.0);
    let size = NSSize::new(natural.width * scale, natural.height * scale);
    let rect = NSRect::new(
        NSPoint::new(x, ((bounds.size.height - size.height) / 2.0).round()),
        size,
    );
    let image = image.retain();
    let color = color.retain();
    let tint = RcBlock::new(move |area: NSRect| -> Bool {
        image.drawInRect(area);
        color.setFill();
        NSRectFillUsingOperation(area, NSCompositingOperation::SourceAtop);
        Bool::YES
    });
    let tinted = NSImage::imageWithSize_flipped_drawingHandler(size, false, &tint);
    unsafe {
        tinted.drawInRect_fromRect_operation_fraction_respectFlipped_hints(
            rect,
            NSRect::ZERO,
            NSCompositingOperation::SourceOver,
            1.0,
            true,
            None,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(kind: TrayItemKind, detail: &str) -> TrayItem {
        TrayItem {
            id: 1,
            kind,
            label: "Group".into(),
            detail: Some(detail.into()),
            progress: None,
            enabled: true,
            checked: false,
            items: vec![],
        }
    }

    fn row(kind: TrayItemKind, detail: &str) -> Option<ItemContent> {
        ItemContent::of(&entry(kind, detail))
    }

    #[test]
    fn only_the_keep_open_action_skips_dismissal() {
        assert!(row(TrayItemKind::KeepOpenAction, "").unwrap().keep_open);
        assert!(!row(TrayItemKind::Action, "").unwrap().keep_open);
        assert!(!row(TrayItemKind::Checkbox, "").unwrap().keep_open);
    }

    #[test]
    fn progress_disables_the_same_action_without_replacing_the_menu() {
        let ready = [entry(TrayItemKind::KeepOpenAction, "⌃⇧D")];
        let mut busy = ready.clone();
        busy[0].enabled = false;
        busy[0].progress = Some(50);
        assert!(same_targets(&ready, &busy));
        let row = ItemContent::of(&busy[0]).unwrap();
        assert!(!row.enabled);
        assert_eq!(row.accessibility_label(), "Group, ⌃⇧D, 50%");
        busy[0].enabled = true;
        busy[0].progress = Some(100);
        assert!(same_targets(&busy, &ready));
        assert!(ItemContent::of(&busy[0]).unwrap().enabled);
    }

    #[test]
    fn delay_and_selection_changes_keep_the_same_click_targets() {
        let previous = [entry(TrayItemKind::Checkbox, "147")];
        let mut next = [entry(TrayItemKind::Checkbox, "74")];
        next[0].checked = true;
        assert!(same_targets(&previous, &next));
        next[0].label = "Different proxy".to_owned();
        assert!(!same_targets(&previous, &next));
        assert!(!same_targets(&previous, &[]));
        assert!(!same_targets(
            &[entry(TrayItemKind::Action, "")],
            &[entry(TrayItemKind::KeepOpenAction, "")]
        ));
    }

    #[test]
    fn submenu_columns_share_widths_even_when_the_widest_values_are_on_different_rows() {
        let mut rows = [
            row(TrayItemKind::Submenu, "Echo\t147"),
            row(TrayItemKind::Submenu, "DIRECT\t74"),
            row(TrayItemKind::Submenu, "Tokyo\t"),
            None,
            row(TrayItemKind::Action, "Ctrl+Shift+D"),
        ];
        layout_details(&mut rows, |text| text.len() as f64);
        let [Some(echo), Some(direct), Some(tokyo), None, Some(shortcut)] = rows else {
            panic!("expected three groups, a separator and an action");
        };
        assert_eq!(echo.columns_width, 6.0 + COLUMN_GAP + 3.0);
        assert_eq!(direct.columns_width, echo.columns_width);
        assert_eq!(tokyo.columns_width, echo.columns_width);
        assert_eq!(echo.detail_width, 3.0);
        assert_eq!(direct.detail_width, 2.0);
        assert_eq!(tokyo.detail_width, 0.0);
        assert_eq!(shortcut.columns_width, 12.0);
        assert_eq!(echo.accessibility_label(), "Group, Echo, 147");
        assert_eq!(tokyo.accessibility_label(), "Group, Tokyo");
    }

    #[test]
    fn unmeasured_groups_reserve_space_for_the_first_results() {
        let mut rows = [
            row(TrayItemKind::Submenu, "AI\t"),
            row(TrayItemKind::Submenu, "hy2_oc\t"),
        ];
        layout_details(&mut rows, |text| text.len() as f64);
        for row in rows.into_iter().flatten() {
            assert_eq!(row.columns_width, 6.0 + COLUMN_GAP + 3.0);
        }
    }
}
