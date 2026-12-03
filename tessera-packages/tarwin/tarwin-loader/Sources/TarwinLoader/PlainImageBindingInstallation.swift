private func typedInputExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  let stride = MemoryLayout<T>.stride
  guard buffer.count <= Int.max / stride else { return nil }
  return relocationExtent(
    UnsafeRawPointer(buffer.baseAddress), buffer.count * stride)
}

private func mutableInputExtent(_ buffer: UnsafeMutableRawBufferPointer) -> Range<UInt>? {
  relocationExtent(UnsafeRawPointer(buffer.baseAddress), buffer.count)
}

private func rawInputExtent(_ buffer: UnsafeRawBufferPointer) -> Range<UInt>? {
  relocationExtent(buffer.baseAddress, buffer.count)
}

private func extentsSeparate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

private func mutableExtentsDisjoint(
  memory: Range<UInt>?, dispatch: Range<UInt>?, feature: Range<UInt>?, rollback: Range<UInt>?,
  file: Range<UInt>?, section: Range<UInt>?, imports: Range<UInt>?,
  runtime: Range<UInt>?, trusted: Range<UInt>?
) -> Bool {
  guard extentsSeparate(memory, dispatch), extentsSeparate(memory, feature),
    extentsSeparate(memory, rollback), extentsSeparate(dispatch, feature),
    extentsSeparate(dispatch, rollback), extentsSeparate(feature, rollback)
  else { return false }
  return extentsSeparate(memory, file) && extentsSeparate(memory, section)
    && extentsSeparate(memory, imports) && extentsSeparate(memory, runtime)
    && extentsSeparate(memory, trusted) && extentsSeparate(dispatch, file)
    && extentsSeparate(dispatch, section) && extentsSeparate(dispatch, imports)
    && extentsSeparate(dispatch, runtime) && extentsSeparate(dispatch, trusted)
    && extentsSeparate(feature, file) && extentsSeparate(feature, section)
    && extentsSeparate(feature, imports) && extentsSeparate(feature, runtime)
    && extentsSeparate(feature, trusted) && extentsSeparate(rollback, file)
    && extentsSeparate(rollback, section) && extentsSeparate(rollback, imports)
    && extentsSeparate(rollback, runtime) && extentsSeparate(rollback, trusted)
}

/// Visit each writable file-backed PT_LOAD byte range in program-header order.
///
/// The offsets are image RVAs in the staged reservation. `scratchOffset` is the
/// tightly packed offset at which the caller stores that range's rollback copy.
/// Complete segment geometry is revalidated on every traversal; no range is
/// exposed from a malformed image.
func visitWritableFileRanges(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, memoryBytes: UInt64,
  _ body: (UInt64, UInt64, UInt64) -> Bool
) -> Bool {
  let headers = image.programHeaders
  guard file.count >= 64, headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0
  else { return false }
  let reader = ELFReader(bytes: file)
  let machine = reader.u16(18)
  guard machine == ElfMachine.x64 || machine == ElfMachine.rv64 || machine == ElfMachine.aarch64
  else { return false }
  var order = LoadOrder(afterLastPage: 0, seen: false)
  var scratchOffset: UInt64 = 0
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let segment = LoadSegment(
      fileOffset: reader.u64(at + 8), fileBytes: reader.u64(at + 32),
      virtualAddress: reader.u64(at + 16), memoryBytes: reader.u64(at + 40),
      alignment: reader.u64(at + 48), flags: reader.u32(at + 4))
    guard order.append(segment, machine, UInt64(file.count), memoryBytes) else { return false }
    if segment.flags & 2 != 0, segment.fileBytes != 0 {
      guard body(segment.virtualAddress, segment.fileBytes, scratchOffset),
        segment.fileBytes <= UInt64.max - scratchOffset
      else { return false }
      scratchOffset += segment.fileBytes
    }
  }
  return order.seen
}

/// Number of rollback bytes required by `applyPlainImageBindings`.
///
/// Only writable file-backed PT_LOAD bytes can be changed by validated loader
/// records. Those bytes are tightly packed in caller-supplied rollback storage
/// in program-header order. Nil means the image geometry is malformed or the
/// byte count overflows.
public func plainImageBindingRollbackByteCount(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, memoryBytes: UInt64
) -> UInt64? {
  var total: UInt64 = 0
  let valid = visitWritableFileRanges(
    image, file: file, memoryBytes: memoryBytes
  ) { _, bytes, _ in
    guard bytes <= UInt64.max - total else { return false }
    total += bytes
    return true
  }
  return valid ? total : nil
}

