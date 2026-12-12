import Foundation

/// Three-way file merge result: the file at the revision's base, at main, and
/// in the revision.
public enum Merge: Equatable, Sendable {
  case clean(Data)
  /// The text with conflict markers, or nil for binary files.
  case conflict(Data?)
}

/// The names conflict markers give the three sides, as git's `-L` labels:
/// `<<<<<<< main`, `||||||| base`, `>>>>>>> ours`.
public struct MergeLabels: Sendable, Equatable {
  /// The first section: main's text.
  public var main: String
  /// The middle section: the common base.
  public var base: String
  /// The last section: the change being merged.
  public var ours: String

  public init(main: String, base: String = "base", ours: String) {
    self.main = main
    self.base = base
    self.ours = ours
  }

  /// What the server's lander writes: main, base, changeset.
  public static let changeset = MergeLabels(main: "main", base: "base", ours: "changeset")
}

/// Binary the way git decides it: a zero byte near the start.
public func isBinary(_ bytes: Data) -> Bool {
  bytes.prefix(8000).contains(0)
}

/// Three-way merge of `base`, `main` and `ours` (the changeset's content):
/// diff3 first, then, where diff3 conflicts, the two sides' edits composed
/// line by line (`composeEdits`).
public func threeWay(
  base: Data, main: Data, ours: Data, labels: MergeLabels = .changeset
) -> Merge {
  let merged = diff3Merge(base: base, main: main, ours: ours, labels: labels)
  guard case .conflict(.some) = merged else { return merged }
  // diff3 calls any two edits that touch, or two insertions at one
  // place, a conflict. Composing the two sides' edits, under two diff
  // alignments, settles the cases where they never change the same line.
  if let composed = composeEdits(base: base, main: main, ours: ours) {
    return .clean(composed)
  }
  return merged
}

/// diff3 alone, exactly as diffy merges: the first pass of `threeWay`.
func diff3Merge(
  base: Data, main: Data, ours: Data, labels: MergeLabels = .changeset
) -> Merge {
  if main == base || ours == main {
    return .clean(ours)
  }
  if ours == base {
    return .clean(main)
  }
  if isBinary(base) || isBinary(main) || isBinary(ours) {
    return .conflict(nil)
  }
  // diffy names the sides: ancestor, ours, theirs. Main goes first so the
  // markers read main, then the change.
  switch mergeBytes(ancestor: base, ours: main, theirs: ours, labels: labels) {
  case .merged(let merged):
    return .clean(merged)
  case .conflicted(let marked):
    return .conflict(marked)
  }
}

// MARK: - diffy port
//
// A port of the pieces of the `diffy` crate (0.4.2) needed for
// `MergeOptions::merge_bytes` with `ConflictStyle::Diff3`: line splitting,
// the Myers diff over classified lines with the `compact` cleanup, the
// diff3-style three-way merge, and the conflict-marker rendering.

/// The outcome of `mergeBytes`: `Ok` is a clean merge, `Err` is text with
/// conflict markers.
private enum MergeOutcome {
  case merged(Data)
  case conflicted(Data)
}

/// A range of records inside one of the input line-id arrays, mirroring
/// diffy's `Range` (which carries a reference; here the arrays are passed
/// alongside).
struct IndexRange {
  var offset: Int
  var length: Int

  var isEmpty: Bool { length == 0 }

  func prefix(_ n: Int) -> IndexRange {
    IndexRange(offset: offset, length: n)
  }

  func suffix(_ n: Int) -> IndexRange {
    IndexRange(offset: offset + length - n, length: n)
  }

  func droppingFront(_ n: Int) -> IndexRange {
    IndexRange(offset: offset + n, length: length - n)
  }

  func droppingBack(_ n: Int) -> IndexRange {
    IndexRange(offset: offset, length: length - n)
  }

  func split(at mid: Int) -> (IndexRange, IndexRange) {
    (prefix(mid), IndexRange(offset: offset + mid, length: length - mid))
  }
}

/// One step of a two-way diff, mirroring diffy's `DiffRange`.
enum DiffOp {
  case equal(IndexRange, IndexRange)  // old-side, new-side
  case delete(IndexRange)  // old-side
  case insert(IndexRange)  // new-side

  /// diffy's `DiffRange::inner()`: the old-side range for equal/delete, the
  /// new-side range for insert.
  var inner: IndexRange {
    switch self {
    case .equal(let old, _), .delete(let old):
      return old
    case .insert(let new):
      return new
    }
  }

