import SwiftUI
import WidgetKit
#if os(iOS)
    import AppIntents
    import UIKit
    import Intents
#endif

struct CameraEntry: TimelineEntry {
    var date = Date()
    var cameras = Array(CameraOptions.all.prefix(4))
}
struct CameraProvider: TimelineProvider {
    func placeholder(in context: Context) -> CameraEntry { CameraEntry() }
    func getSnapshot(in context: Context, completion: @escaping (CameraEntry) -> Void) { completion(CameraEntry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CameraEntry>) -> Void) {
        completion(Timeline(entries: [CameraEntry()], policy: .never))
    }
}
#if os(iOS)
    struct SingleProvider: IntentTimelineProvider {
        func placeholder(in context: Context) -> CameraEntry { CameraEntry(cameras: ["T3"]) }
        func getSnapshot(
            for configuration: SingleQuickCameraConfigurationIntent, in context: Context,
            completion: @escaping (CameraEntry) -> Void
        ) {
            let ids = CameraOptions.valid([configuration.camera?.identifier ?? "T3"])
            completion(CameraEntry(cameras: [ids[0]]))
        }
        func getTimeline(
            for configuration: SingleQuickCameraConfigurationIntent, in context: Context,
            completion: @escaping (Timeline<CameraEntry>) -> Void
        ) {
            getSnapshot(for: configuration, in: context) { completion(Timeline(entries: [$0], policy: .never)) }
        }
    }
    struct MultiProvider: IntentTimelineProvider {
        func placeholder(in context: Context) -> CameraEntry { CameraEntry() }
        func getSnapshot(
            for configuration: QuickCameraConfigurationIntent, in context: Context,
            completion: @escaping (CameraEntry) -> Void
        ) {
            completion(
                CameraEntry(cameras: CameraOptions.valid(configuration.cameras?.compactMap(\.identifier) ?? [])))
        }
        func getTimeline(
            for configuration: QuickCameraConfigurationIntent, in context: Context,
            completion: @escaping (Timeline<CameraEntry>) -> Void
        ) {
            getSnapshot(for: configuration, in: context) { completion(Timeline(entries: [$0], policy: .never)) }
        }
    }
#endif

struct QuickLaunchView: View {
    let entry: CameraEntry
    var lockScreen = false
    @Environment(\.widgetFamily) private var family
    private func url(_ id: String) -> URL { URL(string: "gloamcam://shoot/" + id)! }
    private func icon(_ id: String) -> some View {
        VStack(spacing: 4) {
            #if os(iOS)
                if let file = Bundle.main.path(forResource: id + "_Cam_Icon", ofType: "png"),
                    let image = UIImage(contentsOfFile: file)
                {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "camera.fill").font(.title)
                }
            #else
                Image(systemName: "camera.fill").font(.title)
            #endif
            Text(CameraOptions.display(id)).font(.system(size: family == .systemSmall ? 16 : 11, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.6)
        }.foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var rows: Int {
        if #available(iOS 16.0, macOS 14.0, *), family == .systemExtraLarge { return 3 }
        return family == .systemLarge ? 2 : 1
    }
    @ViewBuilder private var content: some View {
        if lockScreen {
            Image(systemName: "camera.fill").font(.title2).widgetURL(url("last"))
                .accessibilityLabel(Text("widget.lock-screen-quick-launch.accessibility"))
        } else if family == .systemSmall {
            let id = entry.cameras.first ?? "T3"
            icon(id).widgetURL(url(id))
        } else {
            let columns = min(4, entry.cameras.count)
            VStack(spacing: 6) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 6) {
                        ForEach(0..<columns, id: \.self) { column in
                            let i = row * columns + column
                            if entry.cameras.indices.contains(i) {
                                let camera = entry.cameras[i]
                                Link(destination: url(camera)) { icon(camera) }
                            }
                        }
                    }
                }
            }
        }
    }
    var body: some View {
        if #available(iOS 17, macOS 14, *) {
            content.containerBackground(for: .widget) { Color(white: 0.065) }
        } else {
            content.padding(12).background(Color(white: 0.065))
        }
    }
}
struct QuickLaunchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "GloamQuickLaunch", provider: CameraProvider()) { entry in
            QuickLaunchView(entry: entry, lockScreen: true)
        }.configurationDisplayName("widget.lock-screen-quick-launch.name").description(
            "widget.lock-screen-quick-launch.description"
        )
        #if os(iOS)
            .supportedFamilies([.accessoryCircular, .accessoryRectangular])
        #else
            .supportedFamilies([.systemSmall])
        #endif
    }
}
#if os(iOS)
    struct SingleQuickCameraWidget: Widget {
        var body: some WidgetConfiguration {
            IntentConfiguration(
                kind: "GloamSingle", intent: SingleQuickCameraConfigurationIntent.self, provider: SingleProvider()
            ) { item in QuickLaunchView(entry: item) }
            .configurationDisplayName("widget.single-quick-camera.name").description(
                "widget.single-quick-camera.description"
            )
            .supportedFamilies([.systemSmall])
        }
    }
    struct QuickCameraWidget: Widget {
        var body: some WidgetConfiguration {
            IntentConfiguration(
                kind: "GloamFavorites", intent: QuickCameraConfigurationIntent.self, provider: MultiProvider()
            ) { item in QuickLaunchView(entry: item) }
            .configurationDisplayName("widget.quick-camera.name").description("widget.quick-camera.description")
            .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
        }
    }
    @available(iOS 18.0, *)
    struct GloamCameraControl: ControlWidget {
        var body: some ControlWidgetConfiguration {
            StaticControlConfiguration(kind: "GloamCameraControl") {
                ControlWidgetButton(action: GloamCameraCaptureIntent()) {
                    Label("Gloam 相机", systemImage: "camera.fill")
                }
            }.displayName("Gloam 相机控制").description("快速进入 Gloam 相机拍摄预览")
        }
    }
#endif
@main struct GloamWidgets: WidgetBundle {
    var body: some Widget {
        QuickLaunchWidget()
        #if os(iOS)
            SingleQuickCameraWidget()
            QuickCameraWidget()
            if #available(iOS 18.0, *) { GloamCameraControl() }
        #endif
    }
}
