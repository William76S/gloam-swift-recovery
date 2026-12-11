import SwiftUI
import CoreImage
#if SWIFT_PACKAGE
    import GloamKit
#endif

enum Brand {
    static let orange = Color(red: 1, green: 0.55, blue: 0.14)
    static let panel = Color(white: 0.087)
    static let button = Color(white: 0.15)
    static let rule = Color.white.opacity(0.32)
}

func label(_ key: String, _ fallback: String) -> String { Resources.text(key, fallback) }

/// The asset bundle contains both product photographs and 4:3 film swatches.
struct Artwork: View {
    let name: String
    var mode: ContentMode = .fit
    private static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.totalCostLimit = 24 * 1024 * 1024
        return c
    }()
    private static func load(_ name: String) -> CGImage? {
        if let result = cache.object(forKey: name as NSString) { return result }
        guard let url = Resources.image(name),
            let provider = CGDataProvider(url: url as CFURL),
            let photo = CGImage(
                pngDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        cache.setObject(photo, forKey: name as NSString, cost: photo.bytesPerRow * photo.height)
        return photo
    }
    var body: some View {
        if let img = Self.load(name) {
            Image(decorative: img, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: mode)
        }
    }
}

struct ChoiceTick: View {
    var body: some View {
        ZStack {
            Circle().fill(.black).overlay(Circle().strokeBorder(.white, lineWidth: 1.6))
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
        }.frame(width: 20, height: 20).allowsHitTesting(false)
    }
}
struct DarkCircle: ViewModifier {
    var diameter: CGFloat
    var opacity: Double = 0.14
    func body(content: Content) -> some View {
        content.frame(width: diameter, height: diameter)
            .background(Color(white: opacity), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.085), lineWidth: 0.6))
            .contentShape(Circle())
    }
}
extension View {
    func circleButton(_ diameter: CGFloat = 44) -> some View { modifier(DarkCircle(diameter: diameter)) }
}
struct ProfileCard: View {
    let film: Film
    let selected: Bool
    let width: CGFloat
    var body: some View {
        VStack(spacing: 8) {
            Artwork(name: film.artwork, mode: .fill)
                .frame(width: width, height: width * 0.75).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottomTrailing) { if selected { ChoiceTick().offset(x: 3) } }
            HStack(spacing: 4) {
                if film.id == "U2.CP200" { Text("🧪").font(.system(size: 11)) }
                Text(film.name).lineLimit(1).minimumScaleFactor(0.67).font(.system(size: 12, weight: .medium))
            }.frame(width: width, height: 15)
        }.contentShape(Rectangle())
    }
}
enum FilmPage: Identifiable {
    case manage, samples, year, help
    var id: Int {
        switch self {
        case .manage: return 1;
        case .samples: return 2;
        case .year: return 3;
        case .help: return 4
        }
    }
}
struct CameraPicker: View {
    @ObservedObject var model: CameraStore
    @State private var page: FilmPage?
    private var camera: CameraStyle { model.recipe.camera }
    private var current: Film { model.recipe.film }
    @GestureState private var drag: CGFloat = 0
    @State private var resting: CGFloat?
    var body: some View {
        GeometryReader { g in
            if g.size.width > g.size.height {
                landscapeMenu(g.size)
            } else {
                let w = min(g.size.width, 620)
                let dock = min(120, max(94, w * 0.28))
                let bottom = g.safeAreaInsets.bottom + 12
                let gap: CGFloat = 8
                let beforeDock = dock + 48 + gap + bottom
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        ScrollViewReader { reader in
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(alignment: .leading, spacing: 0) {
                                    Color.clear.frame(height: 0).id("begin")
                                    heading(width: w)
                                    options(width: w)
                                    Color.clear.frame(height: beforeDock + 24)
                                }
                                .frame(width: w, alignment: .leading)
                            }
                            .onChange(of: camera.id) { _ in reader.scrollTo("begin", anchor: .top) }
                        }
                    }.mask(
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: 0),
                                .init(
                                    color: .white, location: max(0, 1 - (beforeDock + 22) / max(1, g.size.height))),
                                .init(
                                    color: .clear,
                                    location: max(0.001, 1 - (beforeDock - 10) / max(1, g.size.height))),
                                .init(color: .clear, location: 1),
                            ], startPoint: .top, endPoint: .bottom))
                    VStack(alignment: .trailing, spacing: gap) {
                        tray(width: w, height: dock)
                        Button {
                            model.selection = nil
                        } label: {
                            Image(systemName: "chevron.down").font(.system(size: 19, weight: .bold))
                                .modifier(DarkCircle(diameter: 48, opacity: 0.09))
                        }.padding(.trailing, 4).accessibilityIdentifier("menu.close").accessibilityLabel(
                            label("film-menu.back-to-camera", "Back to Camera"))
                    }.padding(.horizontal, 12).padding(.bottom, bottom)
                }.frame(width: w, height: g.size.height).frame(maxWidth: .infinity)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(Color.white).buttonStyle(.plain)
        #if os(iOS)
            .fullScreenCover(
                isPresented: Binding(get: { page?.id == FilmPage.samples.id }, set: { if !$0 { page = nil } })
            ) {
                SampleViewer(model: model).preferredColorScheme(.dark)
            }
            .sheet(
                item: Binding(get: { page?.id == FilmPage.samples.id ? nil : page }, set: { page = $0 }),
                content: pageContent)
        #else
            .sheet(item: $page, content: pageContent)
        #endif
    }

    private func landscapeMenu(_ size: CGSize) -> some View {
        let w = min(600, max(230, size.width - 144))
        return HStack(spacing: 14) {
            ScrollViewReader { reader in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: camera.id == "T3" ? 20 : 0).id("start")
                        heading(width: w)
                        options(width: w)
                    }.frame(width: w, alignment: .leading)
                }.onChange(of: camera.id) { _ in reader.scrollTo("start", anchor: .top) }
            }.frame(width: w)
            VStack(spacing: 8) {
                ScrollViewReader { reader in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 10) {
                            ForEach(model.available) { item in
                                Button {
                                    model.switchTo(item)
                                } label: {
                                    VStack(spacing: 3) {
                                        Artwork(name: item.artwork).frame(width: 60, height: 53)
                                        Text(item.name).font(.system(size: 12, weight: .semibold))
                                            .padding(.horizontal, 8).frame(height: 22)
                                            .background(
                                                camera.id == item.id ? Brand.orange : Color.clear, in: Capsule())
                                    }.frame(width: 94).contentShape(Rectangle())
                                }.id(item.id).accessibilityAddTraits(item.id == camera.id ? .isSelected : [])
                            }
                        }.padding(.vertical, 10)
                    }.frame(width: 98).background(Brand.panel, in: RoundedRectangle(cornerRadius: 22))
                        .onAppear { reader.scrollTo(camera.id, anchor: .center) }
                        .onChange(of: camera.id) { id in withAnimation { reader.scrollTo(id) } }
                }
                Button {
                    model.selection = nil
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 18, weight: .bold)).circleButton(46)
                }
                .accessibilityIdentifier("menu.close").accessibilityLabel(
                    label("film-menu.back-to-camera", "Back to Camera"))
            }.padding(.vertical, 6)
        }.frame(maxWidth: .infinity)
    }

    private func pageContent(_ next: FilmPage) -> some View {
        Group {
            switch next {
            case .manage: CameraManagement(model: model)
            case .samples: SampleViewer(model: model)
            case .help:
                VStack(spacing: 20) {
                    Text(label("film-menu.hdf.tips.title", "Soft Glow")).font(.title3.bold())
                    Artwork(name: "HDF_TIPS1").frame(maxHeight: 340)
                    Text(label("film-menu.hdf.tips.description", "")).font(.callout)
                    Button("OK") { page = nil }
                }.padding(24)
            case .year:
                NavigationStack {
                    List {
                        Button(label("film-menu.date-print.system-year", "Use System Year")) {
                            model.recipe.dateYear = nil; page = nil
                        }
                        ForEach((1970...Calendar.current.component(.year, from: Date())).reversed(), id: \.self) {
                            year in
                            Button {
                                model.recipe.dateYear = year; page = nil
                            } label: {
                                HStack {
                                    Text(String(year)); Spacer();
                                    if year == model.recipe.dateYear { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }.navigationTitle(label("film-menu.date-print.year-title", "Year"))
                }
            }
        }.preferredColorScheme(.dark).tint(Brand.orange)
    }

    private func heading(width: CGFloat) -> some View {
        let icon = min(100, width * 0.23)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 16) {
                Artwork(name: camera.artwork).frame(width: icon, height: icon)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 5) {
                        Text(camera.name).font(.system(size: 28, weight: .bold)).lineLimit(1).minimumScaleFactor(
                            0.58)
                        Spacer(minLength: 0)
                        if camera.id != "G1" {
                            Button {
                                page = .samples
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "photo.stack.fill").font(.system(size: 14))
                                    Text(label("film-menu.sample", "Samples")).lineLimit(1).minimumScaleFactor(0.75)
                                }.font(.system(size: 14, weight: .medium))
                                    .frame(width: width >= 414 ? 103 : 82, height: 30)
                                    .background(Brand.button, in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                        Button {
                            page = .manage
                        } label: {
                            Image(systemName: "line.3.horizontal").font(.system(size: 14, weight: .semibold)).frame(
                                width: 34, height: 30
                            )
                            .background(Brand.button, in: RoundedRectangle(cornerRadius: 10))
                        }.accessibilityIdentifier("menu.manage").accessibilityLabel(
                            label("film-management.title", "Cameras"))
                    }.padding(.trailing, 5)
                    HStack(spacing: 6) {
                        ForEach(camera.tags, id: \.self) { tag in
                            Text(tag).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.64)
                                .padding(.horizontal, 8).frame(height: 22).background(
                                    Brand.button, in: RoundedRectangle(cornerRadius: 9))
                        }
                    }
                }
            }
            Text(camera.summary).font(.system(size: 14)).foregroundStyle(Color(white: 0.86)).fixedSize(
                horizontal: false, vertical: true)
        }.padding(.horizontal, 20).padding(.top, camera.id == "T3" ? -18 : 20).padding(.bottom, 16)
    }

    private func section<Content: View>(
        _ key: String, fallback: String = "", icon: String? = nil, action: @escaping () -> Void = {},
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Brand.rule).frame(height: 0.35)
            HStack(spacing: 6) {
                Text(label(key, fallback)).font(.system(size: 16, weight: .bold))
                if let icon {
                    Button(action: action) { Image(systemName: icon).font(.system(size: 16, weight: .semibold)) }
                }
            }.padding(.top, 12).padding(.bottom, 13).padding(.horizontal, 20)
            content().padding(.bottom, 16)
        }
    }

    @ViewBuilder private func options(width: CGFloat) -> some View {
        let filmWidth = min(88, floor((width - 40 - 36) / 4))
        let buttonWidth = min(66, floor((width - 40 - 48) / 5))
        let filmMode = ["T3", "U2", "GHALF"].contains(camera.id)
        if !camera.menuFilms.isEmpty {
            section(filmMode ? "film-menu.film-profile" : "film-menu.color-profile") {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.fixed(filmWidth), spacing: 12), count: 4),
                        alignment: .leading, spacing: 16
                    ) {
                        ForEach(camera.menuFilms) { item in
                            Button {
                                model.choose(item)
                            } label: {
                                ProfileCard(film: item, selected: current.id == item.id, width: filmWidth)
                            }.accessibilityLabel(item.name).accessibilityIdentifier("film." + item.id)
                                .accessibilityAddTraits(item == current ? .isSelected : [])
                        }
                    }
                    if !current.summary.isEmpty { secondary(current.summary) }
                }.padding(.horizontal, 20)
            }
        }
        if !camera.frames.isEmpty {
            section("film-menu.border") {
                choiceRow {
                    off(width: buttonWidth, selected: !model.recipe.border) {
                        model.recipe.border = false; model.recipe.borderID = nil
                    }
                    ForEach(camera.frames, id: \.self) { id in
                        tile(
                            buttonWidth,
                            selected: model.recipe.border && (model.recipe.borderID ?? camera.frames.first) == id
                        ) {
                            Artwork(name: id, mode: .fill)
                        } action: {
                            model.recipe.borderID = id; model.recipe.border = true
                        }
                        .accessibilityLabel(id)
                    }
                }
            }
        }
        if !camera.imprints.isEmpty {
            section("film-menu.date-print", icon: "gearshape.fill", action: { page = .year }) {
                choiceRow {
                    off(width: buttonWidth, selected: !model.recipe.dateStamp) {
                        model.recipe.dateStamp = false; model.recipe.dateID = nil
                    }
                    ForEach(camera.imprints, id: \.self) { code in
                        tile(
                            filmWidth, buttonWidth,
                            selected: model.recipe.dateStamp && (model.recipe.dateID ?? "A") == code
                        ) {
                            Artwork(name: camera.id + "_DatePrint_" + code, mode: .fill)
                        } action: {
                            model.recipe.dateStamp = true; model.recipe.dateID = code
                        }
                        .accessibilityLabel("Date " + code)
                    }
                }
            }
        }
        switch camera.id {
        case "CCD2008":
            section("film-menu.ccd-noise") {
                choiceRow {
                    off(width: buttonWidth, selected: model.recipe.useCCDNoise != true) {
                        model.recipe.useCCDNoise = false
                    }
                    tile(buttonWidth, selected: model.recipe.useCCDNoise == true) {
                        Image(systemName: "scribble").font(.system(size: 21))
                    } action: {
                        model.recipe.useCCDNoise = true
                    }
                }
            }
        case "CCD12", "FX":
            section("film-menu.halation") { grades([0.125, 0.25, 0.5, 1], buttonWidth, \Recipe.halation) }
        case "GRD":
            section("HDF", fallback: "Soft Glow", icon: "questionmark.circle", action: { page = .help }) {
                grades([0.25, 0.5, 1, 2], buttonWidth, \Recipe.diffusion)
            }
        case "HF20":
            section("hf20.quality-style.title") {
                VStack(alignment: .leading, spacing: 10) {
                    choiceRow {
                        ForEach([false, true], id: \.self) { retro in
                            tile(buttonWidth, selected: (model.recipe.retroVideo ?? false) == retro) {
                                Artwork(
                                    name: retro ? "HF20_Cam_Img_Quality_HD" : "HF20_Cam_Img_Quality_4K", mode: .fill
                                )
                            } action: {
                                model.recipe.retroVideo = retro
                            }
                            .accessibilityLabel(retro ? "HD" : "4K")
                        }
                    }
                    secondary(
                        label(
                            model.recipe.retroVideo == true
                                ? "hf20.quality-style.retro.summary" : "hf20.quality-style.modern.summary", "")
                    ).padding(.horizontal, 20)
                }
            }
        default: EmptyView()
        }
        if ["T3", "M72", "G1", "U2", "GHALF"].contains(camera.id) {
            filmEffects(buttonWidth)
        }
        if !camera.aspectOptions.isEmpty {
            section("film-menu.aspect-ratio") {
                choiceRow {
                    ForEach(camera.aspectOptions, id: \.self) { item in
                        tile(
                            buttonWidth,
                            selected: (model.recipe.crop == .full ? Crop.sensor : model.recipe.crop) == item
                        ) {
                            Text(item.rawValue).font(.system(size: 18, weight: .medium))
                        } action: {
                            model.recipe.crop = item
                        }
                    }
                }
            }
        }
        if ["GRD", "FX"].contains(camera.id) {
            section("film-menu.color-offset") { ShiftControl(recipe: $model.recipe).padding(.horizontal, 20) }
        }
    }

    @ViewBuilder private func filmEffects(_ width: CGFloat) -> some View {
        section("film-menu.black-mist") {
            choiceRow {
                off(width: width, selected: model.recipe.mist == 0) { model.recipe.mist = 0 }
                ForEach([32, 16, 8, 4, 2, 1], id: \.self) { denominator in
                    let amount = 1 / Double(denominator)
                    tile(width, selected: model.recipe.mist == amount) {
                        Text(denominator == 1 ? "1" : "1/\(denominator)").font(.system(size: 18, weight: .medium))
                    } action: {
                        model.recipe.mist = amount
                    }
                }
            }
        }
        section("film-menu.light-leak") {
            choiceRow {
                off(width: width, selected: (model.recipe.leakProbability ?? 0) == 0) {
                    model.recipe.leakProbability = 0
                }
                ForEach([1, 2, 3], id: \.self) { index in
                    let key = ["low", "medium", "high"][index - 1]
                    let value = [0.15, 0.5, 1.0][index - 1]
                    tile(width, selected: model.recipe.leakProbability == value) {
                        Text(label("film-menu.option." + key, key.capitalized)).font(.footnote.bold()).lineLimit(1)
                            .minimumScaleFactor(0.6)
                    } action: {
                        model.recipe.leakProbability = value
                    }
                }
            }
        }
        section("film-menu.dust") {
            choiceRow {
                off(width: width, selected: (model.recipe.dust ?? 0) == 0) { model.recipe.dust = 0 }
                tile(width, selected: (model.recipe.dust ?? 0) > 0) {
                    Image(systemName: "sparkles").font(.title2)
                } action: {
                    model.recipe.dust = 0.6
                }
            }
        }
    }
    private func grades(_ values: [Double], _ width: CGFloat, _ key: WritableKeyPath<Recipe, Double?>) -> some View
    {
        choiceRow {
            off(width: width, selected: (model.recipe[keyPath: key] ?? 0) == 0) { model.recipe[keyPath: key] = 0 }
            ForEach(values, id: \.self) { level in
                tile(width, selected: model.recipe[keyPath: key] == level) {
                    Text(level < 1 ? "1/" + String(Int(1 / level)) : String(Int(level))).font(
                        .system(size: 20, weight: .medium))
                } action: {
                    model.recipe[keyPath: key] = level
                }
            }
        }
    }
    private func choiceRow<C: View>(@ViewBuilder content: () -> C) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12, content: content).padding(.horizontal, 20)
        }
    }
    private func tile<C: View>(
        _ w: CGFloat, _ h: CGFloat? = nil, selected: Bool, @ViewBuilder face: () -> C, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            face().frame(width: w, height: h ?? w).background(Color(white: 0.06))
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.46), lineWidth: 1.45))
                .overlay(alignment: .bottomTrailing) { if selected { ChoiceTick().offset(x: 3) } }
        }
    }
    private func off(width: CGFloat, selected: Bool, action: @escaping () -> Void) -> some View {
        tile(width, selected: selected) {
            Image(systemName: "xmark.circle.fill").font(.system(size: 22)).foregroundStyle(Color(white: 0.9))
        } action: {
            action()
        }
        .accessibilityLabel(label("film-menu.option.disabled", "Off"))
    }
    private func secondary(_ message: String) -> some View {
        Text(message).font(.system(size: 12)).foregroundStyle(Color(white: 0.63)).fixedSize(
            horizontal: false, vertical: true)
    }
    private func tray(width: CGFloat, height: CGFloat) -> some View {
        let pitch = min(91, width * 0.213)
        let visibleWidth = width - 24
        let cameras = model.available
        let count = CGFloat(cameras.count)
        let index = CGFloat(cameras.firstIndex(where: { $0.id == camera.id }) ?? 0)
        let track = pitch * count + 12
        let maximum = max(0, track - visibleWidth)
        let ideal = min(maximum, max(0, 6 + (index + 0.5) * pitch - visibleWidth * 0.5))
        let scroll = min(maximum, max(0, (resting ?? ideal) - drag))
        return GeometryReader { bounds in
            HStack(spacing: 0) {
                ForEach(cameras) { cam in
                    Button {
                        withAnimation(.easeOut(duration: 0.22)) {
                            resting = nil; model.switchTo(cam)
                        }
                    } label: {
                        VStack(spacing: 4) {
                            Artwork(name: cam.artwork).frame(width: pitch * 0.77, height: pitch * 0.77)
                            Text(cam.name).font(.system(size: 14, weight: .bold)).lineLimit(1).minimumScaleFactor(
                                0.66
                            )
                            .padding(.horizontal, 10).frame(height: 25)
                            .background(cam.id == camera.id ? Brand.orange : Color.clear, in: Capsule())
                        }.frame(width: pitch, height: height).contentShape(Rectangle())
                    }.accessibilityIdentifier("model." + cam.id).accessibilityAddTraits(
                        cam.id == camera.id ? .isSelected : [])
                }
            }.padding(.horizontal, 6).fixedSize().offset(
                x: track < bounds.size.width ? (bounds.size.width - track) / 2 : -scroll)
        }.contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 8).updating($drag) { value, position, _ in
                    position = value.translation.width
                }.onEnded { value in
                    let projected = (resting ?? ideal) - value.predictedEndTranslation.width
                    withAnimation(.easeOut(duration: 0.24)) { resting = min(maximum, max(0, projected)) }
                }
            ).onChange(of: model.options.hiddenCameras) { _ in resting = nil }
            .frame(height: height).background(Brand.panel).clipShape(RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.08), lineWidth: 0.7))
    }
}

