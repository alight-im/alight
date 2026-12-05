import LibTesseraTarwin
import TarwinABI

// The power service's own calls (Tarwin.md sections 9.4 and 26, decisions
// PW-110 to PW-117 and PW-135): the nineteen train-private calls of the banks
// at 0x10900 through 0x10980. Applications see only `Power.read`,
// `WakeLock.acquire` and `Power.scheduleWake` (`Power.swift`); these methods
// are how the service holding the `Power` resource inspects and governs the
// kernel's wake locks, thermal zones, polling-CPU policy, frequency ceilings,
// wake sources, process-energy accounts and PowerInfo baseline publication.
// Like every entry they leave from
// LibTessera's code (section 10.1).

/// A thermal zone's role in the machine's policy.
public enum PowerThermalZoneRole: UInt64, Sendable {
  case platform = 0
  case skin = 1
}

/// The kind of wake event a driver declares.
public enum PowerWakeSourceKind: UInt64, Sendable {
  case interrupt = 0
  case timer = 1
  case networkPattern = 2
}

/// The machine transition the power service initiates.
public enum PowerShutdownKind: UInt64, Sendable {
  case powerOff = 0
  case restart = 1
}

/// What a synchronous shutdown initiation reached.
public enum PowerShutdownOutcome: UInt64, Sendable {
  /// The point of no return: a successful power-off or restart does not come
  /// back through the old kernel instance.
  case accepted = 0
  /// A device refused; every device that was quiesced has been restored.
  case deviceRefused = 1
  /// The platform refused before any effect; every device has been restored.
  case platformRefused = 2
  /// The shutdown was refused, but rollback has not finished. The machine is
  /// degraded until the composition's recovery machinery completes it.
  case rollbackInProgress = 3
}

/// The system sleep state the power service enters (Tarwin.md section 26.1).
public enum PowerSleepMode: UInt64, Sendable {
  case suspendToIdle = 0
  case connectedStandby = 1
}

/// What one synchronous sleep cycle reached. The wake cases are successful
/// entries that returned; the other cases are refusals or unfinished recovery,
/// with the machine running rather than asleep.
public enum PowerSleepOutcome: UInt64, Sendable {
  case wakeInterrupt = 0
  case wakeTimer = 1
  case wakeNetworkPattern = 2
  case wakePolicyChange = 3
  case armingFailed = 4
  case deviceRefused = 5
  case platformRefused = 6
  /// Deep idle returned with no latched wake.
  case platformReturned = 7
  /// A refusal's rollback or drain has not finished. The machine is degraded
  /// until the composition's recovery machinery completes it.
  case recovering = 8
}

/// The battery state the power service publishes.
public enum PowerBatteryState: UInt32, Sendable {
  case unknown = 0
  case discharging = 1
  case charging = 2
  case full = 3
  case notCharging = 4
}

/// The external supply the power service publishes.
public enum PowerExternalPower: UInt32, Sendable {
  case none = 0
  case usb = 1
  case wireless = 2
  case dock = 3
  case mains = 4
}

/// The PowerInfo facts the power service owns and publishes. The thermal
/// band, CPU throttle and update stamp are deliberately absent: the kernel
/// owns them and preserves or stamps them itself when it publishes this
/// baseline.
public struct PowerInfoPublication: Equatable, Sendable {
  /// Zero to 100, or `PowerInfo.noBattery` on a machine without a battery.
  public var batteryPercent: UInt32
  public var batteryState: PowerBatteryState
  public var externalPower: PowerExternalPower
  public var lowPowerMode: Bool
  public var timeToEmpty, timeToFull: UInt64
  public var powerDrawMilliwatts: UInt32
  public var gpuThrottlePercent: UInt32

  public init(
    batteryPercent: UInt32, batteryState: PowerBatteryState,
    externalPower: PowerExternalPower, lowPowerMode: Bool,
    timeToEmpty: UInt64, timeToFull: UInt64,
    powerDrawMilliwatts: UInt32, gpuThrottlePercent: UInt32
  ) {
    self.batteryPercent = batteryPercent
    self.batteryState = batteryState
    self.externalPower = externalPower
    self.lowPowerMode = lowPowerMode
    self.timeToEmpty = timeToEmpty
    self.timeToFull = timeToFull
    self.powerDrawMilliwatts = powerDrawMilliwatts
    self.gpuThrottlePercent = gpuThrottlePercent
  }

