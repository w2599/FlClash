use objc2::MainThreadMarker;
use objc2_app_kit::NSEventTrackingRunLoopMode;
use objc2_core_foundation::{CFRetained, CFRunLoop, CFRunLoopActivity, CFRunLoopObserver};
use std::ffi::c_void;
use std::ptr::null_mut;

#[repr(C, packed(2))]
struct EventTypeSpec {
    class: u32,
    kind: u32,
}

const EVENT_CLASS_KEYBOARD: u32 = u32::from_be_bytes(*b"keyb");
const HOTKEY_PRESSED: u32 = 5;
const HOTKEY_RELEASED: u32 = 6;
const HOTKEY_EVENTS: [EventTypeSpec; 2] = [
    EventTypeSpec {
        class: EVENT_CLASS_KEYBOARD,
        kind: HOTKEY_PRESSED,
    },
    EventTypeSpec {
        class: EVENT_CLASS_KEYBOARD,
        kind: HOTKEY_RELEASED,
    },
];

#[link(name = "Carbon", kind = "framework")]
unsafe extern "C" {
    fn ReceiveNextEvent(
        count: usize,
        types: *const EventTypeSpec,
        timeout: f64,
        pull_event: u8,
        event: *mut *mut c_void,
    ) -> i32;
    fn GetEventDispatcherTarget() -> *mut c_void;
    fn SendEventToEventTarget(event: *mut c_void, target: *mut c_void) -> i32;
    fn ReleaseEvent(event: *mut c_void);
}

// AppKit defers Carbon hotkeys until tracking ends. Send only registered
// hotkey presses and releases through the usual dispatcher before it sleeps.
pub(super) struct MenuHotkeys(CFRetained<CFRunLoopObserver>);

impl MenuHotkeys {
    pub(super) fn start(_mtm: MainThreadMarker) -> Option<Self> {
        let run_loop = CFRunLoop::main()?;
        let observer = unsafe {
            CFRunLoopObserver::new(
                None,
                CFRunLoopActivity::BeforeWaiting.bits(),
                true,
                0,
                Some(dispatch_hotkeys),
                null_mut(),
            )?
        };
        run_loop.add_observer(
            Some(&observer),
            Some(unsafe { NSEventTrackingRunLoopMode }.as_ref()),
        );
        Some(Self(observer))
    }
}

impl Drop for MenuHotkeys {
    fn drop(&mut self) {
        self.0.invalidate();
    }
}

extern "C-unwind" fn dispatch_hotkeys(
    _: *mut CFRunLoopObserver,
    _: CFRunLoopActivity,
    _: *mut c_void,
) {
    let mut event = null_mut();
    // Pulling removes the event from AppKit's queue and transfers its ownership.
    unsafe {
        while ReceiveNextEvent(
            HOTKEY_EVENTS.len(),
            HOTKEY_EVENTS.as_ptr(),
            0.0,
            1,
            &mut event,
        ) == 0
        {
            SendEventToEventTarget(event, GetEventDispatcherTarget());
            ReleaseEvent(event);
        }
    }
}
