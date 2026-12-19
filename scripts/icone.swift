// Dessine l'icône : une enclume et une étincelle sur une plaque de cuivre.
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
    func shape(_ points: [(CGFloat, CGFloat)], _ color: NSColor) {
        let p = NSBezierPath(); p.move(to: NSPoint(x: points[0].0, y: points[0].1))
        points.dropFirst().forEach { p.line(to: NSPoint(x: $0.0, y: $0.1)) }
        p.close(); color.setFill(); p.fill()
    }
    // Enclume : table et corne, puis taille et pied.
    let anvil = NSBezierPath()
    anvil.move(to: NSPoint(x: 400, y: 545)); anvil.line(to: NSPoint(x: 800, y: 545)); anvil.line(to: NSPoint(x: 800, y: 455))
    anvil.curve(to: NSPoint(x: 620, y: 330), controlPoint1: NSPoint(x: 690, y: 445), controlPoint2: NSPoint(x: 625, y: 410))
    anvil.curve(to: NSPoint(x: 740, y: 225), controlPoint1: NSPoint(x: 625, y: 270), controlPoint2: NSPoint(x: 680, y: 240))
    anvil.line(to: NSPoint(x: 740, y: 190)); anvil.line(to: NSPoint(x: 350, y: 190)); anvil.line(to: NSPoint(x: 350, y: 225))
    anvil.curve(to: NSPoint(x: 470, y: 330), controlPoint1: NSPoint(x: 410, y: 240), controlPoint2: NSPoint(x: 465, y: 270))
    anvil.curve(to: NSPoint(x: 205, y: 520), controlPoint1: NSPoint(x: 460, y: 430), controlPoint2: NSPoint(x: 330, y: 430))
    anvil.line(to: NSPoint(x: 400, y: 520)); anvil.close()
    NSColor(red: 0.20, green: 0.08, blue: 0.04, alpha: 1).setFill(); anvil.fill()
    // Étincelle à quatre branches, posée sur la table.
    func spark(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
        let k = r * 0.2
        shape([(x, y + r), (x + k, y + k), (x + r, y), (x + k, y - k), (x, y - r), (x - k, y - k), (x - r, y), (x - k, y + k)],
              NSColor(red: 1, green: 0.94, blue: 0.85, alpha: 1))
    }
    spark(590, 720, 150); spark(400, 690, 62); spark(770, 660, 50)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}
for (size, scale) in [16, 32, 128, 256, 512].flatMap({ s in [(s, 1), (s, 2)] }) {
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try draw(size * scale).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)"))
}
