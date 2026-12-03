public func nativeSigningID(
  _ bytes: UnsafeRawBufferPointer, image: InspectedImage,
  scratch: UnsafeMutableBufferPointer<BlakeCv>
) -> BlakeCv? {
  guard let id = image.notes.buildID, let range = image.notes.signature,
    let env = HybridEnvelope(bytes, descriptor: range)
  else { return nil }
  let chainBytes = UnsafeRawBufferPointer(rebasing: bytes[env.chain])
  guard CertificateChainJSON(chainBytes) != nil else { return nil }
  return digestImage(
    bytes, zeros: id, omit: env.ed25519.lowerBound..<env.mldsa65.upperBound, stack: scratch)
}

/// Account one transcript field without constructing a temporary table in
/// kernel signing code. Nil means the field or total size is not representable.
private func signingMessageSizeAfter(
  _ range: Range<Int>, sized: Bool, imageBytes: Int, priorBytes: Int
) -> Int? {
  let lengthBytes = sized ? 4 : 0
  guard range.lowerBound >= 0, range.upperBound <= imageBytes,
    UInt32(exactly: range.count) != nil,
    priorBytes <= Int.max - lengthBytes,
    range.count <= Int.max - priorBytes - lengthBytes
  else { return nil }
  return priorBytes + lengthBytes + range.count
}


/// Exact byte count of the canonical native-image signing transcript, or nil
/// when a note range is malformed or the count is not representable. This is
/// the sizing counterpart of `nativeSigningMessage`; it performs no write.
public func nativeSigningMessageByteCount(
  _ bytes: UnsafeRawBufferPointer, notes: ImageNotes
) -> Int? {
  let domain: StaticString = "Tarwin native image v1"
  guard let id = notes.buildID, let train = notes.train, let target = notes.target,
    let ent = notes.entitlements
  else { return nil }
  var needed = domain.utf8CodeUnitCount + 1
  guard let afterID = signingMessageSizeAfter(id, sized: false, imageBytes: bytes.count, priorBytes: needed)
  else { return nil }
  needed = afterID
  guard let afterTrain = signingMessageSizeAfter(
    train, sized: true, imageBytes: bytes.count, priorBytes: needed)
  else { return nil }
  needed = afterTrain
  guard let afterTarget = signingMessageSizeAfter(
    target, sized: true, imageBytes: bytes.count, priorBytes: needed)
  else { return nil }
  needed = afterTarget
  return signingMessageSizeAfter(ent, sized: true, imageBytes: bytes.count, priorBytes: needed)
}

/// The caller supplies disjoint scratch. The returned count excludes the
/// unused tail; sign precisely that prefix.
public func nativeSigningMessage(
  _ bytes: UnsafeRawBufferPointer, notes: ImageNotes, into output: UnsafeMutableRawBufferPointer
) -> Int? {
  let domain: StaticString = "Tarwin native image v1"
  guard let id = notes.buildID, let train = notes.train, let target = notes.target,
    let ent = notes.entitlements
  else { return nil }
  // Preflight the complete message before writing one byte. The output is a
  // signing input owned by the caller; a short or aliased buffer must not
  // become a partially formed signature oracle.
  guard let needed = nativeSigningMessageByteCount(bytes, notes: notes),
    output.count >= needed,
    let inputRange = relocationExtent(bytes.baseAddress, bytes.count),
    let outputRange = relocationExtent(UnsafeRawPointer(output.baseAddress), output.count),
    !inputRange.overlaps(outputRange)
  else { return nil }
  var pos = 0
  for i in 0..<domain.utf8CodeUnitCount {
    output[pos] = domain.utf8Start[i]
    pos += 1
  }
  output[pos] = 0
  pos += 1
  func append(_ range: Range<Int>, _ sized: Bool, _ p: inout Int) {
    if sized {
      for i in 0..<4 {
        output[p] = UInt8(truncatingIfNeeded: range.count >> (i * 8))
        p += 1
      }
    }
    for i in range {
      output[p] = bytes[i]
      p += 1
    }
  }
  append(id, false, &pos)
  append(train, true, &pos)
  append(target, true, &pos)
  append(ent, true, &pos)
  return pos
}

/// Validates structural metadata, page separation, all loader records and
/// the canonical ID. Do not map, bind, or execute without authenticating both
/// signatures, the identity chain, platform policy, train and actual CPU.
/// Size `scratch` with `signingInspectionScratchCount` for the same image:
/// beyond the BLAKE3 tree stack, relocation validation needs room for decoded
/// relocation destinations and, for TLD1 v2, eight bytes per dispatch set.
public func inspectSigningCandidate(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, scratch: UnsafeMutableBufferPointer<BlakeCv>
) -> InspectedImage? {
  parsedSigningCandidate(
    bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
    requiresEntry: requiresEntry, scratch: scratch)?.0
}

/// What structural inspection found in a signed image.
enum SigningCandidateDiagnosis {
  /// Well formed, and note 1 is the digest of these bytes.
  case parsed(InspectedImage, LoaderDirectory, Range<Int>, BlakeCv)
  /// Not an image of this profile and machine.
  case malformed
  /// Well formed, but note 1 is not the digest of these bytes: content
  /// changed after signing.  The signature covers note 1, so this is an
  /// image whose signature does not verify, never a malformed one.
  case contentAltered
}

func diagnosedSigningCandidate(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, scratch: UnsafeMutableBufferPointer<BlakeCv>
) -> SigningCandidateDiagnosis {
  guard
    let image = inspectELF(
      bytes, target: machine, addressLimit: addressLimit, finalized: finalized,
      requiresEntry: requiresEntry, requiresLoaderRecords: true),
    let root = nativeSigningID(bytes, image: image, scratch: scratch),
    let (directory, section) = validatedMetadata(
      bytes, image: image, machine: machine, addressLimit: addressLimit, finalized: finalized,
      root: root, scratch: UnsafeMutableRawBufferPointer(scratch), checksBuildIdentifier: false),
    let id = image.notes.buildID
  else { return .malformed }
  guard buildIdentifierNote(bytes, id, records: root) else { return .contentAltered }
  return .parsed(image, directory, section, root)
}

func parsedSigningCandidateWithRoot(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, scratch: UnsafeMutableBufferPointer<BlakeCv>
) -> (InspectedImage, LoaderDirectory, Range<Int>, BlakeCv)? {
  switch diagnosedSigningCandidate(
    bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
    requiresEntry: requiresEntry, scratch: scratch)
  {
  case .parsed(let image, let directory, let section, let root):
    return (image, directory, section, root)
  case .malformed, .contentAltered: return nil
  }
}

func parsedSigningCandidate(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, scratch: UnsafeMutableBufferPointer<BlakeCv>
) -> (InspectedImage, LoaderDirectory, Range<Int>)? {
  guard let (image, directory, section, _) = parsedSigningCandidateWithRoot(
    bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
    requiresEntry: requiresEntry, scratch: scratch)
  else { return nil }
  return (image, directory, section)
}

public func bootSetDigest(
  _ bytes: UnsafeRawBufferPointer, scratch: UnsafeMutableBufferPointer<BlakeCv>
) -> BlakeCv? {
  digestImage(bytes, zeros: 0..<0, stack: scratch)
}