  var isPublishable: Bool {
    (batteryPercent <= 100 || batteryPercent == PowerInfo.noBattery)
      && gpuThrottlePercent <= 100
  }
}

/// The thermal state the kernel is enforcing.
public struct PowerThermalState: Equatable, Sendable {
  public enum Band: UInt64, Sendable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3
  }
  public var band: Band
  /// Every applicable zone had a fresh sample in the evaluation.
  public var complete: Bool
  public var staleZoneCount: Int
  public var zoneCount: Int
  /// Boottime of the evaluation whose state this is; zero before the first.
  public var evaluatedAt: UInt64

  init(word: UInt64, evaluatedAt: UInt64) throws(TesseraError) {
    let bandWord = word & 0xff
    guard let band = Band(rawValue: bandWord) else { throw TesseraError(.badState) }
    self.band = band
    complete = word & (1 << 8) != 0
    staleZoneCount = Int((word >> 16) & 0xffff)
    zoneCount = Int(word >> 32)
    self.evaluatedAt = evaluatedAt
  }
}

/// One record page answered by a `Power` listing call. The records borrow
/// the caller's output buffer; nothing is copied into a second home.
public struct PowerRecordPage {
  public let count: Int
  public let nextCursor: UInt64
  public let recordBytes: Int
  private var bytes: UnsafeRawBufferPointer

  init(count: Int, nextCursor: UInt64, recordBytes: Int, bytes: UnsafeRawBufferPointer) {
    self.count = count
    self.nextCursor = nextCursor
    self.recordBytes = recordBytes
    self.bytes = bytes
  }

  /// The record's wire bytes. `BadState` is impossible for an index the
  /// kernel said it wrote; the check keeps a caller's mistake out of bounds.
  public func wireRecord(_ index: Int) throws(TesseraError) -> UnsafeRawBufferPointer {
    guard index >= 0, index < count else { throw TesseraError(.invalidArgument) }
    let start = index * recordBytes
    guard start + recordBytes <= bytes.count else { throw TesseraError(.badState) }
    return UnsafeRawBufferPointer(rebasing: bytes[start..<start + recordBytes])
  }
}

/// One listed wake lock. `reason` borrows the listing page.
public struct PowerWakeLockRecord {
  public enum Scope: Equatable, Sendable {
    case system
    case device(UInt64)
  }
  public static let byteCount = 112
  public var id, process: UInt64
  public var kind: WakeLockKind
  public var scope: Scope
  public var deadline: UInt64
  public var reason: UnsafeRawBufferPointer

  public init(wire bytes: UnsafeRawBufferPointer) throws(TesseraError) {
    guard bytes.count >= Self.byteCount else { throw TesseraError(.invalidArgument) }
    id = Wire.u64(bytes, 0)
    process = Wire.u64(bytes, 8)
    guard let kind = WakeLockKind(rawValue: Wire.u32(bytes, 16)) else {
      throw TesseraError(.badState)
    }
    self.kind = kind
    let device = Wire.u64(bytes, 24)
    switch Wire.u32(bytes, 20) {
    case 0:
      guard device == 0 else { throw TesseraError(.badState) }
      scope = .system
    case 1:
      scope = .device(device)
    default:
      throw TesseraError(.badState)
    }
    deadline = Wire.u64(bytes, 32)
    let reasonWord = Wire.u64(bytes, 40)
    guard reasonWord <= 64 else { throw TesseraError(.badState) }
    let reasonBytes = Int(reasonWord)
    reason = UnsafeRawBufferPointer(rebasing: bytes[48..<(48 + reasonBytes)])
  }
}

public struct PowerWakeLockPage {
  public var page: PowerRecordPage
  public var count: Int { page.count }
  public var nextCursor: UInt64 { page.nextCursor }
  public func record(_ index: Int) throws(TesseraError) -> PowerWakeLockRecord {
    try PowerWakeLockRecord(wire: page.wireRecord(index))
  }
}

/// One listed wake-source registration.
public struct PowerWakeSourceRecord: Equatable, Sendable {
  public static let byteCount = 48
  public var id, owner, device: UInt64
  public var kind: PowerWakeSourceKind
  public var ownerEnabled, selected: Bool
  public var patternOffset, patternBytes: UInt64

