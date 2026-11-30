/// The process-termination cause produced by native code-page verification.
public enum NativeCodeTerminationCause: Equatable {
  /// A verified-image code page failed its exact page proof.
  case codeSignatureInvalid
}

/// Result of one native code page-in attempt for a verified-image process.
public enum NativeCodePageResult: Equatable {
  /// The exact faulted page verified and is ready for executable publication.
  case prepared
  /// This is the first verification failure. The payload is the exact
  /// termination cause the caller must deliver once; never execute or retry
  /// any page from the image.
  case invalidated(NativeCodeTerminationCause)
  /// The image was already invalidated by an earlier page. No additional
  /// termination event is represented and no retry is permitted.
  case alreadyInvalid
}

/// Permanent invalidation state for one native executable image instance.
///
/// This state is deliberately separate from the rebuildable page cache: a
/// cleared or rebuilt cache must never make a bad image executable again.
/// The caller owns process termination and serialization. `invalidated` is
/// emitted only for the first failure; every later attempt returns `invalid`.
public struct NativeCodeFaultState {
  public private(set) var invalid = false

  public init() {}

  public mutating func prepare(
    segment: NativeExecutableSegment, pageRVA: UInt64,
    frame: UnsafeMutableBufferPointer<UInt8>, witnesses: UnsafeBufferPointer<UInt8>
  ) -> NativeCodePageResult {
    if invalid { return .alreadyInvalid }
    if segment.prepare(pageRVA: pageRVA, frame: frame, witnesses: witnesses) {
      return .prepared
    }
    invalid = true
    return .invalidated(.codeSignatureInvalid)
  }
}
