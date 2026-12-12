/// Machine-independent inter-processor stop state.
///
/// Tarwin §18.3 makes stopping CPUs one of the kernel's inter-processor
/// interrupt uses. The architecture owns how a stop interrupt is sent and
/// whether the forced form is an NMI, a pseudo-NMI or firmware-specific
/// doorbell; the composition owns the register or diagnostic payload it
/// captures. kcore owns the part that must be exact in every user of the
/// mechanism: one machine-wide stop generation, one bounded entry state per
/// CPU, exact duplicate-entry refusal, payload publication before a CPU is
/// counted as held, resumable-stop withdrawal without a partly stopped
/// machine, and terminal-stop best effort for panic paths.
///
/// The board is fixed storage. Every CPU has one caller-pinned slot made of
/// one atomic state word followed by `payloadBytes` composition-defined
/// bytes. Payload bytes are evidence only while the CPU's state is the exact
/// active control value: before that point the byte sequence may still be in
/// formation, and after a resumable release the bytes belong to the next
/// stop only once that CPU enters it. The board never interprets the bytes.
///
/// A resumable stop is the debugger shape of §28.5: either every other CPU
/// is held or the request is withdrawn and every CPU that entered leaves.
/// A terminal stop is the panic shape of §30.1: the requester waits only
/// for its bounded ordinary and forced evidence and then proceeds even if
/// some CPU never answered, because there is no safe way to resume a CPU
/// whose panic-stop entry may already be in flight. Sending the interrupts,
/// masking or priority rules, timeout policy and the final CPU-off or halt
/// action remain architecture/composition behavior outside this type.
///
/// Synchronization contract: the state word is zero while a CPU is outside
/// every stop, `control | enteringBit` during its entry copy, and exactly
/// the active control value once its payload is published. Control values
/// have bit zero set while a stop is active, bit one set for a terminal
/// stop, and a monotonically advancing sequence in bits 2...62. Bit 63 is
/// never part of a control value, so it is unambiguous transient-entry
/// evidence in a slot. The exact compare-exchange into a zero slot is what
/// prevents a maskable stop and a forced stop that race on one CPU from
/// counting or capturing it twice.
@safe
public struct KernelCPUStopBoard: ~Copyable, @unchecked Sendable {
  /// How a resumable hold ended.
  public enum HoldResult: UInt8, Sendable {
    /// No resumable stop generation was active, this CPU was already entering
    /// or held, or the CPU number is outside the board.
    case notStopped = 0
    /// The stop was released and this CPU restored the payload bytes exactly
    /// as they stood on the board at release.
    case resumed = 1
  }

  /// Result of one stop request. Remote counts deliberately exclude the
  /// requesting CPU: panic evidence and debugger evidence both need to know
  /// which interrupted CPUs answered, while the requester never parks in the
  /// board's remote-waiter count.
  public struct Outcome: Equatable, Sendable {
    /// The exact control value of the stop this request started.
    public let control: UInt64
    /// Whether this is a terminal (panic-style) stop.
    public let terminal: Bool
    /// True only when every remote CPU completed publication and was counted.
    public let complete: Bool
    /// Remote CPUs whose state was the exact stop control at the decision.
    public let heldRemoteProcessors: UInt32
    /// Remote CPUs not yet in that state at the decision. In a terminal stop
    /// one of these can still enter later; in a resumable stop withdrawal
    /// makes the value evidence of the failed request only.
    public let missingRemoteProcessors: UInt32

    @_semantics("tarwin.context.any")
    public init(
      control: UInt64, terminal: Bool, complete: Bool,
      heldRemoteProcessors: UInt32, missingRemoteProcessors: UInt32
    ) {
      self.control = control
      self.terminal = terminal
      self.complete = complete
      self.heldRemoteProcessors = heldRemoteProcessors
      self.missingRemoteProcessors = missingRemoteProcessors
    }
  }

  private static var activeBit: UInt64 { 1 }
  private static var terminalBit: UInt64 { 2 }
  private static var sequenceIncrement: UInt64 { 4 }
  /// Bits 2...62 carry the stop sequence. Bit 63 belongs only to transient
  /// slot entry state and must never occur in the machine control word.
  private static var sequenceMask: UInt64 { (UInt64(1) << 63) - 4 }
  private static var enteringBit: UInt64 { UInt64(1) << 63 }
  private static var stateBytes: Int { 8 }