struct ShiftControl: View {
    @Binding var recipe: Recipe
    var body: some View {
        HStack(spacing: 26) {
            Canvas { context, size in
                let pitch = (size.width - 20) / 12
                for y in -6...6 {
                    for x in -6...6 {
                        let center = CGPoint(x: 10 + CGFloat(x + 6) * pitch, y: 10 + CGFloat(y + 6) * pitch)
                        let rect = CGRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4)
                        let color = Color(
                            red: 0.58 + Double(x) * 0.06, green: 0.56 - Double(y + x) * 0.025,
                            blue: 0.59 + Double(y) * 0.06)
                        context.fill(Path(ellipseIn: rect), with: .color(color))
                        if x == (recipe.redShift ?? 0) && y == (recipe.blueShift ?? 0) {
                            context.stroke(
                                Path(roundedRect: rect.insetBy(dx: -3, dy: -3), cornerRadius: 2),
                                with: .color(.white), lineWidth: 1.5)
                        }
                    }
                }
            }
            .frame(width: 140, height: 140).background(Color(white: 0.07), in: RoundedRectangle(cornerRadius: 10))
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { pos in
                    recipe.redShift = max(-6, min(6, Int(((pos.location.x - 70) / 10).rounded())))
                    recipe.blueShift = max(-6, min(6, Int(((pos.location.y - 70) / 10).rounded())))
                })
            Button("B:\(recipe.blueShift ?? 0)  R:\(recipe.redShift ?? 0)") {
                recipe.blueShift = 0; recipe.redShift = 0
            }
            .font(.system(size: 14, weight: .medium)).monospacedDigit()
        }
    }
}

