/// The nodes between a tree's root and the node an operation works on, held
/// in the operation's own frame. The package's ordered indexes are AVL trees
/// whose records carry child links and no parent link, so an insertion, a
/// removal or an ordered walk has to remember the way it came. It remembers
/// it here, in a loop, instead of in one activation per level: no function of
/// the package recurses (Tarwin section 8.1 rule 5), and the stack an index
/// operation takes is this fixed record whatever the tree holds
/// (section 8.3).
///
/// An AVL tree of height `h` holds at least `F(h + 2) - 1` records, so a
/// tree whose record count fits an `Int` is at most 90 levels deep, the bound
/// `kcore`'s `IntrusiveTree.maximumHeight` states. The capacity is above it:
/// a path that would not fit is a corrupted tree, and the operation stops the
/// kernel rather than follow it.
struct TreePath {
  static var capacity: Int { 96 }

  private typealias Row = (Int, Int, Int, Int, Int, Int, Int, Int)
  private var rows: (Row, Row, Row, Row, Row, Row, Row, Row, Row, Row, Row, Row)
  private(set) var count = 0

  init() {
    let row: Row = (0, 0, 0, 0, 0, 0, 0, 0)
    rows = (row, row, row, row, row, row, row, row, row, row, row, row)
  }

  var isEmpty: Bool { count == 0 }

  // Invariant: `rows` is twelve rows of eight `Int`s, laid out contiguously
  // with no padding, so it is `capacity` words; `count` is below `capacity`
  // here, so the word written is inside `rows`.
  mutating func push(_ slot: Int) {
    precondition(count < Self.capacity)
    let position = count
    withUnsafeMutableBytes(of: &rows) { words in
      unsafe words.storeBytes(
        of: slot, toByteOffset: position * MemoryLayout<Int>.stride, as: Int.self)
    }
    count += 1
  }

  // Invariant: `rows` is `capacity` contiguous words as in `push`; `count`
  // was above zero and at most `capacity`, so the word read is inside `rows`
  // and was written by the `push` that counted it.
  mutating func pop() -> Int? {
    guard count != 0 else { return nil }
    count -= 1
    let position = count
    return withUnsafeBytes(of: &rows) { words in
      unsafe words.load(fromByteOffset: position * MemoryLayout<Int>.stride, as: Int.self)
    }
  }
}
