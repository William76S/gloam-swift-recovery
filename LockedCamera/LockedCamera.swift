import ExtensionKit
import LockedCameraCapture
import SwiftUI

@main
struct GloamLockedCameraCapture: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            LockedFinder(session: session)
        }
    }
}

private struct LockedFinder: View {
    let session: LockedCameraCaptureSession
    @State private var opening = false
    @State private var failed = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Button {
                Task { await launch() }
            } label: {
                VStack(spacing: 18) {
                    Image(systemName: "camera.fill").font(.largeTitle)
                    Text(failed ? LocalizedStringKey("解锁以快速打开 Gloam 相机") : LocalizedStringKey("Gloam 相机"))
                        .font(.headline).multilineTextAlignment(.center)
                }.foregroundStyle(.white)
            }.disabled(opening)
        }.task { await launch() }
    }
    private func launch() async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        let activity = NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture)
        do { try await session.openApplication(for: activity) } catch { failed = true }
    }
}
