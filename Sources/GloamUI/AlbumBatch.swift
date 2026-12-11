import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct BatchRequest: Identifiable {
    let id = UUID()
    let items: [Shot]
    var settings: RecipeTransfer?
}

struct AlbumBatchView: View {
    @ObservedObject var model: CameraStore
    let request: BatchRequest
    let completed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var camera: CameraStyle?
    @State private var processing = false
    @State private var confirm = false
    @State private var done = 0
    @State private var failed = 0
    @State private var finished = false
    @State private var stop = false
    private var operation: BatchOperation? {
        if let settings = request.settings { return .transfer(settings) }
        if let camera { return .camera(camera) }
        return nil
    }
    private var title: String {
        request.settings == nil
            ? label("album.cameraSwitch.title", "Change Camera")
            : label("album.action.paste-parameters", "Paste Current Settings")
    }
    private var changes: [Shot] {
        guard let operation else { return [] }
        return request.items.filter { operation.skipReason(for: $0) == nil }
    }
    var body: some View {
        NavigationStack {
            Group {
                if processing {
                    VStack(spacing: 20) {
                        Text(
                            request.settings == nil
                                ? label("album.cameraSwitch.processing", "Changing camera")
                                : label("album.paste.progress", "Pasting settings")
                        ).font(.headline)
                        ProgressView(value: Double(done), total: Double(max(1, changes.count)))
                        Text("\(done) / \(changes.count)").monospacedDigit()
                        Text(label("album.processing.subtitle", "Keep the app open while processing.")).font(
                            .footnote
                        ).foregroundStyle(.secondary)
                        Button(localized("完成当前照片后停止", "Stop after this photo")) { stop = true }.disabled(stop)
                    }.padding(24)
                } else if finished {
                    VStack(spacing: 18) {
                        Image(systemName: failed == 0 ? "checkmark.circle" : "exclamationmark.triangle").font(
                            .largeTitle
                        ).foregroundStyle(Brand.orange)
                        Text(
                            localized(
                                "已处理 \(done-failed) 张，跳过 \(request.items.count-done) 张，失败 \(failed) 张",
                                "Updated \(done-failed) · Skipped \(request.items.count-done) · Failed \(failed)")
                        )
                        .multilineTextAlignment(.center)
                        Button(localized("完成", "Done")) { close() }
                    }.padding()
                } else {
                    selection
                }
            }.navigationTitle(title)
                .toolbar {
                    if !processing && !finished {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(localized("取消", "Cancel")) { dismiss() }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(localized("应用", "Apply")) { confirm = true }.disabled(changes.isEmpty)
                        }
                    }
                }
                .confirmationDialog(
                    request.settings == nil
                        ? label("album.cameraSwitch.batch.confirmTitle", "Confirm Camera Effect Change") : title,
                    isPresented: $confirm, titleVisibility: .visible
                ) {
                    Button(title + " (\(changes.count))") { run() }
                    Button(localized("取消", "Cancel"), role: .cancel) {}
                } message: {
                    Text(
                        request.settings == nil
                            ? label(
                                "album.cameraSwitch.batch.irreversible",
                                "Existing adjustments will be replaced. RAW originals are kept.")
                            : label("album.paste.confirmation-message", "Apply settings to matching cameras?"))
                }
        }.tint(Brand.orange).preferredColorScheme(.dark).interactiveDismissDisabled(processing || finished)
    }
    private var selection: some View {
        List {
            Text(
                request.settings == nil
                    ? label("album.cameraSwitch.batch.explanation", "Choose a camera to apply its look.")
                    : label("album.paste.confirmation-message", "Apply settings to matching cameras?")
            )
            .font(.callout).foregroundStyle(.secondary)
            if request.settings == nil {
                ForEach(model.available.filter { $0.id != "HF20" }) { item in
                    Button {
                        camera = item
                    } label: {
                        HStack {
                            Artwork(name: item.artwork).frame(width: 56, height: 46)
                            Text(item.name).foregroundStyle(.white)
                            Spacer()
                            if camera == item { Image(systemName: "checkmark.circle.fill") }
                        }.contentShape(Rectangle())
                    }
                }
            }
            if let operation {
                let reasons = request.items.compactMap { operation.skipReason(for: $0) }
                Section {
                    count(localized("已选", "Selected"), request.items.count)
                    count(localized("可处理", "Eligible"), changes.count)
                    count(
                        localized("相机不同", "Different cameras"), reasons.filter { $0 == .differentCamera }.count,
                        hideZero: true)
                    count(
                        localized("缺少原片", "Missing originals"), reasons.filter { $0 == .noRaw }.count,
                        hideZero: true)
                    count("MAX", reasons.filter { $0 == .maxCapture }.count, hideZero: true)
                    count(localized("无需更改", "Unchanged"), reasons.filter { $0 == .unchanged }.count, hideZero: true)
                    count(
                        localized("不支持", "Unsupported"), reasons.filter { $0 == .unsupported }.count, hideZero: true
                    )
                }
            }
        }
    }
    @ViewBuilder private func count(_ title: String, _ value: Int, hideZero: Bool = false) -> some View {
        if value > 0 || !hideZero { LabeledContent(title, value: String(value)) }
    }
    private func close() { completed(); dismiss() }
    private func run() {
        guard let operation, !processing else { return }
        let items = changes
        processing = true
        Task {
            for shot in items {
                if stop || Task.isCancelled { break }
                guard let style = operation.proposed(for: shot) else { continue }
                do {
                    let replacement = try await model.roll.saveEdit(of: shot, recipe: style)
                    model.replaceShot(replacement)
                } catch { failed += 1 }
                done += 1
            }
            processing = false; finished = true
        }
    }
}
