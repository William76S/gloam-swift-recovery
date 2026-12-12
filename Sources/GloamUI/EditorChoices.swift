import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct EditorChoices: View {
    @Binding var recipe: Recipe
    let tab: EditorTab
    @Binding var tone: DevelopControl
    @Binding var texture: DevelopControl
    @Binding var showDate: Bool
    let baseline: Recipe
    let cameras: [CameraStyle]
    let selectCamera: (CameraStyle) -> Void
    let commit: () -> Void
    let tracking: (DevelopControl?) -> Void
    private var camera: CameraStyle { recipe.camera }
    private var showingDates: Bool { camera.frames.isEmpty || (showDate && !camera.imprints.isEmpty) }
    var body: some View {
        switch tab {
        case .camera: bodyPicker.offset(y: 10)
        case .filter: profilePicker.offset(y: 13)
        case .adjust:
            ToolStrip(
                recipe: $recipe, original: baseline, tools: DevelopControl.tone, selection: $tone, saveStep: commit,
                tracking: tracking
            ).offset(y: -3)
        case .texture:
            ToolStrip(
                recipe: $recipe, original: baseline, tools: DevelopControl.textures(camera), selection: $texture,
                saveStep: commit, tracking: tracking
            ).offset(y: -3)
        case .other: finishing.offset(y: 24)
        }
    }
    private var bodyPicker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(cameras) { item in
                        let active = item.id == camera.id
                        Button {
                            selectCamera(item)
                        } label: {
                            VStack(spacing: 10) {
                                Artwork(name: item.artwork).frame(width: 72, height: 70, alignment: .bottom)
                                Text(item.name).font(.system(size: 14, weight: .bold))
                                    .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 10)
                                    .frame(height: 24).background(active ? Brand.orange : .clear, in: Capsule())
                            }.frame(width: 86).contentShape(Rectangle())
                        }.accessibilityIdentifier("editor.camera." + item.id).accessibilityAddTraits(
                            active ? .isSelected : []
                        ).id(item.id)
                    }
                }.padding(.horizontal, 8)
            }.frame(height: 108)
                .onAppear { proxy.scrollTo(camera.id) }
                .onChange(of: camera.id) { code in withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(code) }
                }
        }
    }
    private var profilePicker: some View {
        VStack(alignment: .leading, spacing: 11) {
            let color = ["FX", "GRD", "CCD12", "HF20"].contains(camera.id)
            Text(
                color
                    ? label("editor.parameter.color-profile", "Color Profile")
                    : label("editor.parameter.film-profile", "Film Profile")
            )
            .font(.system(size: 16, weight: .bold)).padding(.horizontal, 20)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(camera.menuFilms) { film in
                            let active = film.id == recipe.filmID
                            Button {
                                guard !active || recipe.strength == 0 else { return }
                                recipe.selectFilm(film)
                                if recipe.strength == 0 { recipe.strength = 1 }
                                commit()
                            } label: {
                                ProfileCard(film: film, selected: active, width: 88)
                            }.accessibilityIdentifier("editor.profile." + film.id).accessibilityAddTraits(
                                active ? .isSelected : []
                            ).id(film.id)
                        }
                    }.padding(.horizontal, 20)
                }.frame(height: 90).onAppear { proxy.scrollTo(recipe.filmID) }
                    .onChange(of: recipe.filmID) { id in withAnimation { proxy.scrollTo(id) } }
            }
        }
    }
    private var finishing: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 18) {
                if !camera.frames.isEmpty {
                    Button(label("editor.parameter.border", "Border")) { showDate = false }.opacity(
                        showingDates ? 0.5 : 1)
                }
                if !camera.imprints.isEmpty {
                    Button(label("film-menu.date-print", "Date Print")) { showDate = true }.opacity(
                        showingDates ? 1 : 0.5)
                    if showingDates {
                        Menu {
                            Button(label("film-menu.date-print.system-year", "Use System Year")) {
                                recipe.dateYear = nil; commit()
                            }
                            ForEach((1970...Calendar.current.component(.year, from: Date())).reversed(), id: \.self)
                            { year in
                                Button(String(year)) {
                                    recipe.dateYear = year; commit()
                                }
                            }
                        } label: {
                            Image(systemName: "gearshape.fill")
                        }
                    }
                }
            }.font(.system(size: 16, weight: .bold)).padding(.horizontal, 20)
            ScrollViewReader { proxy in
                let chosen =
                    showingDates
                    ? (recipe.dateStamp ? recipe.dateID ?? "A" : "")
                    : (recipe.border ? recipe.borderID ?? camera.frames.first ?? "" : "")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach([""] + (showingDates ? camera.imprints : camera.frames), id: \.self) { item in
                            tile(item, selected: item == chosen).id(item)
                        }
                    }.padding(.horizontal, 20)
                }.frame(height: 68).onAppear { proxy.scrollTo(chosen) }
                    .onChange(of: chosen) { id in withAnimation { proxy.scrollTo(id) } }
            }.id(showingDates)
        }
    }
    private func tile(_ item: String, selected: Bool) -> some View {
        Button {
            if showingDates {
                recipe.dateStamp = !item.isEmpty
                recipe.dateID = item.isEmpty ? nil : item
            } else {
                recipe.border = !item.isEmpty
                recipe.borderID = item.isEmpty ? nil : item
            }
            commit()
        } label: {
            Color(white: item.isEmpty ? 0.06 : 0.19).frame(width: showingDates ? 88 : 66, height: 66)
                .overlay {
                    if item.isEmpty {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 22)).opacity(0.9)
                    } else {
                        Artwork(name: showingDates ? camera.id + "_DatePrint_" + item : item, mode: .fill)
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(
                        .white.opacity(0.48), lineWidth: 1.4)
                )
                .overlay(alignment: .bottomTrailing) { if selected { ChoiceTick().offset(x: 3) } }
        }.accessibilityLabel(item.isEmpty ? label("camera.state.disabled", "Off") : item).accessibilityAddTraits(
            selected ? .isSelected : [])
    }
}
