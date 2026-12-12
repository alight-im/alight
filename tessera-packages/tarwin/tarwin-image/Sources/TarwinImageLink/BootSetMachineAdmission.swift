import Tarboot
import TarwinImage

// Independent machine admission of a boot set's native members (Tarwin
// §6.3). Artifact verification proves that every member is a well-formed
// image for the requested ELF architecture; this boundary answers the next
// boot question with evidence no artifact byte can supply: the train being
// booted, whether architecture baseline requirements outside the feature
// names hold, the complete-machine CPU-feature intersection and the fixed
// scalable-vector state tarboot will admit early processes at.
//
// The implementation deliberately uses tarboot's own train, target-feature
// and scalable-vector admission primitives. It does not install or relocate
// the kernel: placement, relocation, measurement and control transfer remain
// the boot loader's separate transaction.

/// Independent machine evidence for boot-set admission.
///
/// `trustedFeatures` is the canonical TVISA wire feature-set encoding of the
/// complete-machine intersection. It must come from trusted CPU observation
/// or composition, never from a target note in the artifact. `processVScale`
/// is the fixed process scale tarboot is admitting early processes at, or
/// nil where that process state is vector-length agnostic. The current train
/// bounds every early image's build and expiry evidence before measurement;
/// the kernel member additionally requires the exact TIR train it
/// accompanies.
public struct BootSetMachineEvidence: Equatable, Sendable {
  public var currentTrain: LoaderTrainVersion
  public var architectureBaselineSupported: Bool
  public var trustedFeatures: [UInt8]
  public var processVScale: UInt8?

  public init(
    currentTrain: LoaderTrainVersion,
    architectureBaselineSupported: Bool,
    trustedFeatures: [UInt8],
    processVScale: UInt8?
  ) {
    self.currentTrain = currentTrain
    self.architectureBaselineSupported = architectureBaselineSupported
    self.trustedFeatures = trustedFeatures
    self.processVScale = processVScale
  }
}

/// Exact machine-admission failure evidence of one boot-set member.
///
/// Kernel cases reuse the production installation enumeration because the
/// checks are the same first half of `installMeasuredKernelAdmission`. Cases
/// concerned with archive lookup, image-policy signature admission or memory
/// staging cannot arise here: this boundary performs no lookup again, makes
/// no signer decision and writes no memory. Early-image cases reuse
/// tarboot's exact boot-set native-image refusal.
public enum BootSetMachineAdmissionFailure: Equatable, Sendable {
  case kernel(MeasuredKernelInstallationRefusal)
  case nativeImage(BootSetNativeImageRefusal)
}

/// Validate the kernel member against the machine half of tarboot's
/// measured-kernel installation admission. The bytes have already passed the
/// hosted artifact proof; this re-inspection intentionally follows the boot
/// consumer rather than trusting a verification-side summary. `UInt64.max`
/// is the address limit because no physical reservation has been drawn here.
func bootSetKernelMachineFailure(
  _ bytes: [UInt8], machine: UInt16, evidence: BootSetMachineEvidence
) -> MeasuredKernelInstallationRefusal? {
  bytes.withUnsafeBytes { (kernel) -> MeasuredKernelInstallationRefusal? in
    var inspectionRefusal: ELFInspectionRefusal?
    guard
      let image = inspectELFAdmission(
        kernel, target: machine, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true, requiresLoaderRecords: true,
        refusal: &inspectionRefusal)
    else {
      return .structuralInspection(inspectionRefusal ?? .invalidImageHeader)
    }
    guard let trainRange = image.notes.train,
      trainRange.lowerBound >= 0, trainRange.upperBound <= kernel.count
    else { return .malformedTrainEvidence }
    switch trainNoteAdmission(
      UnsafeRawBufferPointer(rebasing: kernel[trainRange]), profile: 3,
      current: evidence.currentTrain)
    {
    case .admitted:
      break
    case .invalid:
      return .invalidTrainNote
    case .deliveryUnitExpired:
      return .deliveryUnitExpired
    case .builtForAnotherTrain:
      return .builtForAnotherTrain
    }
    guard evidence.architectureBaselineSupported else {
      return .architectureBaselineUnsupported
    }
    guard let targetRange = image.notes.target,
      targetRange.lowerBound >= 0, targetRange.upperBound <= kernel.count
    else { return .malformedTargetEvidence }
    let target = UnsafeRawBufferPointer(rebasing: kernel[targetRange])
    return evidence.trustedFeatures.withUnsafeBytes {
      (trustedFeatures) -> MeasuredKernelInstallationRefusal? in
      switch targetFeatureSetAdmission(
        target, machine: machine, trustedFeatures: trustedFeatures)
      {
      case .admitted:
        break
      case .invalid:
        return .invalidCPUFeatureEvidence
      case .unsupportedCPUFeature:
        return .unsupportedCPUFeature
      }
      switch targetSVecAdmission(
        target, machine: machine, processVScale: evidence.processVScale)
      {
      case .admitted:
        return nil
      case .invalid:
        return .invalidScalableVectorTarget
      case .incompatibleProcessVScale:
        return .incompatibleProcessVScale
      }
    }
  }
}