func copyWritableRanges(
  _ image: InspectedImage, file: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, rollback: UnsafeMutableRawBufferPointer,
  restore: Bool
) -> Bool {
  visitWritableFileRanges(image, file: file, memoryBytes: UInt64(memory.count)) {
    address, count, scratchOffset in
    guard count <= UInt64(Int.max), address <= UInt64(Int.max), scratchOffset <= UInt64(Int.max)
    else { return false }
    let bytes = Int(count), memoryAt = Int(address), rollbackAt = Int(scratchOffset)
    guard imageContains(UInt64(memory.count), address, count),
      imageContains(UInt64(rollback.count), scratchOffset, count)
    else { return false }
    if restore {
      for i in 0..<bytes { memory[memoryAt + i] = rollback[rollbackAt + i] }
    } else {
      for i in 0..<bytes { rollback[rollbackAt + i] = memory[memoryAt + i] }
    }
    return true
  }
}

private func plainBindingStorageIsValid(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, machine: UInt16,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer,
  dispatchScratch: UnsafeMutableRawBufferPointer,
  featureScratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer
) -> Bool {
  guard machine == ElfMachine.x64 || machine == ElfMachine.rv64,
    file.count >= 64, machine == ELFReader(bytes: file).u16(18),
    let required = plainImageBindingRollbackByteCount(
      image, file: file, memoryBytes: UInt64(memory.count)),
    required <= UInt64(rollback.count),
    mutableExtentsDisjoint(
      memory: mutableInputExtent(memory), dispatch: mutableInputExtent(dispatchScratch),
      feature: mutableInputExtent(featureScratch), rollback: mutableInputExtent(rollback),
      file: rawInputExtent(file), section: rawInputExtent(section),
      imports: typedInputExtent(importAddresses), runtime: typedInputExtent(runtimeBindings),
      trusted: rawInputExtent(trustedFeatures))
  else { return false }
  return true
}

/// Apply every plain x64/RV64 binding table in TLD1 order.
///
/// This composes the already-validated relocation, import, runtime, dispatch,
/// TLS and feature appliers for one staged private image. It does not resolve
/// imports or runtime entries, establish the process TLS layout or inspect a
/// CPU; those trusted inputs are caller-established exactly as in the
/// individual appliers. AArch64 is refused because its code pointers require
/// process-key signing interfaces.
///
/// `image`, `file`, `section` and `directory` must describe the same immutable
/// artifact. `memory` is the exclusive staged reservation indexed by image RVA.
/// The rollback buffer must contain at least
/// `plainImageBindingRollbackByteCount(image, file:memoryBytes:)` bytes. Before
/// the first binding write the function snapshots exactly the writable
/// file-backed PT_LOAD bytes that validated loader records may mutate. If any
/// table fails, those bytes are restored before returning false; scratch and
/// the provider's private state are not rolled back. The caller must still
/// discard a failed image. All mutable buffers and input snapshots must be
/// disjoint, preventing resolver/provider state from being corrupted by the
/// loader's own writes.
public func applyPlainImageBindings<P: CPUFeatureByteProvider>(
  _ image: InspectedImage, directory: LoaderDirectory,
  file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, imageBase: UInt64, machine: UInt16,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer, tlsBlockOffset: Int64,
  dispatchScratch: UnsafeMutableRawBufferPointer,
  featureScratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  provider: inout P
) -> Bool {
  guard plainBindingStorageIsValid(
    image, file: file, section: section, memory: memory, machine: machine,
    importAddresses: importAddresses, runtimeBindings: runtimeBindings,
    trustedFeatures: trustedFeatures, dispatchScratch: dispatchScratch,
    featureScratch: featureScratch, rollback: rollback)
  else { return false }
  guard copyWritableRanges(
    image, file: file, memory: memory, rollback: rollback, restore: false)
  else { return false }

  func applyAll() -> Bool {
    guard applyRelativeRelocations(
      directory, section: section, memory: memory, imageBase: imageBase),
      applyPlainAuthenticatedRelocations(
        directory, section: section, memory: memory, imageBase: imageBase, machine: machine),
      applyPlainImportBindings(
        directory, section: section, memory: memory, machine: machine,
        addresses: importAddresses),
      applyPlainRuntimeBindings(
        directory, section: section, memory: memory, machine: machine,
        bindings: runtimeBindings),
      applyPlainDispatchSelections(
        directory, section: section, memory: memory, imageBase: imageBase, machine: machine,
        trustedFeatures: trustedFeatures, scratch: dispatchScratch),
      applyTLSOffsets(
        directory, section: section, memory: memory, blockOffset: tlsBlockOffset),
      applyCPUFeatureBytes(
        directory, section: section, memory: memory, scratch: featureScratch,
        provider: &provider)
    else { return false }
    return true
  }

  if applyAll() { return true }
  _ = copyWritableRanges(image, file: file, memory: memory, rollback: rollback, restore: true)
  return false
}

