import Foundation
import CoreImage
import GloamKit

private func check(_ condition: Bool, file: StaticString = #fileID, line: UInt = #line) {
    if !condition { fatalError("Invariant failed", file: file, line: line) }
}
private func rejects<T>(_ action: @autoclosure () throws -> T) {
    do { _ = try action(); fatalError("Expected error") } catch {}
}

final class RenderTests {
    func testCatalog() {
        check(Catalog.cameras.count ==  10)
        check(Catalog.cameras.allSatisfy { !$0.films.isEmpty })
        check(Set(Catalog.films.map(\.id)).count == Catalog.films.count)
        for film in Catalog.films {
            check(Catalog.link(URL(string:"gloamcam://shoot/"+film.id)!) == film)
        }
        check(Catalog.link(URL(string:"gloamcam://shoot/unknown")!) == nil)
    }
    func testParseAndValidateTables() throws {
        let r=FilmRenderer()
        let urls=try FileManager.default.contentsOfDirectory(at:Resources.root.appendingPathComponent("LUTs"),includingPropertiesForKeys:nil)
        check(urls.count == 6)
        for url in urls {
            let c = try r.cube(url.deletingPathExtension().lastPathComponent)
            check(c.rgba.count ==  c.dimension*c.dimension*c.dimension*16)
        }
        rejects(try ColorCube(text:"LUT_3D_SIZE 33\n0 0 0"))
        rejects(try ColorCube(text:"LUT_3D_SIZE -3"))
        rejects(try ColorCube(text:"LUT_3D_SIZE 2\nnan 1 1"))
    }
    func testRenderEachFilm() throws {
        let r=FilmRenderer(software:true)
        let src=CIImage(color: CIColor(red:0.66,green:0.42,blue:0.29)).cropped(to:CGRect(x:3,y:4,width:192,height:256))
        var images=Set<Data>()
        for film in Catalog.films {
            let filtered = try r.process(src,recipe:Recipe(film:film))
            let jpeg = try r.jpeg(filtered)
            images.insert(jpeg)
            check(try r.decode(jpeg).extent.size == src.extent.size)
        }
        check(images.count > 24)
    }
    func testComposition() throws {
        let r=FilmRenderer(software:true)
        var style=Recipe()
        style.dateStamp=true; style.crop = .square; style.border=true
        style.mist=0.3; style.ev=0.1; style.highlights = -0.2; style.shadows=0.2
        style.temperature=0.3; style.sharpness=0.12; style.tint=0.5
        let a=CIImage(color:.red).cropped(to:CGRect(x:0,y:0,width:200,height:300))
        let b=try r.process(a,recipe:style,date:Date())
        check(try r.cgImage(b).height == 200)
        let pair=r.diptych(b,b)
        check(try r.cgImage(pair).width > 400)
        rejects(try r.decode(Data([20,9,7])))
    }
}

final class RollTests {
    func testEdits() {
        let start = Recipe()
        var history = EditHistory(start)
        var second=start
        second.ev=0.5
        history.apply(second)
        history.undo()
        check(history.current == start)
        history.redo()
        check(history.current == second)
        history.undo()
        second.ev=1; history.apply(second)
        check(!history.canRedo)
    }
    func testPersistence() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let roll=PhotoRoll(root:root)
        let input=try FilmRenderer.shared.jpeg(CIImage(color:.blue).cropped(to:.init(x:0,y:0,width:240,height:300)))
        let first=try await roll.save(photo:input,recipe:Recipe(),raw:Data([8,9]))
        let second=try await roll.save(photo:input,recipe:Recipe(),keepOriginal:false,firstFrame:input)
        check(try Data(contentsOf:roll.original(first)) == input)
        check(roll.output(second) == roll.original(second))
        let list=try await PhotoRoll(root:root).list()
        check(list.count == 2)
        try await roll.remove(first)
        let rest = try await roll.list()
        check(rest == [second])
        do {
            _ = try await roll.save(photo:Data(),recipe:Recipe())
            fatalError("An empty image should not be saved")
        } catch {}
        let count=try await roll.list().count
        check(count == 1)
    }
}


@main
enum GloamCheck {
    static func main() async throws {
        let render=RenderTests()
        render.testCatalog()
        try render.testParseAndValidateTables()
        try render.testRenderEachFilm()
        try render.testComposition()
        let roll=RollTests()
        roll.testEdits()
        try await roll.testPersistence()
        print("Verified \(Catalog.cameras.count) cameras, \(Catalog.films.count) recipes, 6 cubes, crop, grain, diptychs, JPEG, edits and storage.")
    }
}
