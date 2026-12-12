// Precondition: configure one pump for each validated, pinned split queue.
// The acquire/publish callbacks operate on that queue's guest pages only. A
// backend returns after I/O is complete; a failed operation with a virtio status
// still returns its used length. A transport failure instead breaks the queue.
public enum PumpResult { case drained, progress, reschedule, waiting, broken }
public enum QueueTransfer: Equatable { case complete(UInt64), waitForHost, invalid }
public struct QueuePump {
  public let slots: Int
  public internal(set) var nextAvail: UInt64 = 0
  public internal(set) var nextUsed: UInt64 = 0
  public internal(set) var broken: Bool = false
  /// The validated chain head retained behind definite host backpressure.
  /// Neither index has advanced, so the driver still owns the memory; keeping
  /// the decoded chain makes the retry the same chain rather than whatever a
  /// racing or malicious driver wrote over its descriptors meanwhile.
  private var waitingHead: UInt64?
  private var waitingSegments: [Segment]?

  /// The retained chain a device must include in its stopped state when its
  /// transfer ownership is pre-transfer. Nil once the chain completed or was
  /// cancelled by reset. These are module-internal facts: a caller may restore
  /// them only into the same validated queue construction.
  var stoppedWaitingHead: UInt64? { waitingHead }
  var stoppedWaitingSegments: [Segment]? { waitingSegments }

  /// Install the retained chain of a stopped-state record. The device model
  /// validates the shape for its own transfer profile before calling this;
  /// the pump checks only that the head can belong to this queue and that no
  /// other retention exists.
  mutating func restoreStoppedWaiting(head: UInt64, segments: [Segment]) -> Bool {
    guard waitingHead == nil, waitingSegments == nil, !segments.isEmpty,
      slots > 0, head < UInt64(slots)
    else { return false }
    waitingHead = head
    waitingSegments = segments
    return true
  }

  public init(slots: Int) {
    self.slots = slots
  }

  public mutating func serviceOne(
    _ ram: GuestAperture,
    _ acquireAvailable: () -> UInt64, _ readHead: (UInt64) -> UInt64,
    _ snapshotTable: () -> [UInt8],
    _ execute: ([Segment]) -> UInt64,
    _ writeUsed: (UInt64, UInt64, UInt64) -> Void, _ releaseUsed: (UInt64) -> Void
  ) -> PumpResult {
    let n = slots
    return serviceOne(
      acquireAvailable, readHead, { descriptorChain(snapshotTable(), n, $0, ram) },
      { .complete(execute($0)) }, writeUsed, releaseUsed)
  }

  mutating func serviceOne(
    _ acquireAvailable: () -> UInt64, _ readHead: (UInt64) -> UInt64,
    _ decode: (Int) -> Result<[Segment], QueueError>, _ execute: ([Segment]) -> QueueTransfer,
    _ writeUsed: (UInt64, UInt64, UInt64) -> Void, _ releaseUsed: (UInt64) -> Void
  ) -> PumpResult {
    if broken { return .broken }
    let head: UInt64
    let segments: [Segment]
    if let retainedHead = waitingHead, let retainedSegments = waitingSegments {
      head = retainedHead
      segments = retainedSegments
    } else {
      let available = acquireAvailable()
      if slots < 1 || slots > 32768 || (Int(slots) & (Int(slots) - 1)) != 0 || available > 65535 {
        broken = true
        return .broken
      }
      let pending = (65536 + available - nextAvail) & 65535
      if pending == 0 { return .drained }
      if pending > UInt64(slots) {
        broken = true
        return .broken
      }
      head = readHead(nextAvail % UInt64(slots))
      if head >= UInt64(slots) {
        broken = true
        return .broken
      }
      switch decode(Int(head)) {
      case .success(let decoded): segments = decoded
      case .failure:
        broken = true
        return .broken
      }
    }
    var maxUsed: UInt64 = 0
    for s in segments { if s.writable { maxUsed += s.length } }
    let used: UInt64
    switch execute(segments) {
    case .complete(let length):
      used = length
      waitingHead = nil
      waitingSegments = nil
    case .waitForHost:
      waitingHead = head
      waitingSegments = segments
      return .waiting
    case .invalid:
      waitingHead = nil
      waitingSegments = nil
      broken = true
      return .broken
    }
    if used > maxUsed || used > 0xffff_ffff {
      broken = true
      return .broken
    }
    writeUsed(nextUsed % UInt64(slots), head, used)
    nextUsed = (nextUsed + 1) & 65535
    nextAvail = (nextAvail + 1) & 65535
    releaseUsed(nextUsed)
    return .progress
  }
}

public struct ModernVirtio {
  public let offered: UInt64
  public internal(set) var accepted: UInt64 = 0
  public internal(set) var status: UInt64 = 0

  public init(offered: UInt64) {
    self.offered = offered
  }

  public mutating func negotiate(_ bits: UInt64) -> Bool {
    if status != 3 || (bits & offered) != bits || (bits & 0x1_0000_0000) == 0 { return false }
    accepted = bits
    return true
  }
  public mutating func writeStatus(_ value: UInt64, _ drainAndReset: () -> Bool) -> Bool {
    if value == 0 {
      if !drainAndReset() { return false }
      accepted = 0
      status = 0
      return true
    }
    if value > 255 || (value & 0x70) != 0 { return false }
    // The driver first acknowledges the device, then the driver, then its features.
    let next = value & 15
    if next != 1 && next != 3 && next != 11 && next != 15 { return false }
    if (value & 2) != 0 && (status & 1) == 0 { return false }
    if (value & 8) != 0 && ((status & 2) == 0 || (accepted & 0x1_0000_0000) == 0) { return false }
    if (value & 4) != 0 && (status & 8) == 0 { return false }
    status = value
    return true
  }
  public func ready() -> Bool { return status == 15 }
}
