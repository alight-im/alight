import TarwinFirmware

// ACPI Time and Alarm devices (ACPI 6.5 §9.17) are the firmware-backed
// timed-wake and real-time boundary behind Tarwin §26.2's wake alarms.
// ACPI000E keeps two independent power-source timers, exact expired-timer
// persistence evidence and an optional sixteen-byte real-time structure.
// This file validates those firmware objects and preserves their exact
// DWORD and byte vocabularies. It does not decide which wake alarm the
// power service programs, which timer applies to the machine's power
// source, or whether the fixed RTC or UEFI time interface is preferable;
// those are machine and power-policy composition.

/// One ACPI Time and Alarm timer.
public enum AcpiTimeAlarmTimer: UInt32, Equatable, Sendable {
  /// The timer whose expiration wakes while the machine is on AC power.
  /// ACPI's power-independent one-timer form also uses this timer.
  case ac = 0
  /// The timer whose expiration wakes while the machine is on DC power.
  case dc = 1
}

/// One ACPI000E device and the exact method inventory its namespace node
/// carries.
///
/// `capabilityBits` is the validated `_GCP` DWORD exactly as firmware
/// published it. The booleans are presence evidence only; capabilities decide
/// whether a present method is part of the supported interface. When ACPI
/// requires a method for a capability, the scan has already validated its
/// presence and exact argument count. Extra conditional methods are preserved
/// by presence but are not reinterpreted as capability evidence.
public struct AcpiTimeAlarmDevice: Equatable, Sendable {
  public let node: AcpiNodeID
  public let capabilityBits: UInt32
  public let hasRealTimeReadMethod: Bool
  public let hasRealTimeWriteMethod: Bool
  public let hasWakeStatusMethod: Bool
  public let hasClearWakeStatusMethod: Bool
  public let hasSetExpiredTimerPolicyMethod: Bool
  public let hasSetTimerValueMethod: Bool
  public let hasExpiredTimerPolicyMethod: Bool
  public let hasTimerValueMethod: Bool

  public init(
    node: AcpiNodeID, capabilityBits: UInt32,
    hasRealTimeReadMethod: Bool, hasRealTimeWriteMethod: Bool,
    hasWakeStatusMethod: Bool, hasClearWakeStatusMethod: Bool,
    hasSetExpiredTimerPolicyMethod: Bool, hasSetTimerValueMethod: Bool,
    hasExpiredTimerPolicyMethod: Bool, hasTimerValueMethod: Bool
  ) {
    self.node = node
    self.capabilityBits = capabilityBits
    self.hasRealTimeReadMethod = hasRealTimeReadMethod
    self.hasRealTimeWriteMethod = hasRealTimeWriteMethod
    self.hasWakeStatusMethod = hasWakeStatusMethod
    self.hasClearWakeStatusMethod = hasClearWakeStatusMethod
    self.hasSetExpiredTimerPolicyMethod = hasSetExpiredTimerPolicyMethod
    self.hasSetTimerValueMethod = hasSetTimerValueMethod
    self.hasExpiredTimerPolicyMethod = hasExpiredTimerPolicyMethod
    self.hasTimerValueMethod = hasTimerValueMethod
  }

  public var supportsACWake: Bool { capabilityBits & 0x1 != 0 }
  public var supportsDCWake: Bool { capabilityBits & 0x2 != 0 }
  public var supportsRealTime: Bool { capabilityBits & 0x4 != 0 }
  public var realTimeHasMillisecondAccuracy: Bool { capabilityBits & 0x8 != 0 }
  public var wakeStatusCorrectForS4S5: Bool { capabilityBits & 0x10 != 0 }
  public var supportsS4WakeOnAC: Bool { capabilityBits & 0x20 != 0 }
  public var supportsS5WakeOnAC: Bool { capabilityBits & 0x40 != 0 }
  public var supportsS4WakeOnDC: Bool { capabilityBits & 0x80 != 0 }
  public var supportsS5WakeOnDC: Bool { capabilityBits & 0x100 != 0 }
}

/// Why Time and Alarm evidence could not be decoded or a method was not
/// usable.
public enum AcpiTimeAlarmFailure: UInt8, Equatable, Sendable, Error {
  /// Firmware evaluation failed or exceeded the interpreter budget.
  case evaluation = 1
  /// `_GCP`, a method shape, a return value, reserved bits or the packed
  /// real-time buffer violate ACPI's Time and Alarm vocabulary.
  case malformedTimeAlarm = 2
  /// Caller-pinned scan output is too small.
  case capacity = 3
  /// A runtime operation named a node that is not a device or lacks the
  /// method it needs.
  case absent = 4
  /// The caller asked for a real-time setting outside ACPI's range, so no
  /// firmware method was invoked.
  case invalidInput = 5
}

