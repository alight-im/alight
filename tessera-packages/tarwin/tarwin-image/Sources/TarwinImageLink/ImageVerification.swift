import TarwinImage
import TarwinLoader

// Artifact verification for the images `tarwin-image-link` and
// `tarwin-image-sign` produce (Tarwin §7.1, §7.5). The producer tools prove
// their output at construction; this proof is the independent check a release
// pipeline runs on an artifact it did not just build, so that reproduction
// evidence — the same inputs yielding the same build identifier — never
// rests on the producer's own say-so. Verification composes the loader's own
// consumer inspections exactly as tarboot and the kernel loader apply them:
// an unsigned image is admitted only by `inspectUnsignedArtifact`, a signed
// image only when its structure, recomputed signing identifier, transcript
// and hybrid proof all verify, and every refusal is exact evidence rather
// than a yes-or-no collapse.

public enum ImageVerificationRejection: Error, Equatable, Sendable {
  /// Neither the unsigned artifact inspection nor the signed-image structural
  /// inspection admits the bytes for this architecture and role.
  case notAnImage
  /// The image carries note 2 and its structure validates, but its recomputed
  /// build identifier, transcript or hybrid signature proof does not verify:
  /// content altered after signing, or a signature no consumer can admit.
  case signatureProofInvalid
  /// The image verifies, but note 7's profile and kind are not the role the
  /// caller required the artifact to be.
  case roleMismatch(profile: UInt8, kind: UInt8)
  /// Independent finalization evidence was supplied for an image that carries
  /// no note 6. Evidence for a finalizer cannot validate an unfinalized image.
  case finalizationEvidenceWithoutNote
  /// Note 6's TVISA-input or `libtirrt` build hash is not the independently
  /// established finalization evidence supplied by the caller.
  case finalizationEvidenceMismatch
}

/// Census of the ELF program headers of a verified image. The census is
/// reporting over bytes whose whole layout the consumer inspection already
/// proved; it is never admission evidence of its own. Load permissions are
/// the exact ELF flag words of the Tessera protection classes, while any
/// other load flag combination is counted separately rather than guessed.
public struct ImageSegmentCensus: Equatable, Sendable {
  /// Every program header the ELF header names.
  public var programHeaders = 0
  /// PT_LOAD headers, independent of their permission bits.
  public var loads = 0
  /// PT_LOAD with exactly read+execute permissions.
  public var readExecuteLoads = 0
  /// PT_LOAD with exactly read-only permissions.
  public var readOnlyLoads = 0
  /// PT_LOAD with exactly read+write permissions.
  public var readWriteLoads = 0
  /// PT_LOAD whose permission bits are none of the three Tessera classes.
  public var otherProtectionLoads = 0
  /// PT_TLS template descriptions; these do not add a second load mapping.
  public var tlsDescriptions = 0
  /// PT_GNU_RELRO descriptions.
  public var relroDescriptions = 0
  /// PT_NOTE descriptions.
  public var noteDescriptions = 0
  /// Every program header of another type.
  public var otherHeaders = 0
}

