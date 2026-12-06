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

/// Bit numbers of this train's command-option assignment (Appendix A.1
/// offset 200, decision BO-095): bit 0 suppresses the boot splash, bit 1
/// suppresses the kernel's early console, bit 2 keeps that console past the
/// display handoff, bit 3 is the verbose bootstrap log and bit 4 the
/// extended startup checks. Bits 2 and 3 are valid only with the debug-image
/// security bit, which the kernel proves from the same handoff; every bit at
/// or above 5 is unassigned and invalid in the handoff rather than ignored.
public enum BootCommandOptionBit: UInt8 {
  case suppressBootSplash = 0
  case suppressEarlyConsole = 1
  case keepEarlyConsole = 2
  case verboseBootstrapLog = 3
  case extendedStartupChecks = 4
}

/// Mask of every command-option bit train 26.11.1 assigns: the largest
/// allowance a signature of this train can grant, because the kernel has no
/// meaning for any other bit. This mirror is exactly the kernel-side
/// assignment of `tarwin-image/bootopts`, which tarboot cannot import
/// without cycling the boot/image package graph (decision BO-095); the two
/// sides are held equal as they are for the section 7.6 position set.
public let bootCommandOptionAssignmentMask: UInt64 = (1 << 5) - 1

/// Mask of the assigned command options valid only on a debug image: keep
/// the early console past display handoff and record verbose bootstrap
/// detail. Suppressing the early console is not in this mask because it only
/// removes output and is meaningful as a serial-console selection on a debug
/// image; the kernel-side mirror of this exact mask is
/// `kernelCommandOptionDebugOnlyMask` in `tarwin-image/bootopts`.
public let bootCommandOptionDebugOnlyMask: UInt64 =
  (UInt64(1) << BootCommandOptionBit.keepEarlyConsole.rawValue)
  | (UInt64(1) << BootCommandOptionBit.verboseBootstrapLog.rawValue)

/// Whether the authenticated flag and command-option bitsets can appear in
/// one valid handoff for this train.
///
/// Decision BO-095 makes the disclosure-bearing console and verbose-log
/// options valid only when the same authenticated configuration is a debug
/// image. This relation is checked in addition to the signature allowance:
/// the release and platform keys may sign either image kind, so the allowance
/// mask alone cannot prove that bits 2 or 3 belong to the security state the
/// handoff will carry. Tarwin never masks the offending bits away; an
/// inconsistent configuration is malformed boot authority and the set is
/// refused before measurement or installation.
public func validBootCommandOptionSecurityRelation(flags: UInt64, kernelOptions: UInt64) -> Bool {
  flags & debugImageBootFlag != 0 || kernelOptions & bootCommandOptionDebugOnlyMask == 0
}

/// The kernel command options a boot set's signature allows (section 6.3,
/// Appendix A.1 offset 200), as the `allowedKernelOptions` mask of
/// `parseBootConfiguration`.
///
/// The two classes that sign boot sets (release key, user-enrolled platform
/// key, as with the `debug` flag of `bootFlagBit`) allow every assigned
/// option as their maximum mask. That mask is not the whole validity rule:
/// bits 2 and 3 additionally require the authenticated debug-image flag,
/// which `validBootCommandOptionSecurityRelation` proves after parsing and
/// which the kernel independently re-proves from the handoff. A signature of
/// any other class, or no verified signature, allows no option, and no
/// signature can allow a bit the train does not assign (decision BO-095,
/// superseding the zero-option placeholder of BO-077).
public func allowedBootKernelOptions(signer: BootSignerClass?) -> UInt64 {
  switch signer {
  case .tesseraRelease?, .userPlatform?: return bootCommandOptionAssignmentMask
  case .device?, .developer?, nil: return 0
  }
}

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
