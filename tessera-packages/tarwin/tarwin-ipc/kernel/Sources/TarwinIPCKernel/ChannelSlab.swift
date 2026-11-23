/// Storage the channel space was handed at initialization: a slab of
/// elements allocated and pinned by the caller, who keeps it alive and
/// touches it only through the space for as long as the space exists.
/// Tarwin section 8.1 rule 1: the unsafe pointer enters here once. The space
/// indexes a slab only with a slot it took from its own links (after testing
/// the end mark), with an index it has compared with `count`, or with the
/// index `slot(of:)` found for an address; the accessor asserts that. Mutual
/// exclusion between accesses is the space's own locks.
@safe
struct ChannelSlab<Element: ~Copyable>: @unchecked Sendable {
  private let base: UnsafeMutablePointer<Element>
  let count: Int

  // Invariant: The caller's promise, taken once: `storage` outlives every
  // copy of this value and is reached only through it.
  @_semantics("tarwin.context.any")
  init?(_ storage: UnsafeMutableBufferPointer<Element>) {
    guard let base = storage.baseAddress, !storage.isEmpty else { return nil }
    unsafe self.base = base
    self.count = storage.count
  }

  subscript(index: Int) -> Element {
    // Invariant: `index` is a slot of this slab (the space's obligation,
    // asserted here), and the slab is alive by the initializer's contract.
    @_semantics("tarwin.context.any")
    @inline(__always)
    unsafeAddress {
      assert(UInt(bitPattern: index) < UInt(bitPattern: count))
      return unsafe UnsafePointer(base + index)
    }
    // Invariant: As for the read accessor.
    @_semantics("tarwin.context.any")
    @inline(__always)
    nonmutating unsafeMutableAddress {
      assert(UInt(bitPattern: index) < UInt(bitPattern: count))
      return unsafe base + index
    }
  }

  /// The address of one slot, for storage the slab's owner publishes.
  // Invariant: `index` is a slot of this slab, asserted here, so the address
  // stays inside the storage.
  @_semantics("tarwin.context.any")
  func address(_ index: Int) -> UnsafeMutablePointer<Element> {
    assert(UInt(bitPattern: index) < UInt(bitPattern: count))
    return unsafe base + index
  }

  /// `length` consecutive slots from `first`, for a queue that owns them.
  // Invariant: The range is inside the slab, asserted here.
  @_semantics("tarwin.context.any")
  func region(_ first: Int, _ length: Int) -> UnsafeMutableBufferPointer<Element> {
    assert(first >= 0 && length >= 0 && first <= count - length)
    return unsafe UnsafeMutableBufferPointer(start: base + first, count: length)
  }

  /// The slot an address lies in, or nil when it is outside the slab. The
  /// address is only compared and subtracted, never followed.
  // Invariant: Both addresses are turned into integers; no pointer is formed
  // or dereferenced.
  @_semantics("tarwin.context.any")
  func slot(of address: UnsafeRawPointer) -> Int? {
    let first = unsafe UInt(bitPattern: base)
    let at = UInt(bitPattern: address)
    let stride = UInt(MemoryLayout<Element>.stride)
    guard at >= first, (at - first) / stride < UInt(count) else { return nil }
    return Int((at - first) / stride)
  }

  /// Fill storage the caller handed over uninitialized.
  // Invariant: `index` is a slot of this slab, asserted here; the slot is
  // uninitialized or holds a trivially destructible value (the space's
  // obligation), so overwriting it leaks nothing.
  @_semantics("tarwin.context.any")
  func initialize(_ index: Int, to value: consuming Element) {
    assert(UInt(bitPattern: index) < UInt(bitPattern: count))
    unsafe (base + index).initialize(to: value)
  }
}
