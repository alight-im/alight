/// A fixed table of coordination records in storage its creator owns.
///
/// The fault coordinator runs underneath the kernel allocator. Its tables are
/// therefore caller-provided fixed storage, exactly like the memory object's
/// own tables. Copies of this veneer share the records; the creator's contract
/// is that the buffer is initialized, contains `count` records, stays pinned,
/// and is reached through nothing else for the life of every use.
@safe
struct VirtRecordTable<Element> {
  private let base: UnsafeMutablePointer<Element>?
  let count: Int

  // Invariant: the caller hands over initialized storage of `buffer.count`
  // records that outlives every use of the table; the table keeps exactly
  // that base and count.
  @_semantics("tarwin.context.any")
  init(_ buffer: UnsafeMutableBufferPointer<Element>) {
    unsafe base = buffer.baseAddress
    count = buffer.count
  }

  @_semantics("tarwin.context.any")
  var isEmpty: Bool { count == 0 }

  @_semantics("tarwin.context.any")
  var indices: Range<Int> { 0..<count }

  // Invariant: `position` is checked to be inside `0..<count`, and a table
  // with a count above zero has a base, so the address formed is that of an
  // initialized record inside the storage the creator vouched for.
  subscript(position: Int) -> Element {
    @_semantics("tarwin.context.any")
    unsafeAddress {
      precondition(UInt(bitPattern: position) < UInt(bitPattern: count))
      return unsafe UnsafePointer(base.unsafelyUnwrapped + position)
    }
    @_semantics("tarwin.context.any")
    nonmutating unsafeMutableAddress {
      precondition(UInt(bitPattern: position) < UInt(bitPattern: count))
      return unsafe base.unsafelyUnwrapped + position
    }
  }
}

/// One caller-owned coordination record shared by every copy of a table
/// veneer. The same lifetime contract as `VirtRecordTable` applies.
@safe
struct VirtRecordCell<Value> {
  private let address: UnsafeMutablePointer<Value>

  // Invariant: the caller hands over one initialized record that outlives
  // every use of the cell.
  @_semantics("tarwin.context.any")
  init(_ pointer: UnsafeMutablePointer<Value>) {
    unsafe address = pointer
  }

  // Invariant: `address` is the initialized record the cell was created over.
  var pointee: Value {
    @_semantics("tarwin.context.any")
    unsafeAddress { unsafe UnsafePointer(address) }
    @_semantics("tarwin.context.any")
    nonmutating unsafeMutableAddress { unsafe address }
  }
}

@inline(__always)
func virtAvalanche(_ input: UInt64) -> UInt64 {
  var value = input
  value ^= value >> 30
  value = value &* 0xbf58_476d_1ce4_e5b9
  value ^= value >> 27
  value = value &* 0x94d0_49bb_1331_11eb
  value ^= value >> 31
  return value
}
