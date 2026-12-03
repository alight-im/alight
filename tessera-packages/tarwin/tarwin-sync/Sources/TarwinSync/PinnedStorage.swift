/// Storage a primitive was handed at initialization: a slab of elements or
/// one cell, allocated, initialized and pinned by the caller, who keeps it
/// alive and touches it only through the primitive for as long as the
/// primitive exists. Tarwin section 8.1 rule 1: the unsafe pointer enters
/// here once, and every later access is bounds-checked, so the primitives
/// built on these types contain no unsafe code of their own. Mutual exclusion
/// between accesses is each primitive's own lock or atomic protocol.
@safe
struct PinnedSlab<Element: ~Copyable>: @unchecked Sendable {
  private let base: UnsafeMutablePointer<Element>
  let count: Int

  // Invariant: The caller's promise, taken once: `storage` is initialized,
  // outlives every copy of this value and is reached only through it.
  @_semantics("tarwin.context.any")
  init?(_ storage: UnsafeMutableBufferPointer<Element>) {
    guard let base = storage.baseAddress, !storage.isEmpty else { return nil }
    unsafe self.base = base
    self.count = storage.count
  }

  var indices: Range<Int> {
    @_semantics("tarwin.context.any") get { 0..<count }
  }

  subscript(index: Int) -> Element {
    // Invariant: `index` was just checked against the slab's bounds, and the
    // slab is initialized and alive by the initializer's contract.
    @_semantics("tarwin.context.any")
    unsafeAddress {
      precondition(index >= 0 && index < count)
      return unsafe UnsafePointer(base + index)
    }
    // Invariant: `index` was just checked against the slab's bounds, and the
    // slab is initialized and alive by the initializer's contract.
    @_semantics("tarwin.context.any")
    nonmutating unsafeMutableAddress {
      precondition(index >= 0 && index < count)
      return unsafe base + index
    }
  }
}

@safe
struct PinnedCell<Element: ~Copyable>: @unchecked Sendable {
  private let base: UnsafeMutablePointer<Element>

  // Invariant: The caller's promise, taken once: `cell` is initialized,
  // outlives every copy of this value and is reached only through it.
  @_semantics("tarwin.context.any")
  init(_ cell: UnsafeMutablePointer<Element>) { unsafe self.base = cell }

  var pointee: Element {
    // Invariant: The cell is initialized and alive by the initializer's
    // contract.
    @_semantics("tarwin.context.any")
    unsafeAddress { unsafe UnsafePointer(base) }
    // Invariant: The cell is initialized and alive by the initializer's
    // contract.
    @_semantics("tarwin.context.any")
    nonmutating unsafeMutableAddress { unsafe base }
  }
}
