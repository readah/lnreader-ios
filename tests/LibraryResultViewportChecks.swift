import CoreGraphics
import Foundation

@main
enum LibraryResultViewportChecks {
    static func main() {
        let viewport = CGRect(x: 8, y: 83, width: 374, height: 613)
        // The pinned header and horizontally scrolling category rail stay live.
        let belowChips = LibraryResultViewport.visibleSlice(in: viewport, resultsTop: 131)
        precondition(belowChips == CGRect(x: 8, y: 131, width: 374, height: 565))
        // Thousands of rows: the capture never grows with the library, and
        // honors a nonzero scroll offset and horizontal insets.
        let deep = viewport.offsetBy(dx: 0, dy: 133_000)
        precondition(LibraryResultViewport.visibleSlice(in: deep, resultsTop: 131) == deep)
        // Pull-to-refresh overscroll, empty/occluded geometry, detaching, or
        // a temporarily unknown marker never results in a full-screen capture.
        precondition(LibraryResultViewport.visibleSlice(in: viewport, resultsTop: viewport.maxY) == nil)
        precondition(LibraryResultViewport.visibleSlice(in: viewport, resultsTop: .nan) == nil)
        precondition(LibraryResultViewport.visibleSlice(in: .zero, resultsTop: 0) == nil)
        precondition(LibraryResultViewport.visibleSlice(in: .infinite, resultsTop: 0) == nil)
        let bounce = CGRect(x: 0, y: -21, width: 393, height: 700)
        precondition(LibraryResultViewport.visibleSlice(in: bounce, resultsTop: 8)?.minY == 8)
        print("PASS library result viewport: header exclusion, bounded deep-scroll capture, overscroll and no-area cases")
    }
}
