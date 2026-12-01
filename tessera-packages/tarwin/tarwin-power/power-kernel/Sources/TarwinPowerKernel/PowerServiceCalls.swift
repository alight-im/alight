import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinPower
import TarwinPowerPolicy
import TarwinSyscall
import TarwinThermal

// What the power service asks of the kernel through its `Power` resource
// (Tarwin §9.4, §26.2; decision PW-110): the train-private calls of the
// banks at 0x10900, 0x10910, 0x10920, 0x10930, 0x10940, 0x10950, 0x10960, 0x10970 and 0x10980. `Power.wakeLocks`
// is how "the power service sees who holds what", and `Power.revokeWakeLock`
// is its revocation under thermal or battery policy. The thermal calls (§26.4;
// decision PW-111) carry a sensor driver's zones and samples to the kernel's
// zones and give the service the thermal state in force, which it publishes
// in the power page. The polling calls (§10.5 rule 2; decision PW-112) grant
// and withdraw the dedicated polling CPUs of system services, and
// `Power.setFrequencyCeiling` (§9.4; decision PW-113) is the service's CPU
// power policy for one frequency cluster. The wake-source calls (§26.2,
// DeviceKit.md section 16.4; decision PW-114) carry drivers' wake-event
// declarations, their owner-side enables, the service's wake selection and
// the service's view of the registry. `Power.energyAccounts` (§26.5;
// decision PW-115) is the power service's battery-usage read of the kernel's
// process-energy accounts. `Power.shutdown` (§26.4; decision PW-116) drives power-off and restart, and `Power.sleep` (§26.1–3; decision PW-117) drives suspend-to-idle and connected standby.
// `Power.publishInfo` (§26.4 rule 2; decision PW-135) is the service's
// publication of the PowerInfo baseline facts it owns.

/// How one call of the power service ended.
public enum PowerServiceOutcome: Equatable, Sendable {
  /// The two result words of the call.
  case done(first: UInt64, second: UInt64)
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  /// The buffer cannot hold one record; the value is a record's size.
  case bufferTooSmall(UInt64)
  /// The lock named no longer holds power.
  case notFound
  /// The cursor names a lock that stopped holding power since the page it
  /// ended: the reader starts again from zero.
  case badState
  /// The kernel's zone table is full.
  case outOfMemory
  /// The CPU a polling grant names is allowed to another process; the value
  /// is that process's koid.
  case cpuTaken(UInt64)
  /// The process a polling grant names already holds another CPU; the value
  /// is that CPU. One process polls on one CPU.
  case processHolds(UInt64)
  /// A temporary inhibitor — not a fault of the caller — refuses the work.
  case busy
  /// The machine or mode the call names is unsupported here.
  case unsupported
}

/// Kernel boundary of the power service's calls. The context proves that the
/// handle is the registered `Power` resource before it reads or changes
/// anything.
public protocol PowerServiceContext {
  var userRange: Range<UInt64> { get }
  /// One page of the wake locks that hold power, oldest first, written to
  /// the caller's `bytes` bytes at `address` as version-1 records.
  mutating func wakeLocks(resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64)
    -> PowerServiceOutcome
  mutating func revokeWakeLock(resource: UInt64, lock: UInt64) -> PowerServiceOutcome
  /// A sensor driver's zone, owned by the calling process. The first result
  /// word is the zone's identifier.
  mutating func registerThermalZone(
    resource: UInt64, role: ThermalZoneRole, fair: Int, serious: Int, critical: Int,
    staleAfter: UInt64
  ) -> PowerServiceOutcome
  /// One sample of a zone the calling process registered, taken as read now.
  mutating func recordThermalSample(resource: UInt64, zone: UInt64, millidegrees: Int)
    -> PowerServiceOutcome
  mutating func removeThermalZone(resource: UInt64, zone: UInt64) -> PowerServiceOutcome
  /// The thermal state in force, as `ThermalStateWord` packs it, and the
  /// Boot-clock time of the evaluation that set it.
  mutating func thermalState(resource: UInt64) -> PowerServiceOutcome
  /// Allow the system service `process` a dedicated polling CPU (§10.5
  /// rule 2). `cpu` already fits 32 bits; the decoder checked.
  mutating func allowPolling(resource: UInt64, process: UInt64, cpu: UInt32)
    -> PowerServiceOutcome
  /// Withdraw a process's polling allowance.
  mutating func withdrawPolling(resource: UInt64, process: UInt64) -> PowerServiceOutcome
  /// Set or clear (zero) one frequency cluster's policy ceiling (§9.4).
  /// `cluster` already fits 32 bits; the decoder checked.
  mutating func setFrequencyCeiling(resource: UInt64, cluster: UInt32, hertz: UInt64)
    -> PowerServiceOutcome
  /// One page of the live wake-source registrations, oldest first, written
  /// as version-1 records.
  mutating func wakeSources(resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64)
    -> PowerServiceOutcome
  /// Register a driver's declared wake source, attributed to `owner`. A
  /// network pattern's fixed wire record is at `patternAddress` (zero for
  /// the other kinds). The first result word is the source identifier.
  mutating func registerWakeSource(
    resource: UInt64, owner: UInt64, device: UInt64, kind: WakeSourceKind,
    patternAddress: UInt64
  ) -> PowerServiceOutcome
  /// Remove a registration while the machine is running.
  mutating func unregisterWakeSource(resource: UInt64, owner: UInt64, source: UInt64)
    -> PowerServiceOutcome
  /// Change the owner-side enable of future arming.
  mutating func setWakeSourceEnabled(
    resource: UInt64, owner: UInt64, source: UInt64, enabled: Bool
  ) -> PowerServiceOutcome
  /// Change the power service's selection of future arming (DeviceKit.md
  /// section 16.4).
  mutating func selectWakeSource(resource: UInt64, source: UInt64, selected: Bool)
    -> PowerServiceOutcome
  /// Write the fixed wire record of a network pattern to `address`.
  mutating func readWakeSourcePattern(resource: UInt64, source: UInt64, address: UInt64)
    -> PowerServiceOutcome
  /// One page of the open process-energy accounts, oldest first, written as
  /// version-1 records (§26.5; decision PW-115).
  mutating func energyAccounts(resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64)
    -> PowerServiceOutcome
  /// Power off (`kind` 0) or restart (`kind` 1) the machine (§26.4; decision
  /// PW-116). The answer's first word is the outcome: 0 accepted (the point
  /// of no return), 1 a device refused, 2 the platform refused before any
  /// effect, 3 the shutdown was refused and its rollback has not finished —
  /// the machine is degraded and the composition's machinery completes the
  /// rollback outside the call. A transition already in flight is the
  /// `BadState` error.
  mutating func shutdown(resource: UInt64, kind: ShutdownKind) -> PowerServiceOutcome
  /// Enter suspend-to-idle (`mode` 0) or connected standby (`mode` 1)
  /// (§26.1–3; decision PW-117). The answer's first word is the outcome: 0
  /// a wake interrupt, 1 a wake timer, 2 a matching network packet, 3 the
  /// power policy woke the machine, 4 wake-source arming failed, 5 a device
  /// refused, 6 the platform refused before any effect, 7 deep idle returned
  /// with no latched wake, 8 the rollback or drain has not finished — the
  /// machine is degraded and the composition's machinery completes it
  /// outside the call. A temporary inhibitor is `Busy`, a transition already
  /// in flight or the terminal state after shutdown is `BadState`, and a
  /// mode or sleep composition the machine does not have is `Unsupported`.
  mutating func sleep(resource: UInt64, mode: SleepMode) -> PowerServiceOutcome
  /// Publish the service's PowerInfo baseline facts — battery or supply
  /// percentage, power state, external supply, low-power mode, the time
  /// and rate fields and the GPU throttle — onto the power page, preserving
  /// the kernel's thermal band and CPU throttle (§26.4 rule 2, 16-libtessera
  /// section 18's shared page; decision PW-135). The page is stamped with
  /// the publication's Boot-clock instant and the thermal state in force,
  /// never with a band the service states.
  mutating func publishInfo(
    resource: UInt64, percent: UInt32, state: UInt32, external: UInt32, lowPower: Bool,
    timeToEmpty: UInt64, timeToFull: UInt64, drawMilliwatts: UInt32, gpuThrottle: UInt32
  ) -> PowerServiceOutcome
}