  var isEmpty: Bool { inner.isEmpty }

  var length: Int { inner.length }

  private mutating func updateRanges(_ f: (inout IndexRange) -> Void) {
    switch self {
    case .equal(var old, var new):
      f(&old)
      f(&new)
      self = .equal(old, new)
    case .delete(var range):
      f(&range)
      self = .delete(range)
    case .insert(var range):
      f(&range)
      self = .insert(range)
    }
  }

  mutating func growUp(_ n: Int) {
    updateRanges { $0.offset -= n; $0.length += n }
  }

  mutating func growDown(_ n: Int) {
    updateRanges { $0.length += n }
  }

  mutating func shrinkFront(_ n: Int) {
    updateRanges { $0.offset += n; $0.length -= n }
  }

  mutating func shrinkBack(_ n: Int) {
    updateRanges { $0.length -= n }
  }

  mutating func shiftUp(_ n: Int) {
    updateRanges { $0.offset -= n }
  }

  mutating func shiftDown(_ n: Int) {
    updateRanges { $0.offset += n }
  }
}

private func commonPrefixLength(_ a: [Int], _ ar: IndexRange, _ b: [Int], _ br: IndexRange)
  -> Int
{
  let limit = min(ar.length, br.length)
  var i = 0
  while i < limit, a[ar.offset + i] == b[br.offset + i] {
    i += 1
  }
  return i
}

private func commonSuffixLength(_ a: [Int], _ ar: IndexRange, _ b: [Int], _ br: IndexRange)
  -> Int
{
  let limit = min(ar.length, br.length)
  var i = 0
  while i < limit, a[ar.offset + ar.length - 1 - i] == b[br.offset + br.length - 1 - i] {
    i += 1
  }
  return i
}

// MARK: Myers diff

/// `V` contains the endpoints of the furthest reaching D-paths, indexed by
/// diagonal `k` (which can be negative); `offset` maps `k` back to >= 0.
private struct VArray {
  private let offset: Int
  private var v: [Int]

  init(maxD: Int) {
    offset = maxD
    v = [Int](repeating: 0, count: 2 * maxD)
  }

  subscript(k: Int) -> Int {
    get { v[k + offset] }
    set { v[k + offset] = newValue }
  }
}

/// A `Snake` is a sequence of diagonal edges in the edit graph; possibly
/// length zero.
private struct Snake {
  var xStart: Int
  var yStart: Int
  var xEnd: Int
  var yEnd: Int
}

private func maxD(_ len1: Int, _ len2: Int) -> Int {
  (len1 + len2 + 1) / 2 + 1
}

/// Total inner k-line steps one diff may explore before it falls back to a
/// coarse delete/insert for the unexplained span. The Myers search costs
/// about D² steps for edit distance D, which is quadratic in the input for
/// dissimilar files: a moved or generated file of some thousand lines
/// aligned against unrelated content otherwise wedges a sync for minutes.
/// The fallback diff is still a valid transformation — coarser, so a merge
/// may report a conflict a minimal diff would have resolved — but the cost
/// stays bounded no matter the input.
private let diffWorkBudget = 2_000_000

