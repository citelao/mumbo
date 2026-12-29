#!/bin/sh
# Builds what the iOS app needs from Rust:
#   1. the mumbo-ffi library, compiled for iOS
#   2. the Swift code for calling it, in ios/Generated
#
# Xcode runs this on every build. Run it by hand before `xcodegen generate` in a
# fresh clone, because XcodeGen needs ios/Generated to exist.
set -eu
cd "$(dirname "$0")/.."

# Xcode sets PLATFORM_NAME; by hand, build for the Simulator.
platform="${PLATFORM_NAME:-iphonesimulator}"
case "$platform" in
  iphoneos) target=aarch64-apple-ios ;;
  iphonesimulator) target=aarch64-apple-ios-sim ;;
  *) echo "error: can't build Rust for platform '$platform'" >&2; exit 1 ;;
esac
library="target/$target/release/libmumbo_ffi.a"

# Xcode doesn't use your shell's PATH, so find cargo and cmake ourselves.
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"

# Xcode points SDKROOT at iOS, but parts of both steps are compiled for this Mac.
unset SDKROOT

echo "==> 1/2 Building mumbo-ffi for $target"
IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.0}" \
  cargo build -p mumbo-ffi --lib --release --target "$target"

# The generator is a Mac program, so its first build compiles many of the same
# dependencies again.
echo "==> 2/2 Generating Swift bindings (slow the first time)"
unset IPHONEOS_DEPLOYMENT_TARGET
cargo run -p mumbo-ffi --features bindgen --bin uniffi-bindgen -- \
  generate --library "$library" --language swift --out-dir ios/Generated

echo "==> Done: $library and ios/Generated"
