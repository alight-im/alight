import TarwinABI
import TarwinCallKernel
import TarwinSync
import TarwinSyscall

/// The memory manager's pinning primitive behind production channel output
/// captures (Tarwin §10.3, §16.1).
///
/// One system-call activation of one thread pins at a time, so the
/// composition makes one value of this primitive per executing calling
/// context, exactly as it does for the unprivileged copy primitive. The
/// primitive operates on the calling process's user address space: it is the
/// memory manager's own mechanism, not a user-memory access, so page faults
/// it resolves while populating or resolving copy-on-write are ordinary
/// memory-management work and never enter the kernel's unprivileged-access
/// recovery path.
///
/// A pin publishes the pinned frames contiguously into the caller-supplied
/// kernel virtual window in span order. The window is pinned kernel storage
/// the composition sized from `ChannelOutputGeometry`; it is frame-aligned
/// and touched by nothing else for the pin's lifetime. Because the window
/// aliases the user frames themselves, the channel machinery writes directly
/// into the user's pages: a writeback that cannot complete is impossible,
/// which is exactly the property a copy-out staging implementation cannot
/// have (decision EX-256).
public protocol ChannelOutputPinning {
  /// Bytes in one pinned frame: the small architecture page. Must be a
  /// nonzero power of two.
  var frameBytes: UInt64 { get }
  /// Pin every frame `span` touches for writing in the calling process's
  /// user address space, populating unpopulated frames and resolving
  /// copy-on-write so each frame is privately writable, pin each against
  /// reclamation and migration, publish the frames contiguously in span
  /// order at `window`'s base and write each pinned frame's physical number
  /// into `frameNumbers` in the same order. The result is the exact pinned
  /// frame count.
  ///
  /// Nil means nothing is pinned and the window is unpublished: an
  /// unmapped, non-writable or pinning-capacity-exhausted span pins nothing,
  /// and any partial work is reversed inside the primitive before it
  /// returns. `window` and `frameNumbers` are large enough for the worst
  /// span of the admitted capacity, and the span has already been validated
  /// against the user range.
  mutating func pinWritable(
    span: Range<UInt64>,
    window: UnsafeMutableRawBufferPointer,
    frameNumbers: UnsafeMutableBufferPointer<UInt64>
  ) -> Int?
  /// Reverse exactly one successful pin: the same window prefix and the
  /// exact frame-number prefix the pin wrote, in any order relative to the
  /// pins of other spans. The window's publication is torn down and every
  /// frame's pin is released.
  mutating func unpinWritable(
    window: UnsafeMutableRawBufferPointer,
    frameNumbers: UnsafeBufferPointer<UInt64>
  )
}

/// The exact fixed shape of one kernel channel-output pin-window directory.
///
/// The wire maximums are not tuning knobs: a channel message carries at most
/// 64 handle names (512 bytes) and at most 64 KiB of payload. `canonical`
/// is therefore the complete shape for a composition that admits every
/// message the wire can express; one that chooses less does so as its
/// admission decision and refuses what its windows cannot hold. Every extent
/// is a worst case over user-address alignment: a span of the admitted
/// capacity can straddle one frame boundary, so its frame count is the
/// capacity plus one frame of straddle, rounded up.
public struct ChannelOutputGeometry: Equatable, Sendable {
  /// LibTessera §16.1's maximum number of transferable handles in one
  /// channel message, as bytes of handle-name output.
  public static let maximumNameBytes = 64 * 8
  /// LibTessera §16.1's maximum channel-message payload byte count.
  public static let maximumPayloadBytes = 65_536

  /// Number of independently leased calling-context slots.
  public let slots: Int
  /// Bytes in one pin frame, a nonzero power of two.
  public let frameBytes: Int
  /// Payload bytes admitted per slot.
  public let byteCapacityPerSlot: Int
  /// Handle-name bytes admitted per slot.
  public let nameCapacityPerSlot: Int
  /// Worst-case frames a byte span of the admitted capacity touches.
  public let byteFramesPerSlot: Int
  /// Worst-case frames a name span of the admitted capacity touches.
  public let nameFramesPerSlot: Int
  /// Kernel window bytes every slot occupies: both windows, frame-aligned.
  public let windowBytesPerSlot: Int
  /// Total kernel window backing bytes required, with overflow refused.
  public let windowBytes: Int
  /// Total frame-number words of backing storage required.
  public let frameWords: Int

