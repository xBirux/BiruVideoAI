import CoreGraphics

/// One model invocation: read a `tile`×`tile` window of the source, run the
/// model, and copy `cropInTile` of its output into `writeRect` of the destination.
public struct Tile: Equatable, Sendable {
    /// Source pixels, always `tile`×`tile`. May extend past the image on the
    /// right/bottom (or for images smaller than a tile): callers replicate edge pixels.
    public let readRect: CGRect
    /// Destination pixels (source × scale) this tile owns.
    public let writeRect: CGRect
    /// Region of the `tile·scale` output to copy; same size as `writeRect`.
    public let cropInTile: CGRect
}

/// Splits an image into overlapping model tiles. Interior seams are cut in the
/// middle of the overlap (hard crop, no blending); image borders keep everything.
/// Tiles are ordered row-major (top-to-bottom, left-to-right).
public struct TileGrid: Sendable {
    public let tiles: [Tile]

    public init(width: Int, height: Int, tile: Int = 256, overlap: Int = 16, scale: Int = 4) {
        let xs = Self.spans(length: width, tile: tile, overlap: overlap)
        let ys = Self.spans(length: height, tile: tile, overlap: overlap)
        let s = CGFloat(scale)
        var result: [Tile] = []
        for y in ys {
            for x in xs {
                result.append(Tile(
                    readRect: CGRect(x: x.origin, y: y.origin, width: tile, height: tile),
                    writeRect: CGRect(x: x.start, y: y.start, width: x.length, height: y.length)
                        .applying(CGAffineTransform(scaleX: s, y: s)),
                    cropInTile: CGRect(x: x.start - x.origin, y: y.start - y.origin,
                                       width: x.length, height: y.length)
                        .applying(CGAffineTransform(scaleX: s, y: s))))
            }
        }
        tiles = result
    }

    private struct Span { let origin: Int; let start: Int; let length: Int }

    /// 1-D tiling: `origin` is where the tile reads from, `[start, start+length)`
    /// the core it owns. Interior cores keep `overlap` px of context on each side
    /// (core length `tile - 2·overlap`); the first/last tile keep the image border.
    private static func spans(length n: Int, tile: Int, overlap: Int) -> [Span] {
        var out: [Span] = []
        var start = 0
        while start < n {
            let origin = max(0, start - overlap)
            let end = origin + tile >= n ? n : origin + tile - overlap
            out.append(Span(origin: origin, start: start, length: end - start))
            start = end
        }
        return out
    }
}
