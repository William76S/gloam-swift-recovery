import SwiftUI
import CoreLocation
#if SWIFT_PACKAGE
    import GloamKit
#endif
#if os(iOS)
    import CoreMotion
#endif

struct LevelGuide: View {
    #if os(iOS)
        @State private var sensor = CMMotionManager()
    #endif
    @State private var angle: Double?
    var body: some View {
        ZStack {
            if let angle, abs(angle) < 25 {
                HStack(spacing: 70) {
                    Capsule().fill(.white).frame(width: 24, height: 1)
                    Capsule().fill(.white).frame(width: 24, height: 1)
                }
                Capsule().fill(abs(angle) < 1 ? Brand.orange : .white).frame(width: 66, height: 2)
                    .rotationEffect(.degrees(-angle))
            }
        }
        #if os(iOS)
            .onAppear {
                guard sensor.isDeviceMotionAvailable else { return }
                sensor.deviceMotionUpdateInterval = 1 / 20
                sensor.startDeviceMotionUpdates(to: .main) { motion, _ in
                    guard let vector = motion?.gravity else { return }
                    guard hypot(vector.x, vector.y) > 0.15 else { self.angle = nil; return }
                    let degrees = (atan2(vector.x, -vector.y) * 180 / Double.pi).remainder(dividingBy: 90)
                    self.angle = degrees.rounded(.toNearestOrAwayFromZero) == 0 ? 0 : degrees
                }
            }
            .onDisappear { sensor.stopDeviceMotionUpdates() }
        #endif
    }
}

