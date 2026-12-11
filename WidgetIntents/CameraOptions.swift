import Foundation
import Intents
enum CameraOptions {
    static let all = ["T3", "CCD2008", "M72", "G1", "U2", "GHALF", "GRD", "FX", "CCD12", "HF20"]
    static func display(_ id: String) -> String { id == "GHALF" ? "G-HALF" : id }
    static func valid(_ ids: [String]) -> [String] {
        let result = ids.filter { all.contains($0) }
        return result.isEmpty ? Array(all.prefix(4)) : result
    }
    #if os(iOS)
        static func choice(_ id: String) -> GloamWidgetCamera {
            let option = GloamWidgetCamera(identifier: id, display: display(id))
            if let url = Bundle.main.url(forResource: id + "_Cam_Icon", withExtension: "png"),
                let data = try? Data(contentsOf: url)
            {
                option.displayImage = INImage(imageData: data)
            }
            return option
        }
    #endif
}

#if os(iOS)
    import AppIntents

    @available(iOS 17.0, *)
    struct QuickCameraEntity: AppEntity {
        static let defaultQuery = QuickCameraEntityQuery()
        static var typeDisplayRepresentation: TypeDisplayRepresentation = "widget.quick-camera.configuration.camera"
        let id: String
        var displayRepresentation: DisplayRepresentation {
            let title = CameraOptions.display(id)
            if let url = Bundle.main.url(forResource: id + "_Cam_Icon", withExtension: "png"),
                let data = try? Data(contentsOf: url)
            {
                return DisplayRepresentation(title: "\(title)", image: .init(data: data))
            }
            return DisplayRepresentation(title: "\(title)")
        }
    }
    @available(iOS 17.0, *)
    struct QuickCameraEntityQuery: EntityQuery {
        func entities(for identifiers: [String]) async throws -> [QuickCameraEntity] {
            identifiers.filter { CameraOptions.all.contains($0) }.map(QuickCameraEntity.init)
        }
        func suggestedEntities() async throws -> [QuickCameraEntity] {
            CameraOptions.all.map(QuickCameraEntity.init)
        }
        func defaultResult() async -> QuickCameraEntity? { QuickCameraEntity(id: "T3") }
    }
#endif
