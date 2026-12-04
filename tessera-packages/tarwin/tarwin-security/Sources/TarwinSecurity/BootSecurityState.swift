// The security byte of the boot information block (Tarwin.md Appendix A.1,
// offset 177), as the one boot-chain fact both the loader's image trust and
// the security service's attestation mode consume. `tarboot` writes the byte
// after verifying the boot set; its bits are evidence established by the boot
// chain, never image content. Bits 5 to 7 are reserved and refuse the state:
// a kernel of one train must not guess what a later block meant.

/// Whether the installation is Tessera's certified one or a standard one
/// whose owner enrolled a platform key (section 25.5).
public enum InstallationKind: Equatable, Sendable {
  case certified
  case standard
}

/// The security facts one valid boot-information byte carries.
public struct BootSecurityState: Equatable, Sendable {
  /// Bit 0: firmware Secure Boot or the SoC verified-boot chain was enabled.
  public let secureBoot: Bool
  /// Bit 1: the boot set is a debug image.
  public let debugImage: Bool
  /// Bit 2: developer mode is on.
  public let developerMode: Bool
  /// Bit 3: a standard installation; clear is a certified installation.
  public let installationKind: InstallationKind
  /// Bit 4: this kernel was reached by a soft reboot.
  public let softReboot: Bool

  public init(
    secureBoot: Bool, debugImage: Bool, developerMode: Bool,
    installationKind: InstallationKind, softReboot: Bool
  ) {
    self.secureBoot = secureBoot
    self.debugImage = debugImage
    self.developerMode = developerMode
    self.installationKind = installationKind
    self.softReboot = softReboot
  }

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
