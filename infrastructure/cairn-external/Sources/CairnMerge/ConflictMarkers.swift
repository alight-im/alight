import Foundation

// Conflict markers in a file, git's diff3 style:
//
//     <<<<<<< main (seq 24717)
//     main's lines
//     ||||||| base
//     the base's lines
//     =======
//     your lines
//     >>>>>>> your change
//
// A conflicted text file holds them until someone edits them away; a file
// without them is resolved. Reading the hunks back also gives what a
// resolution chose for each, so the same conflict can be resolved the same
// way when it comes back (git's rerere).

/// Whether `bytes` still holds a conflict marker: a line that starts with
/// seven `<`, `|` or `>` and then ends or a space. The `=======` divider
/// alone does not count: Markdown underlines headings with it.
public func hasConflictMarkers(_ bytes: Data) -> Bool {
  splitLines(bytes).contains { line in
    isMarker(line, 0x3C) || isMarker(line, 0x7C) || isMarker(line, 0x3E)
  }
}

/// Whether `line` is a marker of seven `marker` bytes, alone or followed by
/// a space and a label.
private func isMarker(_ line: ArraySlice<UInt8>, _ marker: UInt8) -> Bool {
  var body = line
  while let last = body.last, last == 0x0A || last == 0x0D { body = body.dropLast() }
  guard body.count >= 7, body.prefix(7).allSatisfy({ $0 == marker }) else { return false }
  return body.count == 7 || body[body.startIndex + 7] == 0x20
}

/// Whether `line` is the `=======` divider.
private func isDivider(_ line: ArraySlice<UInt8>) -> Bool {
  var body = line
  while let last = body.last, last == 0x0A || last == 0x0D { body = body.dropLast() }
  return body.count == 7 && body.allSatisfy { $0 == 0x3D }
}

/// A conflicted text, read back: the lines both sides agree on, and each
/// conflict hunk's sections.
public struct MarkedText: Sendable, Equatable {
  public enum Segment: Sendable, Equatable {
    case text(Data)
    case hunk(ConflictHunk)
  }

  public var segments: [Segment]

  /// The hunks, in order.
  public var hunks: [ConflictHunk] {
    segments.compactMap { segment in
      if case .hunk(let hunk) = segment { return hunk }
      return nil
    }
  }

  /// Reads `marked`; nil when its markers are not well formed (a hunk
  /// left open, a divider outside one).
  public init?(_ marked: Data) {
    var segments: [Segment] = []
    var text = Data()
    enum Section { case main, base, ours }
    var open: (main: Data, base: Data?, ours: Data, section: Section)?
    for line in splitLines(marked) {
      if var hunk = open {
        if isMarker(line, 0x7C), hunk.section == .main {
          hunk.base = Data()
          hunk.section = .base
        } else if isDivider(line), hunk.section != .ours {
          hunk.section = .ours
        } else if isMarker(line, 0x3E), hunk.section == .ours {
          segments.append(.hunk(ConflictHunk(main: hunk.main, base: hunk.base, ours: hunk.ours)))
          open = nil
          continue
        } else if isMarker(line, 0x3C) {
          return nil
        } else {
          switch hunk.section {
          case .main: hunk.main.append(contentsOf: line)
          case .base: hunk.base?.append(contentsOf: line)
          case .ours: hunk.ours.append(contentsOf: line)
          }
        }
        open = hunk
        continue
      }
      if isMarker(line, 0x3C) {
        if !text.isEmpty { segments.append(.text(text)) }
        text = Data()
        open = (Data(), nil, Data(), .main)
      } else if isMarker(line, 0x7C) || isMarker(line, 0x3E) {
        return nil
      } else {
        text.append(contentsOf: line)
      }
    }
    guard open == nil else { return nil }
    if !text.isEmpty { segments.append(.text(text)) }
    self.segments = segments
  }

