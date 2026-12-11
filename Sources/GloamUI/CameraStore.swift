import SwiftUI
import AVFoundation
import Photos
import CoreLocation
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct Preferences: Codable {
    var grid = false
    var mirror = true
    var keepOriginal = true
    var exportToPhotos = false
    var saveRaw = false
    var highQuality = false
    var sound = false
    var newestFirst = true
    var hiddenCameras = Set<String>()
    var extras: CameraPreferences?
    var more: CameraPreferences {
        get { extras ?? CameraPreferences() }
        set { extras = newValue }
    }
    var lastFilms = [String: String]()
}

struct CameraPreferences: Codable {
    var silent = false
    var level = false
    var zoomFrame = false
    var location = false
    var preserveZoom = true
    var preserveExposure = true
    var preserveWB = true
}

enum Panel: String, Identifiable {
    case cameras, settings, roll, adjust
    var id: String { rawValue }
}

@MainActor
public final class CameraStore: ObservableObject {
    @Published var recipe: Recipe {
        didSet {
            engine.update(effective)
            if let data = try? JSONEncoder().encode(recipe) { defaults.set(data, forKey: "Gloam.recipe.v1") }
        }
    }
    @Published var options: Preferences {
        didSet {
            if oldValue.more.location != options.more.location { geo.refresh(options.more.location && active) }
            if let data = try? JSONEncoder().encode(options) { defaults.set(data, forKey: "Gloam.options.v1") }
        }
    }
    @Published var preview: CGImage?
    @Published var selection: Panel?
    @Published var copiedSettings: RecipeTransfer?
    @Published var shots = [Shot]()
    @Published var toast: String?
    @Published var unavailable: String?
    @Published var ready = false
    @Published var busy = false
    @Published var recording = false
    @Published var movie = false
    @Published var front = false
    @Published var flash = false
    @Published var canFlash = false
    @Published var canRAW = false
    @Published var zoom: Double = 1
    @Published var exposure: Double = 0
    @Published var countdown = 0
    @Published var delay = 0
    @Published var repeating = false
    @Published var collage = false
    @Published var firstHalf: Data?
    @Published var recordingStarted: Date?
    @Published var favorites: Set<UUID> = [] {
        didSet { defaults.set(favorites.map(\.uuidString), forKey: "Gloam.favorites.v1") }
    }
    @Published var aperture: Float?
    @Published var currentStop: Float = 0
    @Published var stops = [Float]()
    @Published var canSilent = false
    @Published var supportsWide = false
    @Published var maxZoom: Double = 6
    let roll = PhotoRoll()
    private let geo = GeoStamp()
    private var currentCoordinate: CLLocation?
    private let defaults: UserDefaults
    private var timer: Task<Void, Never>?
    private var messageTimer: Task<Void, Never>?
    private var startup: Task<Void, Never>?
    private var active = false
    private var captureRecipe: Recipe?
    private lazy var engine = CameraSessionManager { [weak self] event in
        Task { @MainActor in self?.handle(event) }
    }
    var effective: Recipe {
        var r = recipe
        if movie { r.dateStamp = false }
        return r
    }
    var available: [CameraStyle] { CameraStyle.menuOrder.filter { !options.hiddenCameras.contains($0.id) } }
    var locked: Bool { busy || recording || countdown > 0 || repeating }
    var visibleShots: [Shot] { options.newestFirst ? shots : Array(shots.reversed()) }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let json = JSONDecoder()
        let saved = defaults.data(forKey: "Gloam.recipe.v1").flatMap { try? json.decode(Recipe.self, from: $0) }
        var r = saved ?? Recipe.initial(for: Catalog.style("T3"))
        r.filmID = r.film.id
        if r.crop == .full && !defaults.bool(forKey: "Gloam.restoredGeometry") {
            r.crop = Recipe.initial(for: r.camera).crop
        }
        if !defaults.bool(forKey: "Gloam.restoredGeometry") {
            defaults.set(true, forKey: "Gloam.restoredGeometry")
            if let data = try? JSONEncoder().encode(r) { defaults.set(data, forKey: "Gloam.recipe.v1") }
        }
        recipe = r
        var settings =
            defaults.data(forKey: "Gloam.options.v1").flatMap { try? json.decode(Preferences.self, from: $0) }
            ?? Preferences()
        settings.hiddenCameras.remove(r.camera.id)
        options = settings
        favorites = Set(
            (defaults.stringArray(forKey: "Gloam.favorites.v1") ?? []).compactMap(UUID.init(uuidString:)))
        if settings.more.preserveZoom { zoom = max(0.5, defaults.object(forKey: "Gloam.zoom") as? Double ?? 1) }
        if settings.more.preserveExposure { exposure = defaults.double(forKey: "Gloam.exposure") }
        if !settings.more.preserveWB { recipe.tint = 0; recipe.temperature = 0 }
        movie = r.camera.id == "HF20"
    }
    func show(_ text: String) {
        messageTimer?.cancel()
        toast = text
        messageTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }
    func activate() {
        guard !active else { return }
        active = true
        if options.more.location { geo.refresh(true) }
        reload()
        if selection != .roll && selection != .cameras { prepare() }
    }
    func pause() {
        active = false; geo.refresh(false); cancelTimer(); startup?.cancel(); engine.stop(); ready = false
    }
    func panelChanged(_ panel: Panel?) {
        if panel == .roll || panel == .cameras {
            startup?.cancel(); engine.stop(); ready = false
        } else if panel == nil && active && !recording {
            prepare()
        }
    }
    func prepare() {
        startup?.cancel()
        ready = false
        unavailable = nil
        startup = Task { [weak self] in
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard let self, !Task.isCancelled, self.active else { return }
            guard granted else { self.unavailable = CameraProblem.noPermission.localizedDescription; return }
            var opt = CaptureOptions()
            opt.video = self.movie
            #if os(iOS)
                opt.ultrawide =
                    self.zoom < 1 && !self.front
                    && AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil
            #endif
            opt.highQuality = self.movie && self.recipe.retroVideo == false
            opt.front = self.front
            opt.mirror = self.options.mirror
            if opt.video && self.options.sound {
                opt.sound = await AVCaptureDevice.requestAccess(for: .audio)
                if !opt.sound { self.show("麦克风未授权，将录制静音视频。") }
            }
            guard self.active, !Task.isCancelled else { return }
            self.engine.update(self.effective)
            self.engine.start(opt)
        }
    }
    func favorite(_ shot: Shot) {
        if !favorites.insert(shot.id).inserted { favorites.remove(shot.id) }
    }
    func choose(_ film: Film) {
        guard !locked else { return }
        let style = Catalog.camera(for: film)
        if style.id != recipe.camera.id { switchTo(style) }
        if recipe.filmID != film.id { firstHalf = nil }
        options.lastFilms[style.id] = film.id
        recipe.filmID = film.id
    }
    func switchTo(_ camera: CameraStyle) {
        guard !locked else { return }
        options.hiddenCameras.remove(camera.id)
        guard camera.id != recipe.camera.id else { return }
        if let saved = try? JSONEncoder().encode(recipe) {
            defaults.set(saved, forKey: "Gloam.perCamera." + recipe.camera.id)
        }
        let cached = defaults.data(forKey: "Gloam.perCamera." + camera.id).flatMap {
            try? JSONDecoder().decode(Recipe.self, from: $0)
        }
        var next = Recipe.initial(for: camera)
        if let cached, cached.camera.id == camera.id {
            next = cached
        } else if let previous = camera.films.first(where: { $0.id == options.lastFilms[camera.id] }) {
            next.filmID = previous.id
        }
        recipe = next
        flash = false; collage = false; firstHalf = nil; delay = 0
        movie = camera.id == "HF20"
        engine.update(effective)
        if active && selection == nil { prepare() }
    }
    func open(_ url: URL) {
        guard !locked else { return }
        if url.scheme == "gloamcam", url.host == "shoot", url.lastPathComponent == "last" {
            selection = nil; return
        }
        if let camera = Catalog.cameras.first(where: { $0.id == url.lastPathComponent }), Catalog.link(url) != nil {
            switchTo(camera); selection = nil
        } else if let film = Catalog.link(url) {
            choose(film); selection = nil
        }
    }
    func changeMode() {
        guard !locked else { return }
        movie.toggle()
        flash = false; collage = false; firstHalf = nil; delay = 0
        preview = nil; prepare()
    }
    func flip() {
        guard !locked else { return }
        front.toggle()
        flash = false; zoom = 1; exposure = 0
        preview = nil; prepare()
    }
    func setZoom(_ value: Double) {
        let oldWide = zoom < 1
        zoom = min(maxZoom, max(supportsWide && !front ? 0.5 : 1, value))
        defaults.set(zoom, forKey: "Gloam.zoom")
        if oldWide != (zoom < 1), !recording && !busy { prepare() } else { engine.setZoom(zoom) }

    }
    func setBias(_ value: Double) {
        exposure = min(2, max(-2, value))
        engine.bias(Float(exposure))
        defaults.set(exposure, forKey: "Gloam.exposure")
    }
    func setStop(_ value: Float?) {
        guard let value else { aperture = nil; engine.aperture(nil); return }
        if stops.contains(value) { aperture = value; engine.aperture(value) }
    }
    func focus(_ point: CGPoint) {
        engine.focus(at: CGPoint(x: point.y, y: front && options.mirror ? point.x : 1 - point.x))
    }
    func reload() {
        Task {
            do { shots = try await roll.list() } catch { show(error.localizedDescription) }
        }
    }
    func cancelTimer() {
        repeating = false; timer?.cancel(); timer = nil; countdown = 0
    }
    func shutter() {
        if repeating || countdown > 0 { cancelTimer(); return }
        guard ready, !busy else { return }
        if movie {
            busy = true
            if !recording { captureRecipe = effective }
            engine.record()
        } else {
            repeating = delay == -1
            schedule(after: max(0, delay))
        }
    }
    private func schedule(after seconds: Int) {
        timer?.cancel()
        timer = Task { [weak self] in
            for n in stride(from: seconds, to: 0, by: -1) {
                self?.countdown = n
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
            guard let self, !Task.isCancelled, self.active, self.ready else { return }
            self.countdown = 0; self.busy = true
            self.captureRecipe = self.effective
            self.currentCoordinate = self.options.more.location ? self.geo.snapshot : nil
            if self.options.more.location { self.geo.refresh(true) }
            self.engine.shutter(
                raw: self.canRAW && self.options.saveRaw && !self.collage, flash: self.flash,
                highQuality: self.options.highQuality, silent: self.options.more.silent)
        }
    }
    private func handle(_ event: CameraEvent) {
        switch event {
        case .capabilities(let wide, let maximum, let choices, let actual, let silent):
            supportsWide = wide; maxZoom = maximum; stops = choices; currentStop = actual; canSilent = silent
            if let aperture, !choices.contains(aperture) { self.aperture = nil }
            if !wide && zoom < 1 { zoom = 1 }
            zoom = min(zoom, maximum)
        case .started(let raw, let flash):
            ready = true; canRAW = raw; canFlash = flash; unavailable = nil
            engine.setZoom(zoom); engine.bias(Float(exposure)); if !stops.isEmpty { engine.aperture(aperture) }
        case .frame(let image): if active && selection != .roll && selection != .cameras { preview = image }
        case .unavailable(let why): unavailable = why; ready = false; busy = false; cancelTimer()
        case .problem(let why): busy = false; cancelTimer(); show(why)
        case .recording(let value):
            recording = value; busy = false; recordingStarted = value ? Date() : nil
        case .movie(let url):
            recording = false; recordingStarted = nil; busy = true
            let style = captureRecipe ?? effective
            Task {
                defer { try? FileManager.default.removeItem(at: url); busy = false }
                do { try await finish(MovieLab.develop(url, recipe: style, into: roll)) } catch {
                    show(error.localizedDescription)
                }
            }
        case .photo(let data, let raw):
            if collage && firstHalf == nil {
                firstHalf = data; busy = false; show("已拍下第一格，请拍第二格。"); return
            }
            let style = captureRecipe ?? effective
            Task {
                defer { busy = false; if repeating && active { schedule(after: 3) } }
                do {
                    let shot = try await roll.save(
                        photo: data, recipe: style, keepOriginal: options.keepOriginal,
                        firstFrame: firstHalf, raw: raw, quality: options.highQuality ? 0.99 : 0.94)
                    firstHalf = nil
                    await finish(shot, location: currentCoordinate)
                    currentCoordinate = nil
                } catch { cancelTimer(); show(error.localizedDescription) }
            }
        }
    }
    func replaceShot(_ shot: Shot) {
        if let index = shots.firstIndex(where: { $0.id == shot.id }) { shots[index] = shot } else { reload() }
    }
    func finish(_ shot: Shot, location: CLLocation? = nil) async {
        shots.removeAll { $0.id == shot.id }
        shots.insert(shot, at: 0)
        if options.exportToPhotos { await export(shot, location: location) }
    }
    func export(_ shot: Shot, location: CLLocation? = nil) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { show("未获相册写入权限，文件仍在本地相册。"); return }
        let url = roll.output(shot)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.location = location
                request.creationDate = shot.date
                request.addResource(
                    with: shot.kind == .movie ? .video : .photo, fileURL: url, options: nil)
            }
            show("已导出到系统相册")
        } catch { show(error.localizedDescription) }
    }
}
