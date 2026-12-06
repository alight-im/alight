import TarwinImage
import TarwinLoader

/// Rejection evidence for finalizing a native image. Finalization is an
/// offline transformation of an unsigned image: it adds note 6 and recomputes
/// the image build identifier over the enlarged artifact. Signed images are
/// refused because changing any byte after signature creation invalidates the
/// hybrid proof.
public enum NativeImageFinalizationRejection: Error, Equatable, Sendable {
  /// The input is not a verified unsigned artifact of the requested role.
  case malformedImage
  /// The input already carries note 6; finalization is not additive or
  /// repeatable.
  case alreadyFinalized
  /// The input carries note 2. Sign only after finalization so the signature
  /// covers the finalizer evidence.
  case signedImage
  /// The transformed artifact failed the same independent consumer inspection
  /// used by verification. This is internal evidence of a finalizer defect.
  case rejectedByLoader
}

private func finalizerBytes(_ value: BlakeCv) -> [UInt8] {
  [value.w0, value.w1, value.w2, value.w3, value.w4, value.w5, value.w6, value.w7]
    .flatMap(le32)
}

private func writeLE64(_ value: UInt64, into bytes: inout [UInt8], at: Int) {
  for index in 0..<8 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

private func readLE16(_ bytes: [UInt8], at: Int) -> UInt16 {
  UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
}

private func readLE32(_ bytes: [UInt8], at: Int) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<4 { value |= UInt32(bytes[at + index]) << (index * 8) }
  return value
}

private func readLE64(_ bytes: [UInt8], at: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= UInt64(bytes[at + index]) << (index * 8) }
  return value
}

