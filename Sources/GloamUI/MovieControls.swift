import SwiftUI
#if os(iOS)
    import PhotosUI
#endif
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct CaptureModes: View {
    @ObservedObject var model: CameraStore
    var body: some View {
        HStack(spacing: 20) {
            Button(localized("照片", "PHOTO")) { model.setMode(video: false) }
                .foregroundStyle(!model.movie && !model.live ? Brand.orange : .white)
                .accessibilityIdentifier("capture.still").accessibilityAddTraits(
                    !model.movie && !model.live ? .isSelected : [])
            Button {
                model.setMode(video: false, livePhoto: true)
            } label: {
                Label(label("photo_details.live_badge", "LIVE"), systemImage: "livephoto")
            }.foregroundStyle(model.live ? Brand.orange : .white)
                .accessibilityIdentifier("capture.live").accessibilityAddTraits(model.live ? .isSelected : [])
            Button(label("camera.mode.video", "Video").uppercased()) { model.setMode(video: true) }
                .foregroundStyle(model.movie ? Brand.orange : .white)
                .accessibilityIdentifier("capture.video").accessibilityAddTraits(model.movie ? .isSelected : [])
        }.font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).frame(height: 32)
            .background(Color.black.opacity(0.62), in: Capsule()).disabled(model.locked)
    }
}

