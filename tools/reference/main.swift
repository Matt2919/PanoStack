import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers
let out = CommandLine.arguments[1]
let data = try! Data(contentsOf: URL(fileURLWithPath: "\(out)/pano_8000x1500.jpg"))
let src = ImageLoader.decode(data)!
var s = StackSettings(); s.format = .story; s.gap = 0; s.backdrop = .blur
let img = StackRenderer.render(source: src, blurred: StackRenderer.makeBlurredBackdrop(from: src), settings: s)!
let l = StackRenderer.layout(source: CGSize(width: src.width, height: src.height), settings: s)!
print(l.destinations)
let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(out)/story_gap0_blur.png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
try! StackRenderer.jpegData(img)!.write(to: URL(fileURLWithPath: "\(out)/story_gap0_blur.jpg"))
var s2 = StackSettings()
let img2 = StackRenderer.render(source: src, blurred: nil, settings: s2)!
let d2 = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(out)/feed45_default.png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(d2, img2, nil); CGImageDestinationFinalize(d2)
try! StackRenderer.jpegData(img2)!.write(to: URL(fileURLWithPath: "\(out)/feed45_default.jpg"))
var s3 = StackSettings(); s3.overlap = 0.13
let img3 = StackRenderer.render(source: src, blurred: nil, settings: s3)!
let d3 = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(out)/feed45_overlap13.png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(d3, img3, nil); CGImageDestinationFinalize(d3)
