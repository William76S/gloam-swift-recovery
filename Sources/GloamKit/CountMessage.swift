import Foundation

/// Use the locale's grammatical rules even when the count label is used
/// outside a SwiftUI Text, such as in storage summaries and action titles.
public enum CountMessage: String, CaseIterable, Sendable {
    case selected = "album.selected-count"
    case delete = "album.delete.confirmation-title"
    case paste = "album.paste.confirmation-title"
    case otherCamera = "album.paste.camera-source-mismatch"
    case otherVersion = "album.paste.pipeline-mismatch"
    case photos = "storage.photo-count"
    case raw = "storage.raw-count"
    public func string(_ count: Int, bundle: Bundle = .main) -> String {
        let template = bundle.localizedString(forKey: rawValue, value: nil, table: "Localizable")
        if template != rawValue { return String.localizedStringWithFormat(template, Int64(count)) }
        let plural = count == 1 ? "photo" : "photos"
        switch self {
        case .selected: return "\(count) selected"
        case .photos: return "\(count) \(plural)"
        case .raw: return count == 1 ? "1 RAW file" : "\(count) RAW files"
        case .delete: return "Delete \(count) " + (count == 1 ? "Photo" : "Photos")
        case .paste: return "Paste Settings into \(count) " + (count == 1 ? "Photo" : "Photos")
        case .otherCamera: return "Skipped \(count) \(plural) from a different camera."
        case .otherVersion: return "Skipped \(count) \(plural) from a different processing version."
        }
    }
}
