/// A contiguous element collection whose storage is always allocated through
/// a caller-supplied kernel allocator. No operation uses Swift's implicit heap:
/// growth, shrink preparation and destruction all receive the allocation
/// context at the call site. Moving or copying elements never allocates memory
/// owned by this collection.
///
/// The vector deliberately has no implicit deallocation. Kernel ownership is
/// explicit: after the last use call `destroy(allocator:)` with the allocator
/// that supplied the storage. Dropping a still-owning vector is a programming
/// error because a leak in the kernel heap has no later reconciler.
@safe
public struct KernelVector<Element>: ~Copyable {
  private var storage: UnsafeMutableRawPointer?
  public private(set) var count: Int
  public private(set) var capacity: Int
  public let typeIdentity: UInt64

  // Invariant: Stores nil; nothing is dereferenced.
  @_semantics("tarwin.context.any")
  public init(typeIdentity: UInt64) {
    precondition(typeIdentity != 0, "kernel vector requires a nonzero type identity")
    unsafe self.storage = nil
    self.count = 0
    self.capacity = 0
    self.typeIdentity = typeIdentity
  }

  // Invariant: Compares the storage pointer with nil; nothing is dereferenced.
  @_semantics("tarwin.context.any")
  deinit {
    unsafe precondition(storage == nil, "KernelVector dropped before destroy(allocator:)")
  }

  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { count == 0 }

  @_semantics("tarwin.context.any")
  private static var stride: Int { MemoryLayout<Element>.stride }
  @_semantics("tarwin.context.any")
  private static var alignment: Int { MemoryLayout<Element>.alignment }

  // Invariant: `index` is checked to lie in `0..<count`; `storage` holds
  // `capacity >= count` elements of `stride` bytes, the first `count`
  // initialized.
  @_semantics("tarwin.context.any")
  private func elementPointer(_ index: Int) -> UnsafeMutablePointer<Element>? {
    guard index >= 0, index < count, let storage = unsafe storage else { return nil }
    return unsafe storage.advanced(by: index * Self.stride).assumingMemoryBound(to: Element.self)
  }

  /// Return a copy of one initialized element. Kernel element types are value
  /// types; mutable ownership of the backing collection remains here.
  // Invariant: `storage` holds `capacity` elements of `stride` bytes, aligned
  // for `Element`, of which exactly the first `count` are initialized. Pointers
  // come from `elementPointer` (index checked against `count`) or are formed at
  // offsets below `capacity`; an element is moved out or deinitialized only
  // while counted and initialized only where none is.
  @_semantics("tarwin.context.any")
  public func element(_ index: Int) -> Element? {
    unsafe elementPointer(index)?.pointee
  }

  /// Reserve at least `newCapacity` elements. Existing capacity is never
  /// shrunk implicitly. On failure the vector is completely unchanged.
  // Invariant: `replacement` is a fresh allocation for the new capacity from
  // `allocator`, freed on the failure path; the `count` initialized elements
  // are moved exactly once into it before the old allocation, which came from
  // the same allocator, is freed.
  @_semantics("tarwin.context.any")
  public mutating func reserveCapacity<A: KernelAllocator>(
    _ newCapacity: Int, allocator: inout A, context: KernelAllocationContext
  ) -> Bool {
    guard newCapacity >= 0 else { return false }
    if newCapacity <= capacity { return true }
    guard Self.stride > 0, Self.alignment > 0 else { return false }
    let (bytes, overflow) = UInt64(newCapacity).multipliedReportingOverflow(
      by: UInt64(Self.stride))
    guard !overflow, bytes != 0 else { return false }
    guard
      let replacement = unsafe allocator.allocate(
        size: bytes, alignment: UInt64(Self.alignment), type: typeIdentity, flags: context)
    else { return false }
    guard UInt(bitPattern: replacement) & UInt(Self.alignment - 1) == 0 else {
      unsafe allocator.free(replacement)
      return false
    }

    if let old = unsafe storage {
      unsafe replacement.assumingMemoryBound(to: Element.self).moveInitialize(
        from: old.assumingMemoryBound(to: Element.self), count: count)
      unsafe allocator.free(old)
    }
    unsafe storage = unsafe replacement
    capacity = newCapacity
    return true
  }

