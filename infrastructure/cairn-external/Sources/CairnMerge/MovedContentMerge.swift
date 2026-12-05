import Foundation

/// Carrying one side's edits of a file to where the other side moved its
/// content: across folders and packages, renamed, slightly edited on the
/// way, and split between several files.
///
/// The question it answers: main deleted `path` (or the workspace did), the
/// other side edited it, and some files main (or the workspace) added or
/// changed in the same change may hold the content now. Which ones do, and
/// does each edit merge cleanly into the file that took its lines?
///
/// 1. **Where the lines went.** Each candidate is aligned with the base
///    file by normalized lines (whitespace collapsed, access modifiers such
///    as `public` dropped, since moving code into a package typically adds
///    them). Only distinctive lines that at most two candidates hold count
///    as evidence (`import SwiftUI` is in every view file). A candidate
///    holding enough evidence is a destination; together the destinations
///    must hold at least half of it.
/// 2. **Where each edit goes.** An edit belongs to the destination that
///    holds the distinctive base lines it replaces, or, for an insertion,
///    the ones just around it. An edit whose lines went nowhere, or to two
///    places, is not placed.
/// 3. **The merge.** Each destination gets a three-way merge: the base file,
///    the destination as it is now, and the base with only that
///    destination's edits applied.
///
/// The result is `carried` only when every edit was placed and every merge
/// is clean; otherwise `unresolved` names the likely destinations so the
/// conflict can point at them.
public enum MovedContentMerge: Equatable, Sendable {
  /// Every edit was carried: the new content of each destination.
  case carried([MovedContent])
  /// The content moved, most likely to these paths, but the edits could
  /// not all be carried with confidence.
  case unresolved(destinations: [String])
  /// Nothing suggests the content moved.
  case notMoved
}

/// One destination's merged content.
public struct MovedContent: Equatable, Sendable {
  public var path: String
  public var content: Data

  public init(path: String, content: Data) {
    self.path = path
    self.content = content
  }
}

/// A file that might hold moved content.
public struct MoveCandidate: Sendable {
  public var path: String
  public var content: Data

  public init(path: String, content: Data) {
    self.path = path
    self.content = content
  }
}

/// Smallest share of the base's distinctive lines one destination holds.
private let destinationShare = 0.2
/// Smallest share all destinations together hold.
private let movedShare = 0.5
/// Fewest evidence lines one destination must hold.
private let destinationLines = 2
/// A line more candidates than this hold says nothing about where content
/// went.
private let evidenceHolders = 2

