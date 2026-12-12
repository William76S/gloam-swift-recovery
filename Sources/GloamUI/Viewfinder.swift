import SwiftUI
import PhotosUI
#if SWIFT_PACKAGE
    import GloamKit
#endif
#if os(iOS)
    import UIKit
#endif

extension Color {
    static let amber = Brand.orange
    static let graphite = Color(white: 0.11)
}

struct DiskImage: View {
    var url: URL?
    var maxSize: Int = 420
    var fill = true
    @State private var photo: CGImage?
    var body: some View {
        GeometryReader { geo in
            ZStack {
                if fill { Color.graphite } else { Color.black }
                if let photo {
                    Image(decorative: photo, scale: 1).resizable()
                        .aspectRatio(contentMode: fill ? .fill : .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    Image(systemName: "camera.aperture").foregroundStyle(.secondary)
                }
            }.clipped()
        }.task(id: url) {
            photo = nil
            guard let url else { return }
            let result = try? await AlbumImages.shared.image(url, limit: maxSize)
            if !Task.isCancelled { photo = result }
        }
    }
}

struct Thirds: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            for t: CGFloat in [1 / 3, 2 / 3] {
                p.move(to: CGPoint(x: r.width * t, y: 0)); p.addLine(to: CGPoint(x: r.width * t, y: r.height))
                p.move(to: CGPoint(x: 0, y: r.height * t)); p.addLine(to: CGPoint(x: r.width, y: r.height * t))
            }
        }
    }
}

enum CameraDial { case exposure, whiteBalance, quick, aperture }

struct CameraGeometry {
    let width, height, scale, shutterY, toolsY: CGFloat
    let finder: CGRect
    init(_ size: CGSize, _ crop: Crop, expandedWhiteBalance: Bool = false) {
        width = min(size.width, max(250, size.height * 0.86))
        height = size.height
        scale = min(1.1, min(width / 400, height / 855))
        let design = min(1, scale)
        shutterY = height - 112 * design
        toolsY = shutterY - (expandedWhiteBalance ? 40 * design + 61 : 93 * design)
        let top = max(38, min(91, height * 0.0955))
        let bottom = toolsY - (expandedWhiteBalance ? 60 : 46 * design)
        let space = max(90, bottom - top)
        let ratio = crop.ratio ?? 4 / 3
        let w = min(width * 0.94, space / ratio * 1.011)
        let h = min(space, w * ratio)
        finder = CGRect(x: (size.width - w) / 2, y: top + (space - h) * 0.54, width: w, height: h)
    }
}