/// The first result word of `Power.thermalState`: bits 0 to 7 the state (0
/// nominal, 1 fair, 2 serious, 3 critical, the numbering of LibTessera's
/// thermal state), bit 8 set when every zone that applies had a fresh
/// sample, bits 16 to 31 the number of applicable zones without one and
/// bits 32 to 63 the number of applicable zones, each saturating. A state
/// with bit 8 clear is Critical because the kernel does not know, not
/// because a zone is hot.
public enum ThermalStateWord {
  public static func pack(_ evaluation: ThermalZoneEvaluation) -> UInt64 {
    let band: UInt64 =
      switch evaluation.band {
      case .nominal: 0
      case .fair: 1
      case .serious: 2
      case .critical: 3
      }
    let stale = UInt64(evaluation.staleCount < 0xffff ? evaluation.staleCount : 0xffff)
    let zones = UInt64(
      evaluation.zoneCount < 0xffff_ffff ? evaluation.zoneCount : 0xffff_ffff)
    return band | (evaluation.complete ? 1 << 8 : 0) | stale << 16 | zones << 32
  }
}

/// What `Power.registerThermalZone` and `Power.recordThermalSample` accept:
/// temperatures are signed millidegrees Celsius that fit 32 bits, as a
/// devicetree trip states them.
public enum ThermalReport {
  public static func millidegrees(_ word: UInt64) -> Int? {
    let value = Int64(bitPattern: word)
    guard value >= Int64(Int32.min), value <= Int64(Int32.max) else { return nil }
    return Int(value)
  }
}

/// The version-1 record of `Power.wakeLocks`, 112 little-endian bytes: the
/// lock's identifier (what `Power.revokeWakeLock` takes) and the acquiring
/// process's koid as `UInt64`; the kind (LibTessera §18.1) and the scope (0
/// the system, 1 one device) as `UInt32`; the device the scope names (zero
/// for the system), the Boot-clock deadline (zero when the lock has none) and
/// the reason's length as `UInt64`; and the reason in 64 bytes.
public enum WakeLockListing {
  public static let version: UInt64 = 1
  public static let recordBytes = 112
  /// The most records one call writes: what the kernel builds in its own
  /// scratch while the power state is held, before it touches user memory.
  public static let pageRecords = 16
}

/// The version-1 record of `Power.wakeSources`, 48 little-endian bytes:
/// source identifier, owner and device (`UInt64`); kind (`UInt32`: 0 an
/// interrupt, 1 a timer, 2 a network pattern); flags (`UInt32`: bit 0 the
/// owner-side enable, bit 1 the service's selection); and the pattern's
/// offset and byte count (`UInt64`, zero when it has none). The pattern's
/// significant bytes and mask are read by `Power.readWakeSourcePattern`, so
/// a page of the registry stays small and bounded.
public enum WakeSourceListing {
  public static let version: UInt64 = 1
  public static let recordBytes = 48
  /// The most records one call writes: what the kernel builds in its own
  /// scratch while the wake-source state is held, before it touches user memory.
  public static let pageRecords = 16
}

/// The wire numbering of `WakeSourceKind`.
public enum WakeSourceKindWire {
  public static func kind(_ word: UInt64) -> WakeSourceKind? {
    switch word {
    case 0: .interrupt
    case 1: .timer
    case 2: .networkPattern
    default: nil
    }
  }
  public static func word(_ kind: WakeSourceKind) -> UInt64 {
    switch kind {
    case .interrupt: 0
    case .timer: 1
    case .networkPattern: 2
    }
  }
}

/// The wire numbering of `ShutdownKind` (§26.4).
public enum ShutdownKindWire {
  public static func kind(_ word: UInt64) -> ShutdownKind? {
    switch word {
    case 0: .powerOff
    case 1: .restart
    default: nil
    }
  }
}

/// The wire numbering of `SleepMode` (§26.1).
public enum SleepModeWire {
  public static func mode(_ word: UInt64) -> SleepMode? {
    switch word {
    case 0: .suspendToIdle
    case 1: .connectedStandby
    default: nil
    }
  }
}