/// What verification established of one image, all of it carried in or
/// proven over the artifact's own bytes.
public struct ImageVerification: Equatable, Sendable {
  /// Whether the image carries note 2; a signed image is reported only after
  /// its complete hybrid proof verifies.
  public var signed: Bool
  public var entry: UInt64
  public var loadSegments: Int
  /// Complete program-header census: load protection classes and the TLS,
  /// RELRO, note and other header descriptions together account for every
  /// program header the artifact carries.
  public var segmentCensus: ImageSegmentCensus
  public var hasLoaderRecords: Bool
  /// Number of validated `.tirinit` initializer records. Zero means either
  /// the section is absent or it is a valid empty-by-absence initializer plan;
  /// a present malformed table makes the artifact fail verification instead.
  public var initializerCount: Int
  /// Number of validated `.tirtrap` entries. Zero means the image has no
  /// trap-site table; a present malformed table or one naming bytes other
  /// than the architecture's exact trap instruction makes the artifact fail
  /// verification instead of deferring discovery to process registration.
  public var trapEntryCount: Int
  /// Number of validated native exports in the `.dynsym`/`.dynstr` pair.
  /// Zero means the optional pair is absent; a malformed pair, duplicate
  /// export name, non-image target or function target that is not a typed
  /// landing pad makes the artifact fail verification instead of deferring
  /// discovery to pinned export-index construction.
  public var exportCount: Int
  /// Number of destination ranges in the signed image's validated linkage
  /// write set, or nil for an unsigned interchange artifact. Signed images
  /// are executable evidence, so verification composes the loader-linking
  /// production proof of every relocation destination, operand target, TLS
  /// reference, dispatch fallback, write overlap and GPU count against the
  /// same immutable bytes before reporting them. An unsigned intermediate is
  /// deliberately not a loader `InspectedImage` and is outside the signed
  /// process-image type flow, so that depth is not applicable to it.
  public var signedLinkageWriteCount: Int?
  /// Note 1, the 32 bytes of the BLAKE3 build identifier. For a signed image
  /// these bytes are inside what the signature covers; for both forms the
  /// consumer inspections recompute the identifier over the file before any
  /// report is made.
  public var buildID: [UInt8]
  /// Note 3 exactly as carried: the canonical entitlement array.
  public var entitlementBytes: [UInt8]
  public var entitlementCount: Int
  /// Note 4: build train, TIR version and expiry train in the note's order.
  public var buildTrain: KernelImageVersion
  public var tirVersion: KernelImageVersion
  public var expiryTrain: KernelImageVersion
  /// Note 5: the TVISA target name, how many feature names the set carries
  /// and the scalable-vector evidence.
  public var target: String
  public var featureCount: Int
  public var scalableVectors: KernelScalableVectors
  /// Note 7's profile and kind bytes.
  public var profile: UInt8
  public var kind: UInt8
  /// The zero-based memory extent of the artifact's singular executable
  /// PT_LOAD when exactly one exists.
  /// This is reporting over validated image structure. Boot-set verification
  /// requires it for the policy-named LibTessera member because section 10.1
  /// makes that member's system-call interval singular; other images may
  /// legitimately have no such singular interval.
  public var singularExecutableInterval: Range<UInt64>?
  /// Complete zero-based PT_LOAD image extent rounded up to the
  /// architecture page. This is the exact private reservation geometry of a
  /// kernel image, not the ELF file's byte length.
  public var imageExtentBytes: UInt64
  /// Strictest alignment required by any PT_LOAD header, never smaller than
  /// the architecture page.
  public var strictestLoadAlignment: UInt64
  /// Whether the image carries note 6. The signed note itself decides this;
  /// verification never treats finalization as a caller-supplied format flag.
  public var finalized: Bool
  /// Note 6's TVISA-input BLAKE3-256 bytes when the image is finalized.
  public var finalizerTVISAHash: [UInt8]?
  /// Note 6's finalizer-build BLAKE3-256 bytes when the image is finalized.
  public var finalizerBuildHash: [UInt8]?
}