  /// The worst frame count of a span of `capacity` bytes: a nonempty span
  /// can begin at the last byte of a frame, so its frame-offset extent is
  /// the capacity plus one frame less one byte, and the frames it touches
  /// are that extent rounded up to whole frames.
  @_semantics("tarwin.context.any")
  static func worstFrames(capacity: Int, frameBytes: Int) -> Int? {
    guard capacity > 0 else { return capacity == 0 ? 0 : nil }
    let (covered, coveredOverflow) = capacity.addingReportingOverflow(frameBytes - 1)
    let (rounded, roundedOverflow) = covered.addingReportingOverflow(frameBytes - 1)
    guard !coveredOverflow, !roundedOverflow else { return nil }
    return rounded / frameBytes
  }

  /// Nil when `slots` is not positive, `frameBytes` is not a power of two
  /// of at least eight (the handle-name word width, so a validated span's
  /// in-frame offset keeps word aliases aligned), either capacity is
  /// negative or any backing multiplication or addition overflows. Zero
  /// capacities are valid: they admit only empty spans, which need no
  /// mapping.
  @_semantics("tarwin.context.any")
  public init?(slots: Int, frameBytes: Int, byteCapacityPerSlot: Int, nameCapacityPerSlot: Int) {
    guard slots > 0, frameBytes >= 8, frameBytes & (frameBytes - 1) == 0,
      byteCapacityPerSlot >= 0, nameCapacityPerSlot >= 0,
      let byteFrames = Self.worstFrames(capacity: byteCapacityPerSlot, frameBytes: frameBytes),
      let nameFrames = Self.worstFrames(capacity: nameCapacityPerSlot, frameBytes: frameBytes)
    else { return nil }
    let (framesPerSlot, framesOverflow) = byteFrames.addingReportingOverflow(nameFrames)
    let (windowPerSlot, windowOverflow) = framesPerSlot.multipliedReportingOverflow(by: frameBytes)
    let (windowTotal, windowTotalOverflow) = slots.multipliedReportingOverflow(by: windowPerSlot)
    let (wordTotal, wordOverflow) = slots.multipliedReportingOverflow(by: framesPerSlot)
    guard !framesOverflow, !windowOverflow, !windowTotalOverflow, !wordOverflow else { return nil }
    self.slots = slots
    self.frameBytes = frameBytes
    self.byteCapacityPerSlot = byteCapacityPerSlot
    self.nameCapacityPerSlot = nameCapacityPerSlot
    byteFramesPerSlot = byteFrames
    nameFramesPerSlot = nameFrames
    windowBytesPerSlot = windowPerSlot
    windowBytes = windowTotal
    frameWords = wordTotal
  }

  /// The complete per-slot shape needed to admit every output span the
  /// channel wire can express on a machine of the given frame size.
  @_semantics("tarwin.context.any")
  public static func canonical(slots: Int, frameBytes: Int) -> ChannelOutputGeometry? {
    ChannelOutputGeometry(
      slots: slots, frameBytes: frameBytes,
      byteCapacityPerSlot: maximumPayloadBytes, nameCapacityPerSlot: maximumNameBytes)
  }
}

/// Fixed pinned pin-window storage for channel user-output boundaries.
///
/// Every slot is an exact disjoint byte window, name window and frame-number
/// slice of the backing stores. A slot is leased for one complete
/// calling-context composition: the lease is taken before the output
/// boundary is made, the boundary and provider are used inside `withOutput`,
/// and the lease is released after the call composition returns. A nested or
/// concurrent lease of the same slot returns nil instead of letting two pins
/// overlap one kernel window; distinct slots proceed independently. The body
/// must not let the output value escape the lease.
///
/// The directory performs no allocation and no user-memory access. The
/// composition pins the backing stores for the kernel image's life and sizes
/// them from `ChannelOutputGeometry`; the windows themselves are kernel
/// virtual storage the pinning primitive publishes user frames into, frame
/// aligned, and extra backing bytes are never touched.
@safe
public struct ChannelOutputSpace: ~Copyable, @unchecked Sendable {
  public let geometry: ChannelOutputGeometry
  private let windows: UnsafeMutableRawBufferPointer
  private let frames: UnsafeMutableBufferPointer<UInt64>
  private let leases: UnsafeMutableBufferPointer<UInt8>
  private let leaseLock = KernelSpinLock(class: .callChannelCapture)

