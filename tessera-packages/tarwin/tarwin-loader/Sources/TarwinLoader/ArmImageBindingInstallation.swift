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
  guard ELFReader(bytes: file).u16(18) == ElfMachine.aarch64,
    let required = armImageBindingScratchByteCount(directory), required <= scratch.count,
    let rollbackRequired = plainImageBindingRollbackByteCount(
      image, file: file, memoryBytes: UInt64(memory.count)),
    rollbackRequired <= UInt64(rollback.count)
  else { return false }
  let memoryExtent = armMutableExtent(memory)
  let scratchExtent = armMutableExtent(scratch)
  let rollbackExtent = armMutableExtent(rollback)
  let fileExtent = armRawExtent(file)
  let sectionExtent = armRawExtent(section)
  let importExtent = armTypedInputExtent(importAddresses)
  let runtimeExtent = armTypedInputExtent(runtimeBindings)
  let trustedExtent = armRawExtent(trustedFeatures)
  guard armSeparate(memoryExtent, scratchExtent), armSeparate(memoryExtent, rollbackExtent),
    armSeparate(scratchExtent, rollbackExtent),
    armSeparate(memoryExtent, fileExtent), armSeparate(memoryExtent, sectionExtent),
    armSeparate(memoryExtent, importExtent), armSeparate(memoryExtent, runtimeExtent),
    armSeparate(memoryExtent, trustedExtent), armSeparate(scratchExtent, fileExtent),
    armSeparate(scratchExtent, sectionExtent), armSeparate(scratchExtent, importExtent),
    armSeparate(scratchExtent, runtimeExtent), armSeparate(scratchExtent, trustedExtent),
    armSeparate(rollbackExtent, fileExtent), armSeparate(rollbackExtent, sectionExtent),
    armSeparate(rollbackExtent, importExtent), armSeparate(rollbackExtent, runtimeExtent),
    armSeparate(rollbackExtent, trustedExtent),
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