/// The first result word of `Power.sleep` (decision PW-117).
public enum SleepResultWire {
  public static let recovering: UInt64 = 8
  public static func word(_ exit: SleepExit) -> UInt64 {
    switch exit {
    case .wake(.interrupt): 0
    case .wake(.timer): 1
    case .wake(.networkPattern): 2
    case .wake(.policyChange): 3
    case .armingFailed: 4
    case .deviceRefused: 5
    case .platformRefused: 6
    case .platformReturned: 7
    }
  }
}

/// The version-1 record of `Power.energyAccounts`, 72 little-endian bytes
/// (§26.5, decision PW-115): the process's koid, its run time and
/// unmodelled run time in nanoseconds, the CPU, GPU, display and radio
/// energy in microjoules, the count of driver energy reports lost, and
/// flags (`UInt64`; bit 0: the account's CPU accounting could not be
/// settled to the scan instant, so the row is what the account last held —
/// never republish it as exact). Energy the drivers have not reported yet
/// is part of no row: the scan is what the kernel knows when it answers.
public enum EnergyAccountListing {
  public static let version: UInt64 = 1
  public static let recordBytes = 72
  /// The most records one call writes: what the kernel builds in its own
  /// scratch while the energy state is held, before it touches user memory.
  public static let pageRecords = 16
}

/// The fixed version-1 record a network wake pattern crosses in, 288
/// little-endian bytes: version and the pattern's offset and byte count
/// (`UInt64`), a zero reserved word, then 128 bytes of significant data and
/// 128 bytes of mask. A fixed record keeps the call within the six argument
/// words of x64 and never makes kernel parsing proportional to user input.
public enum WakePatternWire {
  public static let version: UInt64 = 1
  public static let recordBytes = 288
}

