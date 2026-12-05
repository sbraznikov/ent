// Draws the app icon (a gold text cursor on a British racing green tile) as a 1024px PNG.
// Usage: swift make_icon.swift <output.png>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let size: CGFloat = 1024
let context = CGContext(
    data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// The tile, inset the way macOS icons are, with a soft shadow under it.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24,
                  color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.28))
context.setFillColor(CGColor(red: 0, green: 0.212, blue: 0.118, alpha: 1))
context.addPath(tilePath)
context.fillPath()
context.restoreGState()

// British racing green, a touch lighter at the top so the tile does not look flat.
let space = CGColorSpace(name: CGColorSpace.sRGB)!
context.saveGState()
context.addPath(tilePath)
context.clip()
let green = CGGradient(colorsSpace: space, colors: [
    CGColor(red: 0.000, green: 0.290, blue: 0.161, alpha: 1),  // top, about #004A29
    CGColor(red: 0.000, green: 0.212, blue: 0.118, alpha: 1),  // bottom, about #00361E
] as CFArray, locations: [0, 1])!
context.drawLinearGradient(green, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
context.restoreGState()

// The cursor: upper left, as on the iPhone icon. The origin is at the bottom left here.
let barWidth = tile.width * 0.04
let bar = CGRect(
    x: tile.minX + tile.width * 0.2,
    y: tile.maxY - tile.height * 0.55,
    width: barWidth,
    height: tile.height * 0.35)
// Gold: a light-to-deep gradient along the bar, like polished metal.
context.saveGState()
context.addPath(CGPath(roundedRect: bar, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
context.clip()
let gold = CGGradient(colorsSpace: space, colors: [
    CGColor(red: 0.98, green: 0.85, blue: 0.47, alpha: 1),
    CGColor(red: 0.83, green: 0.66, blue: 0.22, alpha: 1),
    CGColor(red: 0.69, green: 0.52, blue: 0.13, alpha: 1),
] as CFArray, locations: [0, 0.55, 1])!
context.drawLinearGradient(gold, start: CGPoint(x: bar.minX, y: bar.maxY), end: CGPoint(x: bar.maxX, y: bar.minY), options: [])
context.restoreGState()

let image = context.makeImage()!
let destination = CGImageDestinationCreateWithURL(
    URL(fileURLWithPath: output) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else {
    FileHandle.standardError.write(Data("could not write \(output)\n".utf8))
    exit(1)
}
