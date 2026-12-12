import SwiftUI
import CoreImage
#if SWIFT_PACKAGE
    import GloamKit
#endif
#if os(iOS)
    import UIKit
#endif

struct EditorLayout {
    let width, height, top, displayHeight, toolbarY, controlsY, buttonY: CGFloat
    init(_ size: CGSize) {
        width = size.width; height = size.height
        top = max(0, min(62, size.height * 0.065))
        buttonY = height - min(59, max(35, height * 0.062))
        let optionsHeight = min(180, max(145, height * 0.20))
        controlsY = buttonY - 24 - optionsHeight / 2
        displayHeight = max(90, controlsY - optionsHeight / 2 - top)
        toolbarY = top + displayHeight - 31
    }
}

/// The presentation row is separate from capture state. Switching an edited frame never moves the live lens.
struct PhotoEditor: View {
    @ObservedObject var model: CameraStore
    let shot: Shot
    @Environment(\.dismiss) private var dismiss
    @State private var recipe: Recipe
    @State private var history: EditHistory
    @State private var selectedTab: EditorTab = .camera
    @State private var tone: DevelopControl = .exposure
    @State private var texture: DevelopControl = .sharpness
    @State private var datePanel = false
    @State private var rendered: CGImage?
    @State private var source: CGImage?
    @GestureState private var comparing = false
    @State private var drawing = false
    @State private var activeDial: DevelopControl?
    @State private var toastDial: DevelopControl?
    @State private var hideValue: Task<Void, Never>?
    @State private var busy = false
    @State private var failure: String?
    @State private var confirmCamera: CameraStyle?
    @State private var confirmExit = false
    @State private var showParameters = false
    @State private var buffer = EditPreview()
    @AppStorage("Gloam.suppressEditorSwitchNotice") private var skipWarning = false
    private let start: Recipe

    private let isUpgrade: Bool
    init(model: CameraStore, shot: Shot, draft: PhotoUpgradeDraft? = nil) {
        self.model = model
        self.shot = shot
        let prepared = draft?.source == shot ? draft : nil
        self.isUpgrade = prepared != nil
        if let prepared {
            _buffer = State(initialValue: prepared.preview)
            _rendered = State(initialValue: prepared.image)
        }
        let initial = prepared?.recipe ?? Recipe.editing(shot)
        start = initial
        _recipe = State(initialValue: initial)
        _history = State(initialValue: EditHistory(initial))
    }

