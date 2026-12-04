import TarwinBoot

// The update path's two TPM measurements (Tarwin §6.4.3): PCR 11 with a
// system snapshot's root before it is mounted (§29.2 live activation) and
// PCR 12 with a boot set's hash before a soft reboot (§29.3 step 2). Both go
// through TarwinBoot's measured-root operation, which replays the event log,
// checks the live PCR before and after the extension and publishes the event
// only when the TPM holds the replayed value.

/// The kernel's measurement state after boot: the TPM, the event log carried
/// in the boot information block and the trusted initial values of PCR 11
/// and PCR 12 for that log. The caller serializes access and keeps `log`
/// exclusive and disjoint from every measured buffer.
@available(macOS 26, *)
public struct UpdateMeasurements<P: TpmPort> {
  public var port: P
  /// Stopped after any extension whose outcome is unknown; nothing more is
  /// measured until the next firmware boot (decisions UP-008, UP-011).
  public private(set) var state: MeasurementLog
  let log: UnsafeMutableRawBufferPointer
  let initialSystemPCR: InlineArray<32, UInt8>
  let initialSoftRebootPCR: InlineArray<32, UInt8>

  /// `log` holds `used` bytes of events and room for more.
  public init(
    port: consuming P, log: UnsafeMutableRawBufferPointer, used: UInt64,
    initialSystemPCR: InlineArray<32, UInt8>, initialSoftRebootPCR: InlineArray<32, UInt8>
  ) {
    self.port = port
    self.log = log
    state = MeasurementLog(used: used, stopped: used > UInt64(log.count))
    self.initialSystemPCR = initialSystemPCR
    self.initialSoftRebootPCR = initialSoftRebootPCR
  }

  /// Bytes of `log` that hold events.
  public var logUsed: UInt64 { state.used }
  /// Whether an extension may have happened without its event.
  public var stopped: Bool { state.stopped }

  /// Extend PCR 11 with `observed`, the root the snapshot to be mounted was
  /// found to have, only when it is `expected`, the root the installed train
  /// signed. This is the measure step of TRFS's system mount, which
  /// `LiveActivationPlatform.mountMeasured` performs.
  public mutating func measureSystemRoot(expected: Digest256, observed: Digest256) -> Bool {
    unsafe measureSystemSnapshotRoot(  // Invariant: the caller serialized this measurement state, and the log stays valid, exclusive and disjoint from the TPM buffers for the call.
      expected: expected.inline, observed: observed.inline, initialPCR: initialSystemPCR,
      port: &port, state: &state, log: log, label: "Tarwin system snapshot")
  }

  /// Extend PCR 12 with the hash of the boot set held in reserved memory.
  /// `digest` is the hash the caller verified against the signed manifest;
  /// the event is published only for those bytes. Satisfies
  /// `SoftRebootPlatform.extendPCR12`.
  public mutating func extendPCR12(bootSet: UnsafeRawBufferPointer, digest: Digest256) -> Bool {
    let before = state.used
    guard
      unsafe measureSoftRebootBootSet(  // Invariant: the boot set is the pinned, authenticated copy in reserved memory, disjoint from the exclusive valid log for the call.
        archive: bootSet, initialPCR: initialSoftRebootPCR, port: &port, state: &state,
        log: log, label: "Tarwin soft reboot boot set")
    else { return false }
    // The event names the bytes that were measured; they must be the bytes
    // that were verified.
    let events = UnsafeRawBufferPointer(log)
    guard let format = EventLogFormat(events), let event = format.event(events, at: Int(before)),
      Digest256(events, at: event.sha256) == digest
    else {
      state = MeasurementLog(used: state.used, stopped: true)
      return false
    }
    return true
  }
}

extension Digest256 {
  /// The digest's 32 bytes in order.
  @available(macOS 26, *)
  var inline: InlineArray<32, UInt8> {
    var bytes = InlineArray<32, UInt8>(repeating: 0)
    let words = (w0, w1, w2, w3)
    for i in 0..<8 {
      bytes[i] = UInt8(truncatingIfNeeded: words.0 >> UInt64(i * 8))
      bytes[8 + i] = UInt8(truncatingIfNeeded: words.1 >> UInt64(i * 8))
      bytes[16 + i] = UInt8(truncatingIfNeeded: words.2 >> UInt64(i * 8))
      bytes[24 + i] = UInt8(truncatingIfNeeded: words.3 >> UInt64(i * 8))
    }
    return bytes
  }
}