/// ACPI's exact zero/one wake-status vocabulary for one timer.
public struct AcpiTimeAlarmWakeStatus: Equatable, Sendable {
  /// The timer expired. Expiration persists even when it did not wake the
  /// platform because the power source did not match the timer.
  public let expired: Bool
  /// Firmware reports that this timer caused the platform wake.
  public let causedWake: Bool

  public init(expired: Bool, causedWake: Bool) {
    self.expired = expired
    self.causedWake = causedWake
  }
}

/// The exact two-valued `_SRT` result.
public enum AcpiTimeAlarmRealTimeOperationResult: UInt32, Equatable, Sendable {
  case success = 0
  case failure = 0xffff_ffff
}

/// The exact two-valued result of `_CWS`, `_STP` and `_STV`.
public enum AcpiTimeAlarmTimerOperationResult: UInt32, Equatable, Sendable {
  case success = 0
  case failure = 1
}

/// The validated sixteen-byte real-time answer of `_GRT`.
///
/// `timeZoneMinutes` is the signed two's-complement WORD exactly as ACPI
/// defines it: minutes local time lags UTC. The value 2047 means unspecified
/// and is preserved rather than being rewritten as zero or nil. Daylight is
/// the exact two-bit mask; the bits' adjustment meaning is composition
/// knowledge, not something this decoder applies to the clock fields.
public struct AcpiTimeAlarmTime: Equatable, Sendable {
  public let year: UInt16
  public let month: UInt8
  public let day: UInt8
  public let hour: UInt8
  public let minute: UInt8
  public let second: UInt8
  /// False is ACPI's explicit invalid-time/report-failure answer, not a
  /// malformed object. The surrounding fields still had to satisfy the fixed
  /// buffer vocabulary before this value was produced.
  public let valid: Bool
  public let milliseconds: UInt16
  public let timeZoneMinutes: Int16
  public let daylightBits: UInt8

  public init(
    year: UInt16, month: UInt8, day: UInt8, hour: UInt8, minute: UInt8,
    second: UInt8, valid: Bool, milliseconds: UInt16, timeZoneMinutes: Int16,
    daylightBits: UInt8
  ) {
    self.year = year
    self.month = month
    self.day = day
    self.hour = hour
    self.minute = minute
    self.second = second
    self.valid = valid
    self.milliseconds = milliseconds
    self.timeZoneMinutes = timeZoneMinutes
    self.daylightBits = daylightBits
  }

  public var timeZoneUnspecified: Bool { timeZoneMinutes == 2_047 }
}

/// One real-time setting for `_SRT`. The input buffer has a reserved pad
/// byte where `_GRT` carries Valid, so the setting carries no validity bit.
public struct AcpiTimeAlarmTimeSetting: Equatable, Sendable {
  public let year: UInt16
  public let month: UInt8
  public let day: UInt8
  public let hour: UInt8
  public let minute: UInt8
  public let second: UInt8
  public let milliseconds: UInt16
  public let timeZoneMinutes: Int16
  public let daylightBits: UInt8

  public init(
    year: UInt16, month: UInt8, day: UInt8, hour: UInt8, minute: UInt8,
    second: UInt8, milliseconds: UInt16, timeZoneMinutes: Int16,
    daylightBits: UInt8
  ) {
    self.year = year
    self.month = month
    self.day = day
    self.hour = hour
    self.minute = minute
    self.second = second
    self.milliseconds = milliseconds
    self.timeZoneMinutes = timeZoneMinutes
    self.daylightBits = daylightBits
  }
}

/// What one Time and Alarm device Notify means.
public enum AcpiTimeAlarmNotify: Equatable, Sendable {
  /// Notify 0x2: the wake-alarm device reports a wake alarm event.
  case wakeAlarm
  /// Any other notification value is outside ACPI's Time and Alarm contract.
  case unsupported(UInt64)
}

/// Classify one Time and Alarm device Notify. The node binding, wake-status
/// read/clear ordering and power response remain machine composition.
@_semantics("tarwin.context.any")
public func acpiTimeAlarmNotify(value: UInt64) -> AcpiTimeAlarmNotify {
  switch value {
  case 2: return .wakeAlarm
  default: return .unsupported(value)
  }
}

