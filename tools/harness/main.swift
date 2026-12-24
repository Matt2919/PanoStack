import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func hsv(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
    let i = Int(h * 6) % 6, f = h * 6 - floor(h * 6)
    let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
    switch i { case 0: return (v, t, p); case 1: return (q, v, p); case 2: return (p, v, t)
    case 3: return (p, q, v); case 4: return (t, p, v); default: return (v, p, q) }
}
func writeImage(_ img: CGImage, _ path: String, _ type: UTType) {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
    CGImageDestinationFinalize(d)
}
/// Test panorama: hue sweeps 0..0.8 left to right in the sky, a dark ridge, a diagonal line, numbered markers.
func makePano(w: Int, h: Int, marks: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    for x in 0..<w {
        let (r, g, b) = hsv(Double(x) / Double(w) * 0.8, 0.55, 0.95)
        ctx.setFillColor(CGColor(colorSpace: srgb, components: [r, g, b, 1])!)
        ctx.fill(CGRect(x: x, y: 0, width: 1, height: h))
    }
    let ridge = CGMutablePath()
    ridge.move(to: .zero)
    for x in stride(from: 0, through: w, by: 8) {
        let u = Double(x) / Double(h)
        ridge.addLine(to: CGPoint(x: Double(x), y: Double(h) * (0.30 + 0.12 * sin(u * 1.7) + 0.05 * sin(u * 5.3))))
    }
    ridge.addLine(to: CGPoint(x: w, y: 0)); ridge.closeSubpath()
    ctx.addPath(ridge); ctx.setFillColor(CGColor(gray: 0.15, alpha: 1)); ctx.fillPath()
    ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(Double(h) / 60)
    ctx.move(to: CGPoint(x: 0, y: h)); ctx.addLine(to: CGPoint(x: w, y: 0)); ctx.strokePath()
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, Double(h) * 0.22, nil)
    for m in 0..<marks {
        let s = NSAttributedString(string: "\(m + 1)", attributes: [kCTFontAttributeName as NSAttributedString.Key: font,
            kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(gray: 1, alpha: 1)])
        let line = CTLineCreateWithAttributedString(s)
        ctx.textPosition = CGPoint(x: (Double(m) + 0.4) / Double(marks) * Double(w), y: Double(h) * 0.55)
        CTLineDraw(line, ctx)
    }
    return ctx.makeImage()!
}
func pixels(_ img: CGImage) -> (Int, Int, [UInt8]) {
    let w = img.width, h = img.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (w, h, buf)   // row 0 = top
}
func hue(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Double {
    let r = Double(r) / 255, g = Double(g) / 255, b = Double(b) / 255
    let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
    if d < 1e-6 { return -1 }
    var h: Double
    if mx == r { h = (g - b) / d } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
    h /= 6; if h < 0 { h += 1 }
    return h
}

let out = CommandLine.arguments[1]
var failures = 0
func check(_ ok: Bool, _ msg: String) { if !ok { failures += 1; print("  FAIL: \(msg)") } }

func finish() -> Never {
    print(failures == 0 ? "ALL CHECKS PASSED" : "\(failures) FAILURES")
    exit(failures == 0 ? 0 : 1)
}

/// Optional second argument: run only "stack", "carousel" or "video".
let group = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "all"
if group == "carousel" { checkCarousels(); finish() }
if group == "video" { await checkVideos(); finish() }

let panos: [(String, Int, Int, Int)] = [("pano_8000x1500", 8000, 1500, 8), ("pano360_12000x1200", 12000, 1200, 10), ("portrait_1200x1600", 1200, 1600, 2)]
for (name, w, h, marks) in panos {
    let raw = makePano(w: w, h: h, marks: marks)
    let jpg = "\(out)/\(name).jpg"
    writeImage(raw, jpg, .jpeg)
    let data = try! Data(contentsOf: URL(fileURLWithPath: jpg))
    guard let src = ImageLoader.decode(data) else { print("decode failed \(name)"); failures += 1; continue }
    let sc = min(1.0, 10800.0 / Double(max(w, h))); check(src.width == Int((Double(w) * sc).rounded()) && src.height == Int((Double(h) * sc).rounded()), "\(name) decoded \(src.width)x\(src.height)")
    let blur = StackRenderer.makeBlurredBackdrop(from: src)
    check(blur != nil, "\(name) blur nil")
    for format in CanvasFormat.allCases {
        for (tag, mutate) in [("seam", { (s: inout StackSettings) in s.gap = 0; s.margin = 0 }),
                              ("default", { (s: inout StackSettings) in }),
                              ("blur", { (s: inout StackSettings) in s.backdrop = .blur; s.corner = 30; s.gap = 30 }),
                              ("manual5", { (s: inout StackSettings) in s.autoStrips = false; s.strips = 5 }),
                              ("overlap15", { (s: inout StackSettings) in s.overlap = 0.15 }),
                              ("overlap15seam", { (s: inout StackSettings) in s.overlap = 0.15; s.gap = 0; s.margin = 0 }),
                              ("overlap50", { (s: inout StackSettings) in s.overlap = 0.5 })] {
            var s = StackSettings(); s.format = format; mutate(&s)
            let t0 = Date()
            guard let img = StackRenderer.render(source: src, blurred: blur, settings: s),
                  let layout = StackRenderer.layout(source: CGSize(width: src.width, height: src.height), settings: s)
            else { print("  FAIL render \(name) \(format) \(tag)"); failures += 1; continue }
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            let (W, H, px) = pixels(img)
            print("\(name) \(format.label) \(tag): \(W)x\(H) strips=\(layout.strips) \(ms)ms")
            check(W == 1080, "width \(W)")
            if let fh = format.height { check(H == fh, "height \(H) != \(fh)") } else { check(H <= CanvasFormat.maxFreeHeight, "free height \(H)") }
            // Strip rects inside canvas, equal widths, no overlap.
            for (k, d) in layout.destinations.enumerated() {
                check(d.minX >= 0 && d.maxX <= Double(W) && d.minY >= 0 && d.maxY <= Double(H), "strip \(k) out of canvas \(d)")
                if k > 0 { check(d.minY >= layout.destinations[k - 1].maxY, "strip \(k) overlaps") }
                if k > 0 && s.gap == 0 { check(d.minY == layout.destinations[k - 1].maxY, "strip \(k) not abutting") }
            }
            check(layout.sources.last!.maxX == Double(src.width), "last crop ends at \(layout.sources.last!.maxX)")
            // Order: sky hue at each strip's top-left must increase strip by strip.
            var last = -1.0
            for d in layout.destinations {
                let x = Int(d.midX), y = Int(d.minY) + 3
                let i = (y * W + x) * 4
                let hh = hue(px[i], px[i + 1], px[i + 2])
                check(hh > last, "order: hue \(hh) after \(last)")
                last = hh
            }
            if s.overlap > 0 && layout.strips > 1 {
                let S = StackRenderer.stripSourceWidth(source: CGSize(width: src.width, height: src.height),
                                                       strips: layout.strips, overlap: s.overlap)
                let want = (s.overlap * S).rounded()
                check(layout.sources.first!.minX == 0, "overlap: first crop starts at \(layout.sources.first!.minX)")
                let widths = layout.sources.map(\.width)
                check(widths.max()! - widths.min()! <= 1, "overlap: unequal widths \(widths)")
                for k in 1..<layout.strips {
                    let prev = layout.sources[k - 1], cur = layout.sources[k]
                    let shared = prev.maxX - cur.minX
                    check(abs(shared - want) <= 1, "overlap: strip \(k) shares \(shared), want \(want)")
                    // Continuity: a column inside the shared band shows the same sky in both strips.
                    let c = (cur.minX + prev.maxX) / 2
                    func skyHue(_ i: Int) -> Double {
                        let sr = layout.sources[i], d = layout.destinations[i]
                        let x = Int(d.minX + (c - sr.minX) / sr.width * d.width)
                        let j = ((Int(d.minY) + 3) * W + x) * 4
                        return hue(px[j], px[j + 1], px[j + 2])
                    }
                    let a = skyHue(k - 1), b = skyHue(k)
                    check(abs(a - b) < 0.01, "overlap: band hue \(a) vs \(b) at strip \(k)")
                }
                print("  overlap ok: \(Int(want)) px shared, widths \(Set(widths.map { Int($0) }).sorted())")
            }
            if tag.hasSuffix("seam") {
                // No background row anywhere between the first strip's top and the last strip's
                // bottom. A seam is white across the whole strip width (white numerals are not).
                let top = Int(layout.destinations.first!.minY), bottom = Int(layout.destinations.last!.maxY)
                let x0 = Int(layout.destinations[0].minX), x1 = Int(layout.destinations[0].maxX)
                var whiteRows = 0
                for y in top..<bottom {
                    let allWhite = (x0..<x1).allSatisfy { x in
                        let i = (y * W + x) * 4
                        return px[i] > 250 && px[i + 1] > 250 && px[i + 2] > 250
                    }
                    if allWhite { whiteRows += 1 }
                }
                check(whiteRows == 0, "\(whiteRows) white seam rows")
            }
            if format == .feed45 || format == .story { writeImage(img, "\(out)/out_\(name)_\(format.label.replacingOccurrences(of: ":", with: "x"))_\(tag).png", .png) }
        }
    }
}
// Real-format inputs: an iPhone-sized HEIC in Display P3, and a JPEG stored sideways with EXIF orientation 6.
let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
func encode(_ img: CGImage, _ type: UTType, _ props: [CFString: Any] = [:]) -> Data {
    let data = NSMutableData()
    let d = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, props as CFDictionary)
    precondition(CGImageDestinationFinalize(d), "encode \(type) failed")
    return data as Data
}
func spaceName(_ img: CGImage?) -> String { (img?.colorSpace?.name as String?) ?? "nil" }
func realFormat(_ name: String, _ data: Data, expectW: Int, expectH: Int, expectP3: Bool) {
    guard let src = ImageLoader.decode(data) else { print("  FAIL: \(name) decode"); failures += 1; return }
    print("\(name): decoded \(src.width)x\(src.height) space=\(spaceName(src))")
    check(src.width == expectW && abs(src.height - expectH) <= 1, "\(name) decoded size")
    var s = StackSettings()
    s.backdrop = .blur
    guard let img = StackRenderer.render(source: src, blurred: StackRenderer.makeBlurredBackdrop(from: src), settings: s),
          let layout = StackRenderer.layout(source: CGSize(width: src.width, height: src.height), settings: s),
          let jpg = StackRenderer.jpegData(img),
          let back = CGImageSourceCreateWithData(jpg as CFData, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) })
    else { print("  FAIL: \(name) render/encode"); failures += 1; return }
    let profile = (CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(jpg as CFData, nil)!, 0, nil) as? [CFString: Any])?[kCGImagePropertyProfileName] as? String ?? "none"
    print("  render \(img.width)x\(img.height) strips=\(layout.strips) space=\(spaceName(img)); jpeg profile=\(profile) readback=\(spaceName(back))")
    check(img.width == 1080 && img.height == 1350, "\(name) output size")
    if expectP3 {
        check(spaceName(img) == (CGColorSpace.displayP3 as String), "\(name) render not P3")
        check(profile.contains("P3"), "\(name) jpeg lost P3 profile")
    }
    let (W, _, px) = pixels(img)
    var last = -1.0
    for d in layout.destinations {
        let i = ((Int(d.minY) + 3) * W + Int(d.midX)) * 4
        let hh = hue(px[i], px[i + 1], px[i + 2])
        check(hh > last, "\(name) order: hue \(hh) after \(last)")
        last = hh
    }
}
do {
    let sky = makePano(w: 16000, h: 3300, marks: 8)
    let ctx = CGContext(data: nil, width: 16000, height: 3300, bitsPerComponent: 8, bytesPerRow: 0, space: p3,
                        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    ctx.draw(sky, in: CGRect(x: 0, y: 0, width: 16000, height: 3300))
    let heic = encode(ctx.makeImage()!, .heic, [kCGImageDestinationLossyCompressionQuality: 0.8])
    try? heic.write(to: URL(fileURLWithPath: "\(out)/pano_16000x3300_p3.heic"))
    realFormat("heic_p3_16000x3300", heic, expectW: 10800, expectH: 2228, expectP3: true)

    let upright = makePano(w: 8000, h: 1500, marks: 8)
    let side = CGContext(data: nil, width: 1500, height: 8000, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                         bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    side.translateBy(x: 1500, y: 0)
    side.rotate(by: .pi / 2)
    side.draw(upright, in: CGRect(x: 0, y: 0, width: 8000, height: 1500))
    let jpg = encode(side.makeImage()!, .jpeg, [kCGImagePropertyOrientation: 6])
    realFormat("jpeg_exif6_stored_1500x8000", jpg, expectW: 8000, expectH: 1500, expectP3: false)
}

// Crop, continuity cues, and layouts too tight for them.
do {
    let data = try! Data(contentsOf: URL(fileURLWithPath: "\(out)/pano_8000x1500.jpg"))
    let src = ImageLoader.decode(data)!
    let thumb = ImageLoader.decode(data, maxPixels: 1600)!
    let size = CGSize(width: src.width, height: src.height)
    let (srcW, _, srcPx) = pixels(src)

    // A crop renders the same as the pre-cropped photo.
    var c = StackSettings()
    c.crop = CropInsets(left: 0.1, top: 0.15, right: 0.05, bottom: 0.2)
    var plain = c
    plain.crop = .none
    let rect = StackRenderer.cropRect(imageSize: size, crop: c.crop)
    if let a = StackRenderer.render(source: src, blurred: nil, settings: c),
       let b = StackRenderer.render(source: src.cropping(to: rect)!, blurred: nil, settings: plain) {
        check(a.width == b.width && a.height == b.height && pixels(a).2 == pixels(b).2, "crop differs from pre-cropped render")
        print("crop \(Int(rect.width))x\(Int(rect.height)): matches pre-cropped render")
    } else { check(false, "crop render nil") }
    let wild = CropInsets(left: 0.8, top: 0.7, right: 0.6, bottom: 0.9).clamped
    check(1 - wild.left - wild.right >= CropInsets.minKeep - 1e-9 && 1 - wild.top - wild.bottom >= CropInsets.minKeep - 1e-9,
          "crop clamp \(wild)")

    // Cues: each combination fits every format, stays inside the canvas, and overlaps nothing.
    func allOn(_ e: EdgeStyle, _ cn: Connector) -> ContinuityCues {
        ContinuityCues(repeatMark: .lines, edges: e, connector: cn, numbers: true, positionBars: true,
                       overviewMap: true, stagger: true, frame: true)
    }
    var combos: [(String, ContinuityCues)] = []
    for e in EdgeStyle.allCases { for cn in Connector.allCases { combos.append(("all-\(e.rawValue)-\(cn.rawValue)", allOn(e, cn))) } }
    combos += [("shade", ContinuityCues(repeatMark: .shade)), ("numbers", ContinuityCues(numbers: true)),
               ("map", ContinuityCues(overviewMap: true)), ("bars", ContinuityCues(positionBars: true)),
               ("puzzle", ContinuityCues(edges: .puzzle)), ("fade", ContinuityCues(edges: .fade))]
    func inside(_ r: CGRect, _ W: Double, _ H: Double) -> Bool { r.minX >= 0 && r.minY >= 0 && r.maxX <= W && r.maxY <= H }
    func hits(_ a: CGRect, _ b: CGRect) -> Bool { let i = a.intersection(b); return !i.isNull && i.width > 0 && i.height > 0 }
    var maxMs = 0, cases = 0
    for format in CanvasFormat.allCases {
        for (tag, cues) in combos {
            for overlap in [0.0, 0.2] {
                var s = StackSettings(); s.format = format; s.cues = cues; s.overlap = overlap
                let t0 = Date()
                guard let img = StackRenderer.render(source: src, blurred: nil, thumbnail: thumb, settings: s),
                      let l = StackRenderer.layout(source: size, settings: s)
                else { check(false, "cue render nil \(format) \(tag)"); continue }
                maxMs = max(maxMs, Int(Date().timeIntervalSince(t0) * 1000)); cases += 1
                let W = Double(img.width), H = Double(img.height)
                check(img.width == 1080 && (format.height == nil || img.height == format.height!), "\(format) \(tag) size \(img.width)x\(img.height)")
                check(l.cues == cues, "\(format) \(tag): cues dropped")
                for (k, d) in l.destinations.enumerated() {
                    check(d.minX - l.space.fringe >= 0 && d.maxX + l.space.fringe <= W && inside(d, W, H), "\(format) \(tag) strip \(k) outside \(d)")
                    for j in 0..<k { check(!hits(d, l.destinations[j]), "\(format) \(tag) strips \(j),\(k) overlap") }
                    for b in l.bars { check(!hits(d, b), "\(format) \(tag) bar over strip \(k)") }
                    if let m = l.map { check(!hits(d, m), "\(format) \(tag) map over strip \(k)") }
                }
                for b in l.bars { check(inside(b, W, H), "\(format) \(tag) bar outside"); if let m = l.map { check(!hits(b, m), "map over bar") } }
                if let m = l.map { check(inside(m, W, H), "\(format) \(tag) map outside \(m)") }
                if let f = l.frame { check(inside(f, W, H), "\(format) \(tag) frame outside \(f)") }
                if format == .free {
                    // Free's height must make room for every cue inside the margins.
                    let topY = min(l.frame?.minY ?? .infinity, l.map?.minY ?? .infinity, l.destinations[0].minY)
                    let bottomY = max(l.frame?.maxY ?? 0, l.bars.last?.maxY ?? 0, l.destinations.last!.maxY)
                    check(topY >= s.margin - 1 && bottomY <= H - s.margin + 1, "\(tag) free height leaves no room: \(topY)...\(bottomY) in \(H)")
                }
                if tag == "all-puzzle-line" && overlap == 0 && format == .feed45 {
                    writeImage(img, "\(out)/cues_puzzle_line.png", .png)
                    // The knob shows the panorama right after the strip's end; the socket is empty.
                    let (pw, _, px) = pixels(img)
                    let d0 = l.destinations[0], s0 = l.sources[0], d1 = l.destinations[1]
                    let r = min((l.destinations.map(\.height).min()!) * 0.14, 28)
                    let kx = d0.maxX + r * 1.2, ky = d0.midY - r * 0.3
                    let sx = Int(s0.minX + (kx - d0.minX) / d0.width * s0.width), sy = Int((ky - d0.minY) / d0.height * s0.height)
                    let ki = (Int(ky) * pw + Int(kx)) * 4, si = (sy * srcW + sx) * 4
                    let kh = hue(px[ki], px[ki + 1], px[ki + 2]), sh = hue(srcPx[si], srcPx[si + 1], srcPx[si + 2])
                    check(abs(kh - sh) < 0.02, "puzzle knob hue \(kh) vs panorama \(sh)")
                    let qi = (Int(d1.midY - r * 0.3) * pw + Int(d1.minX + r * 1.2)) * 4
                    // The frame's light grey (0.93 grey is about 241 in sRGB), not the sky.
                    check(px[qi] == px[qi + 1] && px[qi + 1] == px[qi + 2] && px[qi] > 230 && px[qi] < 250,
                          "puzzle socket not empty: \(px[qi]),\(px[qi + 1]),\(px[qi + 2])")
                    print("puzzle: knob hue \(String(format: "%.3f", kh)) = panorama \(String(format: "%.3f", sh)); socket shows the frame")
                }
                if tag == "fade" && overlap == 0.2 && format == .feed45 {
                    let (pw, _, px) = pixels(img)
                    let d0 = l.destinations[0]
                    let edge = (Int(d0.minY + 10) * pw + Int(d0.maxX) - 1) * 4, mid = (Int(d0.minY + 10) * pw + Int(d0.midX)) * 4
                    check(px[edge] > 245 && px[edge + 1] > 245 && px[edge + 2] > 245, "fade edge not white")
                    check(!(px[mid] > 245 && px[mid + 1] > 245 && px[mid + 2] > 245), "fade middle white")
                }
                if overlap == 0.2 && format == .feed45 && ["all-torn-arrows", "all-fade-none", "all-straight-line"].contains(tag) {
                    writeImage(img, "\(out)/cues_\(tag).png", .png)
                }
            }
        }
    }
    print("cues: \(cases) renders, slowest \(maxMs) ms")

    // Too tight: everything on, 10 manual strips, big gap and margin on 4:5. The manual
    // count drops to the most strips that fit instead of failing.
    var tight = StackSettings(); tight.autoStrips = false; tight.strips = 10
    tight.gap = 80; tight.margin = 160; tight.cues = allOn(.puzzle, .line)
    let lt = StackRenderer.layout(source: size, settings: tight)
    check(lt != nil && lt!.strips < 10 && StackRenderer.render(source: src, blurred: nil, settings: tight) != nil, "tight layout")
    if let lt { print("tight: asked 10 strips, got \(lt.strips), cues kept: \(lt.cues == tight.cues)") }

    // Cues on the dark and blurred backdrops (ink, frame colour, fade over the blur).
    let blurImage = StackRenderer.makeBlurredBackdrop(from: src)
    for backdrop in [Backdrop.black, .blur] {
        for cues in [allOn(.fade, .line), allOn(.puzzle, .arrows)] {
            var s = StackSettings(); s.backdrop = backdrop; s.cues = cues; s.overlap = 0.2
            if let img = StackRenderer.render(source: src, blurred: blurImage, thumbnail: thumb, settings: s) {
                writeImage(img, "\(out)/cues_\(backdrop.rawValue)_\(cues.edges.rawValue).png", .png)
            } else { check(false, "\(backdrop) cue render nil") }
        }
    }
}

if group == "all" {
    checkCarousels()
    await checkVideos()
}
finish()
