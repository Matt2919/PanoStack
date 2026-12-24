import CoreGraphics

/// What PanoStack makes from the panorama.
enum PostType: String, CaseIterable, Identifiable, Hashable {
    case stack, carousel, video
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// Size of a carousel slide or a video frame. Every shape is 1080 px wide.
enum FrameShape: String, Identifiable, Hashable {
    case square, feed45, feed34, story

    static let slides: [FrameShape] = [.feed45, .feed34, .square]
    static let video: [FrameShape] = [.story, .feed34, .feed45]

    var id: String { rawValue }

    var label: String {
        switch self {
        case .square: "1:1"
        case .feed45: "4:5"
        case .feed34: "3:4"
        case .story: "9:16"
        }
    }

    var size: CGSize {
        switch self {
        case .square: CGSize(width: 1080, height: 1080)
        case .feed45: CGSize(width: 1080, height: 1350)
        case .feed34: CGSize(width: 1080, height: 1440)
        case .story: CGSize(width: 1080, height: 1920)
        }
    }
}
