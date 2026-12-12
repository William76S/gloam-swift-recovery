import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif
#if os(iOS)
    import UIKit
    import StoreKit
#endif

private var useChinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") == true }
func localized(_ zh: String, _ en: String) -> String { useChinese ? zh : en }

struct PreferencesView: View {
    @ObservedObject var model: CameraStore
    @Environment(\.dismiss) private var dismiss
    @State private var silentInfo = false
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.5.1"
    }
    private func t(_ key: String, _ fallback: String) -> String { label("settings." + key, fallback) }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(
                        t("silent-capture.title", "Silent Capture"),
                        isOn: Binding(
                            get: { model.canSilent && model.options.more.silent },
                            set: { model.options.more.silent = $0 })
                    )
                    .disabled(!model.canSilent)
                    .accessibilityHint(silentDescription)
                    .contextMenu { Button(t("silent-capture.title", "Silent Capture")) { silentInfo = true } }
                    Toggle(t("mirror-front-camera", "Mirror Front Camera"), isOn: $model.options.mirror)
                    Toggle(t("grid-lines", "Grid Lines"), isOn: $model.options.grid)
                    Toggle(t("level-indicator", "Level Indicator"), isOn: $model.options.more.level)
                    Toggle(t("digital-zoom-frame", "Zoom Frame"), isOn: $model.options.more.zoomFrame)
                    NavigationLink(t("preserve.title", "Preserve Settings")) { preserve }.accessibilityIdentifier(
                        "settings.preserve")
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
                    Toggle(
                        t("export-to-photos", "Export to Photos"),
                        isOn: Binding(get: { model.options.exportToPhotos }, set: model.setAutomaticExport)
                    ).disabled(model.checkingExport)
                    Toggle(t("keep-original-photo", "Keep Original Photo"), isOn: $model.options.keepOriginal)
                    Toggle(t("keep-location-info", "Location Information"), isOn: $model.options.more.location)
                    Picker(t("album.sort-order", "Photo Order"), selection: $model.options.newestFirst) {
                        Text(t("album.sort-order.newest-at-top", "Newest at Top")).tag(true)
                        Text(t("album.sort-order.newest-at-bottom", "Newest at Bottom")).tag(false)
                    }.pickerStyle(.menu)
                    NavigationLink(t("storage", "Storage")) { LocalStorageView(model: model) }
                } header: {
                    Text(t("section.photos-and-storage", "Photos & Storage")).textCase(nil)
                }
                Section {
                    #if os(iOS)
                        Button("测试评分弹窗") {
                            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                                .first(where: { $0.activationState == .foregroundActive })
                            {
                                if #available(iOS 18.0, *) {
                                    AppStore.requestReview(in: scene)
                                } else {
                                    SKStoreReviewController.requestReview(in: scene)
                                }
                            }
                        }
                    #endif
                    Toggle(t("preview-debug-info", "Show Preview Debug Info"), isOn: $model.previewDetails)
                    Toggle(
                        t("diagnostic-logging", "Diagnostic Logging"),
                        isOn: Binding(
                            get: { model.options.more.logEvents == true },
                            set: { model.options.more.logEvents = $0 }))
                    NavigationLink(t("diagnostic-log", "View Diagnostic Log")) { DiagnosticView(model: model) }
                } header: {
                    Text(t("section.debug", "Diagnostics")).textCase(nil)
                }
                Section {
                    NavigationLink(t("app-icon.title", "App Icon Settings")) { IconSettings() }
                        .accessibilityIdentifier("settings.icons")
                    ForEach([AppInformation.privacy, .help, .terms]) { item in
                        NavigationLink(item.title) { item.page }.accessibilityIdentifier(
                            "settings." + item.rawValue)
                    }
                } header: {
                    Text(t("section.about", "About")).textCase(nil)
                }
                Text("VERSION  " + version).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            .permissionNotice($model.permission)
            .alert(t("silent-capture.title", "Silent Capture"), isPresented: $silentInfo) {
                Button(label("action.okay", "OK"), role: .cancel) {}
            } message: {
                Text(silentDescription)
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
                    }.accessibilityIdentifier("settings.close")
                }
            }
        }.tint(Brand.orange).preferredColorScheme(.dark)
    }

    private var silentDescription: String {
        if #available(iOS 18.0, *) {
            return t(model.canSilent ? "silent-capture.description" : "silent-capture.restricted", "")
        } else {
            return t("silent-capture.requires-ios18", "")
        }
    }
    private var preserve: some View {
        Form {
            Section {
                Toggle(t("preserve.white-balance", "Color Temperature"), isOn: $model.options.more.preserveWB)
                Toggle(t("preserve.focal-length", "Focal Length"), isOn: $model.options.more.preserveZoom)
                Toggle(
                    t("preserve.exposure-compensation", "Exposure Compensation"),
                    isOn: $model.options.more.preserveExposure)
            } footer: {
                Text(t("preserve.description", ""))
            }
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
}

struct IconSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var current: String?
    @State private var selected: String?
    @State private var allowed = false
    @State private var saving = false
    @State private var failed = false

    private func text(_ key: String, _ fallback: String) -> String { label("settings.app-icon." + key, fallback) }
    var body: some View {
        List {
            Section {
                row("AppIconBlack", "AppIcon1", "black")
                row("AppIconDimensional", "AppIcon2", "dimensional")
                row(nil, "AppIconClassicPreview", "classic")
            } footer: {
                if !allowed { Text(text("unavailable", "Unavailable")) }
            }
        }.navigationTitle(text("title", "App Icon Settings"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(text("save", "Save"), action: save)
                        .disabled(!allowed || saving || current == selected)
                        .accessibilityIdentifier("icons.save")
                }
            }
            .onAppear { refresh(reset: true) }
            .onChange(of: phase) { value in if value == .active && !saving { refresh(reset: false) } }
            .alert(text("error-title", "Unable to Change Icon"), isPresented: $failed) {
                Button(label("action.okay", "OK"), role: .cancel) {}
            } message: {
                Text(text("error-message", "Please try again."))
            }
    }
    private func refresh(reset: Bool) {
        #if os(iOS)
            allowed = UIApplication.shared.supportsAlternateIcons
            let icon = UIApplication.shared.alternateIconName
            if reset || current != icon { current = icon; selected = icon }
        #endif
    }
    private func save() {
        #if os(iOS)
            guard allowed, !saving, selected != current else { return }
            saving = true
            let requested = selected
            UIApplication.shared.setAlternateIconName(requested) { error in
                DispatchQueue.main.async {
                    saving = false
                    if error != nil { failed = true; return }
                    current = requested; dismiss()
                }
            }
        #endif
    }
    private func row(_ name: String?, _ asset: String, _ key: String) -> some View {
        Button {
            selected = name
        } label: {
            HStack(spacing: 14) {
                Artwork(name: asset).frame(width: 60, height: 60).clipShape(
                    RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text(text(key, key.capitalized))
                Spacer()
                if selected == name { Image(systemName: "checkmark").foregroundStyle(Brand.orange) }
            }.padding(.vertical, 6).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(saving || !allowed)
            .accessibilityIdentifier("icons." + key)
            .accessibilityAddTraits(selected == name ? .isSelected : [])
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
            slider(label("editor.parameter.sharpen", "锐度"), $recipe.sharpness, 0...recipe.maximumSharpness)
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
                        Button(localized("重置", "Reset")) {
                            let film = model.recipe.film; var reset = Recipe.initial(for: model.recipe.camera);
                            reset.selectFilm(film); model.recipe = reset
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) { Button(localized("完成", "Done")) { dismiss() } }
                }
        }
    }
}
