import AVFoundation
import CoreGraphics
import Foundation

enum PanDirection: String, CaseIterable, Identifiable, Hashable {
    case right, left, loop
    var id: String { rawValue }
    var label: String {
        switch self {
        case .right: "Left to right"
        case .left: "Right to left"
        case .loop: "There and back"
        }
    }
}

struct PanSettings: Hashable {
    var shape: FrameShape = .story
    var direction: PanDirection = .right
    /// Length of the whole video.
    var seconds: Double = 10
}

/// The camera move: the panorama fills the frame's height and the frame slides across it.
struct PanPlan {
    let frame: CGSize
    /// The panorama's size in frame pixels.
    let image: CGSize
    let settings: PanSettings

    /// Pause at each end, so viewers can take in where the move starts and stops.
    private static let hold = 0.5
    /// Time spent speeding up, and again slowing down, on each move.
    private static let maxRamp = 0.8

    var travel: Double { max(image.width - frame.width, 0) }
    /// False when the photo is too narrow for the move to show.
    var canPan: Bool { travel >= frame.width * 0.1 }

    /// Position across the panorama, 0 (left end) to 1 (right end).
    func progress(at time: Double) -> Double {
        let hold = Self.hold
        switch settings.direction {
        case .right:
            return Self.move(time - hold, lasting: settings.seconds - 2 * hold)
        case .left:
            return 1 - Self.move(time - hold, lasting: settings.seconds - 2 * hold)
        case .loop:
            // Half a hold at the start and the end add up to one when the video loops.
            let leg = (settings.seconds - 2 * hold) / 2
            let out = Self.move(time - hold / 2, lasting: leg)
            return out - Self.move(time - hold * 1.5 - leg, lasting: leg)
        }
    }

    /// Top-left corner of the frame on the panorama, in frame pixels.
    func offset(at time: Double) -> CGPoint {
        CGPoint(x: progress(at: time) * travel, y: max(image.height - frame.height, 0) / 2)
    }

    /// 0...1 over `total` seconds: speeds up, moves steadily, slows down.
    private static func move(_ time: Double, lasting total: Double) -> Double {
        guard total > 0 else { return time < 0 ? 0 : 1 }
        let t = min(max(time, 0), total)
        let ramp = min(maxRamp, total / 3)
        let speed = 1 / (total - ramp)
        if t < ramp { return speed * t * t / (2 * ramp) }
        if t > total - ramp { return 1 - speed * (total - t) * (total - t) / (2 * ramp) }
        return speed * (t - ramp / 2)
    }
}

enum PanVideo {
    static let framesPerSecond: Int32 = 30
    static let secondsRange = 3.0...30.0

    static func plan(source: CGSize, settings: PanSettings) -> PanPlan {
        let frame = settings.shape.size
        let scale = max(frame.width / source.width, frame.height / source.height)
        return PanPlan(frame: frame, image: CGSize(width: source.width * scale, height: source.height * scale),
                       settings: settings)
    }

    /// A length that moves about one frame width every 1.4 seconds.
    static func suggestedSeconds(source: CGSize, shape: FrameShape) -> Double {
        let plan = plan(source: source, settings: PanSettings(shape: shape))
        return min(max((plan.travel / plan.frame.width * 1.4).rounded(), 5), 20)
    }

    /// Writes the pan as an H.264 MP4. Cancelling the task stops it and removes the file.
    static func write(source full: CGImage, crop: CropInsets, settings: PanSettings, to url: URL,
                      progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let source = StackRenderer.cropped(full, to: crop) else { throw CocoaError(.fileReadCorruptFile) }
        let plan = plan(source: CGSize(width: source.width, height: source.height), settings: settings)
        let scaled = try scale(source, to: plan.image)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(plan.frame.width),
            AVVideoHeightKey: Int(plan.frame.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 14_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(framesPerSecond),
            ],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(plan.frame.width),
            kCVPixelBufferHeightKey as String: Int(plan.frame.height),
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        let frames = Int((settings.seconds * Double(framesPerSecond)).rounded())
        do {
            for i in 0..<frames {
                while !input.isReadyForMoreMediaData {
                    if writer.status != .writing { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                    try await Task.sleep(for: .milliseconds(2))
                }
                try Task.checkCancellation()
                try autoreleasepool {
                    let time = Double(i) / Double(framesPerSecond)
                    let buffer = try frame(at: time, plan: plan, image: scaled, pool: adaptor.pixelBufferPool)
                    guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: framesPerSecond))
                    else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                }
                if i % 5 == 0 { progress(Double(i) / Double(frames)) }
            }
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: framesPerSecond))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        progress(1)
    }

    private static let colorTags: [CFString: CFString] = [
        kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
        kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
        kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
    ]

    /// The space players read those tags as. `CGColorSpace.itur_709` has a different curve, which shifts brightness.
    private static let colorSpace = CVImageBufferCreateColorSpaceFromAttachments(colorTags as CFDictionary)!
        .takeRetainedValue()

    private static func makeContext(_ data: UnsafeMutableRawPointer?, _ size: CGSize, bytesPerRow: Int) throws -> CGContext {
        guard let ctx = CGContext(data: data, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: bytesPerRow, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        ctx.interpolationQuality = .high
        return ctx
    }

    /// Scales and colour-converts the panorama once, so each frame only has to copy its part.
    private static func scale(_ source: CGImage, to size: CGSize) throws -> CGImage {
        let whole = CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
        let ctx = try makeContext(nil, whole, bytesPerRow: 0)
        ctx.draw(source, in: CGRect(origin: .zero, size: whole))
        guard let image = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return image
    }

    private static func frame(at time: Double, plan: PanPlan, image: CGImage,
                              pool: CVPixelBufferPool?) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
        guard let buffer = made else { throw CocoaError(.fileWriteUnknown) }
        CVBufferSetAttachments(buffer, colorTags as CFDictionary, .shouldPropagate)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let ctx = try makeContext(CVPixelBufferGetBaseAddress(buffer), plan.frame,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
        // Only the columns in view, plus a few for the resampling filter. The position keeps its
        // fraction of a pixel, so slow parts of the move stay smooth.
        let offset = plan.offset(at: time)
        let first = max(offset.x.rounded(.down) - 4, 0)
        let last = min((offset.x + plan.frame.width).rounded(.up) + 4, Double(image.width))
        guard let part = image.cropping(to: CGRect(x: first, y: 0, width: last - first, height: Double(image.height)))
        else { throw CocoaError(.fileWriteUnknown) }
        ctx.draw(part, in: CGRect(x: first - offset.x, y: plan.frame.height - Double(image.height) + offset.y,
                                  width: last - first, height: Double(image.height)))
        return buffer
    }
}
