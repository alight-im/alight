import KCore

/// Idle states entered with MONITOR and MWAIT (Tarwin sections 12.7 and
/// 26.1; decision AX-053).
///
/// An x64 idle state is a hint passed to MWAIT: the CPU stops in the state
/// until an interrupt arrives or another CPU stores to the line the waiting
/// CPU monitors. Unlike the firmware idle states of aarch64 and rv64, every
/// register the kernel uses is retained in every state; what a deep state
/// can stop is the local APIC timer (`X64IdleRetention`).

/// What CPUID says about MONITOR and MWAIT on this CPU.
public struct X64MonitorWaitCapabilities: Equatable, Sendable {
  /// MONITOR and MWAIT exist (CPUID.1:ECX bit 3).
  public let present: Bool
  /// The smallest and largest monitored line, in bytes (CPUID.5 EAX, EBX).
  public let smallestLine: UInt32
  public let largestLine: UInt32
  /// MWAIT accepts ECX bit 0: an interrupt ends the wait with RFLAGS.IF
  /// clear (CPUID.5:ECX bits 0 and 1).
  public let interruptBreak: Bool
  /// CPUID.5 EDX: four bits per C-state, C0 first, the number of its
  /// sub-states MWAIT accepts.
  public let subStates: UInt32

  /// - Parameters:
  ///   - cpuid1ECX: CPUID leaf 1, ECX.
  ///   - leaf5: CPUID leaf 5, or zeros on a CPU whose highest basic leaf is
  ///     below 5.
  @_semantics("tarwin.context.any")
  public init(cpuid1ECX: UInt32, leaf5: (eax: UInt32, ebx: UInt32, ecx: UInt32, edx: UInt32)) {
    present = cpuid1ECX & (1 << 3) != 0
    smallestLine = leaf5.eax & 0xffff
    largestLine = leaf5.ebx & 0xffff
    interruptBreak = leaf5.ecx & 3 == 3
    subStates = leaf5.ecx & 1 != 0 ? leaf5.edx : 0
  }

  /// Whether MONITOR and MWAIT can be used at all: the instructions exist
  /// and the line sizes, where the CPU reports them, make sense. A CPU that
  /// has the instructions and reports no line size (some virtual CPUs) is
  /// usable: the size only decides how much memory the wake word is given
  /// to itself, and too little costs a wait that ends early, never a wake
  /// that is lost.
  @_semantics("tarwin.context.any")
  public var usable: Bool {
    present && largestLine & (largestLine &- 1) == 0 && smallestLine <= largestLine
  }

  /// How many sub-states of C-state `cState` (0 to 7) MWAIT accepts.
  @_semantics("tarwin.context.any")
  public func subStateCount(cState: Int) -> Int {
    guard cState >= 0, cState <= 7 else { return 0 }
    return Int(subStates >> UInt32(cState * 4) & 0xf)
  }

  /// Whether MWAIT accepts `hint` here with interrupts delivered as
  /// `delivery` says. C1 with sub-state 0 is accepted on every CPU that has
  /// MWAIT, enumerated or not: it is the state the instruction is defined
  /// with. Every other hint must be enumerated. Holding the interrupt
  /// pending needs the interrupt-break extension.
  @_semantics("tarwin.context.any")
  public func admits(_ hint: X64IdleHint, delivery: X64IdleInterruptDelivery) -> Bool {
    guard usable, delivery == .taken || interruptBreak else { return false }
    if hint == .c1 { return true }
    return hint.subState < subStateCount(cState: hint.cState)
  }

  /// The alignment and the size of the block that holds a CPU's wake word:
  /// whole monitored lines, and whole cache lines, so that no other store
  /// ends a wait.
  @_semantics("tarwin.context.any")
  public var wakeBlockBytes: Int { Int(largestLine > 64 ? largestLine : 64) }
}

/// What happens to the interrupt that ends a wait. The caller of
/// `x64MonitorWait` has interrupts masked on entry and on return in both.
public enum X64IdleInterruptDelivery: Equatable, Sendable {
  /// The interrupt ends the wait and stays pending (MWAIT's ECX bit 0); it
  /// is taken where the caller unmasks. The form to use where the CPU has
  /// the extension: the idle loop looks at its conditions again before any
  /// handler runs.
  case heldPending
  /// Interrupts are unmasked for the wait alone and the interrupt that ends
  /// it is taken inside the call, as with HLT. For CPUs without the
  /// extension.
  case taken
}

