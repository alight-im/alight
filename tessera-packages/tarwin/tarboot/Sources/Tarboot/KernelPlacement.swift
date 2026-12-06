import KCore
import TarwinBoot

/// The contiguous reservation geometry needed by the measured kernel image.
/// `bytes` covers the complete zero-based PT_LOAD image extent, rounded up to
/// the target page; `alignment` is the strictest segment alignment. UEFI
/// reservations still count 4 KiB firmware pages even when the target kernel
/// page is larger.
public struct MeasuredKernelGeometry: Equatable, Sendable {
  public let bytes: UInt64
  public let alignment: UInt64
  public let machine: UInt16

  init(bytes: UInt64, alignment: UInt64, machine: UInt16) {
    self.bytes = bytes
    self.alignment = alignment
    self.machine = machine
  }
}

/// Exact reason measured-kernel reservation geometry cannot be derived.
///
/// Geometry derivation happens after archive authentication and measurement
/// but before allocation. The cases therefore distinguish substitution of the
/// authenticated member extent, structural ELF refusal of the exact measured
/// bytes and arithmetic that cannot describe one contiguous private
/// reservation. No memory is reserved or written while deriving this evidence.
public enum MeasuredKernelGeometryRefusal: Equatable, Sendable {
  /// The authenticated kernel member no longer resolves inside the pinned
  /// measured archive.
  case kernelMemberUnavailable
  /// The measured kernel bytes are not a structurally admissible unfinalized
  /// signed native image for the boot target.
  case structuralInspection(ELFInspectionRefusal)
  /// Structural inspection and the load-image cursor disagree about the same
  /// immutable bytes. This is fail-closed evidence, never a reason to guess a
  /// smaller reservation.
  case inconsistentLoadImage
  /// A segment extent or the rounded whole-image extent cannot be represented
  /// in the target's 64-bit physical reservation arithmetic.
  case unrepresentableImageExtent
}

/// Re-inspect the exact measured kernel member and compute the reservation
/// it needs before placement, preserving exact refusal evidence. This performs
/// no installation, writes nothing and does not replace the
/// signature/complete-installation validation in `installMeasuredKernel`.
@unsafe public func measuredKernelGeometryAdmission(
  measured: MeasuredBootSet,
  archive: UnsafeRawBufferPointer,
  machine: UInt16,
  refusal: inout MeasuredKernelGeometryRefusal?
) -> MeasuredKernelGeometry? {
  refusal = nil
  func fail(_ why: MeasuredKernelGeometryRefusal) -> MeasuredKernelGeometry? {
    refusal = why
    return nil
  }
  guard let kernel = measured.bootSet.kernelBytes(in: archive) else {
    return fail(.kernelMemberUnavailable)
  }
  var inspectionRefusal: ELFInspectionRefusal?
  guard
    let image = inspectELFAdmission(
      kernel, target: machine, addressLimit: UInt64.max,
      finalized: false, requiresEntry: true, requiresLoaderRecords: true,
      refusal: &inspectionRefusal)
  else { return fail(.structuralInspection(inspectionRefusal ?? .invalidImageHeader)) }
  guard var cursor = ImageLoadCursor(image, file: kernel, addressLimit: UInt64.max) else {
    return fail(.inconsistentLoadImage)
  }
  let page = imagePage(machine)
  guard page != 0 else { return fail(.unrepresentableImageExtent) }
  var end: UInt64 = 0
  var alignment = page
  while let segment = cursor.next() {
    guard segment.memoryBytes <= UInt64.max - segment.virtualAddress else {
      return fail(.unrepresentableImageExtent)
    }
    end = max(end, segment.virtualAddress + segment.memoryBytes)
    alignment = max(alignment, segment.alignment)
  }
  guard end != 0, end <= UInt64.max - (page - 1) else {
    return fail(.unrepresentableImageExtent)
  }
  return MeasuredKernelGeometry(
    bytes: (end + page - 1) & ~(page - 1), alignment: alignment, machine: machine)
}

