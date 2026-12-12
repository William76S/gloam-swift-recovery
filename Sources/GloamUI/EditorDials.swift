import SwiftUI
#if os(iOS)
    import UIKit
#endif

private func tickFeedback() {
    #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
    #endif
}
#if SWIFT_PACKAGE
    import GloamKit
#endif

enum EditorTab: String, Identifiable, Hashable, CaseIterable {
    case camera, filter, adjust, texture, other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .camera: return label("settings.section.camera", "Camera")
        case .filter: return label("editor.category.filter", "Filters")
        case .adjust: return label("editor.category.adjust", "Adjust")
        case .texture: return label("editor.category.texture", "Texture")
        case .other: return label("editor.category.other", "Other")
        }
    }
    static func visible(for camera: CameraStyle) -> [Self] {
        allCases.filter {
            switch $0 {
            case .filter: return !camera.menuFilms.isEmpty
            case .other: return !camera.frames.isEmpty || !camera.imprints.isEmpty
            default: return true
            }
        }
    }
}

extension DevelopControl {
    var title: String {
        switch self {
        case .exposure: return label("editor.parameter.exposure", "Exposure")
        case .negative: return label("editor.parameter.negative-exposure", "Negative Exposure")
        case .temperature: return label("editor.parameter.temperature", "Warmth")
        case .tint: return label("editor.parameter.tint", "Tint")
        case .highlights: return label("editor.parameter.highlight", "Highlights")
        case .shadows: return label("editor.parameter.shadow", "Shadows")
        case .contrast: return label("editor.parameter.contrast", "Contrast")
        case .blackPoint: return label("editor.parameter.black-point", "Black Point")
        case .whitePoint: return label("editor.parameter.white-point", "White Point")
        case .vibrance: return label("editor.parameter.vibrance", "Vibrance")
        case .sharpness: return label("editor.parameter.sharpen", "Sharpness")
        case .shadowGrain: return label("editor.parameter.shadow-grain", "Shadow Grain")
        case .mist: return label("editor.parameter.black-mist", "Black Mist")
        case .grain: return localized("颗粒", "Grain")
        case .vignette: return localized("暗角", "Vignette")
        case .halation: return label("editor.parameter.halation", "Halation")
        case .diffusion: return label("HDF", "Soft Glow")
        case .lightLeak: return label("editor.parameter.light-leak", "Light Leak")
        case .dust: return label("film-menu.dust", "Dust")
        case .intensity: return localized("强度", "Intensity")
        }
    }
    var icon: String {
        switch self {
        case .exposure: return "plusminus.circle.fill"
        case .negative: return "film"
        case .temperature: return "thermometer.medium"
        case .tint: return "drop.halffull"
        case .highlights: return "circle.lefthalf.filled"
        case .shadows: return "circle.righthalf.filled"
        case .contrast: return "circle.lefthalf.filled"
        case .blackPoint: return "circle.circle"
        case .whitePoint: return "circle.circle.fill"
        case .vibrance: return "viewfinder"
        case .sharpness: return "triangle.lefthalf.filled"
        case .shadowGrain: return "moon.stars"
        case .mist: return "cloud.fog"
        case .grain: return "aqi.medium"
        case .vignette: return "circle.dashed"
        case .halation: return "sun.haze"
        case .diffusion: return "sun.max"
        case .lightLeak: return "light.max"
        case .dust: return "sparkles"
        case .intensity: return "circle.righthalf.filled"
        }
    }
    func available(for style: Recipe) -> Bool {
        self != .negative || ["T3", "U2", "GHALF", "M72", "G1"].contains(style.camera.id)
    }
}

/// A strip that snaps to an item, leaving half a screen of travel at either end.
struct CenterStrip<Item: Hashable, Cell: View>: View {
    let items: [Item]
    let active: Item
    let spacing: CGFloat
    let select: (Item) -> Void
    var selectable: (Item) -> Bool = { _ in true }
    @ViewBuilder let cell: (Item) -> Cell
    @GestureState private var travel: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        GeometryReader { g in
            let idx = items.firstIndex(of: active) ?? 0
            HStack(spacing: 0) {
                ForEach(items, id: \.self) { item in
                    Button {
                        if active != item { tickFeedback() }; select(item)
                    } label: {
                        cell(item).frame(width: spacing, height: g.size.height).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!selectable(item)).accessibilityAddTraits(
                        item == active ? .isSelected : [])
                }
            }.fixedSize()
                .offset(x: g.size.width / 2 - spacing * (CGFloat(idx) + 0.5) + travel)
                .animation(reduced ? nil : .easeOut(duration: 0.16), value: idx)
                .animation(travel == 0 && !reduced ? .easeOut(duration: 0.17) : nil, value: travel)
        }
        .clipped().contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 8).updating($travel) { value, delta, _ in
                delta = value.translation.width
            }.onEnded { value in
                guard let i = items.firstIndex(of: active),
                    abs(value.translation.width) > abs(value.translation.height)
                else { return }
                let proposed = Int((value.predictedEndTranslation.width / spacing).rounded())
                let target = max(0, min(items.count - 1, i - proposed))
                let valid = items.indices.filter { selectable(items[$0]) }
                guard let next = valid.min(by: { abs($0 - target) < abs($1 - target) }) else { return }
                if next != i { tickFeedback(); select(items[next]) }
            })
    }
}