private func plainProtectionStorageIsValid(
  file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer,
  dispatchScratch: UnsafeMutableRawBufferPointer,
  featureScratch: UnsafeMutableRawBufferPointer,
  exceptionScratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  protection: ImageProtectionPlanBuffers
) -> Bool {
  let memoryExtent = mutableInputExtent(memory)
  let dispatchExtent = mutableInputExtent(dispatchScratch)
  let featureExtent = mutableInputExtent(featureScratch)
  let exceptionExtent = mutableInputExtent(exceptionScratch)
  let rollbackExtent = mutableInputExtent(rollback)
  let fileExtent = rawInputExtent(file)
  let sectionExtent = rawInputExtent(section)
  let importExtent = typedInputExtent(importAddresses)
  let runtimeExtent = typedInputExtent(runtimeBindings)
  let trustedExtent = rawInputExtent(trustedFeatures)
  func separateFromImageState(_ extent: Range<UInt>?) -> Bool {
    extentsSeparate(extent, memoryExtent) && extentsSeparate(extent, dispatchExtent)
      && extentsSeparate(extent, featureExtent) && extentsSeparate(extent, exceptionExtent)
      && extentsSeparate(extent, rollbackExtent)
      && extentsSeparate(extent, fileExtent) && extentsSeparate(extent, sectionExtent)
      && extentsSeparate(extent, importExtent) && extentsSeparate(extent, runtimeExtent)
      && extentsSeparate(extent, trustedExtent)
  }
  guard extentsSeparate(exceptionExtent, memoryExtent)
    && extentsSeparate(exceptionExtent, dispatchExtent)
    && extentsSeparate(exceptionExtent, featureExtent)
    && extentsSeparate(exceptionExtent, rollbackExtent)
    && extentsSeparate(exceptionExtent, fileExtent)
    && extentsSeparate(exceptionExtent, sectionExtent)
    && extentsSeparate(exceptionExtent, importExtent)
    && extentsSeparate(exceptionExtent, runtimeExtent)
    && extentsSeparate(exceptionExtent, trustedExtent)
  else { return false }
  return separateFromImageState(typedInputExtent(UnsafeBufferPointer(protection.sharingPlan)))
    && separateFromImageState(typedInputExtent(UnsafeBufferPointer(protection.relroPlan)))
    && separateFromImageState(typedInputExtent(UnsafeBufferPointer(protection.coverage)))
    && separateFromImageState(typedInputExtent(UnsafeBufferPointer(protection.output)))
}

/// Stage PT_LOAD bytes, then apply every plain x64/RV64 binding table.
///
/// This is the complete relocation/binding portion of section 7.2 for a plain
/// x64 or RV64 image after authentication, CPU admission, placement and mapping
/// authority have been established elsewhere. `memory` is the exclusive private
/// reservation indexed by image RVA. All binding inputs have the meanings and
/// trust requirements of `applyPlainImageBindings`.
///
/// Storage and image geometry are validated before staging. `exceptionScratch`
/// must contain at least `imageExceptionFrameScratchByteCount(image, file:)`
/// bytes and be disjoint from every image, staging, binding, rollback and
/// protection buffer. If segment staging fails, memory is unchanged. If
/// binding fails, binding writes are rolled back but the staged file bytes may
/// remain; the caller must discard the image and must never execute or share
/// it. Success still does not create page mappings, seal RELRO or authorize
/// execution.
public func installPlainImageWithBindings<P: CPUFeatureByteProvider>(
  _ image: InspectedImage, directory: LoaderDirectory,
  file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation, machine: UInt16,
  imageRole: ImageLoadRole,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer, tls: ImageTLSReservation,
  initializerContext: ImageInitializerContext,
  dispatchScratch: UnsafeMutableRawBufferPointer,
  featureScratch: UnsafeMutableRawBufferPointer,
  exceptionScratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  protection: ImageProtectionPlanBuffers,
  provider: inout P
) -> ImageLoadRegistration? {
  plainImageLoad(
    image, directory: directory, file: file, section: section, memory: memory,
    placement: placement, machine: machine, imageRole: imageRole,
    importAddresses: importAddresses, runtimeBindings: runtimeBindings,
    trustedFeatures: trustedFeatures, tls: tls, initializerContext: initializerContext,
    dispatchScratch: dispatchScratch, featureScratch: featureScratch,
    exceptionScratch: exceptionScratch, rollback: rollback, protection: protection,
    provider: &provider, stageSegments: true)
}

