import Foundation

enum PDFEvidenceGeometry {
    /// Invert the page's displayed clockwise rotation into PDF's bottom-left coordinate space.
    static func rectangle(for region: EvidenceRegion, mediaBox: CGRect, rotation: Int) -> CGRect? {
        guard let bounds = region.bounds, mediaBox.width > 0, mediaBox.height > 0 else { return nil }
        let angle = ((rotation % 360) + 360) % 360
        guard [0, 90, 180, 270].contains(angle) else { return nil }
        func point(_ x: Double, _ y: Double) -> CGPoint {
            let normalized: CGPoint
            switch angle {
            case 90: normalized = CGPoint(x: y, y: x)
            case 180: normalized = CGPoint(x: 1 - x, y: y)
            case 270: normalized = CGPoint(x: 1 - y, y: 1 - x)
            default: normalized = CGPoint(x: x, y: 1 - y)
            }
            return CGPoint(x: mediaBox.minX + normalized.x * mediaBox.width,
                           y: mediaBox.minY + normalized.y * mediaBox.height)
        }
        let a = point(bounds[0], bounds[1])
        let b = point(bounds[2], bounds[3])
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
