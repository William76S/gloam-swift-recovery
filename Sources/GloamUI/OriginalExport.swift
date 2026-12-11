import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

/// Render only when requested. Keep the temporary file available for the full
/// system sharing session without retaining a second full size image in memory.
struct OriginalExport: View {
    let roll: PhotoRoll
    let shot: Shot
    @Environment(\.dismiss) private var dismiss
    @State private var file: URL?
    @State private var problem: String?
    @State private var retry = 0
    private let title = localized("导出原片 TIFF", "Export Original TIFF")
    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                DiskImage(url: roll.preview(shot), maxSize: 520, fill: false).frame(height: 160)
                Text(shot.title).font(.headline)
                if let file {
                    let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    Text(
                        "16-bit TIFF · " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                    ).foregroundStyle(.secondary)
                    ShareLink(item: file) {
                        Label(label("album.action.share", "Share"), systemImage: "square.and.arrow.up").padding(
                            .horizontal, 18)
                    }
                    .buttonStyle(.borderedProminent)
                } else if let problem {
                    Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button(localized("重试", "Retry")) { retry += 1 }
                } else {
                    ProgressView().controlSize(.large)
                }
                Text(localized("导出未裁切、未叠加滤镜和边框的原始画面。", "Exports the uncropped source without filters or borders."))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(22)
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(localized("关闭", "Close")) { dismiss() } }
                }
        }.tint(Brand.orange).preferredColorScheme(.dark)
            .task(id: retry) {
                problem = nil
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(
                    UUID().uuidString, isDirectory: true)
                let target = root.appendingPathComponent(shot.recipe.camera.id + "-Original.tiff")
                let source = roll.editSource(shot, recipe: shot.recipe)
                do {
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                    try await Task.detached(priority: .userInitiated) {
                        try FilmRenderer.shared.writeOriginalTIFF(from: source, to: target)
                    }.value
                    try Task.checkCancellation()
                    file = target
                } catch {
                    try? FileManager.default.removeItem(at: root)
                    if !Task.isCancelled { problem = error.localizedDescription }
                }
            }
            .onDisappear {
                if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            }
    }
}

struct ShotDetails: View {
    let shot: Shot
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent(label("settings.section.camera", "Camera"), value: shot.recipe.camera.name)
                    LabeledContent(
                        label("editor.parameter.color-profile", "Color Profile"), value: shot.recipe.film.name)
                    LabeledContent(
                        localized("拍摄时间", "Captured"),
                        value: shot.date.formatted(date: .abbreviated, time: .standard))
                    if shot.hasRaw {
                        LabeledContent("RAW", value: shot.recipe.appleProRAW == true ? "Apple ProRAW" : "DNG")
                    }
                }
                if let clip = shot.movieDetails {
                    Section {
                        LabeledContent(localized("分辨率", "Resolution"), value: "\(clip.width) × \(clip.height)")
                        LabeledContent(localized("时长", "Duration"), value: String(format: "%.1f s", clip.duration))
                        LabeledContent(
                            localized("帧率", "Frame Rate"), value: String(format: "%.2f fps", clip.framesPerSecond))
                        LabeledContent(localized("源视频动态范围", "Source Dynamic Range"), value: clip.sourceRange.title)
                        LabeledContent(
                            localized("音频", "Audio"),
                            value: clip.hasAudio ? localized("有", "Yes") : localized("无", "No"))
                    }
                }
                if let metadata = shot.metadata {
                    Section {
                        if let device = metadata.model { LabeledContent(localized("设备", "Device"), value: device) }
                        if let value = metadata.focalLength {
                            LabeledContent(localized("焦距", "Focal Length"), value: String(format: "%.1f mm", value))
                        }
                        if let value = metadata.equivalentMM {
                            LabeledContent(localized("等效焦距", "35 mm Equivalent"), value: "\(value) mm")
                        }
                        if let value = metadata.aperture {
                            LabeledContent(
                                label("camera.aperture.title", "Lens Aperture"),
                                value: String(format: "ƒ/%.2g", value))
                        }
                        if let value = metadata.shutter, value > 0 {
                            LabeledContent(
                                localized("快门", "Shutter"),
                                value: value < 0.5
                                    ? String(format: "1/%.0f s", 1 / value) : String(format: "%.2g s", value))
                        }
                        if let value = metadata.iso { LabeledContent("ISO", value: String(value)) }
                        if let value = metadata.compensation {
                            LabeledContent(
                                label("settings.preserve.exposure-compensation", "Exposure Compensation"),
                                value: String(format: "%+.1f EV", value))
                        }
                    }
                }
            }.navigationTitle(
                shot.kind == .movie ? localized("视频信息", "Video Info") : localized("照片信息", "Photo Info")
            )
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(localized("完成", "Done")) { dismiss() } }
            }
        }.preferredColorScheme(.dark).tint(Brand.orange)
    }
}
