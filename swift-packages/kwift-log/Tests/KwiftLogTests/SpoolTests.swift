import Foundation
import Kten
import KwiftLog
import Testing

/// A folder for one test, removed when the test ends.
final class TemporaryFolder {
  let url = FileManager.default.temporaryDirectory.appending(path: "kwift-log-tests-\(UUID().uuidString)", directoryHint: .isDirectory)

  deinit {
    do { try FileManager.default.removeItem(at: url) } catch { print("could not remove \(url.path): \(error)") }
  }
}

func sampleEvent(_ index: Int, level: LogLevel = .info, trace: LogTraceContext? = nil) -> LogEvent {
  LogEvent(
    timestamp: Date(timeIntervalSince1970: 1_764_000_000 + Double(index)), level: level, subsystem: "test.spool",
    message: "an event was written", fields: [LogField("index", index), LogField("host", "h-02")],
    context: LogContext(fileID: "KwiftLogTests/SpoolTests.swift", filePath: "KwiftLogTests/SpoolTests.swift", line: 1, function: "sampleEvent"),
    trace: trace)
}

/// Reads every record the folder holds from the start, committing nothing.
func readAll(_ folder: URL) throws -> [LogRecord] {
  let reader = LogSpoolReader(directory: folder)
  var cursor: LogSpoolCursor?
  var records: [LogRecord] = []
  while let batch = try reader.read(after: cursor, recordLimit: 100), batch.end != cursor {
    records += batch.records
    cursor = batch.end
  }
  return records
}

@Suite("spool")
struct SpoolTests {
  static func number(_ value: LogValue) -> UInt64? {
    switch value {
    case .unsigned(let number): number
    case .int(let number): UInt64(exactly: number)
    default: nil
    }
  }

  @Test func recordsComeBackInOrderWithTheirSequences() throws {
    let folder = TemporaryFolder()
    let source = LogSource(service: "test")
    let spool = try LogSpool(directory: folder.url, source: source)
    let trace = LogTraceContext.newTrace()
    var written: [LogEvent] = []
    for index in 1...50 {
      var event = sampleEvent(index, trace: index.isMultiple(of: 2) ? trace : nil)
      if index == 7 { event.fields.append(LogField("error", error: CocoaError(.fileNoSuchFile))) }
      written.append(event)
      spool.append(event)
    }

    let records = try readAll(folder.url)

    #expect(records.map(\.event) == written)
    #expect(records.map(\.sequence) == Array(1...50))
    #expect(records.allSatisfy { $0.incarnation == source.incarnation && $0.kind == .event })
  }

  @Test func aCommittedCursorIsNotReadAgain() throws {
    let folder = TemporaryFolder()
    let spool = try LogSpool(directory: folder.url, source: LogSource(service: "test"))
    for index in 1...30 { spool.append(sampleEvent(index)) }
    let reader = LogSpoolReader(directory: folder.url)

    let first = try #require(try reader.read(after: try reader.savedCursor(), recordLimit: 10))
    try reader.commit(first.end)
    for index in 31...40 { spool.append(sampleEvent(index)) }
    var rest: [UInt64] = []
    var cursor = try reader.savedCursor()
    while let batch = try reader.read(after: cursor, recordLimit: 7), batch.end != cursor {
      rest += batch.records.map(\.sequence)
      try reader.commit(batch.end)
      cursor = batch.end
    }

    #expect(first.records.map(\.sequence) == Array(1...10))
    #expect(rest == Array(11...40))
  }

  @Test func segmentsRotateAndTheReaderCrossesThem() throws {
    let folder = TemporaryFolder()
    let spool = try LogSpool(directory: folder.url, source: LogSource(service: "test"), limits: .init(segmentBytes: 4 << 10, capacityBytes: 1 << 20))
    for index in 1...400 { spool.append(sampleEvent(index)) }

    let segments = try LogSpoolReader(directory: folder.url).segments()
    let records = try readAll(folder.url)

    #expect(segments.count > 1)
    #expect(records.map(\.sequence) == Array(1...400))
  }

  @Test func theCapDropsTheOldestRecordsAndSaysWhich() throws {
    let folder = TemporaryFolder()
    let spool = try LogSpool(directory: folder.url, source: LogSource(service: "test"), limits: .init(segmentBytes: 4 << 10, capacityBytes: 8 << 10))
    for index in 1...400 { spool.append(sampleEvent(index)) }

    let records = try readAll(folder.url)
    let losses = records.filter { $0.kind == .loss }
    let kept = Set(records.filter { $0.kind == .event }.map(\.sequence))
    var reported = Set<UInt64>()
    for loss in losses {
      let fields = Dictionary(uniqueKeysWithValues: loss.event.fields.map { ($0.name, $0.value) })
      guard let first = fields["first"].flatMap(Self.number), let last = fields["last"].flatMap(Self.number) else {
        Issue.record("a loss record without its range: \(loss.event.fields)")
        continue
      }
      reported.formUnion(first...last)
    }
    let accounted = kept.union(reported).union(losses.map(\.sequence))
    let highest = records.map(\.sequence).max() ?? 0

    #expect(!losses.isEmpty)
    #expect(!kept.contains(1))
    #expect(Set(UInt64(1)...highest).isSubset(of: accounted), "missing \(Set(UInt64(1)...highest).subtracting(accounted).sorted()) losses \(losses.map { $0.event.fields })")
    #expect(kept.isDisjoint(with: reported))
  }

