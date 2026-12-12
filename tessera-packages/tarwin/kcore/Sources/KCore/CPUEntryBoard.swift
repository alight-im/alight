/// Machine-independent secondary-CPU entry evidence.
///
/// Tarwin §6.7 makes a firmware start acceptance only transport evidence:
/// the authoritative online fact is the CPU's own security-first entry into
/// kernel memory. The architecture owns the PSCI, INIT-SIPI-SIPI, ACPI
/// mailbox or SBI doorbell; the composition owns the security features it
/// requires and the deadline policy. kcore owns the memory state machine
/// those implementations share: an expected CPU is admitted exactly once,
/// security evidence is published before kernel-entry evidence, entry order
/// is assigned by the arriving CPUs rather than reconstructed by the boot
/// CPU, cancellation of an expectation is exact, and an arrival outside its
/// expectation is terminal unexpected evidence rather than being ignored.
///
/// The board is fixed storage. Every logical CPU has one caller-pinned slot
/// carrying an atomic state word, one opaque security-evidence word and one
/// arrival-order word. The security word is opaque because the mandatory
/// feature set differs by architecture; the composition interprets it. The
/// control plane that calls `expect`, `cancelExpectation`, `status`, the
/// copy operations and `waitForEntries` is externally serialized — normally
/// the boot processor's secondary-startup lane — while secondary CPUs may
/// publish security and entry concurrently from interrupting or otherwise
/// nonblocking entry contexts. Expectation/cancellation races with arrival
/// are linearized by compare-exchange on the CPU's own slot: if expectation
/// wins first the arrival is valid, and if arrival wins first the slot is
/// terminal unexpected evidence.
///
/// Scans read exactly the compact expected-CPU list. Their cost follows the
/// number of processors the composition is waiting for, not the machine's
/// unused logical-CPU namespace.
@safe
public struct KernelCPUEntryBoard: ~Copyable, @unchecked Sendable {
  /// Publication phase of one CPU slot. These values are software evidence,
  /// not an architecture or composition wire encoding.
  public enum Phase: UInt8, Equatable, Sendable {
    /// No startup expectation exists for this CPU.
    case inactive = 0
    /// The control plane expects this CPU but it has published nothing.
    case expected = 1
    /// The arriving CPU owns the security-publication transition.
    case securityPublishing = 2
    /// Security evidence is visible; kernel entry has not completed.
    case securityReady = 3
    /// The arriving CPU owns the entry-order publication transition.
    case entryPublishing = 4
    /// Kernel-entry evidence and the arrival order are visible.
    case entered = 5
    /// The CPU published without a valid expectation. This state is terminal
    /// corruption evidence and is never reset by the board.
    case unexpected = 6
    /// An unexpected publication owns the evidence-writing transition. It is
    /// visible only inside that finite transition and is terminal corruption
    /// evidence once completed.
    case unexpectedPublishing = 7
  }

  /// Result of adding one startup expectation.
  public enum Expectation: Equatable, Sendable {
    case expected
    case alreadyExpected
    case unavailable
    case malformed
  }

  /// Result of withdrawing one startup expectation before arrival.
  public enum Cancellation: Equatable, Sendable {
    case cancelled
    case notExpected
    case alreadyArrived
    /// The slot withdrawal succeeded but compact membership was missing,
    /// contradicting the control-plane serialization invariant. This is
    /// machine corruption evidence, never a successful cancellation.
    case inconsistent
    case malformed
  }

  /// Result of publishing security evidence on an arriving CPU.
  public enum SecurityPublication: Equatable, Sendable {
    case published
    case alreadyPublished
    /// A nested or interrupted security publication found the first
    /// publication in progress. The first attempt remains the only owner.
    case securityInProgress
    case unexpected
    case malformed
  }

  /// Result of publishing kernel entry on an arriving CPU.
  public enum EntryPublication: Equatable, Sendable {
    /// The CPU completed entry at this exact machine arrival order. Orders
    /// are contiguous from one across one boot's board.
    case entered(order: UInt64)
    /// The CPU has already completed entry; its exact order is evidence.
    case alreadyEntered(order: UInt64)
    /// A nested or interrupted entry attempt found the first publication in
    /// progress. The first attempt remains the only owner.
    case entryInProgress
    /// Security evidence has not completed publication, so kernel-entry
    /// evidence would violate the security-first ordering rule.
    case securityNotPublished
    /// The CPU had no valid expectation, or already carried unexpected
    /// evidence. Its entry is refused as machine corruption evidence.
    case unexpected
    case malformed
  }

