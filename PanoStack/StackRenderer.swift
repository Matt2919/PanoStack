import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Output canvas shape. Every format is 1080 px wide (Instagram's display width).
enum CanvasFormat: String, CaseIterable, Identifiable, Hashable {
    case feed45, feed34, story, free

    var id: String { rawValue }
    static let width = 1080

    var label: String {
        switch self {
        case .feed45: "4:5"
        case .feed34: "3:4"
        case .story: "9:16"
        case .free: "Free"
        }
    }

    var detail: String {
        switch self {
        case .feed45: "Feed post, 1080 × 1350. Safe everywhere."
        case .feed34: "Feed post, 1080 × 1440. Uncropped when you post from the Instagram app."
        case .story: "Story or Reel cover, 1080 × 1920."
        case .free: "No canvas: the height follows the strips. Instagram crops anything taller than its feed ratio."
        }
    }

    /// Tallest canvas Free may make (1:4), so manual strip counts on narrow photos stay sane.
    static let maxFreeHeight = 4320

    /// Fixed canvas height, or nil when the height follows the content.
    var height: Int? {
        switch self {
        case .feed45: 1350
        case .feed34: 1440
        case .story: 1920
        case .free: nil
        }
    }
}

enum Backdrop: String, CaseIterable, Identifiable, Hashable {
    case white, black, blur
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// Crop as insets from each edge, as fractions of the full photo (0 = keep everything).
struct CropInsets: Hashable {
    var left = 0.0, top = 0.0, right = 0.0, bottom = 0.0
    static let none = CropInsets()
    /// Smallest share of the photo a crop keeps on each axis.
    static let minKeep = 0.1

    /// The same crop with every inset in 0...1 and at least `minKeep` kept on each axis.
    var clamped: CropInsets {
        func fit(_ a: Double, _ b: Double) -> (Double, Double) {
            var a = min(max(a, 0), 1), b = min(max(b, 0), 1)
            let over = a + b - (1 - Self.minKeep)
            if over > 0 {
                let share = a / (a + b)
                a -= over * share
                b -= over * (1 - share)
            }
            return (a, b)
        }
        let (l, r) = fit(left, right), (t, b) = fit(top, bottom)
        return CropInsets(left: l, top: t, right: r, bottom: b)
    }
}

/// How the part two neighbouring strips share is marked.
enum RepeatMark: String, CaseIterable, Identifiable, Hashable {
    case none, shade, lines
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// Shape of the edges where the panorama wraps from one strip to the next.
enum EdgeStyle: String, CaseIterable, Identifiable, Hashable {
    case straight, fade, torn, puzzle
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// Marks beside the strips that lead the eye from the end of one strip to the next.
enum Connector: String, CaseIterable, Identifiable, Hashable {
    case none, arrows, line
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// Optional cues that show the strips are one picture. All are off by default.
struct ContinuityCues: Hashable {
    var repeatMark: RepeatMark = .none
    var edges: EdgeStyle = .straight
    var connector: Connector = .none
    var numbers = false
    var positionBars = false
    var overviewMap = false
    var stagger = false
    var frame = false
}

/// Canvas room the cues take, in output pixels. Each value is 0 while its cue is off
/// (and for a single strip), so a stack without cues lays out exactly as before.
struct CueSpace {
    var fringe = 0.0   // beside each strip: arrows, the connector line, puzzle knobs
    var pad = 0.0      // inside the frame, around everything
    var top = 0.0      // band above the strips: the overview map
    var below = 0.0    // band under each strip: its position bar
    var stagger = 0.0  // horizontal shift from the first strip to the last
    var gap: Double    // gap between strips (at least `minLineGap` with the connector line)

    static let mapHeight = 96.0, mapSpacing = 20.0
    static let barSpacing = 8.0, barHeight = 8.0, barAfter = 6.0
    static let minLineGap = 24.0

    init(settings s: StackSettings, strips n: Int) {
        gap = s.gap
        guard n > 1 else { return }
        let c = s.cues
        if c.connector != .none { fringe = 52 }
        if c.edges == .puzzle { fringe = max(fringe, 64) }
        if c.frame { pad = 20 }
        if c.overviewMap { top = Self.mapHeight + Self.mapSpacing }
        if c.positionBars { below = Self.barSpacing + Self.barHeight + Self.barAfter }
        if c.stagger { stagger = 96 }
        if c.connector == .line { gap = max(gap, Self.minLineGap) }
    }
}

struct StackSettings: Hashable {
    var format: CanvasFormat = .feed45
    var autoStrips = true
    var strips = 2
    /// Gap, margin and corner radius are in output pixels (canvas is 1080 wide).
    var gap: Double = 16
    var margin: Double = 24
    var corner: Double = 0
    /// Share of a strip's width repeated from its neighbour (0 = plain cuts).
    var overlap: Double = 0
    var backdrop: Backdrop = .white
    var crop = CropInsets()
    var cues = ContinuityCues()
}

/// Pixel rects for one rendered stack. Destination rects use a top-left origin.
struct StackLayout {
    let canvas: CGSize
    let sources: [CGRect]
    let destinations: [CGRect]
    let strips: Int
    /// Cues in effect (none for a single strip).
    let cues: ContinuityCues
    let space: CueSpace
    let bars: [CGRect]
    let map: CGRect?
    let frame: CGRect?
}

enum StackRenderer {
    static let maxStrips = 10
    /// Above half, one column would land in three strips.
    static let maxOverlap = 0.5

    /// Source width of one strip. Neighbours share `overlap` of it, so N strips cover
    /// the panorama exactly: W = N·S − (N−1)·overlap·S. With no overlap S = W / N.
    static func stripSourceWidth(source: CGSize, strips n: Int, overlap: Double) -> Double {
        source.width / (Double(n) - Double(n - 1) * clampedOverlap(overlap))
    }

    static func clampedOverlap(_ overlap: Double) -> Double {
        min(max(overlap, 0), maxOverlap)
    }

    /// Scale applied to the source so `strips` strips fit the canvas, with gaps and margins.
    /// Returns 0 when nothing fits.
    static func scale(source: CGSize, strips n: Int, settings s: StackSettings) -> Double {
        scale(source: source, strips: n, settings: s, space: CueSpace(settings: s, strips: n))
    }

    private static func scale(source: CGSize, strips n: Int, settings s: StackSettings, space c: CueSpace) -> Double {
        let stripWidth = stripSourceWidth(source: source, strips: n, overlap: s.overlap)
        let availableWidth = Double(CanvasFormat.width) - 2 * (s.margin + c.fringe + c.pad) - c.stagger
        guard availableWidth > 0, stripWidth > 0, source.height > 0 else { return 0 }
        let widthScale = availableWidth / stripWidth
        let canvasHeight = s.format.height ?? CanvasFormat.maxFreeHeight
        let availableHeight = Double(canvasHeight) - 2 * (s.margin + c.pad) - c.top
            - Double(n) * c.below - Double(n - 1) * c.gap
        guard availableHeight > 0 else { return 0 }
        return min(widthScale, availableHeight / (Double(n) * source.height))
    }

    /// The strip count that shows the panorama largest on the canvas.
    /// Free format has no height limit, so it is judged against the 4:5 canvas.
    static func bestStripCount(source: CGSize, settings: StackSettings) -> Int {
        var judged = settings
        if judged.format == .free { judged.format = .feed45 }
        var best = 1
        var bestScale = 0.0
        for n in 1...maxStrips {
            // One strip is judged with the room cues need for two, so turning a cue on
            // doesn't tip the choice to a single strip just because it then has no cues.
            let space = CueSpace(settings: judged, strips: max(n, 2))
            let sc = scale(source: source, strips: n, settings: judged, space: space)
            if sc > bestScale + 1e-9 {
                best = n
                bestScale = sc
            }
        }
        return best
    }

    static func stripCount(source: CGSize, settings: StackSettings) -> Int {
        if settings.autoStrips { return bestStripCount(source: source, settings: settings) }
        // A manual count that doesn't fit the canvas drops to the largest that does.
        var n = min(max(settings.strips, 1), maxStrips)
        while n > 1 && scale(source: source, strips: n, settings: settings) <= 0 { n -= 1 }
        return n
    }

    /// Pixel rect a crop keeps from an image of `size`.
    static func cropRect(imageSize size: CGSize, crop: CropInsets) -> CGRect {
        let c = crop.clamped
        let x0 = (c.left * size.width).rounded(), x1 = ((1 - c.right) * size.width).rounded()
        let y0 = (c.top * size.height).rounded(), y1 = ((1 - c.bottom) * size.height).rounded()
        return CGRect(x: x0, y: y0, width: max(x1 - x0, 1), height: max(y1 - y0, 1))
    }

    static func layout(source: CGSize, settings s: StackSettings) -> StackLayout? {
        let n = stripCount(source: source, settings: s)
        let space = CueSpace(settings: s, strips: n)
        let sc = scale(source: source, strips: n, settings: s, space: space)
        guard sc > 0 else { return nil }

        // Source crops: equal-width integer columns. Neighbours share the overlap; the
        // first strip starts at 0 and the last ends exactly at the right edge.
        let sourceWidth = Int(source.width.rounded())
        let sourceHeight = Int(source.height.rounded())
        let stripSource = stripSourceWidth(source: source, strips: n, overlap: s.overlap)
        let step = stripSource * (1 - clampedOverlap(s.overlap))
        let sources = (0..<n).map { k -> CGRect in
            let x0 = k == 0 ? 0 : Int((Double(k) * step).rounded())
            let x1 = k == n - 1 ? sourceWidth : min(Int((Double(k) * step + stripSource).rounded()), sourceWidth)
            return CGRect(x: x0, y: 0, width: x1 - x0, height: sourceHeight)
        }

        // Edges snap to even pixels: JPEG stores colour per 2x2 block, so an edge on an
        // odd row smears one row of colour across it (here and in Instagram's re-encode).
        func even(_ v: Double) -> Double { (v / 2).rounded() * 2 }
        let canvasWidth = Double(CanvasFormat.width)
        let stripHeight = source.height * sc
        let stripWidth = min(even(stripSource * sc), canvasWidth)
        let contentHeight = 2 * space.pad + space.top + Double(n) * stripHeight
            + Double(n) * space.below + Double(n - 1) * space.gap
        let canvasHeight = Double(s.format.height ?? Int(even(contentHeight + 2 * s.margin)))
        let blockWidth = stripWidth + space.stagger
        let x = even((canvasWidth - blockWidth) / 2)
        let top = (canvasHeight - contentHeight) / 2
        let stripsTop = top + space.pad + space.top

        // Edges come from one expression so strips abut exactly when the gap is 0.
        let destinations = (0..<n).map { k -> CGRect in
            let kd = Double(k)
            let dx = n > 1 ? even(kd * space.stagger / Double(n - 1)) : 0
            let y0 = even(stripsTop + kd * stripHeight + kd * (space.below + space.gap))
            let y1 = even(stripsTop + (kd + 1) * stripHeight + kd * (space.below + space.gap))
            return CGRect(x: x + dx, y: y0, width: stripWidth, height: y1 - y0)
        }

        let bars = space.below > 0
            ? destinations.map {
                CGRect(x: $0.minX, y: $0.maxY + CueSpace.barSpacing, width: $0.width, height: CueSpace.barHeight)
            }
            : []
        var map: CGRect?
        if space.top > 0 {
            var w = CueSpace.mapHeight * source.width / source.height, h = CueSpace.mapHeight
            if w > blockWidth { w = blockWidth; h = w * source.height / source.width }
            map = CGRect(x: even((canvasWidth - w) / 2), y: even(top + space.pad + (CueSpace.mapHeight - h) / 2),
                         width: even(w), height: max(even(h), 2))
        }
        let frame = space.pad > 0
            ? CGRect(x: x - space.fringe - space.pad, y: top,
                     width: blockWidth + 2 * (space.fringe + space.pad), height: contentHeight)
            : nil
        return StackLayout(canvas: CGSize(width: canvasWidth, height: canvasHeight),
                           sources: sources, destinations: destinations, strips: n,
                           cues: n > 1 ? s.cues : ContinuityCues(), space: space,
                           bars: bars, map: map, frame: frame)
    }

    /// Renders the stacked image from the full photo; `settings.crop` picks the part used.
    /// `blurred` is the pre-blurred backdrop for `.blur`. `thumbnail` is a small copy of
    /// the full photo for the overview map (the photo itself is used without one).
    static func render(source full: CGImage, blurred: CGImage?, thumbnail: CGImage? = nil,
                       settings s: StackSettings) -> CGImage? {
        guard let source = cropped(full, to: s.crop) else { return nil }
        let size = CGSize(width: source.width, height: source.height)
        guard let layout = layout(source: size, settings: s) else { return nil }
        let w = Int(layout.canvas.width), h = Int(layout.canvas.height)
        guard let ctx = makeContext(size: layout.canvas, like: source) else { return nil }
        drawBackdrop(ctx, s.backdrop, blurred: blurred, in: CGRect(x: 0, y: 0, width: w, height: h))

        // CGContext has a bottom-left origin; layout rects are top-left.
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: Double(h))
        let cues = layout.cues
        let ink = cueInk(s.backdrop, frame: cues.frame)

        if let frame = layout.frame {
            ctx.setFillColor(frameColor(s.backdrop))
            ctx.addPath(CGPath(roundedRect: frame.applying(flip), cornerWidth: 28, cornerHeight: 28, transform: nil))
            ctx.fillPath()
        }
        if let map = layout.map {
            let thumb = thumbnail.flatMap {
                $0.cropping(to: cropRect(imageSize: CGSize(width: $0.width, height: $0.height), crop: s.crop))
            } ?? source
            drawMap(ctx, map: map.applying(flip), image: thumb, layout: layout, sourceWidth: size.width)
        }

        let n = layout.strips
        let knobRadius = min((layout.destinations.map(\.height).min() ?? 0) * 0.14, 28)
        for (k, (src, dst)) in zip(layout.sources, layout.destinations).enumerated() {
            guard let strip = source.cropping(to: src) else { continue }
            let rect = dst.applying(flip)
            ctx.saveGState()
            if s.corner > 0 {
                let r = min(s.corner, rect.height / 2, rect.width / 2)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.clip()
            }
            let wrapsIn = k > 0, wrapsOut = k < n - 1
            switch cues.edges {
            case .straight:
                break
            case .fade:
                let fade = min(max(clampedOverlap(s.overlap) * dst.width, dst.width * 0.08), dst.width * 0.35)
                if let mask = fadeMask(width: Int(dst.width), left: wrapsIn ? fade : 0, right: wrapsOut ? fade : 0) {
                    ctx.clip(to: rect, mask: mask)
                }
            case .torn:
                ctx.addPath(tornPath(dst, seamIn: wrapsIn ? k - 1 : nil, seamOut: wrapsOut ? k : nil, transform: flip))
                ctx.clip()
            case .puzzle:
                if wrapsIn {
                    ctx.addRect(rect)
                    ctx.addPath(tabPath(edge: dst.minX, midY: dst.midY, r: knobRadius, transform: flip))
                    ctx.clip(using: .evenOdd)
                }
            }
            ctx.draw(strip, in: rect)
            ctx.restoreGState()

            // Puzzle knob: the next part of the panorama sticks out of the strip's end.
            if cues.edges == .puzzle && wrapsOut {
                let scaleX = dst.width / src.width
                let reach = tabReach(knobRadius) + 2
                let extra = min((reach / scaleX).rounded(.up), size.width - src.maxX)
                let srcExt = CGRect(x: src.minX, y: src.minY, width: src.width + extra, height: src.height)
                if extra > 0, let ext = source.cropping(to: srcExt) {
                    let dstExt = CGRect(x: dst.minX, y: dst.minY, width: srcExt.width * scaleX, height: dst.height)
                    ctx.saveGState()
                    ctx.addPath(tabPath(edge: dst.maxX, midY: dst.midY, r: knobRadius, transform: flip))
                    ctx.clip()
                    ctx.draw(ext, in: dstExt.applying(flip))
                    ctx.restoreGState()
                }
            }
        }

        if cues.repeatMark != .none { drawRepeatMarks(ctx, layout: layout, style: cues.repeatMark, flip: flip) }
        if cues.numbers {
            for (k, dst) in layout.destinations.enumerated() {
                drawBadge(ctx, text: "\(k + 1)/\(n)", at: CGPoint(x: dst.minX + 20, y: dst.minY + 20),
                          fontSize: min(max(dst.height * 0.1, 16), 30), flip: flip)
            }
        }
        for (k, bar) in layout.bars.enumerated() {
            let src = layout.sources[k]
            let track = bar.applying(flip)
            ctx.setFillColor(ink.copy(alpha: 0.2)!)
            ctx.addPath(CGPath(roundedRect: track, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.fillPath()
            let fill = CGRect(x: bar.minX + src.minX / size.width * bar.width, y: bar.minY,
                              width: src.width / size.width * bar.width, height: bar.height).applying(flip)
            ctx.setFillColor(ink.copy(alpha: 0.85)!)
            ctx.addPath(CGPath(roundedRect: fill, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.fillPath()
        }
        switch cues.connector {
        case .none: break
        case .arrows: drawWrapArrows(ctx, layout: layout, ink: ink, flip: flip)
        case .line: drawWrapLines(ctx, layout: layout, ink: ink, flip: flip)
        }
        return ctx.makeImage()
    }

    // MARK: Shared by every post type

    /// The part of the photo a crop keeps.
    static func cropped(_ image: CGImage, to crop: CropInsets) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let rect = cropRect(imageSize: size, crop: crop)
        return rect.size == size ? image : image.cropping(to: rect)
    }

    /// Bitmap in the photo's colour space (Display P3 for iPhone shots), or sRGB.
    static func makeContext(size: CGSize, like image: CGImage) -> CGContext? {
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
        }
        let ctx = context(outputColorSpace(for: image)) ?? context(CGColorSpace(name: CGColorSpace.sRGB)!)
        ctx?.interpolationQuality = .high
        return ctx
    }

    static func drawBackdrop(_ ctx: CGContext, _ backdrop: Backdrop, blurred: CGImage?, in rect: CGRect) {
        ctx.setFillColor(CGColor(gray: backdrop == .white ? 1 : 0, alpha: 1))
        ctx.fill(rect)
        guard backdrop == .blur, let blurred else { return }
        ctx.draw(blurred, in: aspectFill(CGSize(width: blurred.width, height: blurred.height), in: rect))
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.2))
        ctx.fill(rect)
    }

    // MARK: Cue drawing

    /// Colour for marks drawn on the backdrop (or on the frame when there is one).
    private static func cueInk(_ backdrop: Backdrop, frame: Bool) -> CGColor {
        let darkInk = backdrop == .white || (frame && backdrop == .blur)
        return CGColor(gray: darkInk ? 0.18 : 0.96, alpha: 1)
    }

    private static func frameColor(_ backdrop: Backdrop) -> CGColor {
        switch backdrop {
        case .white: CGColor(gray: 0.93, alpha: 1)
        case .black: CGColor(gray: 0.17, alpha: 1)
        case .blur: CGColor(gray: 1, alpha: 0.82)
        }
    }

    /// Where the wrap marks sit on a strip: low on the strip a row ends, high on the next.
    private static func wrapOutY(_ d: CGRect) -> Double { d.maxY - d.height * 0.25 }
    private static func wrapInY(_ d: CGRect) -> Double { d.minY + d.height * 0.25 }

    /// Horizontal fade mask, 1 px tall (stretched to the strip), for `.fade` edges.
    private static func fadeMask(width: Int, left: Double, right: Double) -> CGImage? {
        guard width > 0,
              let m = CGContext(data: nil, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = m.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        for x in 0..<width {
            let fx = Double(x) + 0.5
            var v = 1.0
            if left > 0 { v = min(v, fx / left) }
            if right > 0 { v = min(v, (Double(width) - fx) / right) }
            v = min(max(v, 0), 1)
            data[x] = UInt8((v * v * (3 - 2 * v) * 255).rounded())
        }
        return m.makeImage()
    }

    /// Jag depths (0...1) for the torn edge of one seam: the same list cuts the end of
    /// one strip and, inverted, the start of the next, so the two edges fit together.
    private static func tornDepths(seam: Int, count: Int) -> [Double] {
        var state = UInt64(seam + 1) &* 0x9E37_79B9_7F4A_7C15
        return (0...count).map { i in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let r = Double(state >> 11) / Double(1 << 53)
            return i % 2 == 0 ? 0.55 + 0.45 * r : 0.45 * r
        }
    }

    private static func tornPath(_ d: CGRect, seamIn: Int?, seamOut: Int?, transform: CGAffineTransform) -> CGPath {
        let depth = min(14, d.width * 0.03)
        let count = max(8, Int(d.height / 18))
        func y(_ i: Int) -> Double { d.minY + Double(i) * d.height / Double(count) }
        var points: [CGPoint] = []
        if let seamOut {
            let r = tornDepths(seam: seamOut, count: count)
            points += (0...count).map { CGPoint(x: d.maxX - depth * r[$0], y: y($0)) }
        } else {
            points += [CGPoint(x: d.maxX, y: d.minY), CGPoint(x: d.maxX, y: d.maxY)]
        }
        if let seamIn {
            let r = tornDepths(seam: seamIn, count: count)
            points += (0...count).reversed().map { CGPoint(x: d.minX + depth * (1 - r[$0]), y: y($0)) }
        } else {
            points += [CGPoint(x: d.minX, y: d.maxY), CGPoint(x: d.minX, y: d.minY)]
        }
        let path = CGMutablePath()
        path.addLines(between: points, transform: transform)
        path.closeSubpath()
        return path
    }

    /// Puzzle tab sticking out right of the line x = `edge`: a short neck and a round head.
    /// The same shape is the knob on one strip's end and the socket in the next strip's start.
    private static func tabPath(edge: Double, midY: Double, r: Double, transform: CGAffineTransform) -> CGPath {
        let neckHalf = 0.45 * r, neck = 0.3 * r
        let reach = (r * r - neckHalf * neckHalf).squareRoot()
        let center = CGPoint(x: edge + neck + reach, y: midY)
        let a = atan2(neckHalf, -reach)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: edge, y: midY - neckHalf), transform: transform)
        path.addLine(to: CGPoint(x: edge + neck, y: midY - neckHalf), transform: transform)
        path.addArc(center: center, radius: r, startAngle: -a, endAngle: a, clockwise: false, transform: transform)
        path.addLine(to: CGPoint(x: edge, y: midY + neckHalf), transform: transform)
        path.closeSubpath()
        return path
    }

    private static func tabReach(_ r: Double) -> Double {
        0.3 * r + (r * r - 0.2025 * r * r).squareRoot() + r
    }

    /// Small copy of the panorama with each strip's span marked, like the app's preview.
    private static func drawMap(_ ctx: CGContext, map: CGRect, image: CGImage, layout: StackLayout,
                                sourceWidth: Double) {
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: map, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.clip()
        ctx.draw(image, in: map)
        func x(_ sx: Double) -> Double { map.minX + sx / sourceWidth * map.width }
        for k in 1..<max(layout.strips, 1) {
            let start = x(layout.sources[k].minX), end = x(layout.sources[k - 1].maxX)
            if end - start >= 1 {
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.4))
                ctx.fill(CGRect(x: start, y: map.minY, width: end - start, height: map.height))
            }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.setShadow(offset: .zero, blur: 2, color: CGColor(gray: 0, alpha: 0.6))
            for lineX in Set([start, end]) {
                ctx.fill(CGRect(x: lineX - 1, y: map.minY, width: 2, height: map.height))
            }
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
        }
        ctx.restoreGState()
        for (k, src) in layout.sources.enumerated() {
            let cx = (x(src.minX) + x(src.maxX)) / 2
            drawBadgeCG(ctx, text: "\(k + 1)", center: CGPoint(x: cx, y: map.maxY - 16), fontSize: 15)
        }
    }

    /// Shades or outlines the repeated part where two strips share columns.
    private static func drawRepeatMarks(_ ctx: CGContext, layout: StackLayout, style: RepeatMark,
                                        flip: CGAffineTransform) {
        for k in 0..<(layout.strips - 1) {
            let a = layout.sources[k + 1].minX, b = layout.sources[k].maxX
            guard b > a else { continue }
            let s0 = layout.sources[k], d0 = layout.destinations[k]
            let s1 = layout.sources[k + 1], d1 = layout.destinations[k + 1]
            let repeatStart = d0.minX + (a - s0.minX) / s0.width * d0.width  // in strip k
            let newStart = d1.minX + (b - s1.minX) / s1.width * d1.width     // in strip k + 1
            ctx.saveGState()
            switch style {
            case .none:
                break
            case .shade:
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.4))
                ctx.fill(CGRect(x: d1.minX, y: d1.minY, width: newStart - d1.minX, height: d1.height).applying(flip))
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.9))
                ctx.fill(CGRect(x: newStart - 1, y: d1.minY, width: 2, height: d1.height).applying(flip))
            case .lines:
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
                ctx.setLineWidth(3)
                ctx.setLineDash(phase: 0, lengths: [12, 8])
                ctx.setShadow(offset: .zero, blur: 3, color: CGColor(gray: 0, alpha: 0.7))
                for (lineX, d) in [(repeatStart, d0), (newStart, d1)] {
                    ctx.move(to: CGPoint(x: lineX, y: d.minY).applying(flip))
                    ctx.addLine(to: CGPoint(x: lineX, y: d.maxY).applying(flip))
                }
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
    }

    /// Bent arrows in the fringes, like a text editor's line-wrap marks: one where a strip
    /// ends, one where the next begins.
    private static func drawWrapArrows(_ ctx: CGContext, layout: StackLayout, ink: CGColor, flip: CGAffineTransform) {
        let g = 32.0
        ctx.saveGState()
        ctx.setStrokeColor(ink)
        ctx.setFillColor(ink)
        ctx.setLineWidth(5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for k in 0..<(layout.strips - 1) {
            let d0 = layout.destinations[k], d1 = layout.destinations[k + 1]
            // End of strip k: down, then back left.
            let ax = d0.maxX + 10, ay = wrapOutY(d0)
            strokeArrow(ctx, [CGPoint(x: ax + g * 0.75, y: ay - g * 0.55), CGPoint(x: ax + g * 0.75, y: ay + g * 0.25),
                              CGPoint(x: ax, y: ay + g * 0.25)], flip: flip)
            // Start of strip k + 1: down, then right into the strip.
            let bx = d1.minX - 10 - g, by = wrapInY(d1)
            strokeArrow(ctx, [CGPoint(x: bx + g * 0.25, y: by - g * 0.55), CGPoint(x: bx + g * 0.25, y: by + g * 0.25),
                              CGPoint(x: bx + g, y: by + g * 0.25)], flip: flip)
        }
        ctx.restoreGState()
    }

    /// A line from the end of each strip, around through the gap, into the start of the next.
    private static func drawWrapLines(_ ctx: CGContext, layout: StackLayout, ink: CGColor, flip: CGAffineTransform) {
        ctx.saveGState()
        ctx.setStrokeColor(ink)
        ctx.setFillColor(ink)
        ctx.setLineWidth(4.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for k in 0..<(layout.strips - 1) {
            let d0 = layout.destinations[k], d1 = layout.destinations[k + 1]
            let y0 = wrapOutY(d0), y1 = wrapInY(d1)
            let right = d0.maxX + 26, left = d1.minX - 26
            let gapY = d0.maxY + layout.space.below + layout.space.gap / 2
            let points = [CGPoint(x: d0.maxX + 8, y: y0), CGPoint(x: right, y: y0), CGPoint(x: right, y: gapY),
                          CGPoint(x: left, y: gapY), CGPoint(x: left, y: y1), CGPoint(x: d1.minX - 5, y: y1)]
            ctx.fillEllipse(in: CGRect(x: points[0].x - 5, y: y0 - 5, width: 10, height: 10).applying(flip))
            let path = CGMutablePath()
            path.move(to: points[0], transform: flip)
            for i in 1..<(points.count - 1) {
                let radius = min(10, layout.space.gap / 2)
                path.addArc(tangent1End: points[i], tangent2End: points[i + 1], radius: radius, transform: flip)
            }
            path.addLine(to: points[points.count - 1], transform: flip)
            ctx.saveGState()
            ctx.setLineDash(phase: 0, lengths: [12, 8])
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
            arrowHead(ctx, tip: points[points.count - 1], from: points[points.count - 2], flip: flip)
        }
        ctx.restoreGState()
    }

    private static func strokeArrow(_ ctx: CGContext, _ points: [CGPoint], flip: CGAffineTransform) {
        let path = CGMutablePath()
        path.addLines(between: points, transform: flip)
        ctx.addPath(path)
        ctx.strokePath()
        arrowHead(ctx, tip: points[points.count - 1], from: points[points.count - 2], flip: flip)
    }

    private static func arrowHead(_ ctx: CGContext, tip: CGPoint, from: CGPoint, flip: CGAffineTransform) {
        let angle = atan2(tip.y - from.y, tip.x - from.x), len = 16.0, spread = 0.5
        let p1 = CGPoint(x: tip.x - len * cos(angle - spread), y: tip.y - len * sin(angle - spread))
        let p2 = CGPoint(x: tip.x - len * cos(angle + spread), y: tip.y - len * sin(angle + spread))
        let path = CGMutablePath()
        path.addLines(between: [tip, p1, p2], transform: flip)
        path.closeSubpath()
        ctx.addPath(path)
        ctx.fillPath()
    }

    /// "2/3"-style pill whose top-left corner is at `origin` (layout coordinates).
    private static func drawBadge(_ ctx: CGContext, text: String, at origin: CGPoint, fontSize: Double,
                                  flip: CGAffineTransform) {
        let line = badgeLine(text, fontSize: fontSize)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let pill = CGRect(x: origin.x, y: origin.y, width: width + fontSize * 0.9, height: fontSize * 1.5)
        drawBadgeCG(ctx, text: text, center: CGPoint(x: pill.midX, y: pill.midY).applying(flip), fontSize: fontSize)
    }

    /// Pill centred on `center` (context coordinates).
    private static func drawBadgeCG(_ ctx: CGContext, text: String, center: CGPoint, fontSize: Double) {
        let line = badgeLine(text, fontSize: fontSize)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let pw = width + fontSize * 0.9, ph = fontSize * 1.5
        let pill = CGRect(x: center.x - pw / 2, y: center.y - ph / 2, width: pw, height: ph)
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.6))
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: ph / 2, cornerHeight: ph / 2, transform: nil))
        ctx.fillPath()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: pill.midX - width / 2, y: pill.midY - (ascent - descent) / 2)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func badgeLine(_ text: String, fontSize: Double) -> CTLine {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    /// Small, heavily blurred copy of the panorama for the blur backdrop.
    static func makeBlurredBackdrop(from source: CGImage) -> CGImage? {
        let input = CIImage(cgImage: source)
        let target = 320.0
        let factor = target / max(input.extent.width, input.extent.height)
        let small = input.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        let extent = small.extent
        let blurred = small.clampedToExtent()
            .applyingGaussianBlur(sigma: 14)
            .cropped(to: extent)
        return CIContext(options: nil).createCGImage(blurred, from: extent,
                                                    format: .RGBA8, colorSpace: outputColorSpace(for: source))
    }

    static func jpegData(_ image: CGImage, quality: Double = 0.95) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    private static func outputColorSpace(for image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb, space.supportsOutput { return space }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    static func aspectFill(_ size: CGSize, in rect: CGRect) -> CGRect {
        let sc = max(rect.width / size.width, rect.height / size.height)
        let w = size.width * sc, h = size.height * sc
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }
}

enum ImageLoader {
    /// Decodes image data upright and no larger than `maxPixels` on the long side,
    /// so 16k-wide panoramas never decode at full size.
    static func decode(_ data: Data, maxPixels: Int = 10_800) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }
}
