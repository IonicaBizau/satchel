// Draws the app icon: a satchel with a flap and clasp. Usage: swift icon.swift out.png
import AppKit
let s: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
func round(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r) }
NSGradient(starting: c(0.10, 0.52, 0.45), ending: c(0.03, 0.27, 0.27))!.draw(in: round(100, 100, 824, 824, 186), angle: -90)
let handle = NSBezierPath(); handle.lineWidth = 40
handle.move(to: NSPoint(x: 392, y: 690)); handle.line(to: NSPoint(x: 392, y: 742))
handle.curve(to: NSPoint(x: 632, y: 742), controlPoint1: NSPoint(x: 392, y: 836), controlPoint2: NSPoint(x: 632, y: 836)); handle.line(to: NSPoint(x: 632, y: 690))
c(0.98, 0.80, 0.50).setStroke(); handle.stroke()
let shadow = NSShadow(); shadow.shadowColor = c(0, 0, 0, 0.35); shadow.shadowBlurRadius = 40; shadow.shadowOffset = NSSize(width: 0, height: -18)
NSGraphicsContext.saveGraphicsState(); shadow.set(); c(0.90, 0.62, 0.30).setFill(); round(242, 256, 540, 446, 84).fill(); NSGraphicsContext.restoreGraphicsState()
NSGradient(starting: c(0.95, 0.69, 0.36), ending: c(0.83, 0.52, 0.22))!.draw(in: round(242, 256, 540, 446, 84), angle: -90)
let flap = NSBezierPath()
flap.move(to: NSPoint(x: 242, y: 618)); flap.curve(to: NSPoint(x: 326, y: 702), controlPoint1: NSPoint(x: 242, y: 664), controlPoint2: NSPoint(x: 280, y: 702))
flap.line(to: NSPoint(x: 698, y: 702)); flap.curve(to: NSPoint(x: 782, y: 618), controlPoint1: NSPoint(x: 744, y: 702), controlPoint2: NSPoint(x: 782, y: 664))
flap.line(to: NSPoint(x: 782, y: 560)); flap.curve(to: NSPoint(x: 242, y: 560), controlPoint1: NSPoint(x: 700, y: 388), controlPoint2: NSPoint(x: 324, y: 388)); flap.close()
NSGraphicsContext.saveGraphicsState(); shadow.shadowBlurRadius = 22; shadow.shadowOffset = NSSize(width: 0, height: -8); shadow.set(); c(1, 0.84, 0.56).setFill(); flap.fill(); NSGraphicsContext.restoreGraphicsState()
c(0.04, 0.33, 0.31).setFill(); round(462, 372, 100, 136, 34).fill()
c(0.98, 0.80, 0.50).setFill(); round(488, 424, 48, 48, 24).fill()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
