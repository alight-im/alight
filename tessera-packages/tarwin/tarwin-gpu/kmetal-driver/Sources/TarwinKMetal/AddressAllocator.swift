/// Caller-owned storage of one allocated range of a GPU address space.
public struct KMetalAddressSlot {
  internal var base: UInt64 = 0
  internal var bytes: UInt64 = 0
  /// What the driver said the range belongs to; 0 when it said nothing.
  internal var owner: UInt64 = 0
  /// Free bytes between the range below (or the start of the space) and
  /// this one.
  internal var gapBefore: UInt64 = 0
  /// Largest `gapBefore` of this record's subtree.
  internal var maxGap: UInt64 = 0
  internal var left: Int32 = -1
  internal var right: Int32 = -1
  internal var parent: Int32 = -1
  internal var height: Int32 = 0
  internal var nextFree: Int32 = -1

  public init() {}

  internal var pristine: Bool {
    base == 0 && bytes == 0 && owner == 0 && gapBefore == 0 && maxGap == 0 && left == -1 && right == -1
      && parent == -1 && height == 0 && nextFree == -1
  }
}

/// One live allocation of a GPU address space, as a lookup answers it.
public struct KMetalAddressHolder: Equatable {
  public let base: UInt64
  public let bytes: UInt64
  /// The owner the allocation was made for; 0 when none was named.
  public let owner: UInt64
}

/// The driver's allocator of one driver-managed GPU address space (Tarwin.md
/// section 22.1 rule 3: "a KMetal allocation's GPU address comes from the
/// driver's allocator"; Ember.md sections 8 and 29.3).
///
/// The space is the range the kernel reserved for it in the client's GPU
/// region (`DeviceSlot.reserveAddresses`), or any range the driver's device
/// translates. Every address and size is a multiple of one granule fixed at
/// creation (the device's translation page, or a larger power of two), so a
/// free range holds a request exactly when it is long enough. `allocate`
/// answers the lowest free range that holds the request; two live
/// allocations never share an address.
///
/// An address is reused only after the translation that stood there is
/// gone: `free` asks the driver, and keeps the range when the device or its
/// IOMMU may still hold the old translation (Ember.md section 8: "hardware
/// invalidation is complete before that translation leaves the table").
///
/// Allocated ranges form an AVL tree keyed by address over the caller's
/// slots. Each record carries the free bytes below it and each subtree the
/// largest such gap, so allocate, free and lookup are logarithmic in the
/// live allocations of this one space and nothing allocates or recurses.
public struct KMetalAddressAllocator: ~Copyable {
  public let base: UInt64
  public let bytes: UInt64
  public let granuleBytes: UInt64
  private let slots: UnsafeMutableBufferPointer<KMetalAddressSlot>
  private var root: Int32 = -1
  private var freeHead: Int32 = -1
  /// End of the highest allocation, or the start of the space.
  private var highEnd: UInt64
  public private(set) var count = 0

  /// `base` and `bytes` are nonzero multiples of `granuleBytes`, a power of
  /// two, and the space does not wrap. The slots are untouched ones.
  public init?(
    base: UInt64, bytes: UInt64, granuleBytes: UInt64,
    slots: UnsafeMutableBufferPointer<KMetalAddressSlot>
  ) {
    guard Self.accepts(bytes: bytes, granuleBytes: granuleBytes, slots: slots),
      base % granuleBytes == 0, bytes <= UInt64.max - base
    else { return nil }
    self.base = base
    self.bytes = bytes
    self.granuleBytes = granuleBytes
    self.slots = slots
    highEnd = base
    var index = Int32(slots.count)
    while index != 0 {
      index -= 1
      slots[Int(index)].nextFree = freeHead
      freeHead = index
    }
  }

  /// Whether an allocator can stand over a space of `bytes` with these
  /// slots, wherever the space begins: the granule is a power of two, the
  /// size a nonzero multiple of it and the slots untouched.
  public static func accepts(
    bytes: UInt64, granuleBytes: UInt64, slots: UnsafeMutableBufferPointer<KMetalAddressSlot>
  ) -> Bool {
    guard granuleBytes != 0, granuleBytes & (granuleBytes - 1) == 0, bytes != 0,
      bytes % granuleBytes == 0, !slots.isEmpty, slots.count <= Int(Int32.max)
    else { return false }
    for index in slots.indices where !slots[index].pristine { return false }
    return true
  }

  public var isEmpty: Bool { count == 0 }

