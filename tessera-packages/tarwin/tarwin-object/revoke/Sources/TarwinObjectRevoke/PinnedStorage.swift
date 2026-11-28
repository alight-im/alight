/// Storage a revocation primitive was handed at initialization. The caller
/// allocates, initializes and pins the storage, keeps it alive for the whole
/// primitive and reaches it only through the primitive. Unsafe pointers enter
/// at this boundary; the registry built on these types indexes only slots it
/// proved in range.
@safe
struct RevocationPinnedSlab<Element: ~Copyable>: @unchecked Sendable {
  private let base: UnsafeMutablePointer<Element>?
  let count: Int

  // Invariant: The caller's promise, taken once: `storage` is initialized,
  // outlives every copy of this value and is reached only through it.
  @_semantics("tarwin.context.any")
  init(_ storage: UnsafeMutableBufferPointer<Element>) {
    unsafe self.base = storage.baseAddress
    self.count = storage.count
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
struct RevocationPinnedCell<Element: ~Copyable>: @unchecked Sendable {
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
