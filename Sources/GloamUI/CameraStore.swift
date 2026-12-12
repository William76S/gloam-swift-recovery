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
    var maxCameras: Set<String>?
    var videoEdge: Int?
    var videoFPS: Int?
    var dynamicRange: VideoRange?
    var lockVideoWB: Bool?
    var globalMapping: Bool?
    var hfMode: String?
    var stabilization: Int?
    var logEvents: Bool?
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
    @Published var previewDetails = false
    @Published var events: [String] = [] {
        didSet { defaults.set(events, forKey: "Gloam.diagnostics.v1") }
    }
    private func log(_ action: String) {
        guard options.more.logEvents == true else { return }
        let stamp = Date().formatted(date: .abbreviated, time: .standard)
        events = Array(events.suffix(199)) + ["\(stamp)   \(recipe.filmID)   \(action)"]
    }
    @Published var unavailable: String?
    @Published var ready = false
    @Published var busy = false
    @Published var recording = false
    @Published var movie = false
    @Published var live = false
    @Published var canMax = false
    @Published var videoOptions = VideoCapabilities()
    @Published var effectiveRate = 30
    @Published var liveProgress: Double?
    var videoGraph: Bool { movie || recipe.camera.id == "HF20" }
    @Published var pendingVideos = 0
    private var videoLocation: CLLocation?
    @Published var effectiveEdge = 1080
    var supportsMaxCamera: Bool { ["M72", "GRD"].contains(recipe.camera.id) && !movie && !live }
    var useMax: Bool { canMax && supportsMaxCamera && options.more.maxCameras?.contains(recipe.camera.id) == true }
    var requestedEdge: Int { options.more.videoEdge ?? (recipe.retroVideo == false ? 2160 : 1080) }
    func setMax(_ enabled: Bool) {
        guard !enabled || (canMax && supportsMaxCamera) else {
            show(label("camera.max.unsupported-lens", "MAX unavailable")); return
        }
        var selection = options.more.maxCameras ?? []
        if enabled {
            selection.insert(recipe.camera.id)
            if !defaults.bool(forKey: "Gloam.maxHelp.v1") { maxNotice = true }
            if flash { flash = false; show(label("camera.max.flash-disabled", "Flash off")) }
        } else {
            selection.remove(recipe.camera.id)
        }
        options.more.maxCameras = selection
    }
    func toggleFlash() {
        if videoGraph {
            guard canFlash else { show(label("video.torch-unavailable", "Light unavailable")); return }
            flash.toggle(); engine.torch(flash); return
        }
        guard canFlash && !live else { show(label("camera.format-fallback", "Flash unavailable")); return }
        flash.toggle()
        if flash {
            if useMax { setMax(false); show(label("camera.max.flash-disabled-max", "MAX mode turned off.")) }
        }
    }
    @Published var front = false
    @Published var flash = false
    @Published var canFlash = false
    @Published var canRAW = false
    @Published var lensScale: Double = 1
    @Published var telephoto: Double?
    @Published var zoom: Double = 1
    @Published var exposure: Double = 0
    @Published var countdown = 0
    @Published var delay = 0
    @Published var repeating = false
    @Published var nextCapture: Date?
    @Published var pendingMax = 0
    @Published var maxNotice = false
    @Published var albumTip = false
    func dismissMaxNotice() {
        maxNotice = false
        defaults.set(true, forKey: "Gloam.maxHelp.v1")
    }
    func dismissAlbumTip() {
        albumTip = false
        defaults.set(true, forKey: "Gloam.albumTip.v1")
    }
    @Published var recovering = false
    @Published var savedFrames = 0
    private var lastShutter: TimeInterval = 0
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
    private lazy var geo: GeoStamp = {
        let stamp = GeoStamp()
        stamp.denied = { [weak self] in
            guard let self, self.options.more.location else { return }
            self.options.more.location = false
            self.permission = .location
        }
        return stamp
    }()
    private lazy var outputLibrary = PhotoLibraryOutput(roll: roll)
    private var syncTask: Task<Void, Never>?
    @Published var permission: PermissionNotice?
    @Published var checkingExport = false
    func setAutomaticExport(_ enabled: Bool) {
        guard enabled else { options.exportToPhotos = false; return }
        guard !checkingExport else { return }
        checkingExport = true
        Task {
            defer { checkingExport = false }
            let access = await PhotoLibraryOutput.destination(requestReadAccess: true)
            if access == .denied { permission = .photos; return }
            options.exportToPhotos = true
        }
    }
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
        r.calibration = .local
        if videoGraph || live { r.dateStamp = false; r.border = false; r.leak = nil; r.dust = nil }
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
        r.adoptCaptureOptics()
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
        events = defaults.stringArray(forKey: "Gloam.diagnostics.v1") ?? []
        favorites = Set(
            (defaults.stringArray(forKey: "Gloam.favorites.v1") ?? []).compactMap(UUID.init(uuidString:)))
        // Clearing these only at launch keeps the current session unchanged.
        // Remove old values too, so re-enabling preservation cannot resurrect them.
        if settings.more.preserveZoom {
            zoom = max(0.5, defaults.object(forKey: "Gloam.zoom") as? Double ?? 1)
        } else {
            defaults.removeObject(forKey: "Gloam.zoom")
        }
        if settings.more.preserveExposure {
            exposure = defaults.double(forKey: "Gloam.exposure")
        } else {
            defaults.removeObject(forKey: "Gloam.exposure")
        }
        if !settings.more.preserveWB {
            recipe.tint = 0; recipe.temperature = 0
            if let data = try? JSONEncoder().encode(recipe) { defaults.set(data, forKey: "Gloam.recipe.v1") }
            for camera in Catalog.cameras {
                let key = "Gloam.perCamera." + camera.id
                guard let data = defaults.data(forKey: key), var style = try? json.decode(Recipe.self, from: data),
                    style.tint != 0 || style.temperature != 0
                else { continue }
                style.tint = 0; style.temperature = 0
                if let update = try? JSONEncoder().encode(style) { defaults.set(update, forKey: key) }
            }
        }
        movie = r.camera.id == "HF20" && (settings.more.hfMode ?? "video") == "video"
        live = r.camera.id == "HF20" && settings.more.hfMode == "livePhoto"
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
        recoverPhotos()
        if selection != .roll && selection != .cameras { prepare() }
    }
    func pause() {
        if videoGraph && flash { engine.torch(false); flash = false }
        active = false; geo.refresh(false); cancelTimer(); startup?.cancel(); engine.stop(); ready = false
    }
    func panelChanged(_ panel: Panel?) {
        if panel != nil && albumTip { dismissAlbumTip() }
        if panel == .roll || panel == .cameras {
            if videoGraph && flash { engine.torch(false); flash = false }
            startup?.cancel(); engine.stop(); ready = false
        } else if panel == nil && active && !recording {
            prepare()
        }
    }
    func prepare() {
        guard active else { return }
        startup?.cancel()
        ready = false
        unavailable = nil
        startup = Task { [weak self] in
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard let self, !Task.isCancelled, self.active else { return }
            guard granted else { self.unavailable = CameraProblem.noPermission.localizedDescription; return }
            var opt = CaptureOptions()
            opt.video = self.videoGraph
            opt.live = self.live
            opt.fps = self.options.more.videoFPS ?? 30
            opt.shortEdge = self.requestedEdge
            opt.stabilization = self.options.more.stabilization ?? 1
            opt.dynamicRange = self.options.more.dynamicRange ?? .sdr
            opt.lockWhiteBalance = self.options.more.lockVideoWB ?? false
            opt.globalMapping = self.options.more.globalMapping ?? false
            #if os(iOS)
                let wide = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil
                self.telephoto = Framing.telephoto
                opt.lensScale = Framing.lens(
                    at: self.zoom, wide: wide, telephoto: self.telephoto, front: self.front)
            #endif
            opt.highQuality = self.videoGraph && self.recipe.retroVideo == false
            opt.front = self.front
            opt.mirror = self.options.mirror
            if (self.movie || self.live) && self.options.sound {
                opt.sound = await AVCaptureDevice.requestAccess(for: .audio)
                if !opt.sound && !Task.isCancelled {
                    self.options.sound = false
                    self.permission = .microphone
                    self.show(
                        label(
                            "video.microphone-muted", "Microphone access is unavailable. Recording without audio."))
                }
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
        if videoGraph && flash { engine.torch(false) }
        if let saved = try? JSONEncoder().encode(recipe) {
            defaults.set(saved, forKey: "Gloam.perCamera." + recipe.camera.id)
        }
        let cached = defaults.data(forKey: "Gloam.perCamera." + camera.id).flatMap {
            try? JSONDecoder().decode(Recipe.self, from: $0)
        }
        var next = Recipe.initial(for: camera)
        if let cached, cached.camera.id == camera.id {
            next = cached
            next.adoptCaptureOptics()
        } else if let previous = camera.films.first(where: { $0.id == options.lastFilms[camera.id] }) {
            next.filmID = previous.id
        }
        recipe = next
        flash = false; collage = false; firstHalf = nil; delay = 0
        movie = camera.id == "HF20" && (options.more.hfMode ?? "video") == "video"
        live = camera.id == "HF20" && options.more.hfMode == "livePhoto"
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
        if videoGraph && flash { engine.torch(false) }
        movie.toggle(); live = false
        if recipe.camera.id == "HF20" { options.more.hfMode = movie ? "video" : "photo" }
        flash = false; collage = false; firstHalf = nil; delay = 0
        preview = nil; prepare()
    }
    func setMode(video: Bool, livePhoto: Bool = false) {
        guard !locked && (video != movie || livePhoto != live) else { return }
        if videoGraph && flash { engine.torch(false) }
        movie = video; live = livePhoto && !video
        if recipe.camera.id == "HF20" { options.more.hfMode = video ? "video" : live ? "livePhoto" : "photo" }
        flash = false; collage = false; firstHalf = nil; delay = 0
        preview = nil; prepare()
    }
    func flip() {
        guard !locked, ready else { return }
        front.toggle()
        flash = false; zoom = 1; exposure = 0
        preview = nil; prepare()
    }
    func finishZoom() { defaults.set(zoom, forKey: "Gloam.zoom") }
    func setZoom(_ value: Double, remember: Bool = true) {
        guard value.isFinite, !busy, !repeating, countdown == 0 else { return }
        let minZoom = recording ? lensScale : (supportsWide && !front ? 0.5 : 1)
        let next = min(maxZoom, max(minZoom, value))
        let nextLens = Framing.lens(at: next, wide: supportsWide, telephoto: telephoto, front: front)
        zoom = next
        if remember { finishZoom() }
        if !recording && nextLens != lensScale {
            if active { prepare() }
        } else {
            engine.setZoom(next)
        }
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
    private var rotation: CaptureRotation = .portrait
    func rotate(_ to: CaptureRotation) {
        guard rotation != to else { return }
        rotation = to
        engine.rotate(to)
    }
    func focus(_ point: CGPoint) {
        engine.focus(
            at: Framing.focus(
                point, crop: effective.crop, mirror: front && options.mirror, video: videoGraph, rotation: rotation)
        )
    }
    func recoverPhotos(manual: Bool = false) {
        guard !recovering else { return }
        recovering = true
        Task {
            defer { recovering = false }
            do {
                let report = try await roll.recoverMax(manual: manual)
                pendingMax = report.pending
                shots = try await roll.list()
                if report.recovered > 0 {
                    show(localized("已恢复 \(report.recovered) 张 MAX 照片", "Recovered \(report.recovered) MAX photos"))
                } else if pendingMax > 0 {
                    show(localized("还有 MAX 照片未完成，可在存储中重试。", "Some MAX photos are pending. Retry in Storage."))
                }
            } catch { show(error.localizedDescription) }
        }
    }
    func reload() {
        Task {
            do { shots = try await roll.list() } catch { show(error.localizedDescription) }
        }
    }
    func cancelTimer() {
        nextCapture = nil; repeating = false; timer?.cancel(); timer = nil; countdown = 0
    }
    private func videoRequest(live: Bool = false) -> VideoTakeSettings {
        VideoTakeSettings(
            recipe: effective, fps: effectiveRate > 0 ? effectiveRate : 30, range: videoOptions.effectiveRange,
            audio: videoOptions.audio && options.sound, keepSource: options.keepOriginal, front: front,
            mirrored: options.mirror, zoom: zoom, live: live)
    }
    func shutter() {
        if albumTip { dismissAlbumTip() }
        guard !maxNotice else { return }
        if repeating || countdown > 0 { cancelTimer(); return }
        guard ready, !busy else { return }
        if movie {
            busy = true
            if recording {
                engine.stopRecording()
            } else {
                videoLocation = options.more.location ? geo.snapshot : nil
                if options.more.location { geo.refresh(true) }
                engine.record(videoRequest())
            }
        } else {
            savedFrames = 0
            repeating = delay == -1
            schedule(after: max(0, delay))
        }
    }
    func toggleCollage() {
        guard !locked else { return }
        collage.toggle(); firstHalf = nil; delay = 0
        if collage {
            options.saveRaw = false
            show(label("camera.collage.enabled", "Take two photos."))
        }
    }
    private func continueSequence() {
        guard repeating, active else { return }
        let wait = Framing.nextInterval(after: ProcessInfo.processInfo.systemUptime - lastShutter)
        nextCapture = Date().addingTimeInterval(wait)
        schedule(after: 0, interval: wait)
    }
    private func schedule(after seconds: Int, interval: Double = 0) {
        timer?.cancel()
        timer = Task { [weak self] in
            if interval > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(interval * 1e9)) } catch { return }
            }
            for n in stride(from: seconds, to: 0, by: -1) {
                self?.countdown = n
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
            guard let self, !Task.isCancelled, self.active, self.ready else { return }
            self.countdown = 0; self.busy = true; self.nextCapture = nil;
            self.lastShutter = ProcessInfo.processInfo.systemUptime
            var captured = self.effective
            if let probability = captured.leakProbability {
                captured.leak = Double.random(in: 0..<1) < probability ? Double.random(in: 0.46...0.86) : 0
                captured.leakProbability = nil
            }
            self.captureRecipe = captured
            self.currentCoordinate = self.options.more.location ? self.geo.snapshot : nil
            if self.options.more.location { self.geo.refresh(true) }
            if self.videoGraph {
                if self.live {
                    self.liveProgress = 0
                    self.engine.record(self.videoRequest(live: true))
                } else {
                    self.engine.captureVideoStill(self.videoRequest())
                }
                return
            }
            self.engine.shutter(
                raw: self.canRAW && self.options.saveRaw && !self.collage && !self.live, flash: self.flash,
                highQuality: self.options.highQuality, silent: self.options.more.silent, maxMode: self.useMax)
        }
    }
    private func handle(_ event: CameraEvent) {
        switch event {
        case .selectedStop(let stop):
            if ready && selection == nil && !locked { setStop(stop) }
        case .videoOptions(let detected):
            videoOptions = detected
            if detected.effectiveRange != (options.more.dynamicRange ?? .sdr) {
                show(
                    localized(
                        "当前镜头不支持所选动态范围，已切换到 " + detected.effectiveRange.title,
                        "Using " + detected.effectiveRange.title + " with this lens."))
            }
        case .format(let supported, let maxCapture, let fps, let shortEdge):
            canMax = maxCapture; effectiveRate = fps; effectiveEdge = shortEdge
            if live && !supported { live = false; show(label("camera.format-fallback", "Live Photo unavailable")) }
            if videoGraph
                && ((options.more.videoFPS != nil && fps != options.more.videoFPS)
                    || (options.more.videoEdge != nil && shortEdge != options.more.videoEdge))
            {
                let rate = String(format: label("camera.video.frame-rate", "%1$lld fps"), Int64(fps))
                show(localized("当前镜头使用 ", "Using ") + "\(shortEdge)p · " + rate)
            }
            if useMax { flash = false }
        case .capabilities(let wide, let lens, let maximum, let choices, let actual, let silent):
            lensScale = lens
            supportsWide = wide; maxZoom = maximum; stops = choices; currentStop = actual; canSilent = silent
            if let aperture, !choices.contains(aperture) { self.aperture = nil }
            if !wide && zoom < 1 { zoom = 1 }
            zoom = min(zoom, maximum)
        case .started(let raw, let flash):
            log(movie ? "video ready" : live ? "live ready" : "camera ready")
            ready = true; canRAW = raw; canFlash = flash; unavailable = nil
            engine.setZoom(zoom); engine.bias(Float(exposure)); if !stops.isEmpty { engine.aperture(aperture) }
        case .frame(let image): if active && selection != .roll && selection != .cameras { preview = image }
        case .unavailable(let why):
            liveProgress = nil
            log("camera unavailable"); unavailable = why; ready = false; busy = false; cancelTimer()
        case .problem(let why): liveProgress = nil; log("capture failed"); busy = false; cancelTimer(); show(why)
        case .recording(let value):
            recording = value; busy = false; recordingStarted = value ? Date() : nil
        case .liveProgress(let value):
            if live && busy { liveProgress = value }
        case .videoStill(let frame):
            let location = currentCoordinate
            currentCoordinate = nil
            Task {
                defer { busy = false; continueSequence() }
                do {
                    let shot = try await roll.saveVideoStill(frame)
                    await finish(shot, location: location)
                } catch { cancelTimer(); show(error.localizedDescription) }
            }
        case .soundInterrupted:
            show(localized("录音已中断，视频将继续录制。", "Audio interrupted. Video recording continues."))
        case .movie(let clip):
            recording = false; recordingStarted = nil
            if clip.settings.live {
                liveProgress = 1
                let location = currentCoordinate
                currentCoordinate = nil
                Task {
                    defer { liveProgress = nil; busy = false; continueSequence() }
                    do {
                        let shot = try await clip.save(into: roll)
                        await finish(shot, location: location)
                    } catch {
                        if let frame = clip.liveFrame, let fallback = try? await roll.saveVideoStill(frame) {
                            await finish(fallback, location: location)
                            show(
                                localized(
                                    "实况片段不可用，已保留静态照片。", "The movie was unavailable. The still photo was saved."))
                        } else {
                            cancelTimer(); show(error.localizedDescription)
                        }
                    }
                }
                return
            }
            busy = false
            let location = videoLocation
            videoLocation = nil
            pendingVideos += 1
            Task {
                defer { pendingVideos -= 1 }
                do {
                    let shot = try await clip.save(into: roll)
                    await finish(shot, location: location)
                    if clip.sourceFailed {
                        show(localized("已保存成片，源视频写入失败。", "Saved the video without its source clip."))
                    } else if !options.exportToPhotos {
                        show(label("video.recording-completed", "Video Recorded"))
                    }
                } catch { show(error.localizedDescription) }
            }
        case .livePhoto(let data, let movieURL, let time):
            let style = captureRecipe ?? effective
            Task {
                defer {
                    try? FileManager.default.removeItem(at: movieURL)
                    currentCoordinate = nil; busy = false
                    continueSequence()
                }
                do {
                    let liveShot = try await LivePair.develop(
                        photo: data, movie: movieURL, stillTime: time, recipe: style, into: roll,
                        keepOriginal: options.keepOriginal)
                    await finish(liveShot, location: currentCoordinate)
                } catch {
                    do {
                        let still = try await roll.save(
                            photo: data, recipe: style, keepOriginal: options.keepOriginal)
                        await finish(still, location: currentCoordinate)
                        show(localized("实况片段不可用，已保留静态照片。", "The movie was unavailable. The still photo was saved."))
                    } catch { cancelTimer(); show(error.localizedDescription) }
                }
            }
        case .photo(let data, let raw, let usedMax, let proRAW, let cropZoom):
            if collage && firstHalf == nil {
                firstHalf = data; busy = false;
                show(localized("已拍下第一格，请拍第二格。", "Frame 1 saved. Take the second photo.")); return
            }
            var style = captureRecipe ?? effective
            if raw != nil { style.rawZoom = cropZoom }
            Task {
                defer { busy = false; continueSequence() }
                do {
                    let shot = try await roll.save(
                        photo: data, recipe: style, keepOriginal: options.keepOriginal,
                        firstFrame: firstHalf, raw: raw,
                        quality: usedMax ? (options.highQuality ? 0.99 : 0.94) : PhotoRoll.captureJPEGQuality,
                        isMax: usedMax,
                        metadata: PhotoMetadata(
                            data: data, zoom: zoom, front: front, mirrored: front && options.mirror),
                        appleProRAW: proRAW)
                    if raw != nil && shot.recipe.rawDevelopment != true {
                        show(
                            localized(
                                "RAW 无法显影，已使用 JPEG 并保留 DNG。", "Kept the DNG and used the JPEG for this photo."))
                    }
                    firstHalf = nil
                    if shot.recipe.halfFramePair == true { show(label("collage.saved", "Collage Saved")) }
                    await finish(shot, location: currentCoordinate)
                    currentCoordinate = nil
                } catch {
                    if usedMax { pendingMax = max(1, pendingMax) }
                    cancelTimer(); show(error.localizedDescription)
                }
            }
        }
    }
    func replaceShot(_ shot: Shot) {
        log("updated " + shot.kind.rawValue)
        if let index = shots.firstIndex(where: { $0.id == shot.id }) {
            let prior = shots[index]
            shots[index] = shot
            guard prior.revision != shot.revision, shot.kind == .photo, options.exportToPhotos else { return }
            let earlier = syncTask
            syncTask = Task { [weak self] in
                await earlier?.value
                guard let self, self.options.exportToPhotos else { return }
                do {
                    try await self.outputLibrary.sync(shot)
                } catch {
                    self.show(
                        localized("已保存本地编辑，系统相册未更新。", "Saved locally. The copy in Photos could not be updated."))
                }
            }
        } else {
            reload()
        }
    }
    func finish(_ shot: Shot, location: CLLocation? = nil) async {
        shots.removeAll { $0.id == shot.id }
        let index = shots.firstIndex { $0.date < shot.date } ?? shots.endIndex
        shots.insert(shot, at: index)
        if repeating { savedFrames += 1 }
        if active && selection == nil && !repeating && shot.imported != true
            && !defaults.bool(forKey: "Gloam.albumTip.v1")
        {
            albumTip = true
        }
        log("saved " + shot.kind.rawValue)
        if options.exportToPhotos { await export(shot, location: location) }
    }
    func export(_ shot: Shot, location: CLLocation? = nil) async {
        let access = await PhotoLibraryOutput.destination(requestReadAccess: false)
        guard access != .denied else {
            permission = .photos
            options.exportToPhotos = false
            return
        }
        do {
            let result = try await outputLibrary.export(shot, location: location, to: access)
            switch result {
            case .album: show(label("album.share.saved-to-app-album", "Saved to the app album"))
            case .limited: show(label("album.share.saved-to-system-library-limited", "Saved to Photos"))
            case .library: show(label("album.share.exported", "Exported"))
            case .denied: permission = .photos
            }
        } catch { show(error.localizedDescription) }
    }
}