/// The EAX hint of MWAIT: bits 7 to 4 are the C-state minus one (so 15 is
/// C0), bits 3 to 0 the sub-state. ACPI `_CST` and `_LPI` describe an MWAIT
/// state with exactly this word.
public struct X64IdleHint: Equatable, Sendable {
  public let rawValue: UInt32

  /// C1, sub-state 0.
  public static let c1 = Self(unchecked: 0)

  @_semantics("tarwin.context.any")
  private init(unchecked rawValue: UInt32) { self.rawValue = rawValue }

  /// Nil for a word with any bit above the eight the instruction defines.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt32) {
    guard rawValue <= 0xff else { return nil }
    self.rawValue = rawValue
  }

  /// Nil unless `cState` is 0 to 15 and `subState` 0 to 15.
  @_semantics("tarwin.context.any")
  public init?(cState: Int, subState: Int) {
    guard cState >= 0, cState <= 15, subState >= 0, subState <= 15 else { return nil }
    rawValue = UInt32((cState + 15) & 15) << 4 | UInt32(subState)
  }

  /// The C-state the hint names: 0 for C0, 1 for C1 and so on.
  @_semantics("tarwin.context.any")
  public var cState: Int { Int((rawValue >> 4 &+ 1) & 15) }

  @_semantics("tarwin.context.any")
  public var subState: Int { Int(rawValue & 15) }
}

/// What keeps running while an x64 CPU is in an idle state. No state loses
/// register contents; these two are what the scheduler has to know.
public struct X64IdleRetention: Equatable, Sendable {
  /// The local APIC timer runs at a constant rate in every state (ARAT,
  /// CPUID.6:EAX bit 2). Without it the timer may stop in any state deeper
  /// than C1, and the idle loop needs another wake source for a deadline.
  public let timerAlwaysRuns: Bool
  /// The time-stamp counter runs at a constant rate in every state
  /// (CPUID.80000007H:EDX bit 8).
  public let counterAlwaysRuns: Bool

  @_semantics("tarwin.context.any")
  public init(cpuid6EAX: UInt32, cpuid80000007EDX: UInt32) {
    timerAlwaysRuns = cpuid6EAX & (1 << 2) != 0
    counterAlwaysRuns = cpuid80000007EDX & (1 << 8) != 0
  }

  /// Whether the local APIC timer may stop while the CPU waits in `hint`.
  @_semantics("tarwin.context.any")
  public func stopsLocalTimer(_ hint: X64IdleHint) -> Bool {
    !timerAlwaysRuns && hint.cState != 1 && hint.cState != 0
  }
}

/// How `x64MonitorWait` ended.
public enum X64MonitorWaitOutcome: Equatable, Sendable {
  /// Nothing was executed: interrupts were not masked, or this CPU does not
  /// accept the hint with that delivery.
  case refused
  /// The wake word had already moved on; the CPU did not wait.
  case signalled
  /// The CPU waited and something ended the wait: an interrupt (still
  /// pending or already handled, as the delivery says), a store to the wake
  /// word, or nothing at all. A wait may end early for no reason the caller can
  /// see, so the caller looks at its own conditions again.
  case woke
}

