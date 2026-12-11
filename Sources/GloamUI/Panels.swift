import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif
#if os(iOS)
    import UIKit
#endif

private var useChinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") == true }
private func localized(_ zh: String, _ en: String) -> String { useChinese ? zh : en }

struct PreferencesView: View {
    @ObservedObject var model: CameraStore
    @Environment(\.dismiss) private var dismiss
    @State private var size: Int64 = 0
    @State private var altIcon: String?
    @State private var error: String?
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.5.1"
    }
    private func t(_ key: String, _ fallback: String) -> String { label("settings." + key, fallback) }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(t("silent-capture.title", "Silent Capture"), isOn: $model.options.more.silent)
                        .disabled(!model.canSilent)
                    Toggle(t("mirror-front-camera", "Mirror Front Camera"), isOn: $model.options.mirror)
                    Toggle(t("grid-lines", "Grid Lines"), isOn: $model.options.grid)
                    Toggle(t("level-indicator", "Level Indicator"), isOn: $model.options.more.level)
                    Toggle(t("digital-zoom-frame", "Zoom Frame"), isOn: $model.options.more.zoomFrame)
                    NavigationLink(t("preserve.title", "Preserve Settings")) { preserve }
                    NavigationLink {
                        quality
                    } label: {
                        HStack {
                            Text(t("max-quality.title", "MAX Mode Quality")); Spacer()
                            Text(
                                label(
                                    model.options.highQuality
                                        ? "camera.max.priority.quality" : "camera.max.priority.balanced",
                                    model.options.highQuality ? "Quality" : "Balanced")
                            ).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(t("section.camera", "Camera")).textCase(nil)
                }
                Section {
                    Toggle(t("export-to-photos", "Export to Photos"), isOn: $model.options.exportToPhotos)
                    Toggle(t("keep-original-photo", "Keep Original Photo"), isOn: $model.options.keepOriginal)
                    Toggle(t("keep-location-info", "Location Information"), isOn: $model.options.more.location)
                    Picker(t("album.sort-order", "Photo Order"), selection: $model.options.newestFirst) {
                        Text(t("album.sort-order.newest-at-top", "Newest at Top")).tag(true)
                        Text(t("album.sort-order.newest-at-bottom", "Newest at Bottom")).tag(false)
                    }.pickerStyle(.menu)
                    NavigationLink(t("storage", "Storage")) {
                        List {
                            LabeledContent(
                                t("storage", "Storage"),
                                value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                            LabeledContent(
                                label("album.filter.all-photos", "All Photos"), value: String(model.shots.count))
                            LabeledContent("RAW", value: String(model.shots.filter(\.hasRaw).count))
                            LabeledContent(
                                label("camera.mode.video", "Video"),
                                value: String(model.shots.filter { $0.kind == .movie }.count))
                        }.navigationTitle(t("storage", "Storage"))
                            .task {
                                let url = model.roll.root
                                size = await Task.detached(priority: .utility) {
                                    var bytes: Int64 = 0
                                    let files = FileManager.default.enumerator(
                                        at: url, includingPropertiesForKeys: [.fileSizeKey])
                                    while let file = files?.nextObject() as? URL {
                                        bytes += Int64(
                                            (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                                    }
                                    return bytes
                                }.value
                            }
                    }
                } header: {
                    Text(t("section.photos-and-storage", "Photos & Storage")).textCase(nil)
                }
                Section {
                    Toggle(localized("视频录音", "Record Audio"), isOn: $model.options.sound)
                    Button {
                        model.changeMode(); dismiss()
                    } label: {
                        Label(
                            model.movie
                                ? localized("切换到照片", "Switch to Photo") : localized("切换到视频", "Switch to Video"),
                            systemImage: model.movie ? "camera" : "video")
                    }
                } header: {
                    Text(label("camera.mode.video", "Video")).textCase(nil)
                }
                Section {
                    NavigationLink(t("app-icon.title", "App Icon Settings")) { icons }
                    NavigationLink(t("privacy-policy", "Privacy Policy")) {
                        info(
                            t("privacy-policy", "Privacy Policy"),
                            localized(
                                "重建版在设备上处理照片和视频。选择从系统相册导入时，只读取你选中的照片。开启自动导出和位置权限后，新拍照片在导出到系统相册时会附带当时可用的位置。",
                                "This build processes images on your device. The picker reads only photos you select. With export and location enabled, newly captured photos saved to Photos receive a location if available."
                            ))
                    }
                    NavigationLink(t("help-support", "Help & Support")) {
                        info(
                            t("help-support", "Help & Support"),
                            localized(
                                "轻点右下角机身选择相机和胶片。取景时轻点对焦，上下滑动调曝光，双指缩放。进入相册后长按筛选按钮导入照片。G-HALF 支持双联拍摄，HF20 支持录制视频。",
                                "Tap the camera body beside the shutter to select a camera and a film. Tap to focus, drag vertically for exposure, or pinch to zoom. Hold the album filter to import. G-HALF can pair two frames. HF20 records video."
                            ))
                    }
                    NavigationLink(t("user-agreement", "Terms of Use")) {
                        info(
                            t("user-agreement", "Terms of Use"),
                            localized(
                                "这是独立重建版。原版的在线服务和会员协议未随安装包提供。",
                                "This is an independent rebuild. The original online services and membership agreement are not included."
                            ))
                    }
                } header: {
                    Text(t("section.about", "About")).textCase(nil)
                }
                Text("VERSION  " + version).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            .scrollContentBackground(.hidden).background(Color.black)
            .environment(\.defaultMinListRowHeight, 55)
            .navigationTitle(t("title", "Settings"))
            #if os(iOS)
                .listStyle(.insetGrouped).navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                }
            }
        }.tint(Brand.orange).preferredColorScheme(.dark)
    }

    private func info(_ title: String, _ body: String) -> some View {
        ScrollView { Text(body).frame(maxWidth: .infinity, alignment: .leading).padding(20) }
            .navigationTitle(title)
    }
    private var preserve: some View {
        Form {
            Toggle(t("preserve.white-balance", "Color Temperature"), isOn: $model.options.more.preserveWB)
            Toggle(t("preserve.focal-length", "Focal Length"), isOn: $model.options.more.preserveZoom)
            Toggle(
                t("preserve.exposure-compensation", "Exposure Compensation"),
                isOn: $model.options.more.preserveExposure)
        }.navigationTitle(t("preserve.title", "Preserve Settings"))
    }
    private var quality: some View {
        List {
            ForEach([false, true], id: \.self) { high in
                Button {
                    model.options.highQuality = high
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(
                                label(
                                    high ? "camera.max.priority.quality" : "camera.max.priority.balanced",
                                    high ? "Quality" : "Balanced"))
                            Text(
                                t(high ? "max-quality.quality-description" : "max-quality.balanced-description", "")
                            ).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.options.highQuality == high {
                            Image(systemName: "checkmark").foregroundStyle(Brand.orange)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.navigationTitle(t("max-quality.title", "MAX Mode Quality"))
    }
    private var icons: some View {
        List {
            iconRow(nil, "AppIconClassicPreview", "classic")
            iconRow("AppIconBlack", "AppIcon1", "black")
            iconRow("AppIconDimensional", "AppIcon2", "dimensional")
            if let error { Text(error).font(.footnote) }
        }.navigationTitle(t("app-icon.title", "App Icon Settings"))
            #if os(iOS)
                .onAppear { altIcon = UIApplication.shared.alternateIconName }
            #endif
    }
    private func iconRow(_ name: String?, _ asset: String, _ text: String) -> some View {
        Button {
            #if os(iOS)
                guard UIApplication.shared.supportsAlternateIcons else {
                    error = t("app-icon.unavailable", "Unavailable"); return
                }
                UIApplication.shared.setAlternateIconName(name) { issue in
                    DispatchQueue.main.async {
                        if let issue { error = issue.localizedDescription } else { altIcon = name; error = nil }
                    }
                }
            #endif
        } label: {
            HStack {
                Artwork(name: asset).frame(width: 58, height: 58).clipShape(RoundedRectangle(cornerRadius: 12))
                Text(t("app-icon." + text, text.capitalized))
                Spacer()
                if altIcon == name { Image(systemName: "checkmark").foregroundStyle(Brand.orange) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
struct Adjustments: View {
    @Binding var recipe: Recipe
    var showsFrame = true
    var finished: () -> Void = {}
    private func slider(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(name).font(.subheadline)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue)).monospacedDigit().font(.caption).foregroundStyle(
                    .secondary)
            }
            Slider(value: value, in: range, onEditingChanged: { if !$0 { finished() } })
        }.padding(.vertical, 3)
    }
    var body: some View {
        Group {
            slider(localized("滤镜强度", "Intensity"), $recipe.strength, 0...1)
            slider(label("editor.parameter.exposure", "曝光"), $recipe.ev, -2...2)
            slider(label("editor.parameter.temperature", "色温"), $recipe.temperature, -1...1)
            slider(label("editor.parameter.tint", "色调"), $recipe.tint, -1...1)
            slider(localized("饱和度", "Saturation"), $recipe.saturation, 0...2)
            slider(label("editor.parameter.contrast", "对比度"), $recipe.contrast, 0.55...1.6)
            slider(label("editor.parameter.highlight", "高光"), $recipe.highlights, -0.9...0.9)
            slider(label("editor.parameter.shadow", "暗部"), $recipe.shadows, -0.6...0.9)
            slider(localized("颗粒", "Grain"), $recipe.grain, 0...2)
        }
        Group {
            slider(
                label("editor.parameter.vibrance", "Vibrance"),
                Binding(get: { recipe.vibrance ?? 0 }, set: { recipe.vibrance = $0 }), -1...1)
            slider(
                label("editor.parameter.black-point", "Black Point"),
                Binding(get: { recipe.blackPoint ?? 0 }, set: { recipe.blackPoint = $0 }), -0.15...0.15)
            slider(
                label("editor.parameter.white-point", "White Point"),
                Binding(get: { recipe.whitePoint ?? 1 }, set: { recipe.whitePoint = $0 }), 0.75...1.25)
            slider(
                label("editor.parameter.shadow-grain", "Shadow Grain"),
                Binding(get: { recipe.shadowGrain ?? 0.7 }, set: { recipe.shadowGrain = $0 }), 0...2)
            slider(
                label("editor.parameter.halation", "Halation"),
                Binding(get: { recipe.halation ?? 0 }, set: { recipe.halation = $0 }), 0...1)
        }
        Group {
            slider(localized("暗角", "Vignette"), $recipe.vignette, 0...1)
            slider(label("editor.parameter.sharpen", "锐度"), $recipe.sharpness, 0...1.5)
            slider(label("editor.parameter.black-mist", "柔光"), $recipe.mist, 0...1)
            Toggle(label("editor.parameter.border", "相纸边框"), isOn: $recipe.border).onChange(of: recipe.border) {
                _ in finished()
            }
            if showsFrame {
                Toggle(localized("日期戳", "Date Stamp"), isOn: $recipe.dateStamp).onChange(of: recipe.dateStamp) {
                    _ in finished()
                }
                Picker(localized("画面比例", "Aspect Ratio"), selection: $recipe.crop) {
                    ForEach(Crop.allCases, id: \.self) { c in Text(c.rawValue).tag(c) }
                }.onChange(of: recipe.crop) { _ in finished() }
            }
        }
    }
}

struct QuickAdjustView: View {
    @ObservedObject var model: CameraStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let frame = model.preview {
                    Image(decorative: frame, scale: 1).resizable().scaledToFit().frame(maxHeight: 210).padding(6)
                }
                Form {
                    if !model.recipe.film.summary.isEmpty {
                        Text(model.recipe.film.summary).foregroundStyle(.secondary)
                    }
                    Adjustments(recipe: $model.recipe, showsFrame: !model.movie)
                }.formStyle(.grouped)
            }.navigationTitle(model.recipe.film.name)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(localized("重置", "Reset")) { model.recipe = Recipe(film: model.recipe.film) }
                    }
                    ToolbarItem(placement: .confirmationAction) { Button(localized("完成", "Done")) { dismiss() } }
                }
        }
    }
}
