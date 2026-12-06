/// Exact reason one authenticated early native image fails boot-set admission.
///
/// The role is part of every case because inventory order is deterministic and
/// the first failing member is the boot-set boundary. Structural cases reuse
/// `ELFInspectionRefusal` rather than duplicating the ELF contract; target and
/// process-shape cases name the policy decision made after structural
/// inspection. Nothing here authenticates the image by itself: these members
/// were already inside one authenticated archive, and the kernel loader still
/// performs its own per-image trust validation before execution.
public enum BootSetNativeImageRefusal: Equatable, Sendable {
  /// The authenticated inventory extent no longer resolves inside the pinned
  /// archive. This is evidence of archive-memory substitution or corruption
  /// after authentication, never a reason to read replacement bytes.
  case memberBytesUnavailable(BootSetMemberRole)
  /// The member is not a structurally admissible unfinalized signed native
  /// image for the boot CPU target.
  case structuralInspection(BootSetMemberRole, ELFInspectionRefusal)
  /// The profile note range is absent, outside the image or not two bytes.
  /// Structural inspection normally catches absence first; this case remains
  /// explicit because admission never indexes a note on assumption.
  case malformedProfileNote(BootSetMemberRole)
  /// The image's Tessera profile byte does not match its boot-set role.
  case wrongProfile(BootSetMemberRole, actual: UInt8)
  /// The image kind byte does not match its boot-set role.
  case wrongKind(BootSetMemberRole, actual: UInt8)
  /// The target note or trusted CPU-feature evidence is malformed. Trusted
  /// feature bytes must be independent machine evidence; a malformed target
  /// note usually fails structural closure validation before this point.
  case invalidCPUFeatureEvidence(BootSetMemberRole)
  /// The target note explicitly requires a CPU feature absent from the
  /// complete-machine intersection (`TVISA-RT-0004`).
  case unsupportedCPUFeature(BootSetMemberRole)
  /// The scalable-vector mode or fixed scale in the target note is malformed.
  case invalidScalableVectorTarget(BootSetMemberRole)
  /// The image is fixed to a scalable-vector width incompatible with the
  /// process state tarboot admits (`TVISA-RT-0002`).
  case incompatibleProcessVScale(BootSetMemberRole)
  /// An executable role has no valid entry point, or a library role carries
  /// one. `requiresEntry` records which role shape was being enforced.
  case wrongEntryPointShape(BootSetMemberRole, requiresEntry: Bool)

  /// The deterministic boot-inventory role whose member first failed.
  public var role: BootSetMemberRole {
    switch self {
    case .memberBytesUnavailable(let role),
      .structuralInspection(let role, _),
      .malformedProfileNote(let role),
      .wrongProfile(let role, _),
      .wrongKind(let role, _),
      .invalidCPUFeatureEvidence(let role),
      .unsupportedCPUFeature(let role),
      .invalidScalableVectorTarget(let role),
      .incompatibleProcessVScale(let role),
      .wrongEntryPointShape(let role, _):
      return role
    }
  }
}

/// Admission of the native early images carried by an authenticated boot set.
public enum BootSetNativeImageAdmission: Equatable, Sendable {
  /// Every early process, library and boot-device driver is an unfinalized
  /// Tessera-profile ELF image for the boot CPU target and has the role's
  /// required profile, image kind and entry-point shape.
  case admitted
  /// The first role in deterministic boot-inventory order failed admission;
  /// the associated evidence names the exact structural or policy boundary.
  case refused(BootSetNativeImageRefusal)
}

