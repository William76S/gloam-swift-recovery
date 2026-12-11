#if os(iOS)
    import AppIntents
    @available(iOS 18.0, *)
    struct GloamCameraCaptureIntent: CameraCaptureIntent {
        static let title: LocalizedStringResource = "打开 Gloam 相机"
        static let description = IntentDescription("快速进入 Gloam 相机拍摄预览")
        func perform() async throws -> some IntentResult {
            NotificationCenter.default.post(name: Notification.Name("Gloam.OpenLastCamera"), object: nil)
            return .result()
        }
    }
#endif
