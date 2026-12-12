import CoreGraphics
import Testing
@testable import UpscaleCore

@Suite struct TileGridTests {
    static let sizes: [(Int, Int)] = [(300, 170), (853, 480), (1920, 1080), (256, 256), (100, 50), (1441, 1081)]

    @Test(arguments: sizes)
    func writeRectsCoverOutputExactlyOnce(size: (Int, Int)) {
        let (w, h) = size
        let grid = TileGrid(width: w, height: h)
        let total = grid.tiles.reduce(0) { $0 + Int($1.writeRect.width) * Int($1.writeRect.height) }
        #expect(total == w * h * 16)
        let bounds = CGRect(x: 0, y: 0, width: w * 4, height: h * 4)
        for t in grid.tiles { #expect(bounds.contains(t.writeRect)) }
        for i in grid.tiles.indices {
            for j in grid.tiles.indices where j > i {
                #expect(!grid.tiles[i].writeRect.intersects(grid.tiles[j].writeRect))
            }
        }
    }

    @Test(arguments: sizes)
    func cropMatchesWriteSize(size: (Int, Int)) {
        let grid = TileGrid(width: size.0, height: size.1)
        let out = CGRect(x: 0, y: 0, width: 1024, height: 1024)
        for t in grid.tiles {
            #expect(t.cropInTile.size == t.writeRect.size)
            #expect(out.contains(t.cropInTile))
            #expect(t.readRect.size == CGSize(width: 256, height: 256))
        }
    }

    @Test func singleTileForSmallImage() {
        #expect(TileGrid(width: 100, height: 50).tiles.count == 1)
        #expect(TileGrid(width: 256, height: 256).tiles.count == 1)
    }

    @Test func interiorSeamsKeepOverlapContext() {
        let grid = TileGrid(width: 1920, height: 1080)
        for t in grid.tiles where t.readRect.minX > 0 {
            #expect(t.cropInTile.minX >= 16 * 4)
        }
    }

    @Test func rowMajorOrder() {
        let g = TileGrid(width: 600, height: 600)
        let origins = g.tiles.map { ($0.writeRect.minY, $0.writeRect.minX) }
        #expect(origins.elementsEqual(origins.sorted { $0 < $1 }, by: { $0 == $1 }))
    }
}