  /// Make the directory over pinned backing stores. `leases` is kernel
  /// storage outside both other stores, at least one byte per slot; it is
  /// initialized here and then touched only under the directory's lease
  /// lock. Nil means backing storage is smaller than the geometry requires.
  // Invariant: all three buffers are pinned kernel storage for the life of
  // the image, `windows` is aligned to the geometry's frame size. The
  // slices made later rebase exact ranges inside the counts validated here,
  // and lease bytes are accessed only while `leaseLock` serializes them.
  @_semantics("tarwin.context.any")
  public init?(
    geometry: ChannelOutputGeometry,
    windows: UnsafeMutableRawBufferPointer,
    frames: UnsafeMutableBufferPointer<UInt64>,
    leases: UnsafeMutableBufferPointer<UInt8>
  ) {
    guard windows.count >= geometry.windowBytes, frames.count >= geometry.frameWords,
      leases.count >= geometry.slots,
      let base = windows.baseAddress,
      (UInt(bitPattern: base) & UInt(geometry.frameBytes - 1)) == 0
    else { return nil }
    self.geometry = geometry
    unsafe self.windows = windows
    unsafe self.frames = frames
    unsafe self.leases = leases
    for index in 0..<geometry.slots { unsafe leases[index] = 0 }
  }

  /// Run `body` with the output boundary of one leased slot. Nil means the
  /// slot does not exist or is already leased. The lease marks the slot for
  /// the whole body but the lease lock itself is never held across it, so a
  /// nested attempt fails immediately rather than deadlocking.
  // Invariant: slot arithmetic cannot overflow because the products were
  // proved representable by the geometry and `slot` is checked below its
  // factor. The window and frame slices are rebased inside those exact
  // products: the byte window occupies the first `byteFramesPerSlot` frames
  // of the slot's window and the name window the rest. The lease byte is
  // written only beneath `leaseLock` and is cleared on every normal return
  // path by `defer`.
  @_semantics("tarwin.context.any")
  public func withOutput<Pinning: ChannelOutputPinning, R>(
    slot: Int, pinning: Pinning, userRange: Range<UInt64>,
    _ body: (inout ChannelPinningOutput<Pinning>) -> R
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

    let windowLower = slot * geometry.windowBytesPerSlot
    let frameLower = slot * (geometry.byteFramesPerSlot + geometry.nameFramesPerSlot)
    let byteWindowBytes = geometry.byteFramesPerSlot * geometry.frameBytes
    let byteWindow = unsafe UnsafeMutableRawBufferPointer(
      rebasing: windows[windowLower..<(windowLower + byteWindowBytes)])
    let nameWindow = unsafe UnsafeMutableRawBufferPointer(
      rebasing: windows[(windowLower + byteWindowBytes)..<(windowLower + geometry.windowBytesPerSlot)])
    let byteFrames = unsafe UnsafeMutableBufferPointer(
      rebasing: frames[frameLower..<(frameLower + geometry.byteFramesPerSlot)])
    let nameFrames = unsafe UnsafeMutableBufferPointer(
      rebasing: frames[(frameLower + geometry.byteFramesPerSlot)..<(frameLower + geometry.byteFramesPerSlot + geometry.nameFramesPerSlot)])
    var output = unsafe ChannelPinningOutput(
      pinning: pinning, userRange: userRange,
      byteWindow: byteWindow, nameWindow: nameWindow,
      byteFrameNumbers: byteFrames, nameFrameNumbers: nameFrames)
    return body(&output)
  }
}

