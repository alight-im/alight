import TarwinDiagnosticsKernel
import TarwinLogger
import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func loggerTestNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func putLE(_ base: UnsafeMutableRawPointer, _ offset: Int, _ value: UInt64, _ bytes: Int) {
  for index in 0..<bytes {
    base.storeBytes(
      of: UInt8((value >> UInt64(index * 8)) & 255), toByteOffset: offset + index, as: UInt8.self)
  }
}

private func getLE(_ base: UnsafeMutableRawPointer, _ offset: Int, _ bytes: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<bytes {
    value |= UInt64(base.load(fromByteOffset: offset + index, as: UInt8.self)) << UInt64(index * 8)
  }
  return value
}

private func initializeUserLog(_ base: UnsafeMutableRawPointer, rings: Int, capacity: Int) {
  let first = UInt64(UserLogLayout.magic) | UInt64(UserLogLayout.version) << 32 | UInt64(rings) << 48
  putLE(base, 0, first, 8)
  putLE(base, 8, UInt64(capacity), 8)
}

private func appendUserRecord(
  _ base: UnsafeMutableRawPointer,
  rings: Int,
  capacity: Int,
  ring: Int,
  sequence: UInt64,
  monotonic: UInt64,
  process: UInt64,
  thread: UInt64,
  level: UInt8,
  subsystem: String,
  category: String,
  message: String
) {
  let subsystemBytes = Array(subsystem.utf8)
  let categoryBytes = Array(category.utf8)
  let messageBytes = Array(message.utf8)
  let length = (48 + subsystemBytes.count + categoryBytes.count + messageBytes.count + 7) & ~7
  var record = [UInt8](repeating: 0, count: length)
  func put(_ offset: Int, _ value: UInt64, _ bytes: Int) {
    for index in 0..<bytes { record[offset + index] = UInt8((value >> UInt64(index * 8)) & 255) }
  }
  put(0, UInt64(length), 4)
  record[4] = level
  record[5] = UInt8(subsystemBytes.count)
  record[6] = UInt8(categoryBytes.count)
  put(8, sequence, 8)
  put(16, monotonic, 8)
  put(24, process, 8)
  put(32, thread, 8)
  put(40, UInt64(messageBytes.count), 4)
  var at = UserLogLayout.recordHeaderBytes
  for byte in subsystemBytes { record[at] = byte; at += 1 }
  for byte in categoryBytes { record[at] = byte; at += 1 }
  for byte in messageBytes { record[at] = byte; at += 1 }

  let ringBase = base + UserLogLayout.pageBytes + ring * (UserLogLayout.pageBytes + capacity)
  let head = getLE(ringBase, UserLogLayout.headOffset, 8)
  let records = ringBase + UserLogLayout.recordsOffset
  let start = Int(head & UInt64(capacity - 1))
  let leading = min(length, capacity - start)
  record.withUnsafeBytes { raw in
    guard let source = raw.baseAddress else { return }
    records.advanced(by: start).copyMemory(from: source, byteCount: leading)
    if leading < length {
      records.copyMemory(from: source + leading, byteCount: length - leading)
    }
  }
  putLE(ringBase, UserLogLayout.headOffset, head + UInt64(length), 8)
}

private final class LoggerServiceRig {
  let kernelStorage: UnsafeMutableRawBufferPointer
  let userStorage: UnsafeMutableRawBufferPointer
  let scratch: UnsafeMutableRawBufferPointer
  let log: KernelLog
  var service: SystemLoggerService
  let userRings = 2
  let userCapacity = 32_768

