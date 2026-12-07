/// One independently stored value per CPU over caller-owned contiguous element
/// storage. The architecture layer supplies the current CPU index; storage
/// must be pinned until all CPUs have left every critical section using it.
///
/// This is an indexed array by logical CPU, not the Tarwin §8.4 replicated
/// linker-section variable form. Use it for data whose representation really
/// is one contiguous array indexed by CPU; use `PerCPUVariable` when declaring
/// a variable in the per-CPU block.
@safe
public struct PerCPUArray<Element>: ~Copyable {
  private let storage: UnsafeMutableBufferPointer<Element>
  public let cpuCount: Int

  // Invariant: The caller of this `@unsafe` initializer vouches that `storage`
  // holds one initialized element per CPU, pinned for the array's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(storage: UnsafeMutableBufferPointer<Element>, cpuCount: Int) {
    guard cpuCount > 0, cpuCount <= storage.count else { return nil }
    unsafe self.storage = unsafe storage
    self.cpuCount = cpuCount
  }

  @_semantics("tarwin.context.any")
  public func exists(forCPU cpu: Int) -> Bool {
    cpu >= 0 && cpu < cpuCount
  }

  /// Access one CPU's element. Interrupt or migration exclusion is the
  /// caller's architecture-specific responsibility and is documented at that
  /// boundary.
  // Invariant: `exists(forCPU:)` checked `cpu` against the CPU count, which the
  // initializer checked against `storage.count`, so the element is inside the
  // buffer. Access to it is the caller's to serialize, which is why this is
  // `@unsafe`.
  @_semantics("tarwin.context.any")
  @unsafe public func slot(forCPU cpu: Int) -> UnsafeMutablePointer<Element>? {
    guard exists(forCPU: cpu), let base = unsafe storage.baseAddress else { return nil }
    return unsafe base + cpu
  }

  // Invariant: `slot(forCPU:)` returns a pointer inside `storage` or nil. The
  // caller of this `@unsafe` function vouches that nothing else touches this
  // CPU's element during `body` (interrupts masked or migration disabled).
  @_semantics("tarwin.context.any")
  @unsafe public func withSlot<R: ~Copyable>(forCPU cpu: Int, _ body: (inout Element) -> R) -> R? {
    guard let slot = unsafe slot(forCPU: cpu) else { return nil }
    return unsafe body(&slot.pointee)
  }
}

/// One typed variable declared in the replicated per-CPU block.
///
/// `PerCPUVariable` is the declaration-facing form of Tarwin §8.4: a layout
/// assigns the variable one immutable offset, the block replicates that offset
/// for every logical CPU, and this value binds the two so users name the
/// variable rather than repeating layout arithmetic. It copies only immutable
/// formatting facts, never storage ownership; the admitting `PerCPUBlock` and
/// its caller-vouched pinned allocation must outlive every use.
///
/// All memory access remains explicitly unsafe. The type can prove CPU range,
/// layout shape, offset alignment and address arithmetic locally. It cannot
/// prove that the block remains alive, that the slot is initialized, that the
/// current thread cannot migrate, or that a remote observer is serialized;
/// those proofs belong to the architecture, scheduler and composition using
/// the variable.
@safe
public struct PerCPUVariable<Element>: Sendable {
  /// Immutable offset assigned to this variable in every replicated block.
  public let offset: PerCPUVariableOffset<Element>
  /// Number of replicated blocks the declaration was bound to.
  public let cpuCount: Int
  /// Bytes from one CPU's block base to the next.
  public let blockStride: Int
  private let layout: PerCPUSectionLayout
  private let firstBlock: UInt64

  /// Bind one layout offset to the replicated block that stores it.
  ///
  /// The initializer validates that the offset fits the block layout and that
  /// the block population is nonempty. It performs no memory access and does
  /// not copy or consume the block. As with the lower-level block API, fitting
  /// the same layout shape cannot prove provenance when two independent
  /// layouts coincidentally agree; mixing declarations across layouts is the
  /// caller's bug. The caller must keep the block storage alive for every
  /// later unsafe access through this declaration.
  @_semantics("tarwin.context.any")
  public init?(block: borrowing PerCPUBlock, offset: PerCPUVariableOffset<Element>) {
    guard block.cpuCount > 0, block.layout.contains(offset: offset) else { return nil }
    self.offset = offset
    cpuCount = block.cpuCount
    blockStride = block.blockStride
    layout = block.layout
    firstBlock = block.firstBlock
  }

