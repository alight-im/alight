import KCore

/// Canonical TCG event identity of a system-snapshot root measurement. The
/// label is part of the measurement contract, so boot composition uses this
/// one spelling rather than accepting a parallel caller-selected identity.
public let tarwinSystemSnapshotMeasurementLabel: StaticString = "Tarwin system snapshot"

/// Canonical TCG event identity of a soft-reboot boot-set measurement. The
/// label is shared with the runtime measurement verifier and update path so
/// PCR 12 history has one spelling across firmware-independent reboots.
public let tarwinSoftRebootBootSetMeasurementLabel: StaticString = "Tarwin soft reboot boot set"

/// The measured input for a system mount or a soft reboot.
public enum RootMeasurement {
  case systemSnapshot
  case softReboot

  var pcr: UInt8 {
    switch self {
    case .systemSnapshot: return 11
    case .softReboot: return 12
    }
  }
}

private struct MeasurementBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private struct MeasurementBuffer: ByteBuffer {
  let bytes: UnsafeMutableRawBufferPointer
  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  @_semantics("tarwin.context.any")
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
}

/// Measure a system snapshot only when its observed root matches the boot set.
///
/// The expected root comes from the authenticated boot set. The caller
/// independently verifies the observed root against the snapshot and keeps
/// that snapshot pinned and unchanged through mount. The remaining ownership
/// and failure rules are those of `measureRoot`.
@available(macOS 26, *)
@unsafe public func measureSystemSnapshotRoot<P: TpmPort>(
  expected: borrowing InlineArray<32, UInt8>, observed: borrowing InlineArray<32, UInt8>,
  initialPCR: borrowing InlineArray<32, UInt8>, port: inout P,
  state: inout MeasurementLog, log: UnsafeMutableRawBufferPointer, label: StaticString
) -> Bool {
  guard !state.stopped else { return false }
  var difference: UInt8 = 0
  for i in 0..<32 { difference |= expected[i] ^ observed[i] }
  guard difference == 0 else {
    state.stopped = true
    return false
  }
  return measureRoot(
    .systemSnapshot, digest: observed, initialPCR: initialPCR, port: &port,
    state: &state, log: log, label: label)
}

/// Measure the exact authorized, retained boot-set bytes before a soft reboot.
///
/// The caller authenticates and pins `archive` through the reboot, bounds its
/// size under platform policy, and holds it disjoint from the TPM and log.
/// The remaining ownership and failure rules are those of `measureRoot`.
@available(macOS 26, *)
@unsafe public func measureSoftRebootBootSet<P: TpmPort>(
  archive: UnsafeRawBufferPointer, initialPCR: borrowing InlineArray<32, UInt8>,
  port: inout P, state: inout MeasurementLog, log: UnsafeMutableRawBufferPointer,
  label: StaticString
) -> Bool {
  guard !state.stopped else { return false }
  guard validMeasurementInput(archive), disjointBootBuffers(archive, destination: log)
  else {
    state.stopped = true
    return false
  }
  let digest = firmwareSHA256(archive)
  return measureRoot(
    .softReboot, digest: digest, initialPCR: initialPCR, port: &port,
    state: &state, log: log, label: label)
}

/// Extend PCR 11 or 12 in a log whose digest format and complete prefix were
/// already validated by its owner, using the owner's tracked pre-extension
/// register value. This is the composition continuation's constant-history
/// operation; it returns the exact post-extension value only when the event
/// is published and the live register proves the extension. The terminal
/// failure rules are exactly those of `measureRoot`.
@available(macOS 26, *)
@unsafe func measureRootInValidatedSHA256Log<P: TpmPort>(
  _ measurement: RootMeasurement, digest: borrowing InlineArray<32, UInt8>,
  before: borrowing InlineArray<32, UInt8>, port: inout P,
  state: inout MeasurementLog, log: UnsafeMutableRawBufferPointer, label: StaticString
) -> InlineArray<32, UInt8>? {
  guard !state.stopped else { return nil }
  state.stopped = true
  guard state.used <= UInt64(log.count), port.byteCount() >= 65,
    matchesBootPCR(&port, index: measurement.pcr, expected: before)
  else { return nil }
  let after = extendSHA256PCR(previous: before, event: digest)
  var digestCopy = InlineArray<32, UInt8>(repeating: 0)
  for i in 0..<32 { digestCopy[i] = digest[i] }
  let completed = withUnsafeBytes(of: &digestCopy) { hash -> UInt64 in
    let hashSource = MeasurementBytes(bytes: hash)
    let event = MeasurementBytes(bytes: .init(start: label.utf8Start, count: label.utf8CodeUnitCount))
    var buffer = MeasurementBuffer(bytes: log)
    let end = stagePcrEvent(UInt32(measurement.pcr), digest: hashSource, event: event,
      log: &buffer, pos: state.used)
    guard end != 0 else { return 0 }
    let size = encodePcrExtend(UInt32(measurement.pcr), digest: hashSource, command: &port)
    guard size != 0 else { return 0 }
    let received = port.submit(size)
    guard validResponse(port, received: received),
      matchesBootPCR(&port, index: measurement.pcr, expected: after)
    else { return 0 }
    return end
  }
  guard completed != 0 else { return nil }
  state.used = completed
  state.stopped = false
  return after
}

/// Extend the SHA-256 bank's PCR 11 or 12 with an independently authenticated hash.
///
/// `initialPCR` is the trusted initial state for the complete log, including
/// final events. The caller protects that log and TPM path, serializes access,
/// authenticates the snapshot root or boot-set hash, and holds the log
/// exclusive and disjoint from the TPM buffer. This supports a single SHA-256
/// bank only; it does not authorize a mount or reboot.
///
/// The old log prefix and published end remain unchanged on failure. Failure
/// stops this log permanently because an attempted extension may have committed.
@available(macOS 26, *)
@unsafe public func measureRoot<P: TpmPort>(
  _ measurement: RootMeasurement, digest: borrowing InlineArray<32, UInt8>,
  initialPCR: borrowing InlineArray<32, UInt8>, port: inout P,
  state: inout MeasurementLog, log: UnsafeMutableRawBufferPointer, label: StaticString
) -> Bool {
  guard !state.stopped else { return false }
  guard state.used <= UInt64(log.count), port.byteCount() >= 65 else {
    state.stopped = true
    return false
  }
  let prefix = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(log)[..<Int(state.used)])
  guard let format = EventLogFormat(prefix), format.banks == 2,
    let before = replayMeasuredPCR(prefix, index: measurement.pcr, initial: initialPCR)
  else {
    state.stopped = true
    return false
  }
  return measureRootInValidatedSHA256Log(
    measurement, digest: digest, before: before, port: &port,
    state: &state, log: log, label: label) != nil
}
