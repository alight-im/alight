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
  verifySignatureProof: Bool
) -> Result<InspectedImageArtifact, ImageVerificationRejection> {
  image.withUnsafeBytes { raw in
    let machine = architecture.machine
    let requiresEntry = role.hasEntry
    let limit: UInt64 = role == .kernel ? kernelImageByteLimit : .max

    var signed = false
    var notes: ImageNotes?
    var signedImage: InspectedImage?
    var hasLoaderRecords = false
    if let count = unsignedInspectionScratchCount(
      raw, machine: machine, addressLimit: limit, finalized: false,
      requiresEntry: requiresEntry)
    {
      var scratch = [BlakeCv](repeating: zeroChainingValue, count: count)
      let artifact = scratch.withUnsafeMutableBufferPointer { buffer in
        inspectUnsignedArtifact(
          raw, machine: machine, addressLimit: limit, finalized: false,
          requiresEntry: requiresEntry, scratch: buffer)
      }
      if let artifact {
        notes = artifact.notes
        hasLoaderRecords = true
      }
    }
    if notes == nil {
      // Not an unsigned artifact. A signed image is evidence in two exact
      // steps: its structure must be the loader's signed-candidate shape, and
      // then the whole proof — recomputed identifier, transcript and both
      // signature values against the carried chain's leaf keys — must verify.
      // Structural validity without the proof is the signature failure
      // evidence; no structure at all is simply not an image of this role.
      guard
        inspectELF(
          raw, target: machine, addressLimit: limit, finalized: false,
          requiresEntry: requiresEntry, requiresLoaderRecords: true) != nil
      else { return .failure(.notAnImage) }
      guard
        let count = signingInspectionScratchCount(
          raw, machine: machine, addressLimit: limit, finalized: false,
          requiresEntry: requiresEntry)
      else { return .failure(.signatureProofInvalid) }
      var scratch = [BlakeCv](repeating: zeroChainingValue, count: count)
      let candidate = scratch.withUnsafeMutableBufferPointer { buffer in
        inspectSigningCandidate(
          raw, machine: machine, addressLimit: limit, finalized: false,
          requiresEntry: requiresEntry, scratch: buffer)
      }
      guard let candidate else { return .failure(.signatureProofInvalid) }
      if verifySignatureProof {
        guard imageSignatureProofIsValid(raw, inspected: candidate)
        else { return .failure(.signatureProofInvalid) }
      }
      signed = true
      notes = candidate.notes
      signedImage = candidate
      hasLoaderRecords = candidate.loaderRecords != nil
    }
    // The artifact proofs intentionally leave PT_TLS geometry to the TLS
    // consumer. Verification performs that admission exactly rather than
    // reporting a structurally ambiguous template as a verified image.
    guard validImageTLSHeaders(raw) else { return .failure(.notAnImage) }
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
          buildID: Array(raw[buildID]),
          entitlementBytes: entitlementArray,
          entitlementCount: entitlementNameCount(entitlementArray),
          buildTrain: version(0), tirVersion: version(3), expiryTrain: version(6),
          target: targetNote.target, featureCount: targetNote.features,
          scalableVectors: targetNote.vectors, profile: foundProfile, kind: foundKind),
        signedImage: signedImage))
  }
}

/// Verify one image artifact against the consumer inspections of the loader
/// for `architecture`, requiring note 7 to be `role`'s profile and kind.
/// The kernel role is held to the kernel image's byte limit exactly as
/// tarboot holds it; the other roles are verified against the same proofs at
/// the unrestricted address limit the producer proves them with.
public func verifyImageArtifact(
  _ image: [UInt8], architecture: KernelImageArchitecture, role: ImageRole = .kernel
) throws(ImageVerificationRejection) -> ImageVerification {
  switch inspectImageArtifact(
    image, architecture: architecture, role: role, verifySignatureProof: true)
  {
  case .success(let artifact): return artifact.verification
  case .failure(let rejection): throw rejection
  }
}
