import TarwinFsWire
import TarwinIPC

public typealias FsRecord = TarwinFsWire.FsRecord
public typealias FsOp = TarwinFsWire.FsOp

/// Byte count meaning of an A.5 successful reply. Output-producing
/// operations are bounded by their output share; writes report consumed
/// input bytes and are bounded by the input share. Other operations report zero.
func fsProducedLimit(_ record: FsRecord) -> UInt32 {
  if record.op == .write { return record.inputBytes }
  return fsOperationShape(record.op).producesOutput ? record.outputBytes : 0
}

public struct VolumeNode: Equatable {
  public let volume: UInt64
  public let node: UInt64

  public init(volume: UInt64, node: UInt64) {
    self.volume = volume
    self.node = node
  }
}
/// Encode one request into caller-owned memory without heap allocation.
/// This is the kernel spelling of the wire helper; the array convenience is
/// hosted-only because Swift arrays allocate implicitly.
@discardableResult
// Invariant: slot and share storage is pinned and live; record, slot and byte indices are checked.
public func fsEncodeRequest(_ r: FsRecord, into output: UnsafeMutableBufferPointer<UInt8>) -> Bool {
  guard output.count == 64 else { return false }
  let record = r.record()
  for i in 0..<64 {
    unsafe output[i] = UInt8(truncatingIfNeeded: record.words[i / 4] >> ((i % 4) * 8))
  }
  return true
}

#if !hasFeature(Embedded)
// Invariant: slot and share storage is pinned and live; record, slot and byte indices are checked.
public func fsRequestBytes(_ r: FsRecord) -> [UInt8] {
  var output = [UInt8](repeating: 0, count: 64)
  let encoded = output.withUnsafeMutableBufferPointer { unsafe fsEncodeRequest(r, into: $0) }
  return encoded ? output : []
}
#endif
/// Private, normalized range from the VM share resolver. Views of the same
/// bytes must resolve to the same backing ID and backing-relative offsets.
public struct FsShare: Equatable {
  public let volume: UInt64, id: UInt64, backing: UInt64, offset: UInt64
  public let length: UInt32, writable: Bool
  public init(
    volume: UInt64, id: UInt64, backing: UInt64, offset: UInt64, length: UInt32, writable: Bool
  ) {
    self.volume = volume
    self.id = id
    self.backing = backing
    self.offset = offset
    self.length = length
    self.writable = writable
  }
  fileprivate func overlaps(_ other: FsShare?) -> Bool {
    guard let other else { return false }
    if id == other.id { return true }
    guard backing == other.backing else { return false }
    if offset <= other.offset { return other.offset - offset < UInt64(length) }
    return offset - other.offset < UInt64(other.length)
  }
}
/// One caller-pinned pending-request slot. A nil record is empty; live
/// requests are compacted into slots `0..<live`, so beginning after a full
/// publication can never allocate or fail for lack of kernel storage.
public struct FsPendingSlot {
  var record: FsRecord?
  var source: FsShare?
  var destination: FsShare?
  public init() {}
  var used: Bool { record != nil }
  mutating func clear() { self = FsPendingSlot() }
  func conflicts(_ share: FsShare?) -> Bool {
    guard let share else { return false }
    return share.overlaps(source) || share.overlaps(destination)
  }
}

@safe
public struct FsChannel: ~Copyable {
  public let volume: UInt64
  public let epoch: UInt64
  // Invariant: slot and share storage is pinned and live; record, slot and byte indices are checked.
  public var limit: Int { unsafe slots.count }
  public internal(set) var last: UInt64 = 0
  public internal(set) var live: Int = 0
  private let slots: UnsafeMutableBufferPointer<FsPendingSlot>
  public internal(set) var disconnected: Bool = false

  // Invariant: slot and share storage is pinned and live; record, slot and byte indices are checked.
  func pendingRecord(_ id: UInt64) -> FsRecord? {
    for i in 0..<live where unsafe slots[i].record?.id == id { return unsafe slots[i].record }
    return nil
  }

