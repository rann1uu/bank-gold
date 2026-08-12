import AppKit
import Foundation

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let size = NSSize(width: 1024, height: 1024)
let image = NSImage(size: size)

image.lockFocus()
guard let context = NSGraphicsContext.current?.cgContext else {
    fatalError("Unable to create graphics context")
}

let fullRect = NSRect(origin: .zero, size: size)
let background = NSBezierPath(roundedRect: fullRect.insetBy(dx: 42, dy: 42), xRadius: 210, yRadius: 210)
NSColor(calibratedRed: 0.10, green: 0.08, blue: 0.05, alpha: 1).setFill()
background.fill()

let colors = [
    NSColor(calibratedRed: 1.00, green: 0.83, blue: 0.30, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.90, green: 0.52, blue: 0.08, alpha: 1).cgColor
] as CFArray
let colorSpace = CGColorSpaceCreateDeviceRGB()
let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1])!
context.saveGState()
context.addEllipse(in: CGRect(x: 148, y: 148, width: 728, height: 728))
context.clip()
context.drawLinearGradient(gradient, start: CGPoint(x: 280, y: 820), end: CGPoint(x: 760, y: 180), options: [])
context.restoreGState()

let inner = NSBezierPath(ovalIn: NSRect(x: 190, y: 190, width: 644, height: 644))
NSColor(calibratedWhite: 1, alpha: 0.16).setStroke()
inner.lineWidth = 10
inner.stroke()

let paragraph = NSMutableParagraphStyle()
paragraph.alignment = .center
let attributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 270, weight: .heavy),
    .foregroundColor: NSColor(calibratedRed: 0.16, green: 0.10, blue: 0.03, alpha: 1),
    .paragraphStyle: paragraph
]
NSString(string: "Au").draw(in: NSRect(x: 150, y: 350, width: 724, height: 330), withAttributes: attributes)

image.unlockFocus()
guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else {
    fatalError("Unable to encode icon")
}
try png.write(to: outputURL)
