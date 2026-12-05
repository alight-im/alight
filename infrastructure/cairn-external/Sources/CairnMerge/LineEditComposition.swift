import Foundation

/// The second pass of the three-way merge: when diff3 reports a conflict,
/// apply both sides' edits to the base directly, provided no two of them
/// change the same base line.
///
/// diff3 treats two edits that merely touch (one side changes line 5, the
/// other line 6) and two insertions at one place as conflicts, and its
/// answer depends on how one diff happened to align repeated lines (blank
/// lines and closing braces in particular). Composition is exact about
/// what overlaps:
///
/// - Edits replacing disjoint base lines compose, adjacent or not.
/// - An insertion composes with a replacement that starts or ends where it
///   inserts (it goes before or after it), never with one that spans it.
/// - Two identical edits are one edit.
/// - Two insertions at the same place compose only when one is the other
///   plus more lines at its start or end (the longer wins), or when both
///   are made only of import statements (both sets of imports are kept).
/// - Two edits that rewrite the same lines one for one (each side keeps
///   the line count) merge word by word, line by line, when on every line
///   the two sides' word edits are apart: moving code into a package adds
///   `public` to the very line the other side changed a value on.
///
/// Anything else is a real conflict and stays one. Both a Myers and a
/// patience alignment are tried; either composing cleanly is enough,
/// since each describes the same side's change correctly.

/// One side's change to the base: base lines `start..<end` replaced by
/// `replacement`, a range of that side's lines.
struct LineEdit: Equatable, Sendable {
  var start: Int
  var end: Int
  var replacement: Range<Int>

  var isInsertion: Bool { start == end }
}

/// The edits a diff from the base describes, in base order.
func lineEdits(_ operations: [DiffOp]) -> [LineEdit] {
  var edits: [LineEdit] = []
  var basePosition = 0
  var sidePosition = 0
  var pending: LineEdit?
  for operation in operations {
    switch operation {
    case .equal(let baseRange, let sideRange):
      if let edit = pending {
        edits.append(edit)
        pending = nil
      }
      basePosition = baseRange.offset + baseRange.length
      sidePosition = sideRange.offset + sideRange.length
    case .delete(let baseRange):
      var edit =
        pending
        ?? LineEdit(
          start: baseRange.offset, end: baseRange.offset,
          replacement: sidePosition..<sidePosition)
      edit.end = baseRange.offset + baseRange.length
      basePosition = edit.end
      pending = edit
    case .insert(let sideRange):
      var edit =
        pending
        ?? LineEdit(
          start: basePosition, end: basePosition,
          replacement: sideRange.offset..<sideRange.offset)
      edit.replacement = edit.replacement.lowerBound..<(sideRange.offset + sideRange.length)
      sidePosition = sideRange.offset + sideRange.length
      pending = edit
    }
  }
  if let edit = pending {
    edits.append(edit)
  }
  return edits
}

/// The edits from `base` to `side` under the Myers alignment (diffy's,
/// with its compaction).
func myersEdits(base: [Int], side: [Int]) -> [LineEdit] {
  lineEdits(diffSlice(old: base, new: side))
}

/// The edits from `base` to `side` under the patience alignment: lines that
/// occur exactly once on both sides anchor the alignment, so a repeated
/// line (a blank, a brace) never pulls unrelated text together.
func patienceEdits(base: [Int], side: [Int]) -> [LineEdit] {
  editsBetweenMatches(
    patienceMatches(base: base, side: side), baseCount: base.count, sideCount: side.count)
}

/// Pairs of equal lines (`base` index, `side` index), increasing in both,
/// that the patience alignment keeps.
func patienceMatches(base: [Int], side: [Int]) -> [(base: Int, side: Int)] {
  var matches: [(base: Int, side: Int)] = []
  matchPatience(base: base, baseRange: 0..<base.count, side: side, sideRange: 0..<side.count, into: &matches)
  return matches
}