  /// Append one element, growing geometrically when necessary. The allocation
  /// context is selected by the caller, so use in AnyContext code cannot turn
  /// into a sleeping allocation inside the collection.
  // Invariant: `storage` holds `capacity` elements of `stride` bytes, aligned
  // for `Element`, of which exactly the first `count` are initialized. Pointers
  // come from `elementPointer` (index checked against `count`) or are formed at
  // offsets below `capacity`; an element is moved out or deinitialized only
  // while counted and initialized only where none is.
  @_semantics("tarwin.context.any")
  public mutating func append<A: KernelAllocator>(
    _ element: Element, allocator: inout A, context: KernelAllocationContext
  ) -> Bool {
    if count == capacity {
      if capacity == 0 {
        guard reserveCapacity(1, allocator: &allocator, context: context) else { return false }
      } else {
        guard capacity <= Int.max / 2,
          reserveCapacity(capacity * 2, allocator: &allocator, context: context)
        else { return false }
      }
    }
    guard let storage = unsafe storage, count < capacity else { return false }
    unsafe storage.advanced(by: count * Self.stride).assumingMemoryBound(to: Element.self)
      .initialize(to: element)
    count += 1
    return true
  }

  /// Insert one element at `index`, preserving the order of the elements on
  /// both sides of it. Insertion at `count` is append. Growth uses the same
  /// geometric reserve rule as `append`; an allocation failure leaves every
  /// element, count and capacity untouched.
  // Invariant: `storage` holds `capacity` elements of `stride` bytes, aligned
  // for `Element`, of which exactly the first `count` are initialized. The
  // backward move always writes a slot the just-vacated source made
  // uninitialized (first the unused slot at `count`), so no element is
  // initialized twice or lost before `count` is advanced.
  @_semantics("tarwin.context.any")
  public mutating func insert<A: KernelAllocator>(
    _ element: Element, at index: Int, allocator: inout A,
    context: KernelAllocationContext
  ) -> Bool {
    guard index >= 0, index <= count else { return false }
    if count == capacity {
      if capacity == 0 {
        guard reserveCapacity(1, allocator: &allocator, context: context) else { return false }
      } else {
        guard capacity <= Int.max / 2,
          reserveCapacity(capacity * 2, allocator: &allocator, context: context)
        else { return false }
      }
    }
    guard let base = unsafe storage, count < capacity else { return false }
    var cursor = count
    while cursor > index {
      let source = unsafe base.advanced(by: (cursor - 1) * Self.stride)
        .assumingMemoryBound(to: Element.self)
      let target = unsafe base.advanced(by: cursor * Self.stride)
        .assumingMemoryBound(to: Element.self)
      unsafe target.moveInitialize(from: source, count: 1)
      cursor -= 1
    }
    unsafe base.advanced(by: index * Self.stride).assumingMemoryBound(to: Element.self)
      .initialize(to: element)
    count += 1
    return true
  }

  /// Replace an initialized element and return its old value.
  // Invariant: `storage` holds `capacity` elements of `stride` bytes, aligned
  // for `Element`, of which exactly the first `count` are initialized. Pointers
  // come from `elementPointer` (index checked against `count`) or are formed at
  // offsets below `capacity`; an element is moved out or deinitialized only
  // while counted and initialized only where none is.
  @_semantics("tarwin.context.any")
  public mutating func replace(_ index: Int, with element: Element) -> Element? {
    guard let pointer = unsafe elementPointer(index) else { return nil }
    let old = unsafe pointer.move()
    unsafe pointer.initialize(to: element)
    return old
  }