    private var variants: [CameraStyle] {
        let selected = start.camera
        guard shot.canSwitchCamera else { return [selected] }
        let others = model.available.filter { $0.id != selected.id && $0.id != "HF20" }
        return [selected] + others.filter { $0.id == "T3" } + others.filter { $0.id != "T3" }
    }
    private var activeTab: EditorTab {
        EditorTab.visible(for: recipe.camera).contains(selectedTab) ? selectedTab : .camera
    }
    var body: some View {
        GeometryReader { proxy in
            let g = EditorLayout(proxy.size)
            let horizontal = g.width > g.height
            let safe: CGFloat = horizontal ? min(57, g.width * 0.068) : 0
            let panelWidth = horizontal ? min(404, max(265, g.width * 0.38)) : min(g.width, 680)
            let photoWidth = horizontal ? max(80, g.width - 2 * safe - panelWidth - 12) : g.width
            let photoX = horizontal ? safe + photoWidth / 2 : g.width / 2
            let controlsX = horizontal ? g.width - safe - panelWidth / 2 : g.width / 2
            ZStack {
                Color.black
                canvas.frame(width: photoWidth, height: horizontal ? max(96, g.height - 34) : g.displayHeight)
                    .position(x: photoX, y: horizontal ? g.height / 2 - 5 : g.top + g.displayHeight / 2)
                EditorChoices(
                    recipe: $recipe, tab: activeTab, tone: $tone, texture: $texture, showDate: $datePanel,
                    baseline: history.baseline,
                    cameras: variants, selectCamera: requestCamera, commit: record, tracking: track
                )
                .frame(width: panelWidth, height: 170).position(
                    x: controlsX, y: horizontal ? g.height / 2 - 26 : g.controlsY)
                EditorNavigation(
                    tabs: EditorTab.visible(for: recipe.camera), active: $selectedTab,
                    cancel: cancel, save: save, busy: busy
                )
                .frame(width: panelWidth).position(x: controlsX, y: horizontal ? g.height - 51 : g.buttonY)
                buttons.frame(width: photoWidth - 24, height: 44).position(
                    x: photoX, y: horizontal ? g.height - 42 : g.toolbarY)
                if busy {
                    Color.black.opacity(0.32);
                    ProgressView().padding(15).background(.black.opacity(0.8), in: Circle())
                }
            }.clipped()
        }
        .ignoresSafeArea(.container)
        .background(.black).buttonStyle(.plain).foregroundStyle(.white).preferredColorScheme(.dark)
        .tint(Brand.orange).disabled(busy)
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
        #endif
        .task(id: previewKey) {
            if activeDial != nil { await scrub() } else { await redraw(recipe) }
        }
        .onChange(of: activeTab) { _ in clearToast() }
        .onDisappear { clearToast() }
        .task(id: comparisonKey) {
            let style = recipe
            do {
                let frame = try await buffer.render(
                    url: model.roll.editSource(shot, recipe: style), recipe: style, date: shot.date, compare: true)
                if !Task.isCancelled { source = frame }
            } catch { if !Task.isCancelled { source = nil } }
        }
        .sheet(isPresented: $showParameters) { CopySettingsView(model: model, recipe: recipe) }
        .confirmationDialog(
            label("editor.cameraSwitch.historyNotice", "Switching cameras clears undo history."),
            isPresented: Binding(get: { confirmCamera != nil }, set: { if !$0 { confirmCamera = nil } }),
            titleVisibility: .visible, presenting: confirmCamera
        ) { camera in
            Button(camera.name) { changeCamera(camera) }
            Button(label("editor.cameraSwitch.doNotRemindAgain", "Don't remind me again")) {
                skipWarning = true; changeCamera(camera)
            }
            Button(localized("取消", "Cancel"), role: .cancel) {}
        }
        .confirmationDialog(
            localized("放弃未保存的更改？", "Discard unsaved changes?"), isPresented: $confirmExit, titleVisibility: .visible
        ) {
            Button(localized("放弃更改", "Discard Changes"), role: .destructive) { dismiss() }
            Button(localized("继续编辑", "Keep Editing"), role: .cancel) {}
        }
    }
    private var previewKey: Recipe? { activeDial == nil ? recipe : nil }
    private func clearToast() {
        hideValue?.cancel()
        toastDial = nil
    }
    private func track(_ tool: DevelopControl?) {
        hideValue?.cancel()
        activeDial = tool
        if let tool { toastDial = tool; return }
        hideValue = Task {
            try? await Task.sleep(nanoseconds: 480_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.14)) { toastDial = nil }
        }
    }
    /// Sample the newest recipe after each render, without queuing a frame for
    /// every touch. Releasing the ruler cancels this loop and renders at full size.
    private func scrub() async {
        var previous: Recipe?
        while activeDial != nil && !Task.isCancelled {
            let style = recipe
            if previous != style {
                previous = style
                do {
                    let image = try await buffer.render(
                        url: model.roll.editSource(shot, recipe: style), recipe: style, date: shot.date,
                        tracking: true)
                    guard !Task.isCancelled, activeDial != nil else { return }
                    rendered = image
                    drawing = false
                    failure = nil
                } catch { return }
            }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
    }
    private var comparisonKey: String {
        model.roll.editSource(shot, recipe: recipe).lastPathComponent + recipe.crop.rawValue
    }
    private var canvas: some View {
        ZStack {
            if let frame = comparing ? source ?? rendered : rendered {
                Image(decorative: frame, scale: 1).resizable().scaledToFit()
            } else if drawing {
                ProgressView()
            }
            if comparing && source != nil {
                Text(localized("原图", "Original")).font(.caption.bold()).padding(7).background(
                    .black.opacity(0.62), in: Capsule())
            }
            if let failure {
                VStack(spacing: 12) {
                    Text(failure).font(.footnote).multilineTextAlignment(.center)
                    if shot.hasRaw && shot.hasOriginal {
                        Button(localized("使用原始照片", "Use original photo")) {
                            recipe.rawDevelopment = false; record()
                        }
                    }
                    Button(localized("重试", "Retry")) { Task { await redraw(recipe) } }
                }.padding(15).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
            }
        }.overlay(alignment: .top) {
            if let dial = toastDial, !comparing, failure == nil {
                Text(dial.displayValue(dial.position(recipe))).monospacedDigit()
                    .font(.system(size: 18, weight: .semibold))
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(.black.opacity(0.62), in: Capsule()).padding(.top, 14)
                    .accessibilityHidden(true).allowsHitTesting(false)
            }
        }.contentShape(Rectangle())
            .compareWhileHeld($comparing)
            .accessibilityLabel(localized("按住对比原图", "Hold to compare with the original"))
    }
    private var buttons: some View {
        HStack(spacing: 0) {
            Button {
                history.undo(); syncHistory()
            } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(!history.canUndo).opacity(history.canUndo ? 1 : 0.19).accessibilityLabel(
                label("editor.undo", "Undo")
            ).accessibilityIdentifier("editor.undo")
            Button {
                history.redo(); syncHistory()
            } label: {
                Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(!history.canRedo).opacity(history.canRedo ? 1 : 0.19).accessibilityLabel(
                label("editor.redo", "Redo")
            ).accessibilityIdentifier("editor.redo")
            Spacer()
            Button {
                history.reset(); syncHistory()
            } label: {
                Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("editor.reset").accessibilityLabel(label("editor.reset", "Reset adjustments"))
            .contextMenu {
                if shot.hasRaw && shot.hasOriginal {
                    Button(
                        recipe.rawDevelopment == true
                            ? localized("使用原始照片", "Use Original Photo") : localized("使用 RAW 底片", "Develop RAW")
                    ) {
                        recipe.rawDevelopment = !(recipe.rawDevelopment ?? false); record()
                    }
                }
                Button(label("album.action.copy-parameters", "Copy Current Settings")) { showParameters = true }
                if let clipboard = model.copiedSettings {
                    Button(label("album.action.paste-parameters", "Paste Current Settings")) {
                        do { recipe = try clipboard.apply(to: recipe); record() } catch {
                            failure = error.localizedDescription
                        }
                    }.disabled(clipboard.source.camera.id != recipe.camera.id)
                }
            }
        }.font(.system(size: 20, weight: .medium)).shadow(color: .black.opacity(0.45), radius: 3, y: 1)
    }
    private func requestCamera(_ item: CameraStyle) {
        guard recipe.camera.id != item.id else { return }
        if skipWarning || !history.canUndo && !history.canRedo { changeCamera(item) } else { confirmCamera = item }
    }
    private func changeCamera(_ item: CameraStyle) {
        guard shot.canSwitchCamera else { return }
        if item.id == start.camera.id {
            recipe = start
        } else {
            recipe = .initial(for: item)
            recipe.flashFired = start.flashFired
            recipe.rawZoom = start.rawZoom
            recipe.negativeGeometry = start.negativeGeometry
            recipe.calibration = start.calibration
            recipe.appleProRAW = start.appleProRAW ?? shot.isMax
            recipe.rawDevelopment = shot.hasRaw
        }
        history = EditHistory(recipe)
        tone = .exposure; texture = .sharpness; datePanel = false
        selectedTab = .camera
    }
    private func record() { history.apply(recipe) }
    private func syncHistory() { clearToast(); recipe = history.current; validateSelection() }
    private func validateSelection() {
        selectedTab = activeTab
        if !DevelopControl.textures(recipe.camera).contains(texture) { texture = .sharpness }
        if !tone.available(for: recipe) { tone = .exposure }
    }
    private func cancel() {
        if recipe == start { dismiss() } else { confirmExit = true }
    }
    private func redraw(_ style: Recipe) async {
        drawing = true
        do {
            if rendered != nil { try await Task.sleep(nanoseconds: 20_000_000) }
            let image = try await buffer.render(
                url: model.roll.editSource(shot, recipe: style), recipe: style, date: shot.date)
            try Task.checkCancellation()
            guard style == recipe else { return }
            rendered = image; drawing = false; failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            drawing = false; failure = error.localizedDescription
        }
    }
    private func save() {
        guard !busy else { return }
        if recipe == start && !isUpgrade { dismiss(); return }
        let style = recipe
        busy = true
        Task {
            defer { busy = false }
            do {
                let copy = try await model.roll.saveEdit(of: shot, recipe: style)
                model.replaceShot(copy)
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}

extension View {
    func compareWhileHeld(_ flag: GestureState<Bool>) -> some View {
        simultaneousGesture(
            LongPressGesture(minimumDuration: 0.2, maximumDistance: 12)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .updating(flag) { state, active, _ in
                    if case .second(true, _) = state { active = true }
                })
    }
}