/// Whether the address can hold a CPU's wake block: canonical upper half
/// and aligned to the block size.
@_semantics("tarwin.context.any")
func x64WakeBlockIsValid(address: UInt64, bytes: Int, blockBytes: Int) -> Bool {
  blockBytes >= 64 && blockBytes & (blockBytes - 1) == 0 && bytes >= blockBytes
    && address >> 47 == 0x1ffff && address & UInt64(blockBytes - 1) == 0
    && address <= UInt64.max - UInt64(bytes) + 1
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_monitor_wait")
  private func monitorWait(
    _ hint: UInt64, _ flags: UInt64, _ word: UInt64, _ expected: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_wake_word_load") private func wakeWordLoad(_ word: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_wake_word_signal") private func wakeWordSignal(_ word: UInt64) -> UInt64

  /// Read what this CPU's CPUID says about MONITOR and MWAIT.
  @_semantics("tarwin.context.any")
  public func x64ProbeMonitorWait() -> X64MonitorWaitCapabilities {
    var leaf1 = (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
    var leaf5 = (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
    var highest: UInt32 = 0
    withUnsafeMutableBytes(of: &leaf1) { raw in
      // Invariant: the tuple is four contiguous aligned UInt32 on this
      // stack frame, alive for the closure and seen through no other
      // type; the routine writes exactly four.
      let words = unsafe raw.bindMemory(to: UInt32.self)
      // Invariant: as above.
      _ = unsafe x64ReadCPUID(leaf: 0, subleaf: 0, into: words)
      // Invariant: as above; the buffer has four elements.
      highest = unsafe words[0]
      // Invariant: as above.
      _ = unsafe x64ReadCPUID(leaf: 1, subleaf: 0, into: words)
    }
    if highest >= 5 {
      withUnsafeMutableBytes(of: &leaf5) { raw in
        // Invariant: the tuple is four contiguous aligned UInt32 on this
        // stack frame, alive for the closure and seen through no other
        // type; the routine writes exactly four.
        _ = unsafe x64ReadCPUID(leaf: 5, subleaf: 0, into: raw.bindMemory(to: UInt32.self))
      }
    }
    return X64MonitorWaitCapabilities(cpuid1ECX: leaf1.2, leaf5: leaf5)
  }

  /// The word a CPU monitors while it waits, alone in a caller-owned,
  /// pinned block of whole monitored lines. Any CPU may `signal` it; the
  /// CPU that owns it passes the value it last read to `x64MonitorWait`.
  @safe public struct X64IdleWakeWord: @unchecked Sendable {
    private let address: UInt64

    /// Nil unless the block is in the kernel half, at least
    /// `capabilities.wakeBlockBytes` long and aligned to that. The block is
    /// zeroed.
    // Invariant: the caller of this `@unsafe` initializer owns `bytes`
    // writable pinned bytes at `storage` for as long as the value or a copy
    // of it exists and puts nothing else in them; the guard proved the
    // block covers what is zeroed here.
    @_semantics("tarwin.context.any")
    @unsafe public init?(
      storage: UnsafeMutableRawPointer, bytes: Int, capabilities: X64MonitorWaitCapabilities
    ) {
      let address = UInt64(UInt(bitPattern: storage))
      let block = capabilities.wakeBlockBytes
      guard capabilities.usable,
        x64WakeBlockIsValid(address: address, bytes: bytes, blockBytes: block)
      else { return nil }
      var offset = 0
      while offset < block {
        unsafe storage.storeBytes(of: 0, toByteOffset: offset, as: UInt64.self)
        offset += 8
      }
      self.address = address
    }

    /// The word's value now.
    @_semantics("tarwin.context.any")
    public func load() -> UInt64 { wakeWordLoad(address) }

    /// Advance the word, ending a wait on it, and return the new value.
    @_semantics("tarwin.context.any")
    public func signal() -> UInt64 { wakeWordSignal(address) }

    @_semantics("tarwin.context.any")
    fileprivate func wait(_ hint: X64IdleHint, flags: UInt64, expected: UInt64) -> UInt64 {
      monitorWait(UInt64(hint.rawValue), flags, address, expected)
    }
  }

  /// Wait in the idle state `hint` until an interrupt is pending or `word`
  /// no longer holds `expected`.
  ///
  /// The caller has interrupts masked and has read `expected` from the word
  /// before it last decided there was nothing to run; a wake sent since
  /// then is not lost. `clearBuffers` overwrites the CPU's buffers before
  /// the wait (section 25.8, same-core siblings).
  @_semantics("tarwin.context.any")
  public func x64MonitorWait(
    _ hint: X64IdleHint, capabilities: X64MonitorWaitCapabilities, word: X64IdleWakeWord,
    expected: UInt64, delivery: X64IdleInterruptDelivery = .heldPending,
    clearBuffers: Bool = false
  ) -> X64MonitorWaitOutcome {
    guard !x64InterruptsUnmasked(), capabilities.admits(hint, delivery: delivery)
    else { return .refused }
    let flags: UInt64 = (delivery == .heldPending ? 1 : 4) | (clearBuffers ? 2 : 0)
    switch word.wait(hint, flags: flags, expected: expected) {
    case 1: return .signalled
    default: return .woke
    }
  }
#endif
