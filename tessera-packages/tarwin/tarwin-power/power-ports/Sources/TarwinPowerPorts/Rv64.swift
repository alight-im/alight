#if !hasFeature(Embedded) || arch(riscv64)
  import TarwinArchRv64
  import TarwinPower

  /// The SBI suspend type an idle state's firmware parameter names. Nil
  /// when firmware has no hart state management or the value is reserved.
  public func rvIdleSuspendType(_ parameter: UInt32, firmwareIdle: Bool) -> RvHartSuspendType? {
    firmwareIdle ? RvHartSuspendType(rawValue: parameter) : nil
  }

  /// Whether an rv64 hart can enter a state described this way: the wait
  /// instruction always, a firmware call when `hart_suspend` exists and the
  /// parameter is a suspend type. `firmwareIdle` is false on a hart that
  /// has no suspend block.
  public func rvIdleAdmits(_ entry: IdleEntry, firmwareIdle: Bool) -> Bool {
    switch entry {
    case .architectural: true
    case .firmwareCall(let parameter):
      rvIdleSuspendType(parameter, firmwareIdle: firmwareIdle) != nil
    case .monitorWait, .portRead: false
    }
  }

  /// What `hart_suspend` came to, for the idle entry path. A request
  /// firmware answered with an error, or with a word it cannot return, is a
  /// state this firmware does not take.
  public func rvIdleStay(_ outcome: RvFirmwareIdleOutcome) -> IdleStay {
    switch outcome {
    case .woke(let contextLost): .stayed(contextLost: contextLost)
    case .refused: .refused
    case .failure, .malformed: .rejected
    }
  }

  /// What the machine can do for an rv64 hart's idle states: context is
  /// restored where the hart has a suspend block. Whether a timer outside
  /// the hart can wake it is the board's knowledge.
  public func rvIdleCapabilities(
    suspendBlock: Bool, wakesWithoutLocalTimer: Bool
  ) -> IdleCapabilities {
    IdleCapabilities(
      wakesWithoutLocalTimer: wakesWithoutLocalTimer, restoresContext: suspendBlock)
  }
#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// One rv64 hart's way into its idle states. Make one per hart, on any
  /// hart; only the hart whose suspend block it holds enters with it.
  public struct RvIdlePort: IdleEntryPort, Sendable {
    private let context: RvSuspendContext?

    /// A hart that idles in the wait instruction only.
    public init() { context = nil }

    /// A hart that also enters firmware states, saving its registers in
    /// `context`. Where firmware has no hart state management the port
    /// admits the wait instruction alone.
    public init(context: RvSuspendContext) {
      self.context = rvFirmwareIdleAvailable() ? context : nil
    }

    /// Whether the hart enters firmware states at all.
    public var entersFirmwareStates: Bool { context != nil }

    public func admits(_ entry: IdleEntry) -> Bool {
      rvIdleAdmits(entry, firmwareIdle: context != nil)
    }

    public func enter(_ entry: IdleEntry) -> IdleStay {
      switch entry {
      case .architectural:
        // WFI ends on an interrupt pending and enabled in sie whether or
        // not sstatus.SIE is set.
        rv64WaitForInterrupt()
        return .stayed(contextLost: false)
      case .firmwareCall(let parameter):
        guard let context, let type = rvIdleSuspendType(parameter, firmwareIdle: true)
        else { return .rejected }
        return rvIdleStay(enterRvFirmwareIdle(type, context: context))
      case .monitorWait, .portRead:
        return .rejected
      }
    }
  }
#endif
