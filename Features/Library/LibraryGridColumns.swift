// Grid density preference shared by the Blood shelf, catalog and options.
import Foundation

enum LibraryGridColumns {
    static let key = "library.gridColumns"
    static let automatic = 0
    static let range = 2...8

    /// Match Blood's 12-point horizontal margins and 10-point inter-cell gap.
    /// A compact iPhone still gets two usable columns, whereas a wide viewport
    /// grows tiles before adding another column.
    static func resolved(count: Int, width: CGFloat) -> Int {
        if range.contains(count) { return count }
        guard width.isFinite, width > 0 else { return 1 }
        let minimum: CGFloat = width >= 600 ? 160 : 132
        let fitting = (max(0, width - 24) + 10) / (minimum + 10)
        return Int(max(1, min(8, fitting)))
    }
}
