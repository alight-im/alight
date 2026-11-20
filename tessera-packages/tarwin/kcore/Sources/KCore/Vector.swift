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
public struct KernelVector<Element>: ~Copyable {
  private var storage: UnsafeMutableRawPointer?
  public private(set) var count: Int
  public private(set) var capacity: Int
  public let typeIdentity: UInt64

  public init(typeIdentity: UInt64) {
    precondition(typeIdentity != 0, "kernel vector requires a nonzero type identity")
    self.storage = nil
    self.count = 0
    self.capacity = 0
    self.typeIdentity = typeIdentity
  }

  deinit {
    precondition(storage == nil, "KernelVector dropped before destroy(allocator:)")
  }

  public var isEmpty: Bool { count == 0 }

  private static var stride: Int { MemoryLayout<Element>.stride }
  private static var alignment: Int { MemoryLayout<Element>.alignment }

  private func elementPointer(_ index: Int) -> UnsafeMutablePointer<Element>? {
    guard index >= 0, index < count, let storage else { return nil }
    return storage.advanced(by: index * Self.stride).assumingMemoryBound(to: Element.self)
  }

  /// Return a copy of one initialized element. Kernel element types are value
  /// types; mutable ownership of the backing collection remains here.
  public func element(_ index: Int) -> Element? {
    elementPointer(index)?.pointee
  }

  /// Reserve at least `newCapacity` elements. Existing capacity is never
  /// shrunk implicitly. On failure the vector is completely unchanged.
  public mutating func reserveCapacity<A: KernelAllocator>(
    _ newCapacity: Int, allocator: inout A, context: KernelAllocationContext
  ) -> Bool {
    guard newCapacity >= 0 else { return false }
    if newCapacity <= capacity { return true }
    guard Self.stride > 0, Self.alignment > 0 else { return false }
    let (bytes, overflow) = UInt64(newCapacity).multipliedReportingOverflow(
      by: UInt64(Self.stride))
    guard !overflow, bytes != 0 else { return false }
    guard let replacement = allocator.allocate(
      size: bytes, alignment: UInt64(Self.alignment), type: typeIdentity, flags: context)
    else { return false }
    guard UInt(bitPattern: replacement) & UInt(Self.alignment - 1) == 0 else {
      allocator.free(replacement)
      return false
    }

    if let old = storage {
      replacement.assumingMemoryBound(to: Element.self).moveInitialize(
        from: old.assumingMemoryBound(to: Element.self), count: count)
      allocator.free(old)
    }
    storage = replacement
    capacity = newCapacity
    return true
  }

  /// Append one element, growing geometrically when necessary. The allocation
  /// context is selected by the caller, so use in AnyContext code cannot turn
  /// into a sleeping allocation inside the collection.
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
    guard let storage, count < capacity else { return false }
    storage.advanced(by: count * Self.stride).assumingMemoryBound(to: Element.self)
      .initialize(to: element)
    count += 1
    return true
  }

  /// Replace an initialized element and return its old value.
  public mutating func replace(_ index: Int, with element: Element) -> Element? {
    guard let pointer = elementPointer(index) else { return nil }
    let old = pointer.move()
    pointer.initialize(to: element)
    return old
  }

  @discardableResult
  public mutating func popLast() -> Element? {
    guard count != 0, let pointer = elementPointer(count - 1) else { return nil }
    count -= 1
    return pointer.move()
  }

  /// Remove one element, preserving the order of the elements after it.
  public mutating func remove(at index: Int) -> Element? {
    guard let pointer = elementPointer(index), let base = storage else { return nil }
    let removed = pointer.move()
    var destination = index
    while destination + 1 < count {
      let source = base.advanced(by: (destination + 1) * Self.stride)
        .assumingMemoryBound(to: Element.self)
      let target = base.advanced(by: destination * Self.stride)
        .assumingMemoryBound(to: Element.self)
      target.moveInitialize(from: source, count: 1)
      destination += 1
    }
    count -= 1
    return removed
  }

  /// Deinitialize every element while keeping the allocation for reuse.
  public mutating func removeAll() {
    guard let storage else {
      count = 0
      return
    }
    storage.assumingMemoryBound(to: Element.self).deinitialize(count: count)
    count = 0
  }

  /// Deinitialize all elements and return the storage to its allocator.
  /// This is idempotent: a zero-capacity or already destroyed vector has no
  /// allocation to return. The allocator must be the same allocation-domain
  /// owner that supplied the storage.
  public mutating func destroy<A: KernelAllocator>(allocator: inout A) {
    guard let storage else {
      count = 0
      capacity = 0
      return
    }
    storage.assumingMemoryBound(to: Element.self).deinitialize(count: count)
    allocator.free(storage)
    self.storage = nil
    count = 0
    capacity = 0
  }
}
