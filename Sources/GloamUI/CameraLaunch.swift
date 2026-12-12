import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

/// Consent belongs to this installation of the rebuilt app. A marketing version
/// change is independent of a change to the local agreement.
struct CameraLaunchState {
    enum Screen: Equatable { case consent, update(from: String, to: String), camera }
    private let defaults: UserDefaults
    private let version: String
    private let agreement: Int
    private static let acceptedKey = "com.gloamcam.privacy.requiredAgreementVersion"
    private static let seenKey = "com.gloamcam.appUpdateNotice.lastSeenVersion"
    private(set) var screen: Screen = .consent

    init(defaults: UserDefaults, version: String, agreement: Int = 1) {
        self.defaults = defaults
        self.version = version
        self.agreement = agreement
        if defaults.integer(forKey: Self.acceptedKey) >= agreement { advance() }
    }
    mutating func accept() {
        guard screen == .consent else { return }
        defaults.set(agreement, forKey: Self.acceptedKey)
        advance()
    }
    private mutating func advance() {
        if let previous = defaults.string(forKey: Self.seenKey), !previous.isEmpty,
            previous.compare(version, options: .numeric) == .orderedAscending
        {
            screen = .update(from: previous, to: version)
        } else {
            if defaults.string(forKey: Self.seenKey) == nil { defaults.set(version, forKey: Self.seenKey) }
            screen = .camera
        }
    }
    mutating func acknowledge() {
        guard case .update = screen else { return }
        defaults.set(version, forKey: Self.seenKey)
        screen = .camera
    }
}

enum AppInformation: String, Identifiable {
    case privacy, terms, help
    var id: String { rawValue }
    var title: String {
        switch self {
        case .privacy: return label("settings.privacy-policy", "Privacy Policy")
        case .terms: return label("settings.user-agreement", "Terms of Use")
        case .help: return label("settings.help-support", "Help & Support")
        }
    }
    var paragraphs: [String] {
        switch self {
        case .privacy:
            return [
                localized(
                    "本重建版在设备上处理照片和视频。应用相册、底片、设置及可选的诊断日志保存在本机。",
                    "This rebuild processes media on this device. Its album, originals, settings and optional diagnostic log are stored locally."
                ),
                localized(
                    "取景和拍摄需要相机权限。录音、水平仪和位置权限按功能使用。开启位置后，导出到系统相册的新拍照片可以附带拍摄位置。",
                    "The camera is used for preview and capture. Audio, motion and location are used for their respective features. With location enabled, new captures exported to Photos can include a location."
                ),
                localized(
                    "选择导入时，应用读取你选中的文件。开启系统相册导出后，应用会请求照片权限。有完整权限时，应用可建立专用相簿，并将后续编辑同步到由此应用导出的照片。删除应用内照片不会删除系统相册的副本。",
                    "Import reads the files you select. Export requests Photos access. With full access, this app can create a dedicated album and sync later edits to photos it exported. Deleting an in-app photo leaves the copy in Photos intact."
                ),
                localized(
                    "分享由你选择目标。RAW 和其他原始文件可能包含原有的拍摄信息。",
                    "You choose where to share. RAW and other original files may contain their original capture information."
                ),
            ]
        case .terms:
            return [
                localized(
                    "这是独立重建的相机应用，页面说明仅适用于此本地版本。",
                    "This is an independent camera rebuild. This information applies to this local version."),
                localized(
                    "请仅导入和分享有权使用的内容。保存编辑会更新应用相册中的成片，底片单独保留。清空相册、清理底片或移除应用前，请先导出需要保留的内容。",
                    "Only import and share material you are entitled to use. Saving an edit updates the finished image and keeps the source separately. Export anything you want to keep before clearing the album, removing originals or uninstalling the app."
                ),
            ]
        case .help:
            return [
                localized(
                    "轻点右下角机身选择相机和胶片。轻点取景画面对焦，上下滑动调曝光，双指缩放。",
                    "Tap the camera body beside the shutter to select a camera and film. Tap to focus, drag vertically for exposure, or pinch to zoom."
                ),
                localized(
                    "轻点左下角打开相册，长按筛选按钮导入照片。打开照片后，轻点滑杆编辑，长按画面对比底片。",
                    "Tap the lower left to open the album. Hold the filter button to import photos. Open a photo and tap the sliders to edit, or hold the image to compare it with the original."
                ),
                localized(
                    "G-HALF 支持双联拍摄，HF20 支持实况和视频。部分镜头和拍摄功能取决于设备。",
                    "G-HALF can pair two frames. HF20 supports Live Photos and video. Lens and capture options depend on your device."
                ),
            ]
        }
    }
    var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(paragraphs, id: \.self) { paragraph in Text(paragraph).lineSpacing(5) }
            }.frame(maxWidth: 600, alignment: .leading).padding(22).textSelection(.enabled)
        }.navigationTitle(title)
    }
}