  /// Whether `cpu` names one replicated instance of this variable.
  @_semantics("tarwin.context.any")
  public func exists(forCPU cpu: Int) -> Bool {
    cpu >= 0 && cpu < cpuCount
  }

  /// Base address of the replicated block containing this variable on `cpu`.
  /// This is constant-time arithmetic and never scans the variable table or
  /// the processor population.
  @_semantics("tarwin.context.any")
  public func blockBase(forCPU cpu: Int) -> UInt64? {
    guard exists(forCPU: cpu) else { return nil }
    return layout.blockBase(forCPU: cpu, firstBlock: firstBlock)
  }

  /// Resolve this variable's typed slot on one CPU.
  ///
  /// The caller of this unsafe method vouches for block lifetime, slot
  /// initialization when dereferencing, migration or interrupt exclusion and
  /// every cross-CPU serialization rule required by the variable.
  // Invariant: `blockBase` admits only an in-range CPU whose overflow-free
  // extent was proved by `PerCPUSectionLayout`; `offset.slot` revalidates the
  // variable shape, offset alignment and pointer formation against the same
  // layout. Forming the pointer dereferences nothing, and the caller of this
  // `@unsafe` method owns lifetime and serialization.
  @_semantics("tarwin.context.any")
  @unsafe public func slot(forCPU cpu: Int) -> UnsafeMutablePointer<Element>? {
    guard let base = blockBase(forCPU: cpu) else { return nil }
    return unsafe offset.slot(inBlockBase: base, section: layout)
  }

  /// Initialize this variable on one CPU.
  ///
  /// The caller of this unsafe method vouches that the slot is uninitialized,
  /// that no observer can read it before the architecture's publication edge,
  /// and that no live value is overwritten. This is normally used while the
  /// composition brings up the CPU whose block holds the value.
  // Invariant: `slot` either returns nil or a layout-checked pointer inside
  // the admitted block; `initialize(to:)` writes exactly one value without
  // reading a previous one. The caller of this `@unsafe` method supplies the
  // uninitialized-slot and publication proofs.
  @_semantics("tarwin.context.any")
  @unsafe public func initialize(forCPU cpu: Int, to value: Element) -> Bool {
    guard let slot = unsafe slot(forCPU: cpu) else { return false }
    unsafe slot.initialize(to: value)
    return true
  }

  /// Deinitialize this variable on one CPU.
  ///
  /// The caller of this unsafe method vouches that the slot is initialized,
  /// that this is the value's single destruction edge, and that no observer
  /// can use the storage afterwards. Block memory itself remains owned by the
  /// original allocation.
  // Invariant: `slot` either returns nil or a layout-checked pointer inside
  // the admitted block; `deinitialize(count: 1)` destroys exactly that one
  // value. The caller of this `@unsafe` method supplies the initialized-slot
  // and exclusion proofs.
  @_semantics("tarwin.context.any")
  @unsafe public func deinitialize(forCPU cpu: Int) -> Bool {
    guard let slot = unsafe slot(forCPU: cpu) else { return false }
    unsafe slot.deinitialize(count: 1)
    return true
  }

  /// Access this variable on one CPU through a non-escaping closure.
  ///
  /// The caller of this unsafe method vouches that the slot is initialized and
  /// that the access is serialized against the owning CPU and every remote
  /// observer. The closure cannot escape the slot through this API.
  // Invariant: `slot` either returns nil or a layout-checked pointer inside
  // the admitted block. The closure is invoked while this descriptor is
  // borrowed and receives no ownership of the block storage; the caller of
  // this `@unsafe` method supplies initialization and serialization proofs.
  @_semantics("tarwin.context.any")
  @unsafe public func withSlot<R: ~Copyable>(forCPU cpu: Int, _ body: (inout Element) -> R) -> R? {
    guard let slot = unsafe slot(forCPU: cpu) else { return nil }
    return unsafe body(&slot.pointee)
  }
}
