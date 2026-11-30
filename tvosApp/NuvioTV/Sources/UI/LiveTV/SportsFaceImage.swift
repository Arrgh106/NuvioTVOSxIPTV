import SwiftUI
import UIKit
import Vision

/// Fork (Live TV round 17j): a player's photo from Wikidata cut round the
/// face (see `SportsFaceFrame`). Apple's face detection on the Apple TV
/// (as Nuvio's actor recognition), on a copy 400 pixels across, off the
/// main thread; each photo's square found once and kept on the Apple TV,
/// the cut picture held in memory.
@MainActor
final class SportsFaceCropper {
    static let shared = SportsFaceCropper()

    private let images = NSCache<NSString, UIImage>()
    /// The squares found, by link: x, y and side as parts of the width
    /// and height.
    private var squares: [String: [Double]]
    private var running: [String: Task<UIImage?, Never>] = [:]
    private static let key = "livetv.sports.faceSquares"
    private static let pixels: CGFloat = 400

    private init() {
        squares = (UserDefaults.standard.dictionary(forKey: Self.key) as? [String: [Double]]) ?? [:]
        images.countLimit = 150
    }

    func cached(_ url: URL) -> UIImage? { images.object(forKey: url.absoluteString as NSString) }

    func image(for url: URL) async -> UIImage? {
        let key = url.absoluteString
        if let done = images.object(forKey: key as NSString) { return done }
        if let pending = running[key] { return await pending.value }
        let known = squares[key]
        let task = Task<UIImage?, Never> {
            guard let picture = await BackdropImageCache.shared.image(for: url, minimumBytes: 0, maxPixelSize: Self.pixels),
                  let cg = picture.cgImage else { return nil }
            let width = Double(cg.width), height = Double(cg.height)
            let square: SportsFaceFrame.Square
            if let known, known.count == 3 {
                square = SportsFaceFrame.Square(x: (known[0] * width).rounded(), y: (known[1] * height).rounded(),
                                                side: (known[2] * width).rounded())
            } else {
                square = await Task.detached(priority: .utility) { Self.find(cg) }.value
                self.remember(key, square, width: width, height: height)
            }
            let rect = CGRect(x: square.x, y: square.y, width: square.side, height: square.side)
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !rect.isEmpty, let cut = cg.cropping(to: rect) else { return picture }
            return UIImage(cgImage: cut)
        }
        running[key] = task
        let result = await task.value
        running[key] = nil
        if let result { images.setObject(result, forKey: key as NSString) }
        return result
    }

    private func remember(_ key: String, _ square: SportsFaceFrame.Square, width: Double, height: Double) {
        guard width > 0, height > 0 else { return }
        if squares.count > 600 { squares.removeAll() }
        squares[key] = [square.x / width, square.y / height, square.side / width]
        UserDefaults.standard.set(squares, forKey: Self.key)
    }

    /// The largest face's square (the player, not someone behind him).
    nonisolated private static func find(_ image: CGImage) -> SportsFaceFrame.Square {
        let width = Double(image.width), height = Double(image.height)
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        // Vision's boxes are parts of the picture from the bottom left.
        let face = (request.results ?? []).map(\.boundingBox).max { $0.width * $0.height < $1.width * $1.height }
        return SportsFaceFrame.square(width: width, height: height, face: face.map {
            (x: Double($0.minX) * width, y: (1 - Double($0.maxY)) * height,
             width: Double($0.width) * width, height: Double($0.height) * height)
        })
    }
}

/// A player's Wikidata photo, cut round the face; `placeholder` until it's
/// there (or when it can't be had).
struct SportsFaceImage<Placeholder: View>: View {
    let url: URL
    @ViewBuilder let placeholder: Placeholder
    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        let image = loaded.flatMap { $0.url == url ? $0.image : nil } ?? SportsFaceCropper.shared.cached(url)
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                placeholder
            }
        }
        .task(id: url) {
            if let image = await SportsFaceCropper.shared.image(for: url) { loaded = (url, image) }
        }
    }
}