private func bootSetNativeImageRefusal(
  _ member: BootMember,
  role: BootSetMemberRole,
  in archive: UnsafeRawBufferPointer,
  machine: UInt16,
  profile: UInt8,
  kind: UInt8,
  requiresEntry: Bool,
  trustedFeatures: UnsafeRawBufferPointer,
  processVScale: UInt8?
) -> BootSetNativeImageRefusal? {
  guard let bytes = authenticatedBootMemberBytes(member, in: archive) else {
    return .memberBytesUnavailable(role)
  }
  var inspectionRefusal: ELFInspectionRefusal?
  guard
    let image = inspectELFAdmission(
      bytes, target: machine, addressLimit: UInt64.max,
      finalized: false, requiresEntry: requiresEntry, requiresLoaderRecords: true,
      refusal: &inspectionRefusal)
  else {
    return .structuralInspection(role, inspectionRefusal ?? .invalidImageHeader)
  }
  guard let profileNote = image.notes.profile,
    profileNote.lowerBound >= 0, profileNote.upperBound <= bytes.count,
    profileNote.count == 2
  else { return .malformedProfileNote(role) }
  let actualProfile = bytes[profileNote.lowerBound]
  let actualKind = bytes[profileNote.lowerBound + 1]
  guard actualProfile == profile else { return .wrongProfile(role, actual: actualProfile) }
  guard actualKind == kind else { return .wrongKind(role, actual: actualKind) }
  if requiresEntry {
    guard image.entry != 0 else { return .wrongEntryPointShape(role, requiresEntry: true) }
  } else {
    guard image.entry == 0 else { return .wrongEntryPointShape(role, requiresEntry: false) }
  }
  guard let targetNote = image.notes.target,
    targetNote.lowerBound >= 0, targetNote.upperBound <= bytes.count
  else { return .invalidCPUFeatureEvidence(role) }
  let target = UnsafeRawBufferPointer(rebasing: bytes[targetNote])
  switch targetFeatureSetAdmission(target, machine: machine, trustedFeatures: trustedFeatures) {
  case .admitted:
    break
  case .invalid:
    return .invalidCPUFeatureEvidence(role)
  case .unsupportedCPUFeature:
    return .unsupportedCPUFeature(role)
  }
  switch targetSVecAdmission(target, machine: machine, processVScale: processVScale) {
  case .admitted:
    break
  case .invalid:
    return .invalidScalableVectorTarget(role)
  case .incompatibleProcessVScale:
    return .incompatibleProcessVScale(role)
  }
  return nil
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
///
/// A refusal preserves exact evidence. Use the enum payload for diagnostics
/// and tests; do not flatten it into operator prose inside this no-allocation
/// boot layer.
@unsafe public func admitBootSetNativeImages(
  _ bootSet: AuthenticatedBootSet,
  in archive: UnsafeRawBufferPointer,
  machine: UInt16,
  trustedFeatures: UnsafeRawBufferPointer,
  processVScale: UInt8?
) -> BootSetNativeImageAdmission {
  func refusal(
    _ member: BootMember,
    _ role: BootSetMemberRole,
    profile: UInt8,
    kind: UInt8,
    requiresEntry: Bool
  ) -> BootSetNativeImageRefusal? {
    bootSetNativeImageRefusal(
      member, role: role, in: archive, machine: machine, profile: profile, kind: kind,
      requiresEntry: requiresEntry, trustedFeatures: trustedFeatures,
      processVScale: processVScale)
  }

  if let error = refusal(
    bootSet.inventory.initProcess, .initProcess, profile: 1, kind: 0, requiresEntry: true)
  { return .refused(error) }
  if let error = refusal(
    bootSet.inventory.deviceKitManager, .deviceKitManager, profile: 1, kind: 0,
    requiresEntry: true)
  { return .refused(error) }
  if let error = refusal(
    bootSet.inventory.libTessera, .libTessera, profile: 1, kind: 1, requiresEntry: false)
  { return .refused(error) }
  for index in 0..<bootSet.inventory.driverCount {
    guard let driver = bootSet.inventory.bootDriver(index) else {
      return .refused(.memberBytesUnavailable(.bootDriver(index)))
    }
    if let error = refusal(driver, .bootDriver(index), profile: 2, kind: 3, requiresEntry: true) {
      return .refused(error)
    }
  }
  return .admitted
}
