private func armTypedInputExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  let stride = MemoryLayout<T>.stride
  guard buffer.count <= Int.max / stride else { return nil }
  return relocationExtent(UnsafeRawPointer(buffer.baseAddress), buffer.count * stride)
}

private func armMutableExtent(_ buffer: UnsafeMutableRawBufferPointer) -> Range<UInt>? {
  relocationExtent(UnsafeRawPointer(buffer.baseAddress), buffer.count)
}

private func armRawExtent(_ buffer: UnsafeRawBufferPointer) -> Range<UInt>? {
  relocationExtent(buffer.baseAddress, buffer.count)
}

private func armSeparate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

private func checkedScratchTotal(_ current: inout Int, _ bytes: Int) -> Bool {
  guard bytes >= 0, bytes <= Int.max - current else { return false }
  current += bytes
  return true
}

private func tableWordBytes(_ count: UInt32) -> Int? {
  let bytes = UInt64(count) * 8
  guard bytes <= UInt64(Int.max) else { return nil }
  return Int(bytes)
}

/// Scratch bytes needed by `applyArmImageBindings`.
///
/// The caller supplies one private scratch buffer. The implementation partitions
/// it in authenticated, import, runtime, dispatch and feature order, so the
/// per-table scratch ranges are disjoint by construction. Nil means overflow.
public func armImageBindingScratchByteCount(_ directory: LoaderDirectory) -> Int? {
  var total = 0
  guard let auth = tableWordBytes(directory[.authenticated].count),
    checkedScratchTotal(&total, auth),
    let imports = tableWordBytes(directory[.imports].count),
    checkedScratchTotal(&total, imports),
    let runtime = tableWordBytes(directory[.runtime].count),
    checkedScratchTotal(&total, runtime)
  else { return nil }
  guard checkedScratchTotal(&total, armDispatchScratchByteCount(directory)),
    checkedScratchTotal(&total, featureByteScratchCount(directory))
  else { return nil }
  return total
}

private func armBindingStorageIsValid(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedArmRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer,
  scratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  requiredScratch: Int
) -> Bool {
  guard ELFReader(bytes: file).u16(18) == ElfMachine.aarch64,
    let rollbackRequired = plainImageBindingRollbackByteCount(
      image, file: file, memoryBytes: UInt64(memory.count)),
    rollbackRequired <= UInt64(rollback.count), requiredScratch <= scratch.count
  else { return false }
  let memoryExtent = armMutableExtent(memory)
  let scratchExtent = armMutableExtent(scratch)
  let rollbackExtent = armMutableExtent(rollback)
  let fileExtent = armRawExtent(file)
  let sectionExtent = armRawExtent(section)
  let importExtent = armTypedInputExtent(importAddresses)
  let runtimeExtent = armTypedInputExtent(runtimeBindings)
  let trustedExtent = armRawExtent(trustedFeatures)
  return armSeparate(memoryExtent, scratchExtent) && armSeparate(memoryExtent, rollbackExtent)
    && armSeparate(scratchExtent, rollbackExtent)
    && armSeparate(memoryExtent, fileExtent) && armSeparate(memoryExtent, sectionExtent)
    && armSeparate(memoryExtent, importExtent) && armSeparate(memoryExtent, runtimeExtent)
    && armSeparate(memoryExtent, trustedExtent) && armSeparate(scratchExtent, fileExtent)
    && armSeparate(scratchExtent, sectionExtent) && armSeparate(scratchExtent, importExtent)
    && armSeparate(scratchExtent, runtimeExtent) && armSeparate(scratchExtent, trustedExtent)
    && armSeparate(rollbackExtent, fileExtent) && armSeparate(rollbackExtent, sectionExtent)
    && armSeparate(rollbackExtent, importExtent) && armSeparate(rollbackExtent, runtimeExtent)
    && armSeparate(rollbackExtent, trustedExtent)
}

