import KCore
import TarwinSecurity

/// The signed kernel image as its build identifier covers it: the 32-byte
/// note 1 descriptor reads as zero and the two signature values of note 2 are
/// absent from the stream (section 7.1: "BLAKE3-256 of the image without its
/// signature"). The certificate chain stays in the stream, so the identifier
/// binds the chain the signatures are checked against.
private struct KernelIdentityBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  let zeros: Range<Int>
  let omit: Range<Int>

  func byteCount() -> UInt64 { UInt64(bytes.count - omit.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    var index = Int(offset)
    if index >= omit.lowerBound { index += omit.count }
    return zeros.contains(index) ? 0 : bytes[index]
  }
}

private func kernelNoteRange(_ range: Range<Int>?, in count: Int) -> Range<Int>? {
  guard let range, range.lowerBound >= 0, range.upperBound <= count,
    UInt32(exactly: range.count) != nil
  else { return nil }
  return range
}

/// Exact byte count of the native-image signing transcript of section 7.1's
/// note 2 for this kernel image, or nil when a required note is absent. The
/// transcript is `"Tarwin native image v1" || NUL || build identifier ||
/// len32(train) || train || len32(target) || target || len32(entitlements) ||
/// entitlements`, lengths little-endian: the same bytes the kernel's loader
/// verifies for every other image.
public func bootKernelSigningTranscriptBytes(
  kernel: UnsafeRawBufferPointer, notes: ImageNotes
) -> Int? {
  guard let id = kernelNoteRange(notes.buildID, in: kernel.count), id.count == 32,
    let train = kernelNoteRange(notes.train, in: kernel.count),
    let target = kernelNoteRange(notes.target, in: kernel.count),
    let entitlements = kernelNoteRange(notes.entitlements, in: kernel.count)
  else { return nil }
  var total = 22 + 1 + 32
  let counts: InlineArray<3, Int> = [train.count, target.count, entitlements.count]
  for index in counts.indices {
    guard counts[index] <= Int.max - 4 - total else { return nil }
    total += 4 + counts[index]
  }
  return total
}

/// The production `kernelAdmission` boundary of `installMeasuredKernel`:
/// authenticate the kernel image's own section 7.1 signature note before one
/// byte of it is installed.
///
/// In order, over the exact immutable kernel member of the authenticated
/// archive: the note 2 envelope is structurally one TSG1 hybrid envelope; the
/// build identifier in note 1 equals the BLAKE3-256 of the image with the
/// identifier zeroed and both signature values removed; that identifier is not
/// revoked; and both the Ed25519 and the ML-DSA-65 signature verify over the
/// transcript of build identifier, train, CPU target and entitlements against
/// a certificate chain whose root the installation enrolled, valid at the
/// trusted instant `at` and not revoked. Train expiry, CPU target coverage and
/// the kernel profile are checked by `installMeasuredKernel` around this call
/// from the same notes; because the transcript covers those notes, they are
/// authenticated here.
///
/// `transcriptScratch` must hold `bootKernelSigningTranscriptBytes` bytes and
/// be disjoint from the kernel and from every workspace buffer. Size the
/// workspace with `bootKernelAuthenticationBufferSizes`. Returns the enrolled
/// class of the chain that signed this exact kernel, or nil for any failure;
/// there is no unsigned or single-algorithm fallback. Decision BO-052: the
/// caller boots only when this class is the class that signed the boot set.
public func authenticateBootKernelImage(
  kernel: UnsafeRawBufferPointer,
  notes: ImageNotes,
  revocations: RevocationWireList,
  at: Int64,
  transcriptScratch: UnsafeMutableRawBufferPointer,
  digestScratch: inout BootBlake3Scratch,
  workspace: BootSignatureAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> BootSignerClass?
) -> BootSignerClass? {
  guard let needed = bootKernelSigningTranscriptBytes(kernel: kernel, notes: notes),
    transcriptScratch.count >= needed, transcriptScratch.baseAddress != nil,
    let id = notes.buildID, let train = notes.train, let target = notes.target,
    let entitlements = notes.entitlements,
    let signature = kernelNoteRange(notes.signature, in: kernel.count),
    let envelope = HybridEnvelope(kernel, descriptor: signature),
    !id.overlaps(signature)
  else { return nil }
  let transcript = UnsafeMutableRawBufferPointer(
    start: transcriptScratch.baseAddress, count: needed)
  let envelopeBytes = UnsafeRawBufferPointer(rebasing: kernel[signature])
  guard bootInputScratchDisjoint(kernel, transcript),
    let digest = bootBlake3(
      KernelIdentityBytes(
        bytes: kernel, zeros: id,
        omit: envelope.ed25519.lowerBound..<envelope.mldsa65.upperBound),
      offset: 0,
      length: UInt64(kernel.count - envelope.ed25519.count - envelope.mldsa65.count),
      scratch: &digestScratch)
  else { return nil }
  var different: UInt8 = 0
  for index in 0..<32 { different |= kernel[id.lowerBound + index] ^ digest[index] }
  guard different == 0,
    !nativeImageBuildIdentifierRevoked(kernel, note: id, revocations: revocations)
  else { return nil }

  let domain: StaticString = "Tarwin native image v1"
  var position = 0
  for index in 0..<domain.utf8CodeUnitCount {
    transcript[position] = domain.utf8Start[index]
    position += 1
  }
  transcript[position] = 0
  position += 1
  for index in id {
    transcript[position] = kernel[index]
    position += 1
  }
  let fields: InlineArray<3, Range<Int>> = [train, target, entitlements]
  for field in fields.indices {
    let range = fields[field]
    for shift in 0..<4 {
      transcript[position] = UInt8(truncatingIfNeeded: range.count >> (shift * 8))
      position += 1
    }
    for index in range {
      transcript[position] = kernel[index]
      position += 1
    }
  }
  guard position == needed else { return nil }
  return authenticateBootDetachedSignature(
    message: UnsafeRawBufferPointer(transcript), envelope: envelopeBytes,
    revocations: revocations, at: at, workspace: workspace, trustStore: trustStore)
}

/// Authenticate any native boot image with the production kernel-image
/// boundary. The transcript, build-identifier and hybrid-proof format are the
/// native-image format of section 7.1; the kernel-specific name of the
/// implementation is historical. Boot-set early images use this wrapper so
/// image-role wording cannot become a second verification implementation.
public func authenticateBootNativeImage(
  image: UnsafeRawBufferPointer,
  notes: ImageNotes,
  revocations: RevocationWireList,
  at: Int64,
  transcriptScratch: UnsafeMutableRawBufferPointer,
  digestScratch: inout BootBlake3Scratch,
  workspace: BootSignatureAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> BootSignerClass?
) -> BootSignerClass? {
  authenticateBootKernelImage(
    kernel: image, notes: notes, revocations: revocations, at: at,
    transcriptScratch: transcriptScratch, digestScratch: &digestScratch,
    workspace: workspace, trustStore: trustStore)
}

/// Exact workspace sizes for the kernel image's note 2 envelope, or nil when
/// the image carries no structurally valid signature note.
public func bootKernelAuthenticationBufferSizes(
  kernel: UnsafeRawBufferPointer, notes: ImageNotes
) -> BootSignatureAuthenticationBufferSizes? {
  guard let signature = kernelNoteRange(notes.signature, in: kernel.count) else { return nil }
  return bootSignatureAuthenticationBufferSizes(
    envelope: UnsafeRawBufferPointer(rebasing: kernel[signature]))
}
