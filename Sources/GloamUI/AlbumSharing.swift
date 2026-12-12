import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif
#if os(iOS)
    import PhotosUI
    import UIKit
#endif

struct ShareSelection: Identifiable {
    let id = UUID()
    let items: [Shot]
    let format: ShareFiles.Format
}

struct AlbumShareState {
    var selection = [Shot]()
    var request: ShareSelection?
    mutating func prepare(_ items: [Shot]) {
        guard !items.isEmpty else { return }
        if items.contains(where: { $0.hasRaw || $0.kind == .livePhoto || ($0.heic == true && $0.revision == nil) })
        {
            selection = items
        } else {
            open(items, .processed)
        }
    }
    mutating func open(_ items: [Shot], _ format: ShareFiles.Format) {
        guard !items.isEmpty else { return }
        selection = []
        request = ShareSelection(items: items, format: format)
    }
}

struct AlbumSharing: ViewModifier {
    let roll: PhotoRoll
    @Binding var state: AlbumShareState
    func body(content: Content) -> some View {
        content.confirmationDialog(
            state.selection.count > 1
                ? label("album.share.select-content", "Choose What to Share")
                : label("album.share.select-type", "Choose Share Type"),
            isPresented: Binding(get: { !state.selection.isEmpty }, set: { if !$0 { state.selection = [] } }),
            titleVisibility: .visible,
            presenting: state.selection
        ) { selection in
            let live = selection.contains { $0.kind == .livePhoto }
            let movies = selection.contains { $0.kind == .movie }
            let stills = selection.filter { $0.kind != .movie }
            let negatives = selection.filter(\.hasRaw)
            Button(
                live && selection.count == 1
                    ? "Live Photo"
                    : (movies || live
                        ? label("album.action.share", "Share") : label("album.share.photo", "Share Photo"))
            ) { state.open(selection, .processed) }
            if live || selection.contains(where: { roll.output($0).pathExtension == "heic" }) {
                Button(label("album.share.photo-jpeg", "Share Photo (JPEG)") + (movies ? " (\(stills.count))" : ""))
                { state.open(stills, .jpeg) }
            }
            if !negatives.isEmpty {
                Button(
                    label("album.share.raw", "Share RAW Original")
                        + (negatives.count != selection.count ? " (\(negatives.count))" : "")
                ) { state.open(negatives, .raw) }
            }
            Button(localized("取消", "Cancel"), role: .cancel) {}
        }
        .sheet(item: $state.request) { request in
            PreparedShare(roll: roll, request: request)
        }
    }
}

private struct PreparedShare: View {
    let roll: PhotoRoll
    let request: ShareSelection
    @Environment(\.dismiss) private var dismiss
    @State private var files: ShareFiles?
    @State private var failure: String?
    #if os(iOS)
        @State private var activities: [Any] = []
    #endif
    var body: some View {
        Group {
            if let files {
                #if os(iOS)
                    ShareActivity(files: files, activities: activities, close: { dismiss() }).ignoresSafeArea()
                #else
                    ShareLink(items: files.items.flatMap { [$0.url, $0.pairedVideo].compactMap { $0 } })
                #endif
            } else {
                VStack(spacing: 20) {
                    if let failure { Text(failure) } else { ProgressView() }
                    Button(localized("关闭", "Close")) { dismiss() }
                }.padding(24)
            }
        }.preferredColorScheme(.dark)
            .task {
                guard files == nil else { return }
                do {
                    let batch = try await ShareFiles.prepare(request.items, roll: roll, format: request.format)
                    #if os(iOS)
                        var payload = [Any]()
                        for item in batch.items {
                            try Task.checkCancellation()
                            if let video = item.pairedVideo {
                                let photo = try await LiveShareRequest().load(photo: item.url, video: video)
                                payload.append(photo)
                            } else {
                                payload.append(item.url)
                            }
                        }
                        activities = payload
                    #endif
                    try Task.checkCancellation()
                    files = batch
                } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
    }
}

#if os(iOS)
    /// Local paired resources can be loaded without reading the system photo library.
    @MainActor private final class LiveShareRequest {
        private var pending: CheckedContinuation<PHLivePhoto, Error>?
        private var id: PHLivePhotoRequestID?
        private var timeout: Task<Void, Never>?
        func load(photo: URL, video: URL) async throws -> PHLivePhoto {
            try Task.checkCancellation()
            return try await withTaskCancellationHandler(
                operation: {
                    try await withCheckedThrowingContinuation { continuation in
                        pending = continuation
                        timeout = Task { [weak self] in
                            try? await Task.sleep(nanoseconds: 15_000_000_000)
                            if !Task.isCancelled { self?.end(.failure(CameraProblem.cannotDecode)) }
                        }
                        id = PHLivePhoto.request(
                            withResourceFileURLs: [photo, video], placeholderImage: nil, targetSize: .zero,
                            contentMode: .aspectFit
                        ) { [weak self] result, info in
                            guard (info[PHLivePhotoInfoIsDegradedKey] as? Bool) != true else { return }
                            let error = info[PHLivePhotoInfoErrorKey] as? Error
                            DispatchQueue.main.async {
                                if let result {
                                    self?.end(.success(result))
                                } else {
                                    self?.end(.failure(error ?? CameraProblem.cannotDecode))
                                }
                            }
                        }
                    }
                }, onCancel: { Task { @MainActor in self.end(.failure(CancellationError())) } })
        }
        private func end(_ result: Result<PHLivePhoto, Error>) {
            guard let callback = pending else { return }
            pending = nil
            timeout?.cancel()
            timeout = nil
            if case .failure = result, let id { PHLivePhoto.cancelRequest(withRequestID: id) }
            id = nil
            callback.resume(with: result)
        }
    }

    private struct ShareActivity: UIViewControllerRepresentable {
        let files: ShareFiles
        let activities: [Any]
        let close: () -> Void
        func makeUIViewController(context: Context) -> UIActivityViewController {
            let controller = UIActivityViewController(activityItems: activities, applicationActivities: nil)
            controller.completionWithItemsHandler = { [files, close] _, _, _, _ in
                withExtendedLifetime(files) { DispatchQueue.main.async { close() } }
            }
            return controller
        }
        func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
    }
#endif
