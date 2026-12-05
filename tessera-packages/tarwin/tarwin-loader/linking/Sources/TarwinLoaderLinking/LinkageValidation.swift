import TarwinLoader

private func little16(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt16 {
  UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self))
}

private func little32(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
  UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))
}

private func little64(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
  UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self))
}

private func validationExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard bytes >= 0 else { return nil }
  if bytes == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

private func validationRawExtent(_ buffer: UnsafeRawBufferPointer) -> Range<UInt>? {
  validationExtent(buffer.baseAddress, buffer.count)
}

private func validationScratchExtent(
  _ buffer: UnsafeMutableBufferPointer<LoaderWriteDestination>
) -> Range<UInt>? {
  guard buffer.count <= Int.max / MemoryLayout<LoaderWriteDestination>.stride else { return nil }
  return validationExtent(
    UnsafeRawPointer(buffer.baseAddress), buffer.count * MemoryLayout<LoaderWriteDestination>.stride)
}

/// An admitted image whose loader records have been tied back to the same
/// immutable file and whose complete relocation write set has been proved
/// disjoint, inside the reservation and inside file-backed writable data.
///
/// The proof is deliberately a value: the binding wrappers below cannot be
/// called with only a directory and a scratch buffer whose validation status
/// is a comment. The caller still supplies the `InspectedImage` produced by
/// section 7.2 steps 1 and 2 for `file`; this type proves the linkage half of
/// the contract, not signature, train or CPU admission.
public struct LinkValidatedImage {
  public let image: InspectedImage
  public let file: UnsafeRawBufferPointer
  public let directory: LoaderDirectory
  /// The exact `.tirload` bytes (not a whole-file range) that produced
  /// `directory`.
  public let section: UnsafeRawBufferPointer
  public let machine: UInt16
  public let reservationBytes: UInt64

  /// The dependency-planning view of this image. `name` is pinned immutable
  /// module-name evidence owned by the caller.
  public func moduleImage(named name: UnsafeRawBufferPointer, alreadyLoaded: Bool = false)
    -> LinkModuleImage
  {
    LinkModuleImage(
      name: name, directory: directory, section: section, alreadyLoaded: alreadyLoaded)
  }
}

/// Exact write-set scratch entries needed to validate a directory against a
/// reservation. Nil means the directory or section is malformed.
public func linkValidationWriteEntryCount(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer, reservationBytes: UInt64
) -> Int? {
  loaderWriteSetEntryCount(directory, section: section, imageSize: reservationBytes)
}

private func writableFileBacked(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, start: UInt64, bytes: UInt64
) -> Bool {
  let headers = image.programHeaders
  guard headers.lowerBound >= 0, headers.upperBound <= file.count, headers.count % 56 == 0
  else { return false }
  for header in stride(from: headers.lowerBound, to: headers.upperBound, by: 56) {
    guard little32(file, header) == 1 else { continue }
    // IMAGE-WIRE's relocation data is in a readable, writable, non-executable
    // PT_LOAD. BSS-only trailing bytes cannot be a write destination because
    // validated relocations read their original word and slot sections are
    // file-backed.
    guard little32(file, header + 4) == 6 else { continue }
    let virtualAddress = little64(file, header + 16)
    let fileBytes = little64(file, header + 32)
    guard start >= virtualAddress else { continue }
    let offset = start - virtualAddress
    if imageContains(fileBytes, offset, bytes) { return true }
  }
  return false
}

/// Validate the linkage write contract of one admitted image.
///
/// `image` must be the result of authenticating `file` for `machine` under
/// section 7.2 steps 1 and 2. This function rechecks, against the same file
/// and the final reservation size, that the `.tirload` section is intact,
/// every decoded relocation write is inside the image, writes do not overlap
/// across tables (including RELR bitmap slots, dispatch fields and individual
/// feature bytes), and every destination is complete file-backed RW data.
/// `writeScratch` must have at least `linkValidationWriteEntryCount` entries;
/// its contents are unspecified after the call.
public func validateLinkImage(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
  reservationBytes: UInt64, writeScratch: UnsafeMutableBufferPointer<LoaderWriteDestination>
) -> LinkValidatedImage? {
  guard file.count >= 20, machine == little16(file, 18),
    machine == ElfMachine.aarch64 || machine == ElfMachine.x64 || machine == ElfMachine.rv64,
    let recordRange = image.loaderRecords,
    recordRange.lowerBound >= 0, recordRange.upperBound <= file.count,
    let fileExtent = validationRawExtent(file),
    let scratchExtent = validationScratchExtent(writeScratch),
    !fileExtent.overlaps(scratchExtent)
  else { return nil }
  let section = UnsafeRawBufferPointer(rebasing: file[recordRange])
  guard
    let directory = inspectLoaderRecords(section, addressLimit: reservationBytes),
    let writeCount = linkValidationWriteEntryCount(
      directory, section: section, reservationBytes: reservationBytes),
    writeCount <= writeScratch.count,
    // An empty write set is trivially disjoint; the core validator must not
    // be asked to sort and scan zero entries.
    writeCount == 0
      || validateLoaderWriteSet(
        directory, section: section, imageSize: reservationBytes, scratch: writeScratch)
  else { return nil }
  // `validateLoaderWriteSet` leaves the destinations sorted. Its disjointness
  // proof covers overlap; this pass proves the destination's segment class.
  for index in 0..<writeCount {
    let write = writeScratch[index]
    guard writableFileBacked(image, file: file, start: write.start, bytes: write.bytes)
    else { return nil }
  }
  return LinkValidatedImage(
    image: image, file: file, directory: directory, section: section,
    machine: machine, reservationBytes: reservationBytes)
}

