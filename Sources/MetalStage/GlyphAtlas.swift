import CoreGraphics
import CoreText
import Dispatch
import Metal
import Stage
import simd

/// Glyphs as signed distance fields in one texture, made on first use with Core Text, so text is sharp at every
/// zoom from one drawing of each glyph (design, section 7).
@MainActor
package final class GlyphAtlas {
    /// The size glyphs are drawn at in the atlas, in pixels to the em.
    package static let em: CGFloat = 48
    /// Glyphs are drawn this many times larger to find their outlines, so edges fall between pixels, not on them.
    nonisolated static let supersample = 4
    /// How far, in texels, distances are kept from each glyph's outline.
    package nonisolated static let spread: CGFloat = 5
    package static let side = 2048

    struct Entry {
        /// Where it is in the atlas, from 0 to 1.
        var uvMin: SIMD2<Float>
        var uvMax: SIMD2<Float>
        /// Its box in em pixels: the lower left corner from the glyph's origin, y up, and its size.
        var origin: CGPoint
        var size: CGSize
    }

    private struct Key: Hashable {
        var font: String
        var glyph: CGGlyph
    }

    /// A glyph's distance field, and its box from its origin: what there is to put in the atlas.
    private struct Drawing: Sendable {
        var field: [UInt8]
        var width: Int
        var height: Int
        var origin: CGPoint
    }

    private struct LineKey: Hashable {
        var string: String
        var font: StageFont
    }

    private static var atlases: [UInt64: GlyphAtlas] = [:]

    /// The one everything drawing with `device` shares, so changing between views draws no glyph again.
    package static func shared(on device: MTLDevice) -> GlyphAtlas? {
        if let known = atlases[device.registryID] { return known }
        let made = GlyphAtlas(device: device)
        atlases[device.registryID] = made
        return made
    }

    package let texture: MTLTexture
    /// How many glyphs have been drawn in it, for a copy of it to tell whether it's behind.
    package private(set) var drawn = 0
    private var entries: [Key: Entry?] = [:]
    private var fonts: [String: CTFont] = [:]
    /// Each line of text drawn lately: its glyphs that show, and where they go from its origin.
    private var lines: [LineKey: [(entry: Entry, position: CGPoint)]] = [:]
    // Shelf packing: rows of glyphs, left to right, top to bottom.
    private var shelfX = 1
    private var shelfY = 1
    private var shelfHeight = 0

    init?(device: MTLDevice) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: Self.side, height: Self.side, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.label = "Glyph atlas"
        self.texture = texture
    }

    /// The glyphs of lines of text, each where it goes in the stage's units, drawn in the atlas first if they're new.
    package func glyphs(of texts: [StageText], pixelsPerUnit: CGFloat = 1) -> [GlyphInstance] {
        setOut(texts)
        var instances: [GlyphInstance] = []
        instances.reserveCapacity(texts.count * 12)
        for text in texts {
            let k = text.font.size / Self.em
            let pixelsPerTexel = Float(k * pixelsPerUnit)
            for (entry, position) in lines[LineKey(string: text.string, font: text.font)] ?? [] {
                // The glyph's box, y up from its origin, turned to world units, y down.
                let origin = CGPoint(
                    x: text.origin.x + position.x + entry.origin.x * k,
                    y: text.origin.y + position.y - (entry.origin.y + entry.size.height) * k
                )
                instances.append(GlyphInstance(
                    color: text.color, origin: SIMD2(Float(origin.x), Float(origin.y)),
                    size: SIMD2(Float(entry.size.width * k), Float(entry.size.height * k)),
                    uvMin: entry.uvMin, uvMax: entry.uvMax, pixelsPerTexel: pixelsPerTexel, spread: Float(Self.spread),
                    anchor: SIMD2(Float(text.anchor.x), Float(text.anchor.y))
                ))
            }
        }
        return instances
    }

    /// Works out where the glyphs of lines not drawn lately are in the atlas, drawing those that are new there.
    private func setOut(_ texts: [StageText]) {
        var new: [LineKey: [(key: Key, glyph: ShapedGlyph)]] = [:]
        // Rates change all the time, so don't keep every line ever drawn.
        if lines.count > 4000 { lines.removeAll(keepingCapacity: true) }
        for text in texts {
            let line = LineKey(string: text.string, font: text.font)
            guard lines[line] == nil, new[line] == nil else { continue }
            new[line] = TextShaper.shared.shape(text.string, font: text.font).glyphs.map { (Key(font: CTFontCopyPostScriptName($0.font) as String, glyph: $0.glyph), $0) }
        }
        guard !new.isEmpty else { return }
        draw(new.values.joined())
        for (line, glyphs) in new {
            lines[line] = glyphs.compactMap { key, glyph in (entries[key] ?? nil).map { ($0, glyph.position) } }
        }
    }

    /// Draws the glyphs that aren't in the atlas yet: all at once, since each takes a few milliseconds, and a view full of new
    /// text has a hundred or more.
    private func draw(_ glyphs: some Sequence<(key: Key, glyph: ShapedGlyph)>) {
        var fonts: [Key: CTFont] = [:]
        for (key, glyph) in glyphs where entries[key] == nil { fonts[key] = fonts[key] ?? atlasFont(named: key.font, like: glyph.font) }
        let new = fonts.sorted { ($0.key.font, $0.key.glyph) < ($1.key.font, $1.key.glyph) }
        let drawings = Self.drawings(of: new.map { ($0.key.glyph, $0.value) })
        // Nothing to draw, for one such as a space, or no room for it, is remembered too.
        for ((key, _), drawing) in zip(new, drawings) { entries[key] = .some(drawing.flatMap(place)) }
    }

    private func atlasFont(named name: String, like font: CTFont) -> CTFont {
        if let known = fonts[name] { return known }
        let made = CTFontCreateCopyWithAttributes(font, Self.em, nil, nil)
        fonts[name] = made
        return made
    }

    /// Puts a glyph in the next room for it; nil when the atlas is full, and such a glyph isn't drawn.
    private func place(_ drawing: Drawing) -> Entry? {
        let (width, height) = (drawing.width, drawing.height)
        if shelfX + width + 1 > Self.side {
            shelfX = 1
            shelfY += shelfHeight + 1
            shelfHeight = 0
        }
        guard shelfY + height + 1 <= Self.side else { return nil }
        texture.replace(region: MTLRegionMake2D(shelfX, shelfY, width, height), mipmapLevel: 0, withBytes: drawing.field, bytesPerRow: width)
        let side = Float(Self.side)
        let entry = Entry(
            uvMin: SIMD2(Float(shelfX) / side, Float(shelfY) / side),
            uvMax: SIMD2(Float(shelfX + width) / side, Float(shelfY + height) / side),
            origin: drawing.origin, size: CGSize(width: width, height: height)
        )
        shelfX += width + 1
        shelfHeight = max(shelfHeight, height)
        drawn += 1
        return entry
    }

    /// Each glyph's drawing, made on as many cores as there are.
    private nonisolated static func drawings(of glyphs: [(CGGlyph, CTFont)]) -> [Drawing?] {
        nonisolated(unsafe) let glyphs = glyphs
        return [Drawing?](unsafeUninitializedCapacity: glyphs.count) { buffer, count in
            // Each writes only its own place.
            nonisolated(unsafe) let places = buffer
            DispatchQueue.concurrentPerform(iterations: glyphs.count) { index in
                (places.baseAddress! + index).initialize(to: drawing(of: glyphs[index].0, in: glyphs[index].1))
            }
            count = glyphs.count
        }
    }

    private nonisolated static func drawing(of glyph: CGGlyph, in font: CTFont) -> Drawing? {
        guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return nil }
        let bounds = path.boundingBoxOfPath
        guard !bounds.isEmpty, bounds.width > 0, bounds.height > 0 else { return nil }
        let pad = Int(spread) + 1
        let width = Int(bounds.width.rounded(.up)) + pad * 2
        let height = Int(bounds.height.rounded(.up)) + pad * 2
        // Coverage, drawn larger, top row first, as CGBitmapContext keeps it.
        let f = supersample
        let (bigWidth, bigHeight) = (width * f, height * f)
        var coverage = [UInt8](repeating: 0, count: bigWidth * bigHeight)
        let origin = CGPoint(x: bounds.minX.rounded(.down) - CGFloat(pad), y: bounds.minY.rounded(.down) - CGFloat(pad))
        coverage.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: bigWidth, height: bigHeight, bitsPerComponent: 8, bytesPerRow: bigWidth,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.scaleBy(x: CGFloat(f), y: CGFloat(f))
            context.translateBy(x: -origin.x, y: -origin.y)
            context.addPath(path)
            context.fillPath()
        }
        let field = distanceField(coverage, width: bigWidth, height: bigHeight, spread: spread, supersample: f)
        return Drawing(field: field, width: width, height: height, origin: origin)
    }

    /// Each pixel's signed distance from the outline, inside positive, as 0.5 plus the distance over twice
    /// `spread`. The coverage is `supersample` times the field's size each way; it's cut at half, and each pixel of
    /// the field takes the mean distance of the four samples at its middle.
    nonisolated static func distanceField(_ coverage: [UInt8], width: Int, height: Int, spread: CGFloat, supersample f: Int = 1) -> [UInt8] {
        let inside = coverage.map { $0 >= 128 }
        let toOutside = squaredDistances(width: width, height: height) { inside[$0] }
        let toInside = squaredDistances(width: width, height: height) { !inside[$0] }
        func signed(_ index: Int) -> Float {
            inside[index] ? toOutside[index].squareRoot() - 0.5 : -(toInside[index].squareRoot() - 0.5)
        }
        let (fieldWidth, fieldHeight) = (width / f, height / f)
        var field = [UInt8](repeating: 0, count: fieldWidth * fieldHeight)
        for y in 0..<fieldHeight {
            for x in 0..<fieldWidth {
                var distance: Float
                if f == 1 {
                    distance = signed(y * width + x)
                } else {
                    let (cx, cy) = (x * f + f / 2, y * f + f / 2)
                    distance = (signed((cy - 1) * width + cx - 1) + signed((cy - 1) * width + cx)
                        + signed(cy * width + cx - 1) + signed(cy * width + cx)) / 4 / Float(f)
                }
                let value = 0.5 + Double(distance) / (2 * Double(spread))
                field[y * fieldWidth + x] = UInt8(max(0, min(255, (value * 255).rounded())))
            }
        }
        return field
    }

    /// The squared distance from each pixel to the nearest pixel where `isFar` is false, by Felzenszwalb and
    /// Huttenlocher's transform, columns then rows.
    nonisolated static func squaredDistances(width: Int, height: Int, isFar: (Int) -> Bool) -> [Float] {
        let infinity: Float = 1e12
        var grid = [Float](repeating: 0, count: width * height)
        for index in grid.indices where isFar(index) { grid[index] = infinity }
        let longest = max(width, height)
        var line = [Float](repeating: 0, count: longest)
        var result = [Float](repeating: 0, count: longest)
        var v = [Int](repeating: 0, count: longest)
        var z = [Float](repeating: 0, count: longest + 1)
        grid.withUnsafeMutableBufferPointer { grid in
            line.withUnsafeMutableBufferPointer { line in
                result.withUnsafeMutableBufferPointer { result in
                    v.withUnsafeMutableBufferPointer { v in
                        z.withUnsafeMutableBufferPointer { z in
                            for x in 0..<width {
                                for y in 0..<height { line[y] = grid[y * width + x] }
                                transform(line, count: height, into: result, v: v, z: z)
                                for y in 0..<height { grid[y * width + x] = result[y] }
                            }
                            for y in 0..<height {
                                for x in 0..<width { line[x] = grid[y * width + x] }
                                transform(line, count: width, into: result, v: v, z: z)
                                for x in 0..<width { grid[y * width + x] = result[x] }
                            }
                        }
                    }
                }
            }
        }
        return grid
    }

    /// One dimension of the transform: the lower envelope of parabolas rooted at each sample.
    private nonisolated static func transform(
        _ f: UnsafeMutableBufferPointer<Float>, count n: Int, into d: UnsafeMutableBufferPointer<Float>,
        v: UnsafeMutableBufferPointer<Int>, z: UnsafeMutableBufferPointer<Float>
    ) {
        guard n > 0 else { return }
        var k = 0
        v[0] = 0
        z[0] = -.infinity
        z[1] = .infinity
        var q = 1
        while q < n {
            let fq = f[q] + Float(q * q)
            var s: Float
            while true {
                let p = v[k]
                s = (fq - (f[p] + Float(p * p))) / Float(2 * (q - p))
                if s <= z[k] { k -= 1 } else { break }
            }
            k += 1
            v[k] = q
            z[k] = s
            z[k + 1] = .infinity
            q += 1
        }
        k = 0
        for q in 0..<n {
            while z[k + 1] < Float(q) { k += 1 }
            let p = v[k]
            d[q] = Float((q - p) * (q - p)) + f[p]
        }
    }
}

/// What the stage's renderers share about text, in Metal. It goes after `metal_stdlib` in a renderer's own shaders.
package let glyphShaderSource = #"""
struct Glyph {
    float4 color;
    float2 origin;      // world, top left
    float2 size;        // world
    float2 uvMin;
    float2 uvMax;
    float pixelsPerTexel;
    float spread;       // texels
    float2 anchor;      // world: what it turns about where it's seen at a tilt
};

/// How much of a pixel a glyph covers, from its distance field there.
float glyphCoverage(float sampled, float spread, float pixelsPerTexel) {
    float distance = (sampled - 0.5) * 2.0 * spread * pixelsPerTexel;
    return clamp(distance + 0.5, 0.0, 1.0);
}
"""#

/// A glyph as the shaders read it.
package struct GlyphInstance: Equatable, Sendable, BitwiseCopyable {
    package var color: SIMD4<Float>
    package var origin: SIMD2<Float>
    package var size: SIMD2<Float>
    var uvMin: SIMD2<Float>
    var uvMax: SIMD2<Float>
    var pixelsPerTexel: Float
    var spread: Float
    package var anchor: SIMD2<Float>
}