  // The caller has resolved Node rights for this operation. All Memory
  // grants are kernel-created, server-local, request-exclusive and exact
  // ranges. The VM keeps the resolved backing identity stable until revoke.
  // Invariant: slot and share storage is pinned and live; record, slot and byte indices are checked.
  public mutating func begin(
    _ op: FsOp, _ primary: VolumeNode, _ secondary: VolumeNode, _ offset: UInt64, _ input: UInt64,
    _ inBytes: UInt32, _ output: UInt64, _ outBytes: UInt32,
    _ resolveShare: (UInt64) -> FsShare?, _ publish: (FsRecord) -> Bool
  ) -> Bool {
    if volume == 0 || epoch == 0 || disconnected || live >= limit || last == 0xffff_ffff_ffff_ffff
      || primary.volume != volume
      || primary.node == 0
    {
      return false
    }
    if op == .rename || op == .link || op == .clone {
      if secondary.node == 0 || secondary.volume != volume { return false }
    } else if secondary.node != 0 {
      return false
    }
    let prospective = FsRecord(
      op: op, id: last &+ 1, node: primary.node, other: secondary.node,
      offset: offset, input: input, output: output, inputBytes: inBytes, outputBytes: outBytes)
    guard fsRequestShapeValid(prospective),
      (input == 0) == (inBytes == 0),
      (output == 0) == (outBytes == 0),
      input == 0 || input != output
    else { return false }
    if op == .read && outBytes > 0 && UInt64(outBytes - 1) > .max - offset { return false }
    if op == .write && inBytes > 0 && offset != .max && UInt64(inBytes - 1) > .max - offset {
      return false
    }
    func checked(_ id: UInt64, _ len: UInt32, _ writable: Bool) -> FsShare? {
      guard id != 0, let s = resolveShare(id), s.id == id, s.volume == volume, s.backing != 0,
        s.writable == writable, s.length == len, len != 0, UInt64(len - 1) <= .max - s.offset
      else { return nil }
      return s
    }
    let source = checked(input, inBytes, false)
    let destination = checked(output, outBytes, true)
    guard input == 0 || source != nil, output == 0 || destination != nil,
      source?.overlaps(destination) != true
    else { return false }
    for i in 0..<live where unsafe slots[i].conflicts(source) || slots[i].conflicts(destination) {
      return false
    }
    let record = FsRecord(
      op: op, id: last + 1, node: primary.node, other: secondary.node,
      offset: offset, input: input, output: output, inputBytes: inBytes, outputBytes: outBytes)
    if !publish(record) { return false }
    unsafe slots[live].record = record
    unsafe slots[live].source = source
    unsafe slots[live].destination = destination
    live += 1
    last += 1
    return true
  }

  // revoke removes access synchronously before the cache exposes bytes.
  // Invariant: slot and share storage is pinned and live; record, slot and byte indices are checked.
  public mutating func finish(
    _ sourceEpoch: UInt64, _ id: UInt64, _ produced: UInt32, _ revoke: (FsRecord) -> Bool
  ) -> Bool {
    if disconnected || sourceEpoch != epoch || id == 0 { return false }
    for i in 0..<live {
      guard let p = unsafe slots[i].record else { return false }
      if p.id == id {
        if produced > fsProducedLimit(p) || !revoke(p) { return false }
        unsafe slots[i] = slots[live - 1]
        unsafe slots[live - 1].clear()
        live -= 1
        return true
      }
    }
    return false
  }

  // Invariant: slot and share storage is pinned and live; record, slot and byte indices are checked.
  public mutating func disconnect(_ revoke: (FsRecord) -> Bool, _ failPending: (UInt64) -> Void)
    -> Bool
  {
    disconnected = true
    while live > 0 {
      // Invariant: slot and share storage is pinned and live; record, slot and byte indices are checked.
      guard let p = unsafe slots[live - 1].record else { return false }
      if !revoke(p) { return false }
      // Invariant: slot and share storage is pinned and live; record, slot and byte indices are checked.
      unsafe slots[live - 1].clear()
      live -= 1
      failPending(p.id)
    }
    return true
  }

  /// The slot storage must already be initialized, empty and pinned by the
  /// mount owner for the channel's entire lifetime. Its count is the maximum
  /// outstanding server operations.
  // Invariant: slot and share storage is pinned and live; record, slot and byte indices are checked.
  @unsafe public init?(volume: UInt64, epoch: UInt64, slots: UnsafeMutableBufferPointer<FsPendingSlot>) {
    guard volume != 0, epoch != 0, (1...65_536).contains(slots.count) else { return nil }
    for i in 0..<slots.count where unsafe slots[i].used { return nil }
    self.volume = volume
    self.epoch = epoch
    unsafe self.slots = slots
  }
}
