import KCore

/// The lowest ASID an address space may be given. ASID 0 stays with roots
/// loaded without an identifier: the kernel root, the transition root, and
/// every user root on a machine that runs without ASIDs.
public let rvFirstUserASID = 1

/// The number of ASID bits a hart implements, from what satp read back after
/// every ASID bit was written as one (the privileged architecture's way to
/// find ASIDLEN). The implemented bits are the low ones; anything else is
/// read as no ASIDs.
@_semantics("tarwin.context.any")
public func rvASIDBits(satpReadBack value: UInt64) -> UInt8 {
  let field = (value >> 44) & Rv64Satp.asidMask
  guard field & (field &+ 1) == 0 else { return 0 }
  return UInt8(truncatingIfNeeded: field.nonzeroBitCount)
}

/// ASIDs a machine whose harts implement `bits` ASID bits has: the
/// `capacity` of its `ContextIDGenerations` (decision AR-055). nil for a
/// width satp cannot hold, and for none: such a machine switches with
/// `switchRv64UserRootUntagged`.
@_semantics("tarwin.context.any")
public func rvASIDCapacity(bits: UInt8) -> Int? {
  guard bits >= 1, bits <= 16 else { return nil }
  return 1 << Int(bits)
}

/// An address space's count of table edits whose invalidation was sent only
/// to the harts it was installed on, embedded in the pinned object that owns
/// the address space beside its `KernelContextID`.
///
/// A fence reaches only the hart that executes it, and a hart that switches
/// away from an address space keeps the translations cached under its ASID.
/// An edit therefore either reaches every hart, or advances this epoch
/// before it reads which harts have the address space installed and sends
/// the invalidation to those. A hart that installs the address space
/// afterwards sees an epoch it has not seen and drops what it cached under
/// the ASID (`RvProcessorASIDs.enter`).
public struct RvTranslationEpoch: ~Copyable {
  private let word = KernelAtomicUInt64(1)

  @_semantics("tarwin.context.any")
  public init() {}

  /// The epoch now. A switching hart reads it after it is recorded as
  /// running the address space where edits look for the harts to notify.
  @_semantics("tarwin.context.any")
  public borrowing func current() -> UInt64 { word.loadSeqCst() }

  /// Start a new epoch for an edit already stored in the tables, and return
  /// it. Called before the caller reads which harts run the address space:
  /// with both sides sequentially consistent, a hart the caller does not see
  /// running reads the new epoch when it switches in.
  @_semantics("tarwin.context.any")
  public borrowing func advance() -> UInt64 {
    var old = word.loadSeqCst()
    while true {
      let result = word.compareExchangeSeqCst(expected: old, desired: old &+ 1)
      if result.exchanged { return old &+ 1 }
      old = result.original
    }
  }
}

/// One hart's record of the translations it may still hold under each ASID:
/// the epoch of the address space the last time everything this hart had
/// cached under that ASID was known to match the tables. Zero means not
/// known. Read and written by its own hart only, with interrupts masked.
@safe
public struct RvProcessorASIDs: ~Copyable {
  private let seen: UnsafeMutablePointer<UInt64>
  /// The number of ASIDs recorded: the machine's `rvASIDCapacity`.
  public let capacity: Int
  /// The identifier generation the entries belong to.
  public private(set) var generation: UInt64 = 0

  // Invariant: The caller of this `@unsafe` initializer vouches that
  // `storage` is pinned and given to this record alone for its lifetime; the
  // guard proved it holds `capacity` words, and only those are written.
  @_semantics("tarwin.context.any")
  @unsafe public init?(storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard capacity >= 2, capacity <= 65536, storage.count >= capacity,
      let base = storage.baseAddress
    else { return nil }
    unsafe self.seen = unsafe base
    self.capacity = capacity
    var index = 0
    while index < capacity {
      unsafe (base + index).pointee = 0
      index += 1
    }
  }