  /// What each hunk became in `resolved`, a version of this text with the
  /// markers edited away: the lines between the agreed text around it.
  /// Nil when the agreed text is not all still there, in order, since then
  /// the resolution cannot be told apart from other edits.
  public func resolutions(in resolved: Data) -> [Data]? {
    let bytes = Array(resolved)
    var cursor = 0
    var found: [Data] = []
    var pendingHunk = false
    var hunkStart = 0
    for segment in segments {
      switch segment {
      case .hunk:
        pendingHunk = true
        hunkStart = cursor
      case .text(let text):
        let needle = Array(text)
        guard let at = firstIndex(of: needle, in: bytes, from: cursor) else { return nil }
        if pendingHunk {
          found.append(Data(bytes[hunkStart..<at]))
          pendingHunk = false
        } else if at != cursor {
          return nil
        }
        cursor = at + needle.count
      }
    }
    if pendingHunk {
      found.append(Data(bytes[hunkStart...]))
    } else if cursor != bytes.count {
      return nil
    }
    return found
  }

  /// The text with each hunk replaced by `resolution(hunk)` where it gives
  /// one, and kept with its markers (labelled `labels`) where it does not.
  public func replaying(
    labels: MergeLabels, _ resolution: (ConflictHunk) -> Data?
  ) -> (text: Data, remaining: Int) {
    var out = Data()
    var remaining = 0
    for segment in segments {
      switch segment {
      case .text(let text):
        out.append(text)
      case .hunk(let hunk):
        if let chosen = resolution(hunk) {
          out.append(chosen)
        } else {
          remaining += 1
          out.append(hunk.marked(labels))
        }
      }
    }
    return (out, remaining)
  }
}

/// One conflict hunk: main's lines, the base's (nil when the markers left
/// the base section out) and the change's.
public struct ConflictHunk: Sendable, Equatable {
  public var main: Data
  public var base: Data?
  public var ours: Data

  public init(main: Data, base: Data?, ours: Data) {
    self.main = main
    self.base = base
    self.ours = ours
  }

  /// The hunk's identity for remembering its resolution: its two sides, in
  /// either order (git's rerere does the same), never the base or labels.
  public var key: String {
    let (first, second) = main.lexicographicallyPrecedes(ours) ? (main, ours) : (ours, main)
    var hasher = StableHash()
    hasher.add(first)
    hasher.add(Data([0, 0xFF, 0]))
    hasher.add(second)
    return hasher.hex
  }

  /// The hunk written back with markers.
  func marked(_ labels: MergeLabels) -> Data {
    var out = Data()
    func marker(_ byte: UInt8, _ label: String?) {
      out.append(contentsOf: Array(repeating: byte, count: 7))
      if let label { out.append(0x20); out.append(contentsOf: Array(label.utf8)) }
      out.append(0x0A)
    }
    marker(0x3C, labels.main)
    out.append(main)
    if let base {
      marker(0x7C, labels.base)
      out.append(base)
    }
    marker(0x3D, nil)
    out.append(ours)
    marker(0x3E, labels.ours)
    return out
  }
}

/// The first position at or after `from` where `needle` occurs in `bytes`.
private func firstIndex(of needle: [UInt8], in bytes: [UInt8], from: Int) -> Int? {
  guard !needle.isEmpty else { return from }
  guard needle.count <= bytes.count - from else { return nil }
  var index = from
  while index + needle.count <= bytes.count {
    if bytes[index] == needle[0], bytes[index..<(index + needle.count)].elementsEqual(needle) {
      return index
    }
    index += 1
  }
  return nil
}

/// Two 64-bit FNV-1a hashes with different seeds and the length: a stable
/// name for a hunk's text, the same on every machine and run.
private struct StableHash {
  private var first: UInt64 = 0xcbf2_9ce4_8422_2325
  private var second: UInt64 = 0x8422_2325_cbf2_9ce4
  private var count: UInt64 = 0

  mutating func add(_ data: Data) {
    for byte in data {
      first = (first ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
      second = (second ^ UInt64(byte ^ 0x5A)) &* 0x0000_0100_0000_01B3
    }
    count &+= UInt64(data.count)
  }

  var hex: String {
    [first, second, count].map { value in
      let digits = String(value, radix: 16)
      return String(repeating: "0", count: 16 - digits.count) + digits
    }.joined()
  }
}