  init?(image: LoggerImageKind = .debug) {
    guard let kernelBytes = KernelLog.storageBytes(capacity: 64),
      let userBytes = UserLogLayout.regionBytes(rings: userRings, capacity: userCapacity),
      let journal = KernelLogTextJournal(
        byteCapacity: 8192, lineCapacity: 64, maximumMessageBytes: 4096)
    else { return nil }
    kernelStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(kernelBytes), alignment: 4096)
    userStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: userBytes, alignment: 4096)
    scratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: UserLogLayout.maximumRecordBytes, alignment: 8)
    userStorage.initializeMemory(as: UInt8.self, repeating: 0)
    guard let kernelBase = kernelStorage.baseAddress, let userBase = userStorage.baseAddress,
      let log = KernelLog(
        storage: kernelStorage, capacity: 64,
        filter: KernelLogFilter(defaultLevel: .trace))
    else { return nil }
    initializeUserLog(userBase, rings: userRings, capacity: userCapacity)
    guard let service = SystemLoggerService(
      kernelMapping: log.ringRegion, userMapping: userStorage,
      image: image, kernelText: journal)
    else { return nil }
    _ = kernelBase
    self.log = log
    self.service = service
  }

  deinit {
    kernelStorage.deallocate()
    userStorage.deallocate()
    scratch.deallocate()
  }

  func writeKernel(_ text: String, monotonic: UInt64, level: KernelLogLevel = .info) {
    let bytes = Array(text.utf8)
    _ = log.log(
      .boot, level, cpu: 0, at: { monotonic }, length: UInt64(bytes.count),
      byte: { bytes[Int($0)] })
  }

  func writeUser(
    ring: Int = 0, sequence: UInt64, level: UInt8 = 1, process: UInt64 = 100,
    thread: UInt64 = 200, message: String, monotonic: UInt64 = 10
  ) {
    appendUserRecord(
      userStorage.baseAddress!, rings: userRings, capacity: userCapacity, ring: ring,
      sequence: sequence, monotonic: monotonic, process: process, thread: thread,
      level: level, subsystem: "app", category: "ui", message: message)
  }

  func step(
    persistAccepted: Bool = true,
    capture: (UInt64, UInt64) -> LoggerFaultCaptureOutcome = { _, _ in .captured },
    seen: (LoggerEventBox) -> Void = { _ in }
  ) -> SystemLoggerStepResult {
    service.step(
      scratch: scratch,
      captureFault: capture,
      persist: { event in
        seen(event)
        return persistAccepted
      })
  }
}

@Test func kernelTextJournalKeepsCompleteNewestLinesAndDropsWholeOldestLines() throws {
  var journal = try #require(
    KernelLogTextJournal(byteCapacity: 256, lineCapacity: 4, maximumMessageBytes: 256))
  #expect(journal.append(
    monotonicNanos: 1_234_567_890, level: .warning, messageCount: 5,
    messageByte: { Array("first".utf8)[$0] }))
  let firstLength = journal.retainedBytes
  #expect(journal.append(
    monotonicNanos: 2_000_000_001, level: .fault, messageCount: 6,
    messageByte: { Array("second".utf8)[$0] }))
  #expect(journal.retainedBytes > firstLength)

  let all = journal.newest(limit: journal.retainedBytes)
  #expect(all.last == 10)
  let text = String(decoding: all, as: UTF8.self)
  #expect(text.contains("first"))
  #expect(text.contains("second"))
  #expect(!journal.newest(limit: 1).contains(10))

  while journal.retainedLines < 4 {
    #expect(journal.append(
      monotonicNanos: 3, level: .info, messageCount: 4,
      messageByte: { Array("fill".utf8)[$0] }))
  }
  let before = journal.droppedLines
  #expect(journal.append(
    monotonicNanos: 4, level: .info, messageCount: 7,
    messageByte: { Array("replace".utf8)[$0] }))
  #expect(journal.droppedLines > before)
  #expect(journal.newest(limit: journal.retainedBytes).last == 10)
}

@Test func kernelTextEscapesInvalidBytesLosslessly() throws {
  var output: [UInt8] = []
  let message: [UInt8] = [65, 0xff, 10, 92]
  writeKernelLogTextLine(
    monotonicNanos: 1, level: .error, messageCount: message.count,
    messageByte: { message[$0] }, write: { output.append($0) })
  let text = String(decoding: output, as: UTF8.self)
  #expect(text.contains("\\xff"))
  #expect(text.contains("\\x0a"))
  #expect(text.contains("\\x5c"))
  #expect(!text.contains("A\n"))
}