/// Whether `_GCP`'s bits obey every dependency ACPI states. Bits nine and
/// above are reserved. DC support implies AC support; deeper S4/S5 support
/// implies both shallower support and correct S4/S5 wake-status evidence.
@_semantics("tarwin.context.any")
private func acpiTimeAlarmCapabilitiesValid(_ bits: UInt32) -> Bool {
  guard bits & ~UInt32(0x1ff) == 0 else { return false }
  let ac = bits & 0x1 != 0
  let dc = bits & 0x2 != 0
  let s4s5Status = bits & 0x10 != 0
  let acS4 = bits & 0x20 != 0
  let acS5 = bits & 0x40 != 0
  let dcS4 = bits & 0x80 != 0
  let dcS5 = bits & 0x100 != 0
  if dc, !ac { return false }
  if acS4, !ac { return false }
  if acS5, !acS4 { return false }
  if dcS4, !dc || !acS4 { return false }
  if dcS5, !dcS4 || !acS5 { return false }
  if acS4 || acS5 || dcS4 || dcS5, !s4s5Status { return false }
  return true
}

private func acpiTimeAlarmMethod<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  name: [UInt8], arguments: Int
) -> Result<AcpiNodeID, AcpiTimeAlarmFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  guard let method = acpi.ownObject(node, name) else { return .failure(.absent) }
  guard acpi.argumentCount(of: method) == arguments else {
    return .failure(.malformedTimeAlarm)
  }
  return .success(method)
}

/// Whether one optional conditional method exists, and whether a present
/// object has the exact method argument count ACPI defines.
private func acpiTimeAlarmOptionalMethodValid<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  name: [UInt8], arguments: Int
) -> Bool? {
  guard let method = acpi.ownObject(node, name) else { return false }
  guard acpi.argumentCount(of: method) == arguments else { return nil }
  return true
}

/// Scan ACPI000E Time and Alarm devices in namespace order.
///
/// `_GCP` must be a zero-argument method returning one DWORD with no
/// reserved bits and with every ACPI capability dependency satisfied. When
/// bit zero says wake is implemented, `_GWS`, `_CWS`, `_STP`, `_STV`, `_TIP`
/// and `_TIV` must all exist with their exact arities. When bit two says real
/// time is implemented, `_GRT` and `_SRT` must likewise exist. A conditional
/// method present despite its capability being clear is still shape-checked:
/// malformed firmware never becomes a harmless extra object. The namespace is
/// validated completely before the first output row is written, and capacity
/// publishes nothing.
///
/// Wake routing objects are deliberately not validated here. `_PRW` has the
/// hardware-reduced ACPI exception ACPI states, and `_PRW`/`_DSW`/`_PSW`/`_SxW` are
/// decoded by the generic wake surfaces rather than duplicated as
/// timer-specific evidence.
public func acpiTimeAlarmDevices<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  devices: UnsafeMutableBufferPointer<AcpiTimeAlarmDevice>
) -> Result<Int, AcpiTimeAlarmFailure> {
  var pending: [AcpiTimeAlarmDevice] = []
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    guard acpi.hardwareIdentifier(of: node, is: Array("ACPI000E".utf8)) else { continue }
    let capabilityMethod: AcpiNodeID
    switch acpiTimeAlarmMethod(&acpi, device: node, name: acpiName("_GCP"), arguments: 0) {
    case .success(let method): capabilityMethod = method
    case .failure(.absent): return .failure(.malformedTimeAlarm)
    case .failure(let failure): return .failure(failure)
    }
    let capabilities: UInt32
    switch acpi.evaluate(capabilityMethod) {
    case .failure: return .failure(.evaluation)
    case .success(.integer(let value)):
      guard value <= UInt64(UInt32.max) else { return .failure(.malformedTimeAlarm) }
      capabilities = UInt32(value)
    case .success: return .failure(.malformedTimeAlarm)
    }
    guard acpiTimeAlarmCapabilitiesValid(capabilities) else {
      return .failure(.malformedTimeAlarm)
    }

    let objects: [(name: [UInt8], arguments: Int, wake: Bool)] = [
      (acpiName("_GRT"), 0, false),
      (acpiName("_SRT"), 1, false),
      (acpiName("_GWS"), 1, true),
      (acpiName("_CWS"), 1, true),
      (acpiName("_STP"), 2, true),
      (acpiName("_STV"), 2, true),
      (acpiName("_TIP"), 1, true),
      (acpiName("_TIV"), 1, true),
    ]
    var presence: [Bool] = []
    presence.reserveCapacity(objects.count)
    for object in objects {
      guard let present = acpiTimeAlarmOptionalMethodValid(
        &acpi, device: node, name: object.name, arguments: object.arguments)
      else { return .failure(.malformedTimeAlarm) }
      let required = object.wake ? capabilities & 0x1 != 0 : capabilities & 0x4 != 0
      if required, !present { return .failure(.malformedTimeAlarm) }
      presence.append(present)
    }

    pending.append(
      AcpiTimeAlarmDevice(
        node: node, capabilityBits: capabilities,
        hasRealTimeReadMethod: presence[0], hasRealTimeWriteMethod: presence[1],
        hasWakeStatusMethod: presence[2], hasClearWakeStatusMethod: presence[3],
        hasSetExpiredTimerPolicyMethod: presence[4], hasSetTimerValueMethod: presence[5],
        hasExpiredTimerPolicyMethod: presence[6], hasTimerValueMethod: presence[7]))
  }
  guard pending.count <= devices.count else { return .failure(.capacity) }
  for (index, row) in pending.enumerated() {
    devices.initializeElement(at: index, to: row)
  }
  return .success(pending.count)
}

