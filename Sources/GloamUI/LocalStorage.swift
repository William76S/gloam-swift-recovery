import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct LocalStorageView: View {
    @ObservedObject var model: CameraStore
    @State private var size: Int64?
    @State private var clearing = false
    @State private var confirm = false
    @State private var rawOnly = false
    @State private var finished = 0
    @State private var total = 0
    @State private var error: String?
    private var rawShots: [Shot] { model.shots.filter(\.hasRaw) }
    private func text(_ key: String, _ fallback: String) -> String { label("storage." + key, fallback) }
    var body: some View {
        List {
            Section {
                LabeledContent(
                    text("used-space", "Space Used"),
                    value: size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                        ?? text("calculating", "Calculating…"))
                LabeledContent(
                    text("photo-count-title", "Photos"),
                    value: CountMessage.photos.string(model.shots.filter { $0.kind != .movie }.count))
                LabeledContent(text("raw-count-title", "RAW Files"), value: CountMessage.raw.string(rawShots.count))
                LabeledContent(
                    label("photo_details.live_badge", "LIVE"),
                    value: String(model.shots.filter { $0.kind == .livePhoto }.count))
                LabeledContent(
                    label("camera.mode.video", "Video"),
                    value: String(model.shots.filter { $0.kind == .movie }.count))
            } header: {
                Text(text("section.overview", "Overview"))
            }
            if model.pendingMax > 0 {
                Section {
                    LabeledContent(localized("待恢复的 MAX 照片", "Pending MAX photos"), value: String(model.pendingMax))
                    Button(localized("重试恢复", "Retry Recovery")) { model.recoverPhotos(manual: true) }
                        .disabled(model.recovering)
                }
            }
            Section {
                cleanup(true)
                cleanup(false)
            } header: {
                Text(text("section.cleanup", "Cleanup"))
            }
            if clearing { ProgressView(value: Double(finished), total: Double(max(total, 1))) }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle(text("title", "Storage")).disabled(clearing)
        .navigationBarBackButtonHidden(clearing)
        .confirmationDialog(
            text(rawOnly ? "delete-all-raw" : "clear-album.confirmation-title", "Delete?"), isPresented: $confirm,
            titleVisibility: .visible
        ) {
            Button(text(rawOnly ? "delete-all-raw" : "clear-album", "Delete"), role: .destructive) { remove() }
            Button(localized("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(
                text(rawOnly ? "delete-all-raw.confirmation" : "clear-album.confirmation", "This cannot be undone.")
            )
        }.task { await measure() }
    }
    private func cleanup(_ raw: Bool) -> some View {
        let key = raw ? "delete-all-raw" : "clear-album"
        return Button(role: .destructive) {
            rawOnly = raw
            confirm = true
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(text(key, "Delete"))
                Text(text(key + ".description", "")).font(.footnote).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.disabled(raw ? rawShots.isEmpty : model.shots.isEmpty)
    }
    private func remove() {
        let items = rawOnly ? rawShots : model.shots
        guard !clearing, !items.isEmpty else { return }
        error = nil; total = items.count; finished = 0; clearing = true
        Task {
            for item in items {
                do {
                    if rawOnly {
                        model.replaceShot(try await model.roll.removeRaw(from: item))
                    } else {
                        try await model.roll.remove(item)
                        model.shots.removeAll { $0.id == item.id }
                        model.favorites.remove(item.id)
                    }
                    finished += 1
                } catch { self.error = error.localizedDescription; break }
            }
            await measure()
            clearing = false
        }
    }
    private func measure() async {
        let url = model.roll.root
        size = await Task.detached(priority: .utility) {
            var count: Int64 = 0
            let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
            while let file = files?.nextObject() as? URL {
                count += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            return count
        }.value
    }
}

struct DiagnosticView: View {
    @ObservedObject var model: CameraStore
    @State private var confirm = false
    var body: some View {
        List {
            Section {
                LabeledContent(
                    label("diagnostic.current-size", "Current Size"),
                    value: ByteCountFormatter.string(
                        fromByteCount: Int64(model.events.joined(separator: "\n").utf8.count), countStyle: .file))
                LabeledContent(
                    label("diagnostic.max-retention", "Maximum Retention"),
                    value: localized("最近 200 条", "Last 200 events"))
                Button(label("diagnostic.clear-action", "Clear Diagnostic Log"), role: .destructive) {
                    confirm = true
                }.disabled(model.events.isEmpty)
            } header: {
                Text(label("diagnostic.section.overview", "Overview"))
            }
            Section {
                if model.events.isEmpty {
                    Text(label("diagnostic.no-files", "No Diagnostic Logs")).foregroundStyle(.secondary)
                }
                ForEach(model.events.indices.reversed(), id: \.self) { index in
                    Text(model.events[index]).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            } header: {
                Text(label("diagnostic.section.files", "Stored Logs"))
            }
        }
        .navigationTitle(label("diagnostic.title", "Diagnostic Log"))
        .confirmationDialog(
            label("diagnostic.clear-title", "Clear Diagnostic Log?"), isPresented: $confirm,
            titleVisibility: .visible
        ) {
            Button(label("diagnostic.clear", "Clear"), role: .destructive) { model.events = [] }
            Button(localized("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(label("diagnostic.clear-message", "All entries will be deleted."))
        }
    }
}
