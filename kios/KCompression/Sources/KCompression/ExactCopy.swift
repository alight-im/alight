/// Copies a run of bytes without a library call when the run is short.
///
/// Literal runs and matches in LZ streams are mostly a few bytes long, where the cost of a
/// general copy is its call and its length dispatch. Runs of up to 16 bytes are moved as two
/// loads and two stores that may cover the same bytes twice; exactly `count` bytes are written
/// and none outside them, so the destination holds what a byte-by-byte copy would have left.
enum ExactCopy {
    /// Copies `count` bytes from `source` to `target`. Every byte is read before any byte it
    /// could alias is written, so the two ranges may overlap in either direction.
    @inline(__always)
    static func copy(from source: UnsafePointer<UInt8>, to target: UnsafeMutablePointer<UInt8>, count: Int) {
        let input = UnsafeRawPointer(source)
        let output = UnsafeMutableRawPointer(target)
        if count > 16 {
            target.update(from: source, count: count)
        } else if count >= 8 {
            let first = input.loadUnaligned(as: UInt64.self)
            let last = (input + (count - 8)).loadUnaligned(as: UInt64.self)
            output.storeBytes(of: first, as: UInt64.self)
            (output + (count - 8)).storeBytes(of: last, as: UInt64.self)
        } else if count >= 4 {
            let first = input.loadUnaligned(as: UInt32.self)
            let last = (input + (count - 4)).loadUnaligned(as: UInt32.self)
            output.storeBytes(of: first, as: UInt32.self)
            (output + (count - 4)).storeBytes(of: last, as: UInt32.self)
        } else if count >= 2 {
            let first = input.loadUnaligned(as: UInt16.self)
            let last = (input + (count - 2)).loadUnaligned(as: UInt16.self)
            output.storeBytes(of: first, as: UInt16.self)
            (output + (count - 2)).storeBytes(of: last, as: UInt16.self)
        } else if count == 1 {
            target[0] = source[0]
        }
    }
}