/// The production pinning user-output boundary of channel reads (Tarwin
/// §10.3, §16.1): writable user pages are pinned, with copy-on-write
/// resolution, through the memory manager's primitive before either the
/// channel pair lock or the handle-table lock is taken, and the body is
/// invoked with kernel aliases of the user frames themselves.
///
/// Because the aliases are the user's own pages, no writeback exists that
/// could fault after the channel message is consumed: the consume-and-write
/// inside the channel machinery targets memory that cannot fault, which is
/// exactly why this boundary needs the pinning primitive rather than the
/// fault-recoverable copy routines. A span that cannot be pinned — unmapped,
/// not writable, aliasing the other span physically or beyond the admitted
/// capacity — returns nil before the body runs, so the message is not
/// consumed; an empty span needs no mapping at all.
@safe
public struct ChannelPinningOutput<Pinning: ChannelOutputPinning>: ChannelUserOutput {
  /// The memory manager's pinning primitive for this calling context.
  public var pinning: Pinning
  /// The addresses user mappings of the calling process may occupy.
  public let userRange: Range<UInt64>
  /// This slot's kernel window for the payload span, frame-aligned.
  let byteWindow: UnsafeMutableRawBufferPointer
  /// This slot's kernel window for the handle-name span, frame-aligned.
  let nameWindow: UnsafeMutableRawBufferPointer
  /// Frame-number scratch of the payload window's worst pin.
  let byteFrameNumbers: UnsafeMutableBufferPointer<UInt64>
  /// Frame-number scratch of the name window's worst pin.
  let nameFrameNumbers: UnsafeMutableBufferPointer<UInt64>

  // Invariant: the windows and scratch are the lease's exact disjoint
  // slices, frame-aligned and never aliased by another live pin; the
  // primitive owns all frame publication inside them for a pin's lifetime.
  init(
    pinning: Pinning, userRange: Range<UInt64>,
    byteWindow: UnsafeMutableRawBufferPointer, nameWindow: UnsafeMutableRawBufferPointer,
    byteFrameNumbers: UnsafeMutableBufferPointer<UInt64>,
    nameFrameNumbers: UnsafeMutableBufferPointer<UInt64>
  ) {
    self.pinning = pinning
    self.userRange = userRange
    unsafe self.byteWindow = byteWindow
    unsafe self.nameWindow = nameWindow
    unsafe self.byteFrameNumbers = byteFrameNumbers
    unsafe self.nameFrameNumbers = nameFrameNumbers
  }

  /// The frame count `span` touches at its own alignment, or nil when the
  /// span is empty, leaves the user range or wraps. Empty spans need no
  /// mapping and answer zero.
  // Invariant: purely computational; the power-of-two frame size makes the
  // mask arithmetic exact.
  private func frameCount(of span: Range<UInt64>) -> Int? {
    if span.isEmpty { return 0 }
    guard userRange.contains(span.lowerBound), span.upperBound <= userRange.upperBound
    else { return nil }
    let frameBytes = pinning.frameBytes
    guard frameBytes != 0, frameBytes & (frameBytes - 1) == 0 else { return nil }
    let first = span.lowerBound / frameBytes
    // The span is nonempty and inside the range, so its last byte cannot
    // wrap below its first.
    let last = (span.upperBound - 1) / frameBytes
    let count = last - first + 1
    return Int(exactly: count)
  }

  /// Pin one nonempty span into its window, or answer empty success for an
  /// empty span. The returned count is the exact pinned frame count; the
  /// alias the body receives begins at the span's offset inside the first
  /// frame of the window.
  // Invariant: `window` and `scratch` are the lease's exact per-span slices;
  // the primitive is handed them whole and decides the pin itself, and the
  // capacity refusal happens before it is asked so a pin never publishes
  // outside them.
  private mutating func pin(
    _ span: Range<UInt64>,
    window: UnsafeMutableRawBufferPointer,
    scratch: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    guard let count = frameCount(of: span), count <= scratch.count else { return nil }
    guard count != 0 else { return 0 }
    return unsafe pinning.pinWritable(span: span, window: window, frameNumbers: scratch)
  }

  // Invariant: every pin is reversed in reverse pin order on every path
  // after it succeeds; the windows are the lease's disjoint slices, so the
  // two pins can never overlap in kernel storage, and the physical-alias
  // check covers every pair across the spans at worst the admitted frame
  // counts, a fixed bound independent of any population.
  public mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    guard names.count % 8 == 0, names.isEmpty || names.lowerBound % 8 == 0 else { return nil }
    if !bytes.isEmpty && !names.isEmpty, bytes.overlaps(names) { return nil }
    guard let byteCount = frameCount(of: bytes), let nameCount = frameCount(of: names)
    else { return nil }

