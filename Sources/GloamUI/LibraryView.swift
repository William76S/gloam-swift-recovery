import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import AVKit
#if SWIFT_PACKAGE
    import GloamKit
#endif

private struct AlbumProgress {
    let title: String
    let total: Int
    var done = 0
    var description: String {
        String(format: label("album.processing.progress", "%1$@ (%2$lld/%3$lld)"), title, Int64(done), Int64(total))
    }
}
private struct Day: Identifiable {
    let id: Date
    let items: [Shot]
}
struct LibraryView: View {
    @ObservedObject var model: CameraStore
    @Namespace private var transitions
    @State private var filter = "all"
    @State private var showFilters = false
    @State private var multiple = false
    @State private var selected = Set<UUID>()
    @State private var importing = false
    @State private var chooseArchive = false
    @State private var scanProgress: Double?
    @State private var archiveTask: Task<Void, Never>?
    private var archiveAction: some View {
        Button(localized("导入 Gloam 相册文件夹", "Import Gloam Album Folder")) {
            showFilters = false
            chooseArchive = true
        }
    }
    @State private var picking = false
    @State private var imports: [PhotosPickerItem] = []
    @State private var message: String?
    @State private var showDelete = false
    @State private var deleteRaw = false
    @State private var deletion: AlbumProgress?
    @State private var batch: BatchRequest?
    @State private var sharing = AlbumShareState()
    @State private var copySource: Shot?
    private var rawSelected: [Shot] { chosen.filter(\.hasRaw) }
    private var visible: [Shot] {
        model.visibleShots.filter { shot in
            switch filter {
            case "all": return true
            case "favorites": return model.favorites.contains(shot.id)
            default: return shot.recipe.camera.id == filter
            }
        }
    }
    private var days: [Day] {
        let grouped = Dictionary(grouping: visible, by: { Calendar.current.startOfDay(for: $0.date) })
        return grouped.keys.sorted { model.options.newestFirst ? $0 > $1 : $0 < $1 }.map {
            Day(id: $0, items: grouped[$0] ?? [])
        }
    }
    private var chosen: [Shot] { visible.filter { selected.contains($0.id) } }
    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()
                AlbumSweep(
                    selecting: multiple, ids: visible.map(\.id), columns: 3, newestFirst: model.options.newestFirst,
                    filter: filter, selected: $selected
                ) {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Color.clear.frame(height: 0).id("albumStart")
                        ForEach(days) { day in
                            Section {
                                LazyVGrid(
                                    columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3),
                                    spacing: 2
                                ) {
                                    ForEach(day.items) { shot in
                                        thumbnail(shot).id(shot.id).background {
                                            if multiple {
                                                GeometryReader { g in
                                                    Color.clear.preference(
                                                        key: AlbumTileRects.self,
                                                        value: [shot.id: g.frame(in: .named("AlbumGrid"))])
                                                }
                                            }
                                        }
                                    }
                                }
                            } header: {
                                HStack {
                                    Text(day.id.formatted(date: .long, time: .omitted)).font(
                                        .system(size: 20, weight: .semibold)
                                    )
                                    .minimumScaleFactor(0.65).lineLimit(1)
                                    Spacer()
                                }.frame(height: 48).padding(.leading, 20).padding(.trailing, 120).background(.black)
                            }
                        }
                        Color.clear.frame(height: 195).id("albumEnd")
                    }
                }
                HStack(spacing: 12) {
                    Spacer()
                    Button {
                        showFilters = true
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease").circleButton()
                    }
                    .accessibilityIdentifier("album.filter").accessibilityLabel(localized("筛选", "Filter"))
                    .contextMenu {
                        Button(localized("导入照片", "Import Photos")) { picking = true }
                        archiveAction
                    }
                    Button {
                        multiple.toggle(); selected.removeAll()
                    } label: {
                        Image(systemName: multiple ? "xmark" : "checkmark.square").foregroundStyle(
                            multiple ? Brand.orange : .white
                        ).circleButton()
                    }.accessibilityIdentifier("album.select").accessibilityLabel(localized("选择", "Select"))
                }.font(.system(size: 19, weight: .semibold)).padding(.trailing, 12).padding(.top, 2)
                VStack(spacing: 50) {
                    Spacer()
                    Button {
                        model.selection = nil
                    } label: {
                        Image(systemName: "camera.fill").foregroundStyle(.black).font(.system(size: 22)).frame(
                            width: 56, height: 56
                        ).background(.white, in: Circle())
                    }.accessibilityIdentifier("album.close").accessibilityLabel(
                        label("settings.section.camera", "Camera")
                    ).contextMenu { Button("Import") { picking = true } }
                    if multiple { selectionBar }
                }.padding(.bottom, multiple ? 2 : 68)
                if showFilters {
                    Color.black.opacity(0.42).ignoresSafeArea().onTapGesture { showFilters = false }
                    filterMenu.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 68).padding(
                        .top, 48)
                }
                if let deletion {
                    ZStack {
                        Color.black.opacity(0.65).ignoresSafeArea().contentShape(Rectangle())
                        VStack(spacing: 16) {
                            Text(deletion.description).font(.headline).monospacedDigit()
                            ProgressView(value: Double(deletion.done), total: Double(deletion.total)).frame(
                                width: 205)
                        }.padding(24).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
                    }.accessibilityAddTraits(.isModal)
                }
                if importing {
                    ZStack {
                        Color.black.opacity(0.65).ignoresSafeArea().contentShape(Rectangle())
                        VStack(spacing: 22) {
                            if let progress = scanProgress {
                                ProgressView(value: progress).frame(width: 210)
                                Button(localized("停止导入", "Stop Import")) { archiveTask?.cancel() }
                            } else {
                                ProgressView()
                            }
                        }.padding(24).background(Brand.panel, in: RoundedRectangle(cornerRadius: 22))
                    }
                }
            }
            .buttonStyle(.plain).foregroundStyle(Color.white)
            .disabled(deletion != nil)
            .overlay(alignment: .center) {
                if let hint = model.toast, deletion == nil, !importing {
                    Text(hint).multilineTextAlignment(.center).padding(12).background(
                        .ultraThinMaterial, in: Capsule()
                    )
                    .allowsHitTesting(false)
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let shot = model.shots.first(where: { $0.id == id }) {
                    DetailView(model: model, shot: shot, ordered: visible.map(\.id), transitions: transitions)
                }
            }
            #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
            #endif
            .modifier(AlbumSharing(roll: model.roll, state: $sharing))
            .sheet(item: $batch) { request in
                AlbumBatchView(model: model, request: request) {
                    selected.removeAll(); multiple = false
                }
            }
            .sheet(item: $copySource) { shot in CopySettingsView(model: model, recipe: shot.recipe) }
            .confirmationDialog(
                label("album.delete.raw", "Delete RAW Original"), isPresented: $deleteRaw, titleVisibility: .visible
            ) {
                Button(
                    label("album.delete.raw", "Delete RAW Original") + " (\(rawSelected.count))", role: .destructive
                ) {
                    removeSelected(onlyRaw: true)
                }
                Button(localized("取消", "Cancel"), role: .cancel) {}
            } message: {
                Text(
                    localized(
                        "仅删除所选照片的本地 DNG 文件，保留已处理的照片。",
                        "Only local DNG files will be removed. Rendered photos are kept."))
            }
            .fileImporter(isPresented: $chooseArchive, allowedContentTypes: [.folder]) { choice in
                switch choice {
                case .success(let folder): importArchive(folder)
                case .failure(let error): message = error.localizedDescription
                }
            }
            .onDisappear { archiveTask?.cancel() }
            .photosPicker(isPresented: $picking, selection: $imports, maxSelectionCount: 12, matching: .images)
            .onChange(of: imports) { items in if !items.isEmpty { importImages(items) } }
            .confirmationDialog(
                CountMessage.delete.string(chosen.count), isPresented: $showDelete,
                titleVisibility: .visible
            ) {
                Button(localized("删除本地文件", "Delete from this app"), role: .destructive) { removeSelected() }
                Button(localized("取消", "Cancel"), role: .cancel) {}
            } message: {
                Text(label("album.delete.confirmation-message", "Delete selected photos?"))
            }
            .alert("Gloam", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") {}
            } message: {
                Text(message ?? "")
            }
        }
    }

    @ViewBuilder private func thumbnail(_ shot: Shot) -> some View {
        let tile = Color.graphite.aspectRatio(1, contentMode: .fit)
            .overlay(DiskImage(url: model.roll.preview(shot)))
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if multiple { heart(shot) } else { Color.clear.frame(width: 16, height: 16) }
                    if shot.kind == .movie {
                        Image(systemName: "video.fill")
                        if let clip = shot.movieDetails {
                            let seconds = Int(clip.duration.rounded())
                            Text(String(format: "%d:%02d", seconds / 60, seconds % 60)).font(.caption2.bold())
                                .monospacedDigit()
                        }
                    }
                    if shot.kind == .livePhoto { Image(systemName: "livephoto") }
                    if shot.hasRaw { Text("RAW").font(.caption2.bold()) }
                }.shadow(radius: 3).padding(7)
            }
            .overlay {
                if selected.contains(shot.id) {
                    ZStack(alignment: .bottomTrailing) {
                        Color.black.opacity(0.35);
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.orange).padding(6)
                    }
                }
            }.clipped().contentShape(Rectangle())
        if multiple {
            Button {
                if !selected.insert(shot.id).inserted { selected.remove(shot.id) }
            } label: {
                tile
            }
        } else {
            NavigationLink(value: shot.id) { tile.albumSource(shot.id, in: transitions) }.accessibilityIdentifier(
                "album.item." + shot.id.uuidString
            )
            .accessibilityLabel(shot.title)
            .overlay(alignment: .bottomLeading) {
                Button {
                    model.favorite(shot)
                } label: {
                    heart(shot).padding(7).frame(width: 40, height: 40, alignment: .bottomLeading).contentShape(
                        Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(
                    label(model.favorites.contains(shot.id) ? "album.unfavorite" : "album.favorite", "Favorite")
                )
            }
            .contextMenu {
                Button(
                    label(model.favorites.contains(shot.id) ? "album.unfavorite" : "album.favorite", "Favorite")
                ) { model.favorite(shot) }
                Button(label("album.action.share", "Share")) { sharing.prepare([shot]) }
            }
        }
    }
    private func heart(_ shot: Shot) -> some View {
        Image(systemName: "heart.fill").font(.system(size: 14, weight: .semibold))
            .foregroundStyle(model.favorites.contains(shot.id) ? Brand.orange : Color.white).shadow(
                color: Color.black.opacity(0.26), radius: 2, y: 1)
    }
    private var selectionBar: some View {
        HStack(spacing: 8) {
            Button {
                selected = selected.count == visible.count ? [] : Set(visible.map(\.id))
            } label: {
                Text(CountMessage.selected.string(chosen.count))
                    .font(.system(size: 15, weight: .semibold)).padding(.horizontal, 9).frame(height: 38)
                    .background(
                        Brand.orange, in: Capsule())
            }
            Button {
                showDelete = true
            } label: {
                Image(systemName: "trash").frame(width: 42, height: 42)
            }.disabled(chosen.isEmpty)
            Button {
                sharing.prepare(chosen)
            } label: {
                Image(systemName: "square.and.arrow.up").frame(width: 42, height: 42)
            }.disabled(chosen.isEmpty)
            Menu {
                Button(label("album.action.select-all", "Select All")) { selected = Set(visible.map(\.id)) }
                Button(label("album.action.deselect-all", "Deselect All")) { selected.removeAll() }
                if chosen.count == 1, let photo = chosen.first, photo.editable {
                    Button(label("album.action.copy-parameters", "Copy Current Settings")) { copySource = photo }
                }
                Button(label("album.action.paste-parameters", "Paste Current Settings")) {
                    if let settings = model.copiedSettings {
                        batch = BatchRequest(items: chosen, settings: settings)
                    }
                }.disabled(chosen.isEmpty || model.copiedSettings == nil)
                Button(label("album.cameraSwitch.title", "Change Camera")) { batch = BatchRequest(items: chosen) }
                    .disabled(chosen.isEmpty)
                if !rawSelected.isEmpty {
                    Button {
                        sharing.open(rawSelected, .raw)
                    } label: {
                        Text(label("album.share.raw", "Share RAW Original"))
                    }
                    Button(label("album.delete.raw", "Delete RAW Original"), role: .destructive) {
                        deleteRaw = true
                    }
                }
                Button(label("album.favorite", "Favorite")) { model.favorites.formUnion(selected) }
                Button(label("album.unfavorite", "Unfavorite")) { model.favorites.subtract(selected) }
                Button(label("settings.export-to-photos", "Export")) {
                    let list = chosen; Task { for shot in list { await model.export(shot) } }
                }
                Button(localized("导入照片", "Import Photos")) { picking = true }
                archiveAction
            } label: {
                Image(systemName: "ellipsis").frame(width: 42, height: 42)
            }
        }.frame(height: 56).padding(.horizontal, 10).background(Color(white: 0.135), in: Capsule())
            .font(.system(size: 19)).overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
    }

    private var filterMenu: some View {
        let used = CameraStyle.menuOrder.filter { camera in
            model.shots.contains(where: { $0.recipe.camera.id == camera.id })
        }
        return VStack(spacing: 0) {
            Capsule().fill(.gray.opacity(0.45)).frame(width: 36, height: 4).padding(.vertical, 8)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    row(
                        "all", label("album.filter.all-photos", "All Photos"), model.shots.count, "photo.stack.fill"
                    )
                    row(
                        "favorites", label("album.filter.favorites", "Favorites"),
                        model.shots.filter { model.favorites.contains($0.id) }.count, "heart.fill")
                    ForEach(used) { cam in
                        row(
                            cam.id, cam.name, model.shots.filter { $0.recipe.camera.id == cam.id }.count,
                            cam.artwork)
                    }
                    if used.isEmpty {
                        Button("Import") {
                            showFilters = false; picking = true
                        }.frame(height: 50).foregroundStyle(Brand.orange)
                    }
                }
            }.frame(height: CGFloat(min(7, 2 + max(1, used.count))) * 50)
        }.frame(width: 258).background(Color(white: 0.16).opacity(0.97), in: RoundedRectangle(cornerRadius: 26))
            .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(.white.opacity(0.11), lineWidth: 0.5)).shadow(
                radius: 20)
    }
    private func row(_ id: String, _ title: String, _ count: Int, _ art: String) -> some View {
        Button {
            filter = id; selected.removeAll(); showFilters = false
        } label: {
            HStack(spacing: 12) {
                if id == "all" || id == "favorites" {
                    Image(systemName: art).font(.system(size: 21)).foregroundStyle(
                        id == "favorites" ? .red : .white
                    ).frame(width: 26)
                } else {
                    Artwork(name: art).frame(width: 27, height: 27)
                }
                Text(title).lineLimit(1).minimumScaleFactor(0.7); Spacer()
                HStack(spacing: 6) {
                    Text("\(count)").foregroundStyle(.secondary)
                    Image(systemName: filter == id ? "checkmark.circle.fill" : "circle").foregroundStyle(
                        filter == id ? Brand.orange : .gray.opacity(0.38)
                    ).font(.system(size: 18))
                }
            }.font(.system(size: 16, weight: .medium)).padding(.horizontal, 16).frame(height: 50).contentShape(
                Rectangle())
        }
    }
    private func removeSelected(onlyRaw: Bool = false) {
        let items = onlyRaw ? rawSelected : chosen
        guard !items.isEmpty, deletion == nil else { return }
        let title =
            onlyRaw
            ? label("album.delete.raw-progress", "Deleting RAW Originals")
            : label("album.delete.photos-progress", "Deleting Photos")
        deletion = AlbumProgress(title: title, total: items.count)
        Task {
            var removed = Set<UUID>()
            var errors = Set<UUID>()
            var problem: String?
            for item in items {
                do {
                    if onlyRaw {
                        model.replaceShot(try await model.roll.removeRaw(from: item))
                    } else {
                        try await model.roll.remove(item)
                        removed.insert(item.id)
                    }
                } catch {
                    errors.insert(item.id); problem = error.localizedDescription
                }
                deletion?.done += 1
            }
            model.shots.removeAll { removed.contains($0.id) }
            model.favorites.subtract(removed)
            selected = errors; multiple = !errors.isEmpty
            if !onlyRaw && visible.isEmpty && errors.isEmpty { filter = "all" }
            deletion = nil
            if let problem { message = problem } else { model.show(label("album.delete.success", "Deleted")) }
        }
    }
    private func importArchive(_ folder: URL) {
        guard !importing else { return }
        importing = true; scanProgress = 0
        archiveTask = Task {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer {
                if scoped { folder.stopAccessingSecurityScopedResource() }
                importing = false; archiveTask = nil; scanProgress = nil
                filter = "all"; multiple = false; selected.removeAll()
                model.reload()
            }
            var imported = 0, duplicates = 0, unsupported = 0, failed = 0
            var newlyStarred = Set<UUID>()
            do {
                let entries = try await model.roll.archiveFolders(in: folder)
                guard !entries.isEmpty else {
                    message = localized("文件夹内未找到带 meta.json 的拍摄记录。", "No captures with meta.json were found.")
                    return
                }
                for (index, item) in entries.enumerated() {
                    if Task.isCancelled { break }
                    do {
                        if let result = try await model.roll.importCapture(item) {
                            imported += 1
                            if result.favorite { newlyStarred.insert(result.shot.id) }
                        } else {
                            duplicates += 1
                        }
                    } catch is CancellationError { break } catch CameraArchive.Problem.unsupported {
                        unsupported += 1
                    } catch { failed += 1 }
                    scanProgress = Double(index + 1) / Double(entries.count)
                }
                model.favorites.formUnion(newlyStarred)
                message = localized(
                    "已导入 \(imported) 项，重复 \(duplicates) 项，无法识别 \(unsupported) 项，失败 \(failed) 项。",
                    "Imported \(imported) · Duplicates \(duplicates) · Unsupported \(unsupported) · Failed \(failed)"
                )
            } catch is CancellationError {} catch { message = error.localizedDescription }
        }
    }
    private func importImages(_ items: [PhotosPickerItem]) {
        importing = true
        let style = model.recipe
        Task {
            defer { imports = []; importing = false }
            for item in items {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw CameraProblem.cannotDecode
                    }
                    let result = try await model.roll.save(
                        photo: data, recipe: style, keepOriginal: true, imported: true)
                    await model.finish(result)
                } catch { message = error.localizedDescription }
            }
            filter = "all"
        }
    }
}

