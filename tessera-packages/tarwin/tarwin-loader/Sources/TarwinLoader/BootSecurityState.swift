// The security byte of the boot information block (Tarwin.md Appendix A.1,
// offset 177), read as the loader's trust evidence. `tarboot` writes the
// byte after verifying the boot set; the kernel treats it as boot-chain
// evidence, never as image content. Bits 5 to 7 are reserved and refuse the
// state: a kernel of one train must not guess what a later block meant.

/// The security facts one valid boot-information byte carries.
public struct LoaderBootSecurityState: Equatable, Sendable {
  /// Bit 0: firmware Secure Boot was enabled.
  public let secureBoot: Bool
  /// Bit 1: the boot set is a debug image.
  public let debugImage: Bool
  /// Bit 2: developer mode is on.
  public let developerMode: Bool
  /// Bit 3: a standard installation; clear is a certified installation.
  public let installationKind: LoaderInstallationKind
  /// Bit 4: this kernel was reached by a soft reboot.
  public let softReboot: Bool

  /// Decode one boot-information security byte. Nil when a reserved bit is
  /// set; `BootInfo` validation applies the same closed reading.
  public init?(byte: UInt8) {
    guard byte & 0xe0 == 0 else { return nil }
    secureBoot = byte & 1 != 0
    debugImage = byte & 2 != 0
    developerMode = byte & 4 != 0
    installationKind = byte & 8 != 0 ? .standard : .certified
    softReboot = byte & 16 != 0
  }
}