public struct Viewfinder: View {
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var model: CameraStore
    @State private var focusPoint: CGPoint?
    @State private var focusHide: Task<Void, Never>?
    @State private var pinchStart: Double?
    @State private var biasStart: Double?
    @State private var dial: CameraDial?
    @State private var revealZoom = false
    @State private var endZoom: Task<Void, Never>?
    public init(model: CameraStore) { self.model = model }
    private var sheetPanel: Binding<Panel?> {
        Binding(
            get: { model.selection == .settings || model.selection == .adjust ? model.selection : nil },
            set: {
                if $0 == nil && (model.selection == .settings || model.selection == .adjust) {
                    model.selection = nil
                }
            })
    }
    public var body: some View {
        ZStack {
            CameraBody(
                model: model, dial: $dial, focusPoint: $focusPoint, pinchStart: $pinchStart, biasStart: $biasStart,
                revealZoom: $revealZoom, focusHide: $focusHide, endZoom: $endZoom)
            if model.selection == .cameras {
                CameraPicker(model: model).background(Color.black.ignoresSafeArea()).transition(
                    .move(edge: .bottom)
                ).zIndex(2)
            }
            if model.selection == .roll {
                LibraryView(model: model).background(Color.black.ignoresSafeArea()).transition(.move(edge: .bottom))
                    .zIndex(3)
            }
        }
        .overlay {
            if phase == .background || (phase == .inactive && (model.ready || model.selection != nil)) {
                Color.black.ignoresSafeArea().overlay(Artwork(name: "appCover").frame(width: 96, height: 96))
            }
        }
        .background(Color.black.ignoresSafeArea()).preferredColorScheme(.dark).tint(Brand.orange)
        .permissionNotice(
            Binding(get: { model.selection == .settings ? nil : model.permission }, set: { model.permission = $0 })
        )
        .onAppear { model.activate() }
        .onChange(of: phase) { value in
            if value == .active { model.activate() }
            if value == .background {
                model.pause()
                Task { await AlbumImages.shared.removeAll() }
            }
        }
        .onChange(of: model.selection) { panel in
            dial = nil; model.panelChanged(panel)
        }
        #if os(iOS)
            .background(
                RotationReader(changed: { rotation, pixels in
                    Task { await model.roll.setAlbumWidth(pixels: pixels) }
                    focusPoint = nil
                    model.rotate(rotation)
                }).ignoresSafeArea().allowsHitTesting(false)
            )
            .background {
                if #available(iOS 17.2, *) {
                    HardwareShutter(
                        enabled: phase == .active && !model.maxNotice && model.ready && model.selection == nil
                            && dial == nil
                            && (!model.busy || model.repeating)
                    ) {
                        guard phase == .active, model.selection == nil, dial == nil, model.ready else { return }
                        model.shutter()
                    }
                }
            }
            .sheet(isPresented: $model.maxNotice, onDismiss: model.dismissMaxNotice) {
                MaxModeNotice(close: model.dismissMaxNotice)
                .presentationDetents([.height(515), .large]).presentationDragIndicator(.visible)
            }
            .fullScreenCover(item: sheetPanel, content: panelContent)
        #else
            .sheet(item: sheetPanel, content: panelContent)
        #endif
        .animation(.easeInOut(duration: 0.22), value: model.selection)
    }
    private func panelContent(_ panel: Panel) -> some View {
        Group {
            if panel == .settings { PreferencesView(model: model) } else { QuickAdjustView(model: model) }
        }.preferredColorScheme(.dark).tint(Brand.orange)
            #if os(macOS)
                .frame(minWidth: 480, minHeight: 640)
            #endif
    }
}

private struct CameraBody: View {
    @ObservedObject var model: CameraStore
    @Binding var dial: CameraDial?
    @Binding var focusPoint: CGPoint?
    @Binding var pinchStart: Double?
    @Binding var biasStart: Double?
    @Binding var revealZoom: Bool
    @Binding var focusHide: Task<Void, Never>?
    @Binding var endZoom: Task<Void, Never>?
    @State private var showLast = false
    private var orange: Color { Brand.orange }
    private var filmBody: Bool { ["T3", "U2", "G1", "GHALF", "M72"].contains(model.recipe.camera.id) }

