// Rows are split into horizontal strips processed in parallel. Each strip writes only its own
// rows of the shared buffer, so no synchronization is needed, and per-strip scratch data never
// spans the whole canvas.

import Foundation

nonisolated enum ParallelRows {

    /// Small enough to balance cores, large enough to hide task dispatch overhead.
    static let stripHeight = 32

    static func forEach(height: Int, _ body: (Range<Int>) -> Void) {
        let strips = (height + stripHeight - 1) / stripHeight
        guard strips > 1 else {
            if height > 0 { body(0..<height) }
            return
        }
        DispatchQueue.concurrentPerform(iterations: strips) { strip in
            let start = strip * stripHeight
            body(start..<min(height, start + stripHeight))
        }
    }

    static func forEach(index count: Int, _ body: (Int) -> Void) {
        DispatchQueue.concurrentPerform(iterations: count) { body($0) }
    }

    /// `fill` receives a row strip and a pointer to the whole buffer.
    static func makeArray<Element>(width: Int, height: Int, channels: Int = 1, initial: Element,
                                   _ fill: (Range<Int>, UnsafeMutableBufferPointer<Element>) -> Void) -> [Element] {
        let count = width * height * channels
        return [Element](unsafeUninitializedCapacity: count) { buffer, initialized in
            buffer.initialize(repeating: initial)
            forEach(height: height) { rows in fill(rows, buffer) }
            initialized = count
        }
    }
}
