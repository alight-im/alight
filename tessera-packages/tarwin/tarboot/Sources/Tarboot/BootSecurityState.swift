import TarwinBoot

/// Bit of `BootConfiguration.flags` the flag `debug` occupies in this train:
/// the boot set is a debug image (section 6.6, Appendix A.1 security state
/// bit 1). Flag bit numbers are the train's and never leave the loader; the
/// kernel reads the security state.
public let debugImageBootFlag: UInt64 = 1 << 0

/// The boot flags a boot set's signature allows (section 6.3), as the
/// `flagBit` policy of `parseBootConfiguration`: the bit number of an exact
/// flag spelling, or nil when the signature does not allow it.
///
/// This train defines one flag, `debug`. A boot set is signed by the release
/// key or, on a standard installation, the user-enrolled platform key
/// (section 25.3); either may sign a debug image. A signature of any other
/// class, or no verified signature, allows no flag (decision BO-077).
public func bootFlagBit(
  _ name: UnsafeRawBufferPointer, signer: BootSignerClass?
) -> UInt8? {
  switch signer {
  case .tesseraRelease?, .userPlatform?: break
  case .device?, .developer?, nil: return nil
  }
  let debug: StaticString = "debug"
  guard name.count == debug.utf8CodeUnitCount else { return nil }
  for index in 0..<name.count where name[index] != debug.utf8Start[index] { return nil }
  return 0
}

/// The kernel command options a boot set's signature allows (section 6.3,
/// Appendix A.1 offset 200), as the `allowedKernelOptions` mask of
/// `parseBootConfiguration`. Option bits are defined per train; this train
/// defines none, so every signature allows none and a boot configuration
/// naming an option is refused (decision BO-077).
public func allowedBootKernelOptions(signer: BootSignerClass?) -> UInt64 { 0 }

/// Whether a boot set verified under `signer` makes this boot one of a
/// standard installation (section 25.5 rule 2): the user's enrolled platform
/// key stands in for the release key.
public func bootIsStandardInstallation(signer: BootSignerClass?) -> Bool {
  if case .userPlatform? = signer { return true }
  return false
}

/// The security state of Appendix A.1 offset 177 with the three facts the
/// loader learns while booting written over whatever `state` held for them:
/// bit 1 debug image, bit 2 developer mode, bit 3 standard installation.
/// Secure Boot (bit 0) and soft reboot (bit 4) are kept.
public func bootSecurityState(
  _ state: UInt8, debugImage: Bool, developerMode: Bool, standardInstallation: Bool
) -> UInt8 {
  (state & ~UInt8(0x0e)) | (debugImage ? 2 : 0) | (developerMode ? 4 : 0)
    | (standardInstallation ? 8 : 0)
}
