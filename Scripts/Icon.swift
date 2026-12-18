import Foundation
import AppKit

// A native icon using the same three-bar mark as the app's sidebar.
let target = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
for scale in 1...2 {
    for size in [16,32,128,256,512] {
        let length = CGFloat(scale*size)
        let factor = length/1024
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(length),pixelsHigh:Int(length),
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
        let context = NSGraphicsContext.current!.cgContext
        context.scaleBy(x:factor,y:factor)
        let square = NSBezierPath(roundedRect:NSRect(x:95,y:95,width:834,height:834),xRadius:193,yRadius:193)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow(); shadow.shadowBlurRadius = 32*factor
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowOffset = NSSize(width:0,height:-16*factor)
        shadow.set()
        NSColor(srgbRed:0.27,green:0.34,blue:0.92,alpha:1).setFill()
        square.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors:[
            NSColor(srgbRed:0.49,green:0.56,blue:1.0,alpha:1),
            NSColor(srgbRed:0.34,green:0.40,blue:0.95,alpha:1),
            NSColor(srgbRed:0.21,green:0.28,blue:0.84,alpha:1)
        ])!.draw(in:square,angle:-68)
        NSColor.white.withAlphaComponent(0.38).setStroke()
        square.lineWidth = 3.5
        square.stroke()
        NSColor.white.setFill()
        for (x,h) in [(280,225),(457,480),(634,344)] {
            let bar = NSBezierPath(roundedRect:NSRect(x:x,y:275,width:110,height:h),xRadius:55,yRadius:55)
            bar.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let file = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using:.png,properties:[:])!.write(to:target.appendingPathComponent(file))
    }
}