/// `Power.wakeLocks(power, version, cursor, address, bytes)` and
/// `Power.revokeWakeLock(power, lock)`. The first answers the number of
/// records written and the cursor of the next page, zero when the list ended.
/// `Power.registerThermalZone(power, role, fair, serious, critical,
/// staleAfter)` (role 0 a platform zone, 1 a skin zone; thresholds in
/// millidegrees, strictly rising; the freshness window in nanoseconds)
/// answers the zone; `Power.recordThermalSample(power, zone, millidegrees)`
/// and `Power.removeThermalZone(power, zone)` name it; and
/// `Power.thermalState(power)` answers the state in force.
public struct PowerServiceCalls<C: PowerServiceContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.powerWakeLocks: 5
    case TarwinCall.powerRevokeWakeLock: 2
    case TarwinCall.powerRegisterThermalZone: 6
    case TarwinCall.powerRecordThermalSample: 3
    case TarwinCall.powerRemoveThermalZone: 2
    case TarwinCall.powerThermalState: 1
    case TarwinCall.powerAllowPolling: 3
    case TarwinCall.powerWithdrawPolling: 2
    case TarwinCall.powerSetFrequencyCeiling: 3
    case TarwinCall.powerWakeSources: 5
    case TarwinCall.powerRegisterWakeSource: 5
    case TarwinCall.powerUnregisterWakeSource: 3
    case TarwinCall.powerSetWakeSourceEnabled: 4
    case TarwinCall.powerSelectWakeSource: 3
    case TarwinCall.powerReadWakeSourcePattern: 3
    case TarwinCall.powerEnergyAccounts: 5
    case TarwinCall.powerShutdown: 2
    case TarwinCall.powerSleep: 2
    case TarwinCall.powerPublishInfo: 6
    default: nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32, detail: UInt64 = 0) -> CallResult {
    CallResult(status: syscallStatus(code, 1), detail: detail)
  }

  private static func map(_ outcome: PowerServiceOutcome) -> CallResult {
    switch outcome {
    case .done(let first, let second): CallResult(first: first, second: second)
    case .invalidArgument: error(1)
    case .invalidHandle: error(2)
    case .wrongType: error(3)
    case .accessDenied: error(4)
    case .bufferTooSmall(let needed): error(7, detail: needed)
    case .notFound: error(20)
    case .badState: error(23)
    case .outOfMemory: error(30)
    case .cpuTaken(let process): error(22, detail: process)
    case .processHolds(let cpu): error(23, detail: cpu)
    case .busy: error(22)
    case .unsupported: error(10)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it. A user address is
  // never turned into a pointer here.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return Self.error(10) }
    guard words.count == Int(count) else { return Self.error(1) }
    switch number {
    case TarwinCall.powerRevokeWakeLock:
      guard unsafe words[1] != 0 else { return Self.error(1) }
      return unsafe Self.map(context.revokeWakeLock(resource: words[0], lock: words[1]))
    case TarwinCall.powerRegisterThermalZone:
      // A window of all ones is a firmware event channel's, never a sensor
      // that is polled.
      guard let role = unsafe ThermalZoneRole(rawValue: UInt32(exactly: words[1]) ?? .max),
        let fair = unsafe ThermalReport.millidegrees(words[2]),
        let serious = unsafe ThermalReport.millidegrees(words[3]),
        let critical = unsafe ThermalReport.millidegrees(words[4]),
        fair < serious, serious < critical, unsafe words[5] != 0, unsafe words[5] != .max
      else { return Self.error(1) }
      return unsafe Self.map(
        context.registerThermalZone(
          resource: words[0], role: role, fair: fair, serious: serious, critical: critical,
          staleAfter: words[5]))
    case TarwinCall.powerRecordThermalSample:
      guard unsafe words[1] != 0, let value = unsafe ThermalReport.millidegrees(words[2])
      else { return Self.error(1) }
      return unsafe Self.map(
        context.recordThermalSample(resource: words[0], zone: words[1], millidegrees: value))
    case TarwinCall.powerRemoveThermalZone:
      guard unsafe words[1] != 0 else { return Self.error(1) }
      return unsafe Self.map(context.removeThermalZone(resource: words[0], zone: words[1]))
    case TarwinCall.powerThermalState:
      return unsafe Self.map(context.thermalState(resource: words[0]))
    case TarwinCall.powerAllowPolling:
      guard unsafe words[1] != 0, unsafe words[2] <= UInt64(UInt32.max)
      else { return Self.error(1) }
      return unsafe Self.map(
        context.allowPolling(resource: words[0], process: words[1], cpu: UInt32(words[2])))
    case TarwinCall.powerWithdrawPolling:
      guard unsafe words[1] != 0 else { return Self.error(1) }
      return unsafe Self.map(context.withdrawPolling(resource: words[0], process: words[1]))
    case TarwinCall.powerSetFrequencyCeiling:
      guard unsafe words[1] <= UInt64(UInt32.max) else { return Self.error(1) }
      return unsafe Self.map(
        context.setFrequencyCeiling(resource: words[0], cluster: UInt32(words[1]), hertz: words[2]))
    case TarwinCall.powerWakeSources:
      guard unsafe words[1] == WakeSourceListing.version,
        unsafe userBufferInRange(
          words[3], words[4], context.userRange.lowerBound, context.userRange.upperBound)
      else { return Self.error(1) }
      return unsafe Self.map(
        context.wakeSources(
          resource: words[0], cursor: words[2], address: words[3], bytes: words[4]))
    case TarwinCall.powerRegisterWakeSource:
      let device = unsafe words[2]
      guard unsafe words[1] != 0, let kind = unsafe WakeSourceKindWire.kind(words[3]),
        kind == .timer || device != 0
      else {
        return Self.error(1)
      }
      if kind == .networkPattern {
        guard unsafe words[4] != 0,
          unsafe userBufferInRange(
            words[4], UInt64(WakePatternWire.recordBytes), context.userRange.lowerBound,
            context.userRange.upperBound)
        else { return Self.error(1) }
      } else {
        guard unsafe words[4] == 0 else { return Self.error(1) }
      }
      return unsafe Self.map(
        context.registerWakeSource(
          resource: words[0], owner: words[1], device: words[2], kind: kind,
          patternAddress: words[4]))
    case TarwinCall.powerUnregisterWakeSource:
      guard unsafe words[1] != 0, unsafe words[2] != 0 else { return Self.error(1) }
      return unsafe Self.map(
        context.unregisterWakeSource(resource: words[0], owner: words[1], source: words[2]))
    case TarwinCall.powerSetWakeSourceEnabled:
      guard unsafe words[1] != 0, unsafe words[2] != 0, unsafe words[3] <= 1 else {
        return Self.error(1)
      }
      return unsafe Self.map(
        context.setWakeSourceEnabled(
          resource: words[0], owner: words[1], source: words[2], enabled: words[3] != 0))
    case TarwinCall.powerSelectWakeSource:
      guard unsafe words[1] != 0, unsafe words[2] <= 1 else { return Self.error(1) }
      return unsafe Self.map(
        context.selectWakeSource(resource: words[0], source: words[1], selected: words[2] != 0))
    case TarwinCall.powerReadWakeSourcePattern:
      guard unsafe words[1] != 0,
        unsafe userBufferInRange(
          words[2], UInt64(WakePatternWire.recordBytes), context.userRange.lowerBound,
          context.userRange.upperBound)
      else { return Self.error(1) }
      return unsafe Self.map(
        context.readWakeSourcePattern(resource: words[0], source: words[1], address: words[2]))
    case TarwinCall.powerWakeLocks:
      guard unsafe words[1] == WakeLockListing.version,
        unsafe userBufferInRange(
          words[3], words[4], context.userRange.lowerBound, context.userRange.upperBound)
      else { return Self.error(1) }
      return unsafe Self.map(
        context.wakeLocks(resource: words[0], cursor: words[2], address: words[3], bytes: words[4]))
    case TarwinCall.powerEnergyAccounts:
      guard unsafe words[1] == EnergyAccountListing.version,
        unsafe userBufferInRange(
          words[3], words[4], context.userRange.lowerBound, context.userRange.upperBound)
      else { return Self.error(1) }
      return unsafe Self.map(
        context.energyAccounts(
          resource: words[0], cursor: words[2], address: words[3], bytes: words[4]))
    case TarwinCall.powerShutdown:
      guard let kind = unsafe ShutdownKindWire.kind(words[1]) else { return Self.error(1) }
      return unsafe Self.map(context.shutdown(resource: words[0], kind: kind))
    case TarwinCall.powerSleep:
      guard let mode = unsafe SleepModeWire.mode(words[1]) else { return Self.error(1) }
      return unsafe Self.map(context.sleep(resource: words[0], mode: mode))
    case TarwinCall.powerPublishInfo:
      // words[1]: percent low, state high; words[2]: external low,
      // low-power high; words[3] and words[4] the times; words[5]: draw
      // low, GPU throttle high. The kernel reads the state fields out of
      // the service's hands: the band is always the kernel's own.
      let percent = UInt32(truncatingIfNeeded: unsafe words[1])
      let state = UInt32(truncatingIfNeeded: unsafe words[1] >> 32)
      let external = UInt32(truncatingIfNeeded: unsafe words[2])
      let lowPower = UInt32(truncatingIfNeeded: unsafe words[2] >> 32)
      let drawMilliwatts = UInt32(truncatingIfNeeded: unsafe words[5])
      let gpuThrottle = UInt32(truncatingIfNeeded: unsafe words[5] >> 32)
      guard lowPower <= 1 else { return Self.error(1) }
      return unsafe Self.map(
        context.publishInfo(
          resource: words[0], percent: percent, state: state, external: external,
          lowPower: lowPower != 0, timeToEmpty: words[3], timeToFull: words[4],
          drawMilliwatts: drawMilliwatts, gpuThrottle: gpuThrottle))
    default: return Self.error(10)
    }
  }
}

/// The power service's calls over the native call context: the caller's
/// handle table, the kernel's power space and the sealed resource directory.
/// A kernel registers
///
///     PowerServiceCalls(
///       context: KernelPowerServiceContext(
///         calls: calls, space: power, thermal: thermal, policy: policy,
///         wakeSources: wakeSources, energy: energy, resources: resources))
///
/// for the call numbers of the banks at 0x10900, 0x10910, 0x10920,
/// 0x10930, 0x10940, 0x10950, 0x10960, 0x10970 and 0x10980.
@safe
public struct KernelPowerServiceContext<M: PowerCallMachine>: PowerServiceContext {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelPowerSpace>
  public let thermal: UnsafePointer<KernelThermalSpace>
  public let policy: UnsafePointer<KernelPowerPolicySpace>
  public let wakeSources: UnsafePointer<KernelWakeSourceSpace>
  public let energy: UnsafePointer<KernelEnergySpace>
  public let page: UnsafePointer<KernelPowerPage>
  public let resources: UnsafePointer<ResourceDirectory>