    var body: some View {
        GeometryReader { bounds in
            let s = bounds.size
            let g = CameraGeometry(
                s, model.effective.crop,
                expandedWhiteBalance: dial == .whiteBalance && model.recipe.camera.id != "HF20")
            let d = min(1, g.scale)
            ZStack(alignment: .bottom) {
                Color.black
                Group {
                    if s.width > s.height {
                        horizontal(s)
                    } else {
                        finder(size: g.finder.size)
                            .frame(width: g.finder.width, height: g.finder.height)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .position(x: g.finder.midX, y: g.finder.midY)
                        if model.recipe.camera.id == "HF20" && !model.recording && dial == nil {
                            CaptureModes(model: model).position(
                                x: s.width / 2, y: (g.finder.maxY + g.toolsY - 21) / 2)
                        }
                        if dial == .whiteBalance && model.recipe.camera.id == "HF20" {
                            WhiteBalancePad(recipe: $model.recipe, close: { dial = nil }).frame(
                                width: min(g.width - 20, 480)
                            ).position(x: s.width / 2, y: g.toolsY - 74)
                        } else if dial == .exposure || dial == .whiteBalance {
                            inlineDial(dial == .whiteBalance).frame(width: g.width * 0.88).position(
                                x: s.width / 2, y: g.toolsY)
                        } else {
                            actionRow(width: g.width, scale: d).position(x: s.width / 2, y: g.toolsY)
                        }
                        shutterRow(width: g.width, scale: d).position(x: s.width / 2, y: g.shutterY)
                    }
                }.accessibilityHidden(dial == .quick || dial == .aperture)
                if dial == .quick || dial == .aperture {
                    Color.black.opacity(0.30).contentShape(Rectangle()).onTapGesture { dial = nil }
                        .accessibilityHidden(true)
                    let h: CGFloat = dial == .aperture ? 191 : 440
                    let scale = min(1, (s.height - 24) / h)
                    QuickControls(model: model, dial: $dial).frame(width: min(s.width - 16, 520))
                        .accessibilityAction(.escape) { dial = nil }
                        .scaleEffect(scale, anchor: .bottom).padding(.bottom, 8).transition(.move(edge: .bottom))
                }
                if model.albumTip && dial == nil && !showLast && model.selection == nil && !model.busy {
                    let landscape = s.width > s.height
                    let width = min(s.width - 38, 298)
                    QuickPreviewTip(close: model.dismissAlbumTip)
                        .frame(width: width)
                        .position(
                            x: landscape ? s.width - width / 2 - 104 : width / 2 + 20,
                            y: landscape ? 60 : g.shutterY - 79 * max(0.85, d)
                        )
                        .task {
                            do { try await Task.sleep(nanoseconds: 6_000_000_000) } catch { return }
                            if model.albumTip { model.dismissAlbumTip() }
                        }
                }
                if showLast, let latest = model.shots.first {
                    Color.black.opacity(0.95).allowsHitTesting(false)
                    LatestCaptureView(roll: model.roll, shot: latest)
                        .onAppear { if model.albumTip { model.dismissAlbumTip() } }
                        .padding(.vertical, 56).allowsHitTesting(false)
                }
            }.frame(width: s.width, height: s.height).clipped()
        }.ignoresSafeArea(.container).background(.black)
            .buttonStyle(.plain).foregroundStyle(.white)
            .animation(.easeInOut(duration: 0.19), value: dial)
    }
    @ViewBuilder private func horizontal(_ s: CGSize) -> some View {
        let g = HorizontalCameraLayout(s, model.effective.crop)
        finder(size: g.finder.size).frame(width: g.finder.width, height: g.finder.height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .position(x: g.finder.midX, y: g.finder.midY)
        if model.recipe.camera.id == "HF20" && !model.recording && dial == nil {
            CaptureModes(model: model).position(x: g.finder.midX, y: g.finder.maxY - 26)
        }
        actionRow(width: g.barLength, scale: g.scale, vertical: true).position(g.actions)
        shutterRow(width: g.barLength + 50 * g.scale, scale: g.scale, vertical: true).position(g.shutter)
        if dial == .whiteBalance && model.recipe.camera.id == "HF20" {
            WhiteBalancePad(recipe: $model.recipe, close: { dial = nil })
                .frame(width: min(420, g.finder.width - 14)).position(x: g.finder.midX, y: g.finder.midY)
        } else if dial == .exposure || dial == .whiteBalance {
            inlineDial(dial == .whiteBalance).padding(12).frame(width: min(450, g.finder.width - 14))
                .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 18))
                .position(x: g.finder.midX, y: g.finder.midY)
        }
    }
    private func finder(size: CGSize) -> some View {
        ZStack {
            Color(white: 0.095)
            Group {
                if let frame = model.preview {
                    Image(decorative: frame, scale: 1).resizable().scaledToFill()
                } else if model.unavailable == nil {
                    Artwork(name: "appCover").frame(width: 190, height: 190)
                }
            }.frame(width: size.width, height: size.height).clipped()
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture().onEnded { tap in
                        guard size.width > 0, size.height > 0 else { return }
                        if dial != nil { dial = nil; return }
                        focusPoint = tap.location
                        model.focus(CGPoint(x: tap.location.x / size.width, y: tap.location.y / size.height))
                        focusHide?.cancel()
                        focusHide = Task {
                            try? await Task.sleep(nanoseconds: 1_200_000_000);
                            if !Task.isCancelled { focusPoint = nil }
                        }
                    }
                )
                .simultaneousGesture(
                    MagnificationGesture().onChanged { m in
                        if pinchStart == nil { pinchStart = model.zoom }
                        zoom((pinchStart ?? 1) * m)
                    }.onEnded { _ in pinchStart = nil }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 19).onChanged { e in
                        if abs(e.translation.height) > abs(e.translation.width) {
                            if biasStart == nil { biasStart = model.exposure }
                            model.setBias((biasStart ?? 0) - e.translation.height / 110)
                        }
                    }.onEnded { e in
                        if abs(e.translation.width) > 88 && abs(e.translation.height) < 55 && !model.locked {
                            if e.translation.width < 0 {
                                model.selection = .cameras
                            } else {
                                model.selection = .roll
                            }
                        }
                        biasStart = nil
                    })
            if model.options.grid { Thirds().stroke(.white.opacity(0.36), lineWidth: 0.5).allowsHitTesting(false) }
            if model.options.more.level { LevelGuide().allowsHitTesting(false) }
            if let focusPoint {
                Rectangle().stroke(orange, lineWidth: 1.4).frame(width: 62, height: 62).position(focusPoint)
                    .allowsHitTesting(false)
            }
            if model.options.more.zoomFrame && revealZoom && model.zoom > 1 {
                Rectangle().stroke(.white.opacity(0.75), lineWidth: 1).frame(
                    width: size.width / model.zoom, height: size.height / model.zoom
                ).allowsHitTesting(false)
            }
            if let problem = model.unavailable { failure(problem) }
            VStack(spacing: 8) {
                HStack {
                    if model.recording, let t = model.recordingStarted {
                        HStack(spacing: 6) {
                            Circle().fill(.red).frame(width: 8, height: 8)
                            Text(t, style: .timer).monospacedDigit().fixedSize()
                        }.padding(9).background(.black.opacity(0.6), in: Capsule())
                    } else if model.videoGraph {
                        if let fraction = model.liveProgress {
                            Label(
                                String(format: "%.1f", VideoTakeSettings.liveDuration * (1 - fraction)),
                                systemImage: "livephoto"
                            )
                            .monospacedDigit().font(.subheadline.bold()).foregroundStyle(orange).padding(9)
                            .background(.black.opacity(0.5), in: Capsule())
                        } else {
                            MovieControls(model: model)
                        }
                    } else if model.supportsMaxCamera {
                        Button {
                            model.setMax(!model.useMax)
                        } label: {
                            Text("MAX").font(.caption.bold()).foregroundStyle(
                                model.useMax ? orange : .white
                            )
                            .padding(10).background(.black.opacity(0.48), in: Capsule())
                        }
                    }
                    Spacer()
                    capsule.disabled(model.locked)
                }
                if model.previewDetails, let frame = model.preview {
                    Text(
                        "\(model.recipe.filmID)  ·  \(frame.width)×\(frame.height)  ·  \(String(format:"%.1f",model.zoom))×"
                    )
                    .font(.system(.caption2, design: .monospaced)).padding(6)
                    .background(.black.opacity(0.55), in: Capsule()).allowsHitTesting(false)
                }
                if let text = model.toast {
                    Text(text).font(.footnote).multilineTextAlignment(.center).padding(10).background(
                        .black.opacity(0.64), in: Capsule())
                }
                Spacer()
                if model.delay == -1 && !model.movie {
                    IntervalStatus(model: model)
                }
                if model.firstHalf != nil {
                    Button(localized("重拍第一格", "Retake first frame")) { model.firstHalf = nil }.padding(8)
                        .background(
                            .black.opacity(0.5), in: Capsule())
                }
                if model.busy && model.liveProgress == nil {
                    ProgressView().padding(9).background(.black.opacity(0.54), in: Circle())
                }
                ZStack {
                    if model.movie && model.recipe.camera.id == "HF20" {
                        VideoZoomRocker(model: model)
                    } else {
                        focalPanel(maxWidth: size.width)
                    }
                    HStack {
                        if !model.videoGraph && !model.live {
                            Button {
                                if model.canRAW && !model.collage {
                                    if model.useMax {
                                        model.setMax(false); model.options.saveRaw = false
                                    } else {
                                        model.options.saveRaw.toggle();

                                    }
                                } else {
                                    model.show(
                                        model.collage
                                            ? label(
                                                "error.collage-raw-conflict.message",
                                                "RAW unavailable in Collage mode")
                                            : label("camera.format-fallback", "RAW unavailable on this lens"))
                                }
                            } label: {
                                let enabled =
                                    model.useMax || model.options.saveRaw && model.canRAW && !model.collage
                                Text("RAW").font(.system(size: 12, weight: .bold)).tracking(-0.7)
                                    .overlay {
                                        if !enabled {
                                            Rectangle().fill(.white).frame(width: 34, height: 1.55).shadow(
                                                color: .black, radius: 1
                                            ).rotationEffect(.degrees(44))
                                        }
                                    }
                                    .foregroundStyle(enabled ? orange : .white).frame(width: 37, height: 37)
                                    .background(.black.opacity(0.44), in: Circle()).overlay(
                                        Circle().stroke(.white.opacity(0.10), lineWidth: 0.7))
                            }.disabled(model.locked)
                        }
                        Spacer()
                        if model.recipe.camera.id == "GHALF" && !model.movie {
                            Button {
                                model.toggleCollage()
                            } label: {
                                Image(systemName: "rectangle.split.2x1").foregroundStyle(
                                    model.collage ? orange : .white
                                )
                                .frame(width: 37, height: 37).background(.black.opacity(0.44), in: Circle())
                            }.disabled(model.locked)
                        }
                    }
                }.padding(.bottom, size.width > size.height && model.recipe.camera.id == "HF20" ? 43 : 8)
            }.padding(10)
            if model.countdown > 0 {
                Text("\(model.countdown)").font(.system(size: 92, weight: .thin)).shadow(radius: 8)
                    .allowsHitTesting(false)
            }
            if biasStart != nil {
                Text(String(format: "%+.1f", model.exposure)).font(.title3.monospacedDigit()).padding(8).background(
                    .black.opacity(0.6), in: Capsule()
                ).allowsHitTesting(false)
            }
        }
    }
    private func failure(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.fill").font(.title2)
            Text(message).multilineTextAlignment(.center).font(.callout)
            Button(localized("重试", "Retry")) { model.prepare() }.foregroundStyle(orange)
            #if os(iOS)
                Button(label("action.go-to-settings", "Open Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            #endif
        }.padding(18).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18)).padding(18)
    }
    private var capsule: some View {
        HStack(spacing: 0) {
            Button {
                model.delay = model.delay == 0 ? 3 : model.delay == 3 ? 10 : 0
            } label: {
                TimerSymbol(delay: model.delay, size: 18).frame(width: 40, height: 38)
            }.disabled(model.movie).accessibilityLabel(label("camera.quick-setting.timer", "Timer"))
            Button {
                dial = .aperture
            } label: {
                Image(systemName: "camera.aperture").foregroundStyle(model.aperture == nil ? .white : orange).frame(
                    width: 40, height: 38)
            }.accessibilityLabel(label("camera.aperture.title", "Lens Aperture"))
            Button {
                dial = .quick
            } label: {
                VStack(spacing: 3) {
                    ForEach(0..<2, id: \.self) { _ in
                        HStack(spacing: 1.75) {
                            ForEach(0..<3, id: \.self) { _ in Circle().fill(.white).frame(width: 4.35, height: 4.35)
                            }
                        }
                    }
                }.frame(width: 40, height: 38).contentShape(Rectangle())
            }.accessibilityIdentifier("camera.controls").accessibilityLabel(label("settings.title", "Settings"))
        }.font(.system(size: 18, weight: .medium)).padding(.horizontal, 4)
            .background(.black.opacity(0.43), in: Capsule()).overlay(
                Capsule().strokeBorder(.white.opacity(0.09), lineWidth: 0.7))
    }
    private func zoom(_ z: Double) {
        guard !model.recording || (z < 1) == (model.zoom < 1) else { return }
        model.setZoom(z)
        revealZoom = true; endZoom?.cancel()
        endZoom = Task {
            try? await Task.sleep(nanoseconds: 900_000_000); if !Task.isCancelled { revealZoom = false }
        }
    }
    private func focalPanel(maxWidth: CGFloat) -> some View {
        let points = [13, 24, 35, 50, 100].filter { value in
            if value == 13 { return model.supportsWide && !model.front }
            return value == 24 || Double(value) / 24 <= model.maxZoom + 0.17
        }
        let selected = points.min { abs(Double($0) - 24 * model.zoom) < abs(Double($1) - 24 * model.zoom) }
        let w = max(26, min(37, (maxWidth - 126) / CGFloat(max(1, points.count))))
        return HStack(spacing: 0) {
            ForEach(points, id: \.self) { mm in
                Button {
                    zoom(mm == 13 ? 0.5 : mm == 100 ? 4.0 : Double(mm) / 24)
                } label: {
                    VStack(spacing: 0) {
                        Text("\(mm)").font(.system(size: 14, weight: .medium)).monospacedDigit()
                        if [13, 24, 100].contains(mm) {
                            Text(mm == 13 ? ".5x" : mm == 24 ? "1x" : "4x").font(.system(size: 9, weight: .medium))
                        }
                    }.frame(width: w, height: 36).foregroundStyle(selected == mm ? orange : .white)
                        .background(selected == mm ? Color.black.opacity(0.58) : .clear, in: Capsule())
                }.accessibilityLabel("\(mm) mm")
            }
        }.padding(.horizontal, 3).padding(.vertical, 1).background(.black.opacity(0.40), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.6))
    }
    private func actionRow(width: CGFloat, scale: CGFloat, vertical: Bool = false) -> some View {
        let count: CGFloat = filmBody ? 3 : 4
        let slot = (width - 40) / count
        let diameter = 48 * max(0.87, scale)
        let axis = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return axis {
            if !filmBody {
                Button {
                    dial = .whiteBalance
                } label: {
                    VStack(spacing: 1) {
                        Artwork(name: "WhiteBalanceThermometer").frame(width: 18, height: 19)
                        Text(
                            abs(model.recipe.temperature) < 0.01 && abs(model.recipe.tint) < 0.01
                                ? label("camera.aperture.auto", "Auto")
                                : String(format: "%.0f", model.recipe.colorTemperature)
                        ).font(.system(size: 10, weight: .semibold))
                    }.circleButton(diameter)
                }.accessibilityIdentifier("camera.whiteBalance").frame(
                    width: vertical ? diameter : slot, height: vertical ? slot : nil)
            }
            Button {
                dial = .exposure
            } label: {
                VStack(spacing: 1) {
                    Image(systemName: "sun.max.fill").font(.system(size: 18))
                    Text(String(format: "%.1f", model.exposure)).font(.system(size: 10, weight: .semibold))
                }.circleButton(diameter)
            }.frame(width: vertical ? diameter : slot, height: vertical ? slot : nil)
            Button {
                model.toggleFlash()
            } label: {
                Image(systemName: "bolt.fill").font(.system(size: 22)).foregroundStyle(
                    model.flash ? orange : .white
                ).circleButton(diameter)
            }.frame(width: vertical ? diameter : slot, height: vertical ? slot : nil).disabled(model.locked)
            Button {
                model.flip()
            } label: {
                Image(systemName: "camera.rotate.fill").font(.system(size: 21)).circleButton(diameter)
            }.accessibilityIdentifier("camera.flip").accessibilityLabel(localized("切换前后镜头", "Switch camera")).frame(
                width: vertical ? diameter : slot, height: vertical ? slot : nil
            ).disabled(model.locked)
        }
    }
    private func inlineDial(_ wb: Bool) -> some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: wb ? 3 : 6) {
                if wb {
                    dialTitle(
                        label("camera.white-balance.temperature", "Color Temperature"),
                        String(format: "%.0f K", model.recipe.colorTemperature))
                    ExposureRail(value: $model.recipe.temperature, limit: 1)
                        .accessibilityLabel(label("camera.white-balance.temperature", "Temperature"))
                    dialTitle(
                        label("camera.white-balance.tint", "Tint"), String(format: "%+.0f", model.recipe.tint * 100)
                    )
                    ExposureRail(value: $model.recipe.tint, limit: 1)
                        .accessibilityLabel(label("camera.white-balance.tint", "Tint"))
                } else {
                    dialTitle(label("camera.exposure.label", "Exposure"), String(format: "%.1f", model.exposure))
                    ExposureRail(value: Binding(get: { model.exposure }, set: { model.setBias($0) }), limit: 2)
                        .accessibilityLabel(label("camera.exposure.label", "Exposure"))
                }
            }
            VStack(spacing: 7) {
                if wb {
                    Button {
                        var next = model.recipe
                        next.temperature = 0; next.tint = 0; model.recipe = next
                    } label: {
                        Text(label("camera.white-balance.automatic", "Auto")).font(
                            .system(size: 12, weight: .semibold)
                        )
                        .foregroundStyle(
                            model.recipe.temperature == 0 && model.recipe.tint == 0 ? Brand.orange : .white
                        )
                        .circleButton(44)
                    }
                }
                Button {
                    dial = nil
                } label: {
                    Image(systemName: "checkmark").font(.title3).circleButton(wb ? 44 : 49)
                }
                .accessibilityLabel(label(wb ? "camera.white-balance.close" : "camera.exposure.close", "Close"))
            }
        }
    }
    private func dialTitle(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).lineLimit(1).minimumScaleFactor(0.7)
            Text(value).foregroundStyle(.blue).bold().monospacedDigit().fixedSize()
        }.font(.system(size: 15))
    }
    private func shutterRow(width: CGFloat, scale: CGFloat, vertical: Bool = false) -> some View {
        let axis = vertical ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return axis {
            AlbumButton(model: model, size: 70 * scale, showPreview: $showLast)
            Spacer()
            Button {
                model.shutter()
            } label: {
                if model.live && model.countdown == 0 && !model.repeating {
                    LiveShutter(scale: scale, progress: model.liveProgress)
                } else {
                    ZStack {
                        Circle().strokeBorder(.white, lineWidth: 1.65).frame(width: 80 * scale, height: 80 * scale)
                        if model.recording || model.repeating || model.countdown > 0 {
                            RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30)
                        } else {
                            Circle().fill(model.movie ? Color.red : .white).frame(
                                width: 73.5 * scale, height: 73.5 * scale)
                        }
                    }
                }
            }.contextMenu {
                Button(model.movie ? localized("照片", "Photo") : label("camera.mode.video", "Video")) {
                    if !model.locked { model.changeMode() }
                }
                Button(label("editor.category.adjust", "Adjust")) { if !model.locked { model.selection = .adjust } }
            }.disabled(!model.ready || (model.busy && !model.repeating))
                .accessibilityIdentifier("camera.shutter")
                .accessibilityLabel(
                    model.recording
                        ? localized("停止录像", "Stop")
                        : model.repeating
                            ? label("camera.interval.stop", "Stop interval shooting")
                            : model.movie
                                ? localized("录制", "Record")
                                : model.live
                                    ? localized("拍摄实况照片", "Take Live Photo")
                                    : label("camera.interval.shutter", "Capture"))
            Spacer()
            Button {
                model.selection = .cameras
            } label: {
                Artwork(name: model.recipe.camera.artwork).frame(width: 70 * scale, height: 70 * scale)
                    .contentShape(Rectangle())
            }.disabled(model.locked).accessibilityIdentifier("camera.picker").accessibilityLabel(
                label("camera.film.current", "Current camera") + " " + model.recipe.camera.name)
        }.frame(width: vertical ? 80 * scale : width - 50 * scale, height: vertical ? width - 50 * scale : nil)
    }
}

