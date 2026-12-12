import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

#if os(iOS)
    import UIKit

    /// Use the scene that owns this view, including while orientation lock is active.
    struct RotationReader: UIViewRepresentable {
        let changed: (CaptureRotation, CGFloat) -> Void
        func makeUIView(context: Context) -> WindowProbe {
            let view = WindowProbe()
            view.isUserInteractionEnabled = false
            view.callback = changed
            return view
        }
        func updateUIView(_ view: WindowProbe, context: Context) { view.callback = changed; view.read() }
        final class WindowProbe: UIView {
            var callback: ((CaptureRotation, CGFloat) -> Void)?
            private var last: CaptureRotation?
            private var lastWidth: CGFloat = 0
            override func didMoveToWindow() { super.didMoveToWindow(); read() }
            override func layoutSubviews() { super.layoutSubviews(); read() }
            func read() {
                guard let scene = window?.windowScene else { return }
                let orientation: UIInterfaceOrientation
                #if compiler(>=6.2)
                    if #available(iOS 26.0, *) {
                        orientation = scene.effectiveGeometry.interfaceOrientation
                    } else {
                        orientation = scene.interfaceOrientation
                    }
                #else
                    orientation = scene.interfaceOrientation
                #endif
                let value: CaptureRotation
                switch orientation {
                case .portrait: value = .portrait
                case .portraitUpsideDown: value = .upsideDown
                case .landscapeLeft: value = .left
                case .landscapeRight: value = .right
                default: return
                }
                let pixels = scene.screen.bounds.width * scene.screen.scale
                guard last != value || pixels != lastWidth else { return }
                last = value; lastWidth = pixels
                DispatchQueue.main.async { [weak self] in self?.callback?(value, pixels) }
            }
        }
    }
#endif

struct HorizontalCameraLayout {
    let finder: CGRect
    let actions, shutter: CGPoint
    let barLength, scale: CGFloat
    init(_ size: CGSize, _ crop: Crop) {
        let side = min(60, size.width * 0.065)
        let bottom = min(23, size.height * 0.05)
        let h = size.height - bottom
        let cx = size.width * 0.5 - 7
        scale = min(1, h / 390)
        actions = CGPoint(x: side + max(25, 32 * scale), y: h / 2)
        shutter = CGPoint(x: size.width - side - 40 * scale, y: h / 2)
        barLength = min(h - 12, 510)
        let limit = max(140, min(cx - actions.x - 37, shutter.x - cx - 49) * 2)
        let ratio = crop.ratio ?? 4 / 3
        let width = min(limit, (h - 14) * ratio)
        let height = width / ratio
        finder = CGRect(x: cx - width / 2, y: (h - height) / 2, width: width, height: height)
    }
}

#if os(iOS)
    import AVKit

    @available(iOS 17.2, *)
    struct HardwareShutter: UIViewRepresentable {
        let enabled: Bool
        let capture: () -> Void
        final class Coordinator {
            var handler: (() -> Void)?
            var interaction: AVCaptureEventInteraction?
        }
        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            let coordinator = context.coordinator
            let shutter = AVCaptureEventInteraction { [weak coordinator] event in
                guard event.phase == .ended else { return }
                DispatchQueue.main.async {
                    guard let coordinator, coordinator.interaction?.isEnabled == true else { return }
                    coordinator.handler?()
                }
            }
            shutter.isEnabled = enabled
            coordinator.handler = capture
            coordinator.interaction = shutter
            view.addInteraction(shutter)
            return view
        }
        func updateUIView(_ view: UIView, context: Context) {
            context.coordinator.handler = capture
            context.coordinator.interaction?.isEnabled = enabled
        }
        static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
            if let interaction = coordinator.interaction {
                interaction.isEnabled = false; view.removeInteraction(interaction)
            }
            coordinator.handler = nil
            coordinator.interaction = nil
        }
    }
#endif