  /// `space`, `thermal`, `policy`, `wakeSources`, `energy`, `page` and
  /// `resources` are pinned kernel storage that outlives the call; `space`
  /// is built over the object space `calls` uses.
  // Invariant: The caller's promise above, taken once.
  public init(
    calls: KernelCallContext<M>, space: UnsafePointer<KernelPowerSpace>,
    thermal: UnsafePointer<KernelThermalSpace>, policy: UnsafePointer<KernelPowerPolicySpace>,
    wakeSources: UnsafePointer<KernelWakeSourceSpace>, energy: UnsafePointer<KernelEnergySpace>,
    page: UnsafePointer<KernelPowerPage>,
    resources: UnsafePointer<ResourceDirectory>
  ) {
    self.calls = calls
    unsafe self.space = space
    unsafe self.thermal = thermal
    unsafe self.policy = policy
    unsafe self.wakeSources = wakeSources
    unsafe self.energy = energy
    unsafe self.page = page
    unsafe self.resources = resources
  }

  public var userRange: Range<UInt64> { calls.userRange }

  /// Nil when `name` is a handle of the caller to the registered `Power`
  /// resource carrying `Inspect`, the only right besides `Transfer` a
  /// resource handle has; otherwise the refusal. The type is decided before
  /// the rights (Tarwin §9.3.2), and the answer that admits the call comes
  /// from one lookup, so a name closed and reused between the two cannot
  /// borrow the resource's authority.
  // Invariant: `resources` is the pinned directory; a header is read only
  // inside the lookup that pins it.
  private mutating func refusal(_ name: UInt64) -> PowerServiceOutcome? {
    let resources = unsafe self.resources
    let typed = unsafe calls.withObject(named: name, need: 0) { header in
      unsafe header.pointee.kind == TarwinKind.resource
    }
    switch typed {
    case .invalidHandle: return .invalidHandle
    case .wrongType, .value(false): return .wrongType
    case .accessDenied: return .accessDenied
    case .value(true): break
    }
    let proven = unsafe calls.withObject(named: name, need: TarwinRights.inspect) { header in
      unsafe header.pointee.kind == TarwinKind.resource
        && resources.pointee.authorizes(header.pointee, kind: .power)
    }
    switch proven {
    case .value(true): return nil
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied, .value(false): return .accessDenied
    }
  }

