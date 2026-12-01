import CoreGraphics
import Foundation

// Vector counterpart of the app icon's H-shaped host mapping glyph.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
var bounds = CGRect(x: 0, y: 0, width: 20, height: 18)
guard let context = CGContext(output as CFURL, mediaBox: &bounds, nil) else {
    fatalError("Unable to create status icon PDF")
}
context.beginPDFPage(nil)
context.setFillColor(CGColor(gray: 0, alpha: 1))
context.setStrokeColor(CGColor(gray: 0, alpha: 1))
context.setLineWidth(1.7)
context.setLineCap(.round)
context.move(to: CGPoint(x: 4.5, y: 4.5))
context.addLine(to: CGPoint(x: 4.5, y: 13.5))
context.move(to: CGPoint(x: 15.5, y: 4.5))
context.addLine(to: CGPoint(x: 15.5, y: 13.5))
context.move(to: CGPoint(x: 4.5, y: 9))
context.addLine(to: CGPoint(x: 15.5, y: 9))
context.strokePath()
for rect in [CGRect(x: 2, y: 2, width: 5, height: 5), CGRect(x: 2, y: 11, width: 5, height: 5),
             CGRect(x: 13, y: 2, width: 5, height: 5), CGRect(x: 13, y: 11, width: 5, height: 5)] {
    context.addPath(CGPath(roundedRect: rect, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil))
    context.fillPath()
}
context.endPDFPage()
context.closePDF()
