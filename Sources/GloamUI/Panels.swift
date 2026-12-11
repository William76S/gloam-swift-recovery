import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct CameraBadge: View {
    let camera: CameraStyle
    var body: some View {
        Group {
            if let icon = Resources.image(camera.artwork) {
                DiskImage(url: icon, fill: false)
            } else {
                ZStack {
                    Color.graphite
                    RoundedRectangle(cornerRadius: 7).stroke(.white.opacity(0.45), lineWidth: 1.5).frame(
                        width: 60, height: 40)
                    Circle().stroke(.white.opacity(0.65), lineWidth: 2).frame(width: 28)
                    Circle().fill(Color.amber).frame(width: 5).offset(x: 22, y: -12)
                }
            }
        }.clipShape(RoundedRectangle(cornerRadius: 12)).frame(width: 78, height: 66)
    }
}

struct CameraPicker: View {
    @ObservedObject var model: CameraStore
    @Environment(\.dismiss) private var dismiss
    @State private var managing = false
    var body: some View {
        NavigationStack {
            List {
                ForEach(managing ? Catalog.cameras : model.available) { camera in
                    let current = camera.id == model.recipe.camera.id
                    Button {
                        if managing {
                            if current { return }
                            if model.options.hiddenCameras.contains(camera.id) {
                                model.options.hiddenCameras.remove(camera.id)
                            } else {
                                model.options.hiddenCameras.insert(camera.id)
                            }
                        } else {
                            model.switchTo(camera)
                        }
                    } label: {
                        HStack(spacing: 14) {
                            CameraBadge(camera: camera)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(camera.name).font(.headline)
                                Text(camera.summary).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                                Text(camera.films.map(\.name).joined(separator: "  ·  ")).font(.caption2)
                                    .foregroundStyle(Color.amber)
                            }
                            Spacer(minLength: 4)
                            if managing {
                                Image(
                                    systemName: model.options.hiddenCameras.contains(camera.id)
                                        ? "eye.slash" : "eye"
                                ).opacity(current ? 0.3 : 1)
                            } else if current {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.amber)
                            }
                        }.padding(.vertical, 8).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.navigationTitle(managing ? "管理相机" : "相机模拟")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(managing ? "完成管理" : "管理") { managing.toggle() }
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
        }
    }
}

struct PreferencesView: View {
    @ObservedObject var model: CameraStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("拍摄") {
                    Toggle("显示九宫格", isOn: $model.options.grid)
                    Toggle("镜像前置摄像头", isOn: $model.options.mirror)
                    Toggle("优先照片画质", isOn: $model.options.highQuality)
                    Toggle("同时保留 RAW 底片", isOn: $model.options.saveRaw)
                        .disabled(!model.canRAW || model.collage || model.movie)
                    if !model.canRAW || model.collage || model.movie {
                        Text("当前镜头或拍摄模式暂不支持 RAW。").font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("视频录音", isOn: $model.options.sound)
                }
                Section("照片与存储") {
                    Toggle("保留底片以便重新调色", isOn: $model.options.keepOriginal)
                    Toggle("自动导出到系统相册", isOn: $model.options.exportToPhotos)
                    Toggle("新照片在前", isOn: $model.options.newestFirst)
                    Text("关闭底片保留后，编辑只能从成片继续。删除本地照片不会移除已经导出的副本。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("关于") {
                    LabeledContent(
                        "Gloam",
                        value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                            ?? "1.5.1")
                    LabeledContent("相机", value: "\(Catalog.cameras.count)")
                    LabeledContent("色彩预设", value: "\(Catalog.films.count)")
                }
            }.formStyle(.grouped).navigationTitle("设置")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct Adjustments: View {
    @Binding var recipe: Recipe
    var showsFrame = true
    var finished: () -> Void = {}
    private func slider(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(name).font(.subheadline)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue)).monospacedDigit().font(.caption).foregroundStyle(
                    .secondary)
            }
            Slider(value: value, in: range, onEditingChanged: { if !$0 { finished() } })
        }.padding(.vertical, 3)
    }
    var body: some View {
        Group {
            slider("滤镜强度", $recipe.strength, 0...1)
            slider("曝光", $recipe.ev, -2...2)
            slider("色温", $recipe.temperature, -1...1)
            slider("色调", $recipe.tint, -1...1)
            slider("饱和度", $recipe.saturation, 0...2)
            slider("对比度", $recipe.contrast, 0.55...1.6)
            slider("高光", $recipe.highlights, -0.9...0.9)
            slider("暗部", $recipe.shadows, -0.6...0.9)
            slider("颗粒", $recipe.grain, 0...2)
        }
        Group {
            slider("暗角", $recipe.vignette, 0...1)
            slider("锐度", $recipe.sharpness, 0...1.5)
            slider("柔光", $recipe.mist, 0...1)
            Toggle("相纸边框", isOn: $recipe.border).onChange(of: recipe.border) { _ in finished() }
            if showsFrame {
                Toggle("日期戳", isOn: $recipe.dateStamp).onChange(of: recipe.dateStamp) { _ in finished() }
                Picker("画面比例", selection: $recipe.crop) {
                    ForEach(Crop.allCases, id: \.self) { c in Text(c.rawValue).tag(c) }
                }.onChange(of: recipe.crop) { _ in finished() }
            }
        }
    }
}

struct QuickAdjustView: View {
    @ObservedObject var model: CameraStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let frame = model.preview {
                    Image(decorative: frame, scale: 1).resizable().scaledToFit().frame(maxHeight: 210).padding(6)
                }
                Form {
                    if !model.recipe.film.summary.isEmpty {
                        Text(model.recipe.film.summary).foregroundStyle(.secondary)
                    }
                    Adjustments(recipe: $model.recipe, showsFrame: !model.movie)
                }.formStyle(.grouped)
            }.navigationTitle(model.recipe.film.name)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("重置") { model.recipe = Recipe(film: model.recipe.film) }
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
        }
    }
}
