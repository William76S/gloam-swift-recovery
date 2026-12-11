import Foundation
@preconcurrency import AVFoundation

public enum VideoRange: String, CaseIterable, Identifiable, Codable, Sendable {
    case sdr, hlgHDR, appleLog
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .sdr: return "SDR";
        case .hlgHDR: return "HLG HDR";
        case .appleLog: return "Apple Log"
        }
    }
}
public struct MovieDetails: Codable, Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let duration: Double
    public let framesPerSecond: Double
    public let hasAudio: Bool
    public let sourceRange: VideoRange
    public static func read(_ url: URL, range: VideoRange) async throws -> Self {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CameraProblem.cannotDecode
        }
        let (size, rotation, fps) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let dimensions = size.applying(rotation)
        let length = try await asset.load(.duration).seconds
        let sound = try await asset.loadTracks(withMediaType: .audio)
        guard length.isFinite && length > 0 && dimensions.width.isFinite && dimensions.height.isFinite else {
            throw CameraProblem.cannotDecode
        }
        return Self(
            width: Int(abs(dimensions.width)), height: Int(abs(dimensions.height)), duration: length,
            framesPerSecond: Double(fps), hasAudio: !sound.isEmpty, sourceRange: range)
    }
}
public struct VideoCapabilities: Sendable {
    public var ranges: [VideoRange] = [.sdr]
    public var frameRates: [Int] = [30]
    public var heights: [Int] = [1080]
    public var stabilizers: [Int] = [0]
    public var effectiveRange: VideoRange = .sdr
    public var globalMapping = false
    public var audio = false
    public var lockSupported = false
    public init() {}
}
public enum ZoomRocker {
    public static func velocity(_ displacement: Double) -> Double {
        let mag = max(0, min(1, (abs(displacement) - 0.08) / 0.92))
        return (displacement < 0 ? -1 : 1) * mag * mag * 1.35
    }
    public static func update(scale: Double, velocity: Double, elapsed: TimeInterval, limits: ClosedRange<Double>)
        -> Double
    {
        min(limits.upperBound, max(limits.lowerBound, scale * pow(2, velocity * min(0.08, max(0, elapsed)))))
    }
}

#if os(iOS)
    extension VideoRange {
        var colorSpace: AVCaptureColorSpace? {
            switch self {
            case .sdr: return .sRGB
            case .hlgHDR: return .HLG_BT2020
            case .appleLog:
                if #available(iOS 17.0, *) { return .appleLog }
                return nil
            }
        }
    }
    extension VideoCapabilities {
        static let stabilizationModes: [AVCaptureVideoStabilizationMode] = [
            .off, .standard, .cinematic, .cinematicExtended,
        ]
        static let rates = [25, 30, 60]
        static let allowedHeights = [720, 1080, 2160]
        static func supports(_ format: AVCaptureDevice.Format, fps: Int, range: VideoRange) -> Bool {
            if format.unsupportedCaptureOutputClasses.contains(where: { kind in
                ObjectIdentifier(kind) == ObjectIdentifier(AVCaptureMovieFileOutput.self)
                    || ObjectIdentifier(kind) == ObjectIdentifier(AVCaptureVideoDataOutput.self)
            }) {
                return false
            }
            guard let space = range.colorSpace, format.supportedColorSpaces.contains(space),
                format.videoSupportedFrameRateRanges.contains(where: {
                    $0.minFrameRate <= Double(fps) && Double(fps) <= $0.maxFrameRate
                })
            else { return false }
            if range != .sdr {
                let pixelType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
                return pixelType == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                    || pixelType == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
            }
            return true
        }
        static func scan(_ device: AVCaptureDevice, audio: Bool) -> Self {
            let current = device.activeFormat
            let dimensions = current.formatDescription.dimensions
            let formats = device.formats.filter {
                $0.formatDescription.dimensions.width == dimensions.width
                    && $0.formatDescription.dimensions.height == dimensions.height
            }
            let duration = device.activeVideoMinFrameDuration.seconds
            let fps = duration.isFinite && duration > 0 ? Int((1 / duration).rounded()) : 30
            var result = Self()
            result.effectiveRange = VideoRange.allCases.first { $0.colorSpace == device.activeColorSpace } ?? .sdr
            result.heights = allowedHeights.filter { height in
                device.formats.contains { format in
                    let d = format.formatDescription.dimensions
                    return d.height == Int32(height) && d.width == Int32(height * 16 / 9)
                        && supports(format, fps: fps, range: result.effectiveRange)
                }
            }
            result.ranges = VideoRange.allCases.filter { mode in
                formats.contains { supports($0, fps: fps, range: mode) }
            }
            result.frameRates = rates.filter { rate in
                formats.contains { supports($0, fps: rate, range: result.effectiveRange) }
            }
            result.stabilizers = stabilizationModes.indices.filter {
                $0 == 0 || current.isVideoStabilizationModeSupported(stabilizationModes[$0])
            }
            result.globalMapping = current.isGlobalToneMappingSupported && result.effectiveRange == .sdr
            result.audio = audio
            result.lockSupported = device.isWhiteBalanceModeSupported(.locked)
            return result
        }
    }
#endif