/// Re-evaluate one device's `_GCP`. The exact validated DWORD is returned;
/// composition decides whether it may replace a boot-time row atomically.
public func acpiTimeAlarmCapabilities<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<UInt32, AcpiTimeAlarmFailure> {
  let method: AcpiNodeID
  switch acpiTimeAlarmMethod(&acpi, device: node, name: acpiName("_GCP"), arguments: 0) {
  case .success(let found): method = found
  case .failure(let failure): return .failure(failure)
  }
  switch acpi.evaluate(method) {
  case .failure: return .failure(.evaluation)
  case .success(.integer(let value)):
    guard value <= UInt64(UInt32.max), acpiTimeAlarmCapabilitiesValid(UInt32(value))
    else { return .failure(.malformedTimeAlarm) }
    return .success(UInt32(value))
  case .success: return .failure(.malformedTimeAlarm)
  }
}

private func acpiTimeAlarmInvoke<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  name: [UInt8], arguments: [AcpiValue]
) -> Result<AcpiValue, AcpiTimeAlarmFailure> {
  let method: AcpiNodeID
  switch acpiTimeAlarmMethod(
    &acpi, device: node, name: name, arguments: arguments.count)
  {
  case .success(let found): method = found
  case .failure(let failure): return .failure(failure)
  }
  switch acpi.evaluate(method, arguments) {
  case .failure: return .failure(.evaluation)
  case .success(let value): return .success(value)
  }
}

private func acpiTimeAlarmInvokeDword<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  name: [UInt8], timer: AcpiTimeAlarmTimer, value: UInt32? = nil
) -> Result<UInt32, AcpiTimeAlarmFailure> {
  var arguments: [AcpiValue] = [.integer(UInt64(timer.rawValue))]
  if let value { arguments.append(.integer(UInt64(value))) }
  switch acpiTimeAlarmInvoke(&acpi, device: node, name: name, arguments: arguments) {
  case .failure(let failure): return .failure(failure)
  case .success(.integer(let word)):
    guard word <= UInt64(UInt32.max) else { return .failure(.malformedTimeAlarm) }
    return .success(UInt32(word))
  case .success: return .failure(.malformedTimeAlarm)
  }
}

private func acpiTimeAlarmClockFieldsValid(
  year: UInt16, month: UInt8, day: UInt8, hour: UInt8, minute: UInt8,
  second: UInt8, milliseconds: UInt16, timeZoneMinutes: Int16, daylightBits: UInt8
) -> Bool {
  guard (1_900...9_999).contains(year), (1...12).contains(month),
    (1...31).contains(day), hour <= 23, minute <= 59, second <= 59,
    (1...1_000).contains(milliseconds), daylightBits & ~UInt8(0x3) == 0
  else { return false }
  return timeZoneMinutes == 2_047 || (-1_440...1_440).contains(timeZoneMinutes)
}

private func acpiTimeAlarmWord(_ bytes: [UInt8], at offset: Int) -> UInt16 {
  UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
}