/// Finds the middle snake of an optimal D-path by running the basic
/// algorithm in both directions until the paths overlap. Returns nil when
/// the diff's work budget is spent.
private func findMiddleSnake(
  old: [Int], oldRange: IndexRange,
  new: [Int], newRange: IndexRange,
  vf: inout VArray, vb: inout VArray, budget: inout Int
) -> (Int, Snake)? {
  let n = oldRange.length
  let m = newRange.length

  // By Lemma 1 in the paper, the optimal edit script length is odd or even
  // as `delta` is odd or even.
  let delta = n - m
  let odd = (delta & 1) == 1

  // The initial points at (0, -1) and (N, M+1).
  vf[1] = 0
  vb[1] = 0

  // We only need to explore ceil(D/2) + 1.
  let dMax = maxD(n, m)

  for d in 0..<dMax {
    // Both sweeps together step through about `2 * (d + 1)` k-lines.
    budget -= 2 * (d + 1)
    if budget <= 0 || Task.isCancelled { return nil }
    // Forward path
    var k = d
    while k >= -d {
      var x: Int
      if k == -d || (k != d && vf[k - 1] < vf[k + 1]) {
        x = vf[k + 1]
      } else {
        x = vf[k - 1] + 1
      }
      var y = x - k

      // The coordinate of the start of a snake.
      let (x0, y0) = (x, y)
      // While these sequences are identical, keep moving through the graph
      // with no cost.
      if x <= n, y >= 0, y <= m {
        let advance = commonPrefixLength(
          old, IndexRange(offset: oldRange.offset + x, length: n - x),
          new, IndexRange(offset: newRange.offset + y, length: m - y))
        x += advance
        y += advance
      }

      // This is the new best x value.
      vf[k] = x
      // Only check for connections from the forward search when N - M is odd
      // and when there is a reciprocal k line coming from the other direction.
      if odd, abs(k - delta) <= d - 1, vf[k] + vb[delta - k] >= n {
        // Edit distance to this snake is `2 * d - 1`.
        return (2 * d - 1, Snake(xStart: x0, yStart: y0, xEnd: x, yEnd: y))
      }
      k -= 2
    }

    // Backward path
    k = d
    while k >= -d {
      var x: Int
      if k == -d || (k != d && vb[k - 1] < vb[k + 1]) {
        x = vb[k + 1]
      } else {
        x = vb[k - 1] + 1
      }
      var y = x - k

      // The coordinate of the start of a snake.
      let (x0, y0) = (x, y)
      if x < n, y >= 0, y < m {
        let advance = commonSuffixLength(
          old, IndexRange(offset: oldRange.offset, length: n - x),
          new, IndexRange(offset: newRange.offset, length: m - y))
        x += advance
        y += advance
      }

      // This is the new best x value.
      vb[k] = x

      if !odd, abs(k - delta) <= d, vb[k] + vf[delta - k] >= n {
        // Edit distance to this snake is `2 * d`.
        return (
          2 * d,
          Snake(xStart: n - x, yStart: m - y, xEnd: n - x0, yEnd: m - y0)
        )
      }
      k -= 2
    }
  }

  return nil
}

private func conquer(
  old: [Int], oldRange: IndexRange,
  new: [Int], newRange: IndexRange,
  vf: inout VArray, vb: inout VArray,
  budget: inout Int,
  solution: inout [DiffOp]
) {
  var oldSpan = oldRange
  var newSpan = newRange

  // Check for common prefix.
  let commonPrefix = commonPrefixLength(old, oldSpan, new, newSpan)
  if commonPrefix > 0 {
    solution.append(.equal(oldSpan.prefix(commonPrefix), newSpan.prefix(commonPrefix)))
  }
  oldSpan = oldSpan.droppingFront(commonPrefix)
  newSpan = newSpan.droppingFront(commonPrefix)

  // Check for common suffix.
  let commonSuffix = commonSuffixLength(old, oldSpan, new, newSpan)
  let commonSuffixOp = DiffOp.equal(oldSpan.suffix(commonSuffix), newSpan.suffix(commonSuffix))
  oldSpan = oldSpan.droppingBack(commonSuffix)
  newSpan = newSpan.droppingBack(commonSuffix)

  if oldSpan.isEmpty && newSpan.isEmpty {
    // Do nothing.
  } else if oldSpan.isEmpty {
    // Inserts.
    solution.append(.insert(newSpan))
  } else if newSpan.isEmpty {
    // Deletes.
    solution.append(.delete(oldSpan))
  } else {
    // Divide & conquer.
    if let (_, snake) = findMiddleSnake(
      old: old, oldRange: oldSpan, new: new, newRange: newSpan, vf: &vf, vb: &vb,
      budget: &budget)
    {
      let (oldA, oldB) = oldSpan.split(at: snake.xStart)
      let (newA, newB) = newSpan.split(at: snake.yStart)

      conquer(old: old, oldRange: oldA, new: new, newRange: newA,
              vf: &vf, vb: &vb, budget: &budget, solution: &solution)
      conquer(old: old, oldRange: oldB, new: new, newRange: newB,
              vf: &vf, vb: &vb, budget: &budget, solution: &solution)
    } else {
      // Budget spent: the unexplained span becomes one coarse edit. The
      // diff stays a valid transformation of the old lines into the new,
      // only less than minimal.
      solution.append(.delete(oldSpan))
      solution.append(.insert(newSpan))
    }
  }

  if commonSuffix > 0 {
    solution.append(commonSuffixOp)
  }
}

private func myersDiff(old: [Int], new: [Int]) -> [DiffOp] {
  var solution: [DiffOp] = []
  let d = maxD(old.count, new.count)
  var vf = VArray(maxD: d)
  var vb = VArray(maxD: d)
  var budget = diffWorkBudget
  conquer(
    old: old, oldRange: IndexRange(offset: 0, length: old.count),
    new: new, newRange: IndexRange(offset: 0, length: new.count),
    vf: &vf, vb: &vb, budget: &budget, solution: &solution)
  return solution
}

