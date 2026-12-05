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

private func writableFileBackedOffset(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, start: UInt64, bytes: UInt64
) -> Int? {
  let headers = image.programHeaders
  guard headers.lowerBound >= 0, headers.upperBound <= file.count, headers.count % 56 == 0
  else { return nil }
  for header in stride(from: headers.lowerBound, to: headers.upperBound, by: 56) {
    guard little32(file, header) == 1 else { continue }
    // IMAGE-WIRE's relocation data is in a readable, writable, non-executable
    // PT_LOAD. BSS-only trailing bytes cannot be a write destination because
    // validated relocations read their original word and slot sections are
    // file-backed.
    guard little32(file, header + 4) == 6 else { continue }
    let virtualAddress = little64(file, header + 16)
    let fileOffset = little64(file, header + 8)
    let fileBytes = little64(file, header + 32)
    guard start >= virtualAddress else { continue }
    let offset = start - virtualAddress
    guard imageContains(fileBytes, offset, bytes), fileOffset <= UInt64.max - offset
    else { continue }
    let at = fileOffset + offset
    guard at <= UInt64(Int.max), imageContains(UInt64(file.count), at, bytes)
    else { return nil }
    return Int(at)
  }
  return nil
}

private func writableFileBacked(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, start: UInt64, bytes: UInt64
) -> Bool {
  writableFileBackedOffset(image, file: file, start: start, bytes: bytes) != nil
}

/// The file offset of an image extent in the file-backed part of the image's
/// RELRO header, at the same image displacement. A load-time TLS slot is
/// read-only after relocation sealing, so being writable during staging is
/// only half of its placement proof: the same bytes must also be RELRO.
private func relroFileBackedOffset(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, start: UInt64, bytes: UInt64
) -> Int? {
  let headers = image.programHeaders
  guard headers.lowerBound >= 0, headers.upperBound <= file.count, headers.count % 56 == 0
  else { return nil }
  for header in stride(from: headers.lowerBound, to: headers.upperBound, by: 56) {
    guard little32(file, header) == 0x6474_e552 else { continue }
    let virtualAddress = little64(file, header + 16)
    let fileOffset = little64(file, header + 8)
    let fileBytes = little64(file, header + 32)
    guard start >= virtualAddress else { continue }
    let offset = start - virtualAddress
    guard imageContains(fileBytes, offset, bytes), fileOffset <= UInt64.max - offset
    else { continue }
    let at = fileOffset + offset
    guard at <= UInt64(Int.max), imageContains(UInt64(file.count), at, bytes)
    else { return nil }
    return Int(at)
  }
  return nil
}

// The type-tag rules of the loader-record wire format. These values are
// reserved because their encodings would be ambiguous with the architecture's
// landing-pad instructions rather than because one machine happens not to use
// them yet.
private func linkFunctionTag(_ tag: UInt32) -> Bool {
  if tag & 0xfffff == 0 || tag & 0xfff == 0x017 { return false }
  switch tag {
  case 0xfa1e_0ff3, 0 &- 0xfa1e_0ff3, 0xd503_241f, 0xd503_245f, 0xd503_249f,
    0xd503_24df, 0xd503_233f, 0xd503_237f:
    return false
  default: return true
  }
}

/// Whether `entry` is a valid local function entry of the same immutable
/// image: aligned, inside file-backed read-execute code, with the exact
/// architecture landing pad and the type tag the caller proved the record
/// carries. This is the target half of IMAGE-WIRE's rule that linkage is
/// validated before any relocation write.
private func validLinkLocalEntry(
  _ entry: UInt64, tag: UInt32, machine: UInt16,
  image: InspectedImage, file: UnsafeRawBufferPointer
) -> Bool {
  let before: UInt64 = machine == ElfMachine.x64 ? 5 : 4
  guard linkFunctionTag(tag), entry & 15 == 0, entry >= before else { return false }
  let headers = image.programHeaders
  guard headers.lowerBound >= 0, headers.upperBound <= file.count, headers.count % 56 == 0
  else { return false }
  let start = entry - before
  for header in stride(from: headers.lowerBound, to: headers.upperBound, by: 56) {
    guard little32(file, header) == 1, little32(file, header + 4) == 5 else { continue }
    let virtualAddress = little64(file, header + 16)
    guard start >= virtualAddress else { continue }
    let startOffset = start - virtualAddress
    let fileBytes = little64(file, header + 32)
    // The bytes needed are the tag/opcode prefix before the entry and the
    // four-byte landing instruction at it. They must be file-backed code of
    // one RX segment, never data bytes shaped like a landing pad.
    guard imageContains(fileBytes, startOffset, before + 4) else { continue }
    let fileOffset = little64(file, header + 8)
    let entryOffset = entry - virtualAddress
    guard fileOffset <= UInt64.max - entryOffset else { return false }
    let fileAt = fileOffset + entryOffset
    guard fileAt <= UInt64(Int.max), imageContains(UInt64(file.count), fileAt, 4)
    else { return false }
    let at = Int(fileAt)
    guard at >= Int(before), little32(file, at - 4) == tag else { return false }
    switch machine {
    case ElfMachine.aarch64:
      return little32(file, at) == 0xd503_245f
    case ElfMachine.x64:
      return file[at - 5] == 0xb8 && little32(file, at) == 0xfa1e_0ff3
    case ElfMachine.rv64:
      return little32(file, at) == (tag << 12 | 0x17)
    default:
      return false
    }
  }
  return false
}

