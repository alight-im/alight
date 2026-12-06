import Synchronization

// §27.2 rule 2 instruction-meter boot evidence. The architecture owns the
// counter reservation itself; this fixed bitset owns the kernel-wide fact of
// which CPUs have completed that reservation. Probe attachment queries this
// evidence before copying or authenticating an image, because a meter that is
// absent and reads zero twice would make the signed instruction bound
// vacuous.

/// The outcome of one bounded boot arming pass.
public enum ProbeInstructionMeterArmResult: Equatable, Sendable {
  /// Every CPU in the population is armed. `newlyArmed` counts CPUs whose
  /// architecture operation ran in this pass; a retry after a partial failure
  /// does not run the operation again for CPUs already recorded.
  case armed(newlyArmed: UInt64)
  /// `cpu` is the first CPU whose architecture operation refused. Earlier
  /// CPUs that succeeded remain recorded, so a later retry resumes exactly
  /// at the missing evidence rather than rearming hardware.
  case refused(cpu: UInt64, newlyArmed: UInt64)
}

/// Fixed boot storage recording which CPUs have an exact kernel-mode
/// retired-instruction meter reserved for probe execution. Meters are
/// boot-persistent: bits are never cleared, and there is deliberately no
/// disarm operation. Storage is pinned by the kernel boot allocator; the
/// object allocates and owns no memory.
///
/// The type does not read performance counters itself. An architecture port
/// performs the hardware reservation and either records that exact completed
/// fact with `recordArmed(cpu:)` or supplies the reservation operation to
/// `armAll`. Attachment then queries `armed(cpus:)`, whose cost depends only
/// on the fixed CPU population, never on the number of probes or hooks.
@safe
public struct ProbeInstructionMeters: ~Copyable, @unchecked Sendable {
  /// The exact CPU population represented by this bitset.
  public let cpus: UInt64
  private let words: UnsafeMutablePointer<Atomic<UInt64>>
  private let wordCount: Int

  /// Number of 64-bit evidence words needed for `cpus`.
  public static func wordCount(cpus: UInt64) -> UInt64? {
    guard cpus != 0 else { return nil }
    return (cpus - 1) / 64 + 1
  }

  /// Bytes of pinned storage `ProbeInstructionMeters` needs for `cpus`, or
  /// nil when the population or its storage arithmetic cannot be represented.
  public static func storageBytes(cpus: UInt64) -> UInt64? {
    guard let words = wordCount(cpus: cpus) else { return nil }
    let stride = UInt64(MemoryLayout<Atomic<UInt64>>.stride)
    let (bytes, overflow) = words.multipliedReportingOverflow(by: stride)
    return overflow ? nil : bytes
  }

  /// Initialize the meter-evidence bitset over pinned storage. The storage
  /// must be aligned for an atomic word and at least `storageBytes(cpus:)`;
  /// every word is zeroed as not-armed before the object exists. `storage`
  /// outlives the object and is never used for another purpose.
  // Invariant: The caller's pin and exclusivity promises, taken once.
  @_semantics("tarwin.context.any")
  public init?(storage: UnsafeMutableRawBufferPointer, cpus: UInt64) {
    guard let count64 = Self.wordCount(cpus: cpus),
      let bytes = Self.storageBytes(cpus: cpus),
      bytes <= UInt64(storage.count), count64 <= UInt64(Int.max),
      let base = storage.baseAddress,
      UInt(bitPattern: base) % UInt(MemoryLayout<Atomic<UInt64>>.alignment) == 0
    else { return nil }
    let count = Int(count64)
    let typed = unsafe base.bindMemory(to: Atomic<UInt64>.self, capacity: count)
    var index = 0
    while index < count {
      unsafe typed.advanced(by: index).initialize(to: Atomic(0))
      index += 1
    }
    self.cpus = cpus
    unsafe self.words = typed
    self.wordCount = count
  }

  @inline(__always)
  private func bit(for cpu: UInt64) -> (word: Int, mask: UInt64)? {
    guard cpu < cpus else { return nil }
    return (Int(cpu / 64), UInt64(1) << (cpu % 64))
  }

  /// Whether `cpu`'s meter reservation has been recorded. Out-of-population
  /// CPUs are false rather than aliases of another word.
  public func armed(cpu: UInt64) -> Bool {
    guard let location = bit(for: cpu) else { return false }
    let word = unsafe words.advanced(by: location.word)
    return unsafe word.pointee.load(ordering: .acquiring) & location.mask != 0
  }