private func matchPatience(
  base: [Int], baseRange: Range<Int>, side: [Int], sideRange: Range<Int>,
  into matches: inout [(base: Int, side: Int)]
) {
  var baseLower = baseRange.lowerBound
  var sideLower = sideRange.lowerBound
  var baseUpper = baseRange.upperBound
  var sideUpper = sideRange.upperBound
  while baseLower < baseUpper, sideLower < sideUpper, base[baseLower] == side[sideLower] {
    matches.append((baseLower, sideLower))
    baseLower += 1
    sideLower += 1
  }
  var suffix: [(base: Int, side: Int)] = []
  while baseLower < baseUpper, sideLower < sideUpper, base[baseUpper - 1] == side[sideUpper - 1] {
    baseUpper -= 1
    sideUpper -= 1
    suffix.append((baseUpper, sideUpper))
  }
  defer { matches.append(contentsOf: suffix.reversed()) }
  if baseLower == baseUpper || sideLower == sideUpper { return }

  // Lines that occur once in each range, by line id.
  var baseCounts: [Int: (count: Int, index: Int)] = [:]
  for index in baseLower..<baseUpper {
    let previous = baseCounts[base[index]]
    baseCounts[base[index]] = ((previous?.count ?? 0) + 1, index)
  }
  var sideCounts: [Int: (count: Int, index: Int)] = [:]
  for index in sideLower..<sideUpper {
    let previous = sideCounts[side[index]]
    sideCounts[side[index]] = ((previous?.count ?? 0) + 1, index)
  }
  var unique: [(base: Int, side: Int)] = []
  for index in baseLower..<baseUpper {
    guard let inBase = baseCounts[base[index]], inBase.count == 1,
      let inSide = sideCounts[base[index]], inSide.count == 1
    else { continue }
    unique.append((index, inSide.index))
  }
  let anchors = longestIncreasingBySide(unique)
  if anchors.isEmpty {
    // Nothing anchors this stretch: Myers decides it.
    let baseSlice = Array(base[baseLower..<baseUpper])
    let sideSlice = Array(side[sideLower..<sideUpper])
    for operation in diffSlice(old: baseSlice, new: sideSlice) {
      if case .equal(let baseRun, let sideRun) = operation {
        for offset in 0..<baseRun.length {
          matches.append((baseLower + baseRun.offset + offset, sideLower + sideRun.offset + offset))
        }
      }
    }
    return
  }
  var previousBase = baseLower
  var previousSide = sideLower
  for anchor in anchors {
    matchPatience(
      base: base, baseRange: previousBase..<anchor.base, side: side,
      sideRange: previousSide..<anchor.side, into: &matches)
    matches.append(anchor)
    previousBase = anchor.base + 1
    previousSide = anchor.side + 1
  }
  matchPatience(
    base: base, baseRange: previousBase..<baseUpper, side: side,
    sideRange: previousSide..<sideUpper, into: &matches)
}

/// The longest run of `pairs` (sorted by base index) whose side indices
/// increase: patience sorting.
private func longestIncreasingBySide(_ pairs: [(base: Int, side: Int)]) -> [(base: Int, side: Int)] {
  guard !pairs.isEmpty else { return [] }
  var pileTops: [Int] = []  // index into `pairs` of each pile's top
  var predecessor = [Int](repeating: -1, count: pairs.count)
  for (index, pair) in pairs.enumerated() {
    var low = 0
    var high = pileTops.count
    while low < high {
      let middle = (low + high) / 2
      if pairs[pileTops[middle]].side < pair.side {
        low = middle + 1
      } else {
        high = middle
      }
    }
    if low > 0 {
      predecessor[index] = pileTops[low - 1]
    }
    if low == pileTops.count {
      pileTops.append(index)
    } else {
      pileTops[low] = index
    }
  }
  var result: [(base: Int, side: Int)] = []
  var cursor = pileTops.last ?? -1
  while cursor >= 0 {
    result.append(pairs[cursor])
    cursor = predecessor[cursor]
  }
  return result.reversed()
}

/// The edits between consecutive matched lines.
func editsBetweenMatches(
  _ matches: [(base: Int, side: Int)], baseCount: Int, sideCount: Int
) -> [LineEdit] {
  var edits: [LineEdit] = []
  var baseCursor = 0
  var sideCursor = 0
  for match in matches + [(base: baseCount, side: sideCount)] {
    if match.base > baseCursor || match.side > sideCursor {
      edits.append(LineEdit(start: baseCursor, end: match.base, replacement: sideCursor..<match.side))
    }
    baseCursor = match.base + 1
    sideCursor = match.side + 1
  }
  return edits
}

// MARK: - composing

/// The lines of one input, with their ids.
struct ClassifiedLines {
  var lines: [ArraySlice<UInt8>]
  var ids: [Int]

  init(_ data: Data, classifier: inout LineClassifier) {
    lines = splitLines(data)
    ids = lines.map { classifier.classify($0) }
  }

  /// Any units (words, here) with their ids.
  init(units: [ArraySlice<UInt8>], classifier: inout LineClassifier) {
    lines = units
    ids = units.map { classifier.classify($0) }
  }
}

