import Foundation

/// Result slots for `DispatchQueue.concurrentPerform`: each iteration writes its own element.
nonisolated final class LockedArray<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Element?]

    init(count: Int) {
        items = [Element?](repeating: nil, count: count)
    }

    subscript(index: Int) -> Element? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return items[index]
        }
        set {
            lock.lock()
            items[index] = newValue
            lock.unlock()
        }
    }

    /// nil unless every slot was written.
    var completeValues: [Element]? {
        lock.lock()
        defer { lock.unlock() }
        let values = items.compactMap { $0 }
        return values.count == items.count ? values : nil
    }
}