/// One operation of a line-oriented two-way diff, exposed for callers that
/// render patches rather than merge content. Indexes are in the input whose
/// operation they name; context indexes the old input.
public enum LineDiffOperation: Equatable, Sendable {
  case context(Int)
  case delete(Int)
  case insert(Int)
}

/// A bounded Myers diff over whole lines. The divide-and-conquer search is
/// linear in memory, and a pathologically unrelated span degrades to one
/// valid coarse delete/insert instead of quadratic time and memory. Line
/// identity is exact bytes of the caller's strings; no normalization is done.
public func lineDiffOperations(from oldLines: [String], to newLines: [String]) -> [LineDiffOperation] {
  var classifier: [String: Int] = [:]
  func ids(_ lines: [String]) -> [Int] {
    lines.map { line in
      if let id = classifier[line] { return id }
      let id = classifier.count
      classifier[line] = id
      return id
    }
  }
  let oldIDs = ids(oldLines)
  let newIDs = ids(newLines)
  var operations: [LineDiffOperation] = []
  for operation in diffSlice(old: oldIDs, new: newIDs) {
    switch operation {
    case .equal(let old, _):
      for offset in 0..<old.length {
        operations.append(.context(old.offset + offset))
      }
    case .delete(let old):
      for offset in 0..<old.length {
        operations.append(.delete(old.offset + offset))
      }
    case .insert(let new):
      for offset in 0..<new.length {
        operations.append(.insert(new.offset + offset))
      }
    }
  }
  return operations
}

// MARK: diff compaction

/// diffy's `DiffOptions::diff_slice`: Myers diff plus the `compact` cleanup
/// (default `compact = true`), which shifts edit blocks up then down to
/// merge them into prettier diffs.
func diffSlice(old: [Int], new: [Int]) -> [DiffOp] {
  var solution = myersDiff(old: old, new: new)
  compact(&solution, old: old, new: new)
  return solution
}

/// Walks through all edits and shifts them up and then down, trying to see
/// if they run into similar edits which can be merged.
private func compact(_ diffs: inout [DiffOp], old: [Int], new: [Int]) {
  // First attempt to compact all Deletions.
  var pointer = 0
  while pointer < diffs.count {
    if case .delete = diffs[pointer] {
      pointer = shiftDiffUp(&diffs, pointer, old: old, new: new)
      pointer = shiftDiffDown(&diffs, pointer, old: old, new: new)
    }
    pointer += 1
  }

  // Then attempt to compact all Insertions.
  pointer = 0
  while pointer < diffs.count {
    if case .insert = diffs[pointer] {
      pointer = shiftDiffUp(&diffs, pointer, old: old, new: new)
      pointer = shiftDiffDown(&diffs, pointer, old: old, new: new)
    }
    pointer += 1
  }
}

/// Attempts to shift the Insertion or Deletion at location `pointer` as far
/// upwards as possible.
private func shiftDiffUp(_ diffs: inout [DiffOp], _ start: Int, old: [Int], new: [Int]) -> Int {
  var pointer = start
  while pointer > 0 {
    switch (diffs[pointer], diffs[pointer - 1]) {
    // Shift Inserts Upwards.
    case (.insert(let this), .equal(let prevOld, _)):
      // Check common suffix for the amount we can shift.
      let suffixLen = commonSuffixLength(new, this, old, prevOld)
      if suffixLen != 0 {
        if pointer + 1 < diffs.count, case .equal = diffs[pointer + 1] {
          diffs[pointer + 1].growUp(suffixLen)
        } else {
          diffs.insert(
            .equal(prevOld.suffix(suffixLen), this.suffix(suffixLen)),
            at: pointer + 1)
        }
        diffs[pointer].shiftUp(suffixLen)
        diffs[pointer - 1].shrinkBack(suffixLen)
        if diffs[pointer - 1].isEmpty {
          diffs.remove(at: pointer - 1)
          pointer -= 1
        }
      } else if diffs[pointer - 1].isEmpty {
        diffs.remove(at: pointer - 1)
        pointer -= 1
      } else {
        // We can't shift upwards anymore.
        return pointer
      }

    // Shift Deletions Upwards.
    case (.delete(let this), .equal(_, let prevNew)):
      // Check common suffix for the amount we can shift.
      let suffixLen = commonSuffixLength(old, this, new, prevNew)
      if suffixLen != 0 {
        if pointer + 1 < diffs.count, case .equal = diffs[pointer + 1] {
          diffs[pointer + 1].growUp(suffixLen)
        } else {
          diffs.insert(
            .equal(this.suffix(suffixLen), prevNew.suffix(suffixLen)),
            at: pointer + 1)
        }
        diffs[pointer].shiftUp(suffixLen)
        diffs[pointer - 1].shrinkBack(suffixLen)
        if diffs[pointer - 1].isEmpty {
          diffs.remove(at: pointer - 1)
          pointer -= 1
        }
      } else if diffs[pointer - 1].isEmpty {
        diffs.remove(at: pointer - 1)
        pointer -= 1
      } else {
        // We can't shift upwards anymore.
        return pointer
      }

    // Swap the Delete and Insert.
    case (.insert, .delete), (.delete, .insert):
      diffs.swapAt(pointer - 1, pointer)
      pointer -= 1

    // Merge the two ranges.
    case (.insert(let this), .insert), (.delete(let this), .delete):
      diffs[pointer - 1].growDown(this.length)
      diffs.remove(at: pointer)
      pointer -= 1

    default:
      preconditionFailure("range to shift must be either Insert or Delete")
    }
  }
  return pointer
}

