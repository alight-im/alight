/// Replicated per-CPU block storage formatted by one `PerCPUSectionLayout`.
///
/// Tarwin §8.4 requires per-CPU variables to be declared through kcore's
/// per-CPU storage type and placed in the per-CPU block. `PerCPUSectionLayout`
/// assigns immutable offsets; this type is the storage half of that contract.
/// It validates one contiguous pinned allocation as an array of identical
/// blocks, exposes each block by logical CPU number and resolves typed slots
/// without scanning either the variable table or the CPU population.
///
/// The storage is raw because variables of several unrelated types share one
/// block. Initialization remains the owner's explicit operation: control
/// variables whose zero bit pattern is not valid are written through `slot`
/// before the block is published in the architecture's per-CPU base register.
/// `zeroUsedBytes` is a block-formatting operation, not a claim that zero is
/// semantically valid for every variable.
///
/// The value is unchecked `Sendable` because a per-CPU block is machine-shared
/// by construction while Swift cannot see the architecture's pinning,
/// initialization publication, migration exclusion and cross-CPU serialization
/// proofs. Those proofs remain explicit at every unsafe access; sendability
/// merely allows the immutable formatting descriptor to live in shared kernel
/// composition state.
@safe
public struct PerCPUBlock: ~Copyable, @unchecked Sendable {
  private let storage: UnsafeMutableRawBufferPointer
  /// Number of replicated blocks this storage was admitted for.
  public let cpuCount: Int
  /// The exact layout every CPU's block shares.
  public let layout: PerCPUSectionLayout
  /// Bytes from one block base to the next, including layout padding.
  public let blockStride: Int
  /// Bytes of `storage` occupied by the admitted CPU blocks. Storage may be
  /// page-rounded beyond this count; the tail is outside the block array.
  public let usedBytes: Int
  /// Base address of CPU zero's block.
  public let firstBlock: UInt64

