import KCore
import Tarboot
import TarwinBoot
import TarwinUpdate

// Tarwin §29.3 steps 2 and 3: the kernel image of the boot set a soft reboot
// enters. A boot through firmware has `tarboot` admit the kernel image and
// install it; a soft reboot has no `tarboot`, so the running kernel does both
// with `tarboot`'s own operations: the image is admitted while the system
// still runs (step 2, "verifies it") and installed at a fresh physical and
// virtual base after the processors are parked (step 3). Nothing allocates.

/// Why a boot set's kernel image is not one a soft reboot may enter.
public enum SoftRebootKernelRefusal: Equatable, Sendable {
  /// The boot set names no stored kernel member.
  case noKernel
  /// The member is not a kernel image for this machine's architecture.
  case image
  /// The image was built for another train or has expired (`TIR-RT-0402`,
  /// `TIR-RT-0400`).
  case train
  /// The image needs a CPU feature or vector scale this machine lacks.
  case target
  /// The image's own signature does not verify, or is not by the class of
  /// signer that signed the boot set (`TIR-RT-0401`).
  case signature
}

/// The machine as a kernel image is admitted to it: what `tarboot` observed
/// of the processors at boot, which the running kernel still knows.
public struct SoftRebootProcessor {
  /// ELF machine of the running kernel.
  public let machine: UInt16
  /// The CPU features every processor has, in the wire feature-set encoding.
  public let trustedFeatures: UnsafeRawBufferPointer
  /// Whether the architecture's baseline requirements without a feature
  /// name hold.
  public let baselineSupported: Bool
  /// The fixed vector scale processes run at, where the architecture has one.
  public let processVScale: UInt8?

  public init(
    machine: UInt16, trustedFeatures: UnsafeRawBufferPointer, baselineSupported: Bool,
    processVScale: UInt8?
  ) {
    self.machine = machine
    self.trustedFeatures = trustedFeatures
    self.baselineSupported = baselineSupported
    self.processVScale = processVScale
  }
}

/// A kernel image that was admitted, and what installing it needs. Made only
/// by `admitSoftRebootKernel`.
public struct AdmittedSoftRebootKernel {
  /// The boot set the image was admitted in: the reserved copy.
  let bootSet: UnsafeRawBufferPointer
  /// Where the image is in the boot set.
  public let member: BootSetKernelImage
  public let machine: UInt16
  /// Bytes of memory the installed image occupies, a whole number of pages.
  public let bytes: UInt64
  /// The strictest alignment of its segments.
  public let alignment: UInt64

  /// The image's file bytes.
  public var file: UnsafeRawBufferPointer {
    UnsafeRawBufferPointer(rebasing: bootSet[member.offset..<(member.offset + member.size)])
  }
}

public enum SoftRebootKernelAdmission {
  case admitted(AdmittedSoftRebootKernel)
  case refused(SoftRebootKernelRefusal)
}

