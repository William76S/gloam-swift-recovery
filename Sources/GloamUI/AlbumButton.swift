import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

private struct AlbumPressStyle: ButtonStyle {
    let changed: (Bool) -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.78 : 1)
            .onChange(of: configuration.isPressed, perform: changed)
    }
}

/// Let the standard button own tap recognition. Only a sustained press on a
/// populated roll consumes the action and presents a transient preview.
struct AlbumButton: View {
    @ObservedObject var model: CameraStore
    let size: CGFloat
    @Binding var showPreview: Bool
    @State private var hold: Task<Void, Never>?
    @State private var consumed = false

    var body: some View {
        Button {
            defer { consumed = false }
            guard !consumed, !model.locked else { return }
            model.selection = .roll
        } label: {
            ZStack {
                if let shot = model.shots.first {
                    DiskImage(url: model.roll.preview(shot)).clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Image(systemName: "photo.fill").font(.system(size: 17))
                }
            }.frame(width: size, height: size).contentShape(Rectangle())
        }
        .overlay {
            if model.pendingVideos > 0 {
                ProgressView().padding(7).background(.black.opacity(0.6), in: Circle()).allowsHitTesting(false)
            }
        }
        .accessibilityLabel(label("album.filter.all-photos", "Photos"))
        .accessibilityIdentifier("camera.album")
        .accessibilityHint(label("album.quick-preview.tip.title", "Hold to preview the latest photo."))
        .disabled(model.locked)
        .buttonStyle(AlbumPressStyle(changed: pressed))
        .onDisappear { pressed(false) }
    }

    private func pressed(_ down: Bool) {
        hold?.cancel()
        hold = nil
        if !down { showPreview = false; return }
        consumed = false
        guard !model.shots.isEmpty, !model.locked else { return }
        hold = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 280_000_000) } catch { return }
            guard !Task.isCancelled, model.selection == nil, !model.locked, !model.shots.isEmpty else { return }
            consumed = true
            showPreview = true
        }
    }
}
