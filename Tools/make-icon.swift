// Composes the app icon. Run from anywhere: `swift Tools/make-icon.swift`.
// With your own web/radio/logo.png it writes the git-ignored icon AppIconCustom (choose it with APP_ICON in
// Config/Local.xcconfig); without one, the project's icon AppIcon from web/radio/logo-default.svg.
import AppKit
import UniformTypeIdentifiers

let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let own = project.appendingPathComponent("web/radio/logo.png")
let isOwn = FileManager.default.fileExists(atPath: own.path)
let source = isOwn ? own : project.appendingPathComponent("web/radio/logo-default.svg")
let assets = project.appendingPathComponent("App/Assets.xcassets")
let set = assets.appendingPathComponent(isOwn ? "AppIconCustom.appiconset" : "AppIcon.appiconset")
let target = set.appendingPathComponent("icon-1024.png")

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data("make-icon: \(reason)\n".utf8))
    exit(1)
}

guard let picture = NSImage(contentsOf: source), picture.size.width > 0 else { fail("cannot read \(source.path)") }
var frame = CGRect(x: 0, y: 0, width: 1400, height: 1400 * picture.size.height / picture.size.width)
guard let logo = picture.cgImage(forProposedRect: &frame, context: nil, hints: nil) else { fail("cannot draw \(source.path)") }

let space = CGColorSpace(name: CGColorSpace.sRGB)!

/// The part of the logo that is not transparent.
func trimmed(_ image: CGImage) -> CGImage {
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    var minX = width, minY = height, maxX = -1, maxY = -1
    // rows in memory run from the top, like the rows `cropping(to:)` counts
    for y in 0..<height {
        for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 8 {
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX,
          let cropped = image.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    else { fail("the logo is empty") }
    return cropped
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 0xff) / 255, CGFloat(hex >> 8 & 0xff) / 255,
                                            CGFloat(hex & 0xff) / 255, alpha])!
}

let side = 1024
// no alpha channel: an app icon must be opaque
guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fail("no drawing context") }

// a sunset: the widget's night violet at the top, through its pink, to orange (y grows upwards)
let sky = CGGradient(colorsSpace: space,
                     colors: [color(0x0B0912), color(0x2A1047), color(0x7A1F6E), color(0xE0468F), color(0xF7944D)] as CFArray,
                     locations: [0, 0.3, 0.58, 0.8, 1])!
context.drawLinearGradient(sky, start: CGPoint(x: 0, y: side), end: CGPoint(x: 0, y: 0), options: [])

let mark = trimmed(logo)
let width = CGFloat(side) * 0.72
let height = width * CGFloat(mark.height) / CGFloat(mark.width)
context.interpolationQuality = .high
// a soft shadow keeps the logo's orange apart from the sky's
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 48, color: color(0x0B0912, 0.6))
context.draw(mark, in: CGRect(x: (CGFloat(side) - width) / 2, y: (CGFloat(side) - height) / 2, width: width, height: height))

if isOwn {
    do {
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        let contents = try Data(contentsOf: assets.appendingPathComponent("AppIcon.appiconset/Contents.json"))
        try contents.write(to: set.appendingPathComponent("Contents.json"))
    } catch { fail("cannot make \(set.path)") }
}

guard let icon = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil)
else { fail("cannot write \(target.path)") }
CGImageDestinationAddImage(destination, icon, nil)
guard CGImageDestinationFinalize(destination) else { fail("cannot write \(target.path)") }
print("Wrote \(target.path) from \(source.lastPathComponent)")
if isOwn { print("Now put APP_ICON = AppIconCustom in Config/Local.xcconfig and run xcodegen generate.") }
