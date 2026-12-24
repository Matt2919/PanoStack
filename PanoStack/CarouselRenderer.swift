import CoreGraphics
import Foundation

/// How the panorama covers the row of slides.
enum SlideFit: String, CaseIterable, Identifiable, Hashable {
    /// Covers every slide edge to edge and trims what doesn't fit.
    case fill
    /// Keeps all of the panorama and shows the background around it.
    case whole

    var id: String { rawValue }
    var label: String {
        switch self {
        case .fill: "Fill slides"
        case .whole: "Whole photo"
        }
    }
}

struct CarouselSettings: Hashable {
    var shape: FrameShape = .feed45
    var autoSlides = true
    var slides = 3
    var fit: SlideFit = .fill
}

/// The slides laid side by side form one long row. Rects use a top-left origin.
struct CarouselLayout {
    let slide: CGSize
    let count: Int
    /// Where the panorama lands on the row. It is larger than the row where Fill trims it.
    let image: CGRect

    var row: CGSize { CGSize(width: slide.width * Double(count), height: slide.height) }

    /// Share of the panorama trimmed from each side and from the top and bottom each.
    var trim: (x: Double, y: Double) {
        (max(-image.minX, 0) / image.width, max(-image.minY, 0) / image.height)
    }

    /// The part of the panorama slide `k` shows, as fractions of its width.
    func range(of k: Int) -> ClosedRange<Double> {
        func fraction(_ x: Double) -> Double { min(max((x - image.minX) / image.width, 0), 1) }
        return fraction(Double(k) * slide.width)...fraction(Double(k + 1) * slide.width)
    }
}

enum CarouselRenderer {
    /// Instagram takes up to 20 slides in one post.
    static let slideCounts = 2...20

    /// The slide count whose row is closest to the panorama's shape, so the least is trimmed.
    static func bestCount(source: CGSize, shape: FrameShape) -> Int {
        let aspect = source.width / source.height
        func match(_ n: Int) -> Double {
            let row = Double(n) * shape.size.width / shape.size.height
            return min(aspect / row, row / aspect)
        }
        return slideCounts.reduce(slideCounts.lowerBound) { match($1) > match($0) ? $1 : $0 }
    }

    static func layout(source: CGSize, settings s: CarouselSettings) -> CarouselLayout {
        let n = s.autoSlides
            ? bestCount(source: source, shape: s.shape)
            : min(max(s.slides, slideCounts.lowerBound), slideCounts.upperBound)
        let slide = s.shape.size
        let row = CGRect(x: 0, y: 0, width: slide.width * Double(n), height: slide.height)
        let image: CGRect
        switch s.fit {
        case .fill:
            image = StackRenderer.aspectFill(source, in: row)
        case .whole:
            // Even edges keep JPEG's 2x2 colour blocks from smearing the photo into the background.
            func even(_ v: Double) -> Double { (v / 2).rounded() * 2 }
            let scale = min(row.width / source.width, row.height / source.height)
            let w = even(source.width * scale), h = even(source.height * scale)
            image = CGRect(x: even((row.width - w) / 2), y: even((row.height - h) / 2), width: w, height: h)
        }
        return CarouselLayout(slide: slide, count: n, image: image)
    }

    /// Renders slide `k` from the full photo; `crop` picks the part used.
    static func render(slide k: Int, source full: CGImage, blurred: CGImage?, crop: CropInsets, backdrop: Backdrop,
                       settings: CarouselSettings) -> CGImage? {
        guard let source = StackRenderer.cropped(full, to: crop) else { return nil }
        let layout = layout(source: CGSize(width: source.width, height: source.height), settings: settings)
        guard let ctx = StackRenderer.makeContext(size: layout.slide, like: source) else { return nil }
        // Each slide is a window onto the same row, so neighbours continue exactly at the seam.
        ctx.translateBy(x: -Double(k) * layout.slide.width, y: 0)
        StackRenderer.drawBackdrop(ctx, backdrop, blurred: blurred, in: CGRect(origin: .zero, size: layout.row))
        // Layout rects are top-left; CGContext has a bottom-left origin.
        ctx.draw(source, in: CGRect(x: layout.image.minX, y: layout.row.height - layout.image.maxY,
                                    width: layout.image.width, height: layout.image.height))
        return ctx.makeImage()
    }
}
