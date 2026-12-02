/// Admission of the native early images carried by an authenticated boot set.
public enum BootSetNativeImageAdmission: Equatable, Sendable {
  /// Every early process, library and boot-device driver is an unfinalized
  /// Tessera-profile ELF image for the boot CPU target and has the role's
  /// required profile, image kind and entry-point shape.
  case admitted
  /// The first role in deterministic boot-inventory order failed that check.
  case refused(BootSetMemberRole)
}

private func validBootSetNativeImage(
  _ member: BootMember,
  in archive: UnsafeRawBufferPointer,
  machine: UInt16,
  profile: UInt8,
  kind: UInt8,
  requiresEntry: Bool,
  trustedFeatures: UnsafeRawBufferPointer,
  processVScale: UInt8?
) -> Bool {
  guard let bytes = authenticatedBootMemberBytes(member, in: archive),
    let image = inspectELF(
      bytes, target: machine, addressLimit: UInt64.max,
      finalized: false, requiresEntry: requiresEntry, requiresLoaderRecords: true),
    let profileNote = image.notes.profile,
    profileNote.lowerBound >= 0, profileNote.upperBound <= bytes.count,
    profileNote.count == 2,
    bytes[profileNote.lowerBound] == profile,
    bytes[profileNote.lowerBound + 1] == kind,
    let targetNote = image.notes.target,
    targetNote.lowerBound >= 0, targetNote.upperBound <= bytes.count,
    targetFeatureSetIsSupported(
      UnsafeRawBufferPointer(rebasing: bytes[targetNote]), machine: machine,
      trustedFeatures: trustedFeatures),
    targetSVecIsAdmitted(
      UnsafeRawBufferPointer(rebasing: bytes[targetNote]), machine: machine,
      processVScale: processVScale)
  else { return false }

  if requiresEntry { return image.entry != 0 }
  return image.entry == 0
}

/// Check the section 6.3 native-code requirement for every boot-set member
/// tarboot hands to the kernel as an early image.
///
/// The input boot set is already authenticated as one archive. This pass does
/// not replace the kernel loader's later per-image signature, entitlement,
/// train, import-binding or page-in validation. It closes the boot-set
/// contract before measurement: early executables and boot-device drivers are
/// system/driver-profile images with an entry point, LibTessera is a system
/// framework without one, every image is unfinalized native code for the
/// machine, and every image's CPU feature and `svec` requirements are
/// supported by the admitted processor intersection. Validation order is
/// deterministic: init, DeviceKit manager, LibTessera, then drivers in load
/// order. The kernel is deliberately excluded because measured-kernel
/// installation applies the stricter section 7.5 kernel-profile rules.
@unsafe public func admitBootSetNativeImages(
  _ bootSet: AuthenticatedBootSet,
  in archive: UnsafeRawBufferPointer,
  machine: UInt16,
  trustedFeatures: UnsafeRawBufferPointer,
  processVScale: UInt8?
) -> BootSetNativeImageAdmission {
  func valid(
    _ member: BootMember, profile: UInt8, kind: UInt8, requiresEntry: Bool
  ) -> Bool {
    validBootSetNativeImage(
      member, in: archive, machine: machine, profile: profile, kind: kind,
      requiresEntry: requiresEntry, trustedFeatures: trustedFeatures,
      processVScale: processVScale)
  }

  guard valid(bootSet.inventory.initProcess, profile: 1, kind: 0, requiresEntry: true)
  else { return .refused(.initProcess) }
  guard valid(bootSet.inventory.deviceKitManager, profile: 1, kind: 0, requiresEntry: true)
  else { return .refused(.deviceKitManager) }
  guard valid(bootSet.inventory.libTessera, profile: 1, kind: 1, requiresEntry: false)
  else { return .refused(.libTessera) }
  for index in 0..<bootSet.inventory.driverCount {
    guard let driver = bootSet.inventory.bootDriver(index),
      valid(driver, profile: 2, kind: 3, requiresEntry: true)
    else { return .refused(.bootDriver(index)) }
  }
  return .admitted
}
