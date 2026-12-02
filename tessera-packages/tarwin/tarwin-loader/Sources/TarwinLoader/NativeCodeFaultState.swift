import TarwinSecurity

/// Permanent invalidation state for one native executable image instance.
///
/// This state is deliberately separate from the rebuildable page cache: a
/// cleared or rebuilt cache must never make a bad image executable again.
/// The caller owns process termination and serialization. `invalidated` is
/// emitted only for the first failure; every later attempt returns `alreadyInvalid`.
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