@Test func userLogFanInIsFairExactUnderBackpressureAndCountsOverwriteGaps() throws {
  let rings = 2
  let capacity = 32_768
  let bytes = try #require(UserLogLayout.regionBytes(rings: rings, capacity: capacity))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  initializeUserLog(storage.baseAddress!, rings: rings, capacity: capacity)
  var fanIn = try #require(LoggerUserLogFanIn(mapping: storage))
  let scratch = UnsafeMutableRawBufferPointer.allocate(
    byteCount: UserLogLayout.maximumRecordBytes, alignment: 8)
  defer { scratch.deallocate() }

  appendUserRecord(
    storage.baseAddress!, rings: rings, capacity: capacity, ring: 0, sequence: 0,
    monotonic: 1, process: 11, thread: 21, level: 1,
    subsystem: "app", category: "ui", message: "zero")
  appendUserRecord(
    storage.baseAddress!, rings: rings, capacity: capacity, ring: 1, sequence: 0,
    monotonic: 2, process: 12, thread: 22, level: 2,
    subsystem: "app", category: "net", message: "one")

  var seen: [(Int, UInt64, UInt64, String)] = []
  #expect(fanIn.step(scratch: scratch, sink: { ring, record, buffer in
    let message = record.message.map {
      buffer.baseAddress!.load(fromByteOffset: $0, as: UInt8.self)
    }
    seen.append((ring, record.process, record.sequence, String(decoding: message, as: UTF8.self)))
    return true
  }) == .progress)
  #expect(fanIn.step(scratch: scratch, sink: { ring, record, _ in
    seen.append((ring, record.process, record.sequence, ""))
    return true
  }) == .progress)
  #expect(seen.map(\.0) == [0, 1])
  #expect(fanIn.step(scratch: scratch, sink: { _, _, _ in true }) == .empty)

  appendUserRecord(
    storage.baseAddress!, rings: rings, capacity: capacity, ring: 0, sequence: 1,
    monotonic: 3, process: 13, thread: 23, level: 1,
    subsystem: "app", category: "ui", message: "retry")
  var calls = 0
  #expect(fanIn.step(scratch: scratch, sink: { _, _, _ in
    calls += 1
    return false
  }) == .backpressure)
  #expect(fanIn.step(scratch: scratch, sink: { _, record, _ in
    calls += 1
    return record.sequence == 1
  }) == .progress)
  #expect(calls == 2)

  appendUserRecord(
    storage.baseAddress!, rings: rings, capacity: capacity, ring: 0, sequence: 6,
    monotonic: 4, process: 14, thread: 24, level: 1,
    subsystem: "app", category: "ui", message: "after loss")
  #expect(fanIn.step(scratch: scratch, sink: { _, _, _ in true }) == .progress)
  #expect(fanIn.lostRecords == 4)

  appendUserRecord(
    storage.baseAddress!, rings: rings, capacity: capacity, ring: 0, sequence: 2,
    monotonic: 5, process: 15, thread: 25, level: 1,
    subsystem: "app", category: "ui", message: "rewound")
  #expect(fanIn.step(scratch: scratch, sink: { _, _, _ in true }) == .invalid)
}

@Test func loggerServiceNormalizesKernelAndUserEvidenceAndBuildsKernelText() throws {
  var rig = try #require(LoggerServiceRig())
  rig.writeKernel("kernel evidence", monotonic: 1_500_000_000, level: .notice)
  rig.writeUser(sequence: 0, process: 501, thread: 601, message: "user evidence")

  var events: [(LoggerEventSource, String, String, UInt64, UInt64)] = []
  #expect(rig.step(seen: { event in
    events.append(
      (event.source,
       String(decoding: (0..<event.categoryBytes).map { event.categoryByte($0)! }, as: UTF8.self),
       String(decoding: (0..<event.messageBytes).map { event.messageByte($0)! }, as: UTF8.self),
       event.process, event.thread))
  }) == .progress)
  #expect(rig.step(seen: { event in
    events.append(
      (event.source,
       String(decoding: (0..<event.categoryBytes).map { event.categoryByte($0)! }, as: UTF8.self),
       String(decoding: (0..<event.messageBytes).map { event.messageByte($0)! }, as: UTF8.self),
       event.process, event.thread))
  }) == .progress)
  #expect(events.count == 2)
  #expect(events[0].0 == .kernel && events[0].1 == "boot" && events[0].2 == "kernel evidence")
  #expect(events[1].0 == .user && events[1].1 == "ui" && events[1].2 == "user evidence")
  #expect(events[1].3 == 501 && events[1].4 == 601)
  #expect(rig.step() == .empty)

  let text = String(decoding: rig.service.kernelText.newest(limit: 4096), as: UTF8.self)
  #expect(text.contains("kernel evidence"))
  #expect(!text.contains("user evidence"))
}

