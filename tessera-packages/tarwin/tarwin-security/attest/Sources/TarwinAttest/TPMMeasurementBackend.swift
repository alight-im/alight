import KCore
import TarwinBoot

// Kernel measured-boot backend composition (Tarwin.md section 6.4 rules 2
// and 3). TarwinAttestationState decides whether a software transition may be
// measured and what its before/after PCR values must be. These adapters are
// the TPM half of the backend closure it receives: they prove the live PCR is
// at the transition's `before` value, perform exactly one extend and protected
// event-log append, and prove the live PCR reached the transition's `after`
// value before the state is allowed to commit.

private struct PCRDigestByteSource: ByteSource {
  let digest: InlineArray<32, UInt8>

  func byteCount() -> UInt64 { 32 }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < 32)
    return digest[Int(offset)]
  }
}

private struct StaticEventByteSource: ByteSource {
  let event: StaticString

  func byteCount() -> UInt64 { UInt64(event.utf8CodeUnitCount) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(event.utf8CodeUnitCount))
    return event.utf8Start[Int(offset)]
  }
}

/// Commit one attestation-state transition through a TPM port and its
/// protected TCG event log.
///
/// The operation is fail-closed in the same way as the state machine that
/// consumes it. False means the caller cannot tell whether the TPM was
/// extended without the corresponding event or software transition, so the
/// attestation state must enter `measurementFailed` rather than retry. The
/// caller serializes access to the TPM, keeps the log protected until the
/// operation finishes, and supplies event storage with capacity for this
/// record. A transition whose `before` value is not already the live register
/// is refused before anything is extended or appended.
public func commitPCRTransitionToTPM<Port: TpmPort, LogStorage: ByteBuffer>(
  _ transition: PCRTransition,
  event: StaticString,
  port: inout Port,
  measurementLog: inout MeasurementLog,
  eventLog: inout LogStorage
) -> Bool {
  guard (8...12).contains(transition.pcr.rawValue),
    matchesBootPCR(
      &port, index: transition.pcr.rawValue, expected: transition.before)
  else { return false }

  guard extendAndRecord(
    &port,
    state: &measurementLog,
    log: &eventLog,
    pcr: UInt32(transition.pcr.rawValue),
    digest: PCRDigestByteSource(digest: transition.eventDigest),
    event: StaticEventByteSource(event: event))
  else { return false }

  // `extendAndRecord` proves only that the extend command was accepted. The
  // attestation transition is evidence for exactly one software transition,
  // so it is complete only when the live register independently reads back as
  // the replayed `after` value.
  return matchesBootPCR(&port, index: transition.pcr.rawValue, expected: transition.after)
}

/// Commit a PCR 10 early-process measurement. `event` is the process's event
/// payload (normally its boot-set member name); the image digest and PCR
/// chaining come only from the transition the attestation state prepared.
public func commitEarlyProcessTransitionToTPM<Port: TpmPort, LogStorage: ByteBuffer>(
  _ transition: PCRTransition,
  processEvent event: StaticString,
  port: inout Port,
  measurementLog: inout MeasurementLog,
  eventLog: inout LogStorage
) -> Bool {
  guard transition.pcr == .earlyProcesses else { return false }
  return commitPCRTransitionToTPM(
    transition, event: event, port: &port,
    measurementLog: &measurementLog, eventLog: &eventLog)
}

/// Commit the PCR 11 measurement of a system-image snapshot root. The event
/// label is fixed because measured-boot verification recognizes exactly this
/// statement for PCR 11.
public func commitSystemSnapshotTransitionToTPM<Port: TpmPort, LogStorage: ByteBuffer>(
  _ transition: PCRTransition,
  port: inout Port,
  measurementLog: inout MeasurementLog,
  eventLog: inout LogStorage
) -> Bool {
  guard transition.pcr == .systemSnapshot else { return false }
  return commitPCRTransitionToTPM(
    transition, event: "Tarwin system snapshot", port: &port,
    measurementLog: &measurementLog, eventLog: &eventLog)
}

/// Commit the PCR 12 measurement of the boot set selected for a soft reboot.
/// Success necessarily ends attestation readiness in the old kernel; the
/// state machine owns that transition while this backend owns the platform
/// evidence.
public func commitSoftRebootTransitionToTPM<Port: TpmPort, LogStorage: ByteBuffer>(
  _ transition: PCRTransition,
  port: inout Port,
  measurementLog: inout MeasurementLog,
  eventLog: inout LogStorage
) -> Bool {
  guard transition.pcr == .softRebootBootSet else { return false }
  return commitPCRTransitionToTPM(
    transition, event: "Tarwin soft reboot boot set", port: &port,
    measurementLog: &measurementLog, eventLog: &eventLog)
}
