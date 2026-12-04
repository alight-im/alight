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

/// Re-inspect the exact measured kernel member and compute the reservation
/// it needs before placement. This performs no installation, writes nothing
/// and does not replace the signature/complete-installation validation in
/// `installMeasuredKernel`.
@unsafe public func measuredKernelGeometry(
  measured: MeasuredBootSet,
  archive: UnsafeRawBufferPointer,
  machine: UInt16
) -> MeasuredKernelGeometry? {
  guard let kernel = measured.bootSet.kernelBytes(in: archive),
    let image = inspectELF(
      kernel, target: machine, addressLimit: UInt64.max,
      finalized: false, requiresEntry: true, requiresLoaderRecords: true),
    var cursor = ImageLoadCursor(image, file: kernel, addressLimit: UInt64.max)
  else { return nil }
  let page = imagePage(machine)
  var end: UInt64 = 0
  var alignment = page
  while let segment = cursor.next() {
    guard segment.memoryBytes <= UInt64.max - segment.virtualAddress else { return nil }
    end = max(end, segment.virtualAddress + segment.memoryBytes)
    alignment = max(alignment, segment.alignment)
  }
  guard end != 0, end <= UInt64.max - (page - 1) else { return nil }
  return MeasuredKernelGeometry(
    bytes: (end + page - 1) & ~(page - 1), alignment: alignment, machine: machine)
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

/// Inspect, stage and relocate exactly the authenticated kernel member of a
/// measured boot set.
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
/// metadata records required by `installKernelImage`. All loader validation
/// and
/// relocation arithmetic complete before memory is written inside
/// `installKernelImage`; nil leaves the reservation unchanged.
///
/// This still does not create kernel page tables, establish architecture
/// entry registers, stop secondary CPUs or transfer control. Those are the
/// handoff composition's separate proofs.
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
  guard let kernel = measured.bootSet.kernelBytes(in: archive),
    let image = inspectELF(
      kernel, target: machine, addressLimit: UInt64(memory.count),
      finalized: false, requiresEntry: true, requiresLoaderRecords: true),
    let trainRange = image.notes.train,
    let targetRange = image.notes.target,
    trainRange.lowerBound >= 0, trainRange.upperBound <= kernel.count,
    targetRange.lowerBound >= 0, targetRange.upperBound <= kernel.count,
    trainNoteIsAdmitted(
      UnsafeRawBufferPointer(rebasing: kernel[trainRange]), profile: 3, current: currentTrain),
    architectureBaselineSupported,
    targetFeatureSetIsSupported(
      UnsafeRawBufferPointer(rebasing: kernel[targetRange]), machine: machine,
      trustedFeatures: trustedFeatures),
    targetSVecIsAdmitted(
      UnsafeRawBufferPointer(rebasing: kernel[targetRange]), machine: machine,
      processVScale: processVScale),
    kernelAdmission(kernel, image.notes),
    let entry = installKernelImage(
      image, file: kernel, memory: memory,
      virtualBase: virtualBase, physicalBase: physicalBase)
  else { return nil }
  return InstalledMeasuredKernel(
    measured: measured, entryPhysical: entry,
    virtualBase: virtualBase, physicalBase: physicalBase, machine: machine,
    reservationBytes: UInt64(memory.count))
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