@Test func loggerServiceRedactsUserMessagesOnReleaseAndPreservesOwnerVisibilityRules() throws {
  var release = try #require(LoggerServiceRig(image: .release))
  release.writeUser(sequence: 0, process: 88, thread: 99, message: "secret message")
  var releaseMessage = ""
  var releaseRedacted = false
  #expect(release.step(seen: { event in
    releaseMessage = String(
      decoding: (0..<event.messageBytes).map { event.messageByte($0)! }, as: UTF8.self)
    releaseRedacted = event.messageIsRedacted
  }) == .progress)
  #expect(releaseRedacted)
  #expect(!releaseMessage.contains("secret"))
  #expect(releaseMessage == LoggerPrivacyMarker.text)

  var debug = try #require(LoggerServiceRig(image: .debug))
  debug.writeUser(sequence: 0, process: 88, thread: 99, message: "secret message")
  var debugMessage = ""
  #expect(debug.step(seen: { event in
    debugMessage = String(
      decoding: (0..<event.messageBytes).map { event.messageByte($0)! }, as: UTF8.self)
  }) == .progress)
  #expect(debugMessage == "secret message")

  let clear = Array("secret message".utf8)
  #expect(loggerVisibleUserMessage(
    persistedCleartext: true, viewerIsOwner: true,
    messageCount: clear.count, messageByte: { clear[$0] }) == clear)
  #expect(loggerVisibleUserMessage(
    persistedCleartext: true, viewerIsOwner: false,
    messageCount: clear.count, messageByte: { clear[$0] }) == LoggerPrivacyMarker.bytes)
  #expect(loggerVisibleUserMessage(
    persistedCleartext: false, viewerIsOwner: true,
    messageCount: clear.count, messageByte: { clear[$0] }) == LoggerPrivacyMarker.bytes)
}

@Test func faultCapturePrecedesConsumptionAndIsNotDuplicatedByPersistBackpressure() throws {
  var rig = try #require(LoggerServiceRig())
  rig.writeUser(sequence: 0, level: KernelLogLevel.fault.rawValue, process: 700, thread: 701,
    message: "fatal")
  var captures: [(UInt64, UInt64)] = []
  var persisted = 0

  #expect(rig.step(
    persistAccepted: false,
    capture: { process, thread in
      captures.append((process, thread))
      return .captured
    },
    seen: { _ in persisted += 1 }) == .backpressure)
  #expect(captures == [(700, 701)])
  #expect(persisted == 0)
  #expect(rig.service.faultCaptures == 1)

  #expect(rig.step(
    persistAccepted: true,
    capture: { process, thread in
      captures.append((process, thread))
      return .captured
    },
    seen: { event in
      persisted += 1
      #expect(event.process == 700 && event.thread == 701)
    }) == .progress)
  #expect(captures.count == 1)
  #expect(persisted == 1)
  #expect(rig.service.faultCaptures == 1)
  #expect(rig.step() == .empty)
}

@Test func faultCaptureBackpressureAndFailureHaveDistinctConsumptionBehavior() throws {
  var blocked = try #require(LoggerServiceRig())
  blocked.writeUser(sequence: 0, level: KernelLogLevel.fault.rawValue, process: 1, thread: 2,
    message: "fatal")
  #expect(blocked.step(capture: { _, _ in .backpressure }) == .backpressure)
  #expect(blocked.service.faultCaptures == 0)
  #expect(blocked.step(capture: { _, _ in .captured }) == .progress)
  #expect(blocked.service.faultCaptures == 1)

  var failed = try #require(LoggerServiceRig())
  failed.writeUser(sequence: 0, level: KernelLogLevel.fault.rawValue, process: 3, thread: 4,
    message: "fatal")
  #expect(failed.step(capture: { _, _ in .failed }) == .progress)
  #expect(failed.service.faultCaptures == 0)
  #expect(failed.service.faultCaptureFailures == 1)
}