    var pinnedBytes = 0
    if byteCount != 0 {
      guard let count = unsafe pin(bytes, window: byteWindow, scratch: byteFrameNumbers),
        count == byteCount
      else { return nil }
      pinnedBytes = count
    }
    var pinnedNames = 0
    if nameCount != 0 {
      guard let count = unsafe pin(names, window: nameWindow, scratch: nameFrameNumbers),
        count == nameCount
      else {
        if pinnedBytes != 0 {
          unsafe pinning.unpinWritable(
            window: byteWindow,
            frameNumbers: UnsafeBufferPointer(rebasing: byteFrameNumbers.prefix(pinnedBytes)))
        }
        return nil
      }
      pinnedNames = count
    }
    defer {
      if pinnedNames != 0 {
        unsafe pinning.unpinWritable(
          window: nameWindow,
          frameNumbers: UnsafeBufferPointer(rebasing: nameFrameNumbers.prefix(pinnedNames)))
      }
      if pinnedBytes != 0 {
        unsafe pinning.unpinWritable(
          window: byteWindow,
          frameNumbers: UnsafeBufferPointer(rebasing: byteFrameNumbers.prefix(pinnedBytes)))
      }
    }

    // A frame the payload span shares with the name span would let payload
    // bytes and handle names overwrite each other through the two windows.
    // VA-disjoint spans can still meet physically through aliased memory
    // objects, so every cross pair is compared before the body runs.
    for byteFrame in 0..<pinnedBytes {
      for nameFrame in 0..<pinnedNames {
        let byteNumber = unsafe byteFrameNumbers[byteFrame]
        let nameNumber = unsafe nameFrameNumbers[nameFrame]
        if byteNumber == nameNumber { return nil }
      }
    }

    let frameBytes = pinning.frameBytes
    let byteOffset = bytes.isEmpty ? 0 : Int(bytes.lowerBound % frameBytes)
    let nameOffset = names.isEmpty ? 0 : Int(names.lowerBound % frameBytes)
    let byteAlias: UnsafeMutableRawBufferPointer
    if bytes.isEmpty {
      byteAlias = unsafe UnsafeMutableRawBufferPointer(start: nil, count: 0)
    } else {
      guard let base = unsafe byteWindow.baseAddress else { return nil }
      byteAlias = unsafe UnsafeMutableRawBufferPointer(
        start: base.advanced(by: byteOffset), count: Int(bytes.count))
    }
    let nameAlias: UnsafeMutableBufferPointer<UInt64>
    if names.isEmpty {
      nameAlias = unsafe UnsafeMutableBufferPointer(start: nil, count: 0)
    } else {
      guard let base = unsafe nameWindow.baseAddress else { return nil }
      nameAlias = unsafe UnsafeMutableBufferPointer(
        start: base.advanced(by: nameOffset).assumingMemoryBound(to: UInt64.self),
        count: names.count / 8)
    }
    return unsafe body(byteAlias, nameAlias)
  }
}

extension KernelCallContext {
  /// Lease the pin-window slot of this system-call activation's machine
  /// thread. This convenience is exact for trap-dispatched system calls:
  /// one hardware-thread slot executes one activation at a time. Ring,
  /// service and other kernel calling contexts that can share a machine
  /// thread slot must instead lease explicitly distinct slots from
  /// `ChannelOutputSpace`. The pinning primitive is the memory manager's
  /// own per-calling-context value; the machine does not carry it because
  /// pinning is memory composition, not machine state.
  // Invariant: `space` is the composition's pinned window directory. The
  // lease body is the whole call-provider composition that uses the output.
  @_semantics("tarwin.context.any")
  public func withChannelPinningOutput<Pinning: ChannelOutputPinning, R>(
    space: borrowing ChannelOutputSpace, pinning: Pinning,
    _ body: (inout ChannelPinningOutput<Pinning>) -> R
  ) -> R? {
    space.withOutput(
      slot: machine.threadSlot, pinning: pinning, userRange: machine.userRange, body)
  }
}