struct DetailView: View {
    @ObservedObject var model: CameraStore
    @State private var current: Shot
    // Preserve the order when the current item is unfavorited or changes camera.
    @State private var ordered: [UUID]
    let transitions: Namespace.ID?
    private var shot: Shot { model.shots.first { $0.id == current.id } ?? current }
    init(model: CameraStore, shot: Shot, ordered: [UUID], transitions: Namespace.ID? = nil) {
        self.model = model
        _current = State(initialValue: shot)
        _ordered = State(initialValue: ordered)
        self.transitions = transitions
    }
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    @State private var copying = false
    @State private var exportingTIFF = false
    @State private var showingDetails = false
    @State private var removingRaw = false
    @State private var batch: BatchRequest?
    @State private var sharing = AlbumShareState()
    @State private var editing = false
    @State private var upgradeNotice = false
    @State private var upgradeRequest: Shot?
    @State private var upgradeDraft: PhotoUpgradeDraft?
    private func openEditor() {
        guard upgradeRequest == nil else { return }
        upgradeDraft = nil
        if shot.needsEffectUpgrade { upgradeNotice = true } else { editing = true }
    }
    private func prepareUpgrade(_ source: Shot) async {
        do {
            let draft = try await model.roll.prepareEffectUpgrade(source)
            try Task.checkCancellation()
            guard upgradeRequest == source, shot == source, model.shots.contains(source) else { return }
            upgradeDraft = draft
            editing = true
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, upgradeRequest == source, shot.id == source.id else { return }
            model.show((error as? PhotoUpgradeError ?? .generation).localizedDescription)
        }
    }
    private var header: some View {
        ZStack {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left").circleButton()
                }.accessibilityIdentifier("photo.back").accessibilityLabel(localized("返回相册", "Back to album"))
                Spacer()
                Menu {
                    Button(label("settings.export-to-photos", "Export")) { Task { await model.export(shot) } }
                    if shot.kind == .movie && shot.hasSourceMovie == true {
                        Button(localized("分享源视频", "Share Original Video")) {
                            sharing.open([shot], .sourceVideo)
                        }.accessibilityIdentifier("photo.share.source")
                    }
                    if shot.hasRaw {
                        Button {
                            sharing.open([shot], .raw)
                        } label: {
                            Text(label("album.share.raw", "Share RAW Original"))
                        }
                        Button(label("album.delete.raw", "Delete RAW Original"), role: .destructive) {
                            removingRaw = true
                        }
                    }
                    if model.previewDetails && shot.kind == .photo {
                        ShareLink(item: model.roll.folder(shot).appendingPathComponent("Shot.json")) {
                            Text(label("album.share.json-debug", "Share JSON Info"))
                        }
                    }
                    if shot.editable {
                        Button(localized("导出原片 TIFF", "Export Original TIFF")) { exportingTIFF = true }
                        Button(label("album.action.copy-parameters", "Copy")) { copying = true }
                        Button(label("album.action.paste-parameters", "Paste Current Settings")) {
                            if let settings = model.copiedSettings {
                                batch = BatchRequest(items: [shot], settings: settings)
                            }
                        }.disabled(model.copiedSettings == nil)
                        if shot.canSwitchCamera {
                            Button(label("album.cameraSwitch.title", "Change Camera")) { openEditor() }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").circleButton()
                }
            }
            VStack(spacing: 4) {
                Text(shot.recipe.camera.name).font(.system(size: 15, weight: .bold))
                Text(shot.recipe.film.name).font(.system(size: 12))
            }.frame(width: 160, height: 44).background(Color(white: 0.135), in: Capsule())
                .contentShape(Capsule()).onTapGesture { showingDetails = true }
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("photo.caption").accessibilityLabel(shot.title)
        }.font(.system(size: 20, weight: .semibold)).padding(.horizontal, 16).padding(.top, 16)
    }
    private var media: some View {
        let index = ordered.firstIndex(of: shot.id)
        func adjacent(_ direction: Int) -> Shot? {
            guard let index, ordered.indices.contains(index + direction) else { return nil }
            let id = ordered[index + direction]
            return model.shots.first { $0.id == id }
        }
        return PhotoPager(
            roll: model.roll, shot: shot, previous: adjacent(-1), next: adjacent(1),
            onSelect: { current = $0 }, onClose: { dismiss() }
        )
        .padding(.horizontal, 8).frame(maxHeight: .infinity)
    }
    private func actions(vertical: Bool) -> some View {
        let axis = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return ZStack {
            axis {
                Button {
                    sharing.prepare([shot])
                } label: {
                    Image(systemName: "square.and.arrow.up").circleButton()
                }.accessibilityIdentifier("photo.share").accessibilityLabel(label("album.action.share", "Share"))
                Spacer()
                Button {
                    deleting = true
                } label: {
                    Image(systemName: "trash").circleButton()
                }
            }
            axis {
                Button {
                    model.favorite(shot)
                } label: {
                    Image(systemName: "heart.fill").foregroundStyle(
                        model.favorites.contains(shot.id) ? Brand.orange : .white
                    ).frame(width: 48, height: 44)
                }
                Button {
                    openEditor()
                } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 48, height: 44)
                }.accessibilityIdentifier("photo.edit").accessibilityLabel(localized("编辑照片", "Edit Photo"))
                    .disabled(!shot.editable).opacity(shot.editable ? 1 : 0.16)
            }.background(Color(white: 0.135), in: Capsule())
        }.font(.system(size: 21)).padding(.horizontal, vertical ? 6 : 16).padding(.vertical, vertical ? 10 : 0)
            .padding(.bottom, vertical ? 0 : 16)
    }
    var body: some View {
        GeometryReader { g in
            if g.size.width > g.size.height {
                HStack(spacing: 0) {
                    VStack(spacing: 4) {
                        header.padding(.top, -12); media
                    }
                    actions(vertical: true).frame(width: 64)
                }
            } else {
                VStack(spacing: 0) {
                    header; media; actions(vertical: false)
                }
            }
        }.background(.black).preferredColorScheme(.dark).foregroundStyle(.white).buttonStyle(.plain)
            .disabled(upgradeRequest != nil)
            .overlay {
                if upgradeRequest != nil {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    ProgressView(label("legacy-upgrade.processing", "Updating Photo"))
                        .padding(20).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityIdentifier("photo.upgrading")
                }
            }
            .task(id: upgradeRequest?.id) {
                guard let pending = upgradeRequest else { return }
                await prepareUpgrade(pending)
                if upgradeRequest == pending { upgradeRequest = nil }
            }
            .onChange(of: shot.id) { _ in
                upgradeRequest = nil; upgradeNotice = false; upgradeDraft = nil
            }
            .onChange(of: editing) { open in if !open { upgradeDraft = nil } }
            .onDisappear { upgradeRequest = nil }
            .overlay {
                if let toast = model.toast { Text(toast).padding(9).background(.ultraThinMaterial, in: Capsule()) }
            }
            #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
            #endif
            .confirmationDialog(
                label("legacy-upgrade.title", "Update Photo Effects"), isPresented: $upgradeNotice,
                titleVisibility: .visible
            ) {
                Button(label("legacy-upgrade.action", "Update")) { upgradeRequest = shot }
                    .accessibilityIdentifier("photo.upgrade")
                Button(localized("取消", "Cancel"), role: .cancel) {}
            } message: {
                Text(label("legacy-upgrade.confirmation-message", "Update the camera effect to edit this photo."))
            }
            .sheet(isPresented: $showingDetails) { ShotDetails(shot: shot) }
            .sheet(isPresented: $exportingTIFF) { OriginalExport(roll: model.roll, shot: shot) }
            .sheet(isPresented: $copying) { CopySettingsView(model: model, recipe: shot.recipe) }
            .modifier(AlbumSharing(roll: model.roll, state: $sharing))
            .sheet(item: $batch) { request in AlbumBatchView(model: model, request: request) {} }
            .confirmationDialog(
                label("album.delete.raw", "Delete RAW Original"), isPresented: $removingRaw,
                titleVisibility: .visible
            ) {
                Button(label("album.delete.raw", "Delete RAW Original"), role: .destructive) {
                    let source = shot
                    Task {
                        do { model.replaceShot(try await model.roll.removeRaw(from: source)) } catch {
                            model.show(error.localizedDescription)
                        }
                    }
                }
                Button(localized("取消", "Cancel"), role: .cancel) {}
            }
            .navigationDestination(isPresented: $editing) {
                PhotoEditor(model: model, shot: upgradeDraft?.source ?? shot, draft: upgradeDraft)
            }
            .albumDestination(shot.id, in: transitions)
            .confirmationDialog(
                CountMessage.delete.string(1), isPresented: $deleting, titleVisibility: .visible
            ) {
                Button(localized("删除本地文件", "Delete from this app"), role: .destructive) {
                    Task {
                        do {
                            let target = shot
                            try await model.roll.remove(target); model.favorites.remove(target.id); dismiss()
                            model.shots.removeAll { $0.id == target.id }
                        } catch { model.show(error.localizedDescription) }
                    }
                }
                Button(localized("取消", "Cancel"), role: .cancel) {}
            } message: {
                Text(label("album.delete.confirmation-message", "Delete from this app?"))
            }
    }
}

private extension View {
    @ViewBuilder func albumSource(_ id: UUID, in namespace: Namespace.ID) -> some View {
        #if os(iOS)
            if #available(iOS 18.0, *) { self.matchedTransitionSource(id: id, in: namespace) } else { self }
        #else
            self
        #endif
    }
    @ViewBuilder func albumDestination(_ id: UUID, in namespace: Namespace.ID?) -> some View {
        #if os(iOS)
            if #available(iOS 18.0, *), let namespace {
                self.navigationTransition(.zoom(sourceID: id, in: namespace))
            } else {
                self
            }
        #else
            self
        #endif
    }
}
