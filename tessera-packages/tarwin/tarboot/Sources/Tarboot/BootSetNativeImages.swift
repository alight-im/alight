/// Exact reason one authenticated early native image fails boot-set admission.
///
/// The role is part of every case because inventory order is deterministic and
/// the first failing member is the boot-set boundary. Structural cases reuse
/// `ELFInspectionRefusal` rather than duplicating the ELF contract; target and
/// process-shape cases name the policy decision made after structural
/// inspection. Archive authentication proves membership and integrity, but it
/// does not prove that a member's own embedded section 7.1 proof is enrolled,
/// unrevoked or valid; the caller-supplied native-image admission boundary is
/// evaluated here for that proof before measurement. The kernel loader still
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
  /// The train note range captured by structural inspection cannot be read
  /// inside the same immutable image.
  case malformedTrainEvidence(BootSetMemberRole)
  /// The train note is malformed or internally outside the profile's TIR
  /// window.
  case invalidTrainNote(BootSetMemberRole)
  /// The image was built by a train newer than the booted device train.
  case builtForAnotherTrain(BootSetMemberRole)
  /// The image's delivery unit expired before the current train.
  case deliveryUnitExpired(BootSetMemberRole)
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
  /// The optional `.tirinit` section is malformed; the associated initializer
  /// refusal names the exact wire rule that failed. Boot
  /// admission validates this table even though tarboot does not execute it,
  /// because the malformed image must be refused before measurement rather
  /// than becoming a later early-process start failure.
  case invalidInitializers(BootSetMemberRole, BootImageInitializerRefusal)
  /// The member's embedded native-image proof did not authenticate to an
  /// enrolled signer class, or the section 25.3 signer matrix refused that
  /// class for this profile and boot security state. This is evaluated after
  /// structural, train, CPU and scalable-vector admission and before
  /// measurement.
  case embeddedSignatureRefused(BootSetMemberRole)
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
      .malformedTrainEvidence(let role),
      .invalidTrainNote(let role),
      .builtForAnotherTrain(let role),
      .deliveryUnitExpired(let role),
      .invalidCPUFeatureEvidence(let role),
      .unsupportedCPUFeature(let role),
      .invalidScalableVectorTarget(let role),
      .incompatibleProcessVScale(let role),
      .invalidInitializers(let role, _),
      .embeddedSignatureRefused(let role),
      .wrongEntryPointShape(let role, _):
      return role
    }
  }
}

/// Apply the section 25.3 signer acceptance matrix to one unfinalized early
/// boot image. `profile` is the authenticated note-7 profile byte. A device
/// signature can never pass this boundary: device-key admission requires
/// independently validated finalization evidence and early boot images are
/// admitted only in their unfinalized shape. The kernel is outside this
/// matrix because decision BO-052 applies the stricter boot-set signer-class
/// rule instead.
public func bootEarlyNativeImageSignerAdmission(
  profile: UInt8, signerClass: BootSignerClass,
  standardInstallation: Bool, developerMode: Bool
) -> Bool {
  switch signerClass {
  case .tesseraRelease:
    return true
  case .device:
    return false
  case .developer:
    return developerMode
  case .userPlatform:
    return standardInstallation && profile == 1
  }
}

/// Admission of the native early images carried by an authenticated boot set.
public enum BootSetNativeImageAdmission: Equatable, Sendable {
  /// Every early process, library and boot-device driver is an unfinalized
  /// Tessera-profile ELF image for the boot CPU target, has the role's
  /// required profile, image kind and entry-point shape, has a well-formed
  /// initializer table when it carries one, is admitted for the current
  /// device train before CPU evidence, authenticated its embedded
  /// proof to an enrolled signer class and passed the section 25.3 early-boot
  /// signer matrix. Initializers are validated structurally here but are not
  /// executed by tarboot; the kernel loader retains the execution-time state
  /// machine that emits them in canonical order after loading.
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
  currentTrain: LoaderTrainVersion,
  trustedFeatures: UnsafeRawBufferPointer,
  processVScale: UInt8?,
  standardInstallation: Bool,
  developerMode: Bool,
  nativeImageAdmission: (BootSetMemberRole, UnsafeRawBufferPointer, ImageNotes) -> BootSignerClass?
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
  guard let trainNote = image.notes.train,
    trainNote.lowerBound >= 0, trainNote.upperBound <= bytes.count
  else { return .malformedTrainEvidence(role) }
  switch trainNoteAdmission(
    UnsafeRawBufferPointer(rebasing: bytes[trainNote]), profile: actualProfile,
    current: currentTrain)
  {
  case .admitted:
    break
  case .invalid:
    return .invalidTrainNote(role)
  case .deliveryUnitExpired:
    return .deliveryUnitExpired(role)
  case .builtForAnotherTrain:
    return .builtForAnotherTrain(role)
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
  var initializerRefusal: BootImageInitializerRefusal?
  guard bootImageInitializerCount(
    image, file: bytes, machine: machine, refusal: &initializerRefusal) != nil
  else { return .invalidInitializers(role, initializerRefusal ?? .malformedSection) }
  guard let signerClass = nativeImageAdmission(role, bytes, image.notes),
    bootEarlyNativeImageSignerAdmission(
      profile: actualProfile, signerClass: signerClass,
      standardInstallation: standardInstallation, developerMode: developerMode)
  else { return .embeddedSignatureRefused(role) }
  return nil
}

/// Check the section 6.3 native-code requirement for every boot-set member
/// tarboot hands to the kernel as an early image.
///
/// The input boot set is already authenticated as one archive. This pass does
/// not replace the kernel loader's later per-image signature, entitlement,
/// import-binding or page-in validation. It closes the boot-set contract
/// before measurement: early executables and boot-device drivers are
/// system/driver-profile images with an entry point, LibTessera is a system
/// framework without one, every image is unfinalized native code for the
/// machine, and a `.tirinit` section is valid complete initializer evidence
/// of that same image rather than a table deferred until process start. Its
/// train note is admitted for the current device train before
/// CPU admission, every CPU feature and `svec` requirement is supported by
/// the admitted processor intersection, `nativeImageAdmission` authenticates
/// the embedded proof of the same immutable bytes to an enrolled signer class,
/// and the section 25.3 early-boot signer matrix accepts that class for the
/// authenticated profile, installation kind and developer-mode state.
/// Validation order is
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
  currentTrain: LoaderTrainVersion,
  trustedFeatures: UnsafeRawBufferPointer,
  processVScale: UInt8?,
  standardInstallation: Bool,
  developerMode: Bool,
  nativeImageAdmission: (BootSetMemberRole, UnsafeRawBufferPointer, ImageNotes) -> BootSignerClass?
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
      requiresEntry: requiresEntry, currentTrain: currentTrain,
      trustedFeatures: trustedFeatures, processVScale: processVScale,
      standardInstallation: standardInstallation, developerMode: developerMode,
      nativeImageAdmission: nativeImageAdmission)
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
