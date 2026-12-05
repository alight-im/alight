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
  /// The line at this 1-based line number carries a byte that is not text:
  /// a control byte other than the tab and the line-ending carriage return,
  /// or the delete byte. The log is the release's permanent text record of
  /// every train, so damage its structure check cannot see — zero bytes in
  /// a paragraph, as the log carried on main for a time — still refuses it
  /// (UP-072).
  case nonTextBytes(line: Int)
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
    // The log is a text record: a control byte anywhere but the tab and
    // the carriage return of a line ending, or the delete byte, is damage
    // the headings below cannot see (UP-072).
    var position = start
    while position < end {
      let byte = text[position]
      if byte == 0x7f || (byte < 0x20 && byte != 0x09 && !(byte == 0x0d && position == end - 1)) {
        return .nonTextBytes(line: line)
      }
      position += 1
    }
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

/// The train of a `## ` line, when the line that starts at `start` is one:
/// `.none` for any other line, `.some(nil)` for a `## ` line that names no
/// train.
private func entryTrain(
  _ text: UnsafeRawBufferPointer, start: Int, end: Int
) -> TarwinTrainVersion?? {
  var trimmed = end
  while trimmed > start && (text[trimmed - 1] == 0x0d || text[trimmed - 1] == 0x20) {
    trimmed -= 1
  }
  guard trimmed - start >= 3, text[start] == 0x23, text[start + 1] == 0x23,
    text[start + 2] == 0x20
  else { return .none }
  return .some(
    TarwinTrainVersion(text: UnsafeRawBufferPointer(rebasing: text[(start + 3)..<trimmed])))
}

/// The newest train a §33.6-ordered change log records: the train a build
/// from this log is, unless the build names an older one. Nil when the log
/// has no entry or a `## ` line read before the order is known is not a
/// train. A newest-first log is read only through its second entry: in the
/// conforming order the first is the newest. An oldest-first log is read to
/// its end.
public func newestChangeLogTrain(_ text: UnsafeRawBufferPointer) -> TarwinTrainVersion? {
  var newest: TarwinTrainVersion? = nil
  var first: TarwinTrainVersion? = nil
  var ascending = false
  var start = 0
  while start < text.count {
    var end = start
    while end < text.count && text[end] != 0x0a { end += 1 }
    if let entry = entryTrain(text, start: start, end: end) {
      guard let train = entry else { return nil }
      if let initial = first {
        // In a conforming newest-first log the second entry is older than
        // the first, so nothing below it can be newer. Equal entries are
        // not a conforming direction; keep reading rather than guessing.
        if !ascending, train.precedes(initial) { return initial }
        if !ascending, initial.precedes(train) { ascending = true }
      } else {
        first = train
      }
      if newest.map({ $0.precedes(train) }) ?? true { newest = train }
    }
    start = end + 1
  }
  return newest
}

/// Tarwin §33.4 with §33.6: the trains whose boot information blocks the
/// kernel of `train` accepts are the up-to-52 trains the change log records
/// ending at `train`. The log is the release's record of every train, so it
/// is the train sequence; nothing is derived from the calendar (UP-039).
///
/// Nil when the log does not record `train`, or when a `## ` line that is
/// read is not a train or repeats one of the trains kept. Entries may run in
/// either direction. A log that runs newest first is read only as far as the
/// window reaches, so the cost does not grow with the years of trains below
/// it; `checkChangeLog` is what reads and judges the whole log.
public func changeLogTrainWindow(
  _ text: UnsafeRawBufferPointer, endingAt train: TarwinTrainVersion
) -> TrainWindow? {
  let limit = packedTrain(train)
  // The largest recorded trains not after `train`, ascending in the last
  // `held` places.
  var kept = InlineArray<52, UInt32>(repeating: 0)
  let capacity = TrainWindow.capacity
  var held = 0
  var previous: UInt32 = 0
  var newestFirst = true
  var start = 0
  scan: while start < text.count {
    var end = start
    while end < text.count && text[end] != 0x0a { end += 1 }
    if let entry = entryTrain(text, start: start, end: end) {
      guard let recorded = entry else { return nil }
      let packed = packedTrain(recorded)
      if previous != 0 && packed >= previous { newestFirst = false }
      previous = packed
      if packed <= limit {
        // Where it belongs among those kept: a log in either order puts it
        // at one end, found without a search.
        var place = capacity - held
        if held != 0 && packed > kept[capacity - 1] {
          place = capacity
        } else {
          while place < capacity && kept[place] < packed { place += 1 }
          if place < capacity && kept[place] == packed { return nil }
        }
        if held < capacity {
          // Make room below `place`.
          var i = capacity - held
          while i < place {
            kept[i - 1] = kept[i]
            i += 1
          }
          kept[place - 1] = packed
          held += 1
        } else if place == 0 {
          // Older than the whole window. In a log that runs newest first
          // so is everything below it.
          if newestFirst { break scan }
        } else {
          // Full: the oldest leaves.
          var i = 1
          while i < place {
            kept[i - 1] = kept[i]
            i += 1
          }
          kept[place - 1] = packed
        }
      }
    }
    start = end + 1
  }
  guard held != 0, kept[capacity - 1] == limit else { return nil }
  var packed = InlineArray<52, UInt32>(repeating: 0)
  for i in 0..<held { packed[i] = kept[capacity - held + i] }
  return TrainWindow(packed: packed, count: held)
}