/// Erasing compatibility form of `measuredKernelGeometryAdmission`.
@unsafe public func measuredKernelGeometry(
  measured: MeasuredBootSet,
  archive: UnsafeRawBufferPointer,
  machine: UInt16
) -> MeasuredKernelGeometry? {
  var refusal: MeasuredKernelGeometryRefusal?
  return measuredKernelGeometryAdmission(
    measured: measured, archive: archive, machine: machine, refusal: &refusal)
}

/// Proof-carrying result of staging the measured kernel at its randomized
/// virtual and physical bases.
public struct InstalledMeasuredKernel {
  public let measured: MeasuredBootSet
  public let entryPhysical: UInt64
  public let virtualBase: UInt64
  public let physicalBase: UInt64
  /// ELF machine of the measured kernel image. Boot-handoff composition uses
  /// this to require the same architecture's secondary-processor hold proof.
  public let machine: UInt16
  /// Exact byte count of the private contiguous kernel reservation. This is
  /// the measured image geometry rounded to the target page, not the length of
  /// the ELF file or an independently sized firmware allocation.
  public let reservationBytes: UInt64

  init(
    measured: MeasuredBootSet, entryPhysical: UInt64,
    virtualBase: UInt64, physicalBase: UInt64, machine: UInt16,
    reservationBytes: UInt64
  ) {
    self.measured = measured
    self.entryPhysical = entryPhysical
    self.virtualBase = virtualBase
    self.physicalBase = physicalBase
    self.machine = machine
    self.reservationBytes = reservationBytes
  }
}

/// Exact reason the measured kernel member cannot be installed.
///
/// Installation evidence is ordered: immutable member presence and ELF
/// structure first, then signed train, machine baseline, CPU-feature and
/// scalable-vector admission, then the remaining platform image-policy
/// closure and finally the all-or-nothing staging transaction. A refusal
/// means no executable kernel was published from alternative or partially
/// written bytes.
public enum MeasuredKernelInstallationRefusal: Equatable, Sendable {
  /// The authenticated kernel member no longer resolves inside the pinned
  /// measured archive.
  case kernelMemberUnavailable
  /// The measured kernel bytes are not a structurally admissible unfinalized
  /// signed native image for the boot target and reservation limit.
  case structuralInspection(ELFInspectionRefusal)
  /// The train note range captured by structural inspection cannot be read
  /// inside the same immutable image.
  case malformedTrainEvidence
  /// The train note is malformed or internally outside the profile's TIR
  /// window.
  case invalidTrainNote
  /// The image was built by a train newer than the booted device train, or a
  /// kernel image does not name that train exactly.
  case builtForAnotherTrain
  /// The image's delivery unit expired before the current train.
  case deliveryUnitExpired
  /// Architecture evidence outside the TVISA feature names did not establish
  /// the mandatory baseline.
  case architectureBaselineUnsupported
  /// The target note range captured by structural inspection cannot be read
  /// inside the same immutable image.
  case malformedTargetEvidence
  /// The target note or trusted complete-machine feature evidence is
  /// malformed.
  case invalidCPUFeatureEvidence
  /// The kernel explicitly requires a CPU feature absent from the admitted
  /// complete-machine intersection (`TVISA-RT-0004`).
  case unsupportedCPUFeature
  /// The kernel's scalable-vector mode or fixed scale is malformed.
  case invalidScalableVectorTarget
  /// The kernel's fixed scalable-vector width is incompatible with the
  /// process state tarboot admits (`TVISA-RT-0002`).
  case incompatibleProcessVScale
  /// The platform kernel-policy boundary refused signature, certificate,
  /// entitlement or complete metadata admission for the exact image bytes.
  case kernelPolicyRefused
  /// Profile, placement, loader-record or relative-relocation staging failed;
  /// the nested evidence is exact and no memory write was published.
  case staging(KernelImageInstallationRefusal)
}

