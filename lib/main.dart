name: Build macOS
on: [push, workflow_dispatch]
jobs:
  mac:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: subosito/flutter-action@v2
        with: { channel: stable }
      - run: flutter create --platforms=macos --org org.internetbooster --project-name boost_vpn .
      - name: Network access and app name
        run: |
          for f in macos/Runner/Release.entitlements macos/Runner/DebugProfile.entitlements; do
            /usr/libexec/PlistBuddy -c "Set :com.apple.security.app-sandbox false" $f
            /usr/libexec/PlistBuddy -c "Add :com.apple.security.network.client bool true" $f
          done
          sed -i '' 's/^PRODUCT_NAME = .*/PRODUCT_NAME = Boost VPN/' macos/Runner/Configs/AppInfo.xcconfig
      - run: flutter pub get
      - run: flutter build macos --release
      - name: Add Xray core
        run: |
          V=v26.11.9
          B=https://github.com/XTLS/Xray-core/releases/download/$V
          curl -fsSL -o arm.zip $B/Xray-macos-arm64-v8a.zip
          curl -fsSL -o x64.zip $B/Xray-macos-64.zip
          unzip -q arm.zip xray -d arm
          unzip -q x64.zip xray -d x64
          APP="build/macos/Build/Products/Release/Boost VPN.app"
          lipo -create arm/xray x64/xray -output "$APP/Contents/Resources/xray"
          chmod +x "$APP/Contents/Resources/xray"
          unzip -q -o arm.zip geoip.dat geosite.dat -d "$APP/Contents/Resources"
          codesign --force --deep --sign - "$APP"
      - run: ditto -c -k --keepParent "build/macos/Build/Products/Release/Boost VPN.app" boost-vpn-mac.zip
      - uses: actions/upload-artifact@v4
        with:
          name: boost-vpn-mac
          path: boost-vpn-mac.zip