  @Test func aTornTailWaitsForALiveWriterAndIsSkippedOnceItIsGone() throws {
    let folder = TemporaryFolder()
    let spool = try LogSpool(directory: folder.url, source: LogSource(service: "test"))
    for index in 1...5 { spool.append(sampleEvent(index)) }
    let reader = LogSpoolReader(directory: folder.url)
    let segment = try #require(try reader.segments().first)
    let handle = try FileHandle(forWritingTo: folder.url.appending(path: segment))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data([200, 0, 0, 0, 1, 2, 3, 4, 1, 9, 9]))
    try handle.close()

    let whileWriting = try #require(try reader.read(after: nil))
    spool.close()
    let afterwards = try #require(try reader.read(after: whileWriting.end))

    #expect(whileWriting.records.map(\.sequence) == Array(1...5))
    #expect(afterwards.records.count == 1)
    #expect(afterwards.records.first?.kind == .loss)
    #expect(afterwards.end.offset > whileWriting.end.offset)
  }

  @Test func committingPastAFinishedSegmentDeletesIt() throws {
    let folder = TemporaryFolder()
    let spool = try LogSpool(directory: folder.url, source: LogSource(service: "test"))
    for index in 1...5 { spool.append(sampleEvent(index)) }
    spool.close()
    let reader = LogSpoolReader(directory: folder.url)

    let batch = try #require(try reader.read(after: nil))
    try reader.commit(batch.end)

    #expect(try reader.segments().isEmpty)
    #expect(try reader.read(after: try reader.savedCursor()) == nil)
  }

  @Test func aSecondIncarnationStartsAFreshBatch() throws {
    let folder = TemporaryFolder()
    let first = try LogSpool(directory: folder.url, source: LogSource(service: "test", started: Date(timeIntervalSince1970: 1_000)))
    for index in 1...3 { first.append(sampleEvent(index)) }
    first.close()
    let second = try LogSpool(directory: folder.url, source: LogSource(service: "test", started: Date(timeIntervalSince1970: 2_000)))
    for index in 1...4 { second.append(sampleEvent(index)) }
    let reader = LogSpoolReader(directory: folder.url)

    let one = try #require(try reader.read(after: nil))
    let two = try #require(try reader.read(after: one.end))

    #expect(one.source?.incarnation == first.source.incarnation)
    #expect(one.records.count == 3)
    #expect(two.source?.incarnation == second.source.incarnation)
    #expect(two.records.count == 4)
  }

  @Test func theKtenBackendWritesItsSourceThenRecords() throws {
    let frames = FrameRecorder()
    let source = LogSource(service: "test")
    let backend = KtenLogBackend(source: source) { frames.append($0) }

    backend.write(sampleEvent(1))
    backend.write(sampleEvent(2))

    let stream = frames.bytes
    guard case .frame(let head) = LogFrame.parse(stream, at: 0), case .frame(let one) = LogFrame.parse(stream, at: head.end),
      case .frame(let two) = LogFrame.parse(stream, at: one.end)
    else {
      Issue.record("the stream did not parse")
      return
    }
    #expect(head.kind == LogFrame.sourceKind)
    #expect(try KtenDecoder().decode(LogSource.self, from: head.payload) == source)
    #expect(try LogFrame.decodeRecord(kind: .event, payload: two.payload, incarnation: source.incarnation).sequence == 2)
    #expect(try LogFrame.decodeRecord(kind: .event, payload: one.payload, incarnation: source.incarnation).event == sampleEvent(1))
  }
}

final class FrameRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = Data()

  var bytes: Data {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }

  func append(_ data: Data) {
    lock.lock()
    stored.append(data)
    lock.unlock()
  }
}

@Suite("compact encoding")
struct CompactEncodingTests {
  @Test func theDirectEncodingIsKtensCodableEncoding() throws {
    var event = sampleEvent(3, level: .error, trace: LogTraceContext.newTrace().child())
    event.fields += [
      LogField("ok", true), LogField("bytes", UInt64(1) << 40), LogField("ratio", 0.25), LogField("none", Optional<Int>.none),
      LogField("error", error: CocoaError(.fileNoSuchFile)), LogField("list", ["a", "b"]),
    ]

    #expect(try event.ktenEncoded() == KtenEncoder().encode(event))
    #expect(try KtenDecoder().decode(LogEvent.self, from: event.ktenEncoded()) == event)
  }
}
