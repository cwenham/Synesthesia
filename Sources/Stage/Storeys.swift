import CoreGraphics
import simd

/// The storeys a tile has, and which of the lines between them it has only just reached: each glows for a moment, so a queue
/// that has grown tenfold is noticed without being watched.
struct Storeys {
    /// The highest line it has reached, from 0 at the top of the ground floor; nil until it has a height.
    private var reached: Int?
    private var glowing: [(line: Int, since: Double)] = []

    /// How far beneath a line it has to fall before reaching it again counts, in storeys, so a queue wavering about ten
    /// doesn't make the line flicker.
    private static let slack: CGFloat = 0.25

    /// Takes the tile's height as it's drawn at `time`. Nothing glows for the height it's first seen at.
    mutating func follow(_ height: CGFloat, look: CityLook, at time: Double) {
        glowing.removeAll { time - $0.since >= look.storeyGlowSeconds }
        guard look.storey > 0 else { return }
        let storeys = max((height - look.baseHeight) / look.storey, 0)
        let now = Int((storeys + 1e-6).rounded(.down))
        guard let before = reached else {
            reached = now
            return
        }
        if now > before {
            glowing += (before + 1...now).map { ($0, time) }
            reached = now
        } else if storeys < CGFloat(before) - Self.slack {
            reached = Int((storeys + Self.slack).rounded(.down))
        }
    }

    /// How brightly each line glows at `time`, from 0 to 1, as ``StageTile/storeyGlow`` has it.
    func glow(at time: Double, look: CityLook) -> SIMD4<Float> {
        glowing.reduce(into: .zero) { glow, line in
            glow[line.line % 4] = max(glow[line.line % 4], Float(min(max(1 - (time - line.since) / look.storeyGlowSeconds, 0), 1)))
        }
    }
}
