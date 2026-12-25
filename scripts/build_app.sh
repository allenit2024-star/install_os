#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE_NAME="ALlenit_macos安装器"
EXEC_NAME="MacOSInstaller"
DISPLAY_NAME="ALlenit_macos安装器"
BUNDLE_ID="com.allenit.macosinstaller"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/${APP_BUNDLE_NAME}.app"

echo "==> 1. Running unit tests..."
cd "$ROOT_DIR"
swift test

echo "==> 2. Building release binary..."
swift build -c release
BIN_PATH="$ROOT_DIR/.build/release/MacOSInstaller"

echo "==> 3. Generating AppIcon.icns..."
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
ICON_SRC="$ROOT_DIR/Sources/MacOSInstaller/Resources/AppIconSource.png"
rm -rf "$ICONSET_DIR" "$APP_BUNDLE" "$BUILD_DIR/macOSInstaller.app"
mkdir -p "$ICONSET_DIR" "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

swift - "$ICON_SRC" "$ICONSET_DIR" << 'SWIFT_EOF'
import AppKit
import Foundation

let srcPath = CommandLine.arguments[1]
let outDir = CommandLine.arguments[2]

guard let srcImg = NSImage(contentsOfFile: srcPath),
      let tiff = srcImg.tiffRepresentation,
      let srcRep = NSBitmapImageRep(data: tiff),
      let srcCG = srcRep.cgImage else {
    fputs("Failed to load AppIconSource.png at \(srcPath)\n", stderr)
    exit(1)
}

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, name) in sizes {
    guard let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { exit(1) }

    ctx.clear(CGRect(x: 0, y: 0, width: px, height: px))
    ctx.interpolationQuality = .high

    // Standard macOS Big Sur / Sequoia / Tahoe squircle padding (~9.7% inset) + rounded rect
    let inset = CGFloat(px) * 0.097
    let cardRect = CGRect(x: inset, y: inset, width: CGFloat(px) - inset * 2, height: CGFloat(px) - inset * 2)
    let corner = cardRect.width * 0.2237
    let clipPath = CGPath(roundedRect: cardRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Subtle macOS icon drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -CGFloat(px) * 0.015),
        blur: CGFloat(px) * 0.03,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)
    )
    ctx.addPath(clipPath)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.14, blue: 0.28, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Draw high-res icon inside clipped squircle
    ctx.saveGState()
    ctx.addPath(clipPath)
    ctx.clip()
    ctx.draw(srcCG, in: cardRect)
    ctx.restoreGState()

    // Crisp subtle specular rim highlight
    ctx.saveGState()
    ctx.addPath(clipPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
    ctx.setLineWidth(max(CGFloat(px) * 0.004, 0.5))
    ctx.strokePath()
    ctx.restoreGState()

    guard let outCG = ctx.makeImage() else { exit(1) }
    let rep = NSBitmapImageRep(cgImage: outCG)
    guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
    try png.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
}
SWIFT_EOF

iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "==> 4. Assembling ${APP_BUNDLE}..."
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$EXEC_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$EXEC_NAME"
cp "$ROOT_DIR/Sources/MacOSInstaller/Resources/alipay_qr.png" "$APP_BUNDLE/Contents/Resources/alipay_qr.png"

cat > "$APP_BUNDLE/Contents/Info.plist" << PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>${DISPLAY_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXEC_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${DISPLAY_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>版权所有 © 2026 Allenit信息小站 (https://allenit.top)</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST_EOF

echo "==> 5. Signing in clean temp staging (avoiding iCloud FinderInfo xattrs)..."
STAGE_DIR="$(mktemp -d /tmp/allenit_macos_stage.XXXXXX)"
STAGE_APP="$STAGE_DIR/${APP_BUNDLE_NAME}.app"
ditto --norsrc "$APP_BUNDLE" "$STAGE_APP"
xattr -cr "$STAGE_APP"
codesign --force --deep --sign - "$STAGE_APP"
codesign --verify --deep --strict "$STAGE_APP"
rm -rf "$APP_BUNDLE"
ditto --norsrc "$STAGE_APP" "$APP_BUNDLE"

echo "==> 6. Building drag-to-Applications DMG installer..."
DMG_NAME="${APP_BUNDLE_NAME}_v1.0.0.dmg"
DMG_PATH="$BUILD_DIR/$DMG_NAME"
DMG_STAGE="$STAGE_DIR/dmg_root"
mkdir -p "$DMG_STAGE"
ditto --norsrc "$STAGE_APP" "$DMG_STAGE/${APP_BUNDLE_NAME}.app"
ln -s /Applications "$DMG_STAGE/Applications"
cp "$STAGE_APP/Contents/Resources/AppIcon.icns" "$DMG_STAGE/.VolumeIcon.icns"

TMP_DMG="$STAGE_DIR/$DMG_NAME"
rm -f "$DMG_PATH" "$TMP_DMG"
hdiutil create \
  -volname "${APP_BUNDLE_NAME}" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$TMP_DMG"

cp "$TMP_DMG" "$DMG_PATH"
rm -rf "$STAGE_DIR"

echo "==> Done!"
echo "    App bundle : $APP_BUNDLE"
echo "    DMG package: $DMG_PATH"
