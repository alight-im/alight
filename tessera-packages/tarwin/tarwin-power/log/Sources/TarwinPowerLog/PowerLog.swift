// §28.1: the power and thermal paths on the kernel log, under the `power`
// and `thermal` categories. Each path hands the value it already produced
// (a state change, a refused sleep, a thermal evaluation) to
// `KernelLog.report`; the entry's category and level come from the event,
// and its text is written only when the installed log list records that
// category and level. Nothing here allocates, so the suspend path, the
// thermal poll and an expiry timer may all log.

import TarwinPower
import TarwinTrace

/// Why a requested sleep was not admitted.
public enum SleepRefusal: UInt8, Equatable, Sendable {
  /// A wake lock, or a wake source that cannot be armed, holds the system up.
  case blocked
  /// Another transition is in progress.
  case busy
  /// The platform has no such state (connected standby off a mobile device).
  case unsupported

  /// The refusal an admission answer stands for; nil when it admitted.
  public init?(_ admission: SleepAdmission) {
    switch admission {
    case .blocked: self = .blocked
    case .busy: self = .busy
    case .unsupported: self = .unsupported
    case .admitted: return nil
    }
  }
}

/// How a wake lock stopped holding the system up without its holder
/// releasing it.
public enum WakeLockEnd: UInt8, Equatable, Sendable {
  case expired
  case revoked

  /// The end a terminal lock state stands for; nil while it is active.
  public init?(_ state: WakeLockState) {
    switch state {
    case .active: return nil
    case .expired: self = .expired
    case .revoked: self = .revoked
    }
  }
}

/// One thing the power or thermal path tells the kernel log.
public enum PowerLogEvent: Equatable {
  /// The system power state changed (§26.1).
  case state(PowerStateEvent)
  /// A sleep was asked for and not admitted.
  case sleepRefused(SleepMode, SleepRefusal)
  /// A device did not come back after a sleep or a rolled-back shutdown;
  /// the transition stays open and recovery is retried.
  case recovering
  /// A power-off or restart ended: handed to the platform, or refused.
  case shutdown(ShutdownExit)
  /// A wake lock ended without being released (§26.2).
  case wakeLock(WakeLockEnd, process: UInt64, kind: WakeLockKind)
  /// The device manager did not answer for a device inside the board's
  /// wait (§26.3). `suspending` is false for a resume.
  case deviceUnanswered(device: UInt64, suspending: Bool)
  /// The thermal state in force changed (§26.4). `previous` is nil for the
  /// first evaluation after boot. `complete` is false when a zone had no
  /// fresh sample, which holds the state at Critical.
  case thermal(
    previous: ThermalBand?, now: ThermalBand, zones: UInt64, stale: UInt64, complete: Bool)
  /// A cluster's frequency actuator refused a maximum; the cluster admits
  /// no new dispatch until it takes one.
  case actuatorRefused(cluster: UInt64)
  /// A cluster's maximum frequency was programmed.
  case frequencyCeiling(cluster: UInt64, hertz: UInt64)

  /// The §28.1 category the event is logged under.
  public var category: KernelCategory {
    switch self {
    case .state, .sleepRefused, .recovering, .shutdown, .wakeLock, .deviceUnanswered:
      return .power
    case .thermal, .actuatorRefused, .frequencyCeiling:
      return .thermal
    }
  }

  /// The level the event is logged at: routine transitions low, a
  /// transition that failed or a limit that is being enforced higher, and
  /// anything that leaves the machine degraded highest.
  public var level: KernelLogLevel {
    switch self {
    case .state(let event):
      switch event.cause {
      case .refused: return .warning
      case .spurious: return .notice
      default: return .info
      }
    case .sleepRefused(_, let refusal):
      return refusal == .unsupported ? .warning : .info
    case .recovering: return .error
    case .shutdown(let exit):
      if case .accepted = exit { return .notice }
      return .warning
    case .wakeLock(let end, _, _):
      return end == .revoked ? .notice : .info
    case .deviceUnanswered: return .error
    case .thermal(_, let now, _, _, let complete):
      if !complete { return .error }
      switch now {
      case .nominal: return .info
      case .fair: return .notice
      case .serious: return .warning
      case .critical: return .error
      }
    case .actuatorRefused: return .fault
    case .frequencyCeiling: return .debug
    }
  }
}

/// The text of one entry, in fixed storage: words and decimal numbers
/// separated by single spaces.
public struct PowerLogMessage {
  /// Room for the longest entry with every number at its largest.
  public static let capacity = 160

  @usableFromInline var bytes: InlineArray<160, UInt8> = .init(repeating: 0)
  public private(set) var count = 0
  /// Whether text was dropped because the storage was full. Never true for
  /// an event of this package; kept so a longer one cannot pass silently.
  public private(set) var overflowed = false

  @inlinable
  public func byte(_ index: UInt64) -> UInt8 {
    index < UInt64(PowerLogMessage.capacity) ? bytes[Int(index)] : 0
  }

  mutating func put(_ byte: UInt8) {
    guard count < PowerLogMessage.capacity else {
      overflowed = true
      return
    }
    bytes[count] = byte
    count += 1
  }