struct CameraLaunch: View {
    @ObservedObject var model: CameraStore
    @State private var state = CameraLaunchState(
        defaults: .standard,
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.5.1")
    @State private var pending: URL?
    var body: some View {
        Group {
            switch state.screen {
            case .consent: ConsentScreen { state.accept() }
            case .update(let from, let to): VersionNotice(from: from, to: to) { state.acknowledge() }
            case .camera:
                Viewfinder(model: model).onAppear {
                    if let pending { model.open(pending); self.pending = nil }
                }
            }
        }
        .preferredColorScheme(.dark).tint(Brand.orange)
        .onOpenURL { url in
            if state.screen == .camera { model.open(url) } else { pending = url }
        }
    }
}

struct ConsentScreen: View {
    let accept: () -> Void
    @State private var declined = false
    @State private var document: AppInformation?
    private var policy: AttributedString {
        var text = AttributedString(label("privacy.consent.policy-text", ""))
        for (key, item) in [("privacy-link", AppInformation.privacy), ("terms-link", .terms)] {
            let name = label("privacy.consent." + key, item.title)
            if let range = text.range(of: name) {
                text[range].link = URL(string: "local-info://" + item.rawValue)
            } else {
                var suffix = AttributedString(name)
                suffix.link = URL(string: "local-info://" + item.rawValue)
                text.append(AttributedString(" ")); text.append(suffix)
            }
        }
        return text
    }
    var body: some View {
        GeometryReader { g in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Spacer(minLength: 10)
                    Artwork(name: "AppIconClassicPreview").frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous)).accessibilityHidden(true)
                    Text(label("privacy.agreement.title", "Terms of Use and Privacy Policy")).font(.title.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Text(label("privacy.consent.required-description", "Please review the information below."))
                        .foregroundStyle(.secondary).lineSpacing(4)
                    Text(policy).lineSpacing(4)
                        .environment(
                            \.openURL,
                            OpenURLAction { url in
                                guard url.scheme == "local-info",
                                    let page = AppInformation(rawValue: url.host ?? "")
                                else { return .discarded }
                                document = page; return .handled
                            })
                    Spacer(minLength: 16)
                    Button(action: accept) {
                        Text(label("privacy.consent.agree-and-continue", "Agree and Continue"))
                            .font(.headline).multilineTextAlignment(.center).padding(14)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .foregroundStyle(.white).background(Brand.orange, in: Capsule())
                    }.accessibilityIdentifier("launch.continue")
                    Button {
                        declined = true
                    } label: {
                        Text(label("privacy.consent.not-now", "Not Now")).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("launch.later")
                }.frame(maxWidth: 510, minHeight: max(0, g.size.height - 58)).padding(28).frame(maxWidth: .infinity)
            }
        }.buttonStyle(.plain).background(Color.black.ignoresSafeArea()).preferredColorScheme(.dark)
            .sheet(item: $document) { page in
                NavigationStack {
                    page.page.toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(label("action.okay", "OK")) { document = nil }
                        }
                    }
                }
            }
            .alert(label("privacy.consent.declined-title", "Not Now"), isPresented: $declined) {
                Button(label("action.okay", "OK"), role: .cancel) {}
            } message: {
                Text(label("privacy.consent.declined-message", ""))
            }
    }
}

private struct VersionNotice: View {
    let from: String
    let to: String
    let onConfirm: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(label("app-update.heading", "What's New")).font(.largeTitle.bold())
                Text(String(format: label("app-update.upgraded-from-to", "%@ → %@"), from, to)).foregroundStyle(
                    .secondary)
                detail("M72", "app-update.detail.m72")
                detail("CCD2008", "app-update.detail.ccd2008-z110")
                detail("GRD", "GRD 新增 HDF 高光扩散效果。")
                detail("G1", "全新 35 mm 胶片相机 G1 上线。")
                detail("HF20", "新增复古 DV 视频相机 HF20。")
                Button(action: onConfirm) {
                    Text(label("app-update.acknowledge", "Got It")).font(.headline).padding(16)
                        .frame(maxWidth: .infinity).background(Brand.orange, in: Capsule())
                }.buttonStyle(.plain).accessibilityIdentifier("launch.acknowledge")
            }.frame(maxWidth: 510).padding(26).frame(maxWidth: .infinity)
        }.background(Color.black.ignoresSafeArea())
    }
    private func detail(_ id: String, _ key: String) -> some View {
        HStack(spacing: 16) {
            Artwork(name: Catalog.style(id).artwork).frame(width: 78, height: 64).accessibilityHidden(true)
            Text(label(key, key)).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 12).padding(.vertical, 6).background(
            Brand.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}

enum PermissionNotice: String, Identifiable {
    case location, microphone, photos = "photo-library"
    var id: String { rawValue }
}
extension View {
    func permissionNotice(_ item: Binding<PermissionNotice?>) -> some View {
        alert(item: item) { permission in
            let key = "permission." + permission.rawValue + ".required."
            let title = Text(label(key + "title", label("permission.required.title", "Permission Required")))
            let message = Text(label(key + "message", label("permission.required.message", "")))
            #if os(iOS)
                return Alert(
                    title: title, message: message,
                    primaryButton: .default(Text(label("action.go-to-settings", "Open Settings"))) {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }, secondaryButton: .cancel(Text(label("action.not-now", "Not Now"))))
            #else
                return Alert(
                    title: title, message: message, dismissButton: .default(Text(label("action.okay", "OK"))))
            #endif
        }
    }
}