/// Decode the exact sixteen-byte real-time buffer shape shared by `_GRT`
/// and `_SRT`. `validByte` is nil for the `_SRT` input, where the byte is a
/// reserved pad that must be zero.
private func acpiDecodeTimeAlarmBuffer(
  _ bytes: [UInt8], validByte: Bool
) -> (time: AcpiTimeAlarmTime?, setting: AcpiTimeAlarmTimeSetting?)? {
  guard bytes.count == 16 else { return nil }
  let year = acpiTimeAlarmWord(bytes, at: 0)
  let month = bytes[2]
  let day = bytes[3]
  let hour = bytes[4]
  let minute = bytes[5]
  let second = bytes[6]
  let validOrPad = bytes[7]
  let milliseconds = acpiTimeAlarmWord(bytes, at: 8)
  let zoneWord = acpiTimeAlarmWord(bytes, at: 10)
  let zone = Int16(bitPattern: zoneWord)
  let daylight = bytes[12]
  guard bytes[13] == 0, bytes[14] == 0, bytes[15] == 0,
    acpiTimeAlarmClockFieldsValid(
      year: year, month: month, day: day, hour: hour, minute: minute,
      second: second, milliseconds: milliseconds, timeZoneMinutes: zone,
      daylightBits: daylight)
  else { return nil }

  if validByte {
    guard validOrPad <= 1 else { return nil }
    return (
      AcpiTimeAlarmTime(
        year: year, month: month, day: day, hour: hour, minute: minute,
        second: second, valid: validOrPad != 0, milliseconds: milliseconds,
        timeZoneMinutes: zone, daylightBits: daylight), nil
    )
  }
  guard validOrPad == 0 else { return nil }
  return (
    nil,
    AcpiTimeAlarmTimeSetting(
      year: year, month: month, day: day, hour: hour, minute: minute,
      second: second, milliseconds: milliseconds, timeZoneMinutes: zone,
      daylightBits: daylight))
}

private func acpiEncodeTimeAlarmSetting(_ time: AcpiTimeAlarmTimeSetting) -> [UInt8]? {
  guard acpiTimeAlarmClockFieldsValid(
    year: time.year, month: time.month, day: time.day, hour: time.hour,
    minute: time.minute, second: time.second, milliseconds: time.milliseconds,
    timeZoneMinutes: time.timeZoneMinutes, daylightBits: time.daylightBits)
  else { return nil }
  let zone = UInt16(bitPattern: time.timeZoneMinutes)
  return [
    UInt8(truncatingIfNeeded: time.year), UInt8(truncatingIfNeeded: time.year >> 8),
    time.month, time.day, time.hour, time.minute, time.second, 0,
    UInt8(truncatingIfNeeded: time.milliseconds),
    UInt8(truncatingIfNeeded: time.milliseconds >> 8),
    UInt8(truncatingIfNeeded: zone), UInt8(truncatingIfNeeded: zone >> 8),
    time.daylightBits, 0, 0, 0,
  ]
}

/// Evaluate `_GRT` and decode its exact sixteen-byte real-time buffer.
public func acpiTimeAlarmRealTime<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<AcpiTimeAlarmTime, AcpiTimeAlarmFailure> {
  switch acpiTimeAlarmInvoke(&acpi, device: node, name: acpiName("_GRT"), arguments: []) {
  case .failure(let failure): return .failure(failure)
  case .success(.buffer(let buffer)):
    guard let decoded = acpiDecodeTimeAlarmBuffer(buffer.bytes, validByte: true),
      let time = decoded.time
    else { return .failure(.malformedTimeAlarm) }
    return .success(time)
  case .success: return .failure(.malformedTimeAlarm)
  }
}

/// Invoke `_SRT` with a validated sixteen-byte real-time setting. An input
/// outside ACPI's field ranges is refused before firmware runs. The exact
/// zero/all-ones result vocabulary is preserved; any other integer or type
/// is malformed firmware evidence.
public func acpiSetTimeAlarmRealTime<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  time: AcpiTimeAlarmTimeSetting
) -> Result<AcpiTimeAlarmRealTimeOperationResult, AcpiTimeAlarmFailure> {
  guard let bytes = acpiEncodeTimeAlarmSetting(time) else { return .failure(.invalidInput) }
  switch acpiTimeAlarmInvoke(
    &acpi, device: node, name: acpiName("_SRT"), arguments: [.buffer(AcpiBytes(bytes))])
  {
  case .failure(let failure): return .failure(failure)
  case .success(.integer(let word)):
    guard word <= UInt64(UInt32.max),
      let result = AcpiTimeAlarmRealTimeOperationResult(rawValue: UInt32(word))
    else { return .failure(.malformedTimeAlarm) }
    return .success(result)
  case .success: return .failure(.malformedTimeAlarm)
  }
}

