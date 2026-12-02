extension Measurement256: Comparable {
  /// Measurements are opaque hashes. Lexicographic word order is not a
  /// semantic ordering; it is the canonical index order that lets the verifier
  /// look up one measurement without scanning the train's whole known set.
  public static func < (left: Measurement256, right: Measurement256) -> Bool {
    if left.w0 != right.w0 { return left.w0 < right.w0 }
    if left.w1 != right.w1 { return left.w1 < right.w1 }
    if left.w2 != right.w2 { return left.w2 < right.w2 }
    return left.w3 < right.w3
  }
}

/// The exact measured-boot state attested for one running installation.
///
/// Tarwin §6.4 measures five independent parts of the boot chain: the boot
/// set, its configuration, the early-process chain, the system snapshot and a
/// soft-rebooted boot set. They are not interchangeable and cannot be
/// collapsed without losing which part of the boot chain a verifier trusts. A
/// TPM backend represents them as the exact final contents of PCRs 8 through
/// 12 in this order (extend-chain outputs where a PCR was extended); a DICE
/// backend carries the same five semantic measurements in this order. The
/// soft-reboot measurement is the never-extended zero value when no soft
/// reboot occurred.
public struct BootMeasurements: Equatable, Comparable, Sendable {
  public let bootSet: Measurement256
  public let bootConfiguration: Measurement256
  public let earlyProcesses: Measurement256
  public let systemSnapshot: Measurement256
  public let softRebootBootSet: Measurement256

  public init(
    bootSet: Measurement256, bootConfiguration: Measurement256,
    earlyProcesses: Measurement256, systemSnapshot: Measurement256,
    softRebootBootSet: Measurement256
  ) {
    self.bootSet = bootSet
    self.bootConfiguration = bootConfiguration
    self.earlyProcesses = earlyProcesses
    self.systemSnapshot = systemSnapshot
    self.softRebootBootSet = softRebootBootSet
  }

  public static func < (left: BootMeasurements, right: BootMeasurements) -> Bool {
    if left.bootSet != right.bootSet { return left.bootSet < right.bootSet }
    if left.bootConfiguration != right.bootConfiguration {
      return left.bootConfiguration < right.bootConfiguration
    }
    if left.earlyProcesses != right.earlyProcesses {
      return left.earlyProcesses < right.earlyProcesses
    }
    if left.systemSnapshot != right.systemSnapshot {
      return left.systemSnapshot < right.systemSnapshot
    }
    return left.softRebootBootSet < right.softRebootBootSet
  }
}
