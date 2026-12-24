# iOS app

A Swift UI app, with access to some Rust code.

## Usage

```bash
xcodegen generate

# then launch the .xcodeproj & develop normally.

# OR
xcodebuild -project Mumbo.xcodeproj -scheme Mumbo -destination 'platform=iOS Simulator,name=iPhone Air' -derivedDataPath build -quiet build
xcrun simctl install booted ios/build/Build/Products/Debug-iphonesimulator/Mumbo.app && xcrun simctl launch booted com.citelao.mumbo.native
```