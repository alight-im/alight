import TarwinSyscallExact

/// Exact wire edges of the power service's train-private calls. These
/// validators cover only the scalar, span and fixed-record facts carried by
/// the call. Power-resource identity and rights, cursor freshness, object
/// existence, device ownership, CPU/cluster existence, transition state and
/// registry capacity remain production-kernel evidence.

public enum PowerPagedListingWireKind: Equatable, Sendable {
  case wakeLocks
  case wakeSources
  case energyAccounts

  /// The version-1 record sizes independently spelled out by the wire
  /// contract: 112 bytes for a wake lock, 48 for a wake-source listing and
  /// 72 for an energy account.
  public var recordBytes: UInt64 {
    switch self {
    case .wakeLocks: 112
    case .wakeSources: 48
    case .energyAccounts: 72
    }
  }
}

public enum PowerPagedListingWireIssue: Equatable, Sendable {
  case invalidVersion(UInt64)
  case invalidOutputSpan(UserSpanRefusal)
}

public enum PowerPagedListingWireAssessment: Equatable, Sendable {
  /// The caller offered at least one whole record and the whole declared
  /// output span is inside user memory. Extra capacity is caller slack.
  case valid(recordBytes: UInt64, byteCount: UInt64)
  /// A short output offer is the ABI's BufferTooSmall outcome. It is not
  /// malformed input, and a zero-length offer performs no output access.
  case bufferTooSmall(required: UInt64)
  case refused(PowerPagedListingWireIssue)
}

/// The common edge of Power.wakeLocks, Power.wakeSources and
/// Power.energyAccounts. Version 1 is the only record format; the cursor is
/// deliberately unexamined because stale-cursor evidence requires registry
/// state. The production boundary validates the whole declared output span
/// before capacity is interpreted, so a nonzero short span at a bad address
/// remains malformed input while a valid short span is BufferTooSmall.
public func assessPowerPagedListingWire(
  _ kind: PowerPagedListingWireKind, version: UInt64,
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>
) -> PowerPagedListingWireAssessment {
  guard version == 1 else { return .refused(.invalidVersion(version)) }
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid:
    break
  case .zeroLengthNoAccess:
    return .bufferTooSmall(required: kind.recordBytes)
  case .refused(let refusal):
    return .refused(.invalidOutputSpan(refusal))
  }
  guard byteCount >= kind.recordBytes else {
    return .bufferTooSmall(required: kind.recordBytes)
  }
  return .valid(recordBytes: kind.recordBytes, byteCount: byteCount)
}

public enum PowerSimpleWireAssessment: Equatable, Sendable {
  case valid
  case refusedZeroIdentifier
}

/// Power.revokeWakeLock names a nonzero lock identifier. Whether that lock
/// still holds power is NotFound evidence owned by the power space.
public func assessPowerRevokeWakeLockWire(_ lock: UInt64) -> PowerSimpleWireAssessment {
  lock == 0 ? .refusedZeroIdentifier : .valid
}

public enum PowerTemperatureField: Equatable, Sendable {
  case fair
  case serious
  case critical
  case sample
}

public enum PowerThermalWireIssue: Equatable, Sendable {
  case unknownRole(UInt64)
  case temperatureNotInt32(PowerTemperatureField)
  case thresholdsNotStrictlyRising
  case zeroStaleAfter
  case maximumStaleAfter
  case zeroZone
}

public enum PowerThermalWireAssessment: Equatable, Sendable {
  case validRole(UInt32)
  case validSample(millidegrees: Int32)
  case valid
  case refused(PowerThermalWireIssue)
}

private func int32WireValue(_ word: UInt64) -> Int32? {
  let value = Int64(bitPattern: word)
  guard value >= Int64(Int32.min), value <= Int64(Int32.max) else { return nil }
  return Int32(value)
}

/// Power.registerThermalZone carries role 0 (platform) or 1 (skin), three
/// signed 32-bit millidegree thresholds in strictly rising order, and a
/// nonzero finite freshness window. A window of all ones belongs to firmware
/// event channels rather than a polled sensor zone.
public func assessPowerRegisterThermalZoneWire(
  roleWord: UInt64, fairWord: UInt64, seriousWord: UInt64, criticalWord: UInt64,
  staleAfter: UInt64
) -> PowerThermalWireAssessment {
  guard let role = UInt32(exactly: roleWord), role <= 1 else {
    return .refused(.unknownRole(roleWord))
  }
  guard let fair = int32WireValue(fairWord) else {
    return .refused(.temperatureNotInt32(.fair))
  }
  guard let serious = int32WireValue(seriousWord) else {
    return .refused(.temperatureNotInt32(.serious))
  }
  guard let critical = int32WireValue(criticalWord) else {
    return .refused(.temperatureNotInt32(.critical))
  }
  guard fair < serious, serious < critical else {
    return .refused(.thresholdsNotStrictlyRising)
  }
  guard staleAfter != 0 else { return .refused(.zeroStaleAfter) }
  guard staleAfter != UInt64.max else { return .refused(.maximumStaleAfter) }
  return .validRole(role)
}

