import AVFoundation
import CoreGraphics
import Foundation

// Checks for the carousel slides and the panning video. main.swift calls these.

func size(_ img: CGImage) -> CGSize { CGSize(width: img.width, height: img.height) }

/// Mean difference per channel, 0...255.
func meanDiff(_ a: CGImage, _ b: CGImage) -> Double {
    let (wa, ha, pa) = pixels(a), (wb, hb, pb) = pixels(b)
    guard wa == wb, ha == hb else { return .infinity }
    var sum = 0
    for i in 0..<pa.count where i % 4 != 3 { sum += abs(Int(pa[i]) - Int(pb[i])) }
    return Double(sum) / Double(wa * ha * 3)
}

func sideBySide(_ images: [CGImage]) -> CGImage {
    let w = images[0].width, h = images[0].height
    let ctx = CGContext(data: nil, width: w * images.count, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: images[0].colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    for (k, image) in images.enumerated() { ctx.draw(image, in: CGRect(x: k * w, y: 0, width: w, height: h)) }
    return ctx.makeImage()!
}

/// `part` of `source` (fractions of the photo) scaled to `size`, drawn in one piece.
func reference(_ source: CGImage, _ part: CGRect, _ size: CGSize) -> CGImage {
    let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                        space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    ctx.interpolationQuality = .high
    let w = size.width / part.width, h = size.height / part.height
    ctx.draw(source, in: CGRect(x: -part.minX * w, y: size.height - h + part.minY * h, width: w, height: h))
    return ctx.makeImage()!
}

func slides(_ source: CGImage, _ s: CarouselSettings, crop: CropInsets = .none, backdrop: Backdrop = .white) -> [CGImage] {
    let layout = CarouselRenderer.layout(source: StackRenderer.cropRect(imageSize: size(source), crop: crop).size, settings: s)
    return (0..<layout.count).compactMap {
        CarouselRenderer.render(slide: $0, source: source, blurred: nil, crop: crop, backdrop: backdrop, settings: s)
    }
}

func checkCarousel(_ name: String, _ source: CGImage) {
    for shape in FrameShape.slides {
        for fit in SlideFit.allCases {
            for manual in [nil, 2, 5] as [Int?] {
                var s = CarouselSettings()
                s.shape = shape
                s.fit = fit
                if let manual { s.autoSlides = false; s.slides = manual }
                let layout = CarouselRenderer.layout(source: size(source), settings: s)
                let id = "\(name) carousel \(shape.label) \(fit.label) \(manual.map(String.init) ?? "auto")"
                let made = slides(source, s)
                check(made.count == layout.count && layout.count == manual ?? layout.count, "\(id): \(made.count) slides")
                check(made.allSatisfy { size($0) == shape.size }, "\(id): slide size")
                // Joined up, the slides must match the panorama drawn once across the whole row.
                let row = sideBySide(made), r = layout.image
                let shown = CGRect(origin: .zero, size: layout.row).intersection(r)
                let part = CGRect(x: (shown.minX - r.minX) / r.width, y: (shown.minY - r.minY) / r.height,
                                  width: shown.width / r.width, height: shown.height / r.height)
                let diff = meanDiff(row.cropping(to: shown)!, reference(source, part, shown.size))
                check(diff < 0.6, "\(id): differs from one piece by \(diff)")
                check(abs(r.width / r.height - size(source).width / size(source).height) < 0.02 * r.width / r.height,
                      "\(id): stretched")
                switch fit {
                case .fill:
                    check(shown.size == layout.row, "\(id): background shows")
                case .whole:
                    check(shown == r, "\(id): photo trimmed")
                    let (w, h, px) = pixels(row)
                    if r.minY >= 2 { check(px[(1 * w + w / 2) * 4] == 255 && px[((h - 2) * w + w / 2) * 4] == 255, "\(id): bars not white") }
                }
            }
        }
        let best = CarouselRenderer.bestCount(source: size(source), shape: shape)
        func trimmed(_ n: Int) -> Double {
            var s = CarouselSettings(shape: shape, autoSlides: false)
            s.slides = n
            let layout = CarouselRenderer.layout(source: size(source), settings: s)
            return 1 - layout.row.width * layout.row.height / (layout.image.width * layout.image.height)
        }
        check(CarouselRenderer.slideCounts.allSatisfy { trimmed(best) <= trimmed($0) + 1e-9 }, "\(name) \(shape.label): auto count trims more than it has to")
        print("  carousel \(shape.label): auto \(best) slides, trims \(Int((trimmed(best) * 100).rounded()))%")
    }
    let crop = CropInsets(left: 0.1, top: 0.2, right: 0.25, bottom: 0.05)
    let cut = source.cropping(to: StackRenderer.cropRect(imageSize: size(source), crop: crop))!
    let a = slides(source, CarouselSettings(), crop: crop), b = slides(cut, CarouselSettings())
    check(a.count == b.count && zip(a, b).allSatisfy { meanDiff($0, $1) == 0 }, "\(name) carousel: crop differs from a pre-cropped photo")
}

func checkPanPlans() {
    for direction in PanDirection.allCases {
        for seconds in [3.0, 10, 30] {
            let plan = PanVideo.plan(source: CGSize(width: 8000, height: 1500),
                                     settings: PanSettings(direction: direction, seconds: seconds))
            let id = "pan \(direction.label) \(Int(seconds)) s"
            let p = (0...Int(seconds * 30)).map { plan.progress(at: Double($0) / 30) }
            check(p.allSatisfy { $0 >= 0 && $0 <= 1 }, "\(id): leaves the photo")
            let (first, last) = direction == .left ? (1.0, 0.0) : direction == .right ? (0.0, 1.0) : (0.0, 0.0)
            check(abs(p.first! - first) < 1e-9 && abs(p.last! - last) < 1e-9, "\(id): ends at \(p.first!), \(p.last!)")
            check(p.max()! > 0.999 && p.min()! < 0.001, "\(id): misses an end")
            let steps = zip(p.dropFirst(), p).map { $0 - $1 }
            if direction != .loop {
                check(steps.allSatisfy { direction == .right ? $0 >= -1e-12 : $0 <= 1e-12 }, "\(id): backtracks")
            }
            let top = steps.map(abs).max()!
            check(zip(steps.dropFirst(), steps).allSatisfy { abs($0 - $1) < top * 0.35 }, "\(id): jerks")
        }
    }
}

func checkVideo(_ name: String, _ source: CGImage, _ settings: PanSettings, crop: CropInsets = .none, dir: String) async {
    let url = URL(fileURLWithPath: "\(dir)/\(name).mp4")
    try? FileManager.default.removeItem(at: url)
    do {
        let began = Date()
        try await PanVideo.write(source: source, crop: crop, settings: settings, to: url) { _ in }
        let took = Date().timeIntervalSince(began)
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return check(false, "\(name): no video track") }
        let (natural, rate) = try await track.load(.naturalSize, .nominalFrameRate)
        let duration = try await asset.load(.duration).seconds
        check(natural == settings.shape.size, "\(name): size \(natural)")
        check(abs(duration - settings.seconds) < 0.02 && abs(rate - 30) < 0.1, "\(name): \(duration) s at \(rate) fps")
        let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0

        let grabber = AVAssetImageGenerator(asset: asset)
        grabber.requestedTimeToleranceBefore = .zero
        grabber.requestedTimeToleranceAfter = .zero
        let rect = StackRenderer.cropRect(imageSize: size(source), crop: crop)
        let plan = PanVideo.plan(source: rect.size, settings: settings)
        var worst = 0.0
        for share in [0, 0.2, 0.5, 0.8, 0.99] {
            let time = (settings.seconds * share * 30).rounded() / 30
            let frame = try await grabber.image(at: CMTime(value: Int64((time * 30).rounded()), timescale: 30)).image
            let o = plan.offset(at: time)
            let part = CGRect(x: (rect.minX + o.x / plan.image.width * rect.width) / size(source).width,
                              y: (rect.minY + o.y / plan.image.height * rect.height) / size(source).height,
                              width: plan.frame.width / plan.image.width * rect.width / size(source).width,
                              height: plan.frame.height / plan.image.height * rect.height / size(source).height)
            let diff = meanDiff(frame, reference(source, part, plan.frame))
            worst = max(worst, diff)
            check(diff < 6, "\(name): frame at \(time) s differs by \(diff)")
        }
        print(String(format: "  video %@: %.1f s written in %.1f s, %.1f MB, worst frame diff %.2f", name, duration, took, Double(bytes) / 1e6, worst))
    } catch {
        check(false, "\(name): \(error)")
    }
}

