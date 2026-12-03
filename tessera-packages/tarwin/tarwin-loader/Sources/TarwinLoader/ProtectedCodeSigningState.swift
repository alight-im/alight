import TarwinSecurity

// The loader's code-signing state as protected data (Tarwin.md section 25.2:
// code-signing state is "written only through the gated writer"). The state
// of one loaded image instance is a `CodeSigningRecord` in a page the kernel
// maps read-only. The loader names the image there once it is authenticated,
// marks it executable when its relocated data has been made read-only, and
// marks it invalid at the first page that fails verification (section 25.3
// rule 2). Each of those is a store through the gate, which judges it from
// the words the protected page holds, so no kernel code outside the gate can
// make an invalid image executable again or let a slot name another image.

extension NativePageIndex {
  /// The image's build identifier in the form code-signing records hold.
  public var codeSigningIdentity: CodeSigningIdentity {
    CodeSigningIdentity(
      UInt64(root.w0) | UInt64(root.w1) << 32, UInt64(root.w2) | UInt64(root.w3) << 32,
      UInt64(root.w4) | UInt64(root.w5) << 32, UInt64(root.w6) | UInt64(root.w7) << 32)
  }
}

/// What one page-in found in the image's code-signing record.
public enum ProtectedCodePageResult: Equatable {
  /// The page verified against the build identifier and may be published.
  case prepared
  /// The page failed verification and the record is now `invalid`. Terminate
  /// the faulting process with this cause, once.
  case invalidated(NativeCodeTerminationCause)
  /// The page failed verification but the record could not be marked: the
  /// payload is the gate's outcome. The page is still refused and the process
  /// still terminated; an `aliasCloseFailed` outcome is fatal to the CPU as
  /// for every gated write.
  case invalidatedUnrecorded(NativeCodeTerminationCause, GatedWriteOutcome)
  /// The record does not say this image instance is executable (it is still
  /// loading, already invalid, unloaded, or the slot names another image).
  /// The page is refused and nothing is stored.
  case notExecutable
}

extension NativeExecutableSegment {
  /// Page in one code page of an image whose state is the protected record
  /// `load` reads. `generation` is the record generation the mapping was made
  /// under. The frame is verified on every call (section 25.3 rule 2); a
  /// failure stores `invalid` through `writer`. `load` and `store` address
  /// words of this image's record, as in
  /// `GatedWriter.writeCodeSigningRecord`.
  public func prepareProtected<InterruptState>(
    pageRVA: UInt64, frame: UnsafeMutableBufferPointer<UInt8>,
    witnesses: UnsafeBufferPointer<UInt8>,
    generation: UInt64, writer: inout GatedWriter,
    load: (Int) -> UInt64,
    maskInterrupts: () -> InterruptState,
    openAlias: () -> Bool,
    store: (Int, UInt64) -> Bool,
    closeAlias: () -> Bool,
    unmaskInterrupts: (InterruptState) -> Void
  ) -> ProtectedCodePageResult {
    let identity = codeSigningIdentity
    guard let record = CodeSigningRecord(load: load), record.state == .executable,
      record.identity == identity, record.generation == generation
    else { return .notExecutable }
    if prepare(pageRVA: pageRVA, frame: frame, witnesses: witnesses) { return .prepared }
    let outcome = writer.writeCodeSigningRecord(
      record.inState(.invalid), load: load, maskInterrupts: maskInterrupts,
      openAlias: openAlias, store: store, closeAlias: closeAlias,
      unmaskInterrupts: unmaskInterrupts)
    if outcome == .written { return .invalidated(.codeSignatureInvalid) }
    // Another CPU may have marked the image between the read above and the
    // gate: the record then already says what this store wanted to say.
    if outcome == .invalid, let now = CodeSigningRecord(load: load), now.state == .invalid,
      now.identity == identity, now.generation == generation
    {
      return .invalidated(.codeSignatureInvalid)
    }
    return .invalidatedUnrecorded(.codeSignatureInvalid, outcome)
  }
}
