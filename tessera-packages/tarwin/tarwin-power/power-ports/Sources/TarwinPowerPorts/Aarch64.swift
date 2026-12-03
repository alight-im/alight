#if !hasFeature(Embedded) || arch(arm64)
  import TarwinArchAarch64
  import TarwinPower

  /// The PSCI power state an idle state's firmware parameter names on a
  /// machine whose `CPU_SUSPEND` has these features. Nil when firmware has
  /// no suspend call or the parameter sets a bit its layout reserves.
  public func armIdlePowerState(
    _ parameter: UInt32, firmware: ArmPSCISuspendFeatures?
  ) -> ArmPSCIPowerState? {
    guard let firmware else { return nil }
    return ArmPSCIPowerState(rawValue: parameter, extendedFormat: firmware.extendedFormat)
  }

  /// Whether an aarch64 CPU can enter a state described this way: the wait
  /// instruction always, a firmware call when `CPU_SUSPEND` exists and the
  /// parameter is a power state of its layout. `firmware` is nil on a CPU
  /// that has no suspend block.
  public func armIdleAdmits(_ entry: IdleEntry, firmware: ArmPSCISuspendFeatures?) -> Bool {
    switch entry {
    case .architectural: true
    case .firmwareCall(let parameter): armIdlePowerState(parameter, firmware: firmware) != nil
    case .monitorWait, .portRead: false
    }
  }

  /// What `CPU_SUSPEND` came to, for the idle entry path. A request firmware
  /// answered with an error, or with a word it cannot return, is a state
  /// this firmware does not take.
  public func armIdleStay(_ outcome: ArmFirmwareIdleOutcome) -> IdleStay {
    switch outcome {
    case .woke(let contextLost): .stayed(contextLost: contextLost)
    case .refused: .refused
    case .failure, .malformed: .rejected
    }
  }

  /// What the machine can do for an aarch64 CPU's idle states: context is
  /// restored where the CPU has a suspend block. Whether a timer outside
  /// the CPU can wake it is the board's knowledge.
  public func armIdleCapabilities(
    suspendBlock: Bool, wakesWithoutLocalTimer: Bool
  ) -> IdleCapabilities {
    IdleCapabilities(
      wakesWithoutLocalTimer: wakesWithoutLocalTimer, restoresContext: suspendBlock)
  }
#endif

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// One aarch64 CPU's way into its idle states. Make one per CPU, on any
  /// CPU; only the CPU whose suspend block it holds enters with it.
  public struct ArmIdlePort: IdleEntryPort, Sendable {
    private let client: ArmPSCIClient?
    private let features: ArmPSCISuspendFeatures?
    private let context: ArmSuspendContext?

    /// A CPU that idles in the wait instruction only.
    public init() {
      client = nil
      features = nil
      context = nil
    }

    /// A CPU that also enters firmware states, saving its registers in
    /// `context`. Where firmware has no `CPU_SUSPEND` the port admits the
    /// wait instruction alone.
    public init(firmware: ArmPSCIClient, context: ArmSuspendContext) {
      let features = firmware.suspendFeatures()
      self.features = features
      client = features == nil ? nil : firmware
      self.context = features == nil ? nil : context
    }

    /// Whether the CPU enters firmware states at all.
    public var entersFirmwareStates: Bool { features != nil }

    public func admits(_ entry: IdleEntry) -> Bool {
      armIdleAdmits(entry, firmware: features)
    }

    public func enter(_ entry: IdleEntry) -> IdleStay {
      switch entry {
      case .architectural:
        // WFI ends on a pending interrupt whether or not it is masked.
        armWaitForInterrupt()
        return .stayed(contextLost: false)
      case .firmwareCall(let parameter):
        guard let client, let context,
          let state = armIdlePowerState(parameter, firmware: features)
        else { return .rejected }
        return armIdleStay(client.enterIdle(state, context: context))
      case .monitorWait, .portRead:
        return .rejected
      }
    }
  }
#endif
