// Dessine l'icône de JustTalk (micro blanc sur fond orange) et produit Resources/AppIcon.icns.
// Usage (depuis macos/) :  swift scripts/make-icon.swift

import AppKit

let orange = NSColor(srgbRed: 1.0, green: 0.584, blue: 0.0, alpha: 1)      // orange système macOS
let orangeDark = NSColor(srgbRed: 0.96, green: 0.45, blue: 0.0, alpha: 1)

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024   // tout est dessiné sur une grille de 1024

    // Fond : carré arrondi façon macOS (824 px dans 1024, avec marge pour l'ombre).
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.shadowBlurRadius = 24 * s
    shadow.set()
    orange.setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: orange, ending: orangeDark)!.draw(in: tilePath, angle: -90)

    // Micro blanc.
    NSColor.white.set()
    // Capsule (tête du micro).
    let body = NSRect(x: 412 * s, y: 430 * s, width: 200 * s, height: 340 * s)
    NSBezierPath(roundedRect: body, xRadius: 100 * s, yRadius: 100 * s).fill()

    // Arceau en U autour de la capsule.
    let arc = NSBezierPath()
    arc.lineWidth = 44 * s
    arc.lineCapStyle = .round
    arc.appendArc(withCenter: NSPoint(x: 512 * s, y: 560 * s), radius: 170 * s,
                  startAngle: 180, endAngle: 0, clockwise: false)
    arc.move(to: NSPoint(x: 342 * s, y: 560 * s))
    arc.line(to: NSPoint(x: 342 * s, y: 600 * s))
    arc.move(to: NSPoint(x: 682 * s, y: 560 * s))
    arc.line(to: NSPoint(x: 682 * s, y: 600 * s))
    arc.stroke()

    // Pied : tige + socle.
    let stand = NSBezierPath()
    stand.lineWidth = 44 * s
    stand.lineCapStyle = .round
    stand.move(to: NSPoint(x: 512 * s, y: 390 * s))
    stand.line(to: NSPoint(x: 512 * s, y: 290 * s))
    stand.move(to: NSPoint(x: 412 * s, y: 270 * s))
    stand.line(to: NSPoint(x: 612 * s, y: 270 * s))
    stand.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let data = drawIcon(size: px).representation(using: .png, properties: [:])!
        try data.write(to: iconset.appendingPathComponent(name))
    }
}
// Aperçu en 1024 pour le README.
try fm.createDirectory(atPath: "Resources", withIntermediateDirectories: true)
try drawIcon(size: 1024).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: "Resources/AppIcon.png"))

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "OK : Resources/AppIcon.icns" : "iconutil a échoué")
