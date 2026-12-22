import Foundation
import CoreGraphics
import ImageIO

// Rebuild with /usr/bin/swift Generate.swift in this folder.
private let space = CGColorSpace(name: CGColorSpace.sRGB)!
private typealias Point = CGPoint
private typealias Path = CGMutablePath

private func color(_ rgb: Int, _ opacity: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [
        CGFloat((rgb >> 16) & 255)/255, CGFloat((rgb >> 8) & 255)/255, CGFloat(rgb & 255)/255, opacity
    ])!
}

private func surface(_ inset: CGFloat = 0) -> CGPath {
    let path = Path()
    let factor = (412-inset)/412
    let start = 100 + inset
    func point(_ x: CGFloat, _ y: CGFloat) -> Point {
        Point(x: start + x*factor, y: start + y*factor)
    }
    path.move(to: point(292,0))
    path.addLine(to: point(532,0))
    path.addCurve(to: point(824,292), control1: point(754,0), control2: point(824,70))
    path.addLine(to: point(824,532))
    path.addCurve(to: point(532,824), control1: point(824,754), control2: point(754,824))
    path.addLine(to: point(292,824))
    path.addCurve(to: point(0,532), control1: point(70,824), control2: point(0,754))
    path.addLine(to: point(0,292))
    path.addCurve(to: point(292,0), control1: point(0,70), control2: point(70,0))
    path.closeSubpath()
    return path
}

private func disc(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x:x-radius, y:y-radius, width:2*radius, height:2*radius), transform:nil)
}

private func render(_ size: Int) -> CGImage {
    let c = CGContext(data:nil, width:size, height:size, bitsPerComponent:8, bytesPerRow:0,
                      space:space, bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size)/1024
    c.translateBy(x:0,y:CGFloat(size))
    c.scaleBy(x:scale,y:-scale)
    c.setAllowsAntialiasing(true)
    c.setShouldAntialias(true)

    func fill(_ path: CGPath, _ tint: CGColor, shadow: (CGFloat, CGFloat, CGFloat)? = nil) {
        c.saveGState()
        if let (depth, blur, alpha) = shadow {
            c.setShadow(offset:CGSize(width:0,height:-depth*scale), blur:blur*scale, color:color(0x001213, alpha))
        }
        c.addPath(path)
        c.setFillColor(tint)
        c.fillPath()
        c.restoreGState()
    }
    func gradient(_ path: CGPath, _ colors: [CGColor], _ from: Point, _ to: Point) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        let linear = CGGradient(colorsSpace: space, colors: colors as CFArray, locations:nil)!
        c.drawLinearGradient(linear,start:from,end:to,options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        c.restoreGState()
    }
    func glow(_ path: CGPath, _ at: Point, _ radius: CGFloat, _ tint: Int, _ alpha: CGFloat) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        let colors = [color(tint,alpha),color(tint,0)]
        let radial = CGGradient(colorsSpace: space, colors:colors as CFArray, locations:nil)!
        c.drawRadialGradient(radial, startCenter:at,startRadius:0,endCenter:at,endRadius:radius,options:[])
        c.restoreGState()
    }
    let up = Point(x:512,y:100), down = Point(x:512,y:924)
    fill(surface(),color(0x113F43),shadow:(16,24,0.28))
    gradient(surface(), [color(0xA0E5DB),color(0x37655F),color(0x082627),color(0x001416)],up,down)
    gradient(surface(4), [color(0x266566),color(0x113F43),color(0x062727)],up,down)
    glow(surface(4), Point(x:236,y:52), 712, 0x69FFDD, 0.21)
    glow(surface(4), Point(x:812,y:210), 450, 0xFFBB74, 0.12)
    glow(surface(4), Point(x:552,y:1004), 520, 0x1D7B7A, 0.24)
    gradient(surface(7), [color(0xFFFFFF,0.15),color(0xFFFFFF,0.0)],up,Point(x:512,y:165))

    let xLeft: CGFloat = 310, xRight: CGFloat = 714
    let yTop: CGFloat = 321, yBottom: CGFloat = 716
    let ring: CGFloat = size <= 32 ? 103 : 98
    let stem: CGFloat = size <= 32 ? 100 : 88
    let inside: CGFloat = size <= 32 ? 46 : 41

    func leg(_ x: CGFloat) -> CGPath {
        let line = Path()
        line.move(to:Point(x:x,y:yTop))
        line.addCurve(to:Point(x:512,y:653),control1:Point(x:x,y:529),control2:Point(x:512,y:440))
        line.addLine(to:Point(x:512,y:yBottom))
        return line.copy(strokingWithWidth:stem,lineCap:.round,lineJoin:.round,miterLimit:2)
    }
    let right = leg(xRight)
    let left = leg(xLeft)
    let top = Point(x:512,y:yTop-ring)
    let bottom = Point(x:512,y:yBottom+ring)
    fill(right,color(0xAC512A),shadow:(14,15,0.35))
    gradient(right,[color(0xFFCF89),color(0xFFBB74),color(0xEC8758),color(0xA85834)],top,bottom)
    glow(right,Point(x:506,y:600),155,0x4D130A,0.6)
    fill(left,color(0x19705D),shadow:(12,15,0.35))
    gradient(left,[color(0xAEFFE3),color(0x65E5BE),color(0x43C9A7),color(0x96FFDC)],top,bottom)
    func marker(_ x: CGFloat, _ y: CGFloat, _ bright: Int, _ middle: Int, _ deep: Int) {
        let body = disc(x,y,ring)
        let at = Point(x:x,y:y-ring), end = Point(x:x,y:y+ring)
        fill(body,color(deep),shadow:(9,15,0.28))
        gradient(body,[color(0xFFFFFF),color(middle),color(deep)],at,end)
        gradient(disc(x,y-1,ring-3),[color(bright),color(middle),color(deep)],at,end)
        gradient(disc(x,y,inside+2),[color(deep),color(bright)],at,end)
        gradient(disc(x,y,inside),[color(0x062425),color(0x164747)],Point(x:x,y:y-inside),Point(x:x,y:y+inside))
    }
    marker(xRight,yTop,0xFFE6A9,0xFFBB74,0xF69B62)
    marker(xLeft,yTop,0xB6FFE7,0x65E5BE,0x41CBA7)
    marker(512,yBottom,0xF3FFFA,0xD9FFF3,0xA3F7DE)
    return c.makeImage()!
}

// Render each resolution separately to preserve sharp small-size details.
private func png(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dest,image,nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
}

func build() throws {
    let here = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
    let directory = here.appendingPathComponent("DualLink-\(UUID()).iconset")
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:directory) }
    for size in [16,32,128,256,512] {
        for density in 1...2 {
            let name = "icon_\(size)x\(size)" + (density == 1 ? "" : "@2x") + ".png"
            let image = render(size*density)
            let data = try png(image)
            try data.write(to:directory.appendingPathComponent(name))
            if image.width == 1024 {
                try data.write(to:here.appendingPathComponent("Icon.png"),options:.atomic)
            }
        }
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath:"/usr/bin/iconutil")
    let compiled = here.appendingPathComponent("DualLink-\(UUID()).icns")
    defer { try? FileManager.default.removeItem(at:compiled) }
    task.arguments = ["-c","icns","-o",compiled.path,directory.path]
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    try Data(contentsOf:compiled).write(to:here.appendingPathComponent("AppIcon.icns"),options:.atomic)
}
do { try build() }
catch { print("Icon generation failed. \(error.localizedDescription)"); exit(1) }