struct MovieControls: View {
    @ObservedObject var model: CameraStore
    private func resolution(_ edge: Int) -> String { edge >= 2160 ? "4K" : edge >= 1080 ? "1080p" : "720p" }
    private func apply(_ update: (inout CameraPreferences) -> Void) {
        guard !model.locked else { return }
        var new = model.options.more
        update(&new)
        model.options.more = new
        model.prepare()
    }
    var body: some View {
        Menu {
            Section(localized("分辨率", "Resolution")) {
                ForEach(model.videoOptions.heights, id: \.self) { height in
                    Button {
                        apply { $0.videoEdge = height }
                    } label: {
                        option(resolution(height), on: model.effectiveEdge == height)
                    }
                }
            }
            Section(localized("帧率", "Frame Rate")) {
                ForEach(model.videoOptions.frameRates, id: \.self) { fps in
                    Button {
                        apply { $0.videoFPS = fps }
                    } label: {
                        option("\(fps) fps", on: model.effectiveRate == fps)
                    }
                }
            }
            Menu(localized("防抖", "Stabilization")) {
                let names = [
                    localized("关闭", "Off"), localized("标准", "Standard"), localized("电影", "Cinematic"),
                    localized("增强", "Extended"),
                ]
                ForEach(model.videoOptions.stabilizers, id: \.self) { i in
                    Button {
                        apply { $0.stabilization = i }
                    } label: {
                        option(names[i], on: model.videoOptions.effectiveStabilization == i)
                    }
                }
            }
            if model.videoOptions.ranges.count > 1 {
                Menu(localized("源视频动态范围", "Source Dynamic Range")) {
                    ForEach(model.videoOptions.ranges) { range in
                        Button {
                            apply { $0.dynamicRange = range }
                        } label: {
                            option(range.title, on: model.videoOptions.effectiveRange == range)
                        }
                    }
                }
            }
            if model.videoOptions.lockSupported {
                Menu(label("camera.white-balance.control", "White Balance")) {
                    Button {
                        apply { $0.lockVideoWB = false }
                    } label: {
                        option(localized("连续自动", "Continuous Auto"), on: model.options.more.lockVideoWB != true)
                    }
                    Button {
                        apply { $0.lockVideoWB = true }
                    } label: {
                        option(
                            localized("开始录制时锁定", "Lock at Recording Start"),
                            on: model.options.more.lockVideoWB == true)
                    }
                }
            }
            if model.videoOptions.globalMapping {
                Menu(localized("色调映射", "Tone Mapping")) {
                    Button {
                        apply { $0.globalMapping = false }
                    } label: {
                        option(localized("局部自适应", "Local Adaptive"), on: !model.videoOptions.effectiveMapping)
                    }
                    Button {
                        apply { $0.globalMapping = true }
                    } label: {
                        option(localized("全局", "Global"), on: model.videoOptions.effectiveMapping)
                    }
                }
            }
            if model.movie || model.live {
                Button {
                    model.options.sound.toggle()
                    model.prepare()
                } label: {
                    Label(
                        localized("录音", "Audio"), systemImage: model.options.sound ? "mic.fill" : "mic.slash.fill")
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(resolution(model.effectiveEdge))
                Divider().frame(height: 13)
                Text("\(model.effectiveRate)")
                if model.videoOptions.effectiveRange != .sdr {
                    Text(model.videoOptions.effectiveRange == .appleLog ? "LOG" : "HDR")
                }
                if (model.movie || model.live) && !model.videoOptions.audio { Image(systemName: "mic.slash.fill") }
            }.font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).frame(height: 36)
                .background(.black.opacity(0.48), in: Capsule())
        }.accessibilityIdentifier("capture.video.settings").disabled(model.locked || !model.ready)
    }
    @ViewBuilder func option(_ title: String, on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}

struct LivePlayer: View {
    let photo: URL
    let movie: URL
    var visible = true
    @Environment(\.scenePhase) private var phase
    var body: some View {
        DiskImage(url: photo, maxSize: 2300, fill: false)
            .overlay {
                #if os(iOS)
                    PairedView(photo: photo, movie: movie, allowed: visible && phase == .active)
                        .accessibilityHint(label("photo_details.live_playback_hint", "Touch and hold to play."))
                #endif
            }
            .overlay(alignment: .topLeading) {
                Label(label("photo_details.live_badge", "LIVE"), systemImage: "livephoto")
                    .font(.footnote.bold()).padding(7).background(.black.opacity(0.55), in: Capsule()).padding(8)
            }
    }
}
#if os(iOS)
    private struct PairedView: UIViewRepresentable {
        let photo: URL
        let movie: URL
        let allowed: Bool
        final class Coordinator {
            var request: PHLivePhotoRequestID?
            var allowed = false
            var started = false
            var cancelled = false
            @MainActor func update(_ view: PHLivePhotoView) {
                view.isUserInteractionEnabled = allowed
                guard allowed else { view.stopPlayback(); return }
                if !started, view.livePhoto != nil {
                    started = true
                    view.startPlayback(with: .full)
                }
            }
        }
        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeUIView(context: Context) -> PHLivePhotoView {
            let view = PHLivePhotoView()
            view.contentMode = .scaleAspectFit
            view.isMuted = false
            let session = context.coordinator
            session.allowed = allowed
            session.request = PHLivePhoto.request(
                withResourceFileURLs: [photo, movie], placeholderImage: nil,
                targetSize: CGSize(width: 1400, height: 2200), contentMode: .aspectFit
            ) { [weak view, weak session] result, info in
                guard (info[PHLivePhotoInfoIsDegradedKey] as? Bool) != true, let result else { return }
                DispatchQueue.main.async {
                    guard let view, let session, !session.cancelled else { return }
                    view.livePhoto = result
                    session.update(view)
                }
            }
            return view
        }
        func updateUIView(_ view: PHLivePhotoView, context: Context) {
            context.coordinator.allowed = allowed
            context.coordinator.update(view)
        }
        static func dismantleUIView(_ view: PHLivePhotoView, coordinator: Coordinator) {
            coordinator.cancelled = true
            if let id = coordinator.request { PHLivePhoto.cancelRequest(withRequestID: id) }
            view.stopPlayback()
            view.livePhoto = nil
        }
    }
#endif

struct WhiteBalancePad: View {
    @Binding var recipe: Recipe
    let close: () -> Void
    private var isAuto: Bool { recipe.temperature == 0 && recipe.tint == 0 }
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button(label("camera.white-balance.automatic", "Auto")) {
                    var copy = recipe; copy.temperature = 0; copy.tint = 0; recipe = copy
                }.foregroundStyle(isAuto ? Brand.orange : .white)
                Spacer()
                Text(String(format: "%.0f K   /   %+.0f", 5500 + recipe.temperature * 2300, recipe.tint * 100))
                    .monospacedDigit()
                Spacer()
                Button(action: close) { Image(systemName: "checkmark").circleButton(38) }
            }.font(.system(size: 14, weight: .semibold))
            GeometryReader { g in
                let size = g.size
                ZStack {
                    LinearGradient(colors: [.blue, .gray, .orange], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.pink, .clear, .green], startPoint: .top, endPoint: .bottom).opacity(
                        0.62)
                    Path { path in
                        for i in 1...9 {
                            let t = CGFloat(i) / 10
                            path.move(to: CGPoint(x: t * size.width, y: 0));
                            path.addLine(to: CGPoint(x: t * size.width, y: size.height))
                            path.move(to: CGPoint(x: 0, y: t * size.height));
                            path.addLine(to: CGPoint(x: size.width, y: t * size.height))
                        }
                    }.stroke(.white.opacity(0.35), lineWidth: 0.65)
                    Circle().stroke(.white, lineWidth: 2).frame(width: 16, height: 16).shadow(radius: 1.5)
                        .position(
                            x: 8 + CGFloat(recipe.temperature + 1) / 2 * (size.width - 16),
                            y: 8 + CGFloat(1 - recipe.tint) / 2 * (size.height - 16))
                }.clipShape(RoundedRectangle(cornerRadius: 14)).contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { event in
                            var next = recipe
                            let x = Double(event.location.x - 8) / max(1, Double(size.width) - 16)
                            let y = Double(event.location.y - 8) / max(1, Double(size.height) - 16)
                            next.temperature = min(1, max(-1, 2 * x - 1))
                            next.tint = min(1, max(-1, 1 - 2 * y))
                            recipe = next
                        })
            }.frame(height: 142)
        }.padding(18).background(Brand.panel, in: RoundedRectangle(cornerRadius: 24))
    }
}

/// A live exposure runs to the movie timeline, not an independent UI timer.
struct LiveShutter: View {
    let scale: CGFloat
    let progress: Double?
    private var diameter: CGFloat { 80 * scale }
    var body: some View {
        ZStack {
            Circle().strokeBorder(.white.opacity(0.48), lineWidth: 1.6)
            ForEach(0..<36, id: \.self) { n in
                Capsule().fill(.white.opacity(n.isMultiple(of: 3) ? 0.95 : 0.55))
                    .frame(width: 1.3 * scale, height: (n.isMultiple(of: 3) ? 4 : 2) * scale)
                    .offset(y: -diameter * 0.426).rotationEffect(.degrees(Double(n) * 10))
            }
            if let progress {
                Circle().inset(by: 1.8).trim(from: 0, to: CGFloat(min(1, max(0, progress))))
                    .stroke(Brand.orange, style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Circle().fill(progress == nil ? Color.white : Brand.orange).frame(
                width: diameter * 0.74, height: diameter * 0.74)
            Image(systemName: progress == 1 ? "checkmark" : "livephoto")
                .font(.system(size: 25 * scale, weight: .medium))
                .foregroundStyle(progress == nil ? .black : Color.white)
        }.frame(width: diameter, height: diameter).contentShape(Circle())
    }
}
