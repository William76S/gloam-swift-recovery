import SwiftUI
import AVFoundation
import Photos
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct Preferences: Codable {
    var grid = true
    var mirror = true
    var keepOriginal = true
    var exportToPhotos = false
    var saveRaw = false
    var highQuality = false
    var sound = false
    var newestFirst = true
    var hiddenCameras = Set<String>()
    var lastFilms = [String: String]()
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
            if let data = try? JSONEncoder().encode(options) { defaults.set(data, forKey: "Gloam.options.v1") }
        }
    }
    @Published var preview: CGImage?
    @Published var selection: Panel?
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
    let roll = PhotoRoll()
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
        if movie { r.dateStamp = false; r.crop = .full }
        return r
    }
    var available: [CameraStyle] { Catalog.cameras.filter { !options.hiddenCameras.contains($0.id) } }
    var locked: Bool { busy || recording || countdown > 0 || repeating }
    var visibleShots: [Shot] { options.newestFirst ? shots : Array(shots.reversed()) }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let json = JSONDecoder()
        let saved = defaults.data(forKey: "Gloam.recipe.v1").flatMap { try? json.decode(Recipe.self, from: $0) }
        var r = saved ?? Recipe()
        r.filmID = r.film.id
        recipe = r
        var settings =
            defaults.data(forKey: "Gloam.options.v1").flatMap { try? json.decode(Preferences.self, from: $0) }
            ?? Preferences()
        settings.hiddenCameras.remove(r.camera.id)
        options = settings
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
        reload()
        if selection != .roll { prepare() }
    }
    func pause() {
        active = false; cancelTimer(); startup?.cancel(); engine.stop(); ready = false
    }
    func panelChanged(_ panel: Panel?) {
        if panel == .roll {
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
    func choose(_ film: Film) {
        guard !locked else { return }
        let id = Catalog.camera(for: film).id
        if film.id != recipe.filmID { firstHalf = nil }
        options.lastFilms[id] = film.id
        options.hiddenCameras.remove(id)
        recipe.filmID = film.id
        if id != "GHALF" { collage = false }
    }
    func switchTo(_ camera: CameraStyle) {
        if let f = camera.films.first(where: { $0.id == options.lastFilms[camera.id] }) ?? camera.films.first {
            choose(f)
        }
        selection = nil
    }
    func open(_ url: URL) {
        if let film = Catalog.link(url), !locked { selection = nil; choose(film) }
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
        zoom = min(6, max(1, value))
        engine.setZoom(zoom)
    }
    func setBias(_ value: Double) {
        exposure = min(2, max(-2, value))
        engine.bias(Float(exposure))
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
            self.engine.shutter(
                raw: self.canRAW && self.options.saveRaw && !self.collage, flash: self.flash,
                highQuality: self.options.highQuality)
        }
    }
    private func handle(_ event: CameraEvent) {
        switch event {
        case .started(let raw, let flash):
            ready = true; canRAW = raw; canFlash = flash; unavailable = nil
            engine.setZoom(zoom); engine.bias(Float(exposure))
        case .frame(let image): if active && selection != .roll { preview = image }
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
                    await finish(shot)
                } catch { cancelTimer(); show(error.localizedDescription) }
            }
        }
    }
    func finish(_ shot: Shot) async {
        shots.removeAll { $0.id == shot.id }
        shots.insert(shot, at: 0)
        if options.exportToPhotos { await export(shot) }
    }
    func export(_ shot: Shot) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { show("未获相册写入权限，文件仍在本地相册。"); return }
        let url = roll.output(shot)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(
                    with: shot.kind == .movie ? .video : .photo, fileURL: url, options: nil)
            }
            show("已导出到系统相册")
        } catch { show(error.localizedDescription) }
    }
}