/// Compose every AArch64 binding table in TLD1 order.
///
/// The caller has the same whole-image validation and trusted-resolution
/// duties as the individual AArch64 appliers. The signer must use the target
/// process IA key. `scratch` is one private buffer of at least
/// `armImageBindingScratchByteCount(directory)` bytes; partitioning gives each
/// table disjoint storage without exposing scratch-layout policy. Before the
/// first image write, exactly writable file-backed PT_LOAD bytes are copied to
/// `rollback`; any failure restores them before false is returned. Scratch,
/// signer state and provider state are not rolled back, and the caller must
/// discard a failed image. This does not create mappings, authorize execution
/// or seal RELRO.
@unsafe public func applyArmImageBindings<S: StoragePointerSigner, P: CPUFeatureByteProvider>(
  _ image: InspectedImage, directory: LoaderDirectory,
  file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, imageBase: UInt64,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedArmRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer, tlsBlockOffset: Int64,
  scratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  signer: inout S, provider: inout P
) -> Bool {
  guard let required = armImageBindingScratchByteCount(directory),
    armBindingStorageIsValid(
      image, file: file, section: section, memory: memory,
      importAddresses: importAddresses, runtimeBindings: runtimeBindings,
      trustedFeatures: trustedFeatures, scratch: scratch, rollback: rollback,
      requiredScratch: required),
    copyWritableRanges(image, file: file, memory: memory, rollback: rollback, restore: false)
  else { return false }

  func takeScratch(_ bytes: Int, from offset: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(rebasing: scratch[offset..<(offset + bytes)])
  }
  let authBytes = Int(directory[.authenticated].count) * 8
  let importBytes = Int(directory[.imports].count) * 8
  let runtimeBytes = Int(directory[.runtime].count) * 8
  let dispatchBytes = armDispatchScratchByteCount(directory)
  let featureBytes = featureByteScratchCount(directory)
  var offset = 0
  let authScratch = takeScratch(authBytes, from: offset)
  offset += authBytes
  let importScratch = takeScratch(importBytes, from: offset)
  offset += importBytes
  let runtimeScratch = takeScratch(runtimeBytes, from: offset)
  offset += runtimeBytes
  let dispatchScratch = takeScratch(dispatchBytes, from: offset)
  offset += dispatchBytes
  let featureScratch = takeScratch(featureBytes, from: offset)

  func applyAll() -> Bool {
    guard applyRelativeRelocations(
      directory, section: section, memory: memory, imageBase: imageBase),
      applyArmAuthenticatedRelocations(
        directory, section: section, memory: memory, imageBase: imageBase,
        scratch: authScratch, signer: &signer),
      applyArmImportBindings(
        directory, section: section, memory: memory, imageBase: imageBase,
        addresses: importAddresses, scratch: importScratch, signer: &signer),
      applyArmRuntimeBindings(
        directory, section: section, memory: memory, imageBase: imageBase,
        bindings: runtimeBindings, scratch: runtimeScratch, signer: &signer),
      applyArmDispatchSelections(
        directory, section: section, memory: memory, imageBase: imageBase,
        trustedFeatures: trustedFeatures, scratch: dispatchScratch, signer: &signer),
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

private func armProtectionStorageIsValid(
  file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedArmRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer,
  scratch: UnsafeMutableRawBufferPointer,
  exceptionScratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  protection: ImageProtectionPlanBuffers
) -> Bool {
  let memoryExtent = armMutableExtent(memory)
  let scratchExtent = armMutableExtent(scratch)
  let exceptionExtent = armMutableExtent(exceptionScratch)
  let rollbackExtent = armMutableExtent(rollback)
  let fileExtent = armRawExtent(file)
  let sectionExtent = armRawExtent(section)
  let importExtent = armTypedInputExtent(importAddresses)
  let runtimeExtent = armTypedInputExtent(runtimeBindings)
  let trustedExtent = armRawExtent(trustedFeatures)
  func separateFromImageState(_ extent: Range<UInt>?) -> Bool {
    armSeparate(extent, memoryExtent) && armSeparate(extent, scratchExtent)
      && armSeparate(extent, exceptionExtent) && armSeparate(extent, rollbackExtent)
      && armSeparate(extent, fileExtent)
      && armSeparate(extent, sectionExtent) && armSeparate(extent, importExtent)
      && armSeparate(extent, runtimeExtent) && armSeparate(extent, trustedExtent)
  }
  guard armSeparate(exceptionExtent, memoryExtent) && armSeparate(exceptionExtent, scratchExtent)
    && armSeparate(exceptionExtent, rollbackExtent) && armSeparate(exceptionExtent, fileExtent)
    && armSeparate(exceptionExtent, sectionExtent) && armSeparate(exceptionExtent, importExtent)
    && armSeparate(exceptionExtent, runtimeExtent) && armSeparate(exceptionExtent, trustedExtent)
  else { return false }
  return separateFromImageState(armTypedInputExtent(UnsafeBufferPointer(protection.sharingPlan)))
    && separateFromImageState(armTypedInputExtent(UnsafeBufferPointer(protection.relroPlan)))
    && separateFromImageState(armTypedInputExtent(UnsafeBufferPointer(protection.coverage)))
    && separateFromImageState(armTypedInputExtent(UnsafeBufferPointer(protection.output)))
}

/// Stage PT_LOAD bytes, then apply every AArch64 binding table.
///
/// This is the complete relocation/binding portion of section 7.2 for an
/// AArch64 image after authentication, CPU admission, placement, mapping
/// authority and the process IA-key signer have been established elsewhere.
/// `memory` is the exclusive private reservation indexed by image RVA. Binding
/// inputs have the meanings and trust requirements of `applyArmImageBindings`.
///
/// Storage and image geometry are validated before staging. If segment staging
/// fails, memory is unchanged. If binding fails, binding writes are rolled back
/// but staged file bytes may remain; the caller must discard the image and must
/// never execute or share it. Success does not create mappings, seal RELRO or
/// authorize execution.
///
/// A finalized user image must carry `.tirtrap` and paired unwind tables. They
/// are validated before staging in `exceptionScratch`, which must contain at
/// least `imageExceptionFrameScratchByteCount(image, file:)` bytes and be
/// disjoint from every image, staging, binding, rollback and protection buffer.
/// The validated tables are returned for the process owner to register with the
/// final load bias. Nil means installation failed or required tables
/// are absent or malformed. `protection.output` is valid only after a non-nil
/// return and describes the permissions the mapping owner must apply after all
/// loader writes and copy-on-write setup.
@unsafe public func installArmImageWithBindings<S: StoragePointerSigner, P: CPUFeatureByteProvider>(
  _ image: InspectedImage, directory: LoaderDirectory,
  file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation,
  imageRole: ImageLoadRole,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedArmRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer, tls: ImageTLSReservation,
  initializerContext: ImageInitializerContext,
  scratch: UnsafeMutableRawBufferPointer,
  exceptionScratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  protection: ImageProtectionPlanBuffers,
  signer: inout S, provider: inout P
) -> ImageLoadRegistration? {
  // Invariant: The caller of this unsafe entry point upholds armImageLoad's
  // buffer contract: every buffer stays valid, stable and exclusive as its role
  // requires for the call, and `memory` is the private reservation indexed by image RVA.
  unsafe armImageLoad(
    image, directory: directory, file: file, section: section, memory: memory,
    placement: placement, imageRole: imageRole, importAddresses: importAddresses,
    runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures, tls: tls,
    initializerContext: initializerContext, scratch: scratch,
    exceptionScratch: exceptionScratch, rollback: rollback, protection: protection,
    signer: &signer, provider: &provider, stageSegments: true)
}

/// Apply every AArch64 binding table to an image whose writable data is
/// already in place.
///
/// This is `installArmImageWithBindings` for a process whose copy of the
/// image lives in memory objects (section 7.2, last paragraph): `memory` is a
/// reservation-sized staging buffer that holds only the writable file-backed
/// PT_LOAD bytes, as the file has them, at their image offsets. Every check,
/// the protection plan and the returned registration are the same; no PT_LOAD
/// byte is copied into `memory`, so bytes outside the writable file-backed
/// ranges are neither read nor written. On nil, binding writes are rolled
/// back and `memory` holds what it held on entry.
@unsafe public func bindArmImageInPlace<S: StoragePointerSigner, P: CPUFeatureByteProvider>(
  _ image: InspectedImage, directory: LoaderDirectory,
  file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation,
  imageRole: ImageLoadRole,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedArmRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer, tls: ImageTLSReservation,
  initializerContext: ImageInitializerContext,
  scratch: UnsafeMutableRawBufferPointer,
  exceptionScratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  protection: ImageProtectionPlanBuffers,
  signer: inout S, provider: inout P
) -> ImageLoadRegistration? {
  // Invariant: The caller of this unsafe entry point upholds armImageLoad's
  // buffer contract: every buffer stays valid, stable and exclusive as its role
  // requires for the call, and `memory` is the writable-file staging image indexed by RVA.
  unsafe armImageLoad(
    image, directory: directory, file: file, section: section, memory: memory,
    placement: placement, imageRole: imageRole, importAddresses: importAddresses,
    runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures, tls: tls,
    initializerContext: initializerContext, scratch: scratch,
    exceptionScratch: exceptionScratch, rollback: rollback, protection: protection,
    signer: &signer, provider: &provider, stageSegments: false)
}

@unsafe private func armImageLoad<S: StoragePointerSigner, P: CPUFeatureByteProvider>(
  _ image: InspectedImage, directory: LoaderDirectory,
  file: UnsafeRawBufferPointer, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation,
  imageRole: ImageLoadRole,
  importAddresses: UnsafeBufferPointer<UInt64>,
  runtimeBindings: UnsafeBufferPointer<ResolvedArmRuntimeBinding>,
  trustedFeatures: UnsafeRawBufferPointer, tls: ImageTLSReservation,
  initializerContext: ImageInitializerContext,
  scratch: UnsafeMutableRawBufferPointer,
  exceptionScratch: UnsafeMutableRawBufferPointer,
  rollback: UnsafeMutableRawBufferPointer,
  protection: ImageProtectionPlanBuffers,
  signer: inout S, provider: inout P,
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
        image, file: file, machine: ElfMachine.aarch64, imageBase: imageBase,
        reservationBytes: memory.count)
    else { return nil }
    systemCallRange = range
  }
  guard imagePlacementReservationMatches(
    placement, image: image, file: file, machine: ElfMachine.aarch64,
    reservationBytes: memory.count),
    let required = armImageBindingScratchByteCount(directory),
    armBindingStorageIsValid(
      image, file: file, section: section, memory: memory,
      importAddresses: importAddresses, runtimeBindings: runtimeBindings,
      trustedFeatures: trustedFeatures, scratch: scratch, rollback: rollback,
      requiredScratch: required),
    imageTLSReservationMatches(tls, image: image, file: file),
    directory[.tls].count == 0 || tls.hasTemplate,
    armProtectionStorageIsValid(
      file: file, section: section, memory: memory, importAddresses: importAddresses,
      runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures,
      scratch: scratch, exceptionScratch: exceptionScratch,
      rollback: rollback, protection: protection),
    planImageLoadProtections(
      image, file: file, machine: ElfMachine.aarch64, reservationBytes: memory.count,
      sharingPlan: protection.sharingPlan, relroPlan: protection.relroPlan,
      coverage: protection.coverage, output: protection.output),
    let tables = inspectImageExceptionTables(
      image, file: file, machine: ElfMachine.aarch64, scratch: exceptionScratch),
    tables.trap != nil, tables.unwindIndex != nil,
    let initializers = inspectImageInitializers(
      image, file: file, machine: ElfMachine.aarch64, context: initializerContext),
    let gpuEntryCount = loaderGPUEntryCount(directory, section: section),
    !stageSegments || installImageSegments(image, file: file, memory: memory),
    applyArmImageBindings(
      image, directory: directory, file: file, section: section, memory: memory,
      imageBase: imageBase, importAddresses: importAddresses,
      runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures,
      tlsBlockOffset: tls.blockOffset, scratch: scratch, rollback: rollback,
      signer: &signer, provider: &provider)
  else { return nil }
  return ImageLoadRegistration(
    exceptionTables: tables, initializers: initializers, systemCallRange: systemCallRange,
    gpuEntryCount: gpuEntryCount)
}