/// Admit the kernel image of `bootSet` as `tarboot` admits one before it
/// installs it. `bootSet` is the copy in reserved memory, authenticated
/// against its detached signature; `train` is the train the boot set is of,
/// which the image must be built for. `signature` is the image-policy
/// boundary (decision BO-052): it authenticates the image's own signature
/// note over the same bytes and answers whether its signer is of the class
/// that signed the boot set; `PlatformTrainAuthority.kernelImageAdmitted` is
/// the platform's.
///
/// Nothing is written. Every check `installMeasuredKernel` makes around the
/// installation is made here, in the same order, so an image this admits is
/// one `tarboot` would have installed from the same slot on this machine.
public func admitSoftRebootKernel(
  bootSet: UnsafeRawBufferPointer, train: TarwinTrainVersion, processor: SoftRebootProcessor,
  signature: (UnsafeRawBufferPointer, ImageNotes) -> Bool
) -> SoftRebootKernelAdmission {
  guard let member = kernelImage(ofBootSet: bootSet) else { return .refused(.noKernel) }
  let kernel = UnsafeRawBufferPointer(
    rebasing: bootSet[member.offset..<(member.offset + member.size)])
  let page = imagePage(processor.machine)
  guard page != 0,
    let image = inspectELF(
      kernel, target: processor.machine, addressLimit: UInt64.max, finalized: false,
      requiresEntry: true, requiresLoaderRecords: true),
    var cursor = ImageLoadCursor(image, file: kernel, addressLimit: UInt64.max)
  else { return .refused(.image) }
  var end: UInt64 = 0
  var alignment = page
  while let segment = cursor.next() {
    guard segment.memoryBytes <= UInt64.max - segment.virtualAddress else {
      return .refused(.image)
    }
    end = max(end, segment.virtualAddress + segment.memoryBytes)
    alignment = max(alignment, segment.alignment)
  }
  guard end != 0, end <= KernelPositions.imageByteLimit,
    let trainNote = image.notes.train, let targetNote = image.notes.target,
    trainNote.lowerBound >= 0, trainNote.upperBound <= kernel.count,
    targetNote.lowerBound >= 0, targetNote.upperBound <= kernel.count
  else { return .refused(.image) }
  guard let current = LoaderTrainVersion(year: train.year, month: train.month, week: train.week),
    trainNoteIsAdmitted(
      UnsafeRawBufferPointer(rebasing: kernel[trainNote]), profile: 3, current: current)
  else { return .refused(.train) }
  let target = UnsafeRawBufferPointer(rebasing: kernel[targetNote])
  guard processor.baselineSupported,
    targetFeatureSetIsSupported(
      target, machine: processor.machine, trustedFeatures: processor.trustedFeatures),
    targetSVecIsAdmitted(
      target, machine: processor.machine, processVScale: processor.processVScale)
  else { return .refused(.target) }
  guard signature(kernel, image.notes) else { return .refused(.signature) }
  return .admitted(
    AdmittedSoftRebootKernel(
      bootSet: bootSet, member: member, machine: processor.machine,
      bytes: (end + page - 1) & ~(page - 1), alignment: alignment))
}

/// The admission for a platform of the soft-reboot sequence: `signed` is the
/// authority's answer for the image's bytes, as
/// `SoftRebootPlatform.admitKernelImage` receives it.
public func admitSoftRebootKernel(
  bootSet: UnsafeRawBufferPointer, train: TarwinTrainVersion, processor: SoftRebootProcessor,
  signed: (UnsafeRawBufferPointer) -> Bool
) -> SoftRebootKernelAdmission {
  admitSoftRebootKernel(bootSet: bootSet, train: train, processor: processor) { kernel, _ in
    signed(kernel)
  }
}

/// Where a soft reboot installed the next kernel.
public struct PlacedSoftRebootKernel: Equatable, Sendable {
  /// The memory the image occupies.
  public let physical: PhysicalExtent
  /// The address the image was relocated to run at: `kernelVirtual` of the
  /// boot information block.
  public let virtualBase: UInt64
  /// Physical address of the entry point.
  public let entry: UInt64

  /// The entry point's offset in the placed image, as `SoftRebootJump` takes
  /// it.
  public var entryOffset: UInt64 { entry - physical.base }
}