/// `main` and `ours` merged by composing their edits of `base`, or nil
/// when they really overlap under every alignment tried.
func composeEdits(base: Data, main: Data, ours: Data) -> Data? {
  var classifier = LineClassifier()
  let baseLines = ClassifiedLines(base, classifier: &classifier)
  let mainLines = ClassifiedLines(main, classifier: &classifier)
  let ourLines = ClassifiedLines(ours, classifier: &classifier)
  let alignments: [([Int], [Int]) -> [LineEdit]] = [myersEdits, patienceEdits]
  for align in alignments {
    if let composed = compose(
      base: baseLines,
      first: (mainLines, align(baseLines.ids, mainLines.ids)),
      second: (ourLines, align(baseLines.ids, ourLines.ids)))
    {
      return composed
    }
  }
  return nil
}

/// Applies two sides' edits to `base`, or nil when two of them overlap.
func compose(
  base: ClassifiedLines,
  first: (side: ClassifiedLines, edits: [LineEdit]),
  second: (side: ClassifiedLines, edits: [LineEdit]),
  units: CompositionUnits = .lines
) -> Data? {
  var output = Data()
  var cursor = 0
  var firstIndex = 0
  var secondIndex = 0

  func append<Lines: Sequence<ArraySlice<UInt8>>>(_ lines: Lines) -> Bool {
    for line in lines {
      // A line without its newline can only end the file.
      if units == .lines, let last = output.last, last != 0x0A {
        return false
      }
      output.append(contentsOf: line)
    }
    return true
  }
  func emit(_ edit: LineEdit, from side: ClassifiedLines) -> Bool {
    guard cursor <= edit.start,
      append(base.lines[cursor..<edit.start]),
      append(side.lines[edit.replacement])
    else { return false }
    cursor = edit.end
    return true
  }

  while firstIndex < first.edits.count || secondIndex < second.edits.count {
    let firstEdit = firstIndex < first.edits.count ? first.edits[firstIndex] : nil
    let secondEdit = secondIndex < second.edits.count ? second.edits[secondIndex] : nil
    if let firstEdit, let secondEdit,
      units == .lines
        ? overlap(firstEdit, secondEdit) : wordsMeet(firstEdit, secondEdit, base: base.lines)
    {
      if firstEdit.start == secondEdit.start, firstEdit.end == secondEdit.end,
        first.side.ids[firstEdit.replacement] == second.side.ids[secondEdit.replacement]
      {
        guard emit(firstEdit, from: first.side) else { return nil }
      } else if units == .lines, !firstEdit.isInsertion,
        firstEdit.start == secondEdit.start, firstEdit.end == secondEdit.end,
        firstEdit.replacement.count == firstEdit.end - firstEdit.start,
        secondEdit.replacement.count == secondEdit.end - secondEdit.start,
        let lines = mergeWordByWord(
          base: base.lines[firstEdit.start..<firstEdit.end],
          first: first.side.lines[firstEdit.replacement],
          second: second.side.lines[secondEdit.replacement])
      {
        guard cursor <= firstEdit.start,
          append(base.lines[cursor..<firstEdit.start]),
          append(lines)
        else { return nil }
        cursor = firstEdit.end
      } else if units == .lines, firstEdit.isInsertion, secondEdit.isInsertion,
        let lines = combinedInsertion(
          first.side.lines[firstEdit.replacement], first.side.ids[firstEdit.replacement],
          second.side.lines[secondEdit.replacement], second.side.ids[secondEdit.replacement])
      {
        guard cursor <= firstEdit.start,
          append(base.lines[cursor..<firstEdit.start]),
          append(lines)
        else { return nil }
        cursor = firstEdit.start
      } else {
        return nil
      }
      firstIndex += 1
      secondIndex += 1
      continue
    }
    let takeFirst: Bool
    if let firstEdit, let secondEdit {
      // At one position an insertion goes before a replacement.
      takeFirst =
        (firstEdit.start, firstEdit.isInsertion ? 0 : 1)
        <= (secondEdit.start, secondEdit.isInsertion ? 0 : 1)
    } else {
      takeFirst = firstEdit != nil
    }
    if takeFirst, let firstEdit {
      guard emit(firstEdit, from: first.side) else { return nil }
      firstIndex += 1
    } else if let secondEdit {
      guard emit(secondEdit, from: second.side) else { return nil }
      secondIndex += 1
    }
  }
  guard append(base.lines[cursor...]) else { return nil }
  return output
}

/// What `compose` works on.
enum CompositionUnits: Equatable {
  /// Lines: edits may touch.
  case lines
  /// Words of one line: edits from the two sides must have unchanged text
  /// between them.
  case words
}