/// Resolve every import of a validated image through the process's module
/// table. The resolution is the same eager RIDL/kind/tag check as
/// `ImageModuleTable.resolve`; requiring a `LinkValidatedImage` keeps the
/// relocation-write proof adjacent to the symbol-resolution proof in the
/// caller's type flow.
public func resolveLinkedImageImports(
  _ image: LinkValidatedImage, modules: inout ImageModuleTable,
  addresses: UnsafeMutableBufferPointer<UInt64>
) -> ImageImportResolution {
  // `ImageModuleTable.resolve` clears the output as part of every refusal.
  // That rollback is valid only after the output itself is known not to
  // overlap the immutable image evidence: prove the memory contract before
  // handing the table a buffer whose zeroing could rewrite the evidence it
  // is resolving from.
  guard addresses.count == Int(image.directory[.imports].count),
    addresses.count <= Int.max / MemoryLayout<UInt64>.stride,
    let fileExtent = validationRawExtent(image.file),
    let sectionExtent = validationRawExtent(image.section),
    let addressExtent = validationExtent(
      UnsafeRawPointer(addresses.baseAddress), addresses.count * MemoryLayout<UInt64>.stride),
    !fileExtent.overlaps(addressExtent), !sectionExtent.overlaps(addressExtent),
    LoaderImportCursor(image.directory, section: image.section) != nil
  else { return .invalid }
  return modules.resolve(image.directory, section: image.section, addresses: addresses)
}

private func validatedReservationMatches(
  _ image: LinkValidatedImage, memory: UnsafeMutableRawBufferPointer
) -> Bool {
  UInt64(memory.count) == image.reservationBytes
}

/// `installPlainImageWithBindings` with the whole-image linkage write proof
/// established first. The proof is rechecked against the exact reservation
/// size by `validateLinkImage`; this wrapper only has to refuse a mismatched
/// staging buffer.
public func installPlainLinkedImageWithBindings<P: CPUFeatureByteProvider>(
  _ validated: LinkValidatedImage,
  memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation,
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
  guard validatedReservationMatches(validated, memory: memory) else { return nil }
  return installPlainImageWithBindings(
    validated.image, directory: validated.directory, file: validated.file,
    section: validated.section, memory: memory, placement: placement,
    machine: validated.machine, imageRole: imageRole, importAddresses: importAddresses,
    runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures, tls: tls,
    initializerContext: initializerContext, dispatchScratch: dispatchScratch,
    featureScratch: featureScratch, exceptionScratch: exceptionScratch,
    rollback: rollback, protection: protection, provider: &provider)
}

/// `bindPlainImageInPlace` with the whole-image linkage write proof
/// established first.
public func bindPlainLinkedImageInPlace<P: CPUFeatureByteProvider>(
  _ validated: LinkValidatedImage,
  memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation,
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
  guard validatedReservationMatches(validated, memory: memory) else { return nil }
  return bindPlainImageInPlace(
    validated.image, directory: validated.directory, file: validated.file,
    section: validated.section, memory: memory, placement: placement,
    machine: validated.machine, imageRole: imageRole, importAddresses: importAddresses,
    runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures, tls: tls,
    initializerContext: initializerContext, dispatchScratch: dispatchScratch,
    featureScratch: featureScratch, exceptionScratch: exceptionScratch,
    rollback: rollback, protection: protection, provider: &provider)
}

/// `installArmImageWithBindings` with the whole-image linkage write proof
/// established first.
@unsafe public func installArmLinkedImageWithBindings<
  S: StoragePointerSigner, P: CPUFeatureByteProvider
>(
  _ validated: LinkValidatedImage,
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
  guard validatedReservationMatches(validated, memory: memory) else { return nil }
  return unsafe installArmImageWithBindings(
    validated.image, directory: validated.directory, file: validated.file,
    section: validated.section, memory: memory, placement: placement,
    imageRole: imageRole, importAddresses: importAddresses,
    runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures, tls: tls,
    initializerContext: initializerContext, scratch: scratch,
    exceptionScratch: exceptionScratch, rollback: rollback, protection: protection,
    signer: &signer, provider: &provider)
}

/// `bindArmImageInPlace` with the whole-image linkage write proof established
/// first.
@unsafe public func bindArmLinkedImageInPlace<
  S: StoragePointerSigner, P: CPUFeatureByteProvider
>(
  _ validated: LinkValidatedImage,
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
  guard validatedReservationMatches(validated, memory: memory) else { return nil }
  return unsafe bindArmImageInPlace(
    validated.image, directory: validated.directory, file: validated.file,
    section: validated.section, memory: memory, placement: placement,
    imageRole: imageRole, importAddresses: importAddresses,
    runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures, tls: tls,
    initializerContext: initializerContext, scratch: scratch,
    exceptionScratch: exceptionScratch, rollback: rollback, protection: protection,
    signer: &signer, provider: &provider)
}
