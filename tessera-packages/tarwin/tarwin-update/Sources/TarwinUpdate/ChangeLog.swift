import TarwinBoot

// Tarwin §33.6: every train has an entry in `TARWIN-CHANGES.md` carrying the
// five headings of TIR.md §24.8 and the four Tarwin headings.

public enum ChangeLogHeading: UInt8, Sendable {
  case additions
  case removals
  case semanticChanges
  case encodingChanges
  case producerNotes
  case systemCalls
  case driverAPI
  case bootProtocol
  case security

  /// How many headings an entry must carry.
  public static var count: Int { 9 }

  public var name: StaticString {
    switch self {
    case .additions: return "Additions"
    case .removals: return "Removals"
    case .semanticChanges: return "Semantic changes"
    case .encodingChanges: return "Encoding changes"
    case .producerNotes: return "Producer notes"
    case .systemCalls: return "System calls"
    case .driverAPI: return "Driver API"
    case .bootProtocol: return "Boot protocol"
    case .security: return "Security"
    }
  }
}

public enum ChangeLogFinding: Equatable {
  /// Every entry is complete and the required train has one.
  case conforming(entries: Int)
  /// A `## ` line at this 1-based line number is not a `YY.M.W` train.
  case malformedEntry(line: Int)
  /// This entry repeats a train or breaks the log's single direction
  /// (newest first or oldest first throughout).
  case misorderedEntry(TarwinTrainVersion)
  case missingHeading(TarwinTrainVersion, ChangeLogHeading)
  /// The train that must be recorded has no entry.
  case missingEntry(TarwinTrainVersion)
}

private func lineHasHeading(
  _ text: UnsafeRawBufferPointer, start: Int, end: Int, heading: ChangeLogHeading
) -> Bool {
  var position = start
  // Markdown emphasis around the heading is presentation, not content.
  while position < end && text[position] == 0x2a { position += 1 }
  let name = heading.name
  let length = name.utf8CodeUnitCount
  guard end - position > length else { return false }
  for i in 0..<length where text[position + i] != name.utf8Start[i] { return false }
  return text[position + length] == 0x3a
}

/// Check a change log's bytes. Every `## YY.M.W` entry must carry all nine
/// headings at the start of a line, entries run strictly in one direction (so
/// no train appears twice), and `required` (the train being built) must have
/// an entry. One pass, constant state, no allocation.
public func checkChangeLog(
  _ text: UnsafeRawBufferPointer, required: TarwinTrainVersion
) -> ChangeLogFinding {
  let all: UInt16 = (1 << UInt16(ChangeLogHeading.count)) - 1
  var last: UInt32 = 0
  var direction = 0
  var entries = 0
  var open: TarwinTrainVersion? = nil
  var mask: UInt16 = 0
  var requiredSeen = false
  var line = 0
  var start = 0

  func firstMissing(_ mask: UInt16) -> ChangeLogHeading {
    for raw in 0..<UInt8(ChangeLogHeading.count) where mask & (1 << UInt16(raw)) == 0 {
      if let heading = ChangeLogHeading(rawValue: raw) { return heading }
    }
    return .security
  }

  while start <= text.count {
    var end = start
    while end < text.count && text[end] != 0x0a { end += 1 }
    line += 1
    var trimmed = end
    while trimmed > start && (text[trimmed - 1] == 0x0d || text[trimmed - 1] == 0x20) {
      trimmed -= 1
    }
    if trimmed - start >= 3 && text[start] == 0x23 && text[start + 1] == 0x23
      && text[start + 2] == 0x20
    {
      if let train = open, mask != all { return .missingHeading(train, firstMissing(mask)) }
      let version = UnsafeRawBufferPointer(rebasing: text[(start + 3)..<trimmed])
      guard let train = TarwinTrainVersion(text: version) else {
        return .malformedEntry(line: line)
      }
      let packed = packedTrain(train)
      if last != 0 {
        let step = packed > last ? 1 : (packed < last ? -1 : 0)
        guard step != 0, direction == 0 || direction == step else {
          return .misorderedEntry(train)
        }
        direction = step
      }
      last = packed
      if train == required { requiredSeen = true }
      open = train
      mask = 0
      entries += 1
    } else if open != nil {
      for raw in 0..<UInt8(ChangeLogHeading.count) {
        if let heading = ChangeLogHeading(rawValue: raw),
          lineHasHeading(text, start: start, end: trimmed, heading: heading)
        {
          mask |= 1 << UInt16(raw)
        }
      }
    }
    start = end + 1
  }
  if let train = open, mask != all { return .missingHeading(train, firstMissing(mask)) }
  guard requiredSeen else { return .missingEntry(required) }
  return .conforming(entries: entries)
}