  public init(wire bytes: UnsafeRawBufferPointer) throws(TesseraError) {
    guard bytes.count >= Self.byteCount else { throw TesseraError(.invalidArgument) }
    id = Wire.u64(bytes, 0)
    owner = Wire.u64(bytes, 8)
    device = Wire.u64(bytes, 16)
    guard let kind = PowerWakeSourceKind(rawValue: UInt64(Wire.u32(bytes, 24))) else {
      throw TesseraError(.badState)
    }
    self.kind = kind
    let flags = Wire.u32(bytes, 28)
    guard flags & ~3 == 0 else { throw TesseraError(.badState) }
    ownerEnabled = flags & 1 != 0
    selected = flags & 2 != 0
    patternOffset = Wire.u64(bytes, 32)
    patternBytes = Wire.u64(bytes, 40)
    if kind == .networkPattern {
      guard patternBytes > 0, patternBytes <= UInt64(PowerWakePattern.maximumBytes)
      else { throw TesseraError(.badState) }
    } else {
      guard patternOffset == 0, patternBytes == 0 else { throw TesseraError(.badState) }
    }
  }
}

public struct PowerWakeSourcePage {
  public var page: PowerRecordPage
  public var count: Int { page.count }
  public var nextCursor: UInt64 { page.nextCursor }
  public func record(_ index: Int) throws(TesseraError) -> PowerWakeSourceRecord {
    try PowerWakeSourceRecord(wire: page.wireRecord(index))
  }
}

/// One process-energy account, settled to the scan instant of its page.
public struct PowerEnergyAccount: Equatable, Sendable {
  public static let byteCount = 72
  public var process: UInt64
  public var runtimeNanoseconds, unmodelledNanoseconds: UInt64
  /// Microjoules attributed to each consumer.
  public var cpuMicrojoules, gpuMicrojoules, displayMicrojoules, radioMicrojoules: UInt64
  public var lostDriverReports: UInt64
  /// The row is the account's last settled state rather than exact at the
  /// scan instant; a report must never present it as exact.
  public var cpuAccountingUnavailable: Bool

  public init(wire bytes: UnsafeRawBufferPointer) throws(TesseraError) {
    guard bytes.count >= Self.byteCount else { throw TesseraError(.invalidArgument) }
    process = Wire.u64(bytes, 0)
    runtimeNanoseconds = Wire.u64(bytes, 8)
    unmodelledNanoseconds = Wire.u64(bytes, 16)
    cpuMicrojoules = Wire.u64(bytes, 24)
    gpuMicrojoules = Wire.u64(bytes, 32)
    displayMicrojoules = Wire.u64(bytes, 40)
    radioMicrojoules = Wire.u64(bytes, 48)
    lostDriverReports = Wire.u64(bytes, 56)
    let flags = Wire.u64(bytes, 64)
    guard flags & ~1 == 0 else { throw TesseraError(.badState) }
    cpuAccountingUnavailable = flags & 1 != 0
  }
}

public struct PowerEnergyAccountPage {
  public var page: PowerRecordPage
  public var count: Int { page.count }
  public var nextCursor: UInt64 { page.nextCursor }
  public func record(_ index: Int) throws(TesseraError) -> PowerEnergyAccount {
    try PowerEnergyAccount(wire: page.wireRecord(index))
  }
}

/// A fixed-size network wake pattern. The significant bytes and mask are
/// inline, so a driver or the power service never allocates to declare one.
public struct PowerWakePattern: Equatable, Sendable {
  public static let maximumBytes = 128
  public static let wireByteCount = 288
  public private(set) var offset: Int
  public private(set) var byteCount: Int
  private var data: InlineArray<128, UInt8>
  private var mask: InlineArray<128, UInt8>

  public init?(offset: Int, data significant: UnsafeRawBufferPointer, mask maskBytes: UnsafeRawBufferPointer) {
    guard offset >= 0, significant.count > 0, significant.count <= Self.maximumBytes,
      significant.count == maskBytes.count, significant.baseAddress != nil, maskBytes.baseAddress != nil
    else { return nil }
    var masked = false
    for byte in maskBytes where byte != 0 { masked = true }
    guard masked else { return nil }
    self.offset = offset
    byteCount = significant.count
    data = InlineArray<128, UInt8>(repeating: 0)
    mask = InlineArray<128, UInt8>(repeating: 0)
    for index in 0..<significant.count {
      data[index] = significant[index]
      mask[index] = maskBytes[index]
    }
  }

  public func dataByte(at index: Int) -> UInt8 {
    precondition(index >= 0 && index < byteCount)
    return data[index]
  }
  public func maskByte(at index: Int) -> UInt8 {
    precondition(index >= 0 && index < byteCount)
    return mask[index]
  }

