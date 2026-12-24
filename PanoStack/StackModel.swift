import Observation
import Photos
import PhotosUI
import SwiftUI

/// Everything that decides what a render produces.
struct RenderJob: Hashable {
    enum Kind: Hashable {
        case stack(StackSettings)
        case carousel(CarouselSettings, CropInsets, Backdrop)
        case video(PanSettings, CropInsets)
    }

    let source: UUID
    let kind: Kind

    var post: PostType {
        switch kind {
        case .stack: .stack
        case .carousel: .carousel
        case .video: .video
        }
    }
}

/// Finished files, ready to save or share. Slides are in posting order.
struct RenderedPost {
    let job: RenderJob
    let files: [URL]
    /// One picture per file; empty for a video.
    let images: [UIImage]
}

@MainActor
@Observable
final class StackModel {
    var post = PostType.stack
    /// Crop and background also apply to the carousel; crop applies to the video.
    var settings = StackSettings()
    var carousel = CarouselSettings()
    var pan = PanSettings()
    private(set) var source: CGImage?
    private(set) var sourceThumb: UIImage?
    private(set) var sourceID = UUID()
    private(set) var rendered: RenderedPost?
    private(set) var renderFailed = false
    /// How much of the video is written, 0...1.
    private(set) var videoProgress = 0.0
    private(set) var isLoading = false
    var message: String?

    private var blurred: CGImage?
    private var thumbnail: CGImage?
    /// Sharp enough to fill the screen, small enough to animate.
    private var panImage: CGImage?

    var job: RenderJob {
        let kind: RenderJob.Kind = switch post {
        case .stack: .stack(settings)
        case .carousel: .carousel(carousel, settings.crop, settings.backdrop)
        case .video: .video(pan, settings.crop)
        }
        return RenderJob(source: sourceID, kind: kind)
    }

    /// True when the finished files match the current settings.
    var isReady: Bool { rendered?.job == job }

    /// Pictures to preview. They stay up while a newer version of the same post renders.
    var previewImages: [UIImage] { rendered?.job.post == post ? rendered?.images ?? [] : [] }

    var sourceSize: CGSize? {
        source.map { CGSize(width: $0.width, height: $0.height) }
    }

    /// Pixel rect of the photo the crop keeps.
    var cropRect: CGRect? {
        sourceSize.map { StackRenderer.cropRect(imageSize: $0, crop: settings.crop) }
    }

    /// The layout the next render uses (from the cropped size, like the renderer).
    var currentLayout: StackLayout? {
        cropRect.flatMap { StackRenderer.layout(source: $0.size, settings: settings) }
    }

    /// Strips used right now (the automatic count or the manual one).
    var currentStrips: Int {
        currentLayout?.strips ?? settings.strips
    }

    /// True when the manual strip count doesn't fit the canvas and fewer strips are used.
    var stripsLimited: Bool {
        !settings.autoStrips && currentLayout != nil && settings.strips > currentStrips
    }

    var carouselLayout: CarouselLayout? {
        cropRect.map { CarouselRenderer.layout(source: $0.size, settings: carousel) }
    }

    /// The cropped photo the video preview slides across.
    var panPreview: CGImage? {
        panImage.flatMap { StackRenderer.cropped($0, to: settings.crop) }
    }

    /// False when the photo is too narrow for the video to move.
    var canPan: Bool {
        cropRect.map { PanVideo.plan(source: $0.size, settings: pan).canPan } ?? false
    }

    /// The part of the photo the post shows: the crop, less what the carousel trims to fill its slides.
    var visibleCrop: CropInsets {
        guard post == .carousel, let trim = carouselLayout?.trim else { return settings.crop }
        var crop = settings.crop.clamped
        let w = 1 - crop.left - crop.right, h = 1 - crop.top - crop.bottom
        crop.left += trim.x * w
        crop.right += trim.x * w
        crop.top += trim.y * h
        crop.bottom += trim.y * h
        return crop
    }

    /// Each strip's or slide's span of the full photo as fractions 0...1, for the cut preview.
    var cutRanges: [ClosedRange<Double>] {
        guard let sourceSize, let crop = cropRect else { return [] }
        let ranges: [ClosedRange<Double>] = switch post {
        case .stack:
            currentLayout?.sources.map { ($0.minX / crop.width)...($0.maxX / crop.width) } ?? []
        case .carousel:
            carouselLayout.map { layout in (0..<layout.count).map(layout.range) } ?? []
        case .video:
            []
        }
        return ranges.map {
            ((crop.minX + $0.lowerBound * crop.width) / sourceSize.width)
                ... ((crop.minX + $0.upperBound * crop.width) / sourceSize.width)
        }
    }