  /// The GPU address of a new allocation of `bytes`, rounded up to the
  /// granule. nil when the size is zero, no slot is left or no free range
  /// of the space is long enough. `owner` is the driver's name for what the
  /// range backs (a buffer of one of its tables, say); `holder` answers it
  /// for any address of the range, so a GPU address leads to its object
  /// without a second index.
  public mutating func allocate(bytes requested: UInt64, owner: UInt64 = 0) -> UInt64? {
    guard requested != 0, requested <= bytes, freeHead >= 0 else { return nil }
    let size = (requested + (granuleBytes - 1)) & ~(granuleBytes - 1)
    guard size <= bytes else { return nil }
    let above = lowestGap(atLeast: size)
    let address: UInt64
    if above >= 0 {
      address = slots[Int(above)].base - slots[Int(above)].gapBefore
    } else {
      guard size <= base + bytes - highEnd else { return nil }
      address = highEnd
    }
    let index = freeHead
    freeHead = slots[Int(index)].nextFree
    slots[Int(index)] = KMetalAddressSlot()
    slots[Int(index)].base = address
    slots[Int(index)].bytes = size
    slots[Int(index)].owner = owner
    slots[Int(index)].height = 1
    // The range begins where the one below ends, so no gap lies below it,
    // and it hangs directly before `above` in address order.
    var parent: Int32
    if above >= 0 {
      slots[Int(above)].gapBefore -= size
      parent = above
      if slots[Int(parent)].left < 0 {
        slots[Int(parent)].left = index
      } else {
        parent = slots[Int(parent)].left
        while slots[Int(parent)].right >= 0 { parent = slots[Int(parent)].right }
        slots[Int(parent)].right = index
      }
    } else {
      highEnd = address + size
      parent = root
      if parent >= 0 {
        while slots[Int(parent)].right >= 0 { parent = slots[Int(parent)].right }
        slots[Int(parent)].right = index
      } else {
        root = index
      }
    }
    slots[Int(index)].parent = parent
    rebalance(from: parent)
    count += 1
    return address
  }

  /// The size of the allocation that begins at `address`; nil when none
  /// does.
  public func bytes(at address: UInt64) -> UInt64? {
    let index = find(address)
    return index >= 0 ? slots[Int(index)].bytes : nil
  }

  /// The base of the one live allocation that holds all of
  /// `address ..< address + bytes`; nil when the range is empty, wraps,
  /// leaves its allocation or touches a free address. A driver validates
  /// every GPU address a command names with it before execution (Ember.md
  /// section 8).
  public func allocation(holding address: UInt64, bytes length: UInt64) -> UInt64? {
    holder(of: address, bytes: length)?.base
  }

  /// The live allocation that holds all of `address ..< address + bytes`,
  /// with the owner it was allocated for; nil exactly when
  /// `allocation(holding:bytes:)` is.
  public func holder(of address: UInt64, bytes length: UInt64) -> KMetalAddressHolder? {
    guard length != 0, length <= UInt64.max - address else { return nil }
    // The highest allocation that begins at or below the address.
    var node = root
    var below: Int32 = -1
    while node >= 0 {
      if slots[Int(node)].base <= address {
        below = node
        node = slots[Int(node)].right
      } else {
        node = slots[Int(node)].left
      }
    }
    guard below >= 0 else { return nil }
    let record = slots[Int(below)]
    guard address + length <= record.base + record.bytes else { return nil }
    return KMetalAddressHolder(base: record.base, bytes: record.bytes, owner: record.owner)
  }

  /// End the allocation that begins at `address`. `invalidated` is asked
  /// once whether the device and its IOMMU hold no translation of the range
  /// any more; while they may, the range stays allocated and the answer is
  /// false. The range is free for the next allocation at once.
  public mutating func free(_ address: UInt64, invalidated: () -> Bool) -> Bool {
    let index = find(address)
    guard index >= 0, invalidated() else { return false }
    let merged = slots[Int(index)].gapBefore + slots[Int(index)].bytes
    var leaving = index
    if slots[Int(index)].left >= 0, slots[Int(index)].right >= 0 {
      // Two children: the next range up takes this record's place in the
      // tree, and with it the freed bytes below it.
      leaving = slots[Int(index)].right
      while slots[Int(leaving)].left >= 0 { leaving = slots[Int(leaving)].left }
      slots[Int(index)].base = slots[Int(leaving)].base
      slots[Int(index)].bytes = slots[Int(leaving)].bytes
      slots[Int(index)].owner = slots[Int(leaving)].owner
      slots[Int(index)].gapBefore = slots[Int(leaving)].gapBefore + merged
      unlink(leaving)
    } else {
      let next = successor(index)
      if next < 0 { highEnd = slots[Int(index)].base - slots[Int(index)].gapBefore }
      unlink(index)
      if next >= 0 {
        slots[Int(next)].gapBefore += merged
        var node = next
        while node >= 0 {
          update(node)
          node = slots[Int(node)].parent
        }
      }
    }
    slots[Int(leaving)] = KMetalAddressSlot()
    slots[Int(leaving)].nextFree = freeHead
    freeHead = leaving
    count -= 1
    return true
  }

