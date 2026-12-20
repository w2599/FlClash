#!/bin/bash
set -euo pipefail

die() { printf '%s\n' "$*" >&2; exit 1; }

[[ $(uname -s) == Darwin ]] || die '请在 macOS 上打包。'
if [[ $(uname -m) != arm64 ]]; then
  [[ $(sysctl -n hw.optional.arm64 2>/dev/null) == 1 ]] || die '需要 Apple Silicon Mac。'
  exec /usr/bin/arch -arm64 /bin/bash "$0" "$@"
fi
cd "$(dirname "$0")"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.cargo/bin"
xcode_major=$(xcodebuild -version | awk -F '[ .]' '/^Xcode / {print $2}') || die '请先安装并选中完整版 Xcode。'
[[ $xcode_major =~ ^[0-9]+$ ]] || die '无法识别 Xcode 版本。'
for tool in git python3 cmake node npm; do
  command -v "$tool" >/dev/null || die "缺少构建工具 $tool"
done
git -c 'url.https://github.com/.insteadOf=git@github.com:' submodule update --init --recursive

ci_value() {
  awk -v key="$1:" '$1 == key {print $2; found=1; exit} END {if (!found) exit 1}' \
    .github/workflows/build.yaml | tr -d "'\""
}

flutter_version=$(ci_value FLUTTER_VERSION)
go_version=$(ci_value GO_VERSION)
ca_bundle=$(ci_value CA_BUNDLE)
ca_hash=$(ci_value CA_BUNDLE_SHA256)
ca_path=concord/assets/ca-certificates.crt
cache="$HOME/Library/Caches/FlClashBuild"
mkdir -p "$cache" dist
work=$(mktemp -d "$cache/run.XXXXXXXX")
icon_group=
cleanup() {
  if [[ -n "$icon_group" ]]; then
    rm -rf -- "$icon_group"
  fi
  if [[ -f "$work/original.crt" ]] && cmp -s "$cache/$ca_bundle" "$ca_path"; then
    cp -p "$work/original.crt" "$ca_path"
  fi
  if [[ -f "$work/env.json" ]]; then
    cp -p "$work/env.json" env.json
  elif [[ -f "$work/no-env" ]]; then
    rm -f env.json
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

download_verified() {
  local url=$1 dest=$2 sha=$3
  curl -fL --retry 3 --connect-timeout 20 -o "$dest" "$url"
  printf '%s  %s\n' "$sha" "$dest" | shasum -a 256 -c -
}

export FLUTTER_SUPPRESS_ANALYTICS=true DART_SUPPRESS_ANALYTICS=true
export PUB_CACHE="${PUB_CACHE:-$cache/pub-cache}"
export NPM_CONFIG_PREFIX="$cache/npm" NPM_CONFIG_CACHE="$cache/npm-cache"
export PATH="$cache/npm/bin:$PATH"
flutter_dir="$cache/flutter-$flutter_version"
if [[ ! -x "$flutter_dir/bin/flutter" ]] && [[ $(flutter --version 2>/dev/null || true) != "Flutter $flutter_version "* ]]; then
  archive="stable/macos/flutter_macos_arm64_${flutter_version}-stable.zip"
  base=https://storage.googleapis.com/flutter_infra_release/releases
  sha=$(curl -fsSL --retry 3 "$base/releases_macos.json" | python3 -c '
import json, sys
print(next(r["sha256"] for r in json.load(sys.stdin)["releases"] if r["archive"] == sys.argv[1]))
' "$archive")
  download_verified "$base/$archive" "$work/flutter.zip" "$sha"
  unzip -q "$work/flutter.zip" -d "$work"
  mv "$work/flutter" "$flutter_dir"
fi
if [[ -x "$flutter_dir/bin/flutter" ]]; then
  export PATH="$flutter_dir/bin:$PATH"
fi

go_dir="$cache/go-$go_version"
if [[ $(GOTOOLCHAIN=local go version 2>/dev/null || true) != "go version go$go_version darwin/arm64" ]]; then
  if [[ ! -x "$go_dir/bin/go" ]]; then
    archive="go$go_version.darwin-arm64.tar.gz"
    sha=$(curl -fsSL --retry 3 'https://go.dev/dl/?mode=json&include=all' | python3 -c '
import json, sys
print(next(f["sha256"] for r in json.load(sys.stdin) for f in r["files"] if f["filename"] == sys.argv[1]))
' "$archive")
    download_verified "https://go.dev/dl/$archive" "$work/go.tar.gz" "$sha"
    tar -xzf "$work/go.tar.gz" -C "$work"
    mv "$work/go" "$go_dir"
  fi
  export PATH="$go_dir/bin:$PATH"
  export GOPATH="$cache/gopath" GOCACHE="$cache/go-cache"
fi

if ! command -v rustup >/dev/null; then
  export CARGO_HOME="$cache/cargo" RUSTUP_HOME="$cache/rustup"
  export PATH="$CARGO_HOME/bin:$PATH"
  if [[ ! -x "$CARGO_HOME/bin/rustup" ]]; then
    url=https://static.rust-lang.org/rustup/dist/aarch64-apple-darwin/rustup-init
    sha=$(curl -fsSL --retry 3 "$url.sha256" | awk '{print $1}')
    download_verified "$url" "$work/rustup-init" "$sha"
    chmod +x "$work/rustup-init"
    channel=$(awk -F'"' '/^channel =/ {print $2}' concord/rust-toolchain.toml)
    "$work/rustup-init" -y --no-modify-path --profile minimal --default-toolchain "$channel"
  fi
fi
(cd concord && cargo --version)
(cd plugins/native/rust && cargo --version)

if ! printf '%s  %s\n' "$ca_hash" "$cache/$ca_bundle" | shasum -a 256 -c - >/dev/null 2>&1; then
  download_verified "https://curl.se/ca/$ca_bundle" "$work/$ca_bundle" "$ca_hash"
  mv "$work/$ca_bundle" "$cache/$ca_bundle"
fi
cp -p "$ca_path" "$work/original.crt"
cp "$cache/$ca_bundle" "$ca_path"
if [[ -f env.json ]]; then cp -p env.json "$work/env.json"; else touch "$work/no-env"; fi

flutter pub get
if (( xcode_major < 26 )); then
  icon_group=$(mktemp -d macos/Runner/Assets.xcassets/LegacyIconsXXXXXXXX)
  xcrun swift tool/macos_app_icon.swift "$icon_group"
fi
printf '正在构建 macOS arm64，可在 .dart_tool/setup_build_cache/hook.log 查看内核编译进度。\n'
dart tool/package.dart macos --arch arm64 --out "$work/dist"
app=build/macos/Build/Products/Release/FlClash.app
codesign --verify --strict --deep "$app"
icon=$(plutil -extract CFBundleIconFile raw -o - "$app/Contents/Info.plist") || die '安装包缺少应用图标声明。'
iconutil -c iconset "$app/Contents/Resources/${icon%.icns}.icns" -o "$work/verify.iconset" || die '应用图标缺失或无法解码。'
(cd "$work/dist" && shasum -a 256 -c FlClash-*-SHA256SUMS)
dmg=("$work/dist/"*-macos-arm64.dmg)
hdiutil verify -quiet "${dmg[0]}"
mv "${dmg[0]}" "$work/dist/"*-SHA256SUMS "$work/dist/manifest.json" dist/
dmg_path="$PWD/dist/${dmg[0]##*/}"
printf '安装包已生成 %s\n' "$dmg_path"
open "$dmg_path" || printf '自动打开失败，请手动打开 %s\n' "$dmg_path" >&2
