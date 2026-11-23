import TarwinLoader
import TarwinSecurity
import TarwinSecurityKernel

// A loaded image instance, from authentication to unload, against the
// kernel's protected code-signing records: `nameImage(_:train:)` once the
// image is admitted, `markExecutable` after its relocated data is read-only
// (section 7.2 step 3), `pageIn` on every page-in of a code page (section
// 25.3 rule 2), `unload` when the last mapping of the instance is gone.

extension KernelProtectedData {
  /// Records the admitted image `segment` belongs to as `loading`. `train`
  /// is the train the image cache holds it under (section 7.2).
  public func nameImage(_ segment: NativeExecutableSegment, train: UInt32) -> CodeSigningNaming {
    nameImage(
      source: .verifiedImage, identity: segment.codeSigningIdentity,
      canonicalByteCount: segment.canonicalByteCount, train: train)
  }

  /// Pages in one code page of the image instance `image` names. The frame
  /// is verified against the image's build identifier on every call, on the
  /// calling CPU and outside the store lock, so page-ins on several CPUs
  /// verify at once. A frame that fails marks the instance `invalid` through
  /// the gated writer of the CPU the store runs on, and no page of that
  /// instance is published afterwards; the caller terminates the process
  /// with the reason the result carries. `.notExecutable`, with nothing
  /// stored, when the record does not say this instance is executable.
  ///
  /// The cost is the verification of one page: it does not depend on how
  /// many images are loaded.
  public func pageIn(
    _ segment: NativeExecutableSegment, image: CodeSigningReference, pageRVA: UInt64,
    frame: UnsafeMutableBufferPointer<UInt8>, witnesses: UnsafeBufferPointer<UInt8>
  ) -> ProtectedCodePageResult {
    let identity = segment.codeSigningIdentity
    guard permitsExecution(image, identity: identity) else { return .notExecutable }
    if segment.prepare(pageRVA: pageRVA, frame: frame, witnesses: witnesses) { return .prepared }
    let outcome = invalidate(image)
    if outcome == .written { return .invalidated(.codeSignatureInvalid) }
    // Another CPU may have marked the instance between the read above and
    // the gate: the record then already says what this store wanted to say.
    if outcome == .invalid, let now = record(of: image), now.state == .invalid,
      now.identity == identity
    {
      return .invalidated(.codeSignatureInvalid)
    }
    return .invalidatedUnrecorded(.codeSignatureInvalid, outcome)
  }
}