/// Power.recordThermalSample names a nonzero zone and a signed 32-bit
/// millidegree temperature. Ownership of the zone is object evidence.
public func assessPowerRecordThermalSampleWire(
  zone: UInt64, millidegreesWord: UInt64
) -> PowerThermalWireAssessment {
  guard zone != 0 else { return .refused(.zeroZone) }
  guard let value = int32WireValue(millidegreesWord) else {
    return .refused(.temperatureNotInt32(.sample))
  }
  return .validSample(millidegrees: value)
}

/// Power.removeThermalZone names a nonzero zone. Whether the calling process
/// owns it is thermal-space evidence.
public func assessPowerRemoveThermalZoneWire(_ zone: UInt64) -> PowerThermalWireAssessment {
  zone == 0 ? .refused(.zeroZone) : .valid
}

public enum PowerPollingWireIssue: Equatable, Sendable {
  case zeroProcess
  case cpuNotUInt32(UInt64)
}

public enum PowerPollingWireAssessment: Equatable, Sendable {
  case valid(cpu: UInt32)
  case refused(PowerPollingWireIssue)
}

/// Power.allowPolling names a nonzero process koid and a width-exact UInt32
/// CPU number. Whether the process is a live system service and whether the
/// CPU exists or is already granted are policy evidence.
public func assessPowerAllowPollingWire(
  process: UInt64, cpuWord: UInt64
) -> PowerPollingWireAssessment {
  guard process != 0 else { return .refused(.zeroProcess) }
  guard let cpu = UInt32(exactly: cpuWord) else { return .refused(.cpuNotUInt32(cpuWord)) }
  return .valid(cpu: cpu)
}

/// Power.withdrawPolling names a nonzero process koid. Holding no grant is
/// NotFound evidence rather than malformed input.
public func assessPowerWithdrawPollingWire(_ process: UInt64) -> PowerSimpleWireAssessment {
  process == 0 ? .refusedZeroIdentifier : .valid
}

public enum PowerFrequencyWireAssessment: Equatable, Sendable {
  case valid(cluster: UInt32, hertz: UInt64)
  case clusterNotUInt32(UInt64)
}

/// Power.setFrequencyCeiling carries a width-exact UInt32 cluster number.
/// Any UInt64 hertz value is representable wire input: zero clears the
/// ceiling, while unknown clusters and control-point rounding are machine
/// evidence.
public func assessPowerSetFrequencyCeilingWire(
  clusterWord: UInt64, hertz: UInt64
) -> PowerFrequencyWireAssessment {
  guard let cluster = UInt32(exactly: clusterWord) else { return .clusterNotUInt32(clusterWord) }
  return .valid(cluster: cluster, hertz: hertz)
}

public enum PowerWakeSourceWireKind: Equatable, Sendable {
  case interrupt
  case timer
  case networkPattern
}

public enum PowerWakePatternWireIssue: Equatable, Sendable {
  case missingPatternAddress
  case unexpectedPatternAddress
  case invalidPatternSpan(UserSpanRefusal)
  case copyFailed
  case invalidPatternVersion(UInt64)
  case nonzeroReservedWord(UInt64)
  case offsetNotRepresentable(UInt64)
  case invalidByteCount(UInt64)
  case maskHasNoSignificantByte
}

public enum PowerWakeSourceWireIssue: Equatable, Sendable {
  case zeroOwner
  case unknownKind(UInt64)
  case missingDevice
  case pattern(PowerWakePatternWireIssue)
}

public enum PowerWakeSourceWireAssessment: Equatable, Sendable {
  case valid(kind: PowerWakeSourceWireKind)
  case refused(PowerWakeSourceWireIssue)
}