  private let control = KernelAtomicUInt64(0)
  private let parked = KernelAtomicUInt32(0)
  private let owner = KernelAtomicUInt32(UInt32.max)
  private let slots: UnsafeMutableRawPointer
  /// CPUs represented by the board. CPU identities are the composition's
  /// contiguous logical interrupt targets `0..<cpuCount`.
  public let cpuCount: UInt32
  /// Bytes of composition-defined payload behind each CPU's state word.
  public let payloadBytes: Int
  private let slotStride: Int

  /// Bytes in one slot for `payloadBytes`, rounded so every following slot's
  /// state word is eight-byte aligned. Payload byte indexes are UInt32
  /// values in the capture, restore and access contracts, so a larger extent
  /// cannot be represented exactly and is refused. Returns nil when the size
  /// cannot be represented exactly.
  @_semantics("tarwin.context.any")
  public static func slotStride(payloadBytes: Int) -> Int? {
    guard payloadBytes >= 0, payloadBytes <= Int(UInt32.max),
      let unaligned = checkedSum(payloadBytes, stateBytes)
    else { return nil }
    return alignedUp(unaligned, alignment: 8)
  }

  /// Bytes of storage a board needs. At most 4,096 logical CPUs are admitted,
  /// the machine CPU limit of Tarwin §32, keeping every completion scan
  /// proportional to the machine rather than to an unbounded identity
  /// namespace.
  @_semantics("tarwin.context.any")
  public static func storageByteCount(cpuCount: Int, payloadBytes: Int) -> Int? {
    guard cpuCount > 0, cpuCount <= 4096,
      let stride = slotStride(payloadBytes: payloadBytes)
    else { return nil }
    return checkedProduct(cpuCount, stride)
  }