  /// Point-in-time exact accounting over the compact expectation list.
  public struct Status: Equatable, Sendable {
    /// CPUs whose startup is currently expected.
    public let expectedCount: Int
    /// Expected CPUs whose security evidence is visible, including entered
    /// CPUs and CPUs in the bounded entry publication transition.
    public let securityPublishedCount: Int
    /// Expected CPUs whose kernel-entry evidence is visible.
    public let enteredCount: Int
    /// Expected CPUs that have not completed security publication.
    public let securityUnpublishedCount: Int
    /// CPUs whose security evidence is visible but whose entry is not.
    public let publishedUnenteredCount: Int
    /// Expected CPUs that have not completed kernel entry.
    public let unenteredCount: Int
    /// Arrivals that lost or never had expectation evidence.
    public let unexpectedArrivalCount: Int
    /// Every expected CPU has completed kernel entry. Unexpected evidence is
    /// reported separately and never hides this membership arithmetic.
    public let complete: Bool

    @_semantics("tarwin.context.any")
    public init(
      expectedCount: Int,
      securityPublishedCount: Int,
      enteredCount: Int,
      securityUnpublishedCount: Int,
      publishedUnenteredCount: Int,
      unenteredCount: Int,
      unexpectedArrivalCount: Int,
      complete: Bool
    ) {
      self.expectedCount = expectedCount
      self.securityPublishedCount = securityPublishedCount
      self.enteredCount = enteredCount
      self.securityUnpublishedCount = securityUnpublishedCount
      self.publishedUnenteredCount = publishedUnenteredCount
      self.unenteredCount = unenteredCount
      self.unexpectedArrivalCount = unexpectedArrivalCount
      self.complete = complete
    }
  }

  /// Result of one bounded wait. `probes` counts completed waiting steps
  /// requested from the composition; the final status read is not counted as
  /// a wait. `expired` means the pause budget ended before exact completion.
  public struct WaitReport: Equatable, Sendable {
    public let status: Status
    public let probes: UInt64
    public let expired: Bool

    @_semantics("tarwin.context.any")
    public init(status: Status, probes: UInt64, expired: Bool) {
      self.status = status
      self.probes = probes
      self.expired = expired
    }
  }

  private static var stateInactive: UInt64 { 0 }
  private static var stateExpected: UInt64 { 1 }
  private static var stateSecurityPublishing: UInt64 { 2 }
  private static var stateSecurityReady: UInt64 { 3 }
  private static var stateEntryPublishing: UInt64 { 4 }
  private static var stateEntered: UInt64 { 5 }
  private static var stateUnexpected: UInt64 { 6 }
  private static var stateUnexpectedPublishing: UInt64 { 7 }

  /// One slot: state, opaque security evidence and arrival order, with the
  /// stride preserving eight-byte alignment for the following slot.
  private static var slotStride: Int { 24 }
  private static var securityOffset: Int { 8 }
  private static var orderOffset: Int { 16 }

  private let slots: UnsafeMutableRawPointer
  private let expectedList: UnsafeMutableRawPointer
  /// Logical CPUs represented by the board, bounded by the §32 machine
  /// limit. The board does not start CPU zero specially; boot membership
  /// policy belongs to the composition.
  public let cpuCount: UInt32
  private let expectedCount = KernelAtomicUInt32(0)
  private let arrivalTickets = KernelAtomicUInt64(0)
  private let unexpectedArrivals = KernelAtomicUInt32(0)

  /// Bytes of storage a board needs. At most 4,096 logical CPUs are admitted,
  /// the machine CPU limit of Tarwin §32. Returns nil when the size cannot be
  /// represented exactly.
  @_semantics("tarwin.context.any")
  public static func storageByteCount(cpuCount: Int) -> Int? {
    guard cpuCount > 0, cpuCount <= 4096,
      let slotBytes = checkedProduct(cpuCount, slotStride),
      let listBytes = checkedProduct(cpuCount, MemoryLayout<UInt32>.stride)
    else { return nil }
    return checkedSum(slotBytes, listBytes)
  }

