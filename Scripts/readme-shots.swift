// The README's screenshot of one of Paperboat's windows: the window's picture
// from the first-use test, 568 points wide on a 640 wide transparent canvas,
// with a soft shadow under it (Scripts/readme-shots.sh).
//
//   swift Scripts/readme-shots.swift <window.png> <out.png> <light|dark>
import AppKit

let args = CommandLine.arguments
guard args.count == 4, let source = NSImage(contentsOfFile: args[1])?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    FileHandle.standardError.write("usage: readme-shots <window.png> <out.png> <light|dark>\n".data(using: .utf8)!)
    exit(2)
}
let dark = args[3] == "dark"
let canvasWidth = 640.0, margin = 36.0
let width = canvasWidth - 2 * margin
let height = (width * Double(source.height) / Double(source.width)).rounded()
let canvas = CGSize(width: canvasWidth, height: height + 2 * margin)
let scale = 2.0   // drawn at twice the size, like the window's picture
let context = CGContext(data: nil, width: Int(canvas.width * scale), height: Int(canvas.height * scale), bitsPerComponent: 8,
                        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.scaleBy(x: scale, y: scale)
context.interpolationQuality = .high
let frame = CGRect(x: margin, y: margin, width: width, height: height)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: CGColor(gray: 0, alpha: dark ? 0.45 : 0.18))
context.draw(source, in: frame)
context.restoreGState()
context.draw(source, in: frame)
let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
rep.size = canvas
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
