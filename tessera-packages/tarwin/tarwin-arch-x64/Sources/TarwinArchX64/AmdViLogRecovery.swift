/// Exact AMD-Vi event-log and enhanced-PPR-log overflow recovery programs
/// (Tarwin §18.1). These plans do not decode records, service faults, allocate
/// rings or perform MMIO. They make the architectural control/status transition
/// after the unit owner has drained every valid record explicit and exact.
///
/// Overflow is not a transient error to be hidden. Hardware stopped production
/// because software did not consume quickly enough. The owner must first drain
/// the ring through `X64AmdViLogCursor`, publish the final head and accept the
/// loss or recovery policy implied by any records that could not be produced.
/// Only then may this control-plane program acknowledge overflow and restart
/// logging.

/// Which AMD-Vi sixteen-byte record log is being recovered. Guest-APIC logging
/// is outside Tarwin's supported machine profile and deliberately has no case.
public enum X64AmdViRecoverableLog: UInt8, Equatable, Sendable {
  case event = 0
  case pageRequest = 1

  @_semantics("tarwin.context.any")
  public var overflowStatusBit: UInt64 {
    switch self {
    case .event: return X64AmdViStatus.eventLogOverflow
    case .pageRequest: return X64AmdViStatus.pageRequestOverflow
    }
  }

  @_semantics("tarwin.context.any")
  public var runningStatusBit: UInt64 {
    switch self {
    case .event: return X64AmdViStatus.eventLogRunning
    case .pageRequest: return X64AmdViStatus.pageRequestsRunning
    }
  }
}

/// One operation in an exact AMD-Vi log-recovery program. Exact control
/// readback is required after every control write. Status acknowledgement is
/// mask-based because interrupt, running and other W1C bits are asynchronous
/// machine evidence and must not be required to have a whole-register value.
public struct X64AmdViLogRecoveryOperation: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// Write the associated control image to the control register.
    case writeControl(UInt64)
    /// Read the control register and require exactly the associated image.
    case verifyControl(UInt64)
    /// Write the associated W1C acknowledgement value to the status register.
    case acknowledgeStatus(UInt64)
    /// Read status and require every bit in the associated mask to be clear.
    case requireStatusClear(UInt64)
    /// Read status until every bit in the associated mask is clear. The unit
    /// owner supplies the bounded polling and timeout policy.
    case pollStatusClear(UInt64)
    /// Read status until every bit in the associated mask is set. The unit
    /// owner supplies the bounded polling and timeout policy.
    case pollStatusSet(UInt64)
  }

  public let register: UInt32
  public let kind: Kind

  @_semantics("tarwin.context.any")
  public init(register: UInt32, kind: Kind) {
    self.register = register
    self.kind = kind
  }
}

/// A validated overflow-recovery control-plane program for one AMD-Vi log.
///
/// The sequence is fixed. Before mutating anything, composition polls until
/// hardware reports the log stopped. It then writes and proves the image with
/// both logging and its interrupt disabled, acknowledges exactly the overflow
/// bit, proves that bit clear, restores the interrupt while production is
/// still disabled, proves that intermediate image, re-enables production with
/// the original complete image, proves it and polls the running bit. Restoring
/// the interrupt before the log preserves the architectural edge ownership:
/// a newly produced record cannot arrive while notification is still masked.
public struct X64AmdViLogRecoveryPlan: Equatable, Sendable {
  public let log: X64AmdViRecoverableLog
  public let control: X64AmdViControl
  public let stoppedControl: X64AmdViControl
  public let interruptOnlyControl: X64AmdViControl
  public let overflowStatusBit: UInt64
  public let runningStatusBit: UInt64

  /// Construct a recovery program only from exact overflow machine evidence.
  /// Nil means no write is permitted: the log is still running, the overflow
  /// bit is absent, the supplied control is not the unit-enabled image with
  /// both production and interrupt ownership enabled, or the control bits are
  /// internally inconsistent for the selected log.
  ///
  /// `control` is the image composition proved before overflow and will restore
  /// at the end. The initial status is evidence used for pre-access admission;
  /// the first operation nevertheless polls the running bit clear because time
  /// passes between observation and recovery.
  @_semantics("tarwin.context.any")
  public init?(
    log: X64AmdViRecoverableLog,
    control: X64AmdViControl,
    initialStatus: X64AmdViStatus
  ) {
    overflowStatusBit = log.overflowStatusBit
    runningStatusBit = log.runningStatusBit
    guard control.unitEnabled,
      initialStatus.rawValue & overflowStatusBit != 0,
      initialStatus.rawValue & runningStatusBit == 0
    else { return nil }

    switch log {
    case .event:
      guard control.eventLogEnabled, control.eventInterruptEnabled else { return nil }
      stoppedControl = control
        .withEventInterruptEnabled(false)
        .withEventLogEnabled(false)
      interruptOnlyControl = stoppedControl.withEventInterruptEnabled(true)
    case .pageRequest:
      guard control.pageRequestLogEnabled, control.pageRequestInterruptEnabled,
        control.pageRequestsEnabled
      else { return nil }
      stoppedControl = control
        .withPageRequestInterruptEnabled(false)
        .withPageRequestLogEnabled(false)
      interruptOnlyControl = stoppedControl.withPageRequestInterruptEnabled(true)
    }
    self.log = log
    self.control = control
  }

  /// Ten operations: initial stopped poll, three control write/readback
  /// pairs, one overflow acknowledgement and mask verification, then the
  /// final running poll.
  public static let operationCount = 10

  private static func writeControl(_ image: X64AmdViControl) -> X64AmdViLogRecoveryOperation {
    X64AmdViLogRecoveryOperation(
      register: X64AmdViRegister.control, kind: .writeControl(image.rawValue))
  }

  private static func verifyControl(_ image: X64AmdViControl) -> X64AmdViLogRecoveryOperation {
    X64AmdViLogRecoveryOperation(
      register: X64AmdViRegister.control, kind: .verifyControl(image.rawValue))
  }

  /// Operation at a fixed program index, or nil outside `0..<10`.
  @_semantics("tarwin.context.any")
  public func operation(at index: Int) -> X64AmdViLogRecoveryOperation? {
    switch index {
    case 0:
      return X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.status, kind: .pollStatusClear(runningStatusBit))
    case 1:
      return Self.writeControl(stoppedControl)
    case 2:
      return Self.verifyControl(stoppedControl)
    case 3:
      return X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.status, kind: .acknowledgeStatus(overflowStatusBit))
    case 4:
      return X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.status, kind: .requireStatusClear(overflowStatusBit))
    case 5:
      return Self.writeControl(interruptOnlyControl)
    case 6:
      return Self.verifyControl(interruptOnlyControl)
    case 7:
      return Self.writeControl(control)
    case 8:
      return Self.verifyControl(control)
    case 9:
      return X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.status, kind: .pollStatusSet(runningStatusBit))
    default:
      return nil
    }
  }
}
