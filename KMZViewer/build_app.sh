#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WORKSPACE_DIR="${SCRIPT_DIR:h}"
APP_BUNDLE="${WORKSPACE_DIR}/KMZViewer.app"

cd "${SCRIPT_DIR}"
rm -rf "${SCRIPT_DIR}/.build"
SCRATCH_DIR="${TMPDIR:-/tmp}/kmzviewer_spm_build"
echo "==> Building KMZViewer (Release)..."
swift build -c release --scratch-path "${SCRATCH_DIR}"

BIN_PATH=$(swift build -c release --scratch-path "${SCRATCH_DIR}" --show-bin-path)/KMZViewer

STAGE_DIR=$(mktemp -d)
STAGE_APP="${STAGE_DIR}/KMZViewer.app"

echo "==> Creating KMZViewer.app bundle..."
mkdir -p "${STAGE_APP}/Contents/MacOS"
mkdir -p "${STAGE_APP}/Contents/Resources"

cp "${BIN_PATH}" "${STAGE_APP}/Contents/MacOS/KMZViewer"
chmod +x "${STAGE_APP}/Contents/MacOS/KMZViewer"

# Generate AppIcon.icns
ICON_TEMP=$(mktemp -d)
ICONSET="${ICON_TEMP}/AppIcon.iconset"
mkdir -p "${ICONSET}"

swift - "${ICONSET}" <<'EOF'
import AppKit
import CoreGraphics

let iconsetPath = CommandLine.arguments[1]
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

for (px, filename) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px)
    let pad = s * 0.08
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let radius = rect.width * 0.225

    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    let colors = [
        CGColor(srgbRed: 0.06, green: 0.52, blue: 0.88, alpha: 1.0),
        CGColor(srgbRed: 0.05, green: 0.24, blue: 0.56, alpha: 1.0)
    ] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: s/2, y: s), end: CGPoint(x: s/2, y: 0), options: [])

    // Subtle map grid lines
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(max(1.0, s * 0.012))
    for frac in [0.32, 0.5, 0.68] {
        ctx.move(to: CGPoint(x: rect.minX, y: s * frac))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: s * frac))
        ctx.move(to: CGPoint(x: s * frac, y: rect.minY))
        ctx.addLine(to: CGPoint(x: s * frac, y: rect.maxY))
    }
    ctx.strokePath()
    ctx.restoreGState()

    // Draw map pin in center
    let pinCenterY = s * 0.56
    let pinR = s * 0.19
    let pinTipY = s * 0.24
    let pinPath = CGMutablePath()
    pinPath.addArc(center: CGPoint(x: s/2, y: pinCenterY), radius: pinR, startAngle: -.pi * 0.18, endAngle: .pi * 1.18, clockwise: false)
    pinPath.addLine(to: CGPoint(x: s/2, y: pinTipY))
    pinPath.closeSubpath()

    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.04, color: CGColor(gray: 0, alpha: 0.35))
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.30, blue: 0.28, alpha: 1.0))
    ctx.addPath(pinPath)
    ctx.fillPath()

    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: s/2 - pinR * 0.42, y: pinCenterY - pinR * 0.42, width: pinR * 0.84, height: pinR * 0.84))

    NSGraphicsContext.restoreGraphicsState()
    if let png = rep.representation(using: .png, properties: [:]) {
        try png.write(to: URL(fileURLWithPath: "\(iconsetPath)/\(filename)"))
    }
}
EOF

iconutil -c icns "${ICONSET}" -o "${STAGE_APP}/Contents/Resources/AppIcon.icns"
rm -rf "${ICON_TEMP}"

cat > "${STAGE_APP}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ja</string>
    <key>CFBundleDisplayName</key>
    <string>KMZ Viewer</string>
    <key>CFBundleExecutable</key>
    <string>KMZViewer</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.kmzviewer</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>KMZViewer</string>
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
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>kmz</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>Keyhole Markup Language Archive (KMZ)</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.google.earth.kmz</string>
                <string>public.zip-archive</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>kml</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>Keyhole Markup Language (KML)</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.google.earth.kml</string>
                <string>public.xml</string>
            </array>
        </dict>
    </array>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
                <string>public.archive</string>
            </array>
            <key>UTTypeDescription</key>
            <string>KMZ Archive</string>
            <key>UTTypeIdentifier</key>
            <string>com.google.earth.kmz</string>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>kmz</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>application/vnd.google-earth.kmz</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.xml</string>
            </array>
            <key>UTTypeDescription</key>
            <string>KML Document</string>
            <key>UTTypeIdentifier</key>
            <string>com.google.earth.kml</string>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>kml</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>application/vnd.google-earth.kml+xml</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

xattr -cr "${STAGE_APP}"
codesign --force --deep --sign - "${STAGE_APP}"
rm -rf "${APP_BUNDLE}"
ditto "${STAGE_APP}" "${APP_BUNDLE}"
rm -rf "${STAGE_DIR}"
echo "==> Successfully built ${APP_BUNDLE}"
