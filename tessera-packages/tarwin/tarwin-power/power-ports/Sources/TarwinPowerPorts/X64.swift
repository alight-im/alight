#if !hasFeature(Embedded) || arch(x86_64)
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
  /// A processor-control port read is not entered: nothing the kernel has
  /// reads an I/O port for the idle path, so `_CST` states of that kind
  /// are withdrawn and the CPU uses its other states.
  public func x64IdleAdmits(
    _ entry: IdleEntry, capabilities: X64MonitorWaitCapabilities
  ) -> Bool {
    guard capabilities.usable else { return false }
    switch entry {
    case .architectural: return true
    case .monitorWait(let parameter):
      return x64IdleHint(parameter, capabilities: capabilities) != nil
    case .firmwareCall, .portRead: return false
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
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// One x64 CPU's way into its idle states for one pass of its idle loop.
  /// The loop reads the CPU's wake word, decides there is nothing to run,
  /// and makes the port with the value it read: a wake sent since then ends
  /// the pass instead of being slept through.
  public struct X64IdlePort: IdleEntryPort, Sendable {
    private let capabilities: X64MonitorWaitCapabilities
    private let word: X64IdleWakeWord
    private let expected: UInt64
    private let clearBuffers: Bool

    /// Nil on a CPU without usable MONITOR/MWAIT. `clearBuffers` overwrites
    /// the CPU's buffers before each wait (section 25.8).
    public init?(
      capabilities: X64MonitorWaitCapabilities, word: X64IdleWakeWord, expected: UInt64,
      clearBuffers: Bool
    ) {
      guard capabilities.usable else { return nil }
      self.capabilities = capabilities
      self.word = word
      self.expected = expected
      self.clearBuffers = clearBuffers
    }

    public func admits(_ entry: IdleEntry) -> Bool {
      x64IdleAdmits(entry, capabilities: capabilities)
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
      case .firmwareCall, .portRead:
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
#endif
