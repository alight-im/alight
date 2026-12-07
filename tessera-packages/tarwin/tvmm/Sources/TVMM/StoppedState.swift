// The stopped-state records of a machine's vCPUs and device models: the
// payloads of the state stream that a snapshot stores and a migration sends
// (Tarwin §24.4, decision VM-046). A record is taken while every vCPU is
// stopped and settled and nothing is on the machine lane, and is restored
// into a model of the same construction that has not run. A record is data
// from outside: restoring validates all of it and installs nothing from a
// record it refuses.

/// Little-endian fields appended to a record.
struct StateWriter {
  var bytes: [UInt8] = []
  mutating func put(_ value: UInt64, _ width: Int) {
    for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(8 * index))) }
  }
  mutating func put(_ flag: Bool) { bytes.append(flag ? 1 : 0) }
  mutating func put(counted block: [UInt8]) {
    put(UInt64(block.count), 4)
    bytes += block
  }
}

/// The reader of a record: any read past the end fails every later one.
struct StateReader {
  private let bytes: [UInt8]
  private var at = 0
  private(set) var failed = false
  init(_ bytes: [UInt8]) { self.bytes = bytes }

  mutating func take(_ width: Int) -> UInt64 {
    guard !failed, width <= bytes.count - at else {
      failed = true
      return 0
    }
    var value: UInt64 = 0
    for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(8 * index) }
    at += width
    return value
  }
  mutating func flag() -> Bool {
    let value = take(1)
    if value > 1 { failed = true }
    return value == 1
  }
  mutating func counted() -> [UInt8] {
    let count = Int(take(4))
    guard !failed, count <= bytes.count - at else {
      failed = true
      return []
    }
    defer { at += count }
    return Array(bytes[at..<at + count])
  }
  /// Whether the record was read whole and exactly.
  var finished: Bool { !failed && at == bytes.count }
}

/// Append one fixed-capacity bit vector as 64-bit little-endian words. Bits
/// beyond the vector's count in the final word are zero, so no hidden state
/// can travel in padding.
func encodeStateBits(_ bits: [Bool], into out: inout StateWriter) {
  var base = 0
  while base < bits.count {
    var word: UInt64 = 0
    for offset in 0..<64 where base + offset < bits.count && bits[base + offset] {
      word |= UInt64(1) << UInt64(offset)
    }
    out.put(word, 8)
    base += 64
  }
}

/// Read one bit vector written by `encodeStateBits` for a receiver whose
/// capacity is already known. Padding bits must be zero; anything else is
/// foreign state, not a benign trailing detail.
func decodeStateBits(expectedCount: Int, from input: inout StateReader) -> [Bool]? {
  guard expectedCount >= 0 else { return nil }
  var bits: [Bool] = []
  bits.reserveCapacity(expectedCount)
  let words = (expectedCount + 63) / 64
  for wordIndex in 0..<words {
    let word = input.take(8)
    let used = min(64, expectedCount - wordIndex * 64)
    if used < 64, word >> UInt64(used) != 0 { return nil }
    for offset in 0..<used { bits.append(word & (UInt64(1) << UInt64(offset)) != 0) }
  }
  return input.failed ? nil : bits
}

/// One split queue's position, as its device model holds it.
struct QueueState {
  var nextAvail: UInt64
  var nextUsed: UInt64
  var broken: Bool
}

/// The pumps of a device model's queues: per queue, whether it is pinned and
/// where it stands. Positions are 16 bits because queue indices are 16-bit
/// modulo positions.
func encodeQueues(_ pumps: [QueuePump?], master: Bool) -> [UInt8] {
  var out = StateWriter()
  out.put(master)
  out.put(UInt64(pumps.count), 2)
  for pump in pumps {
    out.put(pump != nil)
    out.put(pump?.nextAvail ?? 0, 2)
    out.put(pump?.nextUsed ?? 0, 2)
    out.put(pump?.broken ?? false)
  }
  return out.bytes
}

/// The bus-master bit exists both in PCI configuration space and in the
/// host-facing device model. A stopped state is reachable only when both
/// copies agree; when a model is used outside a function there is no second
/// copy to check.
func stoppedMasterMatches(_ master: Bool, function: VirtioPCIFunction?) -> Bool {
  function.map { $0.master == master } ?? true
}

/// Nil unless the record is whole and names exactly `count` queues, each
/// pinned exactly when the transport has it enabled.
func decodeQueues(_ bytes: [UInt8], count: Int, layouts: [SplitQueueLayout])
  -> (master: Bool, queues: [QueueState?])?
{
  var input = StateReader(bytes)
  let master = input.flag()
  guard Int(input.take(2)) == count, layouts.count >= count else { return nil }
  var queues: [QueueState?] = []
  for index in 0..<count {
    let present = input.flag()
    let state = QueueState(nextAvail: input.take(2), nextUsed: input.take(2), broken: input.flag())
    guard present == layouts[index].enabled else { return nil }
    queues.append(present ? state : nil)
  }
  return input.finished ? (master, queues) : nil
}


extension GuestMSIX {
  func encodeState(into out: inout StateWriter) {
    out.put(enabled)
    out.put(functionMasked)
    out.put(UInt64(count), 2)
    for index in 0..<count {
      out.put(UInt64(readTable(offset: index * 16)!) | UInt64(readTable(offset: index * 16 + 4)!) << 32, 8)
      out.put(UInt64(readTable(offset: index * 16 + 8)!), 4)
      out.put(readTable(offset: index * 16 + 12)! & 1 != 0)
      out.put(readPending(word: index / 64)! >> UInt64(index % 64) & 1 != 0)
    }
  }
}

extension VirtioPCIFunction {
  /// The function's stopped state: its configuration space, MSI-X table,
  /// virtio transport and its device model's queues. Nil when the device
  /// model cannot give its state (it is not one that can be snapshotted).
  public func stoppedState() -> [UInt8]? {
    guard let model = modelState() else { return nil }
    var out = StateWriter()
    out.put(1, 1)
    encodeTransport(into: &out)
    out.put(counted: model)
    return out.bytes
  }

  /// Install a record `stoppedState` produced into this function, which
  /// has not been touched by a guest. False, with the function as it
  /// was and its device model reset, when the record is not one this
  /// function could have produced.
  public func restoreStoppedState(_ bytes: [UInt8]) -> Bool {
    var input = StateReader(bytes)
    let before = transportState
    guard input.take(1) == 1, decodeTransport(from: &input) else { return false }
    let model = input.counted()
    guard input.finished, restoreModel(model) else {
      abandonRestore(to: before)
      return false
    }
    return true
  }
}