/// Validate the target word of every authenticated relative relocation. The
/// record's tag is not metadata to trust: the original word in the same
/// immutable file must name a local landing-pad entry whose stored tag is
/// exactly that tag. Otherwise a signed image could turn the relocation into
/// a jump to arbitrary executable or data bytes.
private func authenticatedRelocationTargetsValid(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory,
  section: UnsafeRawBufferPointer, machine: UInt16
) -> Bool {
  let table = directory[.authenticated]
  guard table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    table.bytes.count == Int(table.count) * 12
  else { return false }
  for index in 0..<Int(table.count) {
    let record = table.bytes.lowerBound + index * 12
    let slot = little64(section, record)
    let tag = little32(section, record + 8)
    guard slot & 7 == 0, linkFunctionTag(tag),
      let at = writableFileBackedOffset(image, file: file, start: slot, bytes: 8)
    else { return false }
    let target = little64(file, at)
    guard validLinkLocalEntry(target, tag: tag, machine: machine, image: image, file: file)
    else { return false }
  }
  return true
}

/// Validate the destination and symbol operand of every TLS-offset
/// relocation. The wire measures the operand from the start of this image's
/// PT_TLS block, so an image without a template can have no TLS relocation and
/// an offset at or beyond the template's memory size names no byte of the
/// block. The destination is the load-time resolution slot IMAGE-WIRE
/// requires: file-backed writable data before staging and RELRO at the same
/// displacement after sealing, never merely ordinary writable data. Only the
/// process layout can turn a valid symbol offset into the signed TP-relative
/// value the applier writes.
private func tlsRelocationSymbolsValid(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory,
  section: UnsafeRawBufferPointer
) -> Bool {
  let table = directory[.tls]
  guard table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    table.bytes.count == Int(table.count) * 16,
    let inspected = inspectImageTLS(image, file: file)
  else { return false }
  switch inspected {
  case .absent:
    return table.count == 0
  case .template(let template):
    for index in 0..<Int(table.count) {
      let record = table.bytes.lowerBound + index * 16
      let slot = little64(section, record)
      guard slot & 7 == 0,
        let writableAt = writableFileBackedOffset(image, file: file, start: slot, bytes: 8),
        let relroAt = relroFileBackedOffset(image, file: file, start: slot, bytes: 8),
        writableAt == relroAt,
        little64(section, record + 8) < template.memoryBytes
      else { return false }
    }
    return true
  }
}

private func dispatchFeatureSetEnd(
  _ section: UnsafeRawBufferPointer, at position: Int, end: Int
) -> Int? {
  guard position >= 0, position <= end, end <= section.count, end - position >= 2
  else { return nil }
  let count = Int(little16(section, position))
  var at = position + 2
  for _ in 0..<count {
    guard end - at >= 2 else { return nil }
    let bytes = Int(little16(section, at))
    at += 2
    guard bytes != 0, bytes <= end - at else { return nil }
    at += bytes
  }
  return at
}