  /// Record that this hart is about to install `identifier` of `generation`
  /// for an address space whose epoch, read after the hart was recorded as
  /// running it, is `epoch`. `flushedAll` says the hart has just dropped
  /// every cached translation of every ASID. Returns whether the
  /// translations cached under the ASID may be kept; false means they must
  /// be fenced out before the ASID is installed.
  // Invariant: `identifier` is checked against `capacity`, the extent the
  // initializer's caller vouched for at `seen`.
  @_semantics("tarwin.context.any")
  public mutating func enter(
    identifier: UInt16, generation: UInt64, flushedAll: Bool, epoch: UInt64
  ) -> Bool {
    precondition(Int(identifier) < capacity && epoch != 0, "RvProcessorASIDs: bad entry")
    if flushedAll || generation != self.generation {
      // Identifiers of another generation name other address spaces. The
      // allocator asks for the flush on this hart's first switch in a
      // generation; without it nothing here may be kept.
      var index = 0
      while index < capacity {
        unsafe (seen + index).pointee = 0
        index += 1
      }
      self.generation = generation
    }
    let slot = unsafe seen + Int(identifier)
    let keep = unsafe flushedAll || slot.pointee == epoch
    unsafe slot.pointee = epoch
    return keep
  }

  /// Record that this hart has completed the invalidation of the edit that
  /// started `epoch` in the address space holding `identifier` of
  /// `generation`, whether or not that address space is installed now. The
  /// record moves forward only from the epoch just before it: an edit this
  /// hart has not invalidated for still makes its next switch drop the ASID.
  // Invariant: `identifier` is checked against `capacity`, the extent the
  // initializer's caller vouched for at `seen`.
  @_semantics("tarwin.context.any")
  public mutating func acknowledge(identifier: UInt16, generation: UInt64, epoch: UInt64) {
    guard Int(identifier) < capacity, generation == self.generation, epoch > 1 else { return }
    let slot = unsafe seen + Int(identifier)
    if unsafe slot.pointee == epoch - 1 { unsafe slot.pointee = epoch }
  }

