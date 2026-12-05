// Structured logging boundary of DeviceKit.md section 21. The manager shell
// owns KMetal's log transport and log-list filtering; these values make every
// normative manager event typed, categorized and testable before that
// transport. No event carries a free-form message template: the fields are
// the event.

public enum DeviceKitLogLevel: UInt8, Equatable, Sendable {
  case debug = 0
  case info = 1
  case notice = 2
  case error = 3
  case fault = 4
}

/// The fixed manager categories of section 21.1. `family` formats as
/// `family.<name>`; family-owned driver categories belong to the driver
/// process and are outside this manager enum.
public enum DeviceKitLogCategory: Equatable, Sendable {
  case registry
  case match
  case launch
  case lifecycle
  case restart
  case power
  case firmware
  case security
  case update
  case family(String)

  public var name: String {
    switch self {
    case .registry: "registry"
    case .match: "match"
    case .launch: "launch"
    case .lifecycle: "lifecycle"
    case .restart: "restart"
    case .power: "power"
    case .firmware: "firmware"
    case .security: "security"
    case .update: "update"
    case .family(let family): "family.\(family)"
    }
  }
}

/// Why the supervisor restarted the driver instance. `terminated` includes
/// an unhandled process exit; `hung` is the two-missed-health-ping decision of
/// section 8.4. The cause is mandatory in the log even when the platform can
/// only report that the exact cause is unknown.
public enum DeviceKitRestartCause: Equatable, Sendable {
  case crash
  case hung
  case terminated
  /// A replacement instance was launched for the restart path but its
  /// `start` call failed before the node reached Running (DV-061).
  case startFailure
  case unknown
}

public enum DeviceKitProbeFailure: Equatable, Sendable {
  /// The driver declined the device. The reason is driver-supplied diagnostic
  /// text and is bounded by the manager before it reaches the log transport.
  case declined(reason: String?)
  /// The probe process could not be launched at all.
  case launchFailed
}

public enum DeviceKitMatchFailure: Equatable, Sendable {
  case noDriver
  case probeFailed(package: String, driver: String, failure: DeviceKitProbeFailure)
  case startFailed(package: String, driver: String)

  public var diagnostic: DeviceKitDiagnosticCode {
    switch self {
    case .noDriver: .noDriverMatches
    case .probeFailed(_, _, let failure):
      switch failure {
      case .declined: .driverDeclined
      case .launchFailed: .driverStartFailed
      }
    case .startFailed: .driverStartFailed
    }
  }
}

public enum DeviceKitLogPayload: Equatable, Sendable {
  /// `from` is nil only for the initial appearance of a node in Discovered.
  case stateChange(from: NodeState?, to: NodeState)
  case matchFailure(DeviceKitMatchFailure)
  /// Duration is measured from the failure that started the restart until the
  /// replacement reached Running. The ordinal is the candidate-local restart
  /// count used for RestartInfo.
  case restart(
    cause: DeviceKitRestartCause, durationMilliseconds: UInt64, ordinal: UInt32)
  case restartBudgetExhausted(cause: DeviceKitRestartCause, failures: Int)
  /// A committed replacement of the active device-policy override set of
  /// section 6.5. Both sides are carried because clearing policy is as
  /// security- and behavior-significant as installing it.
  case matchOverrideChange(previous: MatchOverridePolicy?, current: MatchOverridePolicy?)
  /// The device left the machine while exact client requests were still
  /// outstanding against it (DK-0050). The kernel completes those requests
  /// with `DeviceRemoved` independently of the manager (DV-020); this record
  /// is the manager's one exact diagnostic of the data-path loss, attributed
  /// to the node and carrying how much work was in flight when it left.
  case deviceRemovedWithOutstandingRequests(outstanding: UInt64)

  /// The section 21 diagnostic code this payload is one spelling of, or nil
  /// for payloads the diagnostic table does not name. The mapping is part of
  /// the event itself, so no downstream transport can misfile the record.
  public var diagnosticCode: DeviceKitDiagnosticCode? {
    switch self {
    case .stateChange, .matchOverrideChange: nil
    case .matchFailure(let failure): failure.diagnostic
    case .restart: .driverRestarted
    case .restartBudgetExhausted: .restartBudgetExhausted
    case .deviceRemovedWithOutstandingRequests: .deviceRemovedWithOutstandingRequests
    }
  }
}

/// One structured manager event. The transport supplies the timestamp and
/// applies log lists; the event itself carries the exact subsystem and the
/// node identity so a filtered log cannot become ambiguous.
public struct DeviceKitLogEvent: Equatable, Sendable {
  public static let subsystem = "tessera.devicekit"

  public let category: DeviceKitLogCategory
  public let level: DeviceKitLogLevel
  public let node: UInt64
  public let stableID: StableNodeID
  public let payload: DeviceKitLogPayload

  public init(
    category: DeviceKitLogCategory, level: DeviceKitLogLevel, node: UInt64,
    stableID: StableNodeID, payload: DeviceKitLogPayload
  ) {
    self.category = category
    self.level = level
    self.node = node
    self.stableID = stableID
    self.payload = payload
  }
}