  /// Whether every CPU below `population` has recorded meter evidence. The
  /// answer is false when `population` exceeds this object's exact population;
  /// attach integration validates equality at boot, while this bounded query
  /// remains total for diagnostic callers.
  public func armed(cpus population: UInt64) -> Bool {
    guard population != 0, population <= cpus else { return false }
    var cpu: UInt64 = 0
    while cpu < population {
      guard armed(cpu: cpu) else { return false }
      cpu &+= 1
    }
    return true
  }

  /// Record that the architecture completed `cpu`'s boot-persistent meter
  /// reservation. True means this call changed the evidence; false means the
  /// CPU is outside the population or was already recorded. The architecture
  /// must call this only after the counter really cannot be reassigned for
  /// the rest of the boot.
  @discardableResult
  public func recordArmed(cpu: UInt64) -> Bool {
    guard let location = bit(for: cpu) else { return false }
    let word = unsafe words.advanced(by: location.word)
    while true {
      let old = unsafe word.pointee.load(ordering: .relaxed)
      if old & location.mask != 0 { return false }
      let exchanged = unsafe word.pointee.compareExchange(
        expected: old, desired: old | location.mask, ordering: .sequentiallyConsistent
      ).exchanged
      if exchanged { return true }
    }
  }

  /// Run the architecture's reservation operation for every CPU whose meter
  /// is not already recorded. The operation is invoked at most once for each
  /// CPU across all calls: a refusal stops the pass, a retry skips earlier
  /// successes, and success is recorded only after the operation returns
  /// true. This is a boot operation and must complete before probe attach is
  /// exposed to system calls.
  public func armAll(_ operation: (UInt64) -> Bool) -> ProbeInstructionMeterArmResult {
    var cpu: UInt64 = 0
    var newly: UInt64 = 0
    while cpu < cpus {
      if !armed(cpu: cpu) {
        guard operation(cpu) else {
          return .refused(cpu: cpu, newlyArmed: newly)
        }
        _ = recordArmed(cpu: cpu)
        newly &+= 1
      }
      cpu &+= 1
    }
    return .armed(newlyArmed: newly)
  }
}

/// One checked boot-memory layout for probe instruction-meter evidence.
/// Unlike the probe-object tables its capacity comes only from the CPU
/// population, so keeping the arithmetic explicit prevents a kernel from
/// accidentally deriving meter storage from the number of probe slots.
@safe
public struct ProbeInstructionMeterStorageLayout: Sendable {
  public let cpus: UInt64
  public let totalBytes: Int

  /// Compute the page-rounded pinned extent for `cpus`, or nil when the
  /// population or arithmetic cannot be represented.
  public init?(cpus: UInt64) {
    guard let bytes = ProbeInstructionMeters.storageBytes(cpus: cpus) else { return nil }
    let page = UInt64(4096)
    let rounded = bytes <= UInt64.max - (page - 1)
      ? (bytes + page - 1) & ~(page - 1)
      : UInt64.max
    guard rounded != UInt64.max, rounded <= UInt64(Int.max) else { return nil }
    self.cpus = cpus
    self.totalBytes = Int(rounded)
  }

  /// Whether `storage` is page aligned and large enough for the evidence.
  public func valid(storage: UnsafeMutableRawBufferPointer) -> Bool {
    guard let base = storage.baseAddress else { return false }
    return UInt(bitPattern: base) % 4096 == 0 && storage.count >= totalBytes
  }

  private static func rangesDisjoint(
    _ first: UInt, _ firstBytes: Int, _ second: UInt, _ secondBytes: Int
  ) -> Bool {
    guard firstBytes > 0, secondBytes > 0,
      first <= UInt.max - UInt(firstBytes), second <= UInt.max - UInt(secondBytes)
    else { return false }
    return first + UInt(firstBytes) <= second || second + UInt(secondBytes) <= first
  }

  /// Initialize the meter-evidence object over this layout's storage when
  /// the object location is naturally aligned and disjoint from every backing
  /// byte. False initializes nothing. Ownership of both extents remains with
  /// the boot allocator.
  // Invariant: The caller's pin and initialization promises, taken once.
  @_semantics("tarwin.context.any")
  public func install(
    storage: UnsafeMutableRawBufferPointer,
    metersAt meters: UnsafeMutablePointer<ProbeInstructionMeters>
  ) -> UnsafeMutablePointer<ProbeInstructionMeters>? {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    let storageStart = UInt(bitPattern: base)
    let objectStart = UInt(bitPattern: meters)
    guard objectStart % UInt(MemoryLayout<ProbeInstructionMeters>.alignment) == 0,
      Self.rangesDisjoint(
        storageStart, storage.count, objectStart,
        MemoryLayout<ProbeInstructionMeters>.size),
      let value = unsafe ProbeInstructionMeters(storage: storage, cpus: cpus)
    else { return nil }
    unsafe meters.initialize(to: value)
    return unsafe meters
  }
}
