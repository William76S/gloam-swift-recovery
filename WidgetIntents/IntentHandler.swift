import Intents
final class IntentHandler: INExtension, SingleQuickCameraConfigurationIntentHandling,
    QuickCameraConfigurationIntentHandling
{
    override func handler(for intent: INIntent) -> Any { self }
    func provideCameraOptionsCollection(
        for intent: SingleQuickCameraConfigurationIntent,
        with completion: @escaping (INObjectCollection<GloamWidgetCamera>?, Error?) -> Void
    ) {
        completion(INObjectCollection(items: CameraOptions.all.map(CameraOptions.choice)), nil)
    }
    func provideCamerasOptionsCollection(
        for intent: QuickCameraConfigurationIntent,
        with completion: @escaping (INObjectCollection<GloamWidgetCamera>?, Error?) -> Void
    ) {
        completion(INObjectCollection(items: CameraOptions.all.map(CameraOptions.choice)), nil)
    }
    func defaultCamera(for intent: SingleQuickCameraConfigurationIntent) -> GloamWidgetCamera? {
        CameraOptions.choice("T3")
    }
    func defaultCameras(for intent: QuickCameraConfigurationIntent) -> [GloamWidgetCamera]? {
        CameraOptions.all.prefix(4).map(CameraOptions.choice)
    }
}
