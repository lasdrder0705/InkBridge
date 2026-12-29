import AppKit
import Foundation

// AppKit vector mark matching the built-in editor header, rendered at each macOS icon size.
let directory=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let iPad=CommandLine.arguments.contains("--ipad")
try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
func color(_ rgb:Int)->NSColor {
    NSColor(srgbRed:CGFloat(rgb>>16)/255,green:CGFloat((rgb>>8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1)
}
for points in [16,32,128,256,512] {
    for scale in 1...2 {
        let n=points*scale
        if iPad && n != 1024 {continue}
        let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        let ctx=NSGraphicsContext(bitmapImageRep:rep)!
        NSGraphicsContext.current=ctx
        ctx.cgContext.scaleBy(x:CGFloat(n)/1024,y:CGFloat(n)/1024)
        let bg=iPad ? NSBezierPath(rect:NSRect(x:0,y:0,width:1024,height:1024)) :
            NSBezierPath(roundedRect:NSRect(x:89,y:94,width:846,height:846),xRadius:194,yRadius:194)
        ctx.cgContext.saveGState()
        ctx.cgContext.setShadow(offset:CGSize(width:0,height:-16),blur:20,color:color(0x111218).withAlphaComponent(0.24).cgColor)
        color(0x1b1c20).setFill();bg.fill()
        ctx.cgContext.restoreGState()
        // Map the editor's 36-point document mark to the icon's content square.
        let b=bg.bounds
        ctx.cgContext.translateBy(x:b.minX,y:b.maxY)
        ctx.cgContext.scaleBy(x:b.width/36,y:-b.height/36)
        let page=NSBezierPath()
        page.move(to:.init(x:11.5,y:8))
        page.line(to:.init(x:20.5,y:8))
        page.line(to:.init(x:26.5,y:14))
        page.line(to:.init(x:26.5,y:25.5))
        page.curve(to:.init(x:24,y:28),controlPoint1:.init(x:26.5,y:26.88),controlPoint2:.init(x:25.38,y:28))
        page.line(to:.init(x:11.5,y:28))
        page.curve(to:.init(x:9,y:25.5),controlPoint1:.init(x:10.12,y:28),controlPoint2:.init(x:9,y:26.88))
        page.line(to:.init(x:9,y:10.5))
        page.curve(to:.init(x:11.5,y:8),controlPoint1:.init(x:9,y:9.12),controlPoint2:.init(x:10.12,y:8))
        page.close();NSColor.white.setFill();page.fill()
        let corner=NSBezierPath()
        corner.move(to:.init(x:20.5,y:8));corner.line(to:.init(x:20.5,y:11.5))
        corner.curve(to:.init(x:23,y:14),controlPoint1:.init(x:20.5,y:12.88),controlPoint2:.init(x:21.62,y:14))
        corner.line(to:.init(x:26.5,y:14));corner.close()
        color(0xc3c7d1).setFill();corner.fill()
        let signature=NSBezierPath()
        signature.move(to:.init(x:12.8,y:22.8))
        signature.curve(to:.init(x:16.4,y:20.7),controlPoint1:.init(x:14.3,y:18.6),controlPoint2:.init(x:16.2,y:18.2))
        signature.curve(to:.init(x:19.6,y:21.3),controlPoint1:.init(x:16.6,y:23.2),controlPoint2:.init(x:18.4,y:23))
        signature.curve(to:.init(x:22.3,y:21.6),controlPoint1:.init(x:20.6,y:19.9),controlPoint2:.init(x:21.7,y:20.2))
        signature.lineWidth=2
        signature.lineCapStyle = .round;signature.lineJoinStyle = .round
        color(0x0f67d4).setStroke();signature.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let file=iPad ? "AppIcon.png" : "icon_\(points)x\(points)"+(scale==2 ? "@2x":"")+".png"
        try rep.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent(file))
    }
}
