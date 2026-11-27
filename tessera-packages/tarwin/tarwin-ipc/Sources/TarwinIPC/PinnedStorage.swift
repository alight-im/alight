/// Storage an IPC primitive was handed at initialization: a slab of elements
/// allocated, initialized and pinned by the caller, who keeps it alive and
/// touches it only through the primitive for as long as the primitive exists.
/// Tarwin section 8.1 rule 1: the unsafe pointer enters here once, so the
/// primitives built on this type contain no unsafe code of their own. A
/// primitive indexes its slab only with a slot it took from its own links
/// (after testing the end mark) or with a caller's index it has compared with
/// `count`; the accessor asserts that, which checks it in every debug build
/// and costs the kernel's optimized build nothing. Mutual exclusion between
/// accesses is each primitive's own lock or atomic protocol.
@safe
public struct IPCPinnedSlab<Element: ~Copyable>: @unchecked Sendable {
  private let base: UnsafeMutablePointer<Element>?
  public let count: Int

  // Invariant: The caller's promise, taken once: `storage` is initialized,
  // outlives every copy of this value and is reached only through it.
  @_semantics("tarwin.context.any")
  public init(_ storage: UnsafeMutableBufferPointer<Element>) {
    unsafe self.base = storage.baseAddress
    self.count = storage.count
  }

  public var isEmpty: Bool {
    @_semantics("tarwin.context.any") get { count == 0 }
  }

  public var indices: Range<Int> {
    @_semantics("tarwin.context.any") get { 0..<count }
  }

  // Invariant: derived storage stays inside the initialized slab and has the
  // same owner, lifetime and single-accessor discipline as the whole slab.
  private init(base: UnsafeMutablePointer<Element>?, count: Int) {
    unsafe self.base = base
    self.count = count
  }

  /// A fixed sub-slab of this slab. It is compiler-owned storage too: the
  /// range is checked here once, the derived wrapper carries only its own
  /// count, and every later access goes through the same indexed accessor.
  @_semantics("tarwin.context.any")
  public func slice(_ range: Range<Int>) -> IPCPinnedSlab<Element> {
    precondition(range.lowerBound >= 0 && range.upperBound <= count)
    guard !range.isEmpty else { return unsafe IPCPinnedSlab(base: nil, count: 0) }
    return unsafe IPCPinnedSlab(
      base: base.unsafelyUnwrapped + range.lowerBound, count: range.count)
  }

  public subscript(index: Int) -> Element {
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