/// Read `_GWS` for one timer. Reserved bits are malformed rather than
/// masked away.
public func acpiTimeAlarmWakeStatus<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  timer: AcpiTimeAlarmTimer
) -> Result<AcpiTimeAlarmWakeStatus, AcpiTimeAlarmFailure> {
  switch acpiTimeAlarmInvokeDword(&acpi, device: node, name: acpiName("_GWS"), timer: timer) {
  case .failure(let failure): return .failure(failure)
  case .success(let word):
    guard word & ~UInt32(0x3) == 0 else { return .failure(.malformedTimeAlarm) }
    return .success(AcpiTimeAlarmWakeStatus(expired: word & 1 != 0, causedWake: word & 2 != 0))
  }
}

/// Invoke `_CWS` for one timer and preserve its exact zero/one result
/// vocabulary.
public func acpiClearTimeAlarmWakeStatus<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  timer: AcpiTimeAlarmTimer
) -> Result<AcpiTimeAlarmTimerOperationResult, AcpiTimeAlarmFailure> {
  switch acpiTimeAlarmInvokeDword(&acpi, device: node, name: acpiName("_CWS"), timer: timer) {
  case .failure(let failure): return .failure(failure)
  case .success(let word):
    guard let result = AcpiTimeAlarmTimerOperationResult(rawValue: word) else {
      return .failure(.malformedTimeAlarm)
    }
    return .success(result)
  }
}

/// Invoke `_STP` for one timer and preserve its exact zero/one result.
/// Every UInt32 is valid input because zero,
/// one through `0xfffffffe` and all-ones are all defined policy values.
public func acpiSetTimeAlarmExpiredTimerPolicy<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  timer: AcpiTimeAlarmTimer, policySeconds: UInt32
) -> Result<AcpiTimeAlarmTimerOperationResult, AcpiTimeAlarmFailure> {
  switch acpiTimeAlarmInvokeDword(
    &acpi, device: node, name: acpiName("_STP"), timer: timer, value: policySeconds)
  {
  case .failure(let failure): return .failure(failure)
  case .success(let word):
    guard let result = AcpiTimeAlarmTimerOperationResult(rawValue: word) else {
      return .failure(.malformedTimeAlarm)
    }
    return .success(result)
  }
}

/// Invoke `_STV` for one timer and preserve its exact zero/one result. The
/// value is exact seconds remaining until
/// expiration; all-ones is ACPI's disabled marker and is valid input.
public func acpiSetTimeAlarmTimerValue<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  timer: AcpiTimeAlarmTimer, seconds: UInt32
) -> Result<AcpiTimeAlarmTimerOperationResult, AcpiTimeAlarmFailure> {
  switch acpiTimeAlarmInvokeDword(
    &acpi, device: node, name: acpiName("_STV"), timer: timer, value: seconds)
  {
  case .failure(let failure): return .failure(failure)
  case .success(let word):
    guard let result = AcpiTimeAlarmTimerOperationResult(rawValue: word) else {
      return .failure(.malformedTimeAlarm)
    }
    return .success(result)
  }
}

/// Read `_TIP` for one timer. The exact policy DWORD is preserved: zero is
/// immediate wake after the matching power source appears, one through
/// `0xfffffffe` is a delay in seconds and all-ones is never wake.
public func acpiTimeAlarmExpiredTimerPolicy<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  timer: AcpiTimeAlarmTimer
) -> Result<UInt32, AcpiTimeAlarmFailure> {
  acpiTimeAlarmInvokeDword(&acpi, device: node, name: acpiName("_TIP"), timer: timer)
}

/// Read `_TIV` for one timer. The exact remaining-seconds DWORD is
/// preserved, including all-ones as ACPI's disabled marker.
public func acpiTimeAlarmTimerValue<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  timer: AcpiTimeAlarmTimer
) -> Result<UInt32, AcpiTimeAlarmFailure> {
  acpiTimeAlarmInvokeDword(&acpi, device: node, name: acpiName("_TIV"), timer: timer)
}