/// Validate one early image exactly as tarboot's section 6.3 native-image
/// admission does: role shape first, then the target note's explicit CPU
/// features and scalable-vector mode against independent process evidence.
func bootSetNativeImageMachineFailure(
  _ bytes: [UInt8], memberRole: BootSetMemberRole, imageRole: ImageRole,
  machine: UInt16, evidence: BootSetMachineEvidence
) -> BootSetNativeImageRefusal? {
  bytes.withUnsafeBytes { (member) -> BootSetNativeImageRefusal? in
    var inspectionRefusal: ELFInspectionRefusal?
    guard
      let image = inspectELFAdmission(
        member, target: machine, addressLimit: UInt64.max,
        finalized: false, requiresEntry: imageRole.hasEntry, requiresLoaderRecords: true,
        refusal: &inspectionRefusal)
    else {
      return .structuralInspection(memberRole, inspectionRefusal ?? .invalidImageHeader)
    }
    guard let profileNote = image.notes.profile,
      profileNote.lowerBound >= 0, profileNote.upperBound <= member.count,
      profileNote.count == 2
    else { return .malformedProfileNote(memberRole) }
    let descriptor = imageRole.profileDescriptor
    let actualProfile = member[profileNote.lowerBound]
    let actualKind = member[profileNote.lowerBound + 1]
    guard actualProfile == descriptor[0] else {
      return .wrongProfile(memberRole, actual: actualProfile)
    }
    guard actualKind == descriptor[1] else {
      return .wrongKind(memberRole, actual: actualKind)
    }
    if imageRole.hasEntry {
      guard image.entry != 0 else {
        return .wrongEntryPointShape(memberRole, requiresEntry: true)
      }
    } else {
      guard image.entry == 0 else {
        return .wrongEntryPointShape(memberRole, requiresEntry: false)
      }
    }
    guard let trainRange = image.notes.train,
      trainRange.lowerBound >= 0, trainRange.upperBound <= member.count
    else { return .malformedTrainEvidence(memberRole) }
    switch trainNoteAdmission(
      UnsafeRawBufferPointer(rebasing: member[trainRange]), profile: actualProfile,
      current: evidence.currentTrain)
    {
    case .admitted:
      break
    case .invalid:
      return .invalidTrainNote(memberRole)
    case .deliveryUnitExpired:
      return .deliveryUnitExpired(memberRole)
    case .builtForAnotherTrain:
      return .builtForAnotherTrain(memberRole)
    }
    guard let targetRange = image.notes.target,
      targetRange.lowerBound >= 0, targetRange.upperBound <= member.count
    else { return .invalidCPUFeatureEvidence(memberRole) }
    let target = UnsafeRawBufferPointer(rebasing: member[targetRange])
    return evidence.trustedFeatures.withUnsafeBytes {
      (trustedFeatures) -> BootSetNativeImageRefusal? in
      switch targetFeatureSetAdmission(
        target, machine: machine, trustedFeatures: trustedFeatures)
      {
      case .admitted:
        break
      case .invalid:
        return .invalidCPUFeatureEvidence(memberRole)
      case .unsupportedCPUFeature:
        return .unsupportedCPUFeature(memberRole)
      }
      switch targetSVecAdmission(
        target, machine: machine, processVScale: evidence.processVScale)
      {
      case .admitted:
        return nil
      case .invalid:
        return .invalidScalableVectorTarget(memberRole)
      case .incompatibleProcessVScale:
        return .incompatibleProcessVScale(memberRole)
      }
    }
  }
}
