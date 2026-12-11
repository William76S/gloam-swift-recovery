import Foundation
import GloamKit
import CoreImage

do {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.isEmpty {
        print(Catalog.films.map(\.id).joined(separator: "\n"))
    } else {
        guard args.count == 3, let film = Catalog.films.first(where: { $0.id == args[0] }) else {
            throw NSError(domain: "GloamStudio", code: 2, userInfo:[NSLocalizedDescriptionKey:"GloamStudio T3.5207E input.jpg output.jpg"])
        }
        let renderer = FilmRenderer.shared
        let input = try renderer.decode(Data(contentsOf: URL(fileURLWithPath: args[1])))
        let output = try renderer.process(input, recipe: Recipe(film:film))
        let data = try renderer.jpeg(output)
        try data.write(to: URL(fileURLWithPath: args[2]), options:.withoutOverwriting)
        print("\(film.name) · \(Int(output.extent.width)) × \(Int(output.extent.height))")
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8))
    exit(1)
}