/// Attempts to shift the Insertion or Deletion at location `pointer` as far
/// downwards as possible.
private func shiftDiffDown(_ diffs: inout [DiffOp], _ start: Int, old: [Int], new: [Int]) -> Int {
  var pointer = start
  while pointer + 1 < diffs.count {
    switch (diffs[pointer], diffs[pointer + 1]) {
    // Shift Insert Downward.
    case (.insert(let this), .equal(let nextOld, _)):
      // Check common prefix for the amount we can shift.
      let prefixLen = commonPrefixLength(new, this, old, nextOld)
      if prefixLen != 0 {
        if pointer > 0, case .equal = diffs[pointer - 1] {
          diffs[pointer - 1].growDown(prefixLen)
        } else {
          diffs.insert(
            .equal(nextOld.prefix(prefixLen), this.prefix(prefixLen)),
            at: pointer)
          pointer += 1
        }
        diffs[pointer].shiftDown(prefixLen)
        diffs[pointer + 1].shrinkFront(prefixLen)
        if diffs[pointer + 1].isEmpty {
          diffs.remove(at: pointer + 1)
        }
      } else if diffs[pointer + 1].isEmpty {
        diffs.remove(at: pointer + 1)
      } else {
        // We can't shift downwards anymore.
        return pointer
      }

    // Shift Deletion Downward.
    case (.delete(let this), .equal(_, let nextNew)):
      // Check common prefix for the amount we can shift.
      let prefixLen = commonPrefixLength(old, this, new, nextNew)
      if prefixLen != 0 {
        if pointer > 0, case .equal = diffs[pointer - 1] {
          diffs[pointer - 1].growDown(prefixLen)
        } else {
          diffs.insert(
            .equal(this.prefix(prefixLen), nextNew.prefix(prefixLen)),
            at: pointer)
          pointer += 1
        }
        diffs[pointer].shiftDown(prefixLen)
        diffs[pointer + 1].shrinkFront(prefixLen)
        if diffs[pointer + 1].isEmpty {
          diffs.remove(at: pointer + 1)
        }
      } else if diffs[pointer + 1].isEmpty {
        diffs.remove(at: pointer + 1)
      } else {
        // We can't shift downwards anymore.
        return pointer
      }

    // Swap the Delete and Insert.
    case (.insert, .delete), (.delete, .insert):
      diffs.swapAt(pointer, pointer + 1)
      pointer += 1

    // Merge the two ranges.
    case (.insert, .insert(let next)), (.delete, .delete(let next)):
      diffs[pointer].growDown(next.length)
      diffs.remove(at: pointer + 1)

    default:
      preconditionFailure("range to shift must be either Insert or Delete")
    }
  }
  return pointer
}

// MARK: three-way merge (diff3)

/// Splits the input into lines, keeping the `\n` terminator on each line
/// (the final line may be unterminated), mirroring diffy's `LineIter`.
func splitLines(_ data: Data) -> [ArraySlice<UInt8>] {
  let bytes = [UInt8](data)
  var lines: [ArraySlice<UInt8>] = []
  var start = 0
  for i in bytes.indices where bytes[i] == 0x0A {
    lines.append(bytes[start...i])
    start = i + 1
  }
  if start < bytes.count {
    lines.append(bytes[start..<bytes.count])
  }
  return lines
}

