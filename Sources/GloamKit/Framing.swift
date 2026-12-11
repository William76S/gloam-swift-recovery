import Foundation
import AVFoundation

public enum CaptureRotation: Sendable {
    case portrait, upsideDown, left, right
    public var horizontal: Bool { self == .left || self == .right }
}

/// Ratios are relative to the main camera. Only switch to a real telephoto
/// when the hardware reports the switch-over point. A fixed recording session
/// continues to use its current physical lens.
public enum Framing {
    public static func lens(at zoom: Double, wide: Bool, telephoto: Double?, front: Bool) -> Double {
        if front { return 1 }
        if zoom < 1 && wide { return 0.5 }
        if let telephoto, telephoto > 1, zoom >= telephoto { return telephoto }
        return 1
    }
    public static func nextInterval(after elapsed: Double) -> Double {
        max(0, 3 - max(0, elapsed))
    }
    public static var telephoto: Double? {
        #if os(iOS)
            guard AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back) != nil else {
                return nil
            }
            for type in [AVCaptureDevice.DeviceType.builtInTripleCamera, .builtInDualCamera] {
                guard let stack = AVCaptureDevice.default(type, for: .video, position: .back) else { continue }
                let scales = [1.0] + stack.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
                let devices = stack.constituentDevices.sorted {
                    $0.activeFormat.videoFieldOfView > $1.activeFormat.videoFieldOfView
                }
                guard devices.count == scales.count,
                    let main = devices.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }),
                    let tele = devices.firstIndex(where: { $0.deviceType == .builtInTelephotoCamera }),
                    scales[main] > 0
                else { continue }
                let ratio = scales[tele] / scales[main]
                if (1.4...8).contains(ratio) { return ratio }
            }
        #endif
        return nil
    }

    /// Tap coordinates originate in the cropped portrait preview. Convert to
    /// the centered sensor window before rotating into capture-device space.
    public static func focus(
        _ p: CGPoint, crop: Crop, mirror: Bool, video: Bool, rotation: CaptureRotation = .portrait
    ) -> CGPoint {
        let long: CGFloat = video ? 6400 : 4800
        let sensor = CGRect(
            x: 0, y: 0, width: rotation.horizontal ? long : 3600, height: rotation.horizontal ? 3600 : long)
        let area = crop.area(in: sensor)
        let x = (area.minX + p.x * area.width) / sensor.width
        let y = (area.minY + p.y * area.height) / sensor.height
        let u = min(1, max(0, mirror ? 1 - x : x)), v = min(1, max(0, y))
        switch rotation {
        case .portrait: return CGPoint(x: v, y: 1 - u)
        case .upsideDown: return CGPoint(x: 1 - v, y: u)
        case .right: return CGPoint(x: u, y: v)
        case .left: return CGPoint(x: 1 - u, y: 1 - v)
        }
    }
}

extension Recipe {
    /// System-processed JPEG already reflects the zoom. A sensor negative
    /// needs the residual digital crop exactly once, before aspect framing.
    public func renderArea(in bounds: CGRect) -> CGRect {
        guard rawDevelopment == true, let zoom = rawZoom, zoom.isFinite, zoom > 1.001 else {
            return crop.area(in: bounds)
        }
        let w = floor(bounds.width / min(12, zoom))
        let h = floor(bounds.height / min(12, zoom))
        let window = CGRect(x: floor(bounds.midX - w / 2), y: floor(bounds.midY - h / 2), width: w, height: h)
        return crop.area(in: window)
    }
}
