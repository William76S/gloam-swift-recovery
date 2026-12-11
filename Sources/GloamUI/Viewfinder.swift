import SwiftUI
import PhotosUI
#if SWIFT_PACKAGE
    import GloamKit
#endif
#if os(iOS)
    import UIKit
#endif

extension Color {
    static let amber = Color(red: 0.98, green: 0.69, blue: 0.30)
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
                Color.graphite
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
            let limit = maxSize
            let result = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                let renderer = FilmRenderer.shared
                guard let im = try? renderer.decode(data, maxSide: limit) else { return nil }
                return try? renderer.cgImage(im)
            }.value
            if !Task.isCancelled { photo = result }
        }
    }
}

struct RoundTool: View {
    let symbol: String
    let title: String
    var active = false
    let action: () -> Void
    init(_ symbol: String, _ title: String, active: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol; self.title = title; self.active = active; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Circle())
                .foregroundStyle(active ? Color.amber : Color.white)
        }.buttonStyle(.plain).accessibilityLabel(title)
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

public struct Viewfinder: View {
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var model: CameraStore
    @State private var focusPoint: CGPoint?
    @State private var focusHide: Task<Void, Never>?
    @State private var pinchStart: Double?
    @State private var biasStart: Double?
    @State private var showEV = false

    public init(model: CameraStore) { self.model = model }
    public var body: some View {
        GeometryReader { proxy in
            let landscape = proxy.size.width > proxy.size.height && proxy.size.height < 550
            Group {
                if landscape {
                    HStack(spacing: 10) {
                        finder
                        VStack(spacing: 0) {
                            top; controls; films; shutterBar
                        }.frame(width: min(340, proxy.size.width * 0.42))
                    }
                } else {
                    VStack(spacing: 0) {
                        top
                        finder
                        controls
                        films
                        shutterBar
                    }.frame(maxWidth: 720)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 10).padding(.bottom, 6)
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark).tint(.amber)
        .onAppear { model.activate() }
        .onChange(of: phase) { p in
            if p == .active { model.activate() }
            if p == .background { model.pause() }
        }
        .onOpenURL { model.open($0) }
        .onChange(of: model.selection) { model.panelChanged($0) }
        .sheet(item: $model.selection) { panel in
            Group {
                switch panel {
                case .cameras: CameraPicker(model: model)
                case .settings: PreferencesView(model: model)
                case .roll: LibraryView(model: model)
                case .adjust: QuickAdjustView(model: model)
                }
            }.preferredColorScheme(.dark).tint(.amber)
                #if os(macOS)
                    .frame(minWidth: 570, minHeight: 620)
                #endif
        }
    }

    private var top: some View {
        HStack(spacing: 3) {
            RoundTool(model.flash ? "bolt.fill" : "bolt.slash", "闪光灯", active: model.flash) { model.flash.toggle() }
                .disabled(!model.canFlash || model.movie || model.options.saveRaw)
            Menu {
                ForEach([0, 3, 5, 10, -1], id: \.self) { sec in
                    Button(sec == -1 ? "每 3 秒一张" : sec == 0 ? "关闭倒计时" : "\(sec) 秒") {
                        model.delay = sec
                        if sec == -1 { model.collage = false; model.firstHalf = nil }
                    }
                }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "timer")
                    if model.delay != 0 { Text(model.delay < 0 ? "∞" : "\(model.delay)") }
                }.font(.system(size: 16, weight: .medium)).frame(minWidth: 36, minHeight: 44)
                    .foregroundStyle(model.delay == 0 ? Color.white : Color.amber)
            }.disabled(model.movie)
            Spacer()
            Button {
                model.selection = .cameras
            } label: {
                HStack(spacing: 6) {
                    Text(model.recipe.camera.name).font(.system(size: 17, weight: .bold, design: .rounded))
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }.padding(.horizontal, 14).frame(height: 36).background(Color.graphite, in: Capsule())
            }.buttonStyle(.plain).accessibilityLabel("切换相机模拟")
            Spacer()
            RoundTool("slider.horizontal.3", "调色") { model.selection = .adjust }
            RoundTool("gearshape", "相机设置") { model.selection = .settings }
        }.padding(.vertical, 4).disabled(model.locked)
    }

    private var finder: some View {
        GeometryReader { frame in
            let size = frame.size
            ZStack {
                Color(white: 0.045)
                if let image = model.preview {
                    let factor = min(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
                    let w = CGFloat(image.width) * factor, h = CGFloat(image.height) * factor
                    Image(decorative: image, scale: 1).resizable().frame(width: w, height: h)
                        .overlay {
                            if model.options.grid { Thirds().stroke(.white.opacity(0.32), lineWidth: 0.55) }
                        }
                        .overlay {
                            if let p = focusPoint {
                                Rectangle().stroke(Color.amber, lineWidth: 1.6).frame(width: 62, height: 62)
                                    .position(p)
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(
                            SpatialTapGesture().onEnded { tap in
                                guard w > 0, h > 0 else { return }
                                focusPoint = tap.location
                                model.focus(CGPoint(x: tap.location.x / w, y: tap.location.y / h))
                                focusHide?.cancel()
                                focusHide = Task {
                                    try? await Task.sleep(nanoseconds: 1_300_000_000);
                                    if !Task.isCancelled { focusPoint = nil }
                                }
                            }
                        )
                        .simultaneousGesture(
                            MagnificationGesture().onChanged { value in
                                if pinchStart == nil { pinchStart = model.zoom }
                                model.setZoom((pinchStart ?? 1) * value)
                            }.onEnded { _ in pinchStart = nil }
                        )
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 18).onChanged { e in
                                if biasStart == nil { biasStart = model.exposure }
                                model.setBias((biasStart ?? 0) - e.translation.height / 110)
                                showEV = true
                            }.onEnded { _ in
                                biasStart = nil; showEV = false
                            })
                } else if model.unavailable == nil {
                    ProgressView()
                }
                if let why = model.unavailable {
                    VStack(spacing: 12) {
                        Image(systemName: "camera.fill").font(.largeTitle)
                        Text(why).multilineTextAlignment(.center).font(.callout)
                        Button("重新连接") { model.prepare() }
                        #if os(iOS)
                            Button("系统设置") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                        #endif
                        Button("打开相册") { model.selection = .roll }
                    }.padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
                if model.countdown > 0 {
                    Text("\(model.countdown)").font(.system(size: 94, weight: .thin)).shadow(radius: 8)
                }
                VStack {
                    if model.recording, let start = model.recordingStarted {
                        HStack {
                            Circle().fill(.red).frame(width: 8, height: 8);
                            Text(start, style: .timer).monospacedDigit()
                        }
                        .fixedSize().padding(8).background(.black.opacity(0.6), in: Capsule())
                    }
                    if let toast = model.toast {
                        Text(toast).font(.callout).multilineTextAlignment(.center).padding(10).background(
                            .black.opacity(0.8), in: Capsule())
                    }
                    if showEV {
                        Text(String(format: "EV %+.1f", model.exposure)).monospacedDigit().foregroundStyle(
                            Color.amber)
                    }
                    Spacer()
                    if model.firstHalf != nil {
                        Button("重拍第一格") { model.firstHalf = nil }.padding(8).background(
                            .black.opacity(0.7), in: Capsule())
                    }
                    if model.busy { ProgressView().padding(12).background(.black.opacity(0.65), in: Circle()) }
                }.padding(12)
            }.frame(width: max(0, size.width), height: max(0, size.height)).clipped()
        }.clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var controls: some View {
        HStack {
            Button(model.movie ? "视频" : "照片") { model.changeMode() }
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.amber).frame(width: 60)
            Spacer()
            HStack(spacing: 5) {
                ForEach([1.0, 2.0, 3.0], id: \.self) { z in
                    Button {
                        model.setZoom(z)
                    } label: {
                        Text("\(Int(z))×").font(.system(size: 12, weight: .medium, design: .rounded))
                            .frame(width: 36, height: 32).background(
                                (abs(model.zoom - z) < 0.08 ? Color.amber.opacity(0.23) : Color.clear),
                                in: Capsule())
                    }
                }
            }.background(Color.graphite, in: Capsule())
            Spacer()
            if model.recipe.camera.id == "GHALF" && !model.movie {
                RoundTool("rectangle.split.2x1", "半格拼图", active: model.collage) {
                    model.collage.toggle(); model.firstHalf = nil; model.delay = 0
                }
            }
            Menu {
                ForEach(Crop.allCases, id: \.self) { c in Button(c.rawValue) { model.recipe.crop = c } }
            } label: {
                Text(model.movie ? "16:9" : model.recipe.crop.rawValue).font(.caption.bold()).frame(
                    width: 56, height: 42)
            }
            .disabled(model.movie)
        }.frame(height: 48).buttonStyle(.plain).disabled(model.locked)
    }

    private var films: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(model.recipe.camera.films) { f in
                        Button {
                            model.choose(f)
                        } label: {
                            VStack(spacing: 4) {
                                FilmBadge(film: f).frame(width: 63, height: 40).clipShape(
                                    RoundedRectangle(cornerRadius: 7)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7).stroke(
                                        f.id == model.recipe.filmID ? Color.amber : Color.clear, lineWidth: 1.5))
                                Text(f.name).font(.system(size: 10, weight: .medium)).lineLimit(1)
                                    .foregroundStyle(
                                        f.id == model.recipe.filmID ? Color.amber : .white.opacity(0.72))
                            }
                        }.buttonStyle(.plain).id(f.id)
                    }
                }.padding(2)
            }.frame(height: 66).disabled(model.locked)
                .onChange(of: model.recipe.filmID) { id in withAnimation { reader.scrollTo(id, anchor: .center) } }
                .onAppear { reader.scrollTo(model.recipe.filmID, anchor: .center) }
        }
    }
    private var shutterBar: some View {
        HStack {
            Button {
                model.selection = .roll
            } label: {
                Group {
                    if let shot = model.shots.first {
                        DiskImage(url: model.roll.preview(shot))
                    } else {
                        Image(systemName: "photo.on.rectangle").font(.title2)
                    }
                }.frame(width: 52, height: 52).background(Color.graphite).clipShape(
                    RoundedRectangle(cornerRadius: 10))
            }.disabled(model.locked).accessibilityLabel("相册")
            Spacer()
            Button {
                model.shutter()
            } label: {
                ZStack {
                    Circle().stroke(.white, lineWidth: 3).frame(width: 74, height: 74)
                    if model.recording || model.repeating || model.countdown > 0 {
                        RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30)
                    } else {
                        Circle().fill(model.movie ? Color.red : Color.white).frame(width: 62, height: 62)
                    }
                }.frame(width: 84, height: 84)
            }.disabled(!model.ready || (model.busy && !model.repeating)).accessibilityLabel(
                model.recording ? "停止录制" : model.movie ? "开始录制" : "拍照")
            Spacer()
            RoundTool("arrow.triangle.2.circlepath.camera", "切换前后镜头") { model.flip() }
                .frame(width: 52, height: 52).background(Color.graphite, in: Circle()).disabled(model.locked)
        }.padding(.horizontal, 30).padding(.vertical, 6).buttonStyle(.plain)
    }
}

struct FilmBadge: View {
    let film: Film
    var body: some View {
        if let url = Resources.image(film.artwork) {
            DiskImage(url: url, maxSize: 220)
        } else {
            LinearGradient(
                colors: [
                    Color(hue: (film.warmth + 1.0) * 0.33, saturation: film.saturation * 0.48, brightness: 0.90),
                    Color(hue: 0.63, saturation: 0.56, brightness: 0.24),
                ], startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .overlay(Image(systemName: "film").foregroundStyle(.white.opacity(0.72)))
        }
    }
}