  mutating func word(_ text: StaticString) {
    if count != 0 { put(32) }
    let start = text.utf8Start
    var index = 0
    while index < text.utf8CodeUnitCount {
      put(start[index])
      index += 1
    }
  }

  mutating func number(_ value: UInt64) {
    if count != 0 { put(32) }
    var digits: InlineArray<20, UInt8> = .init(repeating: 0)
    var used = 0
    var rest = value
    repeat {
      digits[used] = 48 + UInt8(truncatingIfNeeded: rest % 10)
      used += 1
      rest /= 10
    } while rest != 0
    while used > 0 {
      used -= 1
      put(digits[used])
    }
  }

  mutating func state(_ state: SystemPowerState) {
    switch state {
    case .running: word("running")
    case .suspendToIdle: word("suspend-to-idle")
    case .connectedStandby: word("connected-standby")
    case .off: word("off")
    }
  }

  mutating func band(_ band: ThermalBand) {
    switch band {
    case .nominal: word("nominal")
    case .fair: word("fair")
    case .serious: word("serious")
    case .critical: word("critical")
    }
  }

  public init(_ event: PowerLogEvent) {
    switch event {
    case .state(let change):
      word("state")
      state(change.from)
      word("to")
      state(change.to)
      switch change.phase {
      case .none: break
      case .idle: word("idle")
      case .maintenance: word("maintenance")
      }
      switch change.cause {
      case .request: word("by request")
      case .wakeInterrupt: word("by interrupt")
      case .wakeTimer: word("by timer")
      case .wakeNetworkPattern: word("by network pattern")
      case .policyChange: word("by policy change")
      case .refused: word("refused")
      case .spurious: word("spurious")
      case .maintenanceDone: word("maintenance done")
      }
    case .sleepRefused(let mode, let refusal):
      word("sleep")
      state(mode == .suspendToIdle ? .suspendToIdle : .connectedStandby)
      switch refusal {
      case .blocked: word("held awake")
      case .busy: word("transition in progress")
      case .unsupported: word("unsupported")
      }
    case .recovering:
      word("devices not resumed, recovery pending")
    case .shutdown(let exit):
      switch exit {
      case .accepted(.powerOff): word("power off")
      case .accepted(.restart): word("restart")
      case .deviceRefused: word("shutdown refused by device")
      case .platformRefused: word("shutdown refused by platform")
      }
    case .wakeLock(let end, let process, let kind):
      word("wake lock")
      switch kind {
      case .cpu: word("cpu")
      case .display: word("display")
      case .audio: word("audio")
      case .network: word("network")
      }
      word(end == .expired ? "expired" : "revoked")
      word("process")
      number(process)
    case .deviceUnanswered(let device, let suspending):
      word("device")
      number(device)
      word(suspending ? "suspend unanswered" : "resume unanswered")
    case .thermal(let previous, let now, let zones, let stale, let complete):
      word("thermal")
      if let previous {
        band(previous)
        word("to")
      }
      band(now)
      word("zones")
      number(zones)
      if stale != 0 {
        word("stale")
        number(stale)
      }
      if !complete { word("input incomplete") }
    case .actuatorRefused(let cluster):
      word("cluster")
      number(cluster)
      word("frequency actuator refused, dispatch denied")
    case .frequencyCeiling(let cluster, let hertz):
      word("cluster")
      number(cluster)
      word("maximum hertz")
      number(hertz)
    }
  }
}

/// What the thermal poll last logged, so the log carries one entry per
/// change of the thermal state in force rather than one per poll.
public struct ThermalLogState {
  private var band: ThermalBand?
  private var complete = true

  public init() {}

  /// The entry for this evaluation, or nil when the state in force and the
  /// completeness of its input are what was last reported. An incomplete
  /// evaluation is in force as Critical, as the governor applies it.
  public mutating func change(_ evaluation: ThermalZoneEvaluation) -> PowerLogEvent? {
    let now: ThermalBand = evaluation.complete ? evaluation.band : .critical
    if let band, band == now, complete == evaluation.complete { return nil }
    let previous = band
    band = now
    complete = evaluation.complete
    return .thermal(
      previous: previous, now: now, zones: UInt64(evaluation.zoneCount),
      stale: UInt64(evaluation.staleCount), complete: evaluation.complete)
  }
}

extension KernelLog {
  /// Log a power or thermal event from `cpu`. An event the log list does not
  /// record costs the category and level and one test: neither the clock
  /// nor the text is evaluated.
  @inlinable
  @discardableResult
  public borrowing func report(
    _ event: PowerLogEvent, cpu: UInt64, at: () -> UInt64
  ) -> KernelLogWriteResult {
    let category = event.category
    let level = event.level
    if !records(category, level) { return .filtered }
    let message = PowerLogMessage(event)
    return log(
      category, level, cpu: cpu, at: at, length: UInt64(message.count),
      byte: { message.byte($0) })
  }

  /// Log the thermal state in force when this evaluation changed it.
  /// Answers nil when nothing changed.
  @inlinable
  @discardableResult
  public borrowing func report(
    _ evaluation: ThermalZoneEvaluation, since state: inout ThermalLogState, cpu: UInt64,
    at: () -> UInt64
  ) -> KernelLogWriteResult? {
    guard let event = state.change(evaluation) else { return nil }
    return report(event, cpu: cpu, at: at)
  }
}
