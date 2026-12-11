import SwiftUI
import AVKit
#if SWIFT_PACKAGE
    import GloamKit
#endif

/// The resting position means zero velocity, not a return to the initial zoom.
struct VideoZoomRocker: View {
    @ObservedObject var model: CameraStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag: CGFloat?
    @State private var speed: Double = 0
    @State private var armed = false
    private let span: CGFloat = 68
    private var offset: CGFloat { min(span, max(-span, drag ?? 0)) }
    var body: some View {
        HStack(spacing: 6) {
            Text("W")
            ZStack {
                Capsule().fill(Color.white.opacity(0.29)).frame(height: 2)
                HStack(spacing: 0) {
                    ForEach(0...8, id: \.self) { i in
                        if i > 0 { Spacer() }
                        Capsule().fill(Color.white.opacity(i == 4 ? 1 : 0.58)).frame(
                            width: 1, height: i == 4 ? 15 : 6)
                    }
                }
                Capsule().fill(drag == nil ? Color.white : Brand.orange).frame(width: 12, height: 24).offset(
                    x: offset
                )
                .animation(reduceMotion || drag != nil ? nil : .easeOut(duration: 0.13), value: offset)
            }.frame(width: span * 2, height: 30)
            Text("T")
        }
        .font(.system(size: 12, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 13)
        .frame(width: 194, height: 38).background(.black.opacity(0.63), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.7))
        .overlay(alignment: .top) {
            Text(String(format: "%.2f×", model.zoom)).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                .padding(.horizontal, 9).padding(.vertical, 4).background(.black.opacity(0.62), in: Capsule())
                .offset(y: -28)
        }
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0).updating($drag) { event, state, _ in
                state = event.location.x - 97
            }
        )
        .onChange(of: drag) { value in
            let normalized = Double(offset / span)
            if abs(normalized) > 0.26 { armed = true }
            if armed && abs(normalized) < 0.08 {
                #if os(iOS)
                    if value != nil { UISelectionFeedbackGenerator().selectionChanged() }
                #endif
                armed = false
            }
            speed = ZoomRocker.velocity(normalized)
            if value == nil { model.finishZoom() }
        }
        .task(id: drag != nil) {
            guard drag != nil else { return }
            var last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 25_000_000) } catch { return }
                let now = ProcessInfo.processInfo.systemUptime
                if speed != 0 && model.ready {
                    let low = model.recording ? model.lensScale : (model.supportsWide && !model.front ? 0.5 : 1)
                    let next = ZoomRocker.update(
                        scale: model.zoom, velocity: speed, elapsed: now - last,
                        limits: low...max(low, model.maxZoom))
                    model.setZoom(next, remember: false)
                }
                last = now
            }
        }
        .onDisappear { model.finishZoom() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(localized("变焦", "Zoom"))
        .accessibilityValue(String(format: "%.2f×", model.zoom))
        .accessibilityAdjustableAction { direction in
            model.setZoom(model.zoom * (direction == .increment ? 1.12 : 1 / 1.12))
        }
    }
}

struct LatestCaptureView: View {
    let roll: PhotoRoll
    let shot: Shot
    @State private var looper: AVPlayerLooper?
    @State private var player: AVQueuePlayer?
    var body: some View {
        ZStack {
            DiskImage(url: shot.kind == .movie ? roll.preview(shot) : roll.output(shot), maxSize: 2100, fill: false)
            if shot.kind == .movie {
                VideoPlayer(player: player)
                    .onAppear {
                        let queue = AVQueuePlayer()
                        queue.isMuted = true
                        let next = AVPlayerItem(url: roll.output(shot))
                        looper = AVPlayerLooper(player: queue, templateItem: next)
                        player = queue
                        queue.play()
                    }.onDisappear {
                        player?.pause(); looper?.disableLooping(); looper = nil; player = nil
                    }
            }
        }
    }
}