  /// The epoch this hart last saw for the address space holding
  /// `identifier`, or nil when what it holds under that ASID is not known.
  // Invariant: `identifier` is checked against `capacity`, the extent the
  // initializer's caller vouched for at `seen`.
  @_semantics("tarwin.context.any")
  public borrowing func lastSeen(identifier: UInt16) -> UInt64? {
    guard Int(identifier) < capacity else { return nil }
    let value = unsafe (seen + Int(identifier)).pointee
    return value == 0 ? nil : value
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_write_satp") private func writeSatpForSwitch(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_read_satp") private func readSatpForSwitch() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_sfence_vma")
  private func fenceForSwitch(_ rs1: UInt64, _ rs2: UInt64, _ everyASID: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_pause") private func relaxForSwitch()

  /// Drop every translation this hart has cached, in every ASID and global
  /// ones too, without reaching another hart.
  @_semantics("tarwin.context.any")
  public func rv64InvalidateLocalContexts() { fenceForSwitch(0, 0, 1) }

  /// The number of ASID bits this hart implements, found by writing every
  /// ASID bit of satp and reading it back. satp is restored and everything
  /// the hart cached is dropped before this returns, so nothing translated
  /// under the trial value stays. Interrupts are masked, and the root in
  /// force maps the kernel globally or translation is off.
  @_semantics("tarwin.context.any")
  public func rv64ProbeASIDBits() -> UInt8 {
    let live = readSatpForSwitch()
    writeSatpForSwitch(live | (Rv64Satp.asidMask << 44))
    let trial = readSatpForSwitch()
    writeSatpForSwitch(live)
    rv64InvalidateLocalContexts()
    return rvASIDBits(satpReadBack: trial)
  }

  /// Switch this hart to the user root at `rootPhysical` under the ASID the
  /// machine's allocator gives `context` (Tarwin section 18.3: ASIDs avoid
  /// flushes on switches). Nothing is invalidated when `processor` shows
  /// this hart saw the address space's current `epoch`; otherwise the ASID's
  /// translations are fenced out before it is installed. Everything is
  /// dropped first when the allocator started a new generation since this
  /// hart last switched. false means nothing changed: the allocator or the
  /// record is not one for `asidBits` bits with ASID 0 left out, or satp
  /// cannot name the root.
  // Invariant: The caller of this `@unsafe` function holds the root pinned
  // and complete (it shares the kernel half this code runs in, mapped
  // globally), runs with interrupts masked on hart index `cpu`, owns
  // `processor` as that hart's record, and passes the identifier word and
  // epoch of the address space the root belongs to. Before the call it
  // recorded this hart as running that address space where an edit looks for
  // the harts to send its invalidation to, with sequentially consistent
  // ordering: the epoch is read here after that, so an edit that did not
  // find this hart is seen as a new epoch. `asidBits` is what
  // `rv64ProbeASIDBits` found on every hart of the machine.
  @_semantics("tarwin.context.any")
  @unsafe public func switchRv64UserRoot(
    rootPhysical: UInt64, sv57: Bool, context: borrowing KernelContextID,
    identifiers: borrowing ContextIDGenerations, cpu: Int,
    epoch: borrowing RvTranslationEpoch, processor: inout RvProcessorASIDs, asidBits: UInt8
  ) -> Bool {
    guard let capacity = rvASIDCapacity(bits: asidBits), identifiers.capacity == capacity,
      processor.capacity == capacity, identifiers.firstIdentifier >= rvFirstUserASID,
      (sv57
        ? Rv64Satp.sv57(rootPhysical: rootPhysical, asid: 0)
        : Rv64Satp.sv48(rootPhysical: rootPhysical, asid: 0)) != nil
    else { return false }
    let assignment = identifiers.assign(context, cpu: cpu, pause: { relaxForSwitch() })
    if assignment.flushLocal { rv64InvalidateLocalContexts() }
    let keep = processor.enter(
      identifier: assignment.identifier, generation: assignment.generation,
      flushedAll: assignment.flushLocal, epoch: epoch.current())
    guard
      let value = sv57
        ? Rv64Satp.sv57(rootPhysical: rootPhysical, asid: assignment.identifier)
        : Rv64Satp.sv48(rootPhysical: rootPhysical, asid: assignment.identifier)
    else { return false }
    if !keep { fenceForSwitch(0, UInt64(assignment.identifier), 0) }
    writeSatpForSwitch(value)
    return true
  }

  /// `switchRv64UserRoot(rootPhysical:sv57:…)` for a finished root.
  // Invariant: As for the form above, whose contract the caller of this
  // `@unsafe` function takes on for `user`.
  @_semantics("tarwin.context.any")
  @unsafe public func switchRv64UserRoot(
    _ user: borrowing RvFinishedUserRoot, context: borrowing KernelContextID,
    identifiers: borrowing ContextIDGenerations, cpu: Int,
    epoch: borrowing RvTranslationEpoch, processor: inout RvProcessorASIDs, asidBits: UInt8
  ) -> Bool {
    unsafe switchRv64UserRoot(
      rootPhysical: user.physical, sv57: user.sv57, context: context, identifiers: identifiers,
      cpu: cpu, epoch: epoch, processor: &processor, asidBits: asidBits)
  }

  /// Switch this hart to the user root at `rootPhysical` on a machine that
  /// runs without ASIDs (its harts implement none, or fewer than it has
  /// harts): the root is installed under ASID 0 and every non-global
  /// translation cached under it is dropped, since a satp write by itself
  /// invalidates nothing. false means satp cannot name the root and nothing
  /// changed.
  // Invariant: The caller of this `@unsafe` function holds the root pinned
  // and complete (it shares the kernel half this code runs in, mapped
  // globally) and runs with interrupts masked.
  @_semantics("tarwin.context.any")
  @unsafe public func switchRv64UserRootUntagged(rootPhysical: UInt64, sv57: Bool) -> Bool {
    guard
      let value = sv57
        ? Rv64Satp.sv57(rootPhysical: rootPhysical, asid: 0)
        : Rv64Satp.sv48(rootPhysical: rootPhysical, asid: 0)
    else { return false }
    writeSatpForSwitch(value)
    fenceForSwitch(0, 0, 0)
    return true
  }
#endif
