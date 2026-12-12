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
    @State private var plan: BatchSelection?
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
        guard let plan, plan.cameraID == camera?.id else { return [] }
        return plan.eligible
    }
    private func batchText(_ key: String, _ fallback: String) -> String {
        label("album.cameraSwitch.batch." + key, fallback)
    }
    private var confirmation: String {
        guard let camera else {
            return label("album.paste.confirmation-message", "Apply settings to matching cameras?")
        }
        let amount = String(
            format: batchText("confirm", "Apply the %2$@ look to %1$ld photos."), changes.count, camera.name)
        return amount + "\n"
            + batchText("irreversible", "Existing adjustments will be replaced. RAW originals are kept.")
    }
    private var result: String {
        if request.settings == nil {
            return String(
                format: batchText("result", "Updated %1$ld · Skipped %2$ld · Failed %3$ld"), done - failed,
                request.items.count - done, failed)
        }
        let different = plan?.skipped[.differentCamera] ?? 0
        let versions = plan?.skipped[.differentPipeline] ?? 0
        if failed == 0 && request.items.count - done == different + versions {
            return String(
                format: label(
                    "album.paste.result-summary",
                    "Applied %1$lld · Different cameras %2$lld · Different versions %3$lld"), Int64(done),
                Int64(different), Int64(versions))
        }
        return localized(
            "已处理 \(done-failed) 张，跳过 \(request.items.count-done) 张，失败 \(failed) 张",
            "Updated \(done-failed) · Skipped \(request.items.count-done) · Failed \(failed)")
    }
    private func checkSelection() async {
        plan = nil
        guard let operation else { return }
        let shots = request.items
        let scan = Task.detached(priority: .userInitiated) { try BatchSelection(shots, operation: operation) }
        let preview = await withTaskCancellationHandler(
            operation: { try? await scan.value }, onCancel: { scan.cancel() })
        if !Task.isCancelled { plan = preview }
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
                        Text(result)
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
                        ? label("album.cameraSwitch.batch.confirmTitle", "Confirm Camera Effect Change")
                        : CountMessage.paste.string(changes.count),
                    isPresented: $confirm, titleVisibility: .visible
                ) {
                    Button(title + " (\(changes.count))") { run() }
                    Button(localized("取消", "Cancel"), role: .cancel) {}
                } message: {
                    Text(confirmation)
                }
        }.tint(Brand.orange).preferredColorScheme(.dark).interactiveDismissDisabled(processing || finished)
            .task(id: camera?.id) { await checkSelection() }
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
            if operation != nil {
                if let plan, plan.cameraID == camera?.id {
                    Section {
                        Text(String(format: batchText("selectedCount", "Selected %ld"), request.items.count))
                        count(localized("可处理", "Eligible"), plan.eligible.count)
                        if plan.eligible.isEmpty && request.settings == nil {
                            Text(batchText("none", "No supported photos")).font(.footnote).foregroundStyle(
                                .secondary)
                        }
                    }
                    if !plan.skipped.isEmpty {
                        Section {
                            if request.settings == nil {
                                skip("maxSkipped", plan.skipped[.maxCapture])
                                skip("missingOriginal", plan.skipped[.noRaw])
                                skip("sameCamera", plan.skipped[.unchanged])
                                skip("otherUnsupported", plan.skipped[.unsupported])
                            } else {
                                if let count = plan.skipped[.differentCamera] {
                                    Text(CountMessage.otherCamera.string(count))
                                }
                                if let count = plan.skipped[.differentPipeline] {
                                    Text(CountMessage.otherVersion.string(count))
                                }
                                count(localized("缺少原片", "Missing originals"), plan.skipped[.noRaw])
                                count(localized("无需更改", "Unchanged"), plan.skipped[.unchanged])
                                count(localized("不支持", "Unsupported"), plan.skipped[.unsupported])
                            }
                        } header: {
                            Text(batchText("skippedHeading", "Skipped photos")).textCase(nil)
                        }
                    }
                } else {
                    ProgressView(batchText("checking", "Checking photos"))
                }
            }
        }
    }
    @ViewBuilder private func skip(_ key: String, _ amount: Int?) -> some View {
        if let amount, amount > 0 { Text(String(format: batchText(key, "%ld"), amount)) }
    }
    @ViewBuilder private func count(_ title: String, _ value: Int?) -> some View {
        if let value { LabeledContent(title, value: String(value)) }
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