  // MARK: Tree

  /// The lowest record whose gap below it holds `size`; -1 when none does.
  private func lowestGap(atLeast size: UInt64) -> Int32 {
    var node = root
    guard node >= 0, slots[Int(node)].maxGap >= size else { return -1 }
    while true {
      let record = slots[Int(node)]
      if record.left >= 0, slots[Int(record.left)].maxGap >= size {
        node = record.left
      } else if record.gapBefore >= size {
        return node
      } else if record.right >= 0, slots[Int(record.right)].maxGap >= size {
        node = record.right
      } else {
        return -1
      }
    }
  }

  private func find(_ address: UInt64) -> Int32 {
    var node = root
    while node >= 0 {
      let key = slots[Int(node)].base
      if address == key { return node }
      node = address < key ? slots[Int(node)].left : slots[Int(node)].right
    }
    return -1
  }

  /// The record of the next range up; -1 for the highest.
  private func successor(_ index: Int32) -> Int32 {
    var node = slots[Int(index)].right
    if node >= 0 {
      while slots[Int(node)].left >= 0 { node = slots[Int(node)].left }
      return node
    }
    node = index
    var parent = slots[Int(node)].parent
    while parent >= 0, slots[Int(parent)].right == node {
      node = parent
      parent = slots[Int(parent)].parent
    }
    return parent
  }

  /// Take a record with at most one child out of the tree.
  private mutating func unlink(_ index: Int32) {
    let record = slots[Int(index)]
    let child = record.left >= 0 ? record.left : record.right
    if child >= 0 { slots[Int(child)].parent = record.parent }
    replace(index, with: child, under: record.parent)
    rebalance(from: record.parent)
  }

  private mutating func replace(_ old: Int32, with new: Int32, under parent: Int32) {
    if parent < 0 {
      root = new
    } else if slots[Int(parent)].left == old {
      slots[Int(parent)].left = new
    } else {
      slots[Int(parent)].right = new
    }
  }

  private func height(_ node: Int32) -> Int32 { node >= 0 ? slots[Int(node)].height : 0 }

  private func update(_ node: Int32) {
    let record = slots[Int(node)]
    var gap = record.gapBefore
    if record.left >= 0 { gap = max(gap, slots[Int(record.left)].maxGap) }
    if record.right >= 0 { gap = max(gap, slots[Int(record.right)].maxGap) }
    slots[Int(node)].maxGap = gap
    slots[Int(node)].height = max(height(record.left), height(record.right)) + 1
  }

  /// Rotate `node` below its left child, which is returned with `node`'s
  /// former parent as its own; the caller hangs it there.
  private func rotateRight(_ node: Int32) -> Int32 {
    let pivot = slots[Int(node)].left
    let inner = slots[Int(pivot)].right
    slots[Int(node)].left = inner
    if inner >= 0 { slots[Int(inner)].parent = node }
    slots[Int(pivot)].right = node
    slots[Int(pivot)].parent = slots[Int(node)].parent
    slots[Int(node)].parent = pivot
    update(node)
    update(pivot)
    return pivot
  }

  private func rotateLeft(_ node: Int32) -> Int32 {
    let pivot = slots[Int(node)].right
    let inner = slots[Int(pivot)].left
    slots[Int(node)].right = inner
    if inner >= 0 { slots[Int(inner)].parent = node }
    slots[Int(pivot)].left = node
    slots[Int(pivot)].parent = slots[Int(node)].parent
    slots[Int(node)].parent = pivot
    update(node)
    update(pivot)
    return pivot
  }

  /// Refresh the summaries and restore the balance of every record from
  /// `start` up to the root.
  private mutating func rebalance(from start: Int32) {
    var node = start
    while node >= 0 {
      update(node)
      let parent = slots[Int(node)].parent
      let lean = height(slots[Int(node)].left) - height(slots[Int(node)].right)
      var top = node
      if lean > 1 {
        let left = slots[Int(node)].left
        if height(slots[Int(left)].left) < height(slots[Int(left)].right) {
          slots[Int(node)].left = rotateLeft(left)
        }
        top = rotateRight(node)
      } else if lean < -1 {
        let right = slots[Int(node)].right
        if height(slots[Int(right)].right) < height(slots[Int(right)].left) {
          slots[Int(node)].right = rotateRight(right)
        }
        top = rotateLeft(node)
      }
      if top != node { replace(node, with: top, under: parent) }
      node = parent
    }
  }
}