  /// The page is built in kernel scratch with the power state held and
  /// leaves through the fault-recoverable accessor after it is released, so
  /// a fault in the caller's buffer never sleeps under the power lock.
  /// Locks whose deadline has passed are ended first: the listing holds
  /// only what still holds power.
  // Invariant: `space` is the pinned power space. Every record offset is
  // inside the scratch: at most `pageRecords` records are yielded.
  public mutating func wakeLocks(
    resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64
  ) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let size = WakeLockListing.recordBytes
    guard bytes >= UInt64(size) else { return .bufferTooSmall(UInt64(size)) }
    let room = bytes / UInt64(size)
    let limit =
      room < UInt64(WakeLockListing.pageRecords) ? Int(room) : WakeLockListing.pageRecords
    var page = InlineArray<1792, UInt8>(repeating: 0)
    var count = 0
    let next: UInt64? = unsafe space.pointee.withState(machine: calls.machine) { locks, _ in
      locks.holders(after: cursor, limit: limit) { holder in
        let base = count * size
        func put(_ value: UInt64, _ offset: Int, _ width: Int) {
          for i in 0..<width {
            page[base + offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8))
          }
        }
        put(holder.id, 0, 8)
        put(holder.process, 8, 8)
        put(UInt64(holder.kind.rawValue), 16, 4)
        switch holder.scope {
        case .system: break
        case .device(let device):
          put(1, 20, 4)
          put(device, 24, 8)
        }
        put(holder.deadline ?? 0, 32, 8)
        var length = 0
        while length < WakeLockReason.maximumBytes, let byte = holder.reason.byte(at: length) {
          page[base + 48 + length] = byte
          length += 1
        }
        put(UInt64(length), 40, 8)
        count += 1
      }
    }
    guard let next else { return .badState }
    if count != 0 {
      var calls = self.calls
      let written = withUnsafeBytes(of: &page) { raw in
        unsafe calls.writeBytes(
          to: address, from: UnsafeRawBufferPointer(rebasing: raw[0..<(count * size)]))
      }
      guard written else { return .invalidArgument }
    }
    return .done(first: UInt64(count), second: next)
  }

  /// The lock stops holding power, its handles assert PEER_CLOSED and its
  /// information reports the revocation (`KernelPowerSpace.revoke`).
  // Invariant: `space` is the pinned power space.
  public mutating func revokeWakeLock(resource: UInt64, lock: UInt64) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    return unsafe space.pointee.revoke(lock, machine: calls.machine)
      ? .done(first: 0, second: 0) : .notFound
  }

  // The zones the service registers are its process's: a zone of a service
  // that exited is not refreshed by its successor under the old name.
  // Invariant: The process state is the pinned one of the call context;
  // `thermal` is the pinned thermal space.
  public mutating func registerThermalZone(
    resource: UInt64, role: ThermalZoneRole, fair: Int, serious: Int, critical: Int,
    staleAfter: UInt64
  ) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let zone = unsafe thermal.pointee.register(
      owner: calls.process.pointee.koid, role: role, fair: fair, serious: serious,
      critical: critical, staleAfter: staleAfter)
    return zone == 0 ? .outOfMemory : .done(first: zone, second: 0)
  }

  // Invariant: As for `registerThermalZone`.
  public mutating func recordThermalSample(resource: UInt64, zone: UInt64, millidegrees: Int)
    -> PowerServiceOutcome
  {
    if let refused = refusal(resource) { return refused }
    let machine = calls.machine
    let change = unsafe thermal.pointee.record(
      owner: calls.process.pointee.koid, zone: zone, millidegrees: millidegrees,
      bootTime: { machine.bootTime() })
    return change == .done ? .done(first: 0, second: 0) : .notFound
  }

  // Invariant: As for `registerThermalZone`.
  public mutating func removeThermalZone(resource: UInt64, zone: UInt64) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let change = unsafe thermal.pointee.remove(
      owner: calls.process.pointee.koid, zone: zone, machine: calls.machine)
    return change == .done ? .done(first: 0, second: 0) : .notFound
  }

  // Invariant: `thermal` is the pinned thermal space.
  public mutating func thermalState(resource: UInt64) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let state = unsafe thermal.pointee.inForce
    return .done(first: ThermalStateWord.pack(state.evaluation), second: state.evaluatedAt)
  }

  /// What `refusal` decided, with the authority the proof makes when it
  /// admits the call: the operations of the `Power` resource's policy take
  /// one (PW-112). The authority is an empty proof value; the validation
  /// that makes it is exactly `refusal`'s.
  // Invariant: As for `refusal`.
  private mutating func provenAuthority(_ name: UInt64) -> (
    authority: PowerAuthority?, refusal: PowerServiceOutcome?
  ) {
    let resources = unsafe self.resources
    let typed = unsafe calls.withObject(named: name, need: 0) { header in
      unsafe header.pointee.kind == TarwinKind.resource
    }
    switch typed {
    case .invalidHandle: return (nil, .invalidHandle)
    case .wrongType, .value(false): return (nil, .wrongType)
    case .accessDenied: return (nil, .accessDenied)
    case .value(true): break
    }
    var authority: PowerAuthority? = nil
    let proven = unsafe calls.withObject(named: name, need: TarwinRights.inspect) { header in
      if unsafe header.pointee.kind == TarwinKind.resource {
        authority = unsafe PowerAuthority(resource: header.pointee, directory: resources.pointee)
      }
      return authority != nil
    }
    switch proven {
    case .value(true): return (authority, nil)
    case .invalidHandle: return (nil, .invalidHandle)
    case .wrongType: return (nil, .wrongType)
    case .accessDenied, .value(false): return (nil, .accessDenied)
    }
  }

  /// §10.5 rule 2: a dedicated polling CPU is a system service's. The
  /// machine answers what the process is; an application is refused
  /// whatever the power service asks. A grant the policy newly makes is
  /// effectuated in the polling directory under the same hold of the
  /// power-policy lock, and a repeated grant of the same pair is the
  /// success it already was.
  // Invariant: `policy` is the pinned policy space.
  public mutating func allowPolling(resource: UInt64, process: UInt64, cpu: UInt32)
    -> PowerServiceOutcome
  {
    let (authority, refused) = provenAuthority(resource)
    if let refused { return refused }
    guard let authority else { return .accessDenied }
    let machine = calls.machine
    let allowance = unsafe policy.pointee.allowPolling(
      authority, machine: machine, process: process,
      isSystemService: machine.powerSystemService(process: process), cpu: cpu)
    switch allowance {
    case .allowed, .unchanged: return .done(first: 0, second: 0)
    case .invalid: return .invalidArgument
    case .notSystemService: return .accessDenied
    case .cpuTaken(let holder): return .cpuTaken(holder)
    case .processHolds(let held): return .processHolds(UInt64(held))
    }
  }

  // Invariant: `policy` is the pinned policy space.
  public mutating func withdrawPolling(resource: UInt64, process: UInt64) -> PowerServiceOutcome {
    let (authority, refused) = provenAuthority(resource)
    if let refused { return refused }
    guard let authority else { return .accessDenied }
    let withdrawn = unsafe policy.pointee.withdrawPolling(
      authority, machine: calls.machine, process: process)
    return withdrawn == nil ? .notFound : .done(first: 0, second: 0)
  }

  /// §9.4: the service's CPU power policy lowers a cluster below what the
  /// thermal band allows, and zero lifts that policy ceiling again. The
  /// machine applies it to the cluster's real governor under the
  /// power-policy lock; an actuator refusal leaves the governor fail-closed
  /// and is the `BadState` answer the service must log and retry policy
  /// against.
  // Invariant: `policy` is the pinned policy space.
  public mutating func setFrequencyCeiling(resource: UInt64, cluster: UInt32, hertz: UInt64)
    -> PowerServiceOutcome
  {
    let (authority, refused) = provenAuthority(resource)
    if let refused { return refused }
    guard let authority else { return .accessDenied }
    switch unsafe policy.pointee.setFrequencyCeiling(
      authority, machine: calls.machine, cluster: cluster, hertz: hertz)
    {
    case .applied: return .done(first: 0, second: 0)
    case .noSuchCluster, .unsatisfiable: return .invalidArgument
    case .actuatorRefused: return .badState
    }
  }

  /// §26.4: the service drives power-off and restart through the machine's
  /// controller and device plane, with the policy's exclusion deciding
  /// whether the transition may start at all. The call is synchronous
  /// through the quiesce: the system it interrupts is already drained when
  /// the service asks, and a rollback is bounded work. A `.recovering`
  /// result means a provider could not be restored; the composition owns
  /// the retries, and the answer says the machine is degraded rather than
  /// hiding it.
  // Invariant: `policy` is the pinned policy space.
  public mutating func shutdown(resource: UInt64, kind: ShutdownKind) -> PowerServiceOutcome {
    let (authority, refused) = provenAuthority(resource)
    if let refused { return refused }
    guard let authority else { return .accessDenied }
    switch unsafe policy.pointee.shutdown(authority, machine: calls.machine, kind: kind) {
    case .finished(.accepted): return .done(first: 0, second: 0)
    case .finished(.deviceRefused): return .done(first: 1, second: 0)
    case .finished(.platformRefused): return .done(first: 2, second: 0)
    case .recovering: return .done(first: 3, second: 0)
    case .busy: return .badState
    }
  }

  /// §26.4 rule 2 with 16-libtessera section 18: the service publishes the
  /// power-supply facts it owns — what its battery, supply and GPU drivers
  /// report — and the kernel stamps the record with the publication's
  /// Boot-clock instant and the thermal state in force. A service that
  /// states a thermal band, a CPU throttle or a time of its own is not
  /// trusted with them: the band is the kernel's answer, the throttle what
  /// the thermal revision left, and the clock the machine's. A field
  /// outside the ABI's range is the `InvalidArgument` the writer answers;
  /// the publication hook runs only when the page changed.
  // Invariant: `page` and `thermal` are the pinned spaces.
  public mutating func publishInfo(
    resource: UInt64, percent: UInt32, state: UInt32, external: UInt32, lowPower: Bool,
    timeToEmpty: UInt64, timeToFull: UInt64, drawMilliwatts: UInt32, gpuThrottle: UInt32
  ) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let machine = calls.machine
    let band = unsafe thermalVisibleBand(thermal.pointee.inForce.evaluation)
    let published = unsafe page.pointee.publishService(
      percent: percent, state: state, external: external, lowPower: lowPower,
      timeToEmpty: timeToEmpty, timeToFull: timeToFull,
      drawMilliwatts: drawMilliwatts, gpuThrottle: gpuThrottle,
      thermal: band, at: machine.bootTime(), notify: { machine.powerInfoPublished() })
    return published ? .done(first: 0, second: 0) : .invalidArgument
  }

  /// §26.1–3: the service drives suspend-to-idle and connected standby
  /// through the machine's sleep controller and board operations. The call
  /// is synchronous through the deep-idle cycle, as shutdown is through the
  /// quiesce. A `.recovering` answer means the rollback or drain has not
  /// finished; the composition owns the retries outside the call and the
  /// machine is degraded until they succeed. A mode the board does not
  /// support is `Unsupported`, never silently demoted: entering the wrong
  /// sleep would defeat the drain guarantee the caller asked for.
  // Invariant: `policy` and `space` are the pinned spaces.
  public mutating func sleep(resource: UInt64, mode: SleepMode) -> PowerServiceOutcome {
    let (authority, refused) = provenAuthority(resource)
    if let refused { return refused }
    guard let authority else { return .accessDenied }
    switch unsafe policy.pointee.sleep(
      authority, machine: calls.machine, mode: mode, power: space)
    {
    case .blocked: return .busy
    case .busy: return .badState
    case .unsupported: return .unsupported
    case .recovering: return .done(first: SleepResultWire.recovering, second: 0)
    case .wake(let cause): return .done(first: SleepResultWire.word(.wake(cause)), second: 0)
    case .armingFailed: return .done(first: SleepResultWire.word(.armingFailed), second: 0)
    case .deviceRefused: return .done(first: SleepResultWire.word(.deviceRefused), second: 0)
    case .platformRefused: return .done(first: SleepResultWire.word(.platformRefused), second: 0)
    case .platformReturned: return .done(first: SleepResultWire.word(.platformReturned), second: 0)
    }
  }

  /// The page is built in kernel scratch with the wake-source state held
  /// and leaves through the fault-recoverable accessor after it is
  /// released, so a fault in the caller's buffer never sleeps under that
  /// lock. Its cost is the page's length through the registry's live list.
  // Invariant: `wakeSources` is the pinned wake-source space. Every record
  // offset is inside the scratch: at most `pageRecords` records are yielded.
  public mutating func wakeSources(
    resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64
  ) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let size = WakeSourceListing.recordBytes
    guard bytes >= UInt64(size) else { return .bufferTooSmall(UInt64(size)) }
    let room = bytes / UInt64(size)
    let limit =
      room < UInt64(WakeSourceListing.pageRecords) ? Int(room) : WakeSourceListing.pageRecords
    var page = InlineArray<768, UInt8>(repeating: 0)
    var count = 0
    let next: UInt64? = unsafe wakeSources.pointee.sources(after: cursor, limit: limit) { source in
      let base = count * size
      func put(_ value: UInt64, _ offset: Int, _ width: Int) {
        for i in 0..<width {
          page[base + offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8))
        }
      }
      put(source.id, 0, 8)
      put(source.owner, 8, 8)
      put(source.device, 16, 8)
      put(WakeSourceKindWire.word(source.kind), 24, 4)
      put((source.enabled ? 1 : 0) | (source.selected ? 2 : 0), 28, 4)
      if let pattern = source.pattern {
        put(UInt64(pattern.offset), 32, 8)
        put(UInt64(pattern.byteCount), 40, 8)
      }
      count += 1
    }
    guard let next else { return .badState }
    if count != 0 {
      var calls = self.calls
      let written = withUnsafeBytes(of: &page) { raw in
        unsafe calls.writeBytes(
          to: address, from: UnsafeRawBufferPointer(rebasing: raw[0..<(count * size)]))
      }
      guard written else { return .invalidArgument }
    }
    return .done(first: UInt64(count), second: next)
  }

  /// A network pattern already range-checked by the provider, copied into
  /// kernel scratch before the registry lock is taken. Nil means either the
  /// user bytes could not be read or the record is not a valid version-1
  /// pattern; both are `InvalidArgument` to the call.
  // Invariant: The scratch is this call's; no user address becomes a pointer.
  private mutating func patternFromUser(_ address: UInt64) -> WakePattern? {
    var wire = InlineArray<288, UInt8>(repeating: 0)
    var calls = self.calls
    let read = withUnsafeMutableBytes(of: &wire) { bytes in
      unsafe calls.readBytes(from: address, into: bytes)
    }
    guard read else { return nil }
    func word(_ offset: Int) -> UInt64 {
      var value: UInt64 = 0
      for index in 0..<8 {
        value |= UInt64(wire[offset + index]) << UInt64(index * 8)
      }
      return value
    }
    guard word(0) == WakePatternWire.version, word(24) == 0 else { return nil }
    let offset = word(8)
    let count = word(16)
    guard offset <= UInt64(Int.max), count <= UInt64(WakePattern.maximumBytes) else { return nil }
    return WakePattern(offset: Int(offset), count: Int(count)) {
      wire[32 + $0]
    } maskByte: {
      wire[160 + $0]
    }
  }

  private static func wakeSourceOutcome(_ change: WakeSourceChange) -> PowerServiceOutcome {
    switch change {
    case .done: .done(first: 0, second: 0)
    case .notFound: .notFound
    case .armed: .badState
    }
  }

  /// §26.2 and DeviceKit.md section 16.4: the declaration is attributed to
  /// the owner the power service names, but the machine decides whether that
  /// owner may declare the source for the device. A network pattern is copied
  /// and validated first so no user memory is touched under the composition's
  /// process/device serialization; the machine calls the registration closure
  /// inside that serialization when the declaration is admissible.
  // Invariant: `wakeSources` is the pinned wake-source space.
  public mutating func registerWakeSource(
    resource: UInt64, owner: UInt64, device: UInt64, kind: WakeSourceKind,
    patternAddress: UInt64
  ) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let pattern: WakePattern?
    if kind == .networkPattern {
      guard let copied = patternFromUser(patternAddress) else { return .invalidArgument }
      pattern = copied
    } else {
      pattern = nil
    }
    let sources = unsafe self.wakeSources
    let registration = calls.machine.powerRegisterWakeSource(
      owner: owner, device: device, kind: kind
    ) {
      let id = unsafe sources.pointee.register(
        owner: owner, device: device, kind: kind, pattern: pattern)
      return id == 0 ? PowerWakeSourceRegistration.full : .registered(id)
    }
    switch registration {
    case .registered(let id): return .done(first: id, second: 0)
    case .inadmissible: return .accessDenied
    case .full: return .outOfMemory
    }
  }

  // Invariant: `wakeSources` is the pinned wake-source space.
  public mutating func unregisterWakeSource(resource: UInt64, owner: UInt64, source: UInt64)
    -> PowerServiceOutcome
  {
    if let refused = refusal(resource) { return refused }
    return unsafe Self.wakeSourceOutcome(
      wakeSources.pointee.unregister(owner: owner, id: source))
  }

  // Invariant: `wakeSources` is the pinned wake-source space.
  public mutating func setWakeSourceEnabled(
    resource: UInt64, owner: UInt64, source: UInt64, enabled: Bool
  ) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    return unsafe Self.wakeSourceOutcome(
      wakeSources.pointee.setEnabled(owner: owner, id: source, enabled: enabled))
  }

  /// The service's selection is an operation of the `Power` resource's
  /// policy, so the authority-bearing policy operation runs under the
  /// power-policy lock; the wake-source lock is inside it in every
  /// composition.
  // Invariant: `policy` and `wakeSources` are the pinned spaces.
  public mutating func selectWakeSource(resource: UInt64, source: UInt64, selected: Bool)
    -> PowerServiceOutcome
  {
    let (authority, refused) = provenAuthority(resource)
    if let refused { return refused }
    guard let authority else { return .accessDenied }
    let sources = unsafe self.wakeSources
    let change = unsafe policy.pointee.withPolicy { powerPolicy in
      unsafe sources.pointee.withRegistry { registry in
        guard registry.source(id: source) != nil else { return WakeSourceChange.notFound }
        guard !registry.isArmed(id: source) else { return WakeSourceChange.armed }
        return powerPolicy.selectWakeSource(
          authority, in: &registry, id: source, selected: selected)
          ? WakeSourceChange.done : WakeSourceChange.notFound
      }
    }
    return Self.wakeSourceOutcome(change)
  }

  /// Copy the pattern into the fixed wire record after the registry lock
  /// has been released. The source value itself is fixed storage copied
  /// under the lock, so user-memory faults are never taken there.
  // Invariant: `wakeSources` is the pinned wake-source space.
  public mutating func readWakeSourcePattern(resource: UInt64, source: UInt64, address: UInt64)
    -> PowerServiceOutcome
  {
    if let refused = refusal(resource) { return refused }
    guard let found = unsafe wakeSources.pointee.source(id: source) else { return .notFound }
    guard let pattern = found.pattern else { return .wrongType }
    var wire = InlineArray<288, UInt8>(repeating: 0)
    func put(_ value: UInt64, _ offset: Int) {
      for i in 0..<8 {
        wire[offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8))
      }
    }
    put(WakePatternWire.version, 0)
    put(UInt64(pattern.offset), 8)
    put(UInt64(pattern.byteCount), 16)
    for index in 0..<pattern.byteCount {
      wire[32 + index] = pattern.dataByte(at: index) ?? 0
      wire[160 + index] = pattern.maskByte(at: index) ?? 0
    }
    var calls = self.calls
    let written = withUnsafeBytes(of: &wire) { raw in
      unsafe calls.writeBytes(to: address, from: raw)
    }
    return written ? .done(first: 0, second: 0) : .invalidArgument
  }

  /// §26.5's battery-usage export. The page is built in kernel scratch with
  /// the energy lock held — each row settled to one Boot-clock instant
  /// there — and leaves through the fault-recoverable accessor after it is
  /// released, so a fault in the caller's buffer never sleeps under that
  /// lock. Its cost is the page's rows and their accounts' CPUs, never the
  /// table's capacity or the history of closed accounts.
  // Invariant: `energy` is the pinned energy space. Every record offset is
  // inside the scratch: at most `pageRecords` records are yielded.
  public mutating func energyAccounts(
    resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64
  ) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let size = EnergyAccountListing.recordBytes
    guard bytes >= UInt64(size) else { return .bufferTooSmall(UInt64(size)) }
    let room = bytes / UInt64(size)
    let limit =
      room < UInt64(EnergyAccountListing.pageRecords) ? Int(room) : EnergyAccountListing.pageRecords
    let now = calls.machine.bootTime()
    var page = InlineArray<1152, UInt8>(repeating: 0)
    var count = 0
    let next: UInt64? = unsafe energy.pointee.accounts(after: cursor, limit: limit, at: now) {
      row in
      let base = count * size
      func put(_ value: UInt64, _ offset: Int) {
        for i in 0..<8 {
          page[base + offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8))
        }
      }
      put(row.process, 0)
      put(row.usage.runtimeNs, 8)
      put(row.usage.unmodelledNs, 16)
      put(row.usage.cpu.microjoules, 24)
      put(row.usage.gpu, 32)
      put(row.usage.display, 40)
      put(row.usage.radio, 48)
      put(row.usage.lostReports, 56)
      put(row.unavailable ? 1 : 0, 64)
      count += 1
    }
    guard let next else { return .badState }
    if count != 0 {
      var calls = self.calls
      let written = withUnsafeBytes(of: &page) { raw in
        unsafe calls.writeBytes(
          to: address, from: UnsafeRawBufferPointer(rebasing: raw[0..<(count * size)]))
      }
      guard written else { return .invalidArgument }
    }
    return .done(first: UInt64(count), second: next)
  }
}