/// Add finalization note 6 to a verified unsigned native image and return the
/// enlarged artifact.
///
/// `evidence` is the two-hash finalization input exactly as TVISA section 20.3
/// names it: the BLAKE3-256 of the TVISA input image followed by the
/// BLAKE3-256 of the finalizer build. The bytes are copied into one standard
/// ELF note with name `Tessera` and type 6. The finalizer then recomputes
/// note 1 because the image bytes have changed. The returned artifact is still
/// unsigned; signing must happen after this transformation so both hybrid
/// signatures cover note 6 and the final build identifier.
///
/// The implementation does not mutate or compact the original note bytes in
/// place. It copies the verified note stream to newly aligned unallocated file
/// space, retargets the single `PT_NOTE` program header and `.note.tessera`
/// section to that stream, and leaves the obsolete bytes unreferenced. This
/// avoids shifting `.tirload`, pass-through metadata, string tables and the
/// section table; no loader-visible section moves and no alignment invariant
/// is weakened.
public func finalizeNativeImage(
  _ image: [UInt8], architecture: KernelImageArchitecture, role: ImageRole = .kernel,
  evidence: LoaderFinalizationEvidence
) throws(NativeImageFinalizationRejection) -> [UInt8] {
  let verified: ImageVerification
  do {
    verified = try verifyImageArtifact(image, architecture: architecture, role: role)
  } catch {
    throw .malformedImage
  }
  guard !verified.signed else { throw .signedImage }
  guard !verified.finalized else { throw .alreadyFinalized }
  guard image.count >= 64, image.count <= Int(UInt32.max) else { throw .malformedImage }

  let programOffset = Int(readLE64(image, at: 32))
  let programCount = Int(readLE16(image, at: 56))
  let sectionOffset = Int(readLE64(image, at: 40))
  let sectionCount = Int(readLE16(image, at: 60))
  guard programOffset >= 64, programCount > 0,
    programOffset + programCount * 56 <= image.count,
    sectionOffset >= 64, sectionCount > 0,
    sectionOffset + sectionCount * 64 <= image.count
  else { throw .malformedImage }

  var noteProgram: Int?
  for index in 0..<programCount {
    let at = programOffset + index * 56
    if readLE32(image, at: at) == 4 {
      guard noteProgram == nil else { throw .malformedImage }
      noteProgram = at
    }
  }
  guard let noteProgram else { throw .malformedImage }
  let oldNoteOffset = Int(readLE64(image, at: noteProgram + 8))
  let oldNoteSize = Int(readLE64(image, at: noteProgram + 32))
  guard oldNoteOffset >= 0, oldNoteSize > 0, oldNoteOffset + oldNoteSize <= image.count
  else { throw .malformedImage }

  var noteSection: Int?
  for index in 1..<sectionCount {
    let at = sectionOffset + index * 64
    guard readLE64(image, at: at + 24) <= UInt64(image.count),
      readLE64(image, at: at + 32) <= UInt64(image.count)
    else { throw .malformedImage }
    if readLE32(image, at: at + 4) == 7 {
      guard noteSection == nil else { throw .malformedImage }
      noteSection = at
    }
  }
  guard let noteSection,
    Int(readLE64(image, at: noteSection + 24)) == oldNoteOffset,
    Int(readLE64(image, at: noteSection + 32)) == oldNoteSize
  else { throw .malformedImage }

  // Locate note 1's zeroed 32-byte descriptor in the verified note stream.
  // Verification has already proved exact note cardinality and framing; this
  // scan only translates that proof into the descriptor file position needed
  // for canonical recomputation.
  var position = oldNoteOffset
  let noteEnd = oldNoteOffset + oldNoteSize
  var buildIDRelative: Int?
  while position < noteEnd {
    guard noteEnd - position >= 12 else { throw .malformedImage }
    let nameBytes = Int(readLE32(image, at: position))
    let descriptorBytes = Int(readLE32(image, at: position + 4))
    let type = readLE32(image, at: position + 8)
    guard nameBytes == 8, position + 12 + nameBytes <= noteEnd else { throw .malformedImage }
    let descriptorAt = position + 12 + ((nameBytes + 3) & ~3)
    let paddedDescriptorBytes = (descriptorBytes + 3) & ~3
    guard descriptorAt + paddedDescriptorBytes <= noteEnd else { throw .malformedImage }
    if type == 1 {
      guard descriptorBytes == 32, buildIDRelative == nil else { throw .malformedImage }
      buildIDRelative = descriptorAt - oldNoteOffset
    }
    position = descriptorAt + paddedDescriptorBytes
  }
  guard position == noteEnd, let buildIDRelative else { throw .malformedImage }

  var output = image
  while output.count % 4 != 0 { output.append(0) }
  let newNoteOffset = output.count
  output += image[oldNoteOffset..<noteEnd]
  output += le32(8) + le32(64) + le32(6)
  output += Array("Tessera\0".utf8)
  output += finalizerBytes(evidence.tvisaInput)
  output += finalizerBytes(evidence.libtirrtBuild)
  let newNoteSize = output.count - newNoteOffset

  writeLE64(UInt64(newNoteOffset), into: &output, at: noteProgram + 8)
  writeLE64(UInt64(newNoteSize), into: &output, at: noteProgram + 32)
  writeLE64(UInt64(newNoteSize), into: &output, at: noteProgram + 40)
  writeLE64(UInt64(newNoteOffset), into: &output, at: noteSection + 24)
  writeLE64(UInt64(newNoteSize), into: &output, at: noteSection + 32)

  let newBuildIDAt = newNoteOffset + buildIDRelative
  for index in 0..<32 { output[newBuildIDAt + index] = 0 }
  var scratch = [BlakeCv](repeating: zeroChainingValue, count: 54)
  let root = output.withUnsafeBytes { bytes in
    scratch.withUnsafeMutableBufferPointer { buffer in
      unsignedBuildID(bytes, descriptor: newBuildIDAt..<(newBuildIDAt + 32), scratch: buffer)
    }
  }
  guard let root else { throw .rejectedByLoader }
  let digest = finalizerBytes(root)
  output.replaceSubrange(newBuildIDAt..<(newBuildIDAt + 32), with: digest)

  do {
    let final = try verifyImageArtifact(
      output, architecture: architecture, role: role, finalizationEvidence: evidence)
    guard final.finalized, final.finalizerTVISAHash == finalizerBytes(evidence.tvisaInput),
      final.finalizerBuildHash == finalizerBytes(evidence.libtirrtBuild)
    else { throw NativeImageFinalizationRejection.rejectedByLoader }
  } catch let failure as NativeImageFinalizationRejection {
    throw failure
  } catch {
    throw .rejectedByLoader
  }
  return output
}
