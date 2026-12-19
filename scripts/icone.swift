// Dessine l'icône : une pointe de burin qui trace un sillon dans une plaque de cuivre.
import AppKit
let folder = CommandLine.arguments[1]
func draw(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.93, green: 0.60, blue: 0.40, alpha: 1),
               ending: NSColor(red: 0.60, green: 0.26, blue: 0.12, alpha: 1))!.draw(in: plate, angle: -70)
    plate.addClip()
    let groove = NSBezierPath()
    groove.move(to: NSPoint(x: 100, y: 300))
    groove.curve(to: NSPoint(x: 470, y: 400), controlPoint1: NSPoint(x: 250, y: 190), controlPoint2: NSPoint(x: 380, y: 250))
    groove.lineWidth = 46; groove.lineCapStyle = .round
    NSColor(red: 0.30, green: 0.11, blue: 0.05, alpha: 1).setStroke(); groove.stroke()
    func shape(_ points: [(CGFloat, CGFloat)], _ color: NSColor) {
        let p = NSBezierPath(); p.move(to: NSPoint(x: points[0].0, y: points[0].1))
        points.dropFirst().forEach { p.line(to: NSPoint(x: $0.0, y: $0.1)) }
        p.close(); color.setFill(); p.fill()
    }
    shape([(470, 400), (530, 560), (770, 800), (830, 740)], NSColor(white: 0.97, alpha: 1))
    shape([(470, 400), (630, 460), (870, 700), (830, 740)], NSColor(white: 0.74, alpha: 1))
    shape([(730, 760), (830, 660), (1000, 830), (900, 930)], NSColor(red: 0.16, green: 0.15, blue: 0.17, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}
for (size, scale) in [16, 32, 128, 256, 512].flatMap({ s in [(s, 1), (s, 2)] }) {
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try draw(size * scale).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)"))
}
