/// A fixed table of records in storage its creator owns, read and written by
/// position with every position checked.
///
/// The package keeps its state in caller-provided buffers (it runs before and
/// underneath the allocator). A structure takes such a buffer once, when it is
/// created, and from then on reaches it only through this type: a position
/// outside the table stops the kernel in every build instead of touching the
/// memory beside it, so the code that works on the records needs no unsafe
/// construct of its own (Tarwin section 8.1 rule 1).
///
/// What the type cannot check is the buffer's lifetime, and that is its
/// creator's contract: the storage is initialized, holds `count` records, and
/// stays allocated and reached by no one else for as long as any copy of the
/// table is used. Like the buffer it wraps, a table is a reference to its
/// records: copies share them, and writing through a `let` table is allowed.
@safe
struct RecordTable<Element> {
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

  /// The storage itself, for the few places that hand it on to another
  /// structure or to a bulk operation.
  // Invariant: `base` and `count` are the buffer the table was created over.
  @_semantics("tarwin.context.any")
  var buffer: UnsafeMutableBufferPointer<Element> {
    unsafe UnsafeMutableBufferPointer(start: base, count: count)
  }

  /// Where the storage starts, for identifying it and for address arithmetic
  /// the callers answer for.
  // Invariant: `base` is the start of the buffer the table was created over.
  @_semantics("tarwin.context.any")
  var baseAddress: UnsafeMutablePointer<Element>? { unsafe base }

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

/// One record in storage its creator owns: the caller-provided state of a
/// structure (an index header, a ledger) that the structure's copies share.
///
/// The creator's contract is the one `RecordTable` states: the record is
/// initialized and stays allocated, reached through no other path, for as
/// long as any copy of the cell is used. A cell is a reference to the record,
/// so writing through a `let` cell is allowed.
@safe
struct RecordCell<Value> {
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

  /// The record's address, for handing the same storage to another structure.
  // Invariant: `address` is the initialized record the cell was created over.
  @_semantics("tarwin.context.any")
  var pointer: UnsafeMutablePointer<Value> { unsafe address }
}