/// Classifies lines, converting lines into unique ids for quicker
/// comparison.
struct LineClassifier {
  private var nextID = 0
  private var uniqueIDs: [ArraySlice<UInt8>: Int] = [:]

  mutating func classify(_ line: ArraySlice<UInt8>) -> Int {
    if let id = uniqueIDs[line] {
      return id
    }
    let id = nextID
    nextID += 1
    uniqueIDs[line] = id
    return id
  }
}

/// A range of records in one of the three merge buffers (0 = ancestor,
/// 1 = ours, 2 = theirs), mirroring diffy's `Range` over a shared set of
/// inputs.
private struct TaggedRange {
  var buffer: Int
  var offset: Int
  var length: Int

  var isEmpty: Bool { length == 0 }

  init(buffer: Int, offset: Int, length: Int) {
    self.buffer = buffer
    self.offset = offset
    self.length = length
  }

  init(_ buffer: Int, _ range: IndexRange) {
    self.init(buffer: buffer, offset: range.offset, length: range.length)
  }

  static func empty(_ buffer: Int) -> TaggedRange {
    TaggedRange(buffer: buffer, offset: 0, length: 0)
  }

  func prefix(_ n: Int) -> TaggedRange {
    TaggedRange(buffer: buffer, offset: offset, length: n)
  }
}

/// Intermediate merge representation, mirroring diffy's `Diff3Range`.
private enum Diff3Region {
  case equal(TaggedRange, TaggedRange, TaggedRange)
  case ancestor(TaggedRange)
  case ancestorOurs(TaggedRange, TaggedRange)
  case ancestorTheirs(TaggedRange, TaggedRange)
  case ours(TaggedRange)
  case theirs(TaggedRange)
}

/// Final merge representation, mirroring diffy's `MergeRange`.
private enum MergeRegion {
  case equal(TaggedRange, TaggedRange, TaggedRange)
  case conflict(TaggedRange, TaggedRange, TaggedRange)
  case ours(TaggedRange)
  case theirs(TaggedRange)
  case both(TaggedRange, TaggedRange)
}

private func mergeSolutions(ourSolution: [DiffOp], theirSolution: [DiffOp])
  -> [Diff3Region]
{
  var ourIter = ourSolution.makeIterator()
  var theirIter = theirSolution.makeIterator()
  var ours = ourIter.next()
  var theirs = theirIter.next()

  var solution: [Diff3Region] = []

  while ours != nil || theirs != nil {
    let region: Diff3Region
    switch (ours, theirs) {
    // Inserts can't easily be checked to see if they match each other.
    case (.insert(let range)?, _):
      ours = nil
      region = .ours(TaggedRange(1, range))
    case (_, .insert(let range)?):
      theirs = nil
      region = .theirs(TaggedRange(2, range))

    case (.equal(let ancestor1, let ourRange)?, .equal(let ancestor2, let theirRange)?):
      precondition(ancestor1.offset == ancestor2.offset)
      let len = min(ancestor1.length, ancestor2.length)
      ours?.shrinkFront(len)
      theirs?.shrinkFront(len)
      region = .equal(
        TaggedRange(0, ancestor1.prefix(len)),
        TaggedRange(1, ourRange.prefix(len)),
        TaggedRange(2, theirRange.prefix(len)))

    case (.equal(let ancestor1, let ourRange)?, .delete(let ancestor2)?):
      precondition(ancestor1.offset == ancestor2.offset)
      let len = min(ancestor1.length, ancestor2.length)
      ours?.shrinkFront(len)
      theirs?.shrinkFront(len)
      region = .ancestorOurs(
        TaggedRange(0, ancestor1.prefix(len)),
        TaggedRange(1, ourRange.prefix(len)))

    case (.delete(let ancestor1)?, .equal(let ancestor2, let theirRange)?):
      precondition(ancestor1.offset == ancestor2.offset)
      let len = min(ancestor1.length, ancestor2.length)
      ours?.shrinkFront(len)
      theirs?.shrinkFront(len)
      region = .ancestorTheirs(
        TaggedRange(0, ancestor2.prefix(len)),
        TaggedRange(2, theirRange.prefix(len)))

    case (.delete(let ancestor1)?, .delete(let ancestor2)?):
      precondition(ancestor1.offset == ancestor2.offset)
      let len = min(ancestor1.length, ancestor2.length)
      ours?.shrinkFront(len)
      theirs?.shrinkFront(len)
      region = .ancestor(TaggedRange(0, ancestor1.prefix(len)))

    // Unreachable cases: Equal/Delete should match up.
    default:
      preconditionFailure("Equal/Delete should match up")
    }

    solution.append(region)

    if ours.map(\.isEmpty) ?? true {
      ours = ourIter.next()
    }
    if theirs.map(\.isEmpty) ?? true {
      theirs = theirIter.next()
    }
  }

  return solution
}