/// Whether an already structurally validated kernel-profile artifact carries
/// section machinery Tarwin §7.5 and §8.1 forbid, or misshapes the allocated
/// inventory the kernel role does allow.
///
/// The generic native-image inventory necessarily admits executables,
/// frameworks and drivers with unwind tables, TLS templates, native-binding
/// sections and runtime metadata. The kernel-specific exception is narrower
/// and exact. Verification therefore narrows the consumer inventory itself:
/// allocated image content may be only the kernel's code, read-only, trap,
/// relocated-read-only, writable-data and zero-fill sections with their exact
/// protection spelling. Unwind machinery, TLS and the RELRO native binding
/// sections are foreign to that role even though other native roles use them.
/// PT_TLS is forbidden outright. Non-loaded metadata already constrained by
/// the generic Tessera inventory remains generic image evidence; this is
/// independent validation of the kernel-specific exception, not trust in the
/// producer's role choice.
func kernelProfileFormatViolation(_ raw: UnsafeRawBufferPointer) -> Bool {
  func u16(_ at: Int) -> UInt16 {
    UInt16(raw[at]) | UInt16(raw[at + 1]) << 8
  }
  func u32(_ at: Int) -> UInt32 {
    var value: UInt32 = 0
    for index in 0..<4 { value |= UInt32(raw[at + index]) << (index * 8) }
    return value
  }
  func u64(_ at: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { value |= UInt64(raw[at + index]) << (index * 8) }
    return value
  }
  guard raw.count >= 64 else { return true }
  let programsAt = Int(u64(32))
  let programCount = Int(u16(56))
  guard programsAt >= 64, programsAt + programCount * 56 <= raw.count else { return true }
  for index in 0..<programCount {
    if u32(programsAt + index * 56) == 7 { return true }
  }

  let sectionsAt = Int(u64(40))
  let sectionCount = Int(u16(60))
  let strings = Int(u16(62))
  if sectionsAt == 0 { return false }
  guard sectionCount > 0, strings > 0, strings < sectionCount,
    sectionsAt >= 64, sectionsAt + sectionCount * 64 <= raw.count
  else { return true }
  let stringHeader = sectionsAt + strings * 64
  let namesAt = Int(u64(stringHeader + 24))
  let namesCount = Int(u64(stringHeader + 32))
  guard namesAt >= 0, namesCount > 0, namesAt + namesCount <= raw.count else { return true }

  func name(_ section: Int) -> String? {
    let nameOffset = Int(u32(section))
    guard nameOffset < namesCount else { return nil }
    var end = namesAt + nameOffset
    let limit = namesAt + namesCount
    while end < limit && raw[end] != 0 { end += 1 }
    guard end < limit else { return nil }
    return String(decoding: raw[(namesAt + nameOffset)..<end], as: UTF8.self)
  }
  let allocated: UInt64 = 2
  let writable: UInt64 = 1
  let executable: UInt64 = 4
  let tls: UInt64 = 0x400
  for index in 1..<sectionCount where index != strings {
    let section = sectionsAt + index * 64
    guard let sectionName = name(section) else { return true }
    let type = u32(section + 4)
    let flags = u64(section + 8)
    let address = u64(section + 16)
    switch sectionName {
    case ".text.startup", ".text", ".text.cold":
      guard type == 1, flags == allocated | executable else { return true }
    case ".rodata", ".tirtrap":
      guard type == 1, flags == allocated else { return true }
    case ".eh_frame_hdr", ".eh_frame", ".tirlsda", ".tdata", ".tbss",
      ".tirimport", ".tirfeat":
      // IM-057 and IM-002: unwind and TLS machinery are kernel-specific
      // foreign mechanisms, and no allocated native-binding section is part
      // of the kernel's kept image inventory.
      return true
    case ".data.rel.ro":
      // Relocated read-only storage is writable before the loader's final
      // protection transition and immutable afterwards. Both spellings are
      // image evidence; execute and TLS are never part of either.
      guard type == 1, flags == allocated || flags == allocated | writable else { return true }
    case ".data":
      guard type == 1, flags == allocated | writable else { return true }
    case ".bss":
      guard type == 8, flags == allocated | writable else { return true }
    case ".tirload":
      guard type == 1, flags == 0, address == 0 else { return true }
    case ".note.tessera":
      guard type == 7, flags == 0, address == 0 else { return true }
    default:
      // The generic inventory has already excluded unknown names. Remaining
      // GPU/RIDL/dependency/bridge/runtime/initializer/export sections are
      // non-loaded metadata of the native format; role narrowing does not
      // rewrite that generic contract here, but they must stay non-loaded.
      guard flags == 0, address == 0 else { return true }
    }
    if flags & tls != 0 { return true }
  }
  return false
}