struct TimerSymbol: View {
    var delay: Int
    var size: CGFloat
    var body: some View {
        Image(systemName: "timer").font(.system(size: size, weight: .semibold))
            .overlay(alignment: .bottomTrailing) {
                if delay != 0 {
                    Text(delay < 0 ? "∞" : "\(delay)").font(.system(size: size * 0.55, weight: .bold)).offset(
                        x: 3, y: 3
                    )
                    .shadow(color: .black, radius: 2)
                }
            }.foregroundStyle(delay == 0 ? Color.white : Brand.orange)
    }
}
struct ExposureRail: View {
    @Binding var value: Double
    let limit: Double
    var body: some View {
        GeometryReader { g in
            let run = max(1, g.size.width - 16)
            Capsule().fill(Color(white: 0.15)).frame(height: 21)
                .overlay(alignment: .leading) {
                    Capsule().fill(.white).frame(width: 16, height: 25).offset(
                        x: run * (value + limit) / (limit * 2))
                }
                .frame(height: 27).contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { e in
                        let position = min(1, max(0, (e.location.x - 8) / run))
                        let amount = position * limit * 2 - limit
                        value = (amount * 20).rounded() / 20
                    }
                ).onTapGesture(count: 2) { value = 0 }
        }.frame(height: 27)
            .accessibilityElement(children: .ignore).accessibilityValue(String(format: "%.2f", value))
            .accessibilityAdjustableAction { step in
                value = min(limit, max(-limit, value + (step == .increment ? 0.05 : -0.05)))
            }
    }
}
