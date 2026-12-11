import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

private extension RecipeTransfer.Field {
    var title: String {
        switch self {
        case .profile: return label("editor.parameter.color-profile", "Color Profile")
        case .border: return label("editor.parameter.border", "Border")
        case .strength: return DevelopControl.intensity.title
        default: return DevelopControl(rawValue: rawValue)?.title ?? rawValue
        }
    }
}

struct CopySettingsView: View {
    @ObservedObject var model: CameraStore
    let recipe: Recipe
    @State private var checked = Set(RecipeTransfer.Field.allCases)
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Button(
                    label(
                        checked.count == RecipeTransfer.Field.allCases.count
                            ? "album.action.deselect-all" : "album.action.select-all", "Select All")
                ) {
                    checked =
                        checked.count == RecipeTransfer.Field.allCases.count
                        ? [] : Set(RecipeTransfer.Field.allCases)
                }
                ForEach(RecipeTransfer.Group.allCases) { group in
                    Section {
                        ForEach(group.fields) { field in
                            Button {
                                if !checked.insert(field).inserted { checked.remove(field) }
                            } label: {
                                HStack {
                                    Text(field.title).foregroundStyle(.white)
                                    Spacer()
                                    Image(systemName: checked.contains(field) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(checked.contains(field) ? Brand.orange : .secondary)
                                }.contentShape(Rectangle())
                            }.accessibilityAddTraits(checked.contains(field) ? .isSelected : [])
                        }
                    } header: {
                        Text(label("editor.section." + group.rawValue, group.rawValue.capitalized))
                    }
                }
            }.navigationTitle(label("album.copy-parameters.title", "Copy Settings"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(localized("取消", "Cancel")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(localized("复制", "Copy")) {
                            model.copiedSettings = RecipeTransfer(recipe, selecting: checked)
                            dismiss()
                            model.show(localized("已复制设置", "Settings Copied"))
                        }.disabled(checked.isEmpty)
                    }
                }
        }.tint(Brand.orange).preferredColorScheme(.dark)
    }
}
