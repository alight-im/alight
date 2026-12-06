// Offsets refer to the same immutable snapshot, not its virtual address.
public struct ImageNotes {
  public fileprivate(set) var buildID: Range<Int>?
  public fileprivate(set) var signature: Range<Int>?
  var buildIDRecord: Range<Int>?
  var signatureRecord: Range<Int>?
  public fileprivate(set) var entitlements: Range<Int>?
  public fileprivate(set) var train: Range<Int>?
  public fileprivate(set) var target: Range<Int>?
  public fileprivate(set) var finalizer: Range<Int>?
  public fileprivate(set) var profile: Range<Int>?

  fileprivate mutating func capture(_ kind: UInt32, _ extent: Range<Int>) -> Bool {
    guard (1...7).contains(kind) else { return false }
    guard !extent.isEmpty else { return false }
    switch kind {
    case 1 where buildID == nil && extent.count == 32: buildID = extent
    case 2 where signature == nil: signature = extent
    case 3 where entitlements == nil: entitlements = extent
    case 4 where train == nil: train = extent
    case 5 where target == nil: target = extent
    case 6 where finalizer == nil: finalizer = extent
    case 7 where profile == nil: profile = extent
    default: return false
    }
    return true
  }
}

public struct InspectedImage {
  public let entry: UInt64
  public let notes: ImageNotes
  public let programHeaders: Range<Int>
  public let loaderRecords: Range<Int>?
}

/// A required Tessera note of a native image.
///
/// The cases name evidence semantics rather than wire numbers so admission
/// diagnostics do not duplicate the note format. Build IDs are authenticated
/// image identity; entitlements, train, target and profile notes are the
/// policy inputs boot admission must validate before installation.
public enum TesseraRequiredNote: Equatable, Sendable {
  /// The 32-byte build identifier.
  case buildID
  /// The signed entitlement inventory.
  case entitlements
  /// The train identity note.
  case train
  /// The target-triple and feature note.
  case target
  /// The Tessera image-profile note.
  case profile
}

/// Exact structural reason ELF image admission refuses an immutable artifact.
///
/// These cases are loader evidence, not operator copy. They distinguish a
/// malformed image container from a valid container that is not a signed
/// Tessera native image. The optional inspection APIs erase this evidence for
/// compatibility; new composition code should use `inspectELFAdmission` or
/// `inspectELFRefusal` when it needs to report or test the exact boundary.
public enum ELFInspectionRefusal: Equatable, Sendable {
  /// The byte snapshot is too short or wraps the address space.
  case malformedSnapshot
  /// A byte in ELF identification padding is nonzero.
  case nonzeroIdentificationPadding(index: Int)
  /// The fixed ELF64 header, target machine or program-header table is invalid.
  case invalidImageHeader
  /// A program header requires dynamic linking or an interpreter.
  case forbiddenProgramHeader(kind: UInt32)
  /// A PT_LOAD segment violates alignment, permission, extent or ordering rules.
  case invalidLoadSegment
  /// Two nonzero PT_LOAD segments share bytes in the immutable file image.
  case overlappingLoadFilePages
  /// A PT_NOTE header is malformed or claims a loaded image address.
  case invalidNoteProgramHeader
  /// A note record, padding byte or Tessera descriptor is malformed or repeated.
  case malformedTesseraNote
  /// No valid PT_LOAD segment exists.
  case missingLoadSegments
  /// The required entry point is not inside executable file bytes of a load segment.
  case entryOutsideExecutableImage
  /// Tessera notes begin before the end of the rounded loaded file pages.
  case misplacedNotes
  /// A required Tessera note is absent.
  case missingRequiredNote(TesseraRequiredNote)
  /// A finalizer is present in an image that must not have one.
  case unexpectedFinalizer
  /// A required finalizer is absent.
  case missingFinalizer
  /// The signature note begins inside the rounded loaded file pages.
  case misplacedSignatureNote
  /// The ELF section inventory is malformed or names a section outside Tessera's inventory.
  case invalidSectionInventory
  /// PT_GNU_RELRO geometry or file displacement is invalid.
  case invalidRelroLayout
  /// The caller requires `.tirload` loader records and the image has none.
  case missingLoaderRecords
  /// TLS or another Tessera program-header contract is malformed.
  case invalidTesseraProgramHeaders
  /// The image is structurally valid but carries no signature note.
  case missingSignature
}