    func load(_ item: PhotosPickerItem) async {
        isLoading = true
        defer { isLoading = false }
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            message = "Couldn't open that photo."
            return
        }
        let decoded = await Task.detached(priority: .userInitiated) { () -> (CGImage, CGImage?, CGImage?, CGImage?)? in
            guard let full = ImageLoader.decode(data) else { return nil }
            return (full, ImageLoader.decode(data, maxPixels: 1600), StackRenderer.makeBlurredBackdrop(from: full),
                    ImageLoader.decode(data, maxPixels: 4096))
        }.value
        guard let decoded else {
            message = "That file isn't an image PanoStack can read."
            return
        }
        source = decoded.0
        thumbnail = decoded.1
        sourceThumb = decoded.1.map { UIImage(cgImage: $0) }
        blurred = decoded.2
        panImage = decoded.3
        settings.autoStrips = true
        settings.crop = .none
        carousel.autoSlides = true
        pan.seconds = PanVideo.suggestedSeconds(source: CGSize(width: decoded.0.width, height: decoded.0.height),
                                                shape: pan.shape)
        sourceID = UUID()
    }

    /// Renders the current post and writes the files used by Save and Share.
    /// Cancelling the calling task stops it.
    func render() async {
        guard let source else { return }
        let job = self.job
        renderFailed = false
        videoProgress = 0
        guard !isReady, job.post != .video || canPan else { return }
        // Coalesce slider drags. A video takes seconds to write, so wait until the settings settle.
        try? await Task.sleep(for: .milliseconds(job.post == .video ? 500 : 30))
        if Task.isCancelled { return }

        let blurred = self.blurred
        let thumbnail = self.thumbnail
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("render-\(UUID().uuidString)", isDirectory: true)
        let work = Task.detached(priority: .userInitiated) { () throws -> RenderedPost in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            switch job.kind {
            case .stack(let settings):
                guard let image = StackRenderer.render(source: source, blurred: blurred, thumbnail: thumbnail,
                                                       settings: settings)
                else { throw CocoaError(.fileWriteUnknown) }
                let file = folder.appendingPathComponent("PanoStack.jpg")
                try Self.writeJPEG(image, to: file)
                return RenderedPost(job: job, files: [file], images: [UIImage(cgImage: image)])

            case .carousel(let settings, let crop, let backdrop):
                let size = StackRenderer.cropRect(imageSize: CGSize(width: source.width, height: source.height),
                                                  crop: crop).size
                let count = CarouselRenderer.layout(source: size, settings: settings).count
                let files = try (0..<count).map { k in
                    try Task.checkCancellation()
                    return try autoreleasepool {
                        guard let slide = CarouselRenderer.render(slide: k, source: source, blurred: blurred,
                                                                  crop: crop, backdrop: backdrop, settings: settings)
                        else { throw CocoaError(.fileWriteUnknown) }
                        let file = folder.appendingPathComponent("PanoStack-\(k + 1).jpg")
                        try Self.writeJPEG(slide, to: file)
                        return file
                    }
                }
                // Read back from the files, so slides off screen don't stay decoded in memory.
                return RenderedPost(job: job, files: files, images: files.compactMap { UIImage(contentsOfFile: $0.path) })

            case .video(let settings, let crop):
                let file = folder.appendingPathComponent("PanoStack.mp4")
                try await PanVideo.write(source: source, crop: crop, settings: settings, to: file) { value in
                    Task { @MainActor in
                        if self.job == job { self.videoProgress = max(self.videoProgress, value) }
                    }
                }
                return RenderedPost(job: job, files: [file], images: [])
            }
        }
        let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
        guard !Task.isCancelled, case .success(let post) = result else {
            try? FileManager.default.removeItem(at: folder)
            renderFailed = !Task.isCancelled
            return
        }
        if let old = rendered?.files.first { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
        rendered = post
    }

    nonisolated private static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let data = StackRenderer.jpegData(image) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
    }

    func saveToPhotos() async {
        guard let rendered, isReady else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            message = "Allow PanoStack to add photos in Settings › Privacy › Photos."
            return
        }
        let type: PHAssetResourceType = rendered.job.post == .video ? .video : .photo
        let now = Date.now
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for (k, file) in rendered.files.enumerated() {
                    let request = PHAssetCreationRequest.forAsset()
                    // One second apart, so the library keeps the slides in posting order.
                    request.creationDate = now.addingTimeInterval(Double(k - rendered.files.count + 1))
                    request.addResource(with: type, fileURL: file, options: nil)
                }
            }
            message = rendered.files.count > 1 ? "Saved \(rendered.files.count) slides to Photos" : "Saved to Photos"
        } catch {
            message = "Couldn't save: \(error.localizedDescription)"
        }
    }

    /// Removes renders left in tmp by earlier launches.
    static func cleanTemporaryFiles() {
        let tmp = FileManager.default.temporaryDirectory
        let items = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        for name in items where name.hasPrefix("render-") {
            try? FileManager.default.removeItem(at: tmp.appendingPathComponent(name))
        }
    }
}
