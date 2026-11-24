#if !hasFeature(Embedded) || arch(x86_64)
  import Synchronization
  import TarwinArchX64
  import TarwinPower

  /// How the interrupt that ends an idle wait is delivered on this CPU:
  /// held pending where MWAIT has the interrupt-break extension, so the
  /// idle loop looks at its conditions before any handler runs; taken
  /// inside the wait elsewhere.
  public func x64IdleDelivery(
    _ capabilities: X64MonitorWaitCapabilities
  ) -> X64IdleInterruptDelivery {
    capabilities.interruptBreak ? .heldPending : .taken
  }

  /// The MWAIT hint an idle state's parameter names on this CPU. Nil when
  /// the value is not a hint or the CPU's CPUID leaf 5 does not report it.
  public func x64IdleHint(
    _ parameter: UInt32, capabilities: X64MonitorWaitCapabilities
  ) -> X64IdleHint? {
    guard let hint = X64IdleHint(rawValue: parameter),
      capabilities.admits(hint, delivery: x64IdleDelivery(capabilities))
    else { return nil }
    return hint
  }

  /// Whether an x64 CPU with MONITOR/MWAIT can enter a state described this
  /// way. The architectural wait is C1 through MWAIT, which ends on an
  /// interrupt with interrupts masked; a hint must be one the CPU reports.
  /// A processor-control port read is entered only where the board gave the
  /// port what such a read needs (`X64PortReadIdle`, `X64IdleInterruptWake`).
  public func x64IdleAdmits(
    _ entry: IdleEntry, capabilities: X64MonitorWaitCapabilities, portReads: Bool = false
  ) -> Bool {
    guard capabilities.usable else { return false }
    switch entry {
    case .architectural: return true
    case .monitorWait(let parameter):
      return x64IdleHint(parameter, capabilities: capabilities) != nil
    case .portRead(let port): return portReads && port != 0
    case .firmwareCall: return false
    }
  }

  /// Whether an x64 CPU without usable MONITOR/MWAIT can enter a state
  /// described this way. Its architectural wait is HLT; an MWAIT hint is
  /// not a state it has.
  public func x64HaltIdleAdmits(_ entry: IdleEntry, portReads: Bool) -> Bool {
    switch entry {
    case .architectural: return true
    case .portRead(let port): return portReads && port != 0
    case .monitorWait, .firmwareCall: return false
    }
  }

  /// What MWAIT came to, for the idle entry path. The hint was admitted
  /// before the wait, so a refusal is the caller's interrupts being on.
  public func x64IdleStay(_ outcome: X64MonitorWaitOutcome) -> IdleStay {
    switch outcome {
    case .woke: .stayed(contextLost: false)
    case .signalled: .woken
    case .refused: .refused
    }
  }

  /// What the machine can do for an x64 CPU's idle states: no state loses
  /// register context. Whether a timer outside the CPU can wake it (it
  /// need not where `X64IdleRetention.timerAlwaysRuns`) is the board's
  /// knowledge.
  public func x64IdleCapabilities(wakesWithoutLocalTimer: Bool) -> IdleCapabilities {
    IdleCapabilities(wakesWithoutLocalTimer: wakesWithoutLocalTimer, restoresContext: true)
  }

  /// What the board knows about idle states entered by reading a
  /// processor-control I/O port (`_CST` system I/O registers, the FADT's
  /// `P_LVL2` and `P_LVL3`). A board makes one only for a processor that
  /// keeps its caches coherent in every such state with nothing asked of
  /// the kernel: an idle entry does not say which C type a port is, so the
  /// port can neither turn bus-master arbitration off nor flush caches for
  /// the ones that would need it.
  public struct X64PortReadIdle: Equatable, Sendable {
    /// A port whose read has no effect (the ACPI power-management timer),
    /// read once after the processor-control port: the chipset may stop the
    /// processor a few instructions after the read, and those should not be
    /// the idle loop's. Nil when the board has none.
    public let settlePort: UInt16?

    /// Nil for a settle port of zero, which is not a port a table can name.
    public init?(settlePort: UInt16?) {
      guard settlePort != 0 else { return nil }
      self.settlePort = settlePort
    }
  }

  /// The wake of a CPU that waits where only an interrupt ends the wait:
  /// HLT, or a processor-control port read. Two words in caller-pinned
  /// memory. A waker advances the sequence and learns whether the CPU must
  /// also be sent an interrupt; the CPU says it is about to wait, looks at
  /// the sequence once more, and waits only if nothing was sent. Either the
  /// waker sees the CPU waiting, or the CPU sees the waker's advance.
  @safe public struct X64IdleInterruptWake: @unchecked Sendable {
    public static var byteCount: Int { 16 }

    private let sequence: UnsafeMutablePointer<Atomic<UInt64>>
    private let waiting: UnsafeMutablePointer<Atomic<UInt64>>

    /// Nil unless `storage` is 8-byte aligned and at least `byteCount` long.
    // Invariant: the caller of this `@unsafe` initializer owns `bytes`
    // writable pinned bytes at `storage` for as long as the value or a copy
    // of it exists and puts nothing else in them; the guard proved the two
    // words initialized here fit and are aligned.
    @unsafe public init?(storage: UnsafeMutableRawPointer, bytes: Int) {
      guard bytes >= Self.byteCount, UInt(bitPattern: storage) & 7 == 0,
        MemoryLayout<Atomic<UInt64>>.stride == 8
      else { return nil }
      let words = unsafe storage.bindMemory(to: Atomic<UInt64>.self, capacity: 2)
      unsafe words.initialize(to: Atomic(0))
      unsafe (words + 1).initialize(to: Atomic(0))
      unsafe sequence = words
      unsafe waiting = words + 1
    }

    /// The sequence now. The idle loop of a CPU without MONITOR/MWAIT reads
    /// it before it decides there is nothing to run.
    public func load() -> UInt64 {
      // Invariant: `init` initialized the word and the caller keeps it alive.
      unsafe sequence.pointee.load(ordering: .sequentiallyConsistent)
    }

    /// Wake the CPU: advance the sequence. True when the CPU is, or is
    /// about to be, in a wait that only an interrupt ends, so the caller
    /// must send it one.
    public func signal() -> Bool {
      // Invariant: as in `load`.
      unsafe sequence.pointee.add(1, ordering: .sequentiallyConsistent)
      return needsInterrupt
    }

    /// For a CPU whose wake is a MONITOR/MWAIT wake word: after advancing
    /// that word, whether the CPU must also be sent an interrupt.
    public var needsInterrupt: Bool {
      // Invariant: as in `load`.
      unsafe waiting.pointee.load(ordering: .sequentiallyConsistent) != 0
    }

    func arm() {
      // An exchange, not a store: it is ordered with a waker's advance.
      // Invariant: as in `load`.
      _ = unsafe waiting.pointee.exchange(1, ordering: .sequentiallyConsistent)
    }

    func disarm() {
      // Invariant: as in `load`.
      unsafe waiting.pointee.store(0, ordering: .sequentiallyConsistent)
    }
  }

  /// One wait that only an interrupt ends, on the calling CPU with
  /// interrupts masked. `current` reads the word wakers advance (the
  /// wake's own sequence, or the CPU's MONITOR/MWAIT word) and `expected`
  /// is what the idle loop read from it; `wait` stops the CPU until an
  /// interrupt is pending. A wake sent since the loop looked ends the pass
  /// without a wait, and one sent later comes with an interrupt.
  public func x64InterruptWait(
    wake: X64IdleInterruptWake, expected: UInt64, current: () -> UInt64, wait: () -> Void
  ) -> IdleStay {
    wake.arm()
    guard current() == expected else {
      wake.disarm()
      return .woken
    }
    wait()
    wake.disarm()
    return .stayed(contextLost: false)
  }
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  // Idle.S of TarwinPowerPortsX64Asm. Both are entered with RFLAGS.IF clear
  // and return with it clear; bit 1 of `flags` overwrites the CPU's buffers
  // (VERW) as the last thing before the wait.
  @_extern(c, "tarwin_power_x64_halt") private func halt(_ flags: UInt64)
  @_extern(c, "tarwin_power_x64_port_idle")
  private func portIdle(_ flags: UInt64, _ port: UInt64, _ settle: UInt64)

  private func bufferFlag(_ clearBuffers: Bool) -> UInt64 { clearBuffers ? 2 : 0 }

  /// Read a processor-control port on the calling CPU, interrupts masked.
  /// The chipset holds the processor in the state the port names until an
  /// interrupt is pending, which it then leaves pending for the caller.
  private func readProcessorControl(
    _ port: UInt16, _ policy: X64PortReadIdle, clearBuffers: Bool
  ) {
    if let settle = policy.settlePort {
      portIdle(bufferFlag(clearBuffers) | 4, UInt64(port), UInt64(settle))
    } else {
      portIdle(bufferFlag(clearBuffers), UInt64(port), 0)
    }
  }

  /// One x64 CPU's way into its idle states for one pass of its idle loop.
  /// The loop reads the CPU's wake word, decides there is nothing to run,
  /// and makes the port with the value it read: a wake sent since then ends
  /// the pass instead of being slept through.
  ///
  /// A waker advances the wake word, which ends an MWAIT. Where the port
  /// was given an `X64IdleInterruptWake` the CPU may instead be held by a
  /// processor-control port, which a store does not end: the waker then
  /// asks the wake's `needsInterrupt` and sends the CPU an interrupt when
  /// it says so.
  public struct X64IdlePort: IdleEntryPort, Sendable {
    private let capabilities: X64MonitorWaitCapabilities
    private let word: X64IdleWakeWord
    private let expected: UInt64
    private let clearBuffers: Bool
    private let portReads: X64PortReadIdle?
    private let wake: X64IdleInterruptWake?

    /// Nil on a CPU without usable MONITOR/MWAIT. `clearBuffers` overwrites
    /// the CPU's buffers before each wait (section 25.8). Port reads are
    /// entered only with both `portReads` and `wake`.
    public init?(
      capabilities: X64MonitorWaitCapabilities, word: X64IdleWakeWord, expected: UInt64,
      clearBuffers: Bool, portReads: X64PortReadIdle? = nil, wake: X64IdleInterruptWake? = nil
    ) {
      guard capabilities.usable else { return nil }
      self.capabilities = capabilities
      self.word = word
      self.expected = expected
      self.clearBuffers = clearBuffers
      self.portReads = wake == nil ? nil : portReads
      self.wake = wake
    }

    public func admits(_ entry: IdleEntry) -> Bool {
      x64IdleAdmits(entry, capabilities: capabilities, portReads: portReads != nil)
    }

    public func enter(_ entry: IdleEntry) -> IdleStay {
      let hint: X64IdleHint
      switch entry {
      case .architectural:
        hint = .c1
      case .monitorWait(let parameter):
        guard let named = x64IdleHint(parameter, capabilities: capabilities) else {
          return .rejected
        }
        hint = named
      case .portRead(let port):
        guard let portReads, let wake, port != 0 else { return .rejected }
        guard !x64InterruptsUnmasked() else { return .refused }
        return x64InterruptWait(
          wake: wake, expected: expected, current: { word.load() },
          wait: { readProcessorControl(port, portReads, clearBuffers: clearBuffers) })
      case .firmwareCall:
        return .rejected
      }
      let stay = x64IdleStay(
        x64MonitorWait(
          hint, capabilities: capabilities, word: word, expected: expected,
          delivery: x64IdleDelivery(capabilities), clearBuffers: clearBuffers))
      // The architectural wait has nothing to fall back to: with interrupts
      // on, the caller has broken the path's contract and no wait is safe.
      if entry == .architectural, stay == .refused { return .woken }
      return stay
    }
  }

  /// The idle states of an x64 CPU without usable MONITOR/MWAIT (most
  /// virtual CPUs, and processors whose firmware turned the instructions
  /// off), for one pass of its idle loop. The architectural wait is HLT,
  /// entered so that an interrupt arriving at any point after the loop's
  /// last look ends it; the interrupt is taken inside the wait.
  ///
  /// The loop reads `wake.load()`, decides there is nothing to run, and
  /// makes the port with the value it read. A waker calls `wake.signal()`
  /// and sends the CPU an interrupt when that returns true.
  public struct X64HaltIdlePort: IdleEntryPort, Sendable {
    private let wake: X64IdleInterruptWake
    private let expected: UInt64
    private let clearBuffers: Bool
    private let portReads: X64PortReadIdle?

    public init(
      wake: X64IdleInterruptWake, expected: UInt64, clearBuffers: Bool,
      portReads: X64PortReadIdle? = nil
    ) {
      self.wake = wake
      self.expected = expected
      self.clearBuffers = clearBuffers
      self.portReads = portReads
    }

    public func admits(_ entry: IdleEntry) -> Bool {
      x64HaltIdleAdmits(entry, portReads: portReads != nil)
    }

    public func enter(_ entry: IdleEntry) -> IdleStay {
      switch entry {
      case .architectural:
        // With interrupts on, the caller has broken the path's contract
        // and no wait is safe; there is nothing to fall back to.
        guard !x64InterruptsUnmasked() else { return .woken }
        return x64InterruptWait(
          wake: wake, expected: expected, current: { wake.load() },
          wait: { halt(bufferFlag(clearBuffers)) })
      case .portRead(let port):
        guard let portReads, port != 0 else { return .rejected }
        guard !x64InterruptsUnmasked() else { return .refused }
        return x64InterruptWait(
          wake: wake, expected: expected, current: { wake.load() },
          wait: { readProcessorControl(port, portReads, clearBuffers: clearBuffers) })
      case .monitorWait, .firmwareCall:
        return .rejected
      }
    }
  }
#endif
