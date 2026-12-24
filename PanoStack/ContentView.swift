import PhotosUI
import SwiftUI

struct ContentView: View {
    @State private var model = StackModel()
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCrop = false

    @State private var attempt = 0

    private struct RenderKey: Hashable {
        let job: RenderJob
        let attempt: Int
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.source == nil {
                    emptyState
                } else {
                    editor
                }
            }
            .navigationTitle("PanoStack")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.source != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        PhotosPicker(selection: $pickerItem, matching: .images) {
                            Label("Choose Photo", systemImage: "photo.on.rectangle")
                        }
                    }
                }
            }
            .overlay(alignment: .top) { toast }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                await model.load(item)
                pickerItem = nil  // lets the same photo be picked again
            }
        }
        .task(id: RenderKey(job: model.job, attempt: attempt)) {
            await model.render()
        }
        .task { StackModel.cleanTemporaryFiles() }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "rectangle.split.1x2")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(.tint)
            VStack(spacing: 8) {
                Text("Post a panorama")
                    .font(.title2.bold())
                Text("Pick a wide photo. PanoStack turns it into a tall stack, a swipeable carousel or a panning video, so nobody has to turn their phone to see it on Instagram.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if model.isLoading {
                ProgressView()
            } else {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Choose Panorama", systemImage: "photo.on.rectangle")
                        .font(.headline)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(32)
        .frame(maxWidth: 460)
    }

    // MARK: Editor

    private var editor: some View {
        Form {
            Section {
                Picker("Post type", selection: $model.post) {
                    ForEach(PostType.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                preview
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } footer: {
                Text(summary)
                    .frame(maxWidth: .infinity)
            }

            Section {
                SourceStrip(image: model.sourceThumb, ranges: model.cutRanges, crop: model.visibleCrop)
                    .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
                Button {
                    showCrop = true
                } label: {
                    LabeledContent {
                        if model.settings.crop == .none {
                            Text("Whole photo")
                        } else if let rect = model.cropRect {
                            Text("\(Int(rect.width)) × \(Int(rect.height)) px")
                        }
                    } label: {
                        Label("Crop", systemImage: "crop")
                    }
                }
            } header: {
                Text("Panorama")
            } footer: {
                if let size = model.sourceSize, size.width < size.height * 1.3 {
                    Text("This photo isn't very wide. PanoStack works best with panoramas.")
                } else if model.post == .stack {
                    Text("Strips read left to right, top to bottom.")
                }
            }

            switch model.post {
            case .stack: stackSections
            case .carousel: carouselSection
            case .video: videoSection
            }
        }
        .safeAreaInset(edge: .bottom) { actionBar }
        .sheet(isPresented: $showCrop) {
            if let image = model.sourceThumb {
                CropEditor(image: image, crop: model.settings.crop, pixelSize: model.sourceSize ?? image.size) {
                    model.settings.crop = $0
                }
            }
        }
    }

    /// What Save and Share produce, in one line.
    private var summary: String {
        switch model.post {
        case .stack:
            guard let size = model.previewImages.first?.size else { return " " }
            return "\(model.currentStrips) \(model.currentStrips == 1 ? "strip" : "strips") · \(pixels(size))"
        case .carousel:
            guard let layout = model.carouselLayout else { return " " }
            return "\(layout.count) slides · \(pixels(layout.slide)) each"
        case .video:
            return "\(Int(model.pan.seconds)) seconds · \(pixels(model.pan.shape.size))"
        }
    }

    private func pixels(_ size: CGSize) -> String { "\(Int(size.width)) × \(Int(size.height)) px" }

    private var carouselSection: some View {
        Section {
            shapePicker($model.carousel.shape, FrameShape.slides)
            Toggle("Automatic", isOn: autoSlidesBinding)
            Stepper(value: slidesBinding, in: CarouselRenderer.slideCounts) {
                LabeledContent("Slides", value: "\(model.carouselLayout?.count ?? model.carousel.slides)")
            }
            Picker("Fit", selection: $model.carousel.fit) {
                ForEach(SlideFit.allCases) { Text($0.label).tag($0) }
            }
            if model.carousel.fit == .whole { backdropPicker }
        } header: {
            Text("Carousel")
        } footer: {
            Text("The picture continues from each slide to the next as people swipe. Automatic picks the slide count that trims the least. In Instagram, select the saved slides in order, starting with slide 1.")
        }
    }

    private var videoSection: some View {
        Section {
            shapePicker($model.pan.shape, FrameShape.video)
            Picker("Direction", selection: $model.pan.direction) {
                ForEach(PanDirection.allCases) { Text($0.label).tag($0) }
            }
            VStack(alignment: .leading, spacing: 2) {
                LabeledContent("Length", value: "\(Int(model.pan.seconds)) s")
                Slider(value: $model.pan.seconds, in: PanVideo.secondsRange, step: 1)
            }
        } header: {
            Text("Video")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if !model.canPan {
                    Text("This photo is too narrow to pan across at \(model.pan.shape.label). Pick a wider photo or crop its height.")
                        .foregroundStyle(.orange)
                }
                Text("The panorama fills the screen's height and the video slides across it. It has no sound, so you can add music in Instagram.")
            }
        }
    }

    private func shapePicker(_ shape: Binding<FrameShape>, _ shapes: [FrameShape]) -> some View {
        Picker("Shape", selection: shape) {
            ForEach(shapes) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private var backdropPicker: some View {
        Picker("Background", selection: $model.settings.backdrop) {
            ForEach(Backdrop.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder private var stackSections: some View {
        Section {
            Picker("Format", selection: $model.settings.format) {
                ForEach(CanvasFormat.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(model.settings.format.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Format")
        }

        Section {
            Toggle("Automatic", isOn: autoStripsBinding)
            Stepper(value: stripsBinding, in: 1...StackRenderer.maxStrips) {
                LabeledContent("Strips", value: "\(model.currentStrips)")
            }
            VStack(alignment: .leading, spacing: 2) {
                LabeledContent("Overlap", value: "\(Int((model.settings.overlap * 100).rounded()))%")
                Slider(value: $model.settings.overlap, in: 0...StackRenderer.maxOverlap, step: 0.01)
            }
            .disabled(model.currentStrips < 2)
        } header: {
            Text("Strips")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if model.stripsLimited {
                    Text("\(model.settings.strips) strips don't fit with this gap, margin and cues, so \(model.currentStrips) are used.")
                        .foregroundStyle(.orange)
                }
                Text("Automatic picks the count that shows the panorama largest. Overlap repeats the end of each strip at the start of the next, so it's easy to see where the image continues.")
            }
        }

        Section {
            Picker("Repeat marks", selection: $model.settings.cues.repeatMark) {
                ForEach(RepeatMark.allCases) { Text($0.label).tag($0) }
            }
            .disabled(model.settings.overlap == 0)
            Picker("Edges", selection: $model.settings.cues.edges) {
                ForEach(EdgeStyle.allCases) { Text($0.label).tag($0) }
            }
            Picker("Connector", selection: $model.settings.cues.connector) {
                ForEach(Connector.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Strip numbers", isOn: $model.settings.cues.numbers)
            Toggle("Position bars", isOn: $model.settings.cues.positionBars)
            Toggle("Overview map", isOn: $model.settings.cues.overviewMap)
            Toggle("Stagger", isOn: $model.settings.cues.stagger)
            Toggle("Frame", isOn: $model.settings.cues.frame)
        } header: {
            Text("Continuity")
        } footer: {
            Text("Ways to show the strips are one picture. Repeat marks show the part two strips share (needs overlap). Fade blends the wrap edges and Torn gives each pair matching torn edges; both hide a little of each edge, so use them with some overlap. Puzzle edges fit together: each knob shows the part of the panorama that comes next. Arrows or a line lead from each strip's end to the next. Numbers, position bars and the overview map show where each strip sits. Stagger steps the strips across; Frame puts them on one card. Cues that need room make the strips a little smaller.")
        }
        .disabled(model.currentStrips < 2)

        Section("Style") {
            SliderRow(title: "Gap", value: $model.settings.gap, range: 0...80)
            SliderRow(title: "Margin", value: $model.settings.margin, range: 0...160)
            SliderRow(title: "Corners", value: $model.settings.corner, range: 0...60)
            backdropPicker
        }
    }

    @ViewBuilder private var preview: some View {
        Group {
            if model.post == .video, let image = model.panPreview {
                PanPreview(image: image, settings: model.pan)
            } else if model.previewImages.count > 1 {
                SlidePreview(slides: model.previewImages)
            } else if let image = model.previewImages.first {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .overlay {
            if model.post == .video || !model.previewImages.isEmpty {
                Rectangle().stroke(.separator, lineWidth: 0.5)
            }
        }
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .padding(.horizontal, 24)  // clear of the row's rounded corners
        .frame(maxWidth: .infinity, maxHeight: 380)
        .animation(.default, value: model.settings.format)
    }

    private var actionBar: some View {
        Group {
            if model.renderFailed {
                HStack {
                    Text("Couldn't make this \(model.post == .video ? "video" : "image").")
                    Spacer()
                    Button("Try Again") { attempt += 1 }
                        .buttonStyle(.borderedProminent)
                }
            } else if model.post == .video, model.canPan, !model.isReady {
                VideoProgress(model: model)
            } else {
                saveAndShare
            }
        }
        .controlSize(.large)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var saveAndShare: some View {
        HStack(spacing: 12) {
            Button {
                Task { await model.saveToPhotos() }
            } label: {
                Label("Save", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            ShareLink(items: model.rendered?.files ?? []) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .disabled(model.rendered?.job.post != model.post || (model.post == .video && !model.isReady))
        .allowsHitTesting(model.isReady)  // a render is about to replace these files
    }

    @ViewBuilder private var toast: some View {
        if let message = model.message {
            Text(message)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(2.2))
                    withAnimation { model.message = nil }
                }
        }
    }

    // MARK: Bindings

    private var autoStripsBinding: Binding<Bool> {
        Binding {
            model.settings.autoStrips
        } set: { on in
            if !on { model.settings.strips = model.currentStrips }
            model.settings.autoStrips = on
        }
    }

    private var autoSlidesBinding: Binding<Bool> {
        Binding {
            model.carousel.autoSlides
        } set: { on in
            if !on, let count = model.carouselLayout?.count { model.carousel.slides = count }
            model.carousel.autoSlides = on
        }
    }

    private var slidesBinding: Binding<Int> {
        Binding {
            model.carouselLayout?.count ?? model.carousel.slides
        } set: { n in
            model.carousel.slides = n
            model.carousel.autoSlides = false
        }
    }

    private var stripsBinding: Binding<Int> {
        Binding {
            model.currentStrips
        } set: { n in
            model.settings.strips = n
            model.settings.autoStrips = false
        }
    }
}

/// Its own view, so each progress step redraws only the bar and not the moving preview.
private struct VideoProgress: View {
    let model: StackModel

    var body: some View {
        ProgressView(value: model.videoProgress) {
            Text("Making the video…")
                .font(.subheadline)
        }
        .frame(minHeight: 50)
    }
}

/// The source panorama with lines where it will be cut. Shaded bands are the parts
/// two strips share when overlap is on.
private struct SourceStrip: View {
    let image: UIImage?
    let ranges: [ClosedRange<Double>]
    var crop = CropInsets()

    var body: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .overlay {
                    GeometryReader { geo in
                        let w = geo.size.width, fullH = geo.size.height
                        let c = crop.clamped
                        let box = CGRect(x: c.left * w, y: c.top * fullH,
                                         width: (1 - c.left - c.right) * w, height: (1 - c.top - c.bottom) * fullH)
                        let h = box.height
                        Path { p in
                            p.addRect(CGRect(x: 0, y: 0, width: w, height: fullH))
                            p.addRect(box)
                        }
                        .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
                        ZStack(alignment: .topLeading) {
                        ForEach(Array(ranges.indices.dropFirst()), id: \.self) { k in
                            let start = ranges[k].lowerBound * w
                            let end = ranges[k - 1].upperBound * w
                            if end - start >= 1 {
                                Rectangle()
                                    .fill(.white.opacity(0.35))
                                    .frame(width: end - start, height: h)
                                    .position(x: (start + end) / 2, y: h / 2)
                                cutLine(at: end, height: h)
                            }
                            cutLine(at: start, height: h)
                        }
                        ForEach(ranges.indices, id: \.self) { k in
                            Text("\(k + 1)")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.black.opacity(0.55), in: Capsule())
                                .position(x: (ranges[k].lowerBound + ranges[k].upperBound) / 2 * w, y: min(12, h / 2))
                        }
                        }
                        .frame(width: w, height: h, alignment: .topLeading)
                        .offset(y: box.minY)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func cutLine(at x: CGFloat, height: CGFloat) -> some View {
        Rectangle()
            .fill(.white)
            .frame(width: 2, height: height)
            .shadow(color: .black.opacity(0.5), radius: 1)
            .position(x: x, y: height / 2)
    }
}

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title, value: "\(Int(value)) px")
            Slider(value: $value, in: range, step: 1)
        }
    }
}

#Preview {
    ContentView()
}

/// Choose the part of the panorama to stack: drag the box's edges or middle, or use the sliders.
private struct CropEditor: View {
    let image: UIImage
    let pixelSize: CGSize
    let onDone: (CropInsets) -> Void
    @State private var crop: CropInsets
    @State private var dragStart: CropInsets?
    @Environment(\.dismiss) private var dismiss

    init(image: UIImage, crop: CropInsets, pixelSize: CGSize, onDone: @escaping (CropInsets) -> Void) {
        self.image = image
        self.pixelSize = pixelSize
        self.onDone = onDone
        _crop = State(initialValue: crop.clamped)
    }

    private enum Side { case left, right, top, bottom, move }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    GeometryReader { geo in
                        let fit = fitRect(image.size, in: geo.size)
                        let box = CGRect(x: fit.minX + crop.left * fit.width, y: fit.minY + crop.top * fit.height,
                                         width: (1 - crop.left - crop.right) * fit.width,
                                         height: (1 - crop.top - crop.bottom) * fit.height)
                        ZStack {
                            Image(uiImage: image)
                                .resizable()
                                .frame(width: fit.width, height: fit.height)
                                .position(x: fit.midX, y: fit.midY)
                            Path { p in
                                p.addRect(fit)
                                p.addRect(box)
                            }
                            .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
                            Rectangle()
                                .stroke(.white, lineWidth: 2)
                                .contentShape(Rectangle())
                                .frame(width: box.width, height: box.height)
                                .position(x: box.midX, y: box.midY)
                                .gesture(drag(.move, fit: fit))
                            handle(vertical: true).position(x: box.minX, y: box.midY).gesture(drag(.left, fit: fit))
                            handle(vertical: true).position(x: box.maxX, y: box.midY).gesture(drag(.right, fit: fit))
                            handle(vertical: false).position(x: box.midX, y: box.minY).gesture(drag(.top, fit: fit))
                            handle(vertical: false).position(x: box.midX, y: box.maxY).gesture(drag(.bottom, fit: fit))
                        }
                    }
                    .frame(height: 220)
                    .listRowBackground(Color.black)
                } footer: {
                    Text("Keeps \(Int(pixelSize.width * (1 - crop.left - crop.right))) × \(Int(pixelSize.height * (1 - crop.top - crop.bottom))) px. Trimming sky or foreground makes the strips bigger; trimming the ends moves the cuts.")
                }

                Section {
                    cropSlider("Left", .left)
                    cropSlider("Right", .right)
                    cropSlider("Top", .top)
                    cropSlider("Bottom", .bottom)
                    Button("Reset", role: .destructive) { crop = .none }
                        .disabled(crop == .none)
                }
            }
            .navigationTitle("Crop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onDone(crop.clamped)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func handle(vertical: Bool) -> some View {
        Capsule()
            .fill(.white)
            .frame(width: vertical ? 6 : 36, height: vertical ? 36 : 6)
            .shadow(radius: 2)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func drag(_ side: Side, fit: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = dragStart ?? crop
                if dragStart == nil { dragStart = crop }
                let dx = value.translation.width / fit.width, dy = value.translation.height / fit.height
                var c = start
                switch side {
                case .left: c.left = start.left + dx
                case .right: c.right = start.right - dx
                case .top: c.top = start.top + dy
                case .bottom: c.bottom = start.bottom - dy
                case .move:
                    let mx = min(max(dx, -start.left), start.right), my = min(max(dy, -start.top), start.bottom)
                    c.left += mx; c.right -= mx; c.top += my; c.bottom -= my
                }
                crop = limit(c, moving: side)
            }
            .onEnded { _ in dragStart = nil }
    }

    /// Keeps the moved edge in range without pushing the opposite edge.
    private func limit(_ c: CropInsets, moving side: Side) -> CropInsets {
        var c = c
        let keep = CropInsets.minKeep
        switch side {
        case .left: c.left = min(max(c.left, 0), 1 - keep - c.right)
        case .right: c.right = min(max(c.right, 0), 1 - keep - c.left)
        case .top: c.top = min(max(c.top, 0), 1 - keep - c.bottom)
        case .bottom: c.bottom = min(max(c.bottom, 0), 1 - keep - c.top)
        case .move: break
        }
        return c
    }

    private func cropSlider(_ title: String, _ side: Side) -> some View {
        let binding = Binding<Double> {
            switch side {
            case .left: crop.left
            case .right: crop.right
            case .top: crop.top
            case .bottom: crop.bottom
            case .move: 0
            }
        } set: { v in
            var c = crop
            switch side {
            case .left: c.left = v
            case .right: c.right = v
            case .top: c.top = v
            case .bottom: c.bottom = v
            case .move: break
            }
            crop = limit(c, moving: side)
        }
        return VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title, value: "\(Int((binding.wrappedValue * 100).rounded()))%")
            Slider(value: binding, in: 0...(1 - CropInsets.minKeep), step: 0.005)
        }
    }

    private func fitRect(_ size: CGSize, in bounds: CGSize) -> CGRect {
        let inset: CGFloat = 22
        let avail = CGSize(width: max(bounds.width - 2 * inset, 1), height: max(bounds.height - 2 * inset, 1))
        let sc = min(avail.width / size.width, avail.height / size.height)
        let w = size.width * sc, h = size.height * sc
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }
}
