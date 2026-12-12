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
/// `armAll`. Attachment then queries `armed(cpus:)` through the monotone
/// armed count in constant time: the fast path never scans CPU words, probe
/// history or hook state. That answer is exact only for the population this
/// object represents; smaller or larger populations are refusal evidence, not
/// prefix projections. Individual CPU evidence remains available through
/// `armed(cpu:)` for boot diagnostics.
@safe
public struct ProbeInstructionMeters: ~Copyable, @unchecked Sendable {
  /// The exact CPU population represented by this bitset.
  public let cpus: UInt64
  private let words: UnsafeMutablePointer<Atomic<UInt64>>
  private let armedCount: UnsafeMutablePointer<Atomic<UInt64>>

  /// Number of 64-bit evidence words needed for `cpus`.
  public static func wordCount(cpus: UInt64) -> UInt64? {
    guard cpus != 0 else { return nil }
    return (cpus - 1) / 64 + 1
  }

  /// Bytes of pinned storage `ProbeInstructionMeters` needs for `cpus`, or
  /// nil when the population or its storage arithmetic cannot be represented.
  /// The final word is the monotone count used by admission queries; the
  /// preceding words are per-CPU evidence bits.
  public static func storageBytes(cpus: UInt64) -> UInt64? {
    guard let words = wordCount(cpus: cpus) else { return nil }
    let stride = UInt64(MemoryLayout<Atomic<UInt64>>.stride)
    let (allWords, overflow) = words.addingReportingOverflow(1)
    guard !overflow else { return nil }
    let (bytes, multiplicationOverflow) = allWords.multipliedReportingOverflow(by: stride)
    return multiplicationOverflow ? nil : bytes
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
    let typed = unsafe base.bindMemory(to: Atomic<UInt64>.self, capacity: count + 1)
    var index = 0
    while index < count {
      unsafe typed.advanced(by: index).initialize(to: Atomic(0))
      index += 1
    }
    unsafe typed.advanced(by: count).initialize(to: Atomic(0))
    self.cpus = cpus
    unsafe self.words = typed
    unsafe self.armedCount = typed.advanced(by: count)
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

  /// Whether every CPU in this object's exact population has recorded meter
  /// evidence. A different population is false rather than a prefix query:
  /// this bitset is composition evidence for exactly one population. While
  /// the count is incomplete it carries no proof about which CPUs are armed,
  /// and even a completed count is evidence for this composition rather than
  /// authority to answer for another population. Because bits are never
  /// cleared and each successfully recorded CPU is unique, the count
  /// comparison is the complete exact-population answer. The query is two
  /// loads and comparisons, independent of CPU, probe, hook or attachment
  /// population.
  /// While concurrent boot arming is still publishing count increments a
  /// query may fail closed; once `recordArmed` has returned for every CPU the
  /// answer is exact.
  public func armed(cpus population: UInt64) -> Bool {
    guard population == cpus else { return false }
    return unsafe armedCount.pointee.load(ordering: .acquiring) == population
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
      if exchanged {
        unsafe armedCount.pointee.wrappingAdd(1, ordering: .sequentiallyConsistent)
        return true
      }
    }
  }

  /// Run the architecture's reservation operation for every CPU whose meter
  /// is not already recorded. A CPU whose reservation has been recorded is
  /// never operated on again: a refusal stops the pass, a retry skips earlier
  /// successes and resumes exactly at the missing evidence, and success is
  /// recorded only after the operation returns true. This is a boot operation
  /// and must complete before probe attach is exposed to system calls.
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

/// Read the current kernel-mode retired-instruction counter of `cpu` from
/// pinned architecture state. The owner may be nil when the architecture's
/// counter interface is global; when it is present it names boot-pinned state
/// that outlives the probe composition. The function performs no allocation,
/// sleeping or I/O and its cost is independent of the CPU, probe, hook and
/// attachment populations.
public typealias ProbeInstructionMeterReader =
  @convention(c) (UnsafeRawPointer?, UInt64) -> UInt64

/// The architecture counter source bound to exact probe meter evidence.
/// `ProbeInstructionMeters` proves which CPUs have boot-persistent counter
/// reservations; this value is the missing execution half of that evidence.
/// It lets probe integration use the architecture's real per-CPU counter
/// rather than an uncontrolled closure while keeping counter ownership and
/// register programming in the architecture port.
///
/// A read is exposed only for a CPU whose reservation has been recorded.
/// Because meter evidence is monotone and never disarmed, a successful first
/// read before a hook hit means both meter samples inside that hit are valid
/// for the same CPU. Mis-cpu or unarmed reads are nil rather than zero so a
/// zero hardware reading can never be mistaken for enforcement evidence.
@safe
public struct ProbeInstructionMeterSource: @unchecked Sendable {
  /// The exact CPU population of the bound evidence object.
  public let cpus: UInt64
  /// The pinned meter-evidence object whose bits gate counter reads.
  public let evidence: UnsafePointer<ProbeInstructionMeters>
  @usableFromInline let owner: UnsafeRawPointer?
  @usableFromInline let reader: ProbeInstructionMeterReader

  /// Bind `reader` to the pinned meter evidence. `evidence` and `owner` must
  /// outlive every hook hit that uses this source. The initializer performs
  /// no hardware operation and does not mark any CPU armed.
  // Invariant: The caller's lifetime promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    evidence: UnsafePointer<ProbeInstructionMeters>, owner: UnsafeRawPointer?,
    reader: ProbeInstructionMeterReader
  ) {
    unsafe self.cpus = evidence.pointee.cpus
    unsafe self.evidence = evidence
    unsafe self.owner = owner
    unsafe self.reader = reader
  }

  /// Whether this source names exactly `other` as its evidence object.
  @inlinable @inline(__always)
  public func hasEvidence(_ other: UnsafePointer<ProbeInstructionMeters>) -> Bool {
    unsafe evidence == other
  }

  /// Whether `cpu` has recorded boot-persistent meter evidence.
  @inlinable @inline(__always)
  public func armed(cpu: UInt64) -> Bool {
    guard cpu < cpus else { return false }
    return unsafe evidence.pointee.armed(cpu: cpu)
  }

  /// Whether every CPU in this exact population has recorded evidence. This
  /// is the constant-time admission query of `ProbeInstructionMeters`; the
  /// population copied at initialization is the only population the answer
  /// can prove, so partial or mismatched evidence remains false.
  @inlinable @inline(__always)
  public var admissionArmed: Bool {
    unsafe evidence.pointee.armed(cpus: cpus)
  }

  /// Read `cpu`'s current kernel-mode retired-instruction counter, or nil
  /// when the CPU is outside this population or its reservation has not been
  /// recorded. The value is opaque except for differences between two reads
  /// on the same CPU; architectures may wrap their hardware counter and use
  /// the widening rule documented by their counter package.
  @inlinable @inline(__always)
  public func read(cpu: UInt64) -> UInt64? {
    guard armed(cpu: cpu) else { return nil }
    return unsafe reader(owner, cpu)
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