  /// Format `storage` as a stop board. The base must be eight-byte aligned
  /// and the storage must stay pinned and exclusive for the board's lifetime.
  /// Formation zeroes every state word and payload byte.
  // Invariant: the caller of this `@unsafe` initializer vouches that the
  // storage is pinned, exclusive and live for the whole board. The stride and
  // count were checked by the same geometry that admitted the buffer, so each
  // slot initialization remains inside it.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableRawBufferPointer,
    cpuCount: Int,
    payloadBytes: Int
  ) {
    guard cpuCount > 0, cpuCount <= 4096,
      let bytes = Self.storageByteCount(cpuCount: cpuCount, payloadBytes: payloadBytes),
      let stride = Self.slotStride(payloadBytes: payloadBytes),
      storage.count >= bytes,
      let base = storage.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    unsafe self.slots = base
    self.cpuCount = UInt32(cpuCount)
    self.payloadBytes = payloadBytes
    self.slotStride = stride
    var cpu = 0
    while cpu < cpuCount {
      let slot = unsafe base.advanced(by: cpu * stride)
      let state = unsafe slot.assumingMemoryBound(to: KernelAtomicUInt64.self)
      unsafe state.initialize(to: KernelAtomicUInt64(0))
      if payloadBytes != 0 {
        let payload = unsafe slot.advanced(by: Self.stateBytes)
          .assumingMemoryBound(to: UInt8.self)
        var byte = 0
        while byte < payloadBytes {
          unsafe payload[byte] = 0
          byte += 1
        }
      }
      cpu += 1
    }
  }

  /// Deinitialize the per-CPU state words after every processor has stopped
  /// using the board. Payload bytes are trivially copyable byte storage and
  /// have no destructor ownership.
  // Invariant: the caller of this `@unsafe` method vouches that no processor
  // can still enter or inspect the board; the CPU indexes are bounded by the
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
    unsafe slots.advanced(by: Int(cpu) * slotStride)
      .assumingMemoryBound(to: KernelAtomicUInt64.self)
  }

  // Invariant: `cpu` is validated before use; the payload starts after the
  // state word and extends for exactly the payload length formatted at init.
  @_semantics("tarwin.context.any")
  private borrowing func payloadPointer(
    _ cpu: UInt32
  ) -> UnsafeMutablePointer<UInt8> {
    unsafe slots.advanced(by: Int(cpu) * slotStride + Self.stateBytes)
      .assumingMemoryBound(to: UInt8.self)
  }

  /// Whether any stop generation is active. A terminal stop remains active
  /// deliberately; a resumable stop is active until `releaseAll` publishes
  /// the inactive sequence.
  @_semantics("tarwin.context.any")
  public borrowing func stopActive() -> Bool {
    control.loadAcquire() & Self.activeBit != 0
  }

  /// The active control value, or nil while no stop is active.
  @_semantics("tarwin.context.any")
  public borrowing func activeControl() -> UInt64? {
    let value = control.loadAcquire()
    return value & Self.activeBit == 0 ? nil : value
  }

  /// Whether `control` names a terminal stop. False for inactive control.
  @_semantics("tarwin.context.any")
  public static func controlIsTerminal(_ control: UInt64) -> Bool {
    control & (activeBit | terminalBit) == (activeBit | terminalBit)
  }

  /// Remote CPUs currently counted as held. During withdrawal or release a
  /// transient nonzero value means entries are still leaving; a new stop
  /// cannot begin until it reaches zero.
  @_semantics("tarwin.context.any")
  public borrowing func parkedProcessors() -> UInt32 {
    parked.loadAcquire()
  }

  /// The CPU whose request owns a fully held stop, or nil while the stop is
  /// inactive, incomplete or malformed. This is evidence for composition
  /// routing; it is not a second mutual-exclusion mechanism.
  @_semantics("tarwin.context.any")
  public borrowing func stoppingProcessor() -> UInt32? {
    guard let active = activeControl(),
      parked.loadSeqCst() == cpuCount - 1
    else { return nil }
    let cpu = owner.loadSeqCst()
    guard cpu < cpuCount,
      unsafe statePointer(cpu).pointee.loadSeqCst() == active
    else { return nil }
    return cpu
  }

  /// Whether `cpu` completed publication for the currently active stop.
  @_semantics("tarwin.context.any")
  public borrowing func holds(_ cpu: UInt32) -> Bool {
    guard cpu < cpuCount, let active = activeControl() else { return false }
    return unsafe statePointer(cpu).pointee.loadAcquire() == active
  }

  /// Compute the inactive sequence base following `active`. Control-space
  /// exhaustion is a kernel invariant failure rather than a silent generation
  /// alias; the 61-bit sequence makes it unreachable by machine uptime, but
  /// the failure remains explicit.
  @_semantics("tarwin.context.any")
  private static func inactiveAfter(_ active: UInt64) -> UInt64 {
    let next = (active & sequenceMask) + sequenceIncrement
    precondition(next & enteringBit == 0, "KernelCPUStopBoard control sequences exhausted")
    return next
  }

  // Invariant: `cpu` was validated by the caller and `capture` is a
  // non-escaping composition byte source. The byte indexes are exactly the
  // formatted payload extent.
  @_semantics("tarwin.context.any")
  private borrowing func capturePayload(cpu: UInt32, capture: (UInt32) -> UInt8) {
    let payload = unsafe payloadPointer(cpu)
    var offset = 0
    while offset < payloadBytes {
      unsafe payload[offset] = capture(UInt32(offset))
      offset += 1
    }
  }

  // Invariant: `cpu` was validated by the caller and `restore` is a
  // non-escaping composition byte sink. The byte indexes are exactly the
  // formatted payload extent.
  @_semantics("tarwin.context.any")
  private borrowing func restorePayload(
    cpu: UInt32, restore: (UInt32, UInt8) -> Void
  ) {
    let payload = unsafe payloadPointer(cpu)
    var offset = 0
    while offset < payloadBytes {
      restore(UInt32(offset), unsafe payload[offset])
      offset += 1
    }
  }

  /// Publish one byte of payload for a held CPU. The composition serializes
  /// its debugger or panic-record writes; the board validates that the CPU
  /// completed capture for the active stop so a half-formed entry cannot be
  /// mistaken for evidence.
  // Invariant: offset and cpu are range-checked before the byte access; the
  // byte was initialized at formation and remains inside the pinned slot.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func storePayloadByte(
    cpu: UInt32, offset: UInt32, value: UInt8
  ) -> Bool {
    guard cpu < cpuCount, Int(offset) < payloadBytes,
      let active = activeControl(),
      unsafe statePointer(cpu).pointee.loadAcquire() == active
    else { return false }
    unsafe payloadPointer(cpu)[Int(offset)] = value
    return true
  }

  /// Read one payload byte of a held CPU, nil when the CPU or byte is outside
  /// the board or the CPU has not completed publication for the active stop.
  // Invariant: offset and cpu are range-checked before the byte access; the
  // byte was initialized at formation and remains inside the pinned slot.
  @_semantics("tarwin.context.any")
  public borrowing func loadPayloadByte(cpu: UInt32, offset: UInt32) -> UInt8? {
    guard cpu < cpuCount, Int(offset) < payloadBytes,
      let active = activeControl(),
      unsafe statePointer(cpu).pointee.loadAcquire() == active
    else { return nil }
    return unsafe payloadPointer(cpu)[Int(offset)]
  }

  /// Enter the active terminal stop on `cpu`. True means this invocation owns
  /// the CPU's entry and its payload is now published; the composition must
  /// not return this CPU to ordinary kernel execution afterwards. Its final
  /// action is architecture policy: a halt, firmware CPU-off request or an
  /// equivalent terminal park. False means there is no active terminal stop
  /// or this CPU already entered one (including an entry still copying), so
  /// a nested forced signal must return to the interrupted first entry rather
  /// than count the processor twice.
  // Invariant: the payload bytes are initialized fixed storage; publication
  // is the release store of the exact control after the copy.
  @_semantics("tarwin.context.any")
  public borrowing func enterTerminal(
    cpu: UInt32,
    capture: (UInt32) -> UInt8
  ) -> Bool {
    guard cpu < cpuCount else { return false }
    let active = control.loadAcquire()
    guard active & Self.activeBit != 0, active & Self.terminalBit != 0 else { return false }
    let state = unsafe statePointer(cpu)
    guard unsafe state.pointee.compareExchangeSeqCst(
      expected: 0, desired: active | Self.enteringBit
    ).exchanged else { return false }
    capturePayload(cpu: cpu, capture: capture)
    unsafe state.pointee.storeRelease(active)
    _ = parked.wrappingAddSeqCst(1)
    return true
  }

  /// Enter and hold the active resumable stop on `cpu`. The capture closure
  /// reads the interrupted payload before publication. When the stop is
  /// released, the bytes then present on the board — including debugger
  /// edits — are handed to `restore`, the CPU's slot is emptied and only
  /// then is its held count withdrawn. `relax` is one bounded processor
  /// relaxation step supplied by the architecture or composition.
  ///
  /// This function does not mask interrupts and does not send or acknowledge
  /// the stop IPI. It is normally called by the architecture's stop handler
  /// after that handler has captured the interrupted machine state and before
  /// the interrupt returns.
  // Invariant: the payload bytes are initialized fixed storage; the release
  // store of exact state orders capture before the held count, and the
  // seq-cst control release observed in the loop orders debugger payload
  // edits before the restore copy.
  @_semantics("tarwin.context.any")
  public borrowing func hold(
    cpu: UInt32,
    capture: (UInt32) -> UInt8,
    restore: (UInt32, UInt8) -> Void,
    relax: () -> Void
  ) -> HoldResult {
    guard cpu < cpuCount else { return .notStopped }
    let active = control.loadAcquire()
    guard active & Self.activeBit != 0, active & Self.terminalBit == 0 else {
      return .notStopped
    }
    let state = unsafe statePointer(cpu)
    guard unsafe state.pointee.compareExchangeSeqCst(
      expected: 0, desired: active | Self.enteringBit
    ).exchanged else { return .notStopped }
    capturePayload(cpu: cpu, capture: capture)
    unsafe state.pointee.storeRelease(active)
    _ = parked.wrappingAddSeqCst(1)

    while control.loadAcquire() == active {
      relax()
    }

    restorePayload(cpu: cpu, restore: restore)
    unsafe state.pointee.storeRelease(0)
    _ = parked.wrappingSubAcqRel(1)
    return .resumed
  }

  /// Start a stop from `cpu` and wait for every other CPU according to the
  /// composition's budgets. `capture` publishes the requesting CPU's own
  /// interrupted or current payload before any signal is sent. `signal` sends
  /// the ordinary stop interrupt to one target. If the first wait budget does
  /// not reach every target, `force` is sent once to every target whose state
  /// is still zero and the second budget is used; architectures without a
  /// stronger signal pass a no-op force and an exhausted second budget.
  ///
  /// `wait` and `forceWait` perform one bounded waiting step and return false
  /// when that budget is exhausted. They are not scheduler sleeps: stopping
  /// is any-context machine control and the composition chooses the exact
  /// relaxation/time evidence. In a resumable stop failure withdraws the
  /// whole stop before returning. In a terminal stop the generation remains
  /// active so late or slowly entering CPUs cannot accidentally resume; the
  /// outcome reports the exact incompleteness the panic path must record.
  /// Nil means another stop is active, a released stop has not drained, the
  /// requester is invalid, or a concurrent requester won the control race.
  // Invariant: target iteration is bounded by the validated CPU count. The
  // requester's payload copy happens before its state publication and before
  // the first signal; remote payload publication uses the same exact state
  // protocol as `hold` and `enterTerminal`.
  @_semantics("tarwin.context.any")
  public borrowing func stopAll(
    from cpu: UInt32,
    terminal: Bool,
    capture: (UInt32) -> UInt8,
    signal: (UInt32) -> Void,
    force: (UInt32) -> Void,
    wait: () -> Bool,
    forceWait: () -> Bool
  ) -> Outcome? {
    guard cpu < cpuCount else { return nil }
    let remoteTarget = cpuCount - 1
    var active: UInt64 = 0
    while true {
      let before = control.loadSeqCst()
      guard before & Self.activeBit == 0, parked.loadSeqCst() == 0 else { return nil }
      let sequence = before & Self.sequenceMask
      precondition(sequence != Self.sequenceMask, "KernelCPUStopBoard control sequences exhausted")
      let desired = sequence + Self.sequenceIncrement + Self.activeBit
        + (terminal ? Self.terminalBit : 0)
      if control.compareExchangeSeqCst(expected: before, desired: desired).exchanged {
        active = desired
        break
      }
    }

    owner.storeSeqCst(cpu)
    capturePayload(cpu: cpu, capture: capture)
    unsafe statePointer(cpu).pointee.storeRelease(active)

    var target: UInt32 = 0
    while target < cpuCount {
      if target != cpu { signal(target) }
      target += 1
    }

    while parked.loadSeqCst() != remoteTarget {
      if !wait() { break }
    }
    if parked.loadSeqCst() != remoteTarget {
      target = 0
      while target < cpuCount {
        if target != cpu,
          unsafe statePointer(target).pointee.loadAcquire() == 0
        {
          force(target)
        }
        target += 1
      }
      while parked.loadSeqCst() != remoteTarget {
        if !forceWait() { break }
      }
    }

    var held: UInt32 = 0
    var missing: UInt32 = 0
    target = 0
    while target < cpuCount {
      if target != cpu {
        if unsafe statePointer(target).pointee.loadSeqCst() == active {
          held += 1
        } else {
          missing += 1
        }
      }
      target += 1
    }
    let complete = missing == 0 && parked.loadSeqCst() == remoteTarget
    let outcome = Outcome(
      control: active, terminal: terminal, complete: complete,
      heldRemoteProcessors: held, missingRemoteProcessors: missing)

    guard !terminal, !complete else { return outcome }

    // A failed resumable stop is withdrawn whole. CPUs already committed to
    // entry observe the inactive sequence after their finite copy/restore
    // path, decrement the count and leave; CPUs that never entered simply
    // take no further part. The wait closure is intentionally reused as the
    // withdrawal pause because correctness cannot abandon a partially
    // entered stop on a budget.
    unsafe statePointer(cpu).pointee.storeRelease(0)
    control.storeSeqCst(Self.inactiveAfter(active))
    while parked.loadSeqCst() != 0 {
      _ = wait()
    }
    owner.storeSeqCst(UInt32.max)
    return outcome
  }

  /// Release a complete resumable stop owned by `cpu`. Every remote CPU must
  /// still be held in the exact generation; this refuses partial or terminal
  /// state rather than converting machine corruption into a running system.
  /// The release is synchronous in the control plane: after the inactive
  /// sequence is published, `pause` is repeated until every entered CPU has
  /// restored its payload and withdrawn its count. The requester's own
  /// payload is board evidence only; if the composition changed it, applying
  /// that evidence to the still-running requester is composition-specific
  /// trap/return work outside this primitive.
  // Invariant: remote slots are checked against the exact active control
  // before publication. Each remote CPU's release path orders its restore
  // before decrementing `parked`, so reaching zero proves every payload
  // restore completed.
  @_semantics("tarwin.context.any")
  public borrowing func releaseAll(
    from cpu: UInt32,
    pause: () -> Void
  ) -> Bool {
    guard cpu < cpuCount else { return false }
    let active = control.loadSeqCst()
    guard active & Self.activeBit != 0,
      active & Self.terminalBit == 0,
      owner.loadSeqCst() == cpu,
      parked.loadSeqCst() == cpuCount - 1,
      unsafe statePointer(cpu).pointee.loadSeqCst() == active
    else { return false }

    var target: UInt32 = 0
    while target < cpuCount {
      if target != cpu,
        unsafe statePointer(target).pointee.loadSeqCst() != active
      {
        return false
      }
      target += 1
    }

    unsafe statePointer(cpu).pointee.storeRelease(0)
    control.storeSeqCst(Self.inactiveAfter(active))
    while parked.loadSeqCst() != 0 {
      pause()
    }
    owner.storeSeqCst(UInt32.max)
    return true
  }
}
