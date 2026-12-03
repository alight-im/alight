import TarwinLoader
import TarwinSecurity
import TarwinSecurityHosted

// A loaded image instance on the hosted machine, from authentication to
// unload, against the kernel's protected code-signing records
// (`HostedProtectedData`): `nameImage(_:train:)` once the image is admitted,
// `markExecutable` after its relocated data is read-only (section 7.2 step
// 3), `pageIn` on every page-in of a code page (section 25.3 rule 2),
// `unload` when the last mapping of the instance is gone.

extension HostedProtectedData {
  /// Records the admitted image `segment` belongs to as `loading`. `train`
  /// is the train the image cache holds it under (section 7.2).
  public func nameImage(_ segment: NativeExecutableSegment, train: UInt32) -> CodeSigningNaming {
    nameImage(
      source: .verifiedImage, identity: segment.codeSigningIdentity,
      canonicalByteCount: segment.canonicalByteCount, train: train)
  }

  /// Pages in one code page of the image instance `image` names. The frame
  /// is verified against the image's build identifier on every call, on the
  /// calling CPU and outside the store lock, so page-ins of several CPUs
  /// verify at once. A frame that fails marks the instance `invalid` through
  /// the calling CPU's gated writer, and no page of that instance is
  /// published afterwards. `.notExecutable`, with nothing stored, when the
  /// record does not say this instance is executable or the calling thread
  /// executes for no CPU of the machine.
  public func pageIn(
    _ segment: NativeExecutableSegment, image: CodeSigningReference, pageRVA: UInt64,
    frame: UnsafeMutableBufferPointer<UInt8>, witnesses: UnsafeBufferPointer<UInt8>
  ) -> ProtectedCodePageResult {
    withImageRecord(image) { writer, pages in
      segment.prepareProtected(
        pageRVA: pageRVA, frame: frame, witnesses: witnesses,
        generation: image.generation, writer: &writer,
        load: pages.load, maskInterrupts: pages.maskInterrupts,
        openAlias: { pages.openAlias(forWord: 0) }, store: pages.store,
        closeAlias: pages.closeAlias, unmaskInterrupts: pages.unmaskInterrupts)
    } ?? .notExecutable
  }
}
