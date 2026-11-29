import Foundation

/// Fork (Live TV round 17j): where to cut a player's photo for its disc.
/// Wikidata's photos are whole pictures (a full figure, a scene, a
/// landscape), so the middle is often a shirt: the square goes round the
/// face Apple's face detection finds (a passport's framing: the face a
/// little above the middle, room for hair and shoulders), moved inside the
/// picture rather than cut off; without a face the top middle (a person's
/// head is nearly always in the top third). Pure, tested in
/// Tests/LiveTVLogic.
enum SportsFaceFrame {
    /// A square in pixels, from the top left.
    struct Square: Equatable {
        let x: Double
        let y: Double
        let side: Double
    }

    /// The square to show. `face`: the largest face (pixels, from the top
    /// left: x, y, width, height), nil when none was found.
    static func square(width: Double, height: Double,
                       face: (x: Double, y: Double, width: Double, height: Double)?) -> Square {
        let most = min(width, height)
        guard let face, face.width > 0, face.height > 0 else {
            return Square(x: ((width - most) / 2).rounded(), y: 0, side: most)
        }
        let side = min(most, max(face.width, face.height) * 2.6)
        let centreX = face.x + face.width / 2
        // The face a little above the middle: more of the shoulders.
        let centreY = face.y + face.height * 0.75
        let x = min(max(0, centreX - side / 2), width - side)
        let y = min(max(0, centreY - side / 2), height - side)
        return Square(x: x.rounded(), y: y.rounded(), side: side.rounded())
    }
}