private func diff3RegionsToMergeRegions(_ solution: [Diff3Region]) -> [MergeRegion] {
  var ancestor: TaggedRange?
  var ours: TaggedRange?
  var theirs: TaggedRange?

  var merge: [MergeRegion] = []

  for diff3 in solution {
    switch diff3 {
    case .equal(let ancestorRange, let ourRange, let theirRange):
      if let region = createMergeRegion(ancestor, ours, theirs) {
        merge.append(region)
      }
      ancestor = nil
      ours = nil
      theirs = nil
      merge.append(.equal(ancestorRange, ourRange, theirRange))
    case .ancestor(let range):
      setOrMerge(&ancestor, range)
      setOrMerge(&ours, .empty(1))
      setOrMerge(&theirs, .empty(2))
    case .ancestorOurs(let ancestorRange, let ourRange):
      setOrMerge(&ancestor, ancestorRange)
      setOrMerge(&ours, ourRange)
    case .ancestorTheirs(let ancestorRange, let theirRange):
      setOrMerge(&ancestor, ancestorRange)
      setOrMerge(&theirs, theirRange)
    case .ours(let range):
      setOrMerge(&ours, range)
    case .theirs(let range):
      setOrMerge(&theirs, range)
    }
  }

  if let region = createMergeRegion(ancestor, ours, theirs) {
    merge.append(region)
  }

  return merge
}

private func setOrMerge(_ acc: inout TaggedRange?, _ range: TaggedRange) {
  if var existing = acc {
    if existing.isEmpty {
      acc = range
    } else if !range.isEmpty {
      precondition(
        existing.buffer == range.buffer
          && existing.offset + existing.length == range.offset)
      existing.length += range.length
      acc = existing
    }
  } else {
    acc = range
  }
}

private func createMergeRegion(
  _ ancestor: TaggedRange?, _ ours: TaggedRange?, _ theirs: TaggedRange?
) -> MergeRegion? {
  switch (ancestor, ours, theirs) {
  case (let ancestor?, let ours?, let theirs?):
    return .conflict(ancestor, ours, theirs)
  case (nil, let ours?, let theirs?):
    return .conflict(.empty(0), ours, theirs)
  case (nil, let ours?, nil):
    return .ours(ours)
  case (nil, nil, let theirs?):
    return .theirs(theirs)
  case (let ancestor?, nil, let theirs?):
    return .conflict(ancestor, .empty(1), theirs)
  case (let ancestor?, let ours?, nil):
    return .conflict(ancestor, ours, .empty(2))
  case (.some, nil, nil), (nil, nil, nil):
    return nil
  }
}

/// Whether the lines covered by two ranges are equal, comparing the
/// classified line ids.
private func linesEqual(_ ids: [[Int]], _ a: TaggedRange, _ b: TaggedRange) -> Bool {
  guard a.length == b.length else { return false }
  for i in 0..<a.length where ids[a.buffer][a.offset + i] != ids[b.buffer][b.offset + i] {
    return false
  }
  return true
}

private func cleanupConflicts(_ merge: inout [MergeRegion], ids: [[Int]]) {
  for pointer in merge.indices {
    guard case .conflict(let ancestor, let ours, let theirs) = merge[pointer] else {
      continue
    }
    // If the ranges in the conflict end up being the same on both sides then
    // we can eliminate the conflict.
    if linesEqual(ids, ours, theirs) {
      merge[pointer] = .both(ours, theirs)
    // If either ours or theirs exactly matches ancestor then we can also
    // eliminate the conflict.
    } else if linesEqual(ids, ancestor, ours) {
      merge[pointer] = .theirs(theirs)
    } else if linesEqual(ids, ancestor, theirs) {
      merge[pointer] = .ours(ours)
    }
  }
}

private let conflictMarkerLength = 7

