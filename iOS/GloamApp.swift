import SwiftUI
import AppIntents

@main
struct GloamApp: App {
    @StateObject private var camera = CameraStore()
    @StateObject private var shortcuts = CameraRoute.shared

    var body: some Scene {
        WindowGroup {
            CameraLaunch(model: camera)
                .onReceive(NotificationCenter.default.publisher(for: Notification.Name("Gloam.OpenLastCamera"))) {
                    _ in
                    if !camera.locked { camera.selection = nil }
                }
                .onReceive(shortcuts.$destination) { destination in
                    guard let destination else { return }
                    camera.open(destination)
                    DispatchQueue.main.async { shortcuts.destination = nil }
                }
        }
    }
}

@MainActor
final class CameraRoute: ObservableObject {
    static let shared = CameraRoute()
    @Published var destination: URL?
}

enum CameraChoice: String, AppEnum {
    case t3 = "T3", u2 = "U2", grd = "GRD", fx = "FX", compact = "CCD2008"
    case ccd = "CCD12", half = "GHALF", medium = "M72", g1 = "G1", dv = "HF20"
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "相机模拟"
    static var caseDisplayRepresentations: [CameraChoice: DisplayRepresentation] = [
        .t3: "T3", .u2: "U2", .grd: "GRD", .fx: "FX", .compact: "CCD2008",
        .ccd: "CCD12", .half: "G-HALF", .medium: "M72", .g1: "G1", .dv: "HF20",
    ]
}

struct OpenCameraIntent: AppIntent {
    static var title: LocalizedStringResource = "打开胶片相机"
    static var openAppWhenRun: Bool = true
    @Parameter(title: "相机", default: .t3) var camera: CameraChoice
    @MainActor
    func perform() async throws -> some IntentResult {
        CameraRoute.shared.destination = URL(string: "gloamcam://shoot/" + camera.rawValue)
        return .result()
    }
}

struct CameraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenCameraIntent(), phrases: ["用 \(.applicationName) 拍照", "打开 \(.applicationName) 相机"],
            shortTitle: "打开相机", systemImageName: "camera.fill")
    }
}
