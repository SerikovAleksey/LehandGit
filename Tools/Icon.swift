import AppKit

// The app mark is an L connected to a second Git branch.
func render(_ pixels: Int) -> Data {
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  let context = NSGraphicsContext.current!.cgContext
  let scale = CGFloat(pixels) / 1024
  context.scaleBy(x: scale, y: scale)
  let tile = NSBezierPath(
    roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840),
    xRadius: 192, yRadius: 192)
  context.saveGState()
  context.setShadow(
    offset: CGSize(width: 0, height: -14 * scale), blur: 26 * scale,
    color: NSColor.black.withAlphaComponent(0.28).cgColor)
  NSColor.black.setFill()
  tile.fill()
  context.restoreGState()
  let top = NSColor(srgbRed: 0.26, green: 0.36, blue: 0.96, alpha: 1)
  let base = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.37, alpha: 1)
  NSGradient(starting: top, ending: base)!.draw(in: tile, angle: -72)
  NSColor.white.withAlphaComponent(0.24).setStroke()
  tile.lineWidth = 4
  tile.stroke()
  let mint = NSColor(srgbRed: 0.26, green: 1, blue: 0.83, alpha: 1)
  let path = NSBezierPath()
  path.move(to: NSPoint(x: 340, y: 712))
  path.line(to: NSPoint(x: 340, y: 365))
  path.curve(
    to: NSPoint(x: 410, y: 295), controlPoint1: NSPoint(x: 340, y: 316),
    controlPoint2: NSPoint(x: 361, y: 295))
  path.line(to: NSPoint(x: 701, y: 295))
  path.lineWidth = 82
  path.lineCapStyle = .round
  NSColor.white.setStroke()
  path.stroke()
  let fork = NSBezierPath()
  fork.move(to: NSPoint(x: 340, y: 379))
  fork.curve(
    to: NSPoint(x: 661, y: 657), controlPoint1: NSPoint(x: 340, y: 586),
    controlPoint2: NSPoint(x: 661, y: 426))
  fork.lineWidth = 70
  mint.setStroke()
  fork.stroke()
  NSColor.white.setStroke()
  path.stroke()
  for (x, y, color) in [(340, 712, NSColor.white), (701, 295, NSColor.white), (661, 657, mint)] {
    let bounds = NSRect(x: CGFloat(x) - 102, y: CGFloat(y) - 102, width: 204, height: 204)
    color.setFill()
    NSBezierPath(ovalIn: bounds).fill()
    base.setFill()
    NSBezierPath(ovalIn: bounds.insetBy(dx: 58, dy: 58)).fill()
  }
  return bitmap.representation(using: .png, properties: [:])!
}

// ICNS elements contain a four-byte type, big-endian size and a PNG at native resolution.
func element(_ type: String, _ payload: Data) -> Data {
  var length = UInt32(payload.count + 8).bigEndian
  return Data(type.utf8) + withUnsafeBytes(of: &length) { Data($0) } + payload
}
var contents = Data()
for (type, size) in [
  ("icp4", 16), ("ic11", 32), ("icp5", 32), ("ic12", 64),
  ("ic07", 128), ("ic13", 256), ("ic08", 256), ("ic14", 512), ("ic09", 512), ("ic10", 1024),
] {
  contents.append(element(type, render(size)))
}
try element("icns", contents).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
