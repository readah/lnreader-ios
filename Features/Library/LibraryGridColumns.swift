// Grid density preference shared by the Blood shelf, catalog and options.
import Foundation

enum LibraryGridColumns {
    static let key = "library.gridColumns"
    static let automatic = 0
    static let range = 2...8

    /// The library shelf is intentionally denser than a source catalog. An
    /// explicit choice still wins in both places, including narrow split views.
    /// Metrics mirror the cover renderer: 20pt margins, 11pt column gaps.
    static func resolved(count: Int, width: CGFloat, shelf: Bool = false) -> Int {
        if range.contains(count) { return count }
        guard width.isFinite, width > 0 else { return 1 }
        let minimum: CGFloat
        if shelf { minimum = width >= 600 ? 138 : 101 }
        else { minimum = width >= 600 ? 160 : 132 }
        let fitting = (max(0, width - 40) + 11) / (minimum + 11)
        return Int(max(1, min(8, fitting)))
    }
}
