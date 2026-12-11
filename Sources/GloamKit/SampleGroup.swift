import Foundation

/// External catalog links contain names and tags, not pixels. Only present
/// samples backed by local files. The preview renderer handles missing packs.
public struct SampleGroup: Decodable, Sendable {
    public let names: [String]
    public let tag: String?
    public static let index: [String: SampleGroup] = {
        let url = Resources.root.appendingPathComponent("Samples.json")
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: SampleGroup].self, from: data)) ?? [:]
    }()
    public var local: [URL] { names.compactMap(Resources.image) }
}

extension Film {
    public var sampleDescription: String {
        let code =
            ["GRD.MONO": "nomo", "CCD2008.R51": "std"][id] ?? id.split(separator: ".").last.map {
                String($0).lowercased()
            } ?? ""
        let suffix = Catalog.camera(for: self).descriptionKey + "-" + code
        return Resources.text("sample-description." + suffix, summary)
    }
}