func checkVideoCancel(_ source: CGImage, dir: String) async {
    let url = URL(fileURLWithPath: "\(dir)/cancelled.mp4")
    let task = Task.detached { try await PanVideo.write(source: source, crop: .none, settings: PanSettings(seconds: 30), to: url) { _ in } }
    try? await Task.sleep(for: .milliseconds(300))
    let began = Date()
    task.cancel()
    let result = await task.result
    if case .success = result { check(false, "cancel: the video finished") }
    check(Date().timeIntervalSince(began) < 1, "cancel: slow to stop")
    check(!FileManager.default.fileExists(atPath: url.path), "cancel: left a file behind")
}

func checkCarousels() {
    let wide = makePano(w: 8000, h: 1500, marks: 8)
    checkCarousel("pano_8000x1500", wide)
    checkCarousel("pano360_12000x1200", makePano(w: 12000, h: 1200, marks: 10))
    checkCarousel("portrait_1200x1600", makePano(w: 1200, h: 1600, marks: 2))
    for (k, slide) in slides(wide, CarouselSettings()).enumerated() { writeImage(slide, "\(out)/slide-\(k + 1).jpg", .jpeg) }
}

func checkVideos() async {
    checkPanPlans()
    check(!PanVideo.plan(source: CGSize(width: 1000, height: 1700), settings: PanSettings()).canPan, "narrow photo can pan")
    let wide = makePano(w: 8000, h: 1500, marks: 8)
    // The largest size the app decodes, in an iPhone photo's colour space.
    let ctx = CGContext(data: nil, width: 10800, height: 2228, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    ctx.draw(wide, in: CGRect(x: 0, y: 0, width: 10800, height: 2228))
    await checkVideo("phone_p3_9x16", ctx.makeImage()!, PanSettings(seconds: 6), dir: out)
    await checkVideo("wide_4x5_left_cropped", wide, PanSettings(shape: .feed45, direction: .left, seconds: 4),
                     crop: CropInsets(left: 0.1, top: 0.2, right: 0.2, bottom: 0.1), dir: out)
    await checkVideo("wide_3x4_loop", wide, PanSettings(shape: .feed34, direction: .loop, seconds: 5), dir: out)
    await checkVideoCancel(wide, dir: out)
}
