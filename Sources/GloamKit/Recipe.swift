import Foundation

public enum Crop: String, Codable, CaseIterable, Sendable {
    case sensor = "4:3", cinema = "21:9", full = "FULL", classic = "3:2", square = "1:1", print = "5:4", wide =
        "16:9"
    public var ratio: CGFloat? {
        switch self {
        case .sensor: return 4.0 / 3
        case .cinema: return 21.0 / 9
        case .full: return nil
        case .classic: return 1.5
        case .square: return 1
        case .print: return 1.25
        case .wide: return 16.0 / 9
        }
    }
    public func area(in bounds: CGRect) -> CGRect {
        guard let ratio, bounds.width > 0, bounds.height > 0 else { return bounds }
        let target = bounds.width >= bounds.height ? ratio : 1 / ratio
        let w = floor(min(bounds.width, bounds.height * target))
        let h = floor(min(bounds.height, bounds.width / target))
        return CGRect(x: floor(bounds.midX - w / 2), y: floor(bounds.midY - h / 2), width: w, height: h)
    }
}

public struct Recipe: Codable, Equatable, Sendable {
    public var opticalModel: OpticalModel?
    /// Absent on previously saved photos. Only the capture preferences migrate.
    public var processingRevision: Int?
    var archiveVariant: FilmVariant?
    public var filmID: String {
        didSet {
            guard oldValue != filmID, let opticalModel else { return }
            archiveVariant = nil
            savedHalation = nil
            savedDiffusion = nil
            savedEdgeHalation = nil
            savedShoulder = nil
            savedFilmTone = nil
            if usesMeter {
                savedRaw?.scaleFactor = nil
                if let captureMeter { applyMeter(captureMeter) }
            }
            let previous = ProfileOptics.profile(oldValue, model: opticalModel).sharpen?.amount ?? 0
            if sharpness == previous { sharpness = optics?.sharpen?.amount ?? 0 }
        }
    }
    public var strength = 1.0
    public var crop = Crop.full
    var captureMeter: RawMeter?
    var lutSceneEV: Double?
    var balanceInput: RawWhiteBalance?
    public var ev = 0.0 {
        didSet { if ev != oldValue { captureMeter = nil } }
    }
    public var temperature = 0.0
    public var tint = 0.0
    public var saturation = 1.0
    public var contrast = 1.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var grain = 1.0
    public var vignette = 0.18
    public var sharpness = 0.0
    public var mist = 0.0
    public var mistQuality: MistQuality?
    public var border = false
    public var dateStamp = false
    public var borderID: String?
    public var dateID: String?
    public var dateYear: Int?
    public var imprintLayout: ImprintLayout?
    public var halation: Double? {
        didSet { if oldValue != halation { savedHalation = nil } }
    }
    public var diffusion: Double?
    var savedHalation: FilmHalation?
    var savedEdgeHalation: EdgeHalation?
    var savedDiffusion: HighlightDiffusion?
    var savedRaw: RawDevelopment?
    var savedBaseTone: ToneLayer?
    var savedFilmTone: ToneLayer?
    var savedShoulder: HighlightShoulder?
    var usesRecoveredLight: Bool {
        opticalModel == .pipeline && (processingRevision == 3 || usesToneResponse)
    }
    public var useCCDNoise: Bool?
    public var retroVideo: Bool?
    public var redShift: Int?
    public var blueShift: Int?
    public var shadowGrain: Double?
    public var vibrance: Double?
    public var blackPoint: Double?
    public var whitePoint: Double?
    public var negativeExposure: Double?
    public var leak: Double?
    public var leakProbability: Double?
    public var dust: Double?
    public var rawDevelopment: Bool?
    public var rawZoom: Double?
    public var negativeGeometry: NegativeGeometry?
    public var flashFired: Bool?
    public var appleProRAW: Bool?
    public var halfFramePair: Bool?
    public var calibration: DeviceCalibration?
    public var film: Film { Catalog.film(filmID) }
    public var camera: CameraStyle { Catalog.camera(for: film) }
    public init(film: Film = Catalog.films[0]) { filmID = film.id }
}

public struct EditHistory: Sendable {
    public let baseline: Recipe
    public private(set) var current: Recipe
    private var prior: [Recipe] = []
    private var later: [Recipe] = []
    public var canUndo: Bool { !prior.isEmpty }
    public var canRedo: Bool { !later.isEmpty }
    public init(_ recipe: Recipe) { current = recipe; baseline = recipe }
    public mutating func reset() { apply(baseline) }
    public mutating func apply(_ next: Recipe) {
        guard next != current else { return }
        prior.append(current)
        if prior.count > 60 { prior.removeFirst() }
        later.removeAll()
        current = next
    }
    public mutating func undo() {
        guard let item = prior.popLast() else { return }
        later.append(current); current = item
    }
    public mutating func redo() {
        guard let item = later.popLast() else { return }
        prior.append(current); current = item
    }
}

public enum CameraProblem: LocalizedError {
    case incompatibleCamera, incompatiblePipeline, rawUnavailable
    case cannotDecode, cannotRender, noPermission, noCamera, failedToSave, busy, brokenCube, missingResource
    public var errorDescription: String? {
        switch self {
        case .incompatiblePipeline: return CountMessage.otherVersion.string(1)
        case .incompatibleCamera:
            return Resources.text("album.paste.camera-mismatch", "The selected photo uses a different camera.")
        case .rawUnavailable: return "此设备无法读取这份 RAW 底片，请切回原始照片。"
        case .cannotDecode: return "无法读取这张照片。"
        case .cannotRender: return "处理失败，请尝试其他照片或降低分辨率。"
        case .noPermission:
            return Resources.text(
                "permission.camera.required.message", "Allow camera access in Settings or import a photo.")
        case .noCamera: return "相机不可用。可以从相册导入照片。"
        case .failedToSave: return "无法保存，请检查存储空间和权限。"
        case .busy: return "相机正在处理上一次拍摄。"
        case .brokenCube: return "色彩表的格式或尺寸不正确。"
        case .missingResource: return "无法读取所需的本地素材。"
        }
    }
}

/// The normalized box is stored independently of the original resolution.
public struct ImprintLayout: Codable, Equatable, Sendable {
    public let type: String
    public let box: CGRect
    public let rotated: Bool
    public init?(type: String, box: CGRect, rotated: Bool) {
        guard !type.isEmpty, box.size.width > 0, box.size.height > 0, box.minX >= 0, box.minY >= 0,
            box.maxX <= 1.000001, box.maxY <= 1.000001,
            box.width.isFinite, box.height.isFinite
        else { return nil }
        self.type = type
        self.box = box
        self.rotated = rotated
    }
}