struct EditorNavigation: View {
    let tabs: [EditorTab]
    @Binding var active: EditorTab
    let cancel: () -> Void
    let save: () -> Void
    let busy: Bool
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color(white: 0.14)).frame(height: 0.5)
            HStack(spacing: 0) {
                Button(action: cancel) {
                    Image(systemName: "xmark").font(.system(size: 21, weight: .medium)).frame(width: 62, height: 48)
                }.accessibilityIdentifier("editor.cancel").accessibilityLabel(localized("取消", "Cancel"))
                CenterStrip(items: tabs, active: active, spacing: 76, select: { active = $0 }) { tab in
                    Text(tab.title).font(.system(size: 14, weight: tab == active ? .semibold : .regular))
                        .foregroundStyle(tab == active ? Brand.orange : Color.white)
                        .lineLimit(1).minimumScaleFactor(0.68)
                }
                .frame(height: 48).mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0), .init(color: .white, location: 0.065),
                            .init(color: .white, location: 0.935), .init(color: .clear, location: 1),
                        ], startPoint: .leading, endPoint: .trailing)
                )
                .overlay(alignment: .bottom) {
                    Capsule().fill(Brand.orange).frame(width: 21, height: 2).padding(.bottom, 3).allowsHitTesting(
                        false)
                }
                Button(action: save) {
                    Group {
                        if busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "checkmark").font(.system(size: 22, weight: .medium))
                        }
                    }.frame(width: 62, height: 48)
                }.accessibilityIdentifier("editor.save").accessibilityLabel(localized("存储", "Save"))
            }.buttonStyle(.plain)
        }
        .frame(height: 49)
    }
}

struct EditorDialIcon: View {
    let tool: DevelopControl
    let value: Int
    let accented: Bool
    private var arc: LinearGradient {
        let colors: [Color]
        switch tool {
        case .temperature: colors = [.indigo, .gray, .orange]
        case .tint: colors = [.green, .gray, .pink]
        default: colors = [accented ? Brand.orange : Color.white, accented ? Brand.orange : Color.white]
        }
        return .init(colors: colors, startPoint: .leading, endPoint: .trailing)
    }
    var body: some View {
        let fraction = CGFloat(value) / CGFloat(tool.maximumPosition)
        let travel = min(1, abs(fraction))
        let ink: Color = accented ? Brand.orange : .white
        ZStack {
            Circle().fill(Color(white: 0.125))
            Circle().strokeBorder(ink.opacity(accented ? 0.27 : 0.17), lineWidth: 2)
            if travel > 0.001 {
                Circle().inset(by: 1).trim(from: 0, to: travel)
                    .rotation(.degrees(-90))
                    .scale(x: fraction < 0 ? -1 : 1, y: 1)
                    .stroke(arc, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            switch tool {
            case .temperature: Artwork(name: "WhiteBalanceThermometer").frame(width: 20, height: 21)
            case .tint: Artwork(name: "PhotoEditorTint").frame(width: 19, height: 20)
            case .highlights: Artwork(name: "PhotoEditorHighlights").frame(width: 20, height: 20)
            case .shadows: Artwork(name: "PhotoEditorShadows").frame(width: 20, height: 20)
            case .vibrance:
                ZStack {
                    Circle().stroke(.white.opacity(0.38), lineWidth: 1.6).offset(x: -3.3, y: 3)
                    Circle().stroke(.white.opacity(0.55), lineWidth: 1.6).offset(x: 3.3, y: 3)
                    Circle().stroke(.white, lineWidth: 1.6).offset(y: -3)
                }.frame(width: 12, height: 12)
            default: Image(systemName: tool.icon).font(.system(size: 19, weight: .medium))
            }
        }.frame(width: 47, height: 47)
    }
}

struct DevelopRuler: View {
    let tool: DevelopControl
    let value: Int
    let baseline: Int
    let update: (Int) -> Void
    let finished: () -> Void
    let tracking: (DevelopControl?) -> Void
    @State private var dragBase: Int?
    @GestureState private var dragging = false
    @Environment(\.layoutDirection) private var direction
    private func finish() {
        guard dragBase != nil else { return }
        dragBase = nil
        finished()
        tracking(nil)
    }
    private var step: CGFloat { 9 / CGFloat(tool.unitsPerTick) }
    private func set(_ next: Int) {
        let clamped = min(tool.bounds.upperBound, max(tool.bounds.lowerBound, next))
        if clamped != value {
            if clamped.isMultiple(of: tool.unitsPerTick) || clamped == tool.neutral { tickFeedback() };
            update(clamped)
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            Text(tool.displayValue(value)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                .foregroundStyle(
                    Color(white: 0.5)
                ).frame(height: 20)
            Canvas { ctx, size in
                let mid = size.width / 2
                let y = size.height - 1
                let active = value > tool.neutral || (baseline != value && value == tool.neutral)
                for tick in stride(
                    from: tool.bounds.lowerBound, through: tool.bounds.upperBound, by: tool.unitsPerTick)
                {
                    let x = mid + CGFloat(tick - value) * step
                    guard x >= 0 && x <= size.width else { continue }
                    let height: CGFloat =
                        ((tick - tool.bounds.lowerBound) / tool.unitsPerTick).isMultiple(of: 5) ? 20 : 14
                    let span = min(tool.neutral, value)...max(tool.neutral, value)
                    let ink = Color.white.opacity(span.contains(tick) ? 0.9 : 0.37)
                    ctx.fill(
                        Path(
                            roundedRect: CGRect(x: x - 1, y: y - height, width: 2, height: height), cornerRadius: 1),
                        with: .color(ink))
                }
                let dot = mid + CGFloat(tool.neutral - value) * step
                if abs(dot - mid) > 3 && dot >= 0 && dot <= size.width {
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: dot - 1.75, y: 2, width: 3.5, height: 3.5)),
                        with: .color(.white.opacity(0.82)))
                }
                ctx.fill(
                    Path(roundedRect: CGRect(x: mid - 1, y: y - 28, width: 2, height: 28), cornerRadius: 1),
                    with: .color(active ? Brand.orange : .white))
            }.frame(height: 31).scaleEffect(x: direction == .rightToLeft ? -1 : 1, y: 1)
        }.padding(.vertical, 6).contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { v in
                        if dragBase == nil { dragBase = value; tracking(tool) }
                        let offset = direction == .rightToLeft ? -v.translation.width : v.translation.width
                        set((dragBase ?? value) - Int((offset / step).rounded()))
                    }.onEnded { _ in finish() }
            )
            .onChange(of: dragging) { active in if !active { finish() } }
            .onDisappear { finish() }
            .onTapGesture(count: 2) {
                // A rounded automatic value can already appear at the center.
                if tool == .temperature || tool == .tint {
                    update(tool.neutral)
                } else {
                    set(tool.neutral)
                }
                finished()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("editor.ruler").accessibilityLabel(tool.title).accessibilityValue(
                tool.displayValue(value)
            )
            .accessibilityAdjustableAction { d in
                set(value + (d == .increment ? 1 : -1)); finished()
            }
    }
}

