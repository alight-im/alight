import TarwinABI
import TarwinCallKernel
import TarwinSync
import TarwinSyscall

/// The exact fixed shape of one kernel channel-capture scratch directory.
///
/// The wire maximums are not tuning knobs: a channel message carries at most
/// 64 handle names and at most 64 KiB of payload. Copy-on-write transfer does
/// not lower the payload term for a composition that admits the whole wire
/// surface, because a large payload whose address is not page-aligned still
/// uses the copy path. `canonical(slots:)` is therefore the complete shape;
/// a composition that chooses less does so as its admission decision and
/// refuses what its scratch cannot hold.
public struct ChannelCaptureGeometry: Equatable, Sendable {
  /// LibTessera §16.1's maximum number of transferable handles in one
  /// channel message.
  public static let maximumHandleCount = 64
  /// LibTessera §16.1's maximum channel-message payload byte count.
  public static let maximumPayloadBytes = 65_536

  /// Number of independently leased calling-context slots.
  public let slots: Int
  /// UInt64 words of name scratch in every slot.
  public let nameWordsPerSlot: Int
  /// Bytes of payload scratch in every slot.
  public let bytesPerSlot: Int
  /// Total UInt64 words of backing storage required, with overflow refused.
  public let nameWords: Int
  /// Total bytes of backing storage required, with overflow refused.
  public let byteCount: Int

  /// Nil when `slots` is zero, either per-slot extent is negative, or the
  /// backing-store multiplication overflows. Zero per-slot extents are valid:
  /// they capture only empty spans.
  @_semantics("tarwin.context.any")
  public init?(slots: Int, nameWordsPerSlot: Int, bytesPerSlot: Int) {
    guard slots > 0, nameWordsPerSlot >= 0, bytesPerSlot >= 0 else { return nil }
    let (names, namesOverflow) = slots.multipliedReportingOverflow(by: nameWordsPerSlot)
    let (bytes, bytesOverflow) = slots.multipliedReportingOverflow(by: bytesPerSlot)
    guard !namesOverflow, !bytesOverflow else { return nil }
    self.slots = slots
    self.nameWordsPerSlot = nameWordsPerSlot
    self.bytesPerSlot = bytesPerSlot
    nameWords = names
    byteCount = bytes
  }

  /// The complete per-slot scratch shape needed to admit every copy-path
  /// message the channel wire can express.
  @_semantics("tarwin.context.any")
  public static func canonical(slots: Int) -> ChannelCaptureGeometry? {
    ChannelCaptureGeometry(
      slots: slots, nameWordsPerSlot: maximumHandleCount,
      bytesPerSlot: maximumPayloadBytes)
  }
}

/// Fixed pinned capture scratch for channel user-input boundaries.
///
/// Every slot is an exact disjoint name slice and byte slice of the backing
/// stores. A slot is leased for one complete calling-context composition:
/// the lease is taken before the input boundary is made, the boundary and
/// provider are used inside `withInput`, and the lease is released after the
/// call composition returns. A nested or concurrent lease of the same slot
/// returns nil instead of letting two captures overwrite one scratch slice;
/// distinct slots proceed independently. The body must not let the input
/// value escape the lease.
///
/// The directory performs no allocation and no user-memory access. The
/// composition pins the backing stores for the kernel image's life and sizes
/// them from `ChannelCaptureGeometry`; extra backing bytes are never touched.
@safe
public struct ChannelCaptureSpace: ~Copyable, @unchecked Sendable {
  public let geometry: ChannelCaptureGeometry
  private let names: UnsafeMutableBufferPointer<UInt64>
  private let bytes: UnsafeMutableRawBufferPointer
  private let leases: UnsafeMutableBufferPointer<UInt8>
  private let leaseLock = KernelSpinLock(class: .callChannelCapture)

  /// Make the directory over pinned backing stores. `leases` is kernel
  /// storage outside both scratch stores, at least one byte per slot; it is
  /// initialized here and then touched only under the directory's lease lock.
  /// Nil means backing storage is smaller than the geometry requires.
  // Invariant: all three buffers are pinned kernel storage for the life of
  // the image. The scratch slices made later rebase exact ranges inside the
  // counts validated here, and lease bytes are accessed only while `leaseLock`
  // serializes them.
  @_semantics("tarwin.context.any")
  public init?(
    geometry: ChannelCaptureGeometry,
    names: UnsafeMutableBufferPointer<UInt64>,
    bytes: UnsafeMutableRawBufferPointer,
    leases: UnsafeMutableBufferPointer<UInt8>
  ) {
    guard names.count >= geometry.nameWords, bytes.count >= geometry.byteCount,
      leases.count >= geometry.slots
    else { return nil }
    self.geometry = geometry
    unsafe self.names = names
    unsafe self.bytes = bytes
    unsafe self.leases = leases
    for index in 0..<geometry.slots { unsafe leases[index] = 0 }
  }

  /// Run `body` with the input boundary of one leased slot. Nil means the
  /// slot does not exist or is already leased. The lease marks the slot for
  /// the whole body but the lease lock itself is never held across it, so a
  /// nested attempt fails immediately rather than deadlocking.
  // Invariant: slot arithmetic cannot overflow because the products were
  // proved representable by the geometry and `slot` is checked below its
  // factor. The scratch slices are rebased inside those exact products. The
  // lease byte is written only beneath `leaseLock` and is cleared on every
  // normal return path by `defer`.
  @_semantics("tarwin.context.any")
  public func withInput<Primitive: UserCopyPrimitive, R>(
    slot: Int, primitive: Primitive, userRange: Range<UInt64>,
    _ body: (inout ChannelCaptureInput<Primitive>) -> R
  ) -> R? {
    guard slot >= 0, slot < geometry.slots else { return nil }
    leaseLock.lock()
    guard unsafe leases[slot] == 0 else {
      leaseLock.unlock()
      return nil
    }
    unsafe leases[slot] = 1
    leaseLock.unlock()
    defer {
      leaseLock.lock()
      unsafe leases[slot] = 0
      leaseLock.unlock()
    }

    let nameLower = slot * geometry.nameWordsPerSlot
    let byteLower = slot * geometry.bytesPerSlot
    let nameSlice = unsafe UnsafeMutableBufferPointer(
      rebasing: names[nameLower..<(nameLower + geometry.nameWordsPerSlot)])
    let byteSlice = unsafe UnsafeMutableRawBufferPointer(
      rebasing: bytes[byteLower..<(byteLower + geometry.bytesPerSlot)])
    var input = unsafe ChannelCaptureInput(
      primitive: primitive, userRange: userRange, names: nameSlice, bytes: byteSlice)
    return body(&input)
  }
}

extension KernelCallContext {
  /// Lease the capture scratch slot of this system-call activation's machine
  /// thread. This convenience is exact for trap-dispatched system calls: one
  /// hardware-thread slot executes one activation at a time. Ring, service
  /// and other kernel calling contexts that can share a machine thread slot
  /// must instead lease explicitly distinct slots from `ChannelCaptureSpace`.
  // Invariant: `space` is the composition's pinned scratch directory. The
  // lease body is the whole call-provider composition that uses the input.
  @_semantics("tarwin.context.any")
  public func withChannelCaptureInput<R>(
    space: borrowing ChannelCaptureSpace,
    _ body: (inout ChannelCaptureInput<M.Copy>) -> R
  ) -> R? {
    space.withInput(
      slot: machine.threadSlot, primitive: machine.copy, userRange: machine.userRange, body)
  }
}
