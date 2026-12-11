import KCore

/// PCIDs a machine has: the `capacity` of its `ContextIDGenerations`
/// (decision AX-051). CR3[11:0] is twelve bits on every x64 CPU.
public let x64PCIDCapacity = 4096

/// The lowest PCID an address space may be given. PCID 0 stays with roots
/// loaded without an identifier: the kernel root, and every root before
/// CR4.PCIDE is set.
public let x64FirstUserPCID = 1

/// Whether CR4.PCIDE may be set on a CPU with these CPUID.01H:ECX bits.
@_semantics("tarwin.context.any")
public func x64PCIDSupported(cpuid1ECX: UInt32) -> Bool { cpuid1ECX & (1 << 17) != 0 }

/// Whether INVPCID exists on a CPU with these CPUID.(07H,0):EBX bits.
@_semantics("tarwin.context.any")
public func x64InvpcidSupported(cpuid7EBX: UInt32) -> Bool { cpuid7EBX & (1 << 10) != 0 }

/// An address space's count of table edits whose invalidation was sent only
/// to the CPUs it was installed on, embedded in the pinned object that owns
/// the address space beside its `KernelContextID`.
///
/// x64 has no instruction that reaches another CPU's translations (INVLPGB
/// aside), and a CPU that switches away from an address space keeps the
/// translations cached under its PCID. An edit therefore either reaches
/// every CPU, or advances this epoch before it reads which CPUs have the
/// address space installed and sends the invalidation to those. A CPU that
/// installs the address space afterwards sees an epoch it has not seen and
/// drops what it cached under the PCID (`X64ProcessorPCIDs.enter`).
public struct X64TranslationEpoch: ~Copyable {
  private let word = KernelAtomicUInt64(1)

  @_semantics("tarwin.context.any")
  public init() {}

  /// The epoch now. A switching CPU reads it after it is recorded as
  /// running the address space where edits look for the CPUs to notify.
  @_semantics("tarwin.context.any")
  public borrowing func current() -> UInt64 { word.loadSeqCst() }

  /// Start a new epoch for an edit already stored in the tables, and return
  /// it. Called before the caller reads which CPUs run the address space:
  /// with both sides sequentially consistent, a CPU the caller does not see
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

/// One CPU's record of the translations it may still hold under each PCID:
/// the epoch of the address space the last time everything this CPU had
/// cached under that PCID was known to match the tables. Zero means not
/// known. Read and written by its own CPU only, with interrupts masked.
@safe
public struct X64ProcessorPCIDs: ~Copyable {
  private let seen: UnsafeMutablePointer<UInt64>
  /// The identifier generation the entries belong to.
  public private(set) var generation: UInt64 = 0

  /// Words of storage one CPU's record needs.
  public static let words = x64PCIDCapacity

  // Invariant: The caller of this `@unsafe` initializer vouches that
  // `storage` is pinned and given to this record alone for its lifetime; the
  // guard proved it holds `words` words, and only those are written.
  @_semantics("tarwin.context.any")
  @unsafe public init?(storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.words, let base = storage.baseAddress else { return nil }
    unsafe self.seen = unsafe base
    var index = 0
    while index < Self.words {
      unsafe (base + index).pointee = 0
      index += 1
    }
  }