/// Inspect, stage and relocate exactly the authenticated kernel member of a
/// measured boot set, preserving exact refusal evidence.
///
/// The required `MeasuredBootSet` token makes verification and measurement
/// precede image installation in composition, rather than relying on caller
/// discipline alone. `machine` is the build target's ELF machine. `memory`
/// must be the private contiguous reservation beginning at `physicalBase`;
/// pre-exit firmware normally identity-maps it for these writes. The kernel
/// member is re-inspected from the exact archive slice, with a required
/// entry and loader records and with finalizer notes forbidden because boot
/// sets contain native, never device-finalized, code. Train expiry is checked
/// here against `currentTrain`, the booted Tarwin train rather than the
/// normative specification version constant. CPU-target coverage is checked
/// against independently observed `trustedFeatures` in the wire feature-set
/// encoding; `architectureBaselineSupported` is the architecture layer's
/// evidence for requirements without feature names and `processVScale` is the
/// fixed process scale where the architecture has one. `kernelAdmission` is
/// the remaining image-policy boundary: before installation it must validate
/// the hybrid signature and certificate chain in the same immutable kernel
/// slice, entitlement grants against platform policy, and the complete loader
/// metadata records required by `installKernelImageAdmission`. All loader
/// validation and relocation arithmetic complete before memory is written
/// inside `installKernelImageAdmission`; nil leaves the reservation unchanged
/// and stores exact first-failure evidence in `refusal`.
///
/// This still does not create kernel page tables, establish architecture
/// entry registers, stop secondary CPUs or transfer control. Those are the
/// handoff composition's separate proofs.
@unsafe public func installMeasuredKernelAdmission(
  measured: MeasuredBootSet,
  archive: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer,
  machine: UInt16,
  virtualBase: UInt64,
  physicalBase: UInt64,
  currentTrain: LoaderTrainVersion,
  architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer,
  processVScale: UInt8?,
  kernelAdmission: (UnsafeRawBufferPointer, ImageNotes) -> Bool,
  refusal: inout MeasuredKernelInstallationRefusal?
) -> InstalledMeasuredKernel? {
  refusal = nil
  func fail(_ why: MeasuredKernelInstallationRefusal) -> InstalledMeasuredKernel? {
    refusal = why
    return nil
  }
  guard let kernel = measured.bootSet.kernelBytes(in: archive) else {
    return fail(.kernelMemberUnavailable)
  }
  var inspectionRefusal: ELFInspectionRefusal?
  guard
    let image = inspectELFAdmission(
      kernel, target: machine, addressLimit: UInt64(memory.count),
      finalized: false, requiresEntry: true, requiresLoaderRecords: true,
      refusal: &inspectionRefusal)
  else { return fail(.structuralInspection(inspectionRefusal ?? .invalidImageHeader)) }
  guard let trainRange = image.notes.train,
    trainRange.lowerBound >= 0, trainRange.upperBound <= kernel.count
  else { return fail(.malformedTrainEvidence) }
  switch trainNoteAdmission(
    UnsafeRawBufferPointer(rebasing: kernel[trainRange]), profile: 3, current: currentTrain)
  {
  case .admitted:
    break
  case .invalid:
    return fail(.invalidTrainNote)
  case .deliveryUnitExpired:
    return fail(.deliveryUnitExpired)
  case .builtForAnotherTrain:
    return fail(.builtForAnotherTrain)
  }
  guard architectureBaselineSupported else { return fail(.architectureBaselineUnsupported) }
  guard let targetRange = image.notes.target,
    targetRange.lowerBound >= 0, targetRange.upperBound <= kernel.count
  else { return fail(.malformedTargetEvidence) }
  let target = UnsafeRawBufferPointer(rebasing: kernel[targetRange])
  switch targetFeatureSetAdmission(target, machine: machine, trustedFeatures: trustedFeatures) {
  case .admitted:
    break
  case .invalid:
    return fail(.invalidCPUFeatureEvidence)
  case .unsupportedCPUFeature:
    return fail(.unsupportedCPUFeature)
  }
  switch targetSVecAdmission(target, machine: machine, processVScale: processVScale) {
  case .admitted:
    break
  case .invalid:
    return fail(.invalidScalableVectorTarget)
  case .incompatibleProcessVScale:
    return fail(.incompatibleProcessVScale)
  }
  guard kernelAdmission(kernel, image.notes) else { return fail(.kernelPolicyRefused) }
  var stagingRefusal: KernelImageInstallationRefusal?
  guard
    let entry = installKernelImageAdmission(
      image, file: kernel, memory: memory,
      virtualBase: virtualBase, physicalBase: physicalBase,
      refusal: &stagingRefusal)
  else { return fail(.staging(stagingRefusal ?? .stagingValidationRefused)) }
  return InstalledMeasuredKernel(
    measured: measured, entryPhysical: entry,
    virtualBase: virtualBase, physicalBase: physicalBase, machine: machine,
    reservationBytes: UInt64(memory.count))
}