/// Apply every plain x64/RV64 binding table to an image whose writable data
/// is already in place.
///
/// This is `installPlainImageWithBindings` for a process whose copy of the
/// image is not a private buffer the loader fills: the image's data lives in
/// memory objects (section 7.2, last paragraph), and `memory` is a
/// reservation-sized staging buffer that holds only the writable file-backed
/// PT_LOAD bytes, as the file has them, at their image offsets. Every check,
/// the protection plan and the returned registration are the same; the one
/// difference is that no PT_LOAD byte is copied into `memory`, so bytes
/// outside the writable file-backed ranges are neither read nor written. The
/// writable bytes end as the full installation leaves them. On nil, binding
/// writes are rolled back and `memory` holds what it held on entry.
public func bindPlainImageInPlace<P: CPUFeatureByteProvider>(
  _ image: InspectedImage, directory: LoaderDirectory,
  file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation, machine: UInt16,
  imageRole: ImageLoadRole,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer, tls: ImageTLSReservation,
  initializerContext: ImageInitializerContext,
  dispatchScratch: UnsafeMutableRawBufferPointer,
  featureScratch: UnsafeMutableRawBufferPointer,
  exceptionScratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  protection: ImageProtectionPlanBuffers,
  provider: inout P
) -> ImageLoadRegistration? {
  plainImageLoad(
    image, directory: directory, file: file, section: section, memory: memory,
    placement: placement, machine: machine, imageRole: imageRole,
    importAddresses: importAddresses, runtimeBindings: runtimeBindings,
    trustedFeatures: trustedFeatures, tls: tls, initializerContext: initializerContext,
    dispatchScratch: dispatchScratch, featureScratch: featureScratch,
    exceptionScratch: exceptionScratch, rollback: rollback, protection: protection,
    provider: &provider, stageSegments: false)
}

private func plainImageLoad<P: CPUFeatureByteProvider>(
  _ image: InspectedImage, directory: LoaderDirectory,
  file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation, machine: UInt16,
  imageRole: ImageLoadRole,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer, tls: ImageTLSReservation,
  initializerContext: ImageInitializerContext,
  dispatchScratch: UnsafeMutableRawBufferPointer,
  featureScratch: UnsafeMutableRawBufferPointer,
  exceptionScratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  protection: ImageProtectionPlanBuffers,
  provider: inout P,
  stageSegments: Bool
) -> ImageLoadRegistration? {
  let imageBase = placement.range.lowerBound
  let systemCallRange: Range<UInt64>?
  switch imageRole {
  case .ordinary:
    systemCallRange = nil
  case .libTessera:
    guard
      let range = libTesseraSystemCallRange(
        image, file: file, machine: machine, imageBase: imageBase,
        reservationBytes: memory.count)
    else { return nil }
    systemCallRange = range
  }
  guard imagePlacementReservationMatches(
    placement, image: image, file: file, machine: machine, reservationBytes: memory.count),
    plainBindingStorageIsValid(
    image, file: file, section: section, memory: memory, machine: machine,
    importAddresses: importAddresses, runtimeBindings: runtimeBindings,
    trustedFeatures: trustedFeatures, dispatchScratch: dispatchScratch,
    featureScratch: featureScratch, rollback: rollback),
    imageTLSReservationMatches(tls, image: image, file: file),
    directory[.tls].count == 0 || tls.hasTemplate,
    plainProtectionStorageIsValid(
      file: file, section: section, memory: memory, importAddresses: importAddresses,
      runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures,
      dispatchScratch: dispatchScratch, featureScratch: featureScratch,
      exceptionScratch: exceptionScratch, rollback: rollback, protection: protection),
    planImageLoadProtections(
      image, file: file, machine: machine, reservationBytes: memory.count,
      sharingPlan: protection.sharingPlan, relroPlan: protection.relroPlan,
      coverage: protection.coverage, output: protection.output),
    let tables = inspectImageExceptionTables(
      image, file: file, machine: machine, scratch: exceptionScratch),
    tables.trap != nil, tables.unwindIndex != nil,
    let initializers = inspectImageInitializers(
      image, file: file, machine: machine, context: initializerContext),
    let gpuEntryCount = loaderGPUEntryCount(directory, section: section),
    !stageSegments || installImageSegments(image, file: file, memory: memory),
    applyPlainImageBindings(
      image, directory: directory, file: file, section: section, memory: memory,
      imageBase: imageBase, machine: machine, importAddresses: importAddresses,
      runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures,
      tlsBlockOffset: tls.blockOffset, dispatchScratch: dispatchScratch,
      featureScratch: featureScratch, rollback: rollback, provider: &provider)
  else { return nil }
  return ImageLoadRegistration(
    exceptionTables: tables, initializers: initializers, systemCallRange: systemCallRange,
    gpuEntryCount: gpuEntryCount)
}
