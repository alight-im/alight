import TarwinTrace

// LibTessera 20.1 `Log.kernelText`: the logger service keeps a bounded text
// view of the kernel log after it drains the fixed kernel ring. This journal
// is service memory, not a second kernel transport: complete lines enter it
// only after the persisted-log sink has accepted the corresponding entry.
// Its circular byte storage and circular line index are fixed at creation;
// appending costs the rendered line and reading the newest text costs the
// requested output, never a scan of everything previously logged.

private func loggerDecimalWidth(_ value: UInt64) -> Int {
  var width = 1
  var rest = value / 10
  while rest != 0 {
    width += 1
    rest /= 10
  }
  return width
}

private func loggerWriteDecimal(_ value: UInt64, _ write: (UInt8) -> Void) {
  let width = loggerDecimalWidth(value)
  var divisor: UInt64 = 1
  for _ in 1..<width { divisor *= 10 }
  var rest = value
  while divisor != 0 {
    write(UInt8(48 + rest / divisor))
    rest %= divisor
    divisor /= 10
  }
}

private func loggerWritePaddedDecimal(_ value: UInt64, width: Int, _ write: (UInt8) -> Void) {
  var divisor: UInt64 = 1
  if width > 1 {
    for _ in 1..<width { divisor *= 10 }
  }
  var rest = value
  while divisor != 0 {
    write(UInt8(48 + rest / divisor))
    rest %= divisor
    divisor /= 10
  }
}

private func loggerHexDigit(_ nibble: UInt8) -> UInt8 {
  nibble < 10 ? 48 + nibble : 87 + nibble
}

private func loggerWriteHexEscape(_ byte: UInt8, _ write: (UInt8) -> Void) {
  write(92)
  write(120)
  write(loggerHexDigit(byte >> 4))
  write(loggerHexDigit(byte & 15))
}

/// Whether `byte` over `count` bytes is one well-formed UTF-8 sequence.
/// Kernel messages normally are text; when they are not, the text journal
/// uses a lossless byte escaping form rather than replacing several damaged
/// bytes with one replacement character.
public func loggerValidUTF8(count: Int, byte: (Int) -> UInt8) -> Bool {
  var index = 0
  while index < count {
    let first = byte(index)
    if first < 0x80 {
      index += 1
      continue
    }
    let length: Int
    var scalar: UInt32
    let minimum: UInt32
    if first >= 0xc2 && first <= 0xdf {
      length = 2
      scalar = UInt32(first & 0x1f)
      minimum = 0x80
    } else if first >= 0xe0 && first <= 0xef {
      length = 3
      scalar = UInt32(first & 0x0f)
      minimum = 0x800
    } else if first >= 0xf0 && first <= 0xf4 {
      length = 4
      scalar = UInt32(first & 0x07)
      minimum = 0x1_0000
    } else {
      return false
    }
    guard index + length <= count else { return false }
    var continuation = 1
    while continuation < length {
      let next = byte(index + continuation)
      guard next >= 0x80 && next <= 0xbf else { return false }
      scalar = scalar << 6 | UInt32(next & 0x3f)
      continuation += 1
    }
    guard scalar >= minimum, scalar <= 0x10_ffff,
      scalar < 0xd800 || scalar > 0xdfff
    else { return false }
    index += length
  }
  return true
}

func loggerKernelLevelName(_ level: KernelLogLevel) -> String {
  switch level {
  case .trace: return "trace"
  case .debug: return "debug"
  case .info: return "info"
  case .notice: return "notice"
  case .warning: return "warning"
  case .error: return "error"
  case .fault: return "fault"
  }
}

func loggerAppendKernelMessage(
  count: Int, byte: (Int) -> UInt8, write: (UInt8) -> Void
) {
  if loggerValidUTF8(count: count, byte: byte) {
    var index = 0
    while index < count {
      let value = byte(index)
      switch value {
      case 9:
        write(92)
        write(116)
      case 10:
        write(92)
        write(110)
      case 13:
        write(92)
        write(114)
      case 92:
        write(92)
        write(92)
      case 32...126:
        write(value)
      default:
        loggerWriteHexEscape(value, write)
      }
      index += 1
    }
  } else {
    var index = 0
    while index < count {
      loggerWriteHexEscape(byte(index), write)
      index += 1
    }
  }
}