  public static func == (_ left: PowerWakePattern, _ right: PowerWakePattern) -> Bool {
    guard left.offset == right.offset, left.byteCount == right.byteCount else { return false }
    for index in 0..<left.byteCount {
      if left.data[index] != right.data[index] || left.mask[index] != right.mask[index] {
        return false
      }
    }
    return true
  }

  /// Write the fixed version-1 record the kernel reads.
  func encode(into bytes: UnsafeMutableRawBufferPointer) throws(TesseraError) {
    guard bytes.count >= Self.wireByteCount, let base = bytes.baseAddress else {
      throw TesseraError(.invalidArgument)
    }
    for index in bytes.indices { bytes[index] = 0 }
    Wire.put(UInt64(1), bytes, 0)
    Wire.put(UInt64(offset), bytes, 8)
    Wire.put(UInt64(byteCount), bytes, 16)
    for index in 0..<byteCount {
      base.advanced(by: 32 + index).storeBytes(of: data[index], as: UInt8.self)
      base.advanced(by: 160 + index).storeBytes(of: mask[index], as: UInt8.self)
    }
  }

  /// Decode the fixed version-1 record the kernel writes.
  public init(wire bytes: UnsafeRawBufferPointer) throws(TesseraError) {
    guard bytes.count >= Self.wireByteCount else { throw TesseraError(.invalidArgument) }
    guard Wire.u64(bytes, 0) == 1, Wire.u64(bytes, 24) == 0 else {
      throw TesseraError(.badState)
    }
    let offset = Wire.u64(bytes, 8)
    let count = Wire.u64(bytes, 16)
    guard offset <= UInt64(Int.max), count > 0, count <= UInt64(Self.maximumBytes)
    else { throw TesseraError(.badState) }
    self.offset = Int(offset)
    byteCount = Int(count)
    data = InlineArray<128, UInt8>(repeating: 0)
    mask = InlineArray<128, UInt8>(repeating: 0)
    var masked = false
    for index in 0..<byteCount {
      data[index] = bytes[32 + index]
      mask[index] = bytes[160 + index]
      if bytes[160 + index] != 0 { masked = true }
    }
    guard masked else { throw TesseraError(.badState) }
  }
}

private func checkedPowerPageCount(
  _ count: UInt64, recordBytes: Int, bufferBytes: Int
) throws(TesseraError) -> Int {
  guard count <= UInt64(bufferBytes / recordBytes) else { throw TesseraError(.badState) }
  return Int(count)
}

extension LibTessera {
  /// Train-private: one page of the wake locks holding power, oldest first.
  /// Pass the previous page's `nextCursor`; zero starts at the oldest. A
  /// cursor whose lock ended is `BadState`: start again from zero.
  public mutating func powerWakeLocks(
    _ power: Handle, cursor: UInt64 = 0, into out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> PowerWakeLockPage {
    let result = try call(
      TarwinCall.powerWakeLocks, power.raw, 1, cursor, address(out.baseAddress), UInt64(out.count))
    return PowerWakeLockPage(
      page: PowerRecordPage(
        count: try checkedPowerPageCount(
          result.first, recordBytes: PowerWakeLockRecord.byteCount, bufferBytes: out.count),
        nextCursor: result.second,
        recordBytes: PowerWakeLockRecord.byteCount, bytes: UnsafeRawBufferPointer(out)))
  }

  /// Train-private: revoke one lock under thermal or battery policy.
  public mutating func powerRevokeWakeLock(_ power: Handle, lock: UInt64) throws(TesseraError) {
    guard lock != 0 else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.powerRevokeWakeLock, power.raw, lock)
  }

  /// Train-private: register a sensor driver's thermal zone. Temperatures
  /// are signed millidegrees Celsius and must strictly rise; `staleAfter` is
  /// the zone's freshness window in Boottime nanoseconds. The result is the
  /// zone identifier samples and removal name.
  public mutating func powerRegisterThermalZone(
    _ power: Handle, role: PowerThermalZoneRole, fairMillidegrees: Int32,
    seriousMillidegrees: Int32, criticalMillidegrees: Int32, staleAfter: UInt64
  ) throws(TesseraError) -> UInt64 {
    guard fairMillidegrees < seriousMillidegrees, seriousMillidegrees < criticalMillidegrees,
      staleAfter != 0, staleAfter != .max
    else { throw TesseraError(.invalidArgument) }
    return try call(
      TarwinCall.powerRegisterThermalZone, power.raw, role.rawValue,
      UInt64(bitPattern: Int64(fairMillidegrees)), UInt64(bitPattern: Int64(seriousMillidegrees)),
      UInt64(bitPattern: Int64(criticalMillidegrees)), staleAfter).first
  }