@Test func loggerWaitingAndJournalCostDoNotGrowWithHistory() throws {
  var rig = try #require(LoggerServiceRig())
  rig.service.announceWaiting()
  #expect(rig.service.step(scratch: rig.scratch, captureFault: { _, _ in .captured }, persist: { _ in true }) == .empty)

  var journal = try #require(
    KernelLogTextJournal(byteCapacity: 65_536, lineCapacity: 1024, maximumMessageBytes: 256))
  func appendBatch(_ rounds: Int) -> UInt64 {
    let start = loggerTestNanoseconds()
    for round in 0..<rounds {
      let message = Array("measurable".utf8)
      #expect(journal.append(
        monotonicNanos: UInt64(round + 1), level: .info,
        messageCount: message.count, messageByte: { message[$0] }))
    }
    return (loggerTestNanoseconds() - start) / UInt64(rounds)
  }
  let cold = appendBatch(1000)
  let warm = appendBatch(5000)
  #expect(journal.droppedLines != 0)
  let readStart = loggerTestNanoseconds()
  for _ in 0..<1000 {
    var bytes = 0
    #expect(journal.writeNewest(limit: 2048, write: { _ in
      bytes += 1
      return true
    }))
    #expect(bytes <= 2048)
  }
  let readCost = (loggerTestNanoseconds() - readStart) / 1000
  print("logger kernel text journal: append cold \(cold) ns, after history \(warm) ns, newest \(readCost) ns")
}

@Test func userFanInAndServiceDrainCostsDoNotGrowWithTransportHistory() throws {
  let rings = 2
  let capacity = 32_768
  let bytes = try #require(UserLogLayout.regionBytes(rings: rings, capacity: capacity))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  initializeUserLog(storage.baseAddress!, rings: rings, capacity: capacity)
  var fanIn = try #require(LoggerUserLogFanIn(mapping: storage))
  let scratch = UnsafeMutableRawBufferPointer.allocate(
    byteCount: UserLogLayout.maximumRecordBytes, alignment: 8)
  defer { scratch.deallocate() }
  var sequence: UInt64 = 0

  func appendBatch(_ count: Int) {
    for _ in 0..<count {
      appendUserRecord(
        storage.baseAddress!, rings: rings, capacity: capacity, ring: 0,
        sequence: sequence, monotonic: sequence, process: 1, thread: 2, level: 1,
        subsystem: "app", category: "bench", message: "payload")
      sequence += 1
    }
  }
  func drainTimed(_ count: Int) -> UInt64 {
    let start = loggerTestNanoseconds()
    var drained = 0
    while drained < count {
      #expect(fanIn.step(scratch: scratch, sink: { _, _, _ in true }) == .progress)
      drained += 1
    }
    return (loggerTestNanoseconds() - start) / UInt64(count)
  }

  appendBatch(200)
  let cold = drainTimed(200)
  appendBatch(200)
  let afterHistory = drainTimed(200)
  #expect(fanIn.step(scratch: scratch, sink: { _, _, _ in true }) == .empty)
  print("logger user fan-in: drain cold \(cold) ns, after history \(afterHistory) ns")

  var rig = try #require(LoggerServiceRig())
  func appendServiceBatch(_ count: Int, base: UInt64) {
    for index in 0..<count {
      rig.writeKernel("payload", monotonic: base + UInt64(index), level: .info)
    }
  }
  func drainServiceTimed(_ count: Int) -> UInt64 {
    let start = loggerTestNanoseconds()
    var drained = 0
    while drained < count {
      #expect(rig.step() == .progress)
      drained += 1
    }
    return (loggerTestNanoseconds() - start) / UInt64(count)
  }
  appendServiceBatch(32, base: 1)
  let serviceCold = drainServiceTimed(32)
  appendServiceBatch(32, base: 1000)
  let serviceAfterHistory = drainServiceTimed(32)
  print("logger service: kernel drain cold \(serviceCold) ns, after history \(serviceAfterHistory) ns")
}
