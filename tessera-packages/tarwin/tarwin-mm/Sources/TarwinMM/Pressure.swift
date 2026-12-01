// Resource accounting saturates rather than wrapping below the limit.
// The caller takes a consistent snapshot under the job accounting lock.
func addCharge(_ a: UInt64, b: UInt64) -> UInt64 {
  if b > UInt64(0xffff_ffff_ffff_ffff) - a { return 0xffff_ffff_ffff_ffff }
  return a + b
}

public func footprint(
  _ residentPrivate: UInt64, compressedStored: UInt64, gpu: UInt64, kernel: UInt64
) -> UInt64 {
  return addCharge(addCharge(residentPrivate, b: compressedStored), b: addCharge(gpu, b: kernel))
}

// Band 0 = cached and least protected; 1 suspended, 2 background,
// 3 audio/media, 4 visible, 5 foreground, 6 system-critical. koid zero
// denotes no candidate. This numeric order is the job-band contract shared
// with tarwin-task: lower bands are reclaimed and terminated first.
public struct PressureCandidate {
  public internal(set) var koid: UInt64
  public internal(set) var band: UInt8
  public internal(set) var bytes: UInt64

  public init(koid: UInt64, band: UInt8, bytes: UInt64) {
    self.koid = koid
    self.band = band
    self.bytes = bytes
  }
}

public func noCandidate() -> PressureCandidate {
  return PressureCandidate(koid: 0, band: 0, bytes: 0)
}

// Run only after reclamation fails. A caller finding no eligible process
// diagnoses the configuration instead of killing a system-critical service.
public func selectVictim(_ best: PressureCandidate, next: PressureCandidate) -> PressureCandidate {
  if next.koid == 0 || next.band >= 6 { return best }
  if best.koid == 0 || next.band < best.band { return next }
  if next.band == best.band
    && (next.bytes > best.bytes || (next.bytes == best.bytes && next.koid < best.koid))
  {
    return next
  }
  return best
}

public func exceedsFootprint(_ band: UInt8, bytes: UInt64, limit: UInt64) -> Bool {
  return band < 6 && bytes > limit
}

// Object-locked purge epoch. noteDiscard is called only after actually
// unmapping and releasing an unpinned volatile page. Multiple losses in
// an epoch cause one "contents lost" at the next nonvolatile transition.
public struct PurgeState {
  public internal(set) var isVolatile: Bool
  public internal(set) var lost: Bool

  public init(isVolatile: Bool, lost: Bool) {
    self.isVolatile = isVolatile
    self.lost = lost
  }
}

public func makeVolatile(_ state: inout PurgeState) { state.isVolatile = true }
public func mayDiscard(_ state: PurgeState, pinCount: UInt64) -> Bool {
  return state.isVolatile && pinCount == 0
}
public func noteDiscard(_ state: inout PurgeState) { if state.isVolatile { state.lost = true } }
public func makeNonvolatile(_ state: inout PurgeState) -> Bool {
  let survived = !state.lost
  state.isVolatile = false
  state.lost = false
  return survived
}

public enum MemoryPressureLevel: UInt8, Equatable, Sendable {
  case warning = 1
  case critical = 2
}

/// Delivery order for one pressure level: cached first, then suspended,
/// background, audio/media, visible and foreground. System-critical processes
/// are outside pressure signalling. The level travels with the notice; this
/// ordering is the kernel-side normative part, while LibTessera performs the
/// user-space delivery.
public func pressureSignalRank(_ band: UInt8) -> UInt8? {
  guard band < 6 else { return nil }
  return band
}

public enum JetsamReason: UInt8, Equatable, Sendable {
  case memoryPressure = 1
  case footprintLimit = 2
}

public enum JetsamAction: Equatable, Sendable {
  case none
  case terminate(UInt64)
  case panicMisconfigured
}

/// Called only after purge/compression/swap reclamation has failed to keep
/// free memory above the critical threshold. System-critical candidates are
/// invisible to selectVictim; therefore no victim at the critical threshold
/// means the memory configuration itself is impossible and must panic.
public func jetsamAction(
  freeMemory: UInt64, criticalThreshold: UInt64, victim: PressureCandidate
) -> JetsamAction {
  guard freeMemory <= criticalThreshold else { return .none }
  if victim.koid != 0 { return .terminate(victim.koid) }
  return .panicMisconfigured
}

public struct JetsamEvent: Equatable, Sendable {
  public internal(set) var serial: UInt64
  public internal(set) var koid: UInt64
  public internal(set) var band: UInt8
  public internal(set) var bytes: UInt64
  public internal(set) var reason: JetsamReason

  public init() {
    serial = 0
    koid = 0
    band = 0
    bytes = 0
    reason = .memoryPressure
  }
}

/// Bounded caller-owned jetsam evidence. Serials are monotonic and never
/// rewritten when the table fills; failure to record is explicit rather than
/// destroying older evidence.
public struct JetsamEventLedger: ~Copyable {
  private let entries: UnsafeMutableBufferPointer<JetsamEvent>
  private var used = 0
  private var nextSerial: UInt64 = 1

  public init(entries: UnsafeMutableBufferPointer<JetsamEvent>) {
    for i in entries.indices { entries[i] = JetsamEvent() }
    self.entries = entries
  }

  public mutating func record(
    koid: UInt64, band: UInt8, bytes: UInt64, reason: JetsamReason
  ) -> UInt64? {
    guard koid != 0, band < 6, used < entries.count, nextSerial != 0
    else { return nil }
    let serial = nextSerial
    entries[used].serial = serial
    entries[used].koid = koid
    entries[used].band = band
    entries[used].bytes = bytes
    entries[used].reason = reason
    used += 1
    nextSerial = serial == .max ? 0 : serial + 1
    return serial
  }

  public borrowing func event(_ serial: UInt64) -> JetsamEvent? {
    for i in 0..<used where entries[i].serial == serial { return entries[i] }
    return nil
  }

  public borrowing func count() -> Int { used }
}

public enum ReclaimMechanism: UInt8, Equatable, Sendable {
  case purgeVolatile = 0
  case compress = 1
  case swap = 2
  case exhausted = 3
}

/// §13.10.3 reclamation order: purging first, then compression, then swap
/// where the device class allows it. `exhausted` is the exact precondition
/// for jetsam escalation; the caller must not skip ahead while an earlier
/// mechanism can still reclaim memory.
public func reclaimMechanism(
  volatileAvailable: Bool, compressibleAvailable: Bool, swappableAvailable: Bool,
  device: SwapDeviceClass
) -> ReclaimMechanism {
  if volatileAvailable { return .purgeVolatile }
  if compressibleAvailable { return .compress }
  if swappableAvailable && swapAllowed(device) { return .swap }
  return .exhausted
}