/// Erasing compatibility form of `installMeasuredKernelAdmission`.
@unsafe public func installMeasuredKernel(
  measured: MeasuredBootSet,
  archive: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer,
  machine: UInt16,
  virtualBase: UInt64,
  physicalBase: UInt64,
  currentTrain: LoaderTrainVersion,
  architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer,
  processVScale: UInt8?,
  kernelAdmission: (UnsafeRawBufferPointer, ImageNotes) -> Bool
) -> InstalledMeasuredKernel? {
  var refusal: MeasuredKernelInstallationRefusal?
  return installMeasuredKernelAdmission(
    measured: measured, archive: archive, memory: memory, machine: machine,
    virtualBase: virtualBase, physicalBase: physicalBase, currentTrain: currentTrain,
    architectureBaselineSupported: architectureBaselineSupported,
    trustedFeatures: trustedFeatures, processVScale: processVScale,
    kernelAdmission: kernelAdmission, refusal: &refusal)
}

/// Whether a produced handoff carries the machine evidence the kernel's
/// early composition must be able to verify: a nonzero boot-entropy seed and
/// one nonempty measured-boot event-log extent. Cross-train readers accept
/// older revision-1 blocks without imposing this production rule; this train's
/// loader fails closed instead of publishing a handoff the receiving kernel
/// cannot admit as measured, entropy-bearing machine evidence.
func bootHandoffMachineEvidencePresent(_ info: BootInfo) -> Bool {
  info.logAddress != 0 && info.logSize != 0
    && validExtent(info.logAddress, length: info.logSize)
    && (info.entropy0 | info.entropy1 | info.entropy2 | info.entropy3
      | info.entropy4 | info.entropy5 | info.entropy6 | info.entropy7) != 0
}

/// Populate the TBIB fields that must come from the admitted configuration
/// and one randomized reservation rather than from independent caller copies.
///
/// Firmware tables, entropy, the event log, framebuffer, security bits, train
/// revision and panic-record address are platform evidence already present in
/// `initial`; this function does not manufacture or weaken them. The boot-set
/// extent and memory map are filled by the handoff writer, whose
/// `validBootInfo` check remains the final structural gate. Kernel command
/// options are copied from the authenticated configuration after its signed
/// allowance check, the debug-image bit of the security state is the signed
/// `debug` flag (the other security bits stay `initial`'s), and the slot
/// encoding is the selected normal or recovery path carried by the
/// measurement proof.
public func bootInfoForMeasuredKernel(
  _ initial: BootInfo, measured: MeasuredBootSet,
  virtualBase: UInt64, physicalBase: UInt64
) -> BootInfo {
  var info = initial
  info.kernelVirtual = virtualBase
  info.kernelPhysical = physicalBase
  info.options = measured.bootSet.configuration.kernelOptions
  // Section 6.6: a debug image is one whose signed configuration says so.
  let debugImage = measured.bootSet.configuration.flags & debugImageBootFlag != 0
  info.security = (info.security & ~UInt8(2)) | (debugImage ? 2 : 0)
  switch measured.path {
  case .normal(let slot): info.slot = slot.rawValue
  case .recovery: info.slot = 2
  }
  return info
}

/// Populate the TBIB fields for an installed measured kernel.
public func bootInfoForInstalledKernel(
  _ initial: BootInfo, installed: InstalledMeasuredKernel
) -> BootInfo {
  bootInfoForMeasuredKernel(
    initial, measured: installed.measured,
    virtualBase: installed.virtualBase, physicalBase: installed.physicalBase)
}
