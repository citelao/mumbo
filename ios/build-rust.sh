#!/bin/sh
# Builds the Rust library and its Swift bindings. Run by Xcode on every build,
# and by hand once before `xcodegen generate`, which needs the bindings to exist.
set -eu
cd "$(dirname "$0")/.."
# Xcode doesn't use your shell's PATH.
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"

case "${PLATFORM_NAME:-iphonesimulator}" in
  iphoneos) target=aarch64-apple-ios ;;
  iphonesimulator) target=aarch64-apple-ios-sim ;;
esac
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.0}"

# Xcode points SDKROOT at iOS, which breaks the build scripts that run on the Mac.
unset SDKROOT
cargo build -p mumbo-ffi --lib --release --target "$target"
env -u IPHONEOS_DEPLOYMENT_TARGET cargo run -q -p mumbo-ffi --features bindgen --bin uniffi-bindgen -- \
  generate --library "target/$target/release/libmumbo_ffi.a" --language swift --out-dir ios/Generated
