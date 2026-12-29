# iOS app

A Swift UI app, with access to some Rust code.

## Usage

### Initial setup

Initial setup:

```bash
npm run ios:generate # from root
# ./build-rust.sh
# xcodegen generate

brew install xcode-build-server # optional: Swift autocomplete in VS Code
```

### Developer loop

Then launch the .xcodeproj & develop normally. You can also build:

```bash
# Build from Xcode *or*:
xcodebuild -project Mumbo.xcodeproj -scheme Mumbo -destination 'platform=iOS Simulator,name=iPhone Air' -derivedDataPath build -quiet build
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/Mumbo.app && xcrun simctl launch booted com.citelao.mumbo
```

### After changing Rust

Building in Xcode automatically rebuilds any Rust code that has changed.

You can also verify Rust:

```bash
npm run ios:check # from root, or:
cargo check -p mumbo-ffi
```

### Taking screenshots

```bash
npm run ios:screenshots # from root; saves to ios/screenshots
npm run ios:screenshots -- --device "iPhone Air"
```

You get each one in light mode, dark mode, and light mode inside a phone frame.

They show made-up people and servers, from `Screenshot.swift`.

### After changing `project.yml`

```bash
xcodegen generate
```