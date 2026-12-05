import KCore

/// The exact reason one x64 INIT-SIPI-SIPI start cannot be issued.
/// Validation is total before the first interrupt-command write. The write
/// itself has no failure return in x2APIC mode: the local APIC accepts the
/// architectural command atomically, and the processor-online wait remains
/// the evidence that the start was not delivered.
public enum X64InitSipiSipiStartFailure: Error, Equatable {
  /// x64 startup inventory uses the target processor's x2APIC identifier as
  /// its hardware identity. The all-ones identifier is the broadcast
  /// shorthand and wider values cannot be encoded in the command.
  case targetHardwareIDNotAPICID(hardwareID: UInt64)
  /// The copied real-mode transition page is absent, unaligned or outside
  /// the architectural below-1-MiB SIPI window.
  case malformedTrampolinePage(address: UInt64)
}

/// The architectural x2APIC commands of one INIT-SIPI-SIPI start. The init
/// command is level-triggered and asserted; both startup commands use the
/// same startup vector and differ only in their positions in the issue
/// sequence, so the object carries one command encoding.
public struct X64InitSipiSipiCommands: Equatable, Sendable {
  /// Encoded x2APIC interrupt-command value for the level-triggered,
  /// asserted INIT delivery to the target processor.
  public let initCommand: UInt64
  /// Encoded x2APIC interrupt-command value for one SIPI delivery; both
  /// startup writes use this same encoding.
  public let startupCommand: UInt64
  /// The real-mode startup vector: the trampoline page's frame number,
  /// which the SIPI writes deliver.
  public let startupVector: UInt8

  fileprivate init(initCommand: UInt64, startupCommand: UInt64, startupVector: UInt8) {
    self.initCommand = initCommand
    self.startupCommand = startupCommand
    self.startupVector = startupVector
  }
}

/// The x64 INIT-SIPI-SIPI doorbell transaction. This type owns the exact
/// architectural sequence and timing shape — INIT, ten milliseconds, SIPI,
/// two hundred microseconds, SIPI — while architecture code supplies the
/// x2APIC write and monotonic wait primitives. The copied trampoline and its
/// boot fields must already have been published; the release fence here is
/// what makes those fields visible before the first doorbell write.
public enum X64InitSipiSipiTransaction {
  /// The MP-specification settle time after INIT before the first SIPI.
  public static let initWaitNanoseconds: UInt64 = 10_000_000
  /// The MP-specification separation between the two SIPI writes.
  public static let startupWaitNanoseconds: UInt64 = 200_000

  private static let initDeliveryMode: UInt64 = 5
  private static let startupDeliveryMode: UInt64 = 6
  private static let levelAssertedBit: UInt64 = 1 << 14
  private static let levelTriggeredBit: UInt64 = 1 << 15

  private static func command(
    vector: UInt8, deliveryMode: UInt64, levelInitAssert: Bool, destination: UInt32
  ) -> UInt64 {
    var low = UInt64(vector) | deliveryMode << 8
    if levelInitAssert { low |= levelAssertedBit | levelTriggeredBit }
    return low | UInt64(destination) << 32
  }

  /// Construct the exact architectural commands for one start without
  /// issuing them. This is evidence construction for callers that must place
  /// the commands in diagnostics before the doorbell; boot composition uses
  /// `start`, which cannot reorder them.
  @_semantics("tarwin.context.any")
  public static func commands(
    for request: CPUStartupRequest, trampolinePhysical: UInt64
  ) -> Result<X64InitSipiSipiCommands, X64InitSipiSipiStartFailure> {
    guard request.hardwareID < UInt64(UInt32.max) else {
      return .failure(.targetHardwareIDNotAPICID(hardwareID: request.hardwareID))
    }
    guard trampolinePhysical != 0, trampolinePhysical & 4095 == 0,
      trampolinePhysical < 1 << 20
    else { return .failure(.malformedTrampolinePage(address: trampolinePhysical)) }
    let vector = UInt8(trampolinePhysical >> 12)
    let destination = UInt32(truncatingIfNeeded: request.hardwareID)
    return .success(X64InitSipiSipiCommands(
      initCommand: command(
        vector: 0, deliveryMode: initDeliveryMode, levelInitAssert: true,
        destination: destination),
      startupCommand: command(
        vector: vector, deliveryMode: startupDeliveryMode, levelInitAssert: false,
        destination: destination),
      startupVector: vector))
  }

  /// Issue one complete INIT-SIPI-SIPI doorbell. `send` is the
  /// architecture's atomic x2APIC interrupt-command write and `wait` is its
  /// monotonic nanosecond delay. The sequence returns immediately after the
  /// second SIPI: whether the processor arrived is separate online evidence,
  /// never a guess made by adding a third doorbell.
  @_semantics("tarwin.context.any")
  public static func start(
    request: CPUStartupRequest,
    trampolinePhysical: UInt64,
    send: (UInt64) -> Void,
    wait: (UInt64) -> Void
  ) -> Result<X64InitSipiSipiCommands, X64InitSipiSipiStartFailure> {
    switch commands(for: request, trampolinePhysical: trampolinePhysical) {
    case .failure(let failure):
      return .failure(failure)
    case .success(let commands):
      kernelMemoryFenceRelease()
      send(commands.initCommand)
      wait(initWaitNanoseconds)
      send(commands.startupCommand)
      wait(startupWaitNanoseconds)
      send(commands.startupCommand)
      return .success(commands)
    }
  }
}
