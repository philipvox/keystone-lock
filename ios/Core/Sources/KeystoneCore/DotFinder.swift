import Foundation

/// A greyscale image in memory: one byte per pixel, rows `rowBytes` apart.
/// The camera's luma plane has exactly this layout, so it is used in place.
public struct GreyImage {
    public let pixels: UnsafePointer<UInt8>
    public let width: Int
    public let height: Int
    public let rowBytes: Int

    public init(pixels: UnsafePointer<UInt8>, width: Int, height: Int, rowBytes: Int) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.rowBytes = rowBytes
    }

    @inline(__always)
    func value(_ x: Int, _ y: Int) -> Double {
        Double(pixels[y * rowBytes + x])
    }
}

public enum DotFinder {
    /// Finds the centre of a bright dot on a dark ground, to a fraction of a pixel.
    ///
    /// The centre is the brightness-weighted average position of the pixels
    /// that stand clearly above the background. A dot that blooms, blurs or
    /// saturates in the camera spreads evenly in every direction, so its
    /// centre of brightness stays where it was. That is why dots are measured
    /// and edges are not.
    ///
    /// - Parameters:
    ///   - guess: roughly where the dot is, in pixels. Pixel (0, 0) covers 0..<1.
    ///   - radius: roughly how big the dot is in the image, in pixels.
    /// - Returns: nil when there is no clear dot there, or when something else
    ///   bright reaches the edge of the search window and would skew the answer.
    public static func centre(in image: GreyImage, near guess: Point2, radius: Double) -> Point2? {
        guard radius >= 1.2 else { return nil }
        let half = Int((radius * 2.5 + 3).rounded(.up))
        var centre = guess

        // Two passes: the second is centred on the first's answer, so a rough
        // guess does not leave the dot off to one side of the window.
        for _ in 0..<2 {
            let cx = Int(centre.x.rounded(.down))
            let cy = Int(centre.y.rounded(.down))
            let x0 = cx - half, x1 = cx + half, y0 = cy - half, y1 = cy + half
            guard x0 >= 0, y0 >= 0, x1 < image.width, y1 < image.height else { return nil }

            var border = 0.0
            var borderCount = 0.0
            var peak = 0.0
            for y in y0...y1 {
                for x in x0...x1 {
                    let v = image.value(x, y)
                    if v > peak { peak = v }
                    if x == x0 || x == x1 || y == y0 || y == y1 {
                        border += v
                        borderCount += 1
                    }
                }
            }
            let background = border / borderCount
            guard peak - background >= 24 else { return nil }
            let threshold = background + 0.35 * (peak - background)

            var sumX = 0.0, sumY = 0.0, sum = 0.0
            for y in y0...y1 {
                for x in x0...x1 {
                    let weight = image.value(x, y) - threshold
                    if weight <= 0 { continue }
                    if x == x0 || x == x1 || y == y0 || y == y1 { return nil }
                    sumX += weight * (Double(x) + 0.5)
                    sumY += weight * (Double(y) + 0.5)
                    sum += weight
                }
            }
            guard sum > 0 else { return nil }
            centre = Point2(sumX / sum, sumY / sum)
        }
        // A real dot is found near where it was expected.
        guard centre.distance(to: guess) <= radius * 2 + 3 else { return nil }
        return centre
    }
}
