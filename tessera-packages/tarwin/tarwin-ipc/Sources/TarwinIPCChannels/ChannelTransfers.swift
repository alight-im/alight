/// Result of capturing one large channel payload. `invalidUser` is the
/// user-memory fault case of Tarwin §10.3; `internalFailure` means the
/// memory manager or snapshot invariant failed after the user range was
/// accepted. The distinction is part of the wire error contract even though
/// tokens themselves remain kernel-private.
public enum ChannelCaptureResult: Equatable {
  case captured(UInt64)
  case invalidUser
  case internalFailure
}

/// Boundary supplied by the memory manager for large channel payloads.
///
/// A capture is a copy-on-write snapshot of the user pages containing
/// `[address, address + byteCount)`. The implementation pins or otherwise
/// retains that snapshot until exactly one release of the returned nonzero
/// token. Later writes by the sender must copy unshared pages rather than
/// mutate the snapshot. Tokens are kernel-private integers; user code never
/// sees them. Read/write methods are called only under the channel owner's
/// locks and must not re-enter the channel.
public protocol ChannelPageTransfers: ~Copyable {
  /// Base page size of the address space whose pages are being captured.
  var pageSize: UInt64 { get }

  /// Capture exactly `byteCount` bytes beginning at the page-aligned user
  /// address. The final page may hold trailing bytes outside the message;
  /// those bytes are never exposed by `readCopyOnWrite`.
  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult

  /// Copy exactly `byteCount` bytes from the front of the captured message
  /// into the already pinned output. Output may be larger than the message,
  /// and `byteCount` may be shorter than it: a prefix read leaves the capture
  /// exactly as it was.
  /// A false return means the snapshot or output pin invariant was broken;
  /// the channel leaves the message queued.
  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool

  /// Release one capture exactly once. This runs after the message was read
  /// or while its receiver is being destroyed.
  mutating func releaseCopyOnWrite(_ token: UInt64)

  /// Prepare the capture of `[address, address + byteCount)` before the
  /// operation that will consume it enters channel, port or service locks.
  /// The memory manager's capture can revoke translations, allocate backing
  /// or copy fallback bytes and therefore sleep; the later consumption of a
  /// prepared capture cannot. Owners without a sleeping capture path do
  /// nothing here.
  mutating func prepareChannelCapture(address: UInt64, byteCount: Int)

  /// Finish the operation-scoped preparation begun by
  /// `prepareChannelCapture`, releasing a capture the operation did not
  /// consume. Exactly-once consumption is the owner's contract even when a
  /// context copies the owner inside the operation.
  mutating func finishChannelCapture()

  /// Run one nonblocking close-settlement piece inside the memory-owner
  /// serialization this transfer owner requires, returning nil when that
  /// serialization is unavailable. The piece receives the same owner inout
  /// for the captures the close releases. Settlement can therefore release
  /// captures while it takes channel locks; a production owner enters its
  /// memory mutex here, before those locks. Owners whose captures need no
  /// such mutex run the piece directly.
  mutating func channelSettlementSerialized<R>(_ body: (inout Self) -> R) -> R?
}

extension ChannelPageTransfers {
  public mutating func prepareChannelCapture(address: UInt64, byteCount: Int) {}
  public mutating func finishChannelCapture() {}
  public mutating func channelSettlementSerialized<R>(_ body: (inout Self) -> R) -> R? {
    body(&self)
  }
}

/// Tarwin §16.1's large-message fast path. The size threshold is fixed by
/// the IPC contract; the alignment quantum is the caller's architecture page
/// size. Only the start address has to be aligned: the final page may be
/// partial and remains private to the copy-on-write snapshot.
public func channelCopyOnWriteEligible(
  address: UInt64, byteCount: Int, pageSize: UInt64
) -> Bool {
  guard byteCount >= 16 * 1024, byteCount <= 65_536, pageSize != 0,
    pageSize & (pageSize - 1) == 0, address != 0
  else { return false }
  return address & (pageSize - 1) == 0
}