/// Render one kernel log line in the logger's `Log.kernelText` form. The
/// seconds field is the entry's Monotonic timestamp in seconds with six
/// fractional digits; message bytes that are not printable UTF-8 text are
/// escaped losslessly rather than altered by Unicode replacement.
public func writeKernelLogTextLine(
  monotonicNanos: UInt64,
  level: KernelLogLevel,
  messageCount: Int,
  messageByte: (Int) -> UInt8,
  write: (UInt8) -> Void
) {
  for byte in loggerKernelLevelName(level).utf8 { write(byte) }
  write(91)
  loggerWriteDecimal(monotonicNanos / 1_000_000_000, write)
  write(46)
  loggerWritePaddedDecimal((monotonicNanos % 1_000_000_000) / 1_000, width: 6, write)
  write(93)
  write(32)
  loggerAppendKernelMessage(count: messageCount, byte: messageByte, write: write)
  write(10)
}

/// Bytes the text form of one kernel line occupies. This is a rendering
/// measurement only; it writes nothing and allocates nothing.
public func kernelLogTextLineBytes(
  monotonicNanos: UInt64,
  level: KernelLogLevel,
  messageCount: Int,
  messageByte: (Int) -> UInt8
) -> Int {
  var count = 0
  writeKernelLogTextLine(
    monotonicNanos: monotonicNanos, level: level,
    messageCount: messageCount, messageByte: messageByte,
    write: { _ in count += 1 })
  return count
}

/// A bounded circular journal of complete kernel text lines.
///
/// The byte capacity and line-index capacity are powers of two fixed at
/// construction. When a new line needs space, whole oldest lines are dropped
/// and counted; a line is therefore never exposed half-written. The circular
/// representation means append cost is the line itself and read cost is the
/// bytes the caller asks for. `scratch` is pre-sized for the largest message
/// the composition admits, so logging does not allocate per entry.
public struct KernelLogTextJournal {
  private struct Line {
    var position: UInt64 = 0
    var bytes: UInt64 = 0
  }

  private var storage: [UInt8]
  private var lines: [Line]
  private var scratch: [UInt8]
  private let byteMask: UInt64
  private let lineMask: Int
  private var byteUsed: UInt64 = 0
  private var firstLine = 0
  private var lineCount = 0
  private var nextPosition: UInt64 = 0
  /// Complete oldest lines dropped to make room for newer lines.
  public private(set) var droppedLines: UInt64 = 0

  /// Bytes currently held in complete lines.
  public var retainedBytes: UInt64 { byteUsed }
  /// Complete lines currently held.
  public var retainedLines: Int { lineCount }
  /// Bytes in the longest render scratch this journal can produce.
  public var scratchBytes: Int { scratch.count }
  /// Circular bytes available to complete lines.
  public var byteCapacity: Int { storage.count }
  /// Maximum number of complete line descriptors.
  public var lineCapacity: Int { lines.count }

  /// Create the journal. Nil when either capacity is not a positive power of
  /// two or `maximumMessageBytes` cannot be represented in the fixed scratch.
  /// A composition serving kernel log entries must size the byte journal for
  /// the longest rendered 256-byte message it intends to preserve; smaller
  /// journals remain valid for callers that deliberately bound their input.
  public init?(byteCapacity: Int, lineCapacity: Int, maximumMessageBytes: Int) {
    guard byteCapacity > 0, lineCapacity > 0, maximumMessageBytes >= 0,
      byteCapacity & (byteCapacity - 1) == 0,
      lineCapacity & (lineCapacity - 1) == 0,
      maximumMessageBytes <= (Int.max - 128) / 4
    else { return nil }
    storage = [UInt8](repeating: 0, count: byteCapacity)
    lines = [Line](repeating: Line(), count: lineCapacity)
    scratch = [UInt8](repeating: 0, count: maximumMessageBytes * 4 + 128)
    byteMask = UInt64(byteCapacity - 1)
    lineMask = lineCapacity - 1
  }