struct ToolStrip: View {
    @Binding var recipe: Recipe
    let original: Recipe
    let tools: [DevelopControl]
    @Binding var selection: DevelopControl
    let saveStep: () -> Void
    let tracking: (DevelopControl?) -> Void
    var body: some View {
        let current = tools.contains(selection) && selection.available(for: recipe) ? selection : tools[0]
        VStack(spacing: 6) {
            CenterStrip(
                items: tools, active: current, spacing: 80,
                select: { selection = $0 }, selectable: { $0.available(for: recipe) }
            ) { item in
                VStack(spacing: 5) {
                    EditorDialIcon(
                        tool: item, value: item.position(recipe),
                        accented: item.position(recipe) > item.neutral
                            || (item == current && item.position(recipe) == item.neutral))
                    Text(item.title).font(.system(size: 12, weight: current == item ? .medium : .regular))
                        .lineLimit(1).minimumScaleFactor(0.76).foregroundStyle(
                            current == item ? Brand.orange : Color(white: 0.86))
                }.opacity(item.available(for: recipe) ? 1 : 0.18)
            }.frame(height: 68)
            if let grades = current.grades {
                GradeSelector(recipe: $recipe, grades: grades, saveStep: saveStep)
            } else {
                DevelopRuler(
                    tool: current, value: current.position(recipe), baseline: current.position(original),
                    update: { number in
                        var next = recipe
                        current.set(number, in: &next)
                        recipe = next
                    }, finished: saveStep, tracking: tracking
                )
                .padding(.horizontal, 40).id(current)
            }
        }
    }
}

private struct GradeSelector: View {
    @Binding var recipe: Recipe
    let grades: TextureGrades
    let saveStep: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            ForEach([0.0] + grades.levels, id: \.self) { value in
                let selected = grades.value(recipe) == value
                Button {
                    guard !selected else { return }
                    var copy = recipe
                    grades.set(value, in: &copy)
                    recipe = copy
                    tickFeedback()
                    saveStep()
                } label: {
                    Group {
                        if value == 0 {
                            Image(systemName: "xmark.circle.fill")
                        } else {
                            Text(grades.title(value)).monospacedDigit()
                        }
                    }.font(.system(size: 16, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color(white: 0.115), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(
                                selected ? Brand.orange : Color.white.opacity(0.13), lineWidth: selected ? 1.7 : 0.7
                            )
                        )
                        .foregroundStyle(selected ? Brand.orange : Color.white)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(grades.title(value))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("editor.grade." + grades.rawValue + "." + String(value))
            }
        }.padding(.horizontal, 14).frame(maxWidth: 400).frame(height: 63)
    }
}
