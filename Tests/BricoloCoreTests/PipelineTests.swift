import XCTest
import CoreGraphics
@testable import BricoloCore

final class PipelineTests: XCTestCase {
    func makeSil(_ draw: (Int, Int) -> RGB8?, w: Int = 200, h: Int = 300) -> Silhouette {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        var mask = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w { if let c = draw(x, y) { let i = y * w + x; mask[i] = true; px[i * 4] = c.r; px[i * 4 + 1] = c.g; px[i * 4 + 2] = c.b } } }
        var s = Silhouette(width: w, height: h, mask: mask, rgba: px)
        Segmenter.clean(&s); s.computeBBoxForTests()
        return s
    }

    func testDatabase() throws {
        let db = try PartsDatabase()
        XCTAssertGreaterThan(db.pieces.count, 50)
        XCTAssertNotNil(db.table(kind: .brick, color: 4)[PartsDatabase.sizeKey(2, 4)])
        XCTAssertGreaterThan(db.buildableColors.count, 20)
    }

    func testFullPipelineTwoViews() throws {
        let db = try PartsDatabase()
        // « fusée » : corps rouge, ailerons bleus
        let front = makeSil({ x, y in
            if abs(x - 100) < 40 && y > 40 { return RGB8(r: 200, g: 30, b: 30) }
            if y > 220 && abs(x - 100) < 80 { return RGB8(r: 20, g: 60, b: 200) }
            return nil }, w: 200, h: 300)
        let side = makeSil({ x, y in
            if abs(x - 100) < 30 && y > 40 { return RGB8(r: 200, g: 30, b: 30) }
            return nil }, w: 200, h: 300)
        var rs = ReconstructionSettings(); rs.scale = .studsWide(20)
        let vox = try Reconstructor.reconstruct(views: [PhotoView(silhouette: front, angle: 0), PhotoView(silhouette: side, angle: 90)], settings: rs)
        XCTAssertGreaterThan(vox.count, 500)
        for hollow in [0, 1] {
            var ls = LegoSettings(); ls.hollow = hollow
            let m = Legolizer.run(model: vox, db: db, settings: ls)
            XCTAssertGreaterThan(m.pieces.count, 20)
            XCTAssertTrue(Solidity.islands(pieces: m.pieces, nx: m.nx, nz: m.nz, nl: m.nl).isEmpty)
            // aucune superposition
            var seen = Set<Int>()
            for p in m.pieces { for l in p.level..<p.top { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) {
                XCTAssertTrue(seen.insert((l * m.nz + z) * m.nx + x).inserted) } } } }
            print("hollow", hollow, "pieces", m.pieces.count, "score", m.report.score, "stagger", m.report.jointStagger, "grid", m.nx, m.nz, m.nl)
            let steps = Manual.steps(for: m, maxPieces: 24)
            XCTAssertEqual(steps.flatMap { $0.pieceIDs }.count, m.pieces.count)
            XCTAssertTrue(Exporter.ldraw(model: m, steps: steps, db: db, title: "t").contains(".dat"))
        }
    }

    func testSinglePhotoInflate() throws {
        let db = try PartsDatabase()
        let front = makeSil({ x, y in
            let dx = Double(x - 100), dy = Double(y - 150)
            return dx * dx + dy * dy < 90 * 90 ? RGB8(r: 240, g: 200, b: 20) : nil })
        var rs = ReconstructionSettings(); rs.scale = .studsWide(16)
        let vox = try Reconstructor.reconstruct(views: [PhotoView(silhouette: front, angle: 0)], settings: rs)
        XCTAssertGreaterThan(vox.nz, 3)
        let m = Legolizer.run(model: vox, db: db, settings: LegoSettings())
        XCTAssertGreaterThan(m.pieces.count, 10)
    }
}
extension Silhouette { mutating func computeBBoxForTests() { computeBBox() } }