/// Install an admitted kernel image in the kernel space of `layout`, as
/// `tarboot` installs one in its reservation: its segments staged and its
/// relative relocations applied for the virtual base it will run at.
///
/// `physicalWord` and `virtualWord` are two fresh entropy words. The first
/// picks the physical base among the aligned positions of the kernel space
/// that hold the image; the second picks the virtual base among the 2^18
/// positions of the architecture's kernel (§7.6), the set `tarboot` draws
/// from, so a soft-rebooted kernel is as hard to locate as a booted one.
///
/// `bootSet` must be the reserved copy the image was admitted in. Nil when it
/// is not, when the image does not fit the kernel space, or when the
/// installer refuses it; the kernel space is then to be taken as holding
/// nothing.
public func placeSoftRebootKernel<Memory: SoftRebootPhysicalMemory>(
  _ admitted: AdmittedSoftRebootKernel, bootSet: UnsafeRawBufferPointer,
  layout: SoftRebootLayout, memory: Memory, physicalWord: UInt64, virtualWord: UInt64
) -> PlacedSoftRebootKernel? {
  guard bootSet.baseAddress == admitted.bootSet.baseAddress,
    bootSet.count == admitted.bootSet.count,
    let positions = KernelPositions(machine: admitted.machine),
    let virtualBase = positions.base(
      bytes: admitted.bytes, alignment: admitted.alignment, word: virtualWord),
    let physical = layout.placingKernel(
      size: admitted.bytes, alignment: admitted.alignment, slide: physicalWord),
    let target = memory.bytes(physical)
  else { return nil }
  let kernel = admitted.file
  // The copy was verified and nothing but this kernel writes reserved
  // memory; the installer still reads the image's structure again rather
  // than trusting offsets kept from the admission.
  guard
    let image = inspectELF(
      kernel, target: admitted.machine, addressLimit: UInt64(target.count), finalized: false,
      requiresEntry: true, requiresLoaderRecords: true)
  else { return nil }
  // What the image does not load reads as zero, whatever the range held.
  target.initializeMemory(as: UInt8.self, repeating: 0)
  guard
    let entry = installKernelImage(
      image, file: kernel, memory: target, virtualBase: virtualBase,
      physicalBase: physical.base),
    entry >= physical.base, entry - physical.base < physical.length
  else {
    target.initializeMemory(as: UInt8.self, repeating: 0)
    return nil
  }
  return PlacedSoftRebootKernel(physical: physical, virtualBase: virtualBase, entry: entry)
}

/// Whether the memory at `physical` holds the code of the boot set's kernel
/// image as an installation leaves it: every executable segment of the image,
/// byte for byte, at its place. Code is never relocated and a kernel never
/// writes it, so a kernel can make this check of itself at any time after it
/// was entered; data is not compared, since relocation and the kernel's own
/// stores change it. False when the member is not a kernel image for
/// `machine`, has no executable segment, or any of it is outside `memory`.
public func installedKernelCodeMatches<Memory: SoftRebootPhysicalMemory>(
  bootSet: UnsafeRawBufferPointer, machine: UInt16, physical: UInt64, memory: Memory
) -> PhysicalExtent? {
  guard let member = kernelImage(ofBootSet: bootSet) else { return nil }
  let kernel = UnsafeRawBufferPointer(
    rebasing: bootSet[member.offset..<(member.offset + member.size)])
  let page = imagePage(machine)
  guard page != 0, physical & (page - 1) == 0,
    let image = inspectELF(
      kernel, target: machine, addressLimit: UInt64.max, finalized: false, requiresEntry: true,
      requiresLoaderRecords: true),
    var cursor = ImageLoadCursor(image, file: kernel, addressLimit: UInt64.max)
  else { return nil }
  var end: UInt64 = 0
  var compared = false
  while let segment = cursor.next() {
    guard segment.memoryBytes <= UInt64.max - segment.virtualAddress else { return nil }
    end = max(end, segment.virtualAddress + segment.memoryBytes)
    guard segment.flags & 1 != 0, segment.fileBytes != 0 else { continue }
    guard segment.virtualAddress <= UInt64.max - physical,
      segment.fileBytes <= UInt64(kernel.count),
      segment.fileOffset <= UInt64(kernel.count) - segment.fileBytes,
      let running = memory.bytes(
        PhysicalExtent(base: physical + segment.virtualAddress, length: segment.fileBytes))
    else { return nil }
    let from = Int(segment.fileOffset)
    for i in 0..<Int(segment.fileBytes) where running[i] != kernel[from + i] { return nil }
    compared = true
  }
  guard compared, end <= UInt64.max - (page - 1) else { return nil }
  return PhysicalExtent(base: physical, length: (end + page - 1) & ~(page - 1))
}
