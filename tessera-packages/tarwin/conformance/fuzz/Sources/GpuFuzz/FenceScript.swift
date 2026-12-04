import FuzzCore

/// One operation of a GPU fence script. Every field is a selector the harness
/// resolves while it runs (`GpuFenceFuzz`), so any byte means something.
enum FenceOperation: Equatable {
  /// `fenceWait` through a chosen handle for a chosen value and priority.
  case wait(handle: UInt8, valueSel: UInt8, value: UInt32, priority: UInt8)
  /// `fenceSignal` through a chosen handle for a chosen value.
  case signal(handle: UInt8, valueSel: UInt8, value: UInt32)
  /// Cancel a ticket: an earlier parked one, a dead one or a fabricated one.
  case cancel(which: UInt8, sequence: UInt32)
  /// Disconnect the device the fence belongs to.
  case disconnect

  static let kinds: UInt8 = 8

  static func read(_ bytes: inout FuzzBytes) -> FenceOperation? {
    let kind = bytes.u8() % kinds
    let handle = bytes.u8()
    let valueSel = bytes.u8()
    let value = bytes.u32()
    let priority = bytes.u8()
    switch kind {
    case 0, 1, 2:
      return .wait(handle: handle, valueSel: valueSel, value: value, priority: priority)
    case 3, 4:
      return .signal(handle: handle, valueSel: valueSel, value: value)
    case 5, 6:
      return .cancel(which: handle, sequence: value)
    default:
      return .disconnect
    }
  }
}

/// The decoded input: the shape of the fence's storage and the script.
struct FenceScript {
  /// 2, 4 or 8 waiter slots.
  let capacity: Int
  /// Whether the waiter index holds four times the capacity (still sound).
  let wideIndex: Bool
  /// Whether the index is too small for the capacity: construction must fail.
  let shortIndex: Bool
  /// Whether the index storage arrives dirty: construction must fail.
  let dirtyIndex: Bool
  /// Whether the timeline starts far above zero.
  let largeInitial: Bool
  let operations: [FenceOperation]

  init(_ input: [UInt8]) {
    var bytes = FuzzBytes(input)
    let shape = bytes.u8()
    capacity = [2, 4, 8, 4][Int(shape & 3)]
    wideIndex = shape & 4 != 0
    shortIndex = shape & 8 != 0
    dirtyIndex = shape & 16 != 0
    largeInitial = shape & 32 != 0
    var operations: [FenceOperation] = []
    while bytes.remaining >= 8, operations.count < 36 {
      if let operation = FenceOperation.read(&bytes) {
        operations.append(operation)
      }
    }
    self.operations = operations
  }

  /// The timeline value a `valueSel`/`value` pair names at `current`. Small
  /// selectors walk around the current value, where waiters and refusals
  /// live; large ones reach the boundary values of a 64-bit timeline.
  static func decodeValue(sel: UInt8, value: UInt32, current: UInt64) -> UInt64 {
    switch sel {
    case 0..<0x40:
      return current &+ UInt64(sel & 0x3f)
    case 0x40..<0x70:
      return current &- UInt64(sel & 0x2f)
    case 0x70..<0x78:
      return current
    case 0x78..<0x80:
      return current &+ 1
    default:
      let boundaries: [UInt64] = [
        0, 1, 2, 0xff, 0x1000, 0xffff, 0x1_0000, 0xffff_ffff, 0x1_0000_0000,
        0x7fff_ffff_ffff_ffff, 0xffff_ffff_ffff_fffe, 0xffff_ffff_ffff_ffff,
        UInt64(value), UInt64(value) << 32, current &+ UInt64(value & 0xff),
      ]
      return boundaries[Int(value) % boundaries.count]
    }
  }
}