  // Invariant: `storage` holds `capacity` elements of `stride` bytes, aligned
  // for `Element`, of which exactly the first `count` are initialized. Pointers
  // come from `elementPointer` (index checked against `count`) or are formed at
  // offsets below `capacity`; an element is moved out or deinitialized only
  // while counted and initialized only where none is.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func popLast() -> Element? {
    guard count != 0, let pointer = unsafe elementPointer(count - 1) else { return nil }
    count -= 1
    return unsafe pointer.move()
  }

  /// Remove one element without preserving order: the last element moves
  /// into the vacated position. This is the correct removal primitive for
  /// fixed kernel work sets whose entries have no observable ordering; callers
  /// that do expose order must use `remove(at:)`, which pays the shift.
  // Invariant: `storage` holds `capacity` elements of `stride` bytes, aligned
  // for `Element`, of which exactly the first `count` are initialized. The
  // removed slot is moved out before the last element is move-initialized
  // into it, and the final slot is then outside the new count.
  @_semantics("tarwin.context.any")
  public mutating func swapRemove(at index: Int) -> Element? {
    guard let pointer = unsafe elementPointer(index), let base = unsafe storage else { return nil }
    let last = count - 1
    let removed = unsafe pointer.move()
    if index != last {
      let source = unsafe base.advanced(by: last * Self.stride)
        .assumingMemoryBound(to: Element.self)
      unsafe pointer.moveInitialize(from: source, count: 1)
    }
    count -= 1
    return removed
  }

  /// Remove one element, preserving the order of the elements after it.
  // Invariant: `storage` holds `capacity` elements of `stride` bytes, aligned
  // for `Element`, of which exactly the first `count` are initialized. Pointers
  // come from `elementPointer` (index checked against `count`) or are formed at
  // offsets below `capacity`; an element is moved out or deinitialized only
  // while counted and initialized only where none is.
  @_semantics("tarwin.context.any")
  public mutating func remove(at index: Int) -> Element? {
    guard let pointer = unsafe elementPointer(index), let base = unsafe storage else { return nil }
    let removed = unsafe pointer.move()
    var destination = index
    while destination + 1 < count {
      let source = unsafe base.advanced(by: (destination + 1) * Self.stride)
        .assumingMemoryBound(to: Element.self)
      let target = unsafe base.advanced(by: destination * Self.stride)
        .assumingMemoryBound(to: Element.self)
      unsafe target.moveInitialize(from: source, count: 1)
      destination += 1
    }
    count -= 1
    return removed
  }

  /// Move every live element into caller-owned uninitialized output storage
  /// in exact vector index order, keeping the vector allocation for reuse.
  /// `nil` means the output cannot hold the live population; in that case the
  /// vector is left completely unchanged. Otherwise the returned count names
  /// exactly the initialized prefix of `output`, while the vector is empty:
  /// controlled teardown can destroy, reuse or inspect those elements without
  /// reverse-order `popLast` spelling or an order-preserving removal scan.
  ///
  /// The output storage is borrowed only for the duration of the call. It
  /// must be valid, exclusive, uninitialized and disjoint from the vector's
  /// allocation for at least `count` elements. Elements past the returned
  /// prefix are not written. This operation moves rather than deinitializes:
  /// ownership of every element is transferred exactly once. Cost is linear
  /// in the live population, never in unused reserved capacity.
  // Invariant: The caller of this `@unsafe` method vouches that `output`
  // names uninitialized, exclusive storage for `outputCapacity` elements and
  // is disjoint from the vector allocation. The capacity check happens before
  // any mutation; `live <= outputCapacity` thereafter, so the move-initialized
  // output prefix is in bounds. `storage` holds `capacity` elements of
  // `stride` bytes, aligned for `Element`, exactly the first `live` of them
  // initialized; `moveInitialize` moves each once, after which those source
  // slots are outside the vector's initialized population.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func drain(
    into output: UnsafeMutablePointer<Element>, capacity outputCapacity: Int
  ) -> Int? {
    guard outputCapacity >= 0, outputCapacity >= count else { return nil }
    let live = count
    if live == 0 { return 0 }
    guard let storage = unsafe storage else { return nil }
    let source = unsafe storage.assumingMemoryBound(to: Element.self)
    unsafe output.moveInitialize(from: source, count: live)
    count = 0
    return live
  }

  /// Deinitialize every element while keeping the allocation for reuse.
  // Invariant: `storage` holds `capacity` elements of `stride` bytes, aligned
  // for `Element`, of which exactly the first `count` are initialized. Pointers
  // come from `elementPointer` (index checked against `count`) or are formed at
  // offsets below `capacity`; an element is moved out or deinitialized only
  // while counted and initialized only where none is.
  @_semantics("tarwin.context.any")
  public mutating func removeAll() {
    guard let storage = unsafe storage else {
      count = 0
      return
    }
    unsafe storage.assumingMemoryBound(to: Element.self).deinitialize(count: count)
    count = 0
  }

  /// Deinitialize all elements and return the storage to its allocator.
  /// This is idempotent: a zero-capacity or already destroyed vector has no
  /// allocation to return. The allocator must be the same allocation-domain
  /// owner that supplied the storage.
  // Invariant: `storage` is the allocation `reserveCapacity` obtained and its
  // first `count` elements are initialized; the caller passes the allocator
  // that made it, and the pointer is cleared so it is freed once.
  @_semantics("tarwin.context.any")
  public mutating func destroy<A: KernelAllocator>(allocator: inout A) {
    guard let storage = unsafe storage else {
      count = 0
      capacity = 0
      return
    }
    unsafe storage.assumingMemoryBound(to: Element.self).deinitialize(count: count)
    unsafe allocator.free(storage)
    unsafe self.storage = nil
    count = 0
    capacity = 0
  }
}