/// Whether two word edits overlap or have nothing but white space
/// between them.
func wordsMeet(_ first: LineEdit, _ second: LineEdit, base: [ArraySlice<UInt8>]) -> Bool {
  if overlap(first, second) || first.start == second.start { return true }
  let gap = first.end <= second.start ? first.end..<second.start : second.end..<first.start
  return base[gap].allSatisfy { word in
    word.allSatisfy { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
  }
}

/// Lines rewritten one for one on both sides, merged word by word, line by
/// line; nil when on some line the two sides' word edits meet.
func mergeWordByWord(
  base: ArraySlice<ArraySlice<UInt8>>, first: ArraySlice<ArraySlice<UInt8>>,
  second: ArraySlice<ArraySlice<UInt8>>
) -> [ArraySlice<UInt8>]? {
  var merged: [ArraySlice<UInt8>] = []
  for (baseLine, (firstLine, secondLine)) in zip(base, zip(first, second)) {
    if firstLine == secondLine || secondLine == baseLine {
      merged.append(firstLine)
      continue
    }
    if firstLine == baseLine {
      merged.append(secondLine)
      continue
    }
    var classifier = LineClassifier()
    let baseWords = ClassifiedLines(units: words(baseLine), classifier: &classifier)
    let firstWords = ClassifiedLines(units: words(firstLine), classifier: &classifier)
    let secondWords = ClassifiedLines(units: words(secondLine), classifier: &classifier)
    guard
      let line = compose(
        base: baseWords,
        first: (firstWords, myersEdits(base: baseWords.ids, side: firstWords.ids)),
        second: (secondWords, myersEdits(base: baseWords.ids, side: secondWords.ids)),
        units: .words)
    else { return nil }
    merged.append(ArraySlice(line))
  }
  return merged
}

/// A line's words: runs of letters, digits and `_`, runs of white space,
/// and each other character alone.
func words(_ line: ArraySlice<UInt8>) -> [ArraySlice<UInt8>] {
  func kind(_ byte: UInt8) -> Int {
    switch byte {
    case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
      UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), 0x80...0xFF:
      return 0
    case UInt8(ascii: " "), UInt8(ascii: "\t"):
      return 1
    default:
      return 2
    }
  }
  var result: [ArraySlice<UInt8>] = []
  var start = line.startIndex
  while start < line.endIndex {
    let startKind = kind(line[start])
    var end = line.index(after: start)
    if startKind != 2 {
      while end < line.endIndex, kind(line[end]) == startKind {
        end = line.index(after: end)
      }
    }
    result.append(line[start..<end])
    start = end
  }
  return result
}

/// Whether two edits change the same base lines, or insert where the
/// other one also changes things.
func overlap(_ first: LineEdit, _ second: LineEdit) -> Bool {
  switch (first.isInsertion, second.isInsertion) {
  case (true, true):
    return first.start == second.start
  case (true, false):
    return second.start < first.start && first.start < second.end
  case (false, true):
    return first.start < second.start && second.start < first.end
  case (false, false):
    return first.start < second.end && second.start < first.end
  }
}

/// Two insertions at one place as one, when that is certain: one contains
/// the other at its start or end, or both are only import statements.
func combinedInsertion(
  _ firstLines: ArraySlice<ArraySlice<UInt8>>, _ firstIds: ArraySlice<Int>,
  _ secondLines: ArraySlice<ArraySlice<UInt8>>, _ secondIds: ArraySlice<Int>
) -> [ArraySlice<UInt8>]? {
  let (shorter, longer) =
    firstIds.count <= secondIds.count ? (firstIds, secondIds) : (secondIds, firstIds)
  if longer.starts(with: shorter) || longer.reversed().starts(with: shorter.reversed()) {
    return Array(firstIds.count <= secondIds.count ? secondLines : firstLines)
  }
  guard firstLines.allSatisfy(isImportStatement), secondLines.allSatisfy(isImportStatement) else {
    return nil
  }
  var combined = Array(firstLines)
  for (line, id) in zip(secondLines, secondIds) where !firstIds.contains(id) {
    combined.append(line)
  }
  return combined
}

/// Whether a line only imports a module: Swift, Rust, C, Python and
/// JavaScript spellings. Order among imports never changes meaning.
func isImportStatement(_ line: ArraySlice<UInt8>) -> Bool {
  let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  let prefixes = [
    "import ", "@testable import ", "@_exported import ", "@preconcurrency import ",
    "public import ", "internal import ", "package import ", "use ", "pub use ",
    "#include ", "#import ", "from ",
  ]
  guard prefixes.contains(where: text.hasPrefix) else { return false }
  // One statement on the line, nothing that opens a block.
  return !text.contains("{") || text.hasPrefix("use ") || text.hasPrefix("pub use ")
}