  /// Admit contiguous storage as `cpuCount` replicated blocks of `layout`.
  ///
  /// The caller of this unsafe initializer vouches that the storage is pinned,
  /// exclusive and live for the block's lifetime, that no unrelated object
  /// uses the first `usedBytes` bytes, and that publishing any block in an
  /// architecture per-CPU base is ordered after its initialization. The type
  /// validates what can be validated locally: nonzero population, exact power
  /// of-two layout alignment, overflow-free replication arithmetic and enough
  /// bytes for every admitted CPU.
  // Invariant: Reads and writes no byte of `storage`; it converts the buffer's
  // own base address and count to layout facts. The caller of this `@unsafe`
  // initializer supplies the lifetime and exclusivity proof described above.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableRawBufferPointer,
    cpuCount: Int,
    layout: PerCPUSectionLayout
  ) {
    guard cpuCount > 0, let stride = layout.blockStride, stride > 0,
      let base = storage.baseAddress
    else { return nil }
    let storageCount = storage.count
    let first = UInt64(UInt(bitPattern: base))
    guard layout.validBlockExtent(first) else { return nil }
    let (bytes, overflow) = cpuCount.multipliedReportingOverflow(by: stride)
    guard !overflow, bytes <= storageCount else { return nil }
    unsafe self.storage = unsafe storage
    self.cpuCount = cpuCount
    self.layout = layout
    blockStride = stride
    usedBytes = bytes
    firstBlock = first
  }

  /// Whether `cpu` names one admitted replicated block.
  @_semantics("tarwin.context.any")
  public func contains(cpu: Int) -> Bool {
    cpu >= 0 && cpu < cpuCount
  }

  /// Base address of one CPU's replicated block. This is pure arithmetic over
  /// facts validated by the initializer; its cost is independent of both the
  /// CPU number and the number of variables in the section.
  @_semantics("tarwin.context.any")
  public func blockBase(forCPU cpu: Int) -> UInt64? {
    guard contains(cpu: cpu) else { return nil }
    return layout.blockBase(forCPU: cpu, firstBlock: firstBlock)
  }

  /// One CPU's complete block as raw bytes.
  ///
  /// The caller of this unsafe method vouches for whatever initialization and
  /// serialization discipline the bytes it touches require. The returned
  /// buffer carries no lifetime ownership and must not escape the block.
  // Invariant: `blockBase` admits only a CPU in range. The initializer proved
  // `cpu * blockStride` inside `usedBytes` and `usedBytes <= storage.count`, so
  // the formed buffer is inside the pinned raw storage; forming it dereferences
  // nothing.
  @_semantics("tarwin.context.any")
  @unsafe public func blockBytes(forCPU cpu: Int) -> UnsafeMutableRawBufferPointer? {
    guard let base = blockBase(forCPU: cpu), base <= UInt64(UInt.max),
      let pointer = unsafe UnsafeMutableRawPointer(bitPattern: UInt(base))
    else { return nil }
    return unsafe UnsafeMutableRawBufferPointer(start: pointer, count: blockStride)
  }

  /// Write zero over every byte of the replicated block array.
  ///
  /// This is normally done once before a CPU's control variable and before
  /// package-owned variables are initialized. It deliberately covers layout
  /// padding too: padding must never become a covert channel between CPUs. The
  /// caller of this unsafe method vouches that no live typed value occupies any
  /// covered byte and that no observer can use the block until the appropriate
  /// variables have been initialized and published.
  // Invariant: `usedBytes` was checked not to exceed `storage.count`, so every
  // byte index written here is inside the pinned storage. No byte outside the
  // block array is touched even when the allocation is page-rounded.
  @_semantics("tarwin.context.any")
  @unsafe public func zeroUsedBytes() {
    guard let base = unsafe storage.baseAddress else { return }
    let address = UInt(bitPattern: base)
    var index = 0

    // Format with the widest naturally aligned word available at each byte
    // position. A replicated block stride need not itself be a multiple of
    // eight merely because the first base happens to be; deciding the width
    // once from that base would form misaligned typed stores in later blocks.
    // Byte stores reach the next alignment boundary, wide stores cover the
    // aligned middle and byte stores cover the tail, so SMP bring-up cost is
    // still a function of the memory actually written rather than artificial
    // byte-at-a-time traffic.
    while index < usedBytes {
      let remaining = usedBytes - index
      let current = address &+ UInt(index)
      if remaining >= 8, current & 7 == 0 {
        unsafe base.storeBytes(of: UInt64(0), toByteOffset: index, as: UInt64.self)
        index += 8
      } else if remaining >= 4, current & 3 == 0 {
        unsafe base.storeBytes(of: UInt32(0), toByteOffset: index, as: UInt32.self)
        index += 4
      } else if remaining >= 2, current & 1 == 0 {
        unsafe base.storeBytes(of: UInt16(0), toByteOffset: index, as: UInt16.self)
        index += 2
      } else {
        unsafe base.storeBytes(of: UInt8(0), toByteOffset: index, as: UInt8.self)
        index += 1
      }
    }
  }

  /// Resolve one typed variable in one CPU's block.
  ///
  /// The variable offset must have been produced by this block's layout. The
  /// layout check proves its type stride, alignment, offset alignment and
  /// extent; it cannot prove provenance when two independently built layouts
  /// coincidentally have the same shape, so mixing layouts remains a caller
  /// bug. Interrupt exclusion, migration exclusion or cross-CPU serialization
  /// belongs to the architecture and scheduler boundary using the pointer.
  // Invariant: `blockBase` is inside the admitted replicated storage and
  // `PerCPUVariableOffset.slot` checks the variable against the same layout,
  // forms no dereference and returns nil on overflow or misalignment. The
  // caller of this `@unsafe` method owns access serialization and lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public func slot<Element>(
    _ variable: PerCPUVariableOffset<Element>, forCPU cpu: Int
  ) -> UnsafeMutablePointer<Element>? {
    guard let base = blockBase(forCPU: cpu) else { return nil }
    return unsafe variable.slot(inBlockBase: base, section: layout)
  }

  /// Initialize one typed variable in one CPU's block.
  ///
  /// This is the explicit lifetime edge for storage formatted by
  /// `zeroUsedBytes` or otherwise known to be uninitialized. The caller of
  /// this unsafe method vouches that no live value already occupies the slot;
  /// overwriting live ownership through a raw pointer would leak or double-own
  /// whatever that value represented. Publication in the per-CPU base register
  /// must be ordered after this initialization by the architecture.
  // Invariant: `slot` is inside the admitted replicated storage and aligned
  // for `Element`; `initialize(to:)` writes one value there without reading a
  // previous value. The caller of this `@unsafe` method vouches the slot was
  // uninitialized and that no racing observer can read it during publication.
  @_semantics("tarwin.context.any")
  @unsafe public func initializeSlot<Element>(
    _ variable: PerCPUVariableOffset<Element>, forCPU cpu: Int, to value: Element
  ) -> Bool {
    guard let slot = unsafe slot(variable, forCPU: cpu) else { return false }
    unsafe slot.initialize(to: value)
    return true
  }

  /// Deinitialize one typed variable in one CPU's block.
  ///
  /// Block storage normally ends only after the composition has proved every
  /// processor left it, but the typed value must still be destroyed before the
  /// memory is reused for another type. The caller of this unsafe method
  /// vouches that the slot is initialized, that this is the value's single
  /// destruction edge and that no observer can use the slot afterwards.
  // Invariant: `slot` is inside the admitted replicated storage and aligned
  // for `Element`; `deinitialize(count: 1)` destroys exactly that one value
  // and does not touch neighbouring variables or padding. The caller of this
  // `@unsafe` method supplies the initialized-slot and exclusion proof.
  @_semantics("tarwin.context.any")
  @unsafe public func deinitializeSlot<Element>(
    _ variable: PerCPUVariableOffset<Element>, forCPU cpu: Int
  ) -> Bool {
    guard let slot = unsafe slot(variable, forCPU: cpu) else { return false }
    unsafe slot.deinitialize(count: 1)
    return true
  }

  /// Access one typed variable in one CPU's block.
  ///
  /// The closure is non-escaping: the mutable slot never leaves the primitive.
  /// The caller of this unsafe method vouches that the slot is initialized and
  /// that the access is serialized against the CPU that owns the slot and
  /// against every remote observer.
  // Invariant: `slot` either returns nil or a pointer inside this CPU's
  // admitted block, checked against the layout. The closure is invoked while
  // `self` is borrowed and cannot escape the pointer through this API; the
  // caller of this `@unsafe` method supplies the serialization proof.
  @_semantics("tarwin.context.any")
  @unsafe public func withSlot<Element, R: ~Copyable>(
    _ variable: PerCPUVariableOffset<Element>, forCPU cpu: Int,
    _ body: (inout Element) -> R
  ) -> R? {
    guard let slot = unsafe slot(variable, forCPU: cpu) else { return nil }
    return unsafe body(&slot.pointee)
  }
}