  /// Format `storage` as a CPU entry board. The base must be eight-byte
  /// aligned and the storage must stay pinned and exclusive for the board's
  /// lifetime. Formation initializes every slot to inactive and zeroes the
  /// compact expectation list.
  // Invariant: the caller of this `@unsafe` initializer vouches that the
  // storage is pinned, exclusive and live for the whole board. The stride and
  // count were checked by the same geometry that admitted the buffer, so each
  // initialized slot and list element remains inside it.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableRawBufferPointer,
    cpuCount: Int
  ) {
    guard cpuCount > 0, cpuCount <= 4096,
      let bytes = Self.storageByteCount(cpuCount: cpuCount),
      storage.count >= bytes,
      let base = storage.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    unsafe self.slots = base
    unsafe self.expectedList = unsafe base.advanced(by: cpuCount * Self.slotStride)
    self.cpuCount = UInt32(cpuCount)

    var cpu = 0
    while cpu < cpuCount {
      let slot = unsafe base.advanced(by: cpu * Self.slotStride)
      let state = unsafe slot.assumingMemoryBound(to: KernelAtomicUInt64.self)
      unsafe state.initialize(to: KernelAtomicUInt64(Self.stateInactive))
      let evidence = unsafe slot.advanced(by: Self.securityOffset)
        .assumingMemoryBound(to: UInt64.self)
      unsafe evidence.initialize(to: 0)
      let order = unsafe slot.advanced(by: Self.orderOffset)
        .assumingMemoryBound(to: UInt64.self)
      unsafe order.initialize(to: 0)
      cpu += 1
    }

    let list = unsafe expectedList.assumingMemoryBound(to: UInt32.self)
    var index = 0
    while index < cpuCount {
      unsafe list[index] = 0
      index += 1
    }
  }

  /// Deinitialize the per-CPU atomic words after every processor has stopped
  /// using the board. Evidence and list words are trivially copyable integer
  /// storage and have no destructor ownership.
  // Invariant: the caller of this `@unsafe` method vouches that no processor
  // can still enter or inspect the board; CPU indexes are bounded by the
  // validated count and stride.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func deinitializeSlots() {
    var cpu: UInt32 = 0
    while cpu < cpuCount {
      unsafe statePointer(cpu).deinitialize(count: 1)
      cpu += 1
    }
  }

  // Invariant: `cpu` is validated before use and each slot begins with an
  // initialized `KernelAtomicUInt64` at the eight-byte-aligned slot base.
  @_semantics("tarwin.context.any")
  private borrowing func statePointer(
    _ cpu: UInt32
  ) -> UnsafeMutablePointer<KernelAtomicUInt64> {
    unsafe slots.advanced(by: Int(cpu) * Self.slotStride)
      .assumingMemoryBound(to: KernelAtomicUInt64.self)
  }

  // Invariant: `cpu` is validated before use; the evidence word is at the
  // fixed security offset inside the formatted slot.
  @_semantics("tarwin.context.any")
  private borrowing func securityPointer(
    _ cpu: UInt32
  ) -> UnsafeMutablePointer<UInt64> {
    unsafe slots.advanced(by: Int(cpu) * Self.slotStride + Self.securityOffset)
      .assumingMemoryBound(to: UInt64.self)
  }

  // Invariant: `cpu` is validated before use; the order word is at the fixed
  // order offset inside the formatted slot.
  @_semantics("tarwin.context.any")
  private borrowing func orderPointer(
    _ cpu: UInt32
  ) -> UnsafeMutablePointer<UInt64> {
    unsafe slots.advanced(by: Int(cpu) * Self.slotStride + Self.orderOffset)
      .assumingMemoryBound(to: UInt64.self)
  }

  // Invariant: `index` is bounded by the CPU count used at formation, and the
  // expectation list begins exactly after the formatted slots.
  @_semantics("tarwin.context.any")
  private borrowing func expectedPointer(
    at index: Int
  ) -> UnsafeMutablePointer<UInt32> {
    unsafe expectedList.advanced(by: index * MemoryLayout<UInt32>.stride)
      .assumingMemoryBound(to: UInt32.self)
  }

  /// Current exact phase of one CPU, or nil when `cpu` is outside the board
  /// or storage no longer carries a valid state (machine corruption evidence).
  @_semantics("tarwin.context.any")
  public borrowing func phase(cpu: UInt32) -> Phase? {
    guard cpu < cpuCount else { return nil }
    let raw = unsafe statePointer(cpu).pointee.loadAcquire()
    guard raw <= UInt64(UInt8.max) else { return nil }
    return Phase(rawValue: UInt8(raw))
  }

  /// Expect kernel entry from `cpu`. Expectation must be installed before the
  /// architecture start can deliver the CPU. Control-plane expectation is
  /// externally serialized; arrival may race it and is linearized by the slot
  /// compare-exchange. Repeated expectation of the same live expectation is
  /// exact evidence rather than a mutation.
  // Invariant: the expectation index is bounded because duplicate live
  // expectations are refused and the machine count bounds distinct CPUs; the
  // list write remains inside the caller-pinned formatted storage.
  @_semantics("tarwin.context.any")
  public borrowing func expect(cpu: UInt32) -> Expectation {
    guard cpu < cpuCount else { return .malformed }
    let state = unsafe statePointer(cpu)
    while true {
      let observed = unsafe state.pointee.loadSeqCst()
      switch observed {
      case Self.stateInactive:
        if unsafe state.pointee.compareExchangeSeqCst(
          expected: Self.stateInactive, desired: Self.stateExpected
        ).exchanged {
          let count = expectedCount.loadSeqCst()
          unsafe expectedPointer(at: Int(count)).pointee = cpu
          expectedCount.storeRelease(count + 1)
          return .expected
        }
      case Self.stateExpected, Self.stateSecurityPublishing, Self.stateSecurityReady,
        Self.stateEntryPublishing, Self.stateEntered:
        return .alreadyExpected
      default:
        return .unavailable
      }
    }
  }

  // Invariant: after the compare-exchange this invocation owns the slot's
  // finite unexpected-publication transition, so the plain evidence store
  // cannot race a second publisher. The evidence and arrival-count stores
  // precede the release state publication, and the slot storage is pinned for
  // the board.
  @_semantics("tarwin.context.any")
  private borrowing func publishUnexpected(
    cpu: UInt32, securityEvidence: UInt64
  ) -> Bool {
    let state = unsafe statePointer(cpu)
    guard unsafe state.pointee.compareExchangeSeqCst(
      expected: Self.stateInactive, desired: Self.stateUnexpectedPublishing
    ).exchanged else { return false }
    unsafe securityPointer(cpu).pointee = securityEvidence
    _ = unexpectedArrivals.wrappingAddSeqCst(1)
    unsafe state.pointee.storeRelease(Self.stateUnexpected)
    return true
  }

  /// Withdraw an expectation whose start was refused before it could produce
  /// a CPU. The compare-exchange is exact: if the CPU is already publishing,
  /// security-ready or entered, cancellation loses and the arrival remains
  /// authoritative; if cancellation wins, an arrival before any renewed
  /// expectation becomes terminal unexpected evidence. Removal compacts the
  /// expectation list so later
  /// scans never read withdrawn membership.
  // Invariant: control-plane operations are externally serialized, so the
  // count read, list compaction and count publication describe one compact
  // list; every index written was previously inside that list.
  @_semantics("tarwin.context.any")
  public borrowing func cancelExpectation(cpu: UInt32) -> Cancellation {
    guard cpu < cpuCount else { return .malformed }
    let state = unsafe statePointer(cpu)
    while true {
      let observed = unsafe state.pointee.loadSeqCst()
      switch observed {
      case Self.stateInactive:
        return .notExpected
      case Self.stateExpected:
        if unsafe state.pointee.compareExchangeSeqCst(
          expected: Self.stateExpected, desired: Self.stateInactive
        ).exchanged {
          let count = Int(expectedCount.loadSeqCst())
          var index = 0
          while index < count {
            if unsafe expectedPointer(at: index).pointee == cpu {
              let last = unsafe expectedPointer(at: count - 1).pointee
              unsafe expectedPointer(at: index).pointee = last
              expectedCount.storeRelease(UInt32(count - 1))
              return .cancelled
            }
            index += 1
          }
          // A successful state withdrawal without list membership means the
          // externally serialized control plane or pinned storage was broken.
          // Keep the machine fail-closed rather than inventing membership.
          return .inconsistent
        }
      default:
        return .alreadyArrived
      }
    }
  }

  /// Publish this CPU's security evidence. The opaque word must describe the
  /// complete architecture-required feature set before the first ordinary
  /// kernel entry publication. The architecture entry composition must prove
  /// that `cpu` is the processor executing the publication; the board cannot
  /// authenticate that identity. Publishing is exactly once per expectation;
  /// nested or repeated reports are evidence, never a second transition.
  // Invariant: after the compare-exchange this invocation owns the slot's
  // finite publication transition; the plain evidence store precedes the
  // release state publication, and the slot storage is pinned for the board.
  @_semantics("tarwin.context.any")
  public borrowing func publishSecurity(
    cpu: UInt32, evidence: UInt64
  ) -> SecurityPublication {
    guard cpu < cpuCount else { return .malformed }
    let state = unsafe statePointer(cpu)
    while true {
      let observed = unsafe state.pointee.loadSeqCst()
      switch observed {
      case Self.stateExpected:
        if unsafe state.pointee.compareExchangeSeqCst(
          expected: Self.stateExpected, desired: Self.stateSecurityPublishing
        ).exchanged {
          unsafe securityPointer(cpu).pointee = evidence
          unsafe state.pointee.storeRelease(Self.stateSecurityReady)
          return .published
        }
      case Self.stateInactive:
        if publishUnexpected(cpu: cpu, securityEvidence: evidence) {
          return .unexpected
        }
      case Self.stateUnexpected, Self.stateUnexpectedPublishing:
        return .unexpected
      case Self.stateSecurityPublishing:
        return .securityInProgress
      default:
        return .alreadyPublished
      }
    }
  }

  /// Publish this CPU's kernel entry. The same executing-processor identity
  /// proof required of `publishSecurity` applies here. The board allocates
  /// the arrival order with one machine-wide atomic ticket before releasing
  /// the entered state, so completed entries have contiguous unique orders in
  /// the exact order their entry publications serialized. The tiny interval
  /// between ticket allocation and state publication can leave one transient
  /// hole; the copy operation refuses that unstable evidence rather than
  /// presenting it as a completed order.
  // Invariant: after the compare-exchange this invocation owns the slot's
  // finite entry transition; the plain order store precedes the release
  // state publication, and the slot storage is pinned for the board.
  @_semantics("tarwin.context.any")
  public borrowing func enter(cpu: UInt32) -> EntryPublication {
    guard cpu < cpuCount else { return .malformed }
    let state = unsafe statePointer(cpu)
    while true {
      let observed = unsafe state.pointee.loadSeqCst()
      switch observed {
      case Self.stateSecurityReady:
        if unsafe state.pointee.compareExchangeSeqCst(
          expected: Self.stateSecurityReady, desired: Self.stateEntryPublishing
        ).exchanged {
          let order = arrivalTickets.wrappingAddSeqCst(1).oldValue + 1
          unsafe orderPointer(cpu).pointee = order
          unsafe state.pointee.storeRelease(Self.stateEntered)
          return .entered(order: order)
        }
      case Self.stateEntryPublishing:
        return .entryInProgress
      case Self.stateEntered:
        return .alreadyEntered(order: unsafe orderPointer(cpu).pointee)
      case Self.stateInactive:
        if publishUnexpected(cpu: cpu, securityEvidence: 0) {
          return .unexpected
        }
      case Self.stateUnexpected, Self.stateUnexpectedPublishing:
        return .unexpected
      default:
        return .securityNotPublished
      }
    }
  }

  /// Opaque security evidence of one CPU, visible only after its security
  /// publication release edge. Nil means outside the board or no visible
  /// security evidence.
  // Invariant: the state acquire pairs with the release publication before
  // this plain word is read, and the word remains inside the pinned slot.
  @_semantics("tarwin.context.any")
  public borrowing func securityEvidence(cpu: UInt32) -> UInt64? {
    guard cpu < cpuCount else { return nil }
    let state = unsafe statePointer(cpu).pointee.loadAcquire()
    guard state == Self.stateSecurityReady || state == Self.stateEntryPublishing
      || state == Self.stateEntered
    else { return nil }
    return unsafe securityPointer(cpu).pointee
  }

  /// Security word carried by terminal unexpected evidence. A direct entry
  /// attempt without a security publication records zero; the slot's phase is
  /// the discriminator. Nil means outside the board or no unexpected evidence.
  // Invariant: the state acquire pairs with the release unexpected
  // publication before this plain word is read, and the word remains inside
  // the pinned slot.
  @_semantics("tarwin.context.any")
  public borrowing func unexpectedSecurityEvidence(cpu: UInt32) -> UInt64? {
    guard cpu < cpuCount else { return nil }
    guard unsafe statePointer(cpu).pointee.loadAcquire() == Self.stateUnexpected else {
      return nil
    }
    return unsafe securityPointer(cpu).pointee
  }

  /// Exact arrival order of an entered CPU, nil before entry publication or
  /// outside the board.
  // Invariant: the state acquire pairs with the release entry publication
  // before this plain word is read, and the word remains inside the pinned
  // slot.
  @_semantics("tarwin.context.any")
  public borrowing func arrivalOrder(cpu: UInt32) -> UInt64? {
    guard cpu < cpuCount else { return nil }
    guard unsafe statePointer(cpu).pointee.loadAcquire() == Self.stateEntered else {
      return nil
    }
    return unsafe orderPointer(cpu).pointee
  }

  /// CPUs that arrived without valid expectation evidence.
  @_semantics("tarwin.context.any")
  public borrowing func unexpectedArrivalCount() -> Int {
    Int(unexpectedArrivals.loadAcquire())
  }

  /// Read exact accounting over the compact expectation list. This is a
  /// monotonic point-in-time view of independently arriving CPUs, not a
  /// machine-wide quiescent snapshot: entered and security counts can only
  /// grow for one fixed expectation list, while transient publication states
  /// are reported in the not-yet-complete side of their phase.
  // Invariant: the list count is bounded by the machine count and every index
  // it covers was written before the release count publication; each indexed
  // CPU was validated before insertion.
  @_semantics("tarwin.context.any")
  public borrowing func status() -> Status {
    let count = Int(expectedCount.loadAcquire())
    var securityPublished = 0
    var entered = 0
    var securityUnpublished = 0
    var publishedUnentered = 0
    var index = 0
    while index < count {
      let cpu = unsafe expectedPointer(at: index).pointee
      let state = unsafe statePointer(cpu).pointee.loadAcquire()
      switch state {
      case Self.stateExpected, Self.stateSecurityPublishing:
        securityUnpublished += 1
      case Self.stateSecurityReady, Self.stateEntryPublishing:
        securityPublished += 1
        publishedUnentered += 1
      case Self.stateEntered:
        securityPublished += 1
        entered += 1
      default:
        // Withdrawn or corrupt list membership is not membership evidence.
        break
      }
      index += 1
    }
    let unentered = count - entered
    return Status(
      expectedCount: count,
      securityPublishedCount: securityPublished,
      enteredCount: entered,
      securityUnpublishedCount: securityUnpublished,
      publishedUnenteredCount: publishedUnentered,
      unenteredCount: unentered,
      unexpectedArrivalCount: unexpectedArrivalCount(),
      complete: entered == count)
  }

  /// Copy entered CPU identities in exact arrival order into caller-pinned
  /// output. The buffer must cover the current expected population. The
  /// operation first proves that the ticket word did not advance across a
  /// complete scan, no CPU occupied the bounded entry-publication transition
  /// and completed orders cover the entire ticket range; it writes nothing on
  /// refusal. The result count is the number of entered CPUs whose identities
  /// occupy the output prefix. An entry that begins only after that proof has
  /// a higher ticket and cannot alter the copied prefix.
  // Invariant: the seq-cst ticket order makes an entry transition that
  // preceded the initial ticket read visible to the scan, so equality of the
  // two ticket reads plus absence of entryPublishing proves a stable entered
  // set. Output capacity was preflighted and every order written is proved in
  // 1...entered, hence below the expected population covered by the buffer.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func copyArrivalOrder(
    into output: UnsafeMutableBufferPointer<UInt32>
  ) -> Int? {
    let count = Int(expectedCount.loadAcquire())
    guard output.count >= count else { return nil }
    let ticketsBefore = arrivalTickets.loadSeqCst()
    var entered = 0
    var lowest = UInt64.max
    var highest: UInt64 = 0
    var index = 0
    while index < count {
      let cpu = unsafe expectedPointer(at: index).pointee
      let state = unsafe statePointer(cpu).pointee.loadAcquire()
      if state == Self.stateEntryPublishing { return nil }
      if state == Self.stateEntered {
        let order = unsafe orderPointer(cpu).pointee
        lowest = min(lowest, order)
        highest = max(highest, order)
        entered += 1
      }
      index += 1
    }
    guard ticketsBefore == arrivalTickets.loadSeqCst(),
      UInt64(entered) == ticketsBefore,
      entered == 0 || (lowest == 1 && highest == UInt64(entered))
    else { return nil }

    index = 0
    while index < count {
      let cpu = unsafe expectedPointer(at: index).pointee
      if unsafe statePointer(cpu).pointee.loadAcquire() == Self.stateEntered {
        let order = unsafe orderPointer(cpu).pointee
        if order <= UInt64(entered) {
          unsafe output[Int(order - 1)] = cpu
        }
      }
      index += 1
    }
    return entered
  }

  /// Copy expected CPUs whose security publication has not completed. The
  /// output prefix is in current expectation-list order and its count is the
  /// result. Publications are monotonic but slots are sampled independently:
  /// every emitted CPU was missing security evidence when its slot was read,
  /// while a concurrent publication can make that evidence conservative by
  /// the time the copy returns. The buffer must cover the current expected
  /// population.
  // Invariant: output capacity was preflighted before mutation; expected-list
  // indexes are bounded by the compact count and each output write is below
  // that same count.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func copySecurityUnpublished(
    into output: UnsafeMutableBufferPointer<UInt32>
  ) -> Int? {
    let count = Int(expectedCount.loadAcquire())
    guard output.count >= count else { return nil }
    var written = 0
    var index = 0
    while index < count {
      let cpu = unsafe expectedPointer(at: index).pointee
      let state = unsafe statePointer(cpu).pointee.loadAcquire()
      if state == Self.stateExpected || state == Self.stateSecurityPublishing {
        unsafe output[written] = cpu
        written += 1
      }
      index += 1
    }
    return written
  }

  /// Copy every expected CPU whose kernel entry has not completed, whether
  /// it owes security evidence or only the final entry publication. The
  /// output prefix is in current expectation-list order and its count is the
  /// result. As with the security-missing copy, independently sampled
  /// monotonic slots make every emitted identity exact when read and permit
  /// a concurrent entry to make the result conservative by return. The
  /// buffer must cover the current expected population.
  // Invariant: output capacity was preflighted before mutation; expected-list
  // indexes are bounded by the compact count and each output write is below
  // that same count.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func copyUnentered(
    into output: UnsafeMutableBufferPointer<UInt32>
  ) -> Int? {
    let count = Int(expectedCount.loadAcquire())
    guard output.count >= count else { return nil }
    var written = 0
    var index = 0
    while index < count {
      let cpu = unsafe expectedPointer(at: index).pointee
      if unsafe statePointer(cpu).pointee.loadAcquire() != Self.stateEntered {
        unsafe output[written] = cpu
        written += 1
      }
      index += 1
    }
    return written
  }

  /// Wait for every currently expected CPU to enter, bounded by the
  /// composition's pause budget. Each `pause` invocation is one bounded wait
  /// step and returns false at expiry. The board never owns a clock, sleeps,
  /// issues a doorbell or treats firmware acceptance as arrival evidence.
  /// The result status is reread after the last state change or expiration.
  @_semantics("tarwin.context.any")
  public borrowing func waitForEntries(pause: () -> Bool) -> WaitReport {
    var probes: UInt64 = 0
    while true {
      let current = status()
      if current.complete {
        return WaitReport(status: current, probes: probes, expired: false)
      }
      probes += 1
      if !pause() {
        return WaitReport(status: status(), probes: probes, expired: true)
      }
    }
  }
}
