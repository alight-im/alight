/// Storage a primitive was handed at initialization: a slab of elements or
/// one cell, allocated, initialized and pinned by the caller, who keeps it
/// alive and touches it only through the primitive for as long as the
/// primitive exists. Tarwin section 8.1 rule 1: the unsafe pointer enters
/// here once, so the primitives built on these types contain no unsafe code
/// of their own. A primitive indexes its slab only with a slot it took from
/// its own links (after testing the end mark) or with a caller's index it has
/// compared with `count`; the accessor asserts that, which checks it in every
/// debug build and costs the kernel's optimized build nothing. Mutual
/// exclusion between accesses is each primitive's own lock or atomic
/// protocol.
@safe
struct PinnedSlab<Element: ~Copyable>: @unchecked Sendable {
  private let base: UnsafeMutablePointer<Element>?
  let count: Int

  // Invariant: The caller's promise, taken once: `storage` is initialized,
  // outlives every copy of this value and is reached only through it.
  @_semantics("tarwin.context.any")
  init(_ storage: UnsafeMutableBufferPointer<Element>) {
    unsafe self.base = storage.baseAddress
    self.count = storage.count
  }

  var isEmpty: Bool {
    @_semantics("tarwin.context.any") get { count == 0 }
  }

  /// Whether both values name the same caller storage. An identity test
  /// only; nothing is read through either pointer.
  // Invariant: The two addresses are compared, never followed.
  @_semantics("tarwin.context.any")
  func isSameStorage(as other: PinnedSlab<Element>) -> Bool {
    unsafe base == other.base && count == other.count
  }

  var indices: Range<Int> {
    @_semantics("tarwin.context.any") get { 0..<count }
  }

  subscript(index: Int) -> Element {
    // Invariant: `index` is a slot of this slab (the owning primitive's
    // obligation, stated on the type and asserted here), and the slab is
    // initialized and alive by the initializer's contract.
    @_semantics("tarwin.context.any")
    @inline(__always)
    unsafeAddress {
      assert(UInt(bitPattern: index) < UInt(bitPattern: count))
      return unsafe UnsafePointer(base.unsafelyUnwrapped + index)
    }
    // Invariant: `index` is a slot of this slab (the owning primitive's
    // obligation, stated on the type and asserted here), and the slab is
    // initialized and alive by the initializer's contract.
    @_semantics("tarwin.context.any")
    @inline(__always)
    nonmutating unsafeMutableAddress {
      assert(UInt(bitPattern: index) < UInt(bitPattern: count))
      return unsafe base.unsafelyUnwrapped + index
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
    @inline(__always)
    unsafeAddress { unsafe UnsafePointer(base) }
    // Invariant: The cell is initialized and alive by the initializer's
    // contract.
    @_semantics("tarwin.context.any")
    @inline(__always)
    nonmutating unsafeMutableAddress { unsafe base }
  }
}