  /// Record that this CPU is about to install `identifier` of `generation`
  /// for an address space whose epoch, read after the CPU was recorded as
  /// running it, is `epoch`. `flushedAll` says the CPU has just dropped
  /// every cached translation of every PCID. Returns whether the
  /// translations cached under the PCID may be kept (CR3 bit 63); false
  /// means the CR3 load must drop them.
  // Invariant: `identifier` is checked against `words`, the extent the
  // initializer's caller vouched for at `seen`.
  @_semantics("tarwin.context.any")
  public mutating func enter(
    identifier: UInt16, generation: UInt64, flushedAll: Bool, epoch: UInt64
  ) -> Bool {
    precondition(Int(identifier) < Self.words && epoch != 0, "X64ProcessorPCIDs: bad entry")
    if flushedAll || generation != self.generation {
      // Identifiers of another generation name other address spaces. The
      // allocator asks for the flush on this CPU's first switch in a
      // generation; without it nothing here may be kept.
      var index = 0
      while index < Self.words {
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

  /// Record that this CPU has completed the invalidation of the edit that
  /// started `epoch` in the address space holding `identifier` of
  /// `generation`, whether or not that address space is installed now. The
  /// record moves forward only from the epoch just before it: an edit this
  /// CPU has not invalidated for still makes its next switch drop the PCID.
  // Invariant: `identifier` is checked against `words`, the extent the
  // initializer's caller vouched for at `seen`.
  @_semantics("tarwin.context.any")
  public mutating func acknowledge(identifier: UInt16, generation: UInt64, epoch: UInt64) {
    guard Int(identifier) < Self.words, generation == self.generation, epoch > 1 else { return }
    let slot = unsafe seen + Int(identifier)
    if unsafe slot.pointee == epoch - 1 { unsafe slot.pointee = epoch }
  }

  /// The epoch this CPU last saw for the address space holding
  /// `identifier`, or nil when what it holds under that PCID is not known.
  // Invariant: `identifier` is checked against `words`, the extent the
  // initializer's caller vouched for at `seen`.
  @_semantics("tarwin.context.any")
  public borrowing func lastSeen(identifier: UInt16) -> UInt64? {
    guard Int(identifier) < Self.words else { return nil }
    let value = unsafe (seen + Int(identifier)).pointee
    return value == 0 ? nil : value
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_cr3") private func writeCR3ForSwitch(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_cr3") private func readCR3ForSwitch() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_cr4") private func readCR4ForSwitch() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_write_cr4") private func writeCR4ForSwitch(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_pause") private func relaxForSwitch()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_invpcid_all") private func invpcidAllExceptGlobal()

  /// Whether this CPU runs with PCIDs (CR4.PCIDE).
  @_semantics("tarwin.context.any")
  public func x64PCIDsEnabled() -> Bool { readCR4ForSwitch() & X64CR4.pcide != 0 }

  /// Turn PCIDs on for this CPU. `cpuid1ECX` is the CPU's own
  /// CPUID.01H:ECX. Refused, with nothing changed, when the CPU has no
  /// PCIDs or the live CR3 has a nonzero low field, which CR4.PCIDE would
  /// turn into a PCID (the architecture faults on that write). The live
  /// root continues as PCID 0.
  @_semantics("tarwin.context.any")
  public func x64EnablePCIDs(cpuid1ECX: UInt32) -> Bool {
    let control = readCR4ForSwitch()
    if control & X64CR4.pcide != 0 { return true }
    guard x64PCIDSupported(cpuid1ECX: cpuid1ECX), readCR3ForSwitch() & 4095 == 0 else {
      return false
    }
    writeCR4ForSwitch(control | X64CR4.pcide)
    return true
  }

  /// Drop every translation this CPU has cached under every PCID, without
  /// reaching another CPU. With INVPCID it is the all-contexts form that
  /// keeps global (kernel-half) translations; without it, CR4.PGE is
  /// changed and restored, which drops global ones as well. Interrupts are
  /// masked.
  @_semantics("tarwin.context.any")
  public func x64InvalidateLocalContexts(invpcid: Bool) {
    if invpcid {
      invpcidAllExceptGlobal()
      return
    }
    let control = readCR4ForSwitch()
    writeCR4ForSwitch(control ^ (1 << 7))
    writeCR4ForSwitch(control)
  }

  /// Switch this CPU to the user root at `rootPhysical` under the PCID the
  /// machine's allocator gives `context` (Tarwin section 18.3: PCIDs avoid
  /// flushes on switches). The translations cached under the PCID are kept
  /// (CR3 bit 63) when `processor` shows this CPU saw the address space's
  /// current `epoch`; otherwise the CR3 load drops them. All PCIDs are
  /// dropped first when the allocator started a new generation since this
  /// CPU last switched. `lam` is written into the same architectural CR3
  /// value; composition must pass `.disabled` on a machine without LAM
  /// evidence and must keep one address space's mode stable while any CPU
  /// can hold its translations. false means nothing changed: PCIDs are off,
  /// the allocator is not one for PCIDs 1...4095, or the root is not a root
  /// address of `paBits` bits.
  // Invariant: The caller of this `@unsafe` function holds the root pinned
  // and complete (it shares the kernel half this code runs in), runs with
  // interrupts masked on CPU `cpu`, owns `processor` as that CPU's record,
  // and passes the identifier word and epoch of the address space the root
  // belongs to. Before the call it recorded this CPU as running that address
  // space where an edit looks for the CPUs to send its invalidation to, with
  // sequentially consistent ordering: the epoch is read here after that, so
  // an edit that did not find this CPU is seen as a new epoch. `invpcid` is
  // true only on a CPU that has the instruction.
  @_semantics("tarwin.context.any")
  @unsafe public func switchX64UserRoot(
    rootPhysical: UInt64, paBits: UInt8, context: borrowing KernelContextID,
    identifiers: borrowing ContextIDGenerations, cpu: Int,
    epoch: borrowing X64TranslationEpoch, processor: inout X64ProcessorPCIDs, invpcid: Bool,
    lam: X64LinearAddressMaskingMode = .disabled
  ) -> Bool {
    guard identifiers.capacity == x64PCIDCapacity,
      identifiers.firstIdentifier >= x64FirstUserPCID, x64PCIDsEnabled(),
      x64CR3Value(
        rootPhysical: rootPhysical, paBits: paBits, pcid: 0, pcidEnabled: true, noFlush: false,
        lam: lam)
        != nil
    else { return false }
    let assignment = identifiers.assign(context, cpu: cpu, pause: { relaxForSwitch() })
    if assignment.flushLocal { x64InvalidateLocalContexts(invpcid: invpcid) }
    let keep = processor.enter(
      identifier: assignment.identifier, generation: assignment.generation,
      flushedAll: assignment.flushLocal, epoch: epoch.current())
    guard
      let value = x64CR3Value(
        rootPhysical: rootPhysical, paBits: paBits, pcid: assignment.identifier,
        pcidEnabled: true, noFlush: keep, lam: lam)
    else { return false }
    writeCR3ForSwitch(value)
    return true
  }

  /// `switchX64UserRoot(rootPhysical:paBits:…)` for a finished root.
  // Invariant: As for the form above, whose contract the caller of this
  // `@unsafe` function takes on for `user`.
  @_semantics("tarwin.context.any")
  @unsafe public func switchX64UserRoot(
    _ user: borrowing X64FinishedUserRoot, context: borrowing KernelContextID,
    identifiers: borrowing ContextIDGenerations, cpu: Int,
    epoch: borrowing X64TranslationEpoch, processor: inout X64ProcessorPCIDs, invpcid: Bool,
    lam: X64LinearAddressMaskingMode = .disabled
  ) -> Bool {
    unsafe switchX64UserRoot(
      rootPhysical: user.physical, paBits: user.paBits, context: context,
      identifiers: identifiers, cpu: cpu, epoch: epoch, processor: &processor, invpcid: invpcid,
      lam: lam)
  }
#endif
