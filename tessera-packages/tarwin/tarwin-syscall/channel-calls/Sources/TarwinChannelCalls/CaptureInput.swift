import TarwinABI
import TarwinSyscall

/// The production copy-capture user-input boundary of channel writes and
/// every other `ChannelUserInput` consumer (Tarwin §10.3, §16.1): names and
/// payload bytes are copied out of the calling process's memory through the
/// architecture's fault-recoverable unprivileged accessors into pinned
/// kernel scratch before either the channel pair lock or the handle-table
/// lock is taken.
///
/// The scratch is the composition's per-calling-context storage: one system
/// call of one thread captures at a time, so a composition pins one name
/// slice and one byte slice per executing thread and hands them to the
/// boundary it makes for that thread's call. Nothing here allocates, and no
/// mutable user alias ever reaches the channel or table machinery; the body
/// is invoked with immutable slices of the kernel scratch only.
///
/// Sizing is the composition's admission decision. Copy-on-write transfer
/// does not remove the copy-path worst case: a payload larger than the 16
/// KiB floor still copies when its user address is not page-aligned. A
/// composition that admits the whole wire surface therefore holds the full
/// 64 KiB payload maximum and the 64 handle names of the largest message in
/// every slot; one that chooses less refuses the messages its scratch cannot
/// hold. A span the scratch cannot hold is a capture refusal: the message is
/// not written and no handle it names is consumed, exactly as if the memory
/// did not exist.
///
/// The fault order is the protocol's: names first, and a name fault or an
/// unsuitable span returns nil before the body runs. A payload fault after
/// the names are captured still invokes the body with a nil payload, so the
/// write path consumes its transferable handles exactly as the wire contract
/// of a failed write requires.
public struct ChannelCaptureInput<Primitive: UserCopyPrimitive>: ChannelUserInput {
  /// The architecture's unprivileged load and store instructions.
  public let primitive: Primitive
  /// The addresses user mappings of the calling process may occupy.
  public let userRange: Range<UInt64>
  /// Pinned kernel storage the captured handle names are copied into. The
  /// composition keeps it allocated and otherwise untouched for every call
  /// this boundary serves.
  public let nameScratch: UnsafeMutableBufferPointer<UInt64>
  /// Pinned kernel storage the captured payload bytes are copied into, under
  /// the same ownership rule as `nameScratch`.
  public let byteScratch: UnsafeMutableRawBufferPointer

  /// Make the boundary over pinned scratch. Empty scratch is valid and
  /// captures only empty spans; every larger span is then a capture refusal.
  // Invariant: the scratch buffers are the caller's pinned kernel storage,
  // initialized for their whole count and reached through nothing else while
  // this boundary is in use; captures write only positions inside their own
  // counts.
  public init(
    primitive: Primitive, userRange: Range<UInt64>,
    names: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer
  ) {
    self.primitive = primitive
    self.userRange = userRange
    nameScratch = names
    byteScratch = bytes
  }

  // Invariant: the scratch buffers are the composition's pinned kernel
  // storage for the whole capture; the immutable slices handed to the body
  // rebase prefixes of them inside their own counts, and user memory is
  // read only through the fault-recoverable primitive after the copy
  // helpers validate each span against `userRange`.
  public func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    guard names.count % 8 == 0 else { return nil }
    let wordCount = names.count / 8
    guard wordCount <= UInt64(nameScratch.count), let words = Int(exactly: wordCount)
    else { return nil }
    // Empty names are no user access at all; the copy helper answers true
    // without touching memory, so a zero-length transfer needs no range.
    guard wordCount == 0 || names.lowerBound & 7 == 0 else { return nil }
    let capturedNames = unsafe UnsafeMutableBufferPointer(
      rebasing: nameScratch.prefix(words))
    if wordCount != 0 {
      // copyWordsFromUser validates alignment, range containment and
      // overflow before its first access; false is the name fault the
      // protocol answers before the body runs.
      guard unsafe copyWordsFromUser(
        from: names.lowerBound, into: capturedNames,
        range: userRange, primitive: primitive)
      else { return nil }
    }
    let immutableNames = unsafe UnsafeBufferPointer(capturedNames)
    guard let bytes else {
      return unsafe body(immutableNames, nil)
    }
    guard bytes.count <= UInt64(byteScratch.count), let byteCount = Int(exactly: bytes.count)
    else { return nil }
    let capturedBytes = unsafe UnsafeMutableRawBufferPointer(
      rebasing: byteScratch.prefix(byteCount))
    if bytes.count != 0,
      unsafe !copyBytesFromUser(
        from: bytes.lowerBound, into: capturedBytes,
        range: userRange, primitive: primitive)
    {
      // The names are already immutable capture evidence; the write path
      // consumes its handles for a faulted payload exactly as it does for
      // one the caller never supplied.
      return unsafe body(immutableNames, nil)
    }
    return unsafe body(immutableNames, UnsafeRawBufferPointer(capturedBytes))
  }
}