@MainActor
final class GeoStamp: NSObject, CLLocationManagerDelegate {
    private lazy var manager: CLLocationManager = {
        let instance = CLLocationManager()
        instance.desiredAccuracy = kCLLocationAccuracyHundredMeters
        instance.delegate = self
        return instance
    }()
    var denied: (() -> Void)?
    private var active = false
    private var last: CLLocation?
    var snapshot: CLLocation? {
        guard active, let last, abs(last.timestamp.timeIntervalSinceNow) < 300 else { return nil }
        return last
    }
    func refresh(_ enabled: Bool) {
        active = enabled
        if !enabled { last = nil; return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        default:
            last = nil
            Task { @MainActor in
                if active { denied?() }
            }
        }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in if self.active { self.refresh(true) } }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let value = locations.last
        Task { @MainActor in
            if self.active, let value, value.horizontalAccuracy >= 0 { self.last = value }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

struct QuickControls: View {
    @ObservedObject var model: CameraStore
    @Binding var dial: CameraDial?
    private var size: CGFloat { 74 }
    var body: some View {
        GeometryReader { g in
            let n = max(0.72, min(1, g.size.width / 424))
            VStack(spacing: 0) {
                if dial == .aperture {
                    stops
                } else {
                    VStack(spacing: 16 * n) {
                        HStack(spacing: 0) {
                            tool("number", "settings.grid-lines", "Grid Lines", model.options.grid, n) {
                                model.options.grid.toggle()
                            }
                            tool(
                                "level", "settings.level-indicator", "Level Indicator", model.options.more.level, n
                            ) { model.options.more.level.toggle() }
                            tool(
                                "viewfinder", "settings.digital-zoom-frame", "Zoom Frame",
                                model.options.more.zoomFrame, n
                            ) { model.options.more.zoomFrame.toggle() }
                        }
                        HStack(spacing: 0) {
                            tool(
                                model.options.more.location ? "location.fill" : "location.slash.fill",
                                "settings.keep-location-info", "Location Information", model.options.more.location,
                                n
                            ) { model.options.more.location.toggle() }
                            tool("timer", "camera.quick-setting.timer", "Timer", model.delay > 0, n) {
                                model.delay = model.delay == 0 ? 3 : model.delay == 3 ? 10 : 0
                            }.disabled(model.movie)
                            tool("repeat", "camera.interval.title", "Interval", model.delay < 0, n) {
                                model.delay = model.delay == -1 ? 0 : -1
                                model.collage = false; model.firstHalf = nil
                            }.disabled(model.movie)
                        }
                        HStack(spacing: 0) {
                            tool(
                                "camera.aperture", "camera.aperture.title", "Lens Aperture", model.aperture != nil,
                                n
                            ) { dial = .aperture }
                            tool("gearshape.fill", "settings.title", "Settings", false, n) {
                                dial = nil; model.selection = .settings
                            }
                        }
                    }
                }
            }.frame(width: g.size.width, height: g.size.height).offset(y: dial == .quick ? 10 : 0)
        }.frame(height: dial == .aperture ? 191 : 440)
            .background(Color(white: 0.104), in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.06), lineWidth: 0.5))
            .gesture(DragGesture(minimumDistance: 30).onEnded { if $0.translation.height > 35 { dial = nil } })
    }
    private func tool(
        _ sf: String, _ key: String, _ fallback: String, _ active: Bool, _ n: CGFloat,
        _ action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 9 * n) {
                ZStack {
                    Circle().fill(Color(white: 0.05))
                    if sf == "timer" {
                        TimerSymbol(delay: max(0, model.delay), size: 28 * n)
                    } else {
                        Image(systemName: sf).font(.system(size: 27 * n, weight: .semibold))
                    }
                }.frame(width: size * n, height: size * n)
                Text(label(key, fallback)).font(.system(size: 13 * n)).lineLimit(1).minimumScaleFactor(0.76)
            }.frame(width: 113 * n).foregroundStyle(
                active ? Brand.orange : .white
            ).contentShape(Rectangle())
        }.accessibilityIdentifier("quick." + key)
            .accessibilityLabel(label(key, fallback))
            .accessibilityAddTraits(active ? .isSelected : [])
    }
    private var stops: some View {
        let supports = model.stops.count > 1
        let actual = model.aperture ?? model.currentStop
        return VStack(spacing: 10) {
            HStack {
                Button {
                    dial = .quick
                } label: {
                    Image(systemName: "chevron.left").font(.title3).modifier(
                        DarkCircle(diameter: 35, opacity: 0.07))
                }
                Spacer()
                Text(label("camera.aperture.title", "Lens Aperture")).font(.system(size: 15, weight: .medium))
                Spacer()
                Button {
                    model.setStop(nil)
                } label: {
                    Text("A").foregroundStyle(Brand.orange).font(.title2).modifier(
                        DarkCircle(diameter: 35, opacity: 0.07))
                }
            }
            Text(actual > 0 ? String(format: "ƒ/%.1f", actual) : "—").font(
                .system(size: 28, weight: .light, design: .rounded))
            HStack {
                Button(label("camera.aperture.auto", "Auto")) { model.setStop(nil) }.foregroundStyle(
                    model.aperture == nil ? Brand.orange : .white)
                if supports {
                    ForEach(model.stops, id: \.self) { stop in
                        Spacer()
                        Button {
                            model.setStop(stop)
                        } label: {
                            Circle().strokeBorder(model.aperture == stop ? Brand.orange : .white, lineWidth: 1.8)
                                .frame(width: 12, height: 12).frame(width: 36, height: 36)
                        }.accessibilityLabel("ƒ/\(stop)")
                    }
                } else {
                    Spacer()
                    Text(label("camera.aperture.mainLensOnly", "Available on the main camera.")).font(.caption)
                        .foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 16).font(.system(size: 14))
            Spacer(minLength: 0)
        }.padding(.top, 12).padding(.horizontal, 20)
    }
}

struct IntervalStatus: View {
    @ObservedObject var model: CameraStore
    var body: some View {
        VStack(spacing: 5) {
            if model.repeating {
                HStack(spacing: 10) {
                    Text(String(format: label("camera.interval.saved", "%lld saved"), Int64(model.savedFrames)))
                    if let deadline = model.nextCapture {
                        TimelineView(.periodic(from: .now, by: 0.1)) { clock in
                            Text(
                                String(
                                    format: label("camera.interval.next", "Next in %.1f s"),
                                    max(0, deadline.timeIntervalSince(clock.date))))
                        }
                    } else {
                        Text(label("camera.interval.processing", "Capturing"))
                    }
                }
            } else {
                Text(
                    model.busy
                        ? label("camera.interval.finishing", "Saving last photo")
                        : label("camera.interval.ready", "3s interval · Tap shutter to start"))
            }
        }.font(.system(size: 12, weight: .medium)).monospacedDigit().padding(9).background(
            Color.black.opacity(0.62), in: Capsule()
        ).allowsHitTesting(false)
    }
}