/// Carries the edits from `base` to `edited` into whichever `candidates`
/// took the base's content. See `MovedContentMerge`.
public func carryMovedEdits(base: Data, edited: Data, candidates: [MoveCandidate])
  -> MovedContentMerge
{
  if isBinary(base) || isBinary(edited) { return .notMoved }
  var exactClassifier = LineClassifier()
  let baseLines = ClassifiedLines(base, classifier: &exactClassifier)
  let editedLines = ClassifiedLines(edited, classifier: &exactClassifier)

  var keyClassifier = LineClassifier()
  let baseKeys = baseLines.lines.map { normalizedKey($0, classifier: &keyClassifier) }
  let distinctive = Set(baseLines.lines.indices.filter { isDistinctive(baseLines.lines[$0]) })
  guard !distinctive.isEmpty else { return .notMoved }

  // 1. Where the lines went.
  struct Destination {
    var path: String
    var content: Data
    var holds: Set<Int>  // base line indices aligned into it
  }
  var aligned: [Destination] = []
  var holders: [Int: Int] = [:]
  for candidate in candidates where !isBinary(candidate.content) {
    let candidateKeys = splitLines(candidate.content).map {
      normalizedKey($0, classifier: &keyClassifier)
    }
    let holds = Set(patienceMatches(base: baseKeys, side: candidateKeys).map(\.base))
      .intersection(distinctive)
    guard !holds.isEmpty else { continue }
    for line in holds { holders[line, default: 0] += 1 }
    aligned.append(Destination(path: candidate.path, content: candidate.content, holds: holds))
  }
  let evidence = distinctive.filter { (1...evidenceHolders).contains(holders[$0, default: 0]) }
  guard !evidence.isEmpty else { return .notMoved }
  var destinations: [Destination] = []
  for var candidate in aligned {
    candidate.holds.formIntersection(evidence)
    let held = candidate.holds.count
    if held >= destinationLines, Double(held) >= destinationShare * Double(evidence.count) {
      destinations.append(candidate)
    }
  }
  let covered = destinations.reduce(into: Set<Int>()) { $0.formUnion($1.holds) }
  guard !destinations.isEmpty,
    Double(covered.count) >= movedShare * Double(evidence.count)
  else { return .notMoved }
  let named = destinations.map(\.path).sorted()

  // 2. Where each edit goes.
  let edits = myersEdits(base: baseLines.ids, side: editedLines.ids)
  var placed: [Int: [LineEdit]] = [:]  // destination index → its edits
  // The one destination holding base line `line`, if exactly one does and
  // the line is distinctive (`import SwiftUI` may be in all of them).
  func soleOwner(_ line: Int) -> Int? {
    guard evidence.contains(line) else { return nil }
    let owners = destinations.indices.filter { destinations[$0].holds.contains(line) }
    return owners.count == 1 ? owners[0] : nil
  }
  for edit in edits {
    // The replaced lines decide; failing that, the nearest deciding lines
    // above and below.
    var owners = Set((edit.start..<edit.end).compactMap(soleOwner))
    if owners.isEmpty {
      if let above = (0..<edit.start).reversed().lazy.compactMap(soleOwner).first {
        owners.insert(above)
      }
      if let below = (edit.end..<baseLines.lines.count).lazy.compactMap(soleOwner).first {
        owners.insert(below)
      }
    }
    guard owners.count == 1, let owner = owners.first else {
      return .unresolved(destinations: named)
    }
    placed[owner, default: []].append(edit)
  }

  // 3. The merges.
  var carried: [MovedContent] = []
  for (index, ownEdits) in placed.sorted(by: { $0.key < $1.key }) {
    let partlyEdited = applying(ownEdits, to: baseLines, from: editedLines)
    switch threeWay(base: base, main: destinations[index].content, ours: partlyEdited) {
    case .clean(let merged):
      carried.append(MovedContent(path: destinations[index].path, content: merged))
    case .conflict:
      return .unresolved(destinations: named)
    }
  }
  return .carried(carried)
}

/// `base` with only `edits` (taken from `side`) applied.
private func applying(_ edits: [LineEdit], to base: ClassifiedLines, from side: ClassifiedLines) -> Data {
  var output = Data()
  var cursor = 0
  for edit in edits {
    for line in base.lines[cursor..<edit.start] { output.append(contentsOf: line) }
    for line in side.lines[edit.replacement] { output.append(contentsOf: line) }
    cursor = edit.end
  }
  for line in base.lines[cursor...] { output.append(contentsOf: line) }
  return output
}

/// Modifiers that moving code between modules or packages adds or drops.
private let movableModifiers: Set<Substring> = [
  "public", "package", "internal", "open", "fileprivate", "private", "pub", "pub(crate)",
  "export", "@MainActor", "nonisolated", "final",
]

/// A line's identity for finding where it moved: trimmed, whitespace
/// collapsed, leading access modifiers dropped.
private func normalizedKey(_ line: ArraySlice<UInt8>, classifier: inout LineClassifier) -> Int {
  let words = String(decoding: line, as: UTF8.self).split(whereSeparator: \.isWhitespace)
  let kept = words.drop(while: { movableModifiers.contains($0) })
  return classifier.classify(ArraySlice(Array(kept.joined(separator: " ").utf8)))
}

/// Whether a line says enough to show where content went: not blank, not
/// only punctuation, not a lone keyword.
private func isDistinctive(_ line: ArraySlice<UInt8>) -> Bool {
  let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  guard text.count >= 6 else { return false }
  return text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
}