// Invariant: The caller uses offsets 0, 8, 16 or 24 only after proving the
// fixed record is 288 bytes long, so the eight-byte read is inside the buffer.
private func littleEndianWireWord(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    value |= UInt64(unsafe bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

/// Validate the fixed 288-byte version-1 network wake-pattern record after
/// it has been copied into immutable kernel scratch. The significant extent
/// is 1...128 bytes, the reserved word must be zero, and at least one mask
/// byte in the significant extent must be nonzero. Bytes after that extent
/// are fixed-record slack and carry no meaning.
// Invariant: `copied` is the caller's immutable snapshot of the fixed wire
// record; every index is guarded by its exact 288-byte count and the validated
// significant count before use.
public func assessPowerWakePatternRecord(
  _ copied: UnsafeRawBufferPointer?
) -> PowerWakePatternWireIssue? {
  guard let copied = unsafe copied, copied.count == 288 else { return .copyFailed }
  let version = unsafe littleEndianWireWord(copied, 0)
  guard version == 1 else { return .invalidPatternVersion(version) }
  let reserved = unsafe littleEndianWireWord(copied, 24)
  guard reserved == 0 else { return .nonzeroReservedWord(reserved) }
  let offset = unsafe littleEndianWireWord(copied, 8)
  guard offset <= UInt64(Int.max) else { return .offsetNotRepresentable(offset) }
  let count = unsafe littleEndianWireWord(copied, 16)
  guard count >= 1, count <= 128 else { return .invalidByteCount(count) }
  var significant = false
  for index in 0..<Int(count) where unsafe copied[160 + index] != 0 {
    significant = true
  }
  guard significant else { return .maskHasNoSignificantByte }
  return nil
}

/// Power.registerWakeSource carries a nonzero owner koid, kind 0 interrupt,
/// 1 timer or 2 network pattern, a nonzero device for the device-backed
/// interrupt/network forms, and a fixed pattern span exactly when the kind
/// is network pattern. Timer sources have no device operand. DeviceKit
/// ownership and process admissibility remain machine evidence.
// Invariant: `copiedPattern` is the immutable kernel snapshot of the fixed
// record at `patternAddress`, or nil when that copy failed; it is never used
// as live user memory.
public func assessPowerRegisterWakeSourceWire(
  owner: UInt64, device: UInt64, kindWord: UInt64, patternAddress: UInt64,
  copiedPattern: UnsafeRawBufferPointer?, userRange: Range<UInt64>
) -> PowerWakeSourceWireAssessment {
  guard owner != 0 else { return .refused(.zeroOwner) }
  let kind: PowerWakeSourceWireKind
  switch kindWord {
  case 0: kind = .interrupt
  case 1: kind = .timer
  case 2: kind = .networkPattern
  default: return .refused(.unknownKind(kindWord))
  }
  if kind != .timer {
    guard device != 0 else { return .refused(.missingDevice) }
  }
  if kind == .networkPattern {
    guard patternAddress != 0 else { return .refused(.pattern(.missingPatternAddress)) }
    switch assessUserByteSpan(address: patternAddress, byteCount: 288, userRange: userRange) {
    case .valid:
      break
    case .zeroLengthNoAccess:
      return .refused(.pattern(.invalidPatternSpan(.emptyUserRange)))
    case .refused(let refusal):
      return .refused(.pattern(.invalidPatternSpan(refusal)))
    }
    if let issue = unsafe assessPowerWakePatternRecord(copiedPattern) {
      return .refused(.pattern(issue))
    }
  } else {
    guard patternAddress == 0 else { return .refused(.pattern(.unexpectedPatternAddress)) }
  }
  return .valid(kind: kind)
}

public enum PowerWakeControlWireIssue: Equatable, Sendable {
  case zeroOwner
  case zeroSource
  case booleanNotZeroOrOne(UInt64)
  case invalidOutputSpan(UserSpanRefusal)
}

public enum PowerWakeControlWireAssessment: Equatable, Sendable {
  case validBoolean(enabled: Bool)
  case valid
  case refused(PowerWakeControlWireIssue)
}

/// Power.unregisterWakeSource names nonzero owner and source identifiers.
public func assessPowerUnregisterWakeSourceWire(
  owner: UInt64, source: UInt64
) -> PowerWakeControlWireAssessment {
  guard owner != 0 else { return .refused(.zeroOwner) }
  guard source != 0 else { return .refused(.zeroSource) }
  return .valid
}

/// Power.setWakeSourceEnabled adds a boolean wire word to the same exact
/// owner/source identifiers. Only zero and one are boolean spellings.
public func assessPowerSetWakeSourceEnabledWire(
  owner: UInt64, source: UInt64, enabledWord: UInt64
) -> PowerWakeControlWireAssessment {
  guard owner != 0 else { return .refused(.zeroOwner) }
  guard source != 0 else { return .refused(.zeroSource) }
  guard enabledWord <= 1 else { return .refused(.booleanNotZeroOrOne(enabledWord)) }
  return .validBoolean(enabled: enabledWord != 0)
}

/// Power.selectWakeSource names a nonzero source and a boolean selection.
/// Source existence, arming state and policy authority remain implementation
/// evidence.
public func assessPowerSelectWakeSourceWire(
  source: UInt64, selectedWord: UInt64
) -> PowerWakeControlWireAssessment {
  guard source != 0 else { return .refused(.zeroSource) }
  guard selectedWord <= 1 else { return .refused(.booleanNotZeroOrOne(selectedWord)) }
  return .validBoolean(enabled: selectedWord != 0)
}

/// Power.readWakeSourcePattern exports the fixed 288-byte record to a whole
/// user span. A source with no network pattern is WrongType evidence rather
/// than malformed wire input.
public func assessPowerReadWakeSourcePatternWire(
  source: UInt64, address: UInt64, userRange: Range<UInt64>
) -> PowerWakeControlWireAssessment {
  guard source != 0 else { return .refused(.zeroSource) }
  switch assessUserByteSpan(address: address, byteCount: 288, userRange: userRange) {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    return .refused(.invalidOutputSpan(.emptyUserRange))
  case .refused(let refusal):
    return .refused(.invalidOutputSpan(refusal))
  }
}

public enum PowerTransitionWireAssessment: Equatable, Sendable {
  case valid(selector: UInt64)
  case unknownSelector(UInt64)
}

/// Power.shutdown's kind is the closed vocabulary power-off (0) or restart
/// (1). Transition exclusion and device/platform outcomes are owner evidence.
public func assessPowerShutdownWire(_ kindWord: UInt64) -> PowerTransitionWireAssessment {
  kindWord <= 1 ? .valid(selector: kindWord) : .unknownSelector(kindWord)
}

/// Power.sleep's mode is the closed vocabulary suspend-to-idle (0) or
/// connected standby (1). Whether connected standby is supported is machine
/// evidence, not a malformed-wire refusal.
public func assessPowerSleepWire(_ modeWord: UInt64) -> PowerTransitionWireAssessment {
  modeWord <= 1 ? .valid(selector: modeWord) : .unknownSelector(modeWord)
}

public enum PowerPublishInfoWireIssue: Equatable, Sendable {
  case invalidPercent(UInt32)
  case invalidPowerState(UInt32)
  case invalidExternalSupply(UInt32)
  case invalidLowPower(UInt32)
  case invalidGPUThrottle(UInt32)
}

public enum PowerPublishInfoWireAssessment: Equatable, Sendable {
  case valid(
    percent: UInt32, state: UInt32, external: UInt32, lowPower: Bool,
    timeToEmpty: UInt64, timeToFull: UInt64, drawMilliwatts: UInt32, gpuThrottle: UInt32)
  case refused(PowerPublishInfoWireIssue)
}

/// Power.publishInfo packs percent low and power state high in the first
/// packed word, external supply low and low-power high in the second, and
/// draw milliwatts low with GPU throttle high in the last. The unknown
/// percentage is UInt32.max; other percentages are at most 100, state and
/// external supply are at most 4, low-power is boolean, and GPU throttle is
/// a percentage at most 100. Time and draw values use their whole UInt64 or
/// UInt32 wire ranges.
public func assessPowerPublishInfoWire(
  packedPercentState: UInt64, packedExternalLowPower: UInt64,
  timeToEmpty: UInt64, timeToFull: UInt64, packedDrawGPU: UInt64
) -> PowerPublishInfoWireAssessment {
  let percent = UInt32(truncatingIfNeeded: packedPercentState)
  let state = UInt32(truncatingIfNeeded: packedPercentState >> 32)
  let external = UInt32(truncatingIfNeeded: packedExternalLowPower)
  let lowPower = UInt32(truncatingIfNeeded: packedExternalLowPower >> 32)
  let drawMilliwatts = UInt32(truncatingIfNeeded: packedDrawGPU)
  let gpuThrottle = UInt32(truncatingIfNeeded: packedDrawGPU >> 32)
  guard percent <= 100 || percent == UInt32.max else {
    return .refused(.invalidPercent(percent))
  }
  guard state <= 4 else { return .refused(.invalidPowerState(state)) }
  guard external <= 4 else { return .refused(.invalidExternalSupply(external)) }
  guard lowPower <= 1 else { return .refused(.invalidLowPower(lowPower)) }
  guard gpuThrottle <= 100 else { return .refused(.invalidGPUThrottle(gpuThrottle)) }
  return .valid(
    percent: percent, state: state, external: external, lowPower: lowPower != 0,
    timeToEmpty: timeToEmpty, timeToFull: timeToFull,
    drawMilliwatts: drawMilliwatts, gpuThrottle: gpuThrottle)
}