/// Count the entries of a canonical entitlement array whose spelling the
/// consumer inspection has already validated. Strings are counted at their
/// opening quote; inside a string a backslash escapes exactly the next byte
/// for the count's purposes because the canonical `\u00xx` units introduce
/// only hexadecimal digits after it, never a quote or comma.
func entitlementNameCount(_ bytes: [UInt8]) -> Int {
  var count = 0
  var inString = false
  var index = 0
  while index < bytes.count {
    let byte = bytes[index]
    if inString {
      if byte == 92 {
        index += 1
      } else if byte == 34 {
        inString = false
      }
    } else if byte == 34 {
      inString = true
      count += 1
    }
    index += 1
  }
  return count
}

private func little16(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> Int {
  Int(bytes[at]) | Int(bytes[at + 1]) << 8
}

/// Parse note 5's descriptor: length-prefixed target text, the feature count
/// with each length-prefixed feature, then the two scalable-vector bytes.
/// The consumer inspection has already validated the descriptor against the
/// machine; the parse here is reporting, with failure impossible but still
/// checked rather than assumed.
private func parseTargetNote(
  _ bytes: UnsafeRawBufferPointer, _ note: Range<Int>
) -> (target: String, features: Int, vectors: KernelScalableVectors)? {
  guard note.count >= 4 else { return nil }
  var at = note.lowerBound
  let end = note.upperBound
  let targetLength = little16(bytes, at)
  at += 2
  guard targetLength > 0, at + targetLength + 2 <= end else { return nil }
  let target = String(decoding: bytes[at..<(at + targetLength)], as: UTF8.self)
  at += targetLength
  let features = little16(bytes, at)
  at += 2
  for _ in 0..<features {
    guard at + 2 <= end else { return nil }
    let length = little16(bytes, at)
    at += 2
    guard length > 0, at + length <= end else { return nil }
    at += length
  }
  guard at + 2 == end else { return nil }
  let vectors: KernelScalableVectors
  switch (bytes[at], bytes[at + 1]) {
  case (0, 0): vectors = .agnostic
  case (1, let vscale) where vscale != 0: vectors = .fixed(vscale: vscale)
  default: return nil
  }
  return (target, features, vectors)
}

/// Artifact verification with the signed candidate it inspected. Keeping the
/// candidate lets native-image authentication continue from the one structural
/// proof instead of reparsing and rehashing the same immutable bytes.
struct InspectedImageArtifact {
  var verification: ImageVerification
  var signedImage: InspectedImage?
}

/// Inspect one artifact and produce its report. When `verifySignatureProof`
/// is false the caller must authenticate the candidate's hybrid signature
/// itself before using the image as signed evidence; native-image trust
/// authentication does exactly that while adding chain, revocation and time
/// evidence.
func inspectImageArtifact(
  _ image: [UInt8], architecture: KernelImageArchitecture, role: ImageRole,
  verifySignatureProof: Bool, finalizationEvidence: LoaderFinalizationEvidence? = nil
) -> Result<InspectedImageArtifact, ImageVerificationRejection> {
  image.withUnsafeBytes { raw in
    let machine = architecture.machine
    let requiresEntry = role.hasEntry
    let limit: UInt64 = role == .kernel ? kernelImageByteLimit : .max

    func unsignedArtifact(finalized: Bool) -> UnsignedArtifact? {
      guard let count = unsignedInspectionScratchCount(
        raw, machine: machine, addressLimit: limit, finalized: finalized,
        requiresEntry: requiresEntry)
      else { return nil }
      var scratch = [BlakeCv](repeating: zeroChainingValue, count: count)
      return scratch.withUnsafeMutableBufferPointer { buffer -> UnsignedArtifact? in
        inspectUnsignedArtifact(
          raw, machine: machine, addressLimit: limit, finalized: finalized,
          requiresEntry: requiresEntry, scratch: buffer)
      }
    }

    var signed = false
    var finalized = false
    var notes: ImageNotes?
    var signedImage: InspectedImage?
    var hasLoaderRecords = false
    if let artifact = unsignedArtifact(finalized: false) {
      notes = artifact.notes
      hasLoaderRecords = true
    } else if let artifact = unsignedArtifact(finalized: true) {
      finalized = true
      notes = artifact.notes
      hasLoaderRecords = true
    }
    if notes == nil {
      // Not an unsigned artifact. A signed image is evidence in two exact
      // steps: its structure must be the loader's signed-candidate shape, and
      // then the whole proof — recomputed identifier, transcript and both
      // signature values against the carried chain's leaf keys — must verify.
      // Structural validity without the proof is the signature failure
      // evidence; no structure at all is simply not an image of this role.
      // As in the kernel trust boundary, note 6 itself decides whether the
      // signed candidate is finalized; the signature covers that note either way.
      let signedFinalized: Bool
      if inspectELF(
        raw, target: machine, addressLimit: limit, finalized: false,
        requiresEntry: requiresEntry, requiresLoaderRecords: true) != nil
      {
        signedFinalized = false
      } else if inspectELF(
        raw, target: machine, addressLimit: limit, finalized: true,
        requiresEntry: requiresEntry, requiresLoaderRecords: true) != nil
      {
        signedFinalized = true
      } else {
        return .failure(.notAnImage)
      }
      guard
        let count = signingInspectionScratchCount(
          raw, machine: machine, addressLimit: limit, finalized: signedFinalized,
          requiresEntry: requiresEntry)
      else { return .failure(.signatureProofInvalid) }
      var scratch = [BlakeCv](repeating: zeroChainingValue, count: count)
      let candidate = scratch.withUnsafeMutableBufferPointer { buffer in
        inspectSigningCandidate(
          raw, machine: machine, addressLimit: limit, finalized: signedFinalized,
          requiresEntry: requiresEntry, scratch: buffer)
      }
      guard let candidate else { return .failure(.signatureProofInvalid) }
      if verifySignatureProof {
        guard imageSignatureProofIsValid(raw, inspected: candidate)
        else { return .failure(.signatureProofInvalid) }
      }
      signed = true
      finalized = signedFinalized
      notes = candidate.notes
      signedImage = candidate
      hasLoaderRecords = candidate.loaderRecords != nil
    }
    // The artifact proofs intentionally leave PT_TLS geometry to the TLS
    // consumer. Verification performs that admission exactly rather than
    // reporting a structurally ambiguous template as a verified image.
    guard validImageTLSHeaders(raw) else { return .failure(.notAnImage) }
    if role == .kernel, kernelProfileFormatViolation(raw) { return .failure(.notAnImage) }
    guard validNativeUnwindStructure(raw, architecture: architecture),
      let initializerCount = verifiedNativeInitializerCount(raw, architecture: architecture),
      let trapEntryCount = verifiedNativeTrapEntryCount(raw, architecture: architecture),
      let exportCount = verifiedNativeExportCount(raw, architecture: architecture, role: role),
      !role.requiresProcessStartEntry || validNativeProcessExecutableEntry(raw, architecture: architecture)
    else { return .failure(.notAnImage) }
    guard let notes, let buildID = notes.buildID, let entitlements = notes.entitlements,
      let train = notes.train, let target = notes.target, let profile = notes.profile,
      train.count == 9, profile.count == 2
    else { return .failure(.notAnImage) }

    let descriptor = role.profileDescriptor
    let foundProfile = raw[profile.lowerBound]
    let foundKind = raw[profile.lowerBound + 1]
    guard foundProfile == descriptor[0], foundKind == descriptor[1] else {
      return .failure(.roleMismatch(profile: foundProfile, kind: foundKind))
    }
    guard let targetNote = parseTargetNote(raw, target) else { return .failure(.notAnImage) }

    var finalizerTVISAHash: [UInt8]?
    var finalizerBuildHash: [UInt8]?
    if let finalizer = notes.finalizer {
      guard finalizer.count == 64 else { return .failure(.notAnImage) }
      finalizerTVISAHash = Array(raw[finalizer.lowerBound..<(finalizer.lowerBound + 32)])
      finalizerBuildHash = Array(raw[(finalizer.lowerBound + 32)..<finalizer.upperBound])
      if let finalizationEvidence,
        !loaderFinalizationEvidenceMatches(raw, note: finalizer, evidence: finalizationEvidence)
      {
        return .failure(.finalizationEvidenceMismatch)
      }
    } else if finalizationEvidence != nil {
      return .failure(.finalizationEvidenceWithoutNote)
    }

    // Entry and segment census come from the ELF header of bytes whose whole
    // layout the inspection just proved; the census is reporting, never
    // admission evidence of its own.
    func u64at(_ at: Int) -> UInt64 {
      var value: UInt64 = 0
      for index in 0..<8 { value |= UInt64(raw[at + index]) << (index * 8) }
      return value
    }
    func u16at(_ at: Int) -> Int {
      Int(raw[at]) | Int(raw[at + 1]) << 8
    }
    let entry = u64at(24)
    var census = ImageSegmentCensus()
    var zeroBasedImageEnd: UInt64 = 0
    var strictestLoadAlignment = architecture.pageBytes
    let programsAt = Int(u64at(32))
    let programCount = u16at(56)
    for index in 0..<programCount {
      let at = programsAt + index * 56
      guard at + 56 <= raw.count else { break }
      census.programHeaders += 1
      var type: UInt32 = 0
      var flags: UInt32 = 0
      for byte in 0..<4 {
        type |= UInt32(raw[at + byte]) << (byte * 8)
        flags |= UInt32(raw[at + 4 + byte]) << (byte * 8)
      }
      switch type {
      case 1:
        census.loads += 1
        let virtualAddress = u64at(at + 16)
        let memoryBytes = u64at(at + 40)
        strictestLoadAlignment = max(strictestLoadAlignment, max(1, u64at(at + 48)))
        guard memoryBytes <= UInt64.max - virtualAddress else { return .failure(.notAnImage) }
        zeroBasedImageEnd = max(zeroBasedImageEnd, virtualAddress + memoryBytes)
        switch flags {
        case 4: census.readOnlyLoads += 1
        case 5: census.readExecuteLoads += 1
        case 6: census.readWriteLoads += 1
        default: census.otherProtectionLoads += 1
        }
      case 4: census.noteDescriptions += 1
      case 7: census.tlsDescriptions += 1
      case 0x6474_e552: census.relroDescriptions += 1
      default: census.otherHeaders += 1
      }
    }
    let page = architecture.pageBytes
    guard zeroBasedImageEnd != 0, zeroBasedImageEnd <= UInt64.max - (page - 1)
    else { return .failure(.notAnImage) }
    let imageExtentBytes = (zeroBasedImageEnd + page - 1) & ~(page - 1)

    // A signed artifact is executable evidence, not merely interchange
    // structure. Before reporting it, derive the reservation through the
    // loader's production placement requirement (including the process image
    // window), require it to agree with the report's independent zero-based
    // census, and prove the complete `.tirload` write contract through the
    // loader-linking implementation the process loader itself uses.
    // Verification intentionally does not forge an `InspectedImage` for the
    // unsigned intermediate: the loader keeps that type distinction because
    // an unsigned artifact is not a signed process-image candidate.
    var signedLinkageWriteCount: Int?
    if signed {
      guard let signedImage,
        let reservation = imageReservationRequirement(
          signedImage, file: raw, machine: machine),
        reservation.bytes == imageExtentBytes,
        reservation.alignment == strictestLoadAlignment,
        let linkageWrites = verifiedNativeLinkageWriteCount(
          raw, image: signedImage, machine: machine, reservationBytes: reservation.bytes)
      else { return .failure(.notAnImage) }
      signedLinkageWriteCount = linkageWrites
    }

    let segments = census.loads
    let entitlementArray = Array(raw[entitlements])
    func version(_ at: Int) -> KernelImageVersion {
      KernelImageVersion(
        year: raw[train.lowerBound + at], month: raw[train.lowerBound + at + 1],
        week: raw[train.lowerBound + at + 2])
    }
    return .success(
      InspectedImageArtifact(
        verification: ImageVerification(
          signed: signed, entry: entry, loadSegments: segments,
          segmentCensus: census, hasLoaderRecords: hasLoaderRecords,
          initializerCount: initializerCount, trapEntryCount: trapEntryCount,
          exportCount: exportCount, signedLinkageWriteCount: signedLinkageWriteCount,
          buildID: Array(raw[buildID]),
          entitlementBytes: entitlementArray,
          entitlementCount: entitlementNameCount(entitlementArray),
          buildTrain: version(0), tirVersion: version(3), expiryTrain: version(6),
          target: targetNote.target, featureCount: targetNote.features,
          scalableVectors: targetNote.vectors, profile: foundProfile, kind: foundKind,
          singularExecutableInterval: libTesseraSystemCallImageInterval(
            raw, architecture: architecture),
          imageExtentBytes: imageExtentBytes, strictestLoadAlignment: strictestLoadAlignment,
          finalized: finalized, finalizerTVISAHash: finalizerTVISAHash,
          finalizerBuildHash: finalizerBuildHash),
        signedImage: signedImage))
  }
}

/// Verify one image artifact against the consumer inspections of the loader
/// for `architecture`, requiring note 7 to be `role`'s profile and kind.
/// The kernel role is held to the kernel image's byte limit exactly as
/// tarboot holds it; the other roles are verified against the same proofs at
/// the unrestricted address limit the producer proves them with.
///
/// Finalization is self-describing: note 6 decides whether the finalized or
/// unfinalized consumer inspection applies. Supplying `finalizationEvidence`
/// additionally requires that note to exist and match both independent hashes
/// byte for byte; it never makes an unfinalized image finalizable after the
/// fact.
public func verifyImageArtifact(
  _ image: [UInt8], architecture: KernelImageArchitecture, role: ImageRole = .kernel,
  finalizationEvidence: LoaderFinalizationEvidence? = nil
) throws(ImageVerificationRejection) -> ImageVerification {
  switch inspectImageArtifact(
    image, architecture: architecture, role: role, verifySignatureProof: true,
    finalizationEvidence: finalizationEvidence)
  {
  case .success(let artifact): return artifact.verification
  case .failure(let rejection): throw rejection
  }
}

/// Verify one kernel image and return the exact measured placement geometry
/// its PT_LOAD headers prove.
///
/// This is the bridge between image-format validation and §7.6 placement:
/// the extent is the rounded zero-based image memory span and the alignment
/// is the strictest load-segment requirement, both recomputed from bytes that
/// passed the complete image proof. Callers must use this geometry for the
/// physical reservation and handoff validation rather than the ELF file size
/// or an independent allocation size.
public func verifyKernelImagePlacementGeometry(
  _ image: [UInt8], architecture: KernelImageArchitecture
) throws(ImageVerificationRejection) -> KernelImagePlacementGeometry {
  let verification = try verifyImageArtifact(image, architecture: architecture, role: .kernel)
  guard let geometry = KernelImagePlacementGeometry(
    architecture: architecture, bytes: verification.imageExtentBytes,
    alignment: verification.strictestLoadAlignment)
  else { throw .notAnImage }
  return geometry
}