struct ELFReader {
  let bytes: UnsafeRawBufferPointer
  // Every access below lies within a previously bounded header, segment
  // or note. ELF records need not be machine-aligned in the capture.
  func u16(_ at: Int) -> UInt16 {
    UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self))
  }
  func u32(_ at: Int) -> UInt32 {
    UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))
  }
  func u64(_ at: Int) -> UInt64 {
    UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self))
  }

  func nameEquals(_ name: Range<Int>, _ literal: StaticString) -> Bool {
    guard name.count == literal.utf8CodeUnitCount else { return false }
    for i in 0..<name.count where bytes[name.lowerBound + i] != literal.utf8Start[i] {
      return false
    }
    return true
  }

  func readNotes(_ extent: Range<Int>, _ notes: inout ImageNotes) -> Bool {
    var pos = extent.lowerBound
    let end = extent.upperBound
    while pos < end {
      guard end - pos >= 12 else { return false }
      let record = pos
      let names = Int(u32(pos))
      let size = Int(u32(pos + 4))
      let kind = u32(pos + 8)
      pos += 12
      let namePad = (names + 3) & ~3
      let descPad = (size + 3) & ~3
      guard namePad + descPad <= end - pos else { return false }
      for i in (pos + names)..<(pos + namePad) where bytes[i] != 0 { return false }
      let desc = pos + namePad
      for i in (desc + size)..<(desc + descPad) where bytes[i] != 0 { return false }
      let recordEnd = pos + namePad + descPad
      if names == 8 && u64(pos) == 0x0061_7265_7373_6554 {
        guard notes.capture(kind, desc..<(desc + size)) else { return false }
        if kind == 1 { notes.buildIDRecord = record..<recordEnd }
        if kind == 2 { notes.signatureRecord = record..<recordEnd }
      }
      pos = recordEnd
    }
    return true
  }
}

/// Structural preflight only: do not publish an executable mapping before
/// verifying the returned notes and page contents against the trust store.
public func inspectELF(
  _ bytes: UnsafeRawBufferPointer, target: UInt16, addressLimit: UInt64,
  finalized: Bool, requiresEntry: Bool, requiresLoaderRecords: Bool = false
) -> InspectedImage? {
  inspectELFAdmission(
    bytes, target: target, addressLimit: addressLimit,
    finalized: finalized, requiresEntry: requiresEntry,
    requiresLoaderRecords: requiresLoaderRecords)
}

/// Inspect a signed native image and return exact structural refusal evidence.
///
/// The returned image is only structural preflight evidence. Its notes and
/// page contents still have to authenticate against the trust store before
/// any executable mapping is published. A failure identifies the first
/// immutable artifact rule in inspection order that the bytes violate; no
/// machine, memory or signature state is consumed by the check.
///
/// - Parameters:
///   - bytes: Immutable complete ELF file snapshot.
///   - target: Required ELF machine (`ElfMachine.aarch64`, `.x64` or `.rv64`).
///   - addressLimit: Exclusive physical/virtual address bound for image extents.
///   - finalized: Whether the image must carry a finalizer note.
///   - requiresEntry: Whether a nonzero executable entry point is mandatory.
///   - requiresLoaderRecords: Whether a `.tirload` section is mandatory.
/// - Returns: The inspected image, or nil with `refusal` set to exact evidence.
public func inspectELFAdmission(
  _ bytes: UnsafeRawBufferPointer, target: UInt16, addressLimit: UInt64,
  finalized: Bool, requiresEntry: Bool, requiresLoaderRecords: Bool = false,
  refusal: inout ELFInspectionRefusal?
) -> InspectedImage? {
  refusal = nil
  var structuralRefusal: ELFInspectionRefusal?
  guard let parsed = inspectLayoutEvidence(
    bytes, target: target, addressLimit: addressLimit,
    finalized: finalized, requiresEntry: requiresEntry,
    requiresLoaderRecords: requiresLoaderRecords, refusal: &structuralRefusal)
  else {
    refusal = structuralRefusal ?? .invalidImageHeader
    return nil
  }
  guard parsed.notes.signature != nil else {
    refusal = .missingSignature
    return nil
  }
  return parsed
}