/// Validate the code-target and field-binding operands of TLD1 dispatch.
/// Every candidate must be a valid local entry of its set's tag, every set
/// must have the featureless fallback IMAGE-WIRE requires, a field must name
/// one of the image's dispatch slots, and the field's original immutable word
/// must be that set's fallback RVA. The write scratch is reused after the
/// destination scan as compact `(slot, fallback)` evidence; its caller-visible
/// contents are already unspecified. Because every dispatch slot is itself a
/// write destination, the write set is always large enough for this use.
private func dispatchOperandsValid(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory,
  section: UnsafeRawBufferPointer, machine: UInt16,
  scratch: UnsafeMutableBufferPointer<LoaderWriteDestination>
) -> Bool {
  let dispatch = directory[.dispatch]
  let fields = directory[.dispatchFields]
  guard dispatch.bytes.lowerBound >= 0, dispatch.bytes.upperBound <= section.count,
    fields.bytes.lowerBound >= 0, fields.bytes.upperBound <= section.count,
    fields.bytes.count == Int(fields.count) * 16,
    fields.count == 0 || dispatch.count != 0,
    Int(dispatch.count) <= scratch.count
  else { return false }

  var position = dispatch.bytes.lowerBound
  let end = dispatch.bytes.upperBound
  var previousSlot: UInt64? = nil
  for index in 0..<Int(dispatch.count) {
    guard end - position >= 14 else { return false }
    let slot = little64(section, position)
    let tag = little32(section, position + 8)
    let candidates = Int(little16(section, position + 12))
    guard slot & 7 == 0, linkFunctionTag(tag), candidates != 0 else { return false }
    if let previousSlot, previousSlot >= slot { return false }
    previousSlot = slot
    position += 14

    var fallback: UInt64? = nil
    for _ in 0..<candidates {
      guard end - position >= 10 else { return false }
      let entry = little64(section, position)
      let featureCount = Int(little16(section, position + 8))
      guard let after = dispatchFeatureSetEnd(section, at: position + 8, end: end)
      else { return false }
      position = after
      guard validLinkLocalEntry(entry, tag: tag, machine: machine, image: image, file: file)
      else { return false }
      if featureCount == 0 && fallback == nil { fallback = entry }
    }
    guard let fallback else { return false }
    scratch[index] = LoaderWriteDestination(start: slot, bytes: fallback)
  }
  guard position == end else { return false }

  let tlsTemplate: ImageTLSTemplate?
  if let inspected = inspectImageTLS(image, file: file) {
    switch inspected {
    case .absent: tlsTemplate = nil
    case .template(let template): tlsTemplate = template
    }
  } else {
    return false
  }

  position = fields.bytes.lowerBound
  let fieldsEnd = fields.bytes.upperBound
  var previousField: UInt64? = nil
  for _ in 0..<Int(fields.count) {
    guard fieldsEnd - position >= 16 else { return false }
    let field = little64(section, position)
    let source = little64(section, position + 8)
    guard field & 7 == 0, source & 7 == 0, field <= UInt64.max - 8 else { return false }
    if let previousField, previousField >= field { return false }
    previousField = field
    if let template = tlsTemplate {
      let tlsEnd = template.imageAddress + template.memoryBytes
      guard field + 8 <= template.imageAddress || field >= tlsEnd else { return false }
    }

    var low = 0
    var high = Int(dispatch.count)
    var fallback: UInt64? = nil
    while low < high {
      let middle = low + (high - low) / 2
      let evidence = scratch[middle]
      if evidence.start == source {
        fallback = evidence.bytes
        break
      }
      if evidence.start < source { low = middle + 1 } else { high = middle }
    }
    guard let fallback,
      let at = writableFileBackedOffset(image, file: file, start: field, bytes: 8),
      little64(file, at) == fallback
    else { return false }
    position += 16
  }
  return position == fieldsEnd
}

/// Validate the linkage write contract of one admitted image.
///
/// `image` must be the result of authenticating `file` for `machine` under
/// section 7.2 steps 1 and 2. This function rechecks, against the same file
/// and the final reservation size, that the `.tirload` section is intact,
/// every decoded relocation write is inside the image, writes do not overlap
/// across tables (including RELR bitmap slots, dispatch fields and individual
/// feature bytes), every destination is complete file-backed RW data, and
/// authenticated, TLS and dispatch operands bind to the exact local entries,
/// template or fallback words the immutable file carries.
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
  guard linkSlotPlacementsValid(
    image, file: file, directory: directory, section: section,
    reservationBytes: reservationBytes),
    linkGPUEntryCountValid(
      image: image, file: file, directory: directory, section: section),
    authenticatedRelocationTargetsValid(
    image, file: file, directory: directory, section: section, machine: machine),
    tlsRelocationSymbolsValid(
      image, file: file, directory: directory, section: section),
    dispatchOperandsValid(
      image, file: file, directory: directory, section: section, machine: machine,
      scratch: writeScratch)
  else { return nil }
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
