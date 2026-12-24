import SwiftUI

/// The slides as Instagram shows them: swipe from one to the next.
struct SlidePreview: View {
    let slides: [UIImage]
    @State private var current: Int?

    var body: some View {
        let size = slides[0].size
        Color.clear
            .aspectRatio(size.width / size.height, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            ForEach(slides.indices, id: \.self) { k in
                                Image(uiImage: slides[k])
                                    .resizable()
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .accessibilityLabel("Slide \(k + 1)")
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $current)
                    .scrollIndicators(.hidden)
                }
            }
            .overlay(alignment: .topTrailing) {
                Text("\(min((current ?? 0) + 1, slides.count))/\(slides.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(10)
            }
    }
}

/// Plays the video's camera move live, before the file is written.
struct PanPreview: View {
    let image: CGImage
    let settings: PanSettings
    @State private var start = Date.now
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let plan = PanVideo.plan(source: CGSize(width: image.width, height: image.height), settings: settings)
        Color.black
            .aspectRatio(plan.frame.width / plan.frame.height, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    let scale = geo.size.width / plan.frame.width
                    TimelineView(.animation(paused: reduceMotion)) { context in
                        let time = max(context.date.timeIntervalSince(start), 0)
                            .truncatingRemainder(dividingBy: settings.seconds)
                        let offset = plan.offset(at: reduceMotion ? 0 : time)
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .frame(width: plan.image.width * scale, height: plan.image.height * scale)
                            .offset(x: -offset.x * scale, y: -offset.y * scale)
                    }
                }
            }
            .clipped()
            .onChange(of: settings) { start = .now }
            .accessibilityElement()
            .accessibilityLabel("Video preview")
    }
}
