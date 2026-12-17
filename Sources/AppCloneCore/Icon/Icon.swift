import AppKit

/// How a clone's icon is made. With neither an image nor a badge it keeps the original's.
public struct IconSpec {
  public var badge, color: String?
  /// Used in place of the original app's icon.
  public var image: URL?
  public init(badge: String? = nil, color: String? = nil, image: URL? = nil) {
    let text = badge?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.badge = text?.isEmpty == true ? nil : text
    self.color = color; self.image = image
  }

  func check() throws {
    guard let color else { return }
    _ = try Icon.color(color)
    guard badge != nil else { throw AppCloneError("a badge colour needs a badge; pass --badge too") }
  }

  public static let palette = ["#E11D48", "#2563EB", "#059669", "#D97706", "#7C3AED", "#0891B2", "#DB2777", "#475569"]

  /// The same slug always gets the same colour. (hashValue changes from run to run.)
  public static func defaultColor(slug: String) -> String { palette[slug.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFFFF } % palette.count] }
}

enum Icon {
  static func color(_ hex: String) throws -> NSColor {
    let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    guard digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }), let v = Int(digits, radix: 16) else {
      throw AppCloneError("\"\(hex)\" is not a colour; use six hex digits, such as #E11D48")
    }
    return NSColor(deviceRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
  }

  /// Reads a picture the user chose, as a 1024 px PNG.
  static func normalized(_ file: URL) throws -> Data {
    guard let image = NSImage(contentsOf: file), image.isValid, image.size.width > 0, image.size.height > 0 else {
      throw AppCloneError("\(file.path) can't be read as an image")
    }
    return try render(image, nil, 1024)
  }

  /// Writes the .icns: the picture, or else the app's own icon, with the badge on top.
  static func write(app: URL, picture: Data?, badge: (text: String, color: NSColor)?, to out: URL) throws {
    let fm = FileManager.default
    guard let base = try picture.map({ NSImage(data: $0) }) ?? image(of: app) else { throw AppCloneError("the saved icon can't be read") }
    let set = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).iconset")
    defer { try? fm.removeItem(at: set) }
    try fm.createDirectory(at: set, withIntermediateDirectories: true)
    for pt in [16, 32, 128, 256, 512] {
      try render(base, badge, pt).write(to: set.appendingPathComponent("icon_\(pt)x\(pt).png"))
      try render(base, badge, pt * 2).write(to: set.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
    }
    try Shell.check("/usr/bin/iconutil", ["-c", "icns", set.path, "-o", out.path])
  }

  static func preview(app: URL, icon: IconSpec, slug: String) throws -> Data {
    let picture = try icon.image.map { NSImage(data: try normalized($0)) } ?? nil
    return try render(picture ?? image(of: app), icon.badge.map { ($0, try color(icon.color ?? IconSpec.defaultColor(slug: slug))) }, 256)
  }

  /// Prefers the .icns: NSWorkspace can return a placeholder while the icon service renders.
  private static func image(of app: URL) throws -> NSImage {
    if var name = try InfoPlist.read(InfoPlist.url(in: app))["CFBundleIconFile"] as? String {
      if !name.hasSuffix(".icns") { name += ".icns" }
      if let i = NSImage(contentsOf: app.appendingPathComponent("Contents/Resources/\(name)")) { return i }
    }
    return NSWorkspace.shared.icon(forFile: app.path)
  }

  private static func render(_ base: NSImage, _ badge: (text: String, color: NSColor)?, _ px: Int) throws -> Data {
    guard let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: rep)
    else { throw AppCloneError("can't create a \(px)px icon") }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let s = CGFloat(px), scale = s / max(base.size.width, base.size.height)  // fit, don't stretch
    let w = base.size.width * scale, h = base.size.height * scale
    base.draw(in: NSRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h))
    if let badge {
      // Stay inside the icon's outline: macOS 26 puts icons with an unusual outline in a grey tile.
      context.compositingOperation = .sourceAtop
      let pill = NSRect(x: s * 0.40, y: s * 0.13, width: s * 0.46, height: s * 0.27)
      badge.color.setFill()
      NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
      var size = s * 0.18, text: NSAttributedString
      repeat {
        text = NSAttributedString(string: badge.text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .heavy), .foregroundColor: NSColor.white])
        size *= 0.9
      } while text.size().width > pill.width * 0.85 && size > 1
      text.draw(at: NSPoint(x: pill.midX - text.size().width / 2, y: pill.midY - text.size().height / 2))
    }
    guard let png = rep.representation(using: .png, properties: [:]) else { throw AppCloneError("can't encode the icon") }
    return png
  }
}