private func addConflictMarker(_ output: inout Data, marker: UInt8, label: [UInt8]?) {
  for _ in 0..<conflictMarkerLength {
    output.append(marker)
  }
  if let label {
    output.append(0x20)  // ' '
    output.append(contentsOf: label)
  }
  output.append(0x0A)  // '\n'
}

private func appendLines(
  _ output: inout Data, _ lines: [ArraySlice<UInt8>], _ range: TaggedRange
) {
  for line in lines[range.offset..<(range.offset + range.length)] {
    output.append(contentsOf: line)
  }
}

private func renderMerge(
  _ merge: [MergeRegion], lines: [[ArraySlice<UInt8>]], labels: MergeLabels
)
  -> MergeOutcome
{
  var conflicts = 0
  var output = Data()

  for region in merge {
    switch region {
    case .equal(let range, _, _):
      appendLines(&output, lines[0], range)
    case .conflict(let ancestorRange, let oursRange, let theirsRange):
      // A section whose last line has no newline gets one before the next
      // marker, as git's markers always start a line.
      func endLine() {
        if let last = output.last, last != 0x0A { output.append(0x0A) }
      }
      endLine()
      addConflictMarker(&output, marker: 0x3C, label: Array(labels.main.utf8))  // '<'
      appendLines(&output, lines[1], oursRange)
      endLine()
      // ConflictStyle::Diff3 also renders the original lines.
      addConflictMarker(&output, marker: 0x7C, label: Array(labels.base.utf8))  // '|'
      appendLines(&output, lines[0], ancestorRange)
      endLine()
      addConflictMarker(&output, marker: 0x3D, label: nil)  // '='
      appendLines(&output, lines[2], theirsRange)
      endLine()
      addConflictMarker(&output, marker: 0x3E, label: Array(labels.ours.utf8))  // '>'
      conflicts += 1
    case .ours(let range):
      appendLines(&output, lines[1], range)
    case .theirs(let range):
      appendLines(&output, lines[2], range)
    case .both(let range, _):
      appendLines(&output, lines[1], range)
    }
  }

  return conflicts == 0 ? .merged(output) : .conflicted(output)
}

/// diffy's `MergeOptions::merge_bytes` with `ConflictStyle::Diff3`.
private func mergeBytes(
  ancestor: Data, ours: Data, theirs: Data, labels: MergeLabels
) -> MergeOutcome {
  var classifier = LineClassifier()
  let ancestorLines = splitLines(ancestor)
  let ourLines = splitLines(ours)
  let theirLines = splitLines(theirs)
  let ancestorIDs = ancestorLines.map { classifier.classify($0) }
  let ourIDs = ourLines.map { classifier.classify($0) }
  let theirIDs = theirLines.map { classifier.classify($0) }

  let ourSolution = diffSlice(old: ancestorIDs, new: ourIDs)
  let theirSolution = diffSlice(old: ancestorIDs, new: theirIDs)

  let diff3 = mergeSolutions(ourSolution: ourSolution, theirSolution: theirSolution)
  var merge = diff3RegionsToMergeRegions(diff3)
  cleanupConflicts(&merge, ids: [ancestorIDs, ourIDs, theirIDs])

  return renderMerge(merge, lines: [ancestorLines, ourLines, theirLines], labels: labels)
}


// MARK: - review diffs

/// A unified-style full-file diff for review prompts. Every context line is
/// kept: the caller bounds size, and keeping the whole file makes line
/// numbers unambiguous for the reviewer.
public func fullFileDiff(before: String, after: String) -> String {
  func lines(_ text: String) -> [String] {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if lines.last == "", text.hasSuffix("\n") {
      lines.removeLast()
    }
    return lines
  }
  let oldLines = lines(before)
  let newLines = lines(after)
  var ids: [String: Int] = [:]
  func classified(_ lines: [String]) -> [Int] {
    lines.map { line in
      if let id = ids[line] { return id }
      let id = ids.count
      ids[line] = id
      return id
    }
  }
  let oldIds = classified(oldLines)
  let newIds = classified(newLines)
  var output = "@@ full-file diff @@\n"
  for operation in diffSlice(old: oldIds, new: newIds) {
    switch operation {
    case .equal(let oldRange, _):
      for index in oldRange.offset ..< oldRange.offset + oldRange.length {
        output += " \(oldLines[index])\n"
      }
    case .delete(let range):
      for index in range.offset ..< range.offset + range.length {
        output += "-\(oldLines[index])\n"
      }
    case .insert(let range):
      for index in range.offset ..< range.offset + range.length {
        output += "+\(newLines[index])\n"
      }
    }
  }
  return output
}
