// §28.5 fixed debugger-output storage. A serial or network transport consumes
// the bytes strictly in order; the storage is a ring only so consumed bytes
// can be erased before their slots are reused. The capacity covers the largest
// memory-read reply the stub can make: a conservative MultiMemRead upper bound
// is 1,019 wire-visible ranges times three hexadecimal length digits, their
// separators and at most 2,048 escaped snapshot bytes, plus protocol framing
// and a second small reply.
public struct DebugOutputBuffer: ~Copyable {
  public static let capacity: UInt64 = 8192

  private var bytes = InlineArray<8192, UInt8>(repeating: 0)
  private var first: UInt64 = 0
  public private(set) var count: UInt64 = 0
  /// A producer tried to write past the fixed capacity. The transport resets
  /// or closes the debugger session rather than emitting a truncated reply.
  public private(set) var overflowed = false

  public init() {}

  public mutating func write(_ byte: UInt8) {
    guard count < Self.capacity else {
      overflowed = true
      return
    }
    bytes[Int((first + count) % Self.capacity)] = byte
    count += 1
  }

  public func byte(_ index: UInt64) -> UInt8 {
    index < count ? bytes[Int((first + index) % Self.capacity)] : 0
  }

  /// Drop `dropped` bytes from the front, erasing them before their slots can
  /// be reused. Debugger output can be kernel memory, so a later packet must
  /// never inherit bytes of an earlier reply.
  public mutating func dropFirst(_ dropped: UInt64) {
    let amount = min(dropped, count)
    var index: UInt64 = 0
    while index < amount {
      bytes[Int((first + index) % Self.capacity)] = 0
      index += 1
    }
    first = count == amount ? 0 : (first + amount) % Self.capacity
    count -= amount
  }

  public mutating func removeAll() {
    dropFirst(count)
    first = 0
    overflowed = false
  }
}
