import SwiftUI
import WidgetKit

struct CameraEntry: TimelineEntry {
    var date = Date()
}

struct CameraProvider: TimelineProvider {
    func placeholder(in context: Context) -> CameraEntry { CameraEntry() }
    func getSnapshot(in context: Context, completion: @escaping (CameraEntry) -> Void) { completion(CameraEntry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CameraEntry>) -> Void) {
        completion(Timeline(entries: [CameraEntry()], policy: .never))
    }
}

struct QuickLaunchView: View {
    @Environment(\.widgetFamily) var family
    private var compact: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("GLOAM").font(.system(size: 12, weight: .bold, design: .rounded)).tracking(2)
                Spacer()
                Image(systemName: "camera.aperture").font(.title2)
            }
            Spacer()
            Text("T3").font(.system(size: 38, weight: .bold, design: .rounded))
            Text("5207E   /   35 mm").font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Color(red: 0.98, green: 0.69, blue: 0.30))
        }.foregroundStyle(Color.white)
    }

    @ViewBuilder var content: some View {
        switch family {
        case .systemMedium:
            HStack(spacing: 12) {
                ForEach(["T3", "U2", "GRD", "CCD2008"], id: \.self) { camera in
                    Link(destination: URL(string: "gloamcam://shoot/" + camera)!) {
                        VStack(spacing: 13) {
                            Image(systemName: "camera.fill").font(.title2).foregroundStyle(.orange)
                            Text(camera).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }.foregroundStyle(.white)
        #if os(iOS)
            case .accessoryCircular:
                Image(systemName: "camera.fill").font(.title2).widgetURL(URL(string: "gloamcam://shoot/T3"))
            case .accessoryRectangular:
                Label("Gloam · T3", systemImage: "camera.aperture").font(.headline).widgetURL(
                    URL(string: "gloamcam://shoot/T3"))
        #endif
        default:
            compact.widgetURL(URL(string: "gloamcam://shoot/T3"))
        }
    }
    @ViewBuilder var body: some View {
        if #available(iOS 17, macOS 14, *) {
            content.containerBackground(for: .widget) { Color(white: 0.065) }
        } else {
            content.padding(12).background(Color(white: 0.065))
        }
    }
}

@main
struct GloamWidgets: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "GloamQuickLaunch", provider: CameraProvider()) { _ in QuickLaunchView() }
            .configurationDisplayName("Gloam 快速拍摄")
            .description("从主屏幕或锁屏打开相机。")
            #if os(iOS)
                .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
            #else
                .supportedFamilies([.systemSmall, .systemMedium])
            #endif
    }
}