struct CameraManagement: View {
    @ObservedObject var model: CameraStore
    @Environment(\.dismiss) private var dismiss
    @State private var showNotice = false
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 12)], spacing: 12) {
                    ForEach(CameraStyle.menuOrder) { camera in
                        let visible = !model.options.hiddenCameras.contains(camera.id)
                        Button {
                            toggle(camera, visible: visible)
                        } label: {
                            VStack(spacing: 5) {
                                Artwork(name: camera.artwork).frame(height: 87)
                                Text(camera.name).lineLimit(1).font(.system(size: 16, weight: .semibold))
                            }
                            .padding(.vertical, 15).frame(maxWidth: .infinity)
                            .opacity(visible ? 1 : 0.34)
                            .background(Brand.panel, in: RoundedRectangle(cornerRadius: 20))
                            .overlay(alignment: .topTrailing) {
                                Image(systemName: visible ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(visible ? Brand.orange : Color(white: 0.35))
                                    .padding(12)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(camera.name)
                            .accessibilityValue(
                                label(
                                    visible ? "film-management.visible" : "film-management.hidden",
                                    visible ? "Visible" : "Hidden")
                            )
                            .accessibilityHint(label("film-management.toggle-hint", "Show or hide this camera"))
                    }
                }.padding(.horizontal, 18).padding(.vertical, 12)
            }.background(Color.black)
                .navigationTitle(label("film-management.title", "Manage Cameras"))
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel(label("film-management.back", "Back to Camera Menu"))
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(
                            String(
                                format: label("film-management.visible-count %lld", "Visible: %lld"),
                                Int64(model.available.count))
                        ) { dismiss() }
                    }
                }
                .alert(
                    label("film-management.keep-one", "Keep at least one camera visible"), isPresented: $showNotice
                ) {
                    Button(label("film-management.understood", "OK")) {}
                }
        }.foregroundStyle(.white).tint(Brand.orange).preferredColorScheme(.dark)
    }
    private func toggle(_ camera: CameraStyle, visible: Bool) {
        if visible {
            guard model.available.count > 1 else { showNotice = true; return }
            if model.recipe.camera.id == camera.id, let next = model.available.first(where: { $0.id != camera.id })
            {
                model.switchTo(next)
            }
            model.options.hiddenCameras.insert(camera.id)
        } else {
            model.options.hiddenCameras.remove(camera.id)
        }
    }
}