/// Erasing compatibility form of `inspectELFAdmission`.
public func inspectELFAdmission(
  _ bytes: UnsafeRawBufferPointer, target: UInt16, addressLimit: UInt64,
  finalized: Bool, requiresEntry: Bool, requiresLoaderRecords: Bool = false
) -> InspectedImage? {
  var refusal: ELFInspectionRefusal?
  return inspectELFAdmission(
    bytes, target: target, addressLimit: addressLimit,
    finalized: finalized, requiresEntry: requiresEntry,
    requiresLoaderRecords: requiresLoaderRecords, refusal: &refusal)
}

/// Exact reason signed-image inspection refuses `bytes`, or nil when it is
/// structurally admissible. This convenience evaluates the same implementation
/// as `inspectELFAdmission`; callers must not use it to skip authentication.
public func inspectELFRefusal(
  _ bytes: UnsafeRawBufferPointer, target: UInt16, addressLimit: UInt64,
  finalized: Bool, requiresEntry: Bool, requiresLoaderRecords: Bool = false
) -> ELFInspectionRefusal? {
  var refusal: ELFInspectionRefusal?
  _ = inspectELFAdmission(
    bytes, target: target, addressLimit: addressLimit,
    finalized: finalized, requiresEntry: requiresEntry,
    requiresLoaderRecords: requiresLoaderRecords, refusal: &refusal)
  return refusal
}

func inspectLayout(
  _ bytes: UnsafeRawBufferPointer, target: UInt16, addressLimit: UInt64,
  finalized: Bool, requiresEntry: Bool, requiresLoaderRecords: Bool
) -> InspectedImage? {
  var refusal: ELFInspectionRefusal?
  return inspectLayoutEvidence(
    bytes, target: target, addressLimit: addressLimit,
    finalized: finalized, requiresEntry: requiresEntry,
    requiresLoaderRecords: requiresLoaderRecords, refusal: &refusal)
}

