/// A fixed table of records in storage its creator owns, read and written by
/// position with every position checked — this package's own rendering of
/// tarwin-mm's RecordTable, which is not public. Same contract: the caller
/// hands over initialized storage of `count` records that outlives every use
/// of the table, and a position outside the table stops the kernel in every
/// build instead of touching the memory beside it.
@safe
struct ReclaimRecords<Element> {
  private let base: UnsafeMutablePointer<Element>?
  let count: Int

  // Invariant: the caller hands over initialized storage of `buffer.count`
  // records that outlives every use of the table; the table keeps exactly
  // that base and count.
  init(_ buffer: UnsafeMutableBufferPointer<Element>) {
    unsafe base = buffer.baseAddress
    count = buffer.count
  }

  var indices: Range<Int> { 0..<count }

  // Invariant: `position` is checked to be inside `0..<count`, and a table
  // with a count above zero has a base, so the address formed is that of an
  // initialized record inside the storage the creator vouched for.
  subscript(position: Int) -> Element {
    unsafeAddress {
      precondition(UInt(bitPattern: position) < UInt(bitPattern: count))
      return unsafe UnsafePointer(base.unsafelyUnwrapped + position)
    }
    nonmutating unsafeMutableAddress {
      precondition(UInt(bitPattern: position) < UInt(bitPattern: count))
      return unsafe UnsafeMutablePointer(base.unsafelyUnwrapped + position)
    }
  }
}