  public mutating func powerRecordThermalSample(
    _ power: Handle, zone: UInt64, millidegrees: Int32
  ) throws(TesseraError) {
    guard zone != 0 else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.powerRecordThermalSample, power.raw, zone,
      UInt64(bitPattern: Int64(millidegrees)))
  }

  public mutating func powerRemoveThermalZone(_ power: Handle, zone: UInt64) throws(TesseraError) {
    guard zone != 0 else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.powerRemoveThermalZone, power.raw, zone)
  }

  /// Train-private: the thermal state the kernel is enforcing now.
  public mutating func powerThermalState(_ power: Handle) throws(TesseraError) -> PowerThermalState {
    let result = try call(TarwinCall.powerThermalState, power.raw)
    return try PowerThermalState(word: result.first, evaluatedAt: result.second)
  }

  /// Train-private: grant `process` (a system service's koid) dedicated
  /// polling CPU `cpu` (Tarwin.md section 10.5 rule 2). `Busy` carries the
  /// process holding the CPU; `BadState` carries the CPU the process holds.
  public mutating func powerAllowPolling(_ power: Handle, process: UInt64, cpu: UInt32)
    throws(TesseraError)
  {
    guard process != 0 else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.powerAllowPolling, power.raw, process, UInt64(cpu))
  }

  public mutating func powerWithdrawPolling(_ power: Handle, process: UInt64) throws(TesseraError) {
    guard process != 0 else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.powerWithdrawPolling, power.raw, process)
  }

  /// Train-private: set one frequency cluster's policy ceiling; zero hertz
  /// clears it.
  public mutating func powerSetFrequencyCeiling(
    _ power: Handle, cluster: UInt32, hertz: UInt64
  ) throws(TesseraError) {
    _ = try call(TarwinCall.powerSetFrequencyCeiling, power.raw, UInt64(cluster), hertz)
  }

  /// Train-private: one page of the live wake-source registrations, oldest
  /// first, with the same cursor rule as `powerWakeLocks`.
  public mutating func powerWakeSources(
    _ power: Handle, cursor: UInt64 = 0, into out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> PowerWakeSourcePage {
    let result = try call(
      TarwinCall.powerWakeSources, power.raw, 1, cursor, address(out.baseAddress), UInt64(out.count))
    return PowerWakeSourcePage(
      page: PowerRecordPage(
        count: try checkedPowerPageCount(
          result.first, recordBytes: PowerWakeSourceRecord.byteCount, bufferBytes: out.count),
        nextCursor: result.second,
        recordBytes: PowerWakeSourceRecord.byteCount, bytes: UnsafeRawBufferPointer(out)))
  }

  /// Train-private: register a driver's declared wake source, attributed to
  /// `owner` and `device` by the service. A network pattern must be present
  /// exactly for `.networkPattern`; the result is the source identifier.
  public mutating func powerRegisterWakeSource(
    _ power: Handle, owner: UInt64, device: UInt64, kind: PowerWakeSourceKind,
    pattern: PowerWakePattern? = nil
  ) throws(TesseraError) -> UInt64 {
    guard owner != 0, kind == .timer || device != 0 else {
      throw TesseraError(.invalidArgument)
    }
    if kind == .networkPattern {
      guard let pattern else { throw TesseraError(.invalidArgument) }
      var scratch = InlineArray<36, UInt64>(repeating: 0)
      return try withScratch(&scratch, PowerWakePattern.wireByteCount) { bytes throws(TesseraError) in
        try pattern.encode(into: bytes)
        return try call(
          TarwinCall.powerRegisterWakeSource, power.raw, owner, device, kind.rawValue,
          address(bytes.baseAddress)).first
      }
    }
    guard pattern == nil else { throw TesseraError(.invalidArgument) }
    return try call(
      TarwinCall.powerRegisterWakeSource, power.raw, owner, device, kind.rawValue, 0).first
  }

  public mutating func powerUnregisterWakeSource(
    _ power: Handle, owner: UInt64, source: UInt64
  ) throws(TesseraError) {
    guard owner != 0, source != 0 else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.powerUnregisterWakeSource, power.raw, owner, source)
  }

  public mutating func powerSetWakeSourceEnabled(
    _ power: Handle, owner: UInt64, source: UInt64, enabled: Bool
  ) throws(TesseraError) {
    guard owner != 0, source != 0 else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.powerSetWakeSourceEnabled, power.raw, owner, source, enabled ? 1 : 0)
  }

  /// Train-private: the service's selection of a source for future arming.
  public mutating func powerSelectWakeSource(
    _ power: Handle, source: UInt64, selected: Bool
  ) throws(TesseraError) {
    guard source != 0 else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.powerSelectWakeSource, power.raw, source, selected ? 1 : 0)
  }

  /// Train-private: read a network pattern's fixed record. `WrongType` when
  /// the source has no pattern.
  public mutating func powerReadWakeSourcePattern(
    _ power: Handle, source: UInt64
  ) throws(TesseraError) -> PowerWakePattern {
    guard source != 0 else { throw TesseraError(.invalidArgument) }
    var scratch = InlineArray<36, UInt64>(repeating: 0)
    return try withScratch(&scratch, PowerWakePattern.wireByteCount) { bytes throws(TesseraError) in
      _ = try call(
        TarwinCall.powerReadWakeSourcePattern, power.raw, source, address(bytes.baseAddress))
      return try PowerWakePattern(wire: UnsafeRawBufferPointer(bytes))
    }
  }

  /// Train-private: power off or restart the machine. The call is synchronous
  /// through the device quiesce; `BadState` means a transition is already in
  /// flight or the machine has passed the point of no return.
  public mutating func powerShutdown(
    _ power: Handle, kind: PowerShutdownKind
  ) throws(TesseraError) -> PowerShutdownOutcome {
    let result = try call(TarwinCall.powerShutdown, power.raw, kind.rawValue)
    guard let outcome = PowerShutdownOutcome(rawValue: result.first) else {
      throw TesseraError(.badState)
    }
    return outcome
  }

  /// Train-private: enter suspend-to-idle or connected standby. The call is
  /// synchronous through the deep-idle cycle. `Busy` is a temporary inhibitor
  /// such as a wake lock or a pending wake; `BadState` is a transition already
  /// in flight or the terminal state after shutdown; `Unsupported` is a mode
  /// the board does not have. No supported mode is silently demoted.
  public mutating func powerSleep(
    _ power: Handle, mode: PowerSleepMode
  ) throws(TesseraError) -> PowerSleepOutcome {
    let result = try call(TarwinCall.powerSleep, power.raw, mode.rawValue)
    guard let outcome = PowerSleepOutcome(rawValue: result.first) else {
      throw TesseraError(.badState)
    }
    return outcome
  }

  /// Train-private: publish the service-owned baseline facts of the shared
  /// PowerInfo record. The kernel substitutes them into the page in one
  /// serialized write, preserving its thermal band and CPU throttle and
  /// stamping the publication's Boot-clock instant itself.
  public mutating func powerPublishInfo(
    _ power: Handle, _ publication: PowerInfoPublication
  ) throws(TesseraError) {
    guard publication.isPublishable else { throw TesseraError(.invalidArgument) }
    let state = UInt64(publication.batteryPercent)
      | (UInt64(publication.batteryState.rawValue) << 32)
    let supply = UInt64(publication.externalPower.rawValue)
      | ((publication.lowPowerMode ? UInt64(1) : 0) << 32)
    let rates = UInt64(publication.powerDrawMilliwatts)
      | (UInt64(publication.gpuThrottlePercent) << 32)
    _ = try call(
      TarwinCall.powerPublishInfo, power.raw, state, supply,
      publication.timeToEmpty, publication.timeToFull, rates)
  }

  /// Train-private: one page of the open process-energy accounts, oldest
  /// first. Every row of the page is settled to one Boottime scan instant.
  public mutating func powerEnergyAccounts(
    _ power: Handle, cursor: UInt64 = 0, into out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> PowerEnergyAccountPage {
    let result = try call(
      TarwinCall.powerEnergyAccounts, power.raw, 1, cursor, address(out.baseAddress),
      UInt64(out.count))
    return PowerEnergyAccountPage(
      page: PowerRecordPage(
        count: try checkedPowerPageCount(
          result.first, recordBytes: PowerEnergyAccount.byteCount, bufferBytes: out.count),
        nextCursor: result.second,
        recordBytes: PowerEnergyAccount.byteCount, bytes: UnsafeRawBufferPointer(out)))
  }
}