func inspectLayoutEvidence(
  _ bytes: UnsafeRawBufferPointer, target: UInt16, addressLimit: UInt64,
  finalized: Bool, requiresEntry: Bool, requiresLoaderRecords: Bool,
  refusal: inout ELFInspectionRefusal?
) -> InspectedImage? {
  refusal = nil
  func fail(_ why: ELFInspectionRefusal) -> InspectedImage? {
    refusal = why
    return nil
  }
  guard bytes.count >= 64, relocationExtent(bytes.baseAddress, bytes.count) != nil else {
    return fail(.malformedSnapshot)
  }
  for index in 9..<16 where bytes[index] != 0 {
    return fail(.nonzeroIdentificationPadding(index: index))
  }
  let r = ELFReader(bytes: bytes)
  let header = ImageHeader(
    magic: r.u32(0), wordClass: bytes[4], encoding: bytes[5], identVersion: bytes[6],
    version: r.u32(20), kind: r.u16(16), machine: r.u16(18), headerBytes: r.u16(52),
    programOffset: r.u64(32), entryBytes: r.u16(54), count: r.u16(56))
  let size = UInt64(bytes.count)
  guard header.accepts(target, size) else { return fail(.invalidImageHeader) }
  let entry = r.u64(24)
  var mappedEntry = !requiresEntry && entry == 0
  var nextFilePage: UInt64 = 0
  var noteBudget = size
  // Only the minimum note offset is needed at the end: every note must begin
  // after the final rounded PT_LOAD file page, so the lowest one proves the
  // whole set without building an input-sized array in the boot loader.
  var firstNoteOffset: UInt64?
  var notes = ImageNotes()
  var order = LoadOrder(afterLastPage: 0, seen: false)
  let start = Int(header.programOffset)
  let end = start + Int(header.count) * 56
  for at in stride(from: start, to: end, by: 56) {
    let kind = r.u32(at)
    if forbiddenProgramHeader(kind) { return fail(.forbiddenProgramHeader(kind: kind)) }
    let offset = r.u64(at + 8)
    let length = r.u64(at + 32)
    switch kind {
    case 1:
      let segment = LoadSegment(
        fileOffset: offset, fileBytes: length, virtualAddress: r.u64(at + 16),
        memoryBytes: r.u64(at + 40), alignment: r.u64(at + 48), flags: r.u32(at + 4))
      guard order.append(segment, target, size, addressLimit) else { return fail(.invalidLoadSegment) }
      if length != 0 {
        guard offset >= nextFilePage else { return fail(.overlappingLoadFilePages) }
        let page = imagePage(target)
        nextFilePage = ((offset + length + page - 1) / page) * page
      }
      if segment.flags & 1 != 0 && entry >= segment.virtualAddress
        && entry - segment.virtualAddress < length
      {
        mappedEntry = true
      }
    case 4:
      // IMAGE-WIRE places Tessera notes in non-loaded file bytes. Their
      // program header therefore carries no image virtual address; a nonzero
      // one is not an alternate placement or execution permission.
      guard r.u64(at + 16) == 0, offset & 3 == 0,
        imageContains(size, offset, length), length <= noteBudget
      else { return fail(.invalidNoteProgramHeader) }
      guard r.readNotes(Int(offset)..<Int(offset + length), &notes)
      else { return fail(.malformedTesseraNote) }
      if let current = firstNoteOffset {
        firstNoteOffset = min(current, offset)
      } else {
        firstNoteOffset = offset
      }
      noteBudget -= length
    default: break
    }
  }
  guard order.seen else { return fail(.missingLoadSegments) }
  guard mappedEntry else { return fail(.entryOutsideExecutableImage) }
  guard let buildIDRecord = notes.buildIDRecord else {
    return fail(.missingRequiredNote(.buildID))
  }
  guard let firstNoteOffset, firstNoteOffset >= nextFilePage,
    UInt64(buildIDRecord.lowerBound) >= nextFilePage
  else { return fail(.misplacedNotes) }
  guard notes.entitlements != nil else { return fail(.missingRequiredNote(.entitlements)) }
  guard notes.train != nil else { return fail(.missingRequiredNote(.train)) }
  guard notes.target != nil else { return fail(.missingRequiredNote(.target)) }
  guard notes.profile != nil else { return fail(.missingRequiredNote(.profile)) }
  guard finalized || notes.finalizer == nil else { return fail(.unexpectedFinalizer) }
  guard !finalized || notes.finalizer != nil else { return fail(.missingFinalizer) }
  if let signatureRecord = notes.signatureRecord,
    UInt64(signatureRecord.lowerBound) < nextFilePage
  { return fail(.misplacedSignatureNote) }
  let programs = start..<end
  guard r.validSectionInventory(programs: programs) else { return fail(.invalidSectionInventory) }
  let structural = InspectedImage(
    entry: entry, notes: notes, programHeaders: programs, loaderRecords: nil)
  // PT_GNU_RELRO is image structure, not a hint installation may reinterpret:
  // malformed ordering, coverage or file displacement fails the same immutable
  // image before signature admission or any loader record is consumed.
  guard ImageRelroCursor(structural, file: bytes, addressLimit: addressLimit) != nil else {
    return fail(.invalidRelroLayout)
  }
  let records: Range<Int>?
  switch r.findMetadataSection(".tirload", programs: programs, unloaded: false) {
  case .invalid: return fail(.invalidSectionInventory)
  case .absent:
    guard !requiresLoaderRecords else { return fail(.missingLoaderRecords) }
    records = nil
  case .found(let extent):
    records = extent
  }
  let image = InspectedImage(
    entry: entry, notes: notes, programHeaders: programs, loaderRecords: records)
  // BO-033's boot-loader half: a malformed TLS template is refused here rather
  // than when a thread block is reserved.
  guard validTesseraProgramHeaders(image, file: bytes, addressLimit: addressLimit)
  else { return fail(.invalidTesseraProgramHeaders) }
  return image
}