  private mutating func dropOldestLine() {
    guard lineCount != 0 else { return }
    let line = lines[firstLine]
    byteUsed -= line.bytes
    firstLine = (firstLine + 1) & lineMask
    lineCount -= 1
    if droppedLines != UInt64.max { droppedLines += 1 }
  }

  /// Whether one message can be rendered into the fixed scratch. The byte
  /// journal may still drop older complete lines to make room for it.
  public func canRender(
    monotonicNanos: UInt64,
    level: KernelLogLevel,
    messageCount: Int,
    messageByte: (Int) -> UInt8
  ) -> Bool {
    kernelLogTextLineBytes(
      monotonicNanos: monotonicNanos, level: level,
      messageCount: messageCount, messageByte: messageByte) <= scratch.count
  }

  /// Append one rendered kernel log entry as a complete line. False means
  /// the rendered line does not fit this journal's fixed scratch or can never
  /// fit its byte storage; no line or loss counter changes. Otherwise the
  /// oldest complete lines are dropped until the new line fits. The caller
  /// invokes this only after the durable/output sink accepted the same entry,
  /// making the journal part of that accepted output rather than a second
  /// independent consumption path.
  @discardableResult
  public mutating func append(
    monotonicNanos: UInt64,
    level: KernelLogLevel,
    messageCount: Int,
    messageByte: (Int) -> UInt8
  ) -> Bool {
    var rendered = 0
    writeKernelLogTextLine(
      monotonicNanos: monotonicNanos, level: level,
      messageCount: messageCount, messageByte: messageByte,
      write: { byte in
        if rendered < scratch.count { scratch[rendered] = byte }
        rendered += 1
      })
    guard rendered <= scratch.count, rendered <= storage.count else { return false }
    while byteUsed + UInt64(rendered) > UInt64(storage.count)
      || lineCount == lines.count
    {
      dropOldestLine()
    }
    var index = 0
    while index < rendered {
      storage[Int((nextPosition + UInt64(index)) & byteMask)] = scratch[index]
      index += 1
    }
    let lineIndex = (firstLine + lineCount) & lineMask
    lines[lineIndex] = Line(position: nextPosition, bytes: UInt64(rendered))
    lineCount += 1
    byteUsed += UInt64(rendered)
    nextPosition += UInt64(rendered)
    return true
  }

  /// Write the newest complete lines whose total length is no more than
  /// `limit` bytes. The result always ends with the newest complete line that
  /// fits; when even that line is larger than `limit`, no partial line is
  /// emitted. Returning false means the output sink refused a byte; callers
  /// must treat the answer as unwritten because stream output cannot be
  /// rewound by this value.
  @discardableResult
  public func writeNewest(limit: UInt64, write: (UInt8) -> Bool) -> Bool {
    var included = 0
    var includedBytes: UInt64 = 0
    var backward = lineCount
    while backward > 0 {
      let logical = backward - 1
      let line = lines[(firstLine + logical) & lineMask]
      if includedBytes + line.bytes > limit { break }
      includedBytes += line.bytes
      included += 1
      backward -= 1
    }
    var logical = lineCount - included
    let end = lineCount
    while logical < end {
      let line = lines[(firstLine + logical) & lineMask]
      var offset: UInt64 = 0
      while offset < line.bytes {
        if !write(storage[Int((line.position + offset) & byteMask)]) { return false }
        offset += 1
      }
      logical += 1
    }
    return true
  }

  /// The newest complete lines fitting `limit` as bytes. This convenience
  /// allocates the caller-visible answer; service hot paths should use
  /// `writeNewest` into their bounded output object instead.
  public func newest(limit: UInt64) -> [UInt8] {
    var output: [UInt8] = []
    let reserve = min(limit, byteUsed)
    if reserve <= UInt64(Int.max) { output.reserveCapacity(Int(reserve)) }
    _ = writeNewest(limit: limit, write: { byte in
      output.append(byte)
      return true
    })
    return output
  }
}
