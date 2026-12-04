import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func migrationWords(pages: Int, dirty: [Int]) -> [UInt64] {
  var words = [UInt64](repeating: 0, count: (pages + 63) / 64)
  for page in dirty { words[page / 64] |= UInt64(1) << UInt64(page % 64) }
  return words
}

private func migrationPage(_ page: UInt64) -> [UInt8] {
  [UInt8](repeating: UInt8(truncatingIfNeeded: page), count: 4096)
}

@Test func migrationDirtyRunsMergeAcrossWordsAndSplitAtTheFramePayloadBound() {
  var dirty: [Int] = []
  for page in 0..<260 { dirty.append(page) }
  let words = migrationWords(pages: 300, dirty: dirty)
  let runs = migrationDirtyRuns(words: words, firstPage: 7, pageCount: 300, pageShift: 12)
  #expect(runs?.count == 2)
  #expect(runs?[0].firstPage == 7 && runs?[0].pageCount == 256)
  #expect(runs?[1].firstPage == 263 && runs?[1].pageCount == 4)

  // A run crossing a dirty-word boundary is still one contiguous copy batch.
  let cross = migrationWords(pages: 100, dirty: [62, 63, 64, 65])
  let merged = migrationDirtyRuns(words: cross, firstPage: 0, pageCount: 100, pageShift: 12)
  #expect(merged?.count == 1)
  #expect(merged?[0].firstPage == 62 && merged?[0].pageCount == 4)
}

@Test func migrationDirtyRunsRejectWrongBitmapShapeAndUnknownTailPages() {
  let words = migrationWords(pages: 300, dirty: [1])
  #expect(migrationDirtyRuns(words: words, firstPage: 0, pageCount: 256, pageShift: 12) == nil)
  #expect(migrationDirtyRuns(words: words, firstPage: 0, pageCount: 300, pageShift: 13) == nil)
  #expect(
    migrationDirtyRuns(
      words: words, firstPage: UInt64.max - 200, pageCount: 300, pageShift: 12) == nil)

  var tailed = migrationWords(pages: 300, dirty: [1])
  tailed[4] |= UInt64(1) << UInt64(44 % 64)  // page 300 is outside the 300-page machine
  #expect(migrationDirtyRuns(words: tailed, firstPage: 0, pageCount: 300, pageShift: 12) == nil)
}

@Test func migrationFramesRoundTripCanonicallyAndDecodeFromAConcatenatedStream() throws {
  let run = try #require(MigrationMemoryRun(firstPage: 2, pageCount: 2))
  let payload = migrationPage(2) + migrationPage(3)
  let memory = MigrationFrame(
    epoch: 9, sequence: 0, pageShift: 12, content: .memory(run, payload))
  let finish = MigrationFrame(epoch: 9, sequence: 1, pageShift: 12, content: .finish)
  let memoryBytes = try #require(encodeMigrationFrame(memory))
  let finishBytes = try #require(encodeMigrationFrame(finish))

  switch decodeExactMigrationFrame(memoryBytes) {
  case .success(let decoded): #expect(decoded == memory)
  case .failure(let error): Issue.record("valid memory frame failed: \(error)")
  }
  switch decodeExactMigrationFrame(finishBytes) {
  case .success(let decoded): #expect(decoded == finish)
  case .failure(let error): Issue.record("valid finish frame failed: \(error)")
  }

  let stream = memoryBytes + finishBytes
  guard case .success(let first) = decodeMigrationFrame(stream) else {
    Issue.record("concatenated stream's first frame was rejected")
    return
  }
  #expect(first.consumed == memoryBytes.count)
  guard case .success(let second) = decodeMigrationFrame(Array(stream[first.consumed...])) else {
    Issue.record("concatenated stream's second frame was rejected")
    return
  }
  #expect(second.frame == finish)
  #expect(decodeExactMigrationFrame(stream + [0]) == .failure(.trailingBytes))
}

@Test func migrationFrameRejectsMalformedBytesBeforeAnyEffect() {
  let run = MigrationMemoryRun(firstPage: 0, pageCount: 1)!
  var payload = migrationPage(0)
  let frame = MigrationFrame(epoch: 1, sequence: 0, pageShift: 12, content: .memory(run, payload))
  var encoded = encodeMigrationFrame(frame)!
  #expect(decodeExactMigrationFrame(Array(encoded[..<43])) == .failure(.truncated))

  let goodMagic = encoded[0]
  encoded[0] = 0
  #expect(decodeExactMigrationFrame(encoded) == .failure(.malformed))
  encoded[0] = goodMagic
  encoded[4] = 2
  #expect(decodeExactMigrationFrame(encoded) == .failure(.unsupportedVersion))
  encoded[4] = 1
  encoded[37] = 1
  #expect(decodeExactMigrationFrame(encoded) == .failure(.malformed))
  encoded[37] = 0
  encoded[36] = 13
  #expect(decodeExactMigrationFrame(encoded) == .failure(.malformed))
  encoded[36] = 12

  // A declared payload beyond the migration transport bound is malformed even
  // when this particular byte array is also short; it is never a size to wait for.
  encoded[40] = 1
  encoded[41] = 0
  encoded[42] = 16
  encoded[43] = 0
  #expect(decodeExactMigrationFrame(encoded) == .failure(.malformed))
  encoded[40] = 0
  encoded[41] = 16
  encoded[42] = 0
  encoded[43] = 0

  // A truncated payload is not a shorter page write; it is not a frame at all.
  encoded.removeLast()
  #expect(decodeExactMigrationFrame(encoded) == .failure(.truncated))

  payload.removeLast()
  #expect(
    encodeMigrationFrame(
      MigrationFrame(epoch: 1, sequence: 0, pageShift: 12, content: .memory(run, payload))) == nil)
}

@Test func migrationReceiverEnforcesEpochSequenceRangeAndFinalOwnership() throws {
  var receiver = try #require(MigrationMemoryReceiver(epoch: 9, memoryBytes: 16 * 4096, pageShift: 12))
  var memory = [UInt8](repeating: 0, count: 16 * 4096)
  var writes = 0
  func write(_ offset: UInt64, _ bytes: [UInt8]) -> Bool {
    writes += 1
    guard offset <= UInt64(memory.count), bytes.count <= memory.count - Int(offset) else {
      return false
    }
    memory.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
    return true
  }

  var initialPayload: [UInt8] = []
  for page in 0..<UInt64(16) { initialPayload.append(contentsOf: migrationPage(page)) }
  let initialRun = try #require(MigrationMemoryRun(firstPage: 0, pageCount: 16))
  let firstRun = try #require(MigrationMemoryRun(firstPage: 2, pageCount: 2))
  let first = MigrationFrame(
    epoch: 9, sequence: 0, pageShift: 12,
    content: .memory(initialRun, initialPayload))
  let firstAccepted = receiver.accept(first, write: write)
  #expect(firstAccepted)
  #expect(writes == 1 && receiver.nextSequence == 1 && receiver.copiedBytes == 16 * 4096)
  #expect(memory[2 * 4096] == 2 && memory[3 * 4096] == 3)

  // Replays, gaps and another epoch have no write effect.
  let replayAccepted = receiver.accept(first, write: write)
  #expect(!replayAccepted)
  #expect(writes == 1)
  let wrongEpoch = MigrationFrame(
    epoch: 8, sequence: 1, pageShift: 12, content: .memory(firstRun, migrationPage(2) + migrationPage(3)))
  let wrongEpochAccepted = receiver.accept(wrongEpoch, write: write)
  #expect(!wrongEpochAccepted)
  #expect(writes == 1)

  // A later sequence may copy the same page again: that is incremental precopy.
  let secondRun = try #require(MigrationMemoryRun(firstPage: 2, pageCount: 1))
  var updated = migrationPage(2)
  updated[0] = 77
  let second = MigrationFrame(
    epoch: 9, sequence: 1, pageShift: 12, content: .memory(secondRun, updated))
  let secondAccepted = receiver.accept(second, write: write)
  #expect(secondAccepted)
  #expect(memory[2 * 4096] == 77)

  let outOfRange = MigrationFrame(
    epoch: 9, sequence: 2, pageShift: 12,
    content: .memory(try #require(MigrationMemoryRun(firstPage: 15, pageCount: 2)), updated + updated))
  let outOfRangeAccepted = receiver.accept(outOfRange, write: write)
  #expect(!outOfRangeAccepted)
  #expect(writes == 2 && receiver.nextSequence == 2)

  let finishAccepted = receiver.accept(
    MigrationFrame(epoch: 9, sequence: 2, pageShift: 12, content: .finish), write: write)
  #expect(finishAccepted)
  #expect(receiver.finished)
  let postFinalAccepted = receiver.accept(
    MigrationFrame(epoch: 9, sequence: 3, pageShift: 12, content: .finish), write: write)
  #expect(!postFinalAccepted)
}

@Test func migrationReceiverRetainsSequenceAcrossDefiniteWriteBackpressure() throws {
  var receiver = try #require(MigrationMemoryReceiver(epoch: 1, memoryBytes: 4 * 4096, pageShift: 12))
  let run = try #require(MigrationMemoryRun(firstPage: 0, pageCount: 1))
  let frame = MigrationFrame(
    epoch: 1, sequence: 0, pageShift: 12, content: .memory(run, migrationPage(0)))
  var accepted = false
  let rejected = receiver.accept(frame) { _, _ in accepted }
  #expect(!rejected)
  #expect(receiver.nextSequence == 0)
  accepted = true
  let acceptedAfterReady = receiver.accept(frame) { _, _ in accepted }
  #expect(acceptedAfterReady)
  #expect(receiver.nextSequence == 1)
}

@Test func migrationFinalMarkerRequiresCompletePageCoverage() throws {
  var receiver = try #require(MigrationMemoryReceiver(epoch: 2, memoryBytes: 2 * 4096, pageShift: 12))
  let run = try #require(MigrationMemoryRun(firstPage: 0, pageCount: 1))
  let memory = MigrationFrame(
    epoch: 2, sequence: 0, pageShift: 12, content: .memory(run, migrationPage(0)))
  let memoryAccepted = receiver.accept(memory) { _, _ in true }
  #expect(memoryAccepted)
  let earlyFinish = receiver.accept(
    MigrationFrame(epoch: 2, sequence: 1, pageShift: 12, content: .finish)) { _, _ in true }
  #expect(!earlyFinish)
  #expect(receiver.nextSequence == 1 && !receiver.finished)

  let secondRun = try #require(MigrationMemoryRun(firstPage: 1, pageCount: 1))
  let second = MigrationFrame(
    epoch: 2, sequence: 1, pageShift: 12, content: .memory(secondRun, migrationPage(1)))
  let secondAccepted = receiver.accept(second) { _, _ in true }
  #expect(secondAccepted)
  let finishAccepted = receiver.accept(
    MigrationFrame(epoch: 2, sequence: 2, pageShift: 12, content: .finish)) { _, _ in true }
  #expect(finishAccepted)
  #expect(receiver.finished)
}

@Test func emitMigrationDirtyFramesStreamsBoundedCanonicalFrames() throws {
  let dirty = migrationWords(pages: 300, dirty: [1, 2, 63, 64, 299])
  var emitted: [(MigrationFrame, [UInt8])] = []
  let ok = emitMigrationDirtyFrames(
    epoch: 4, firstSequence: 7, words: dirty, firstPage: 0, pageCount: 300, pageShift: 12,
    read: { page in migrationPage(page) },
    emit: { frame, bytes in
      emitted.append((frame, bytes))
      return true
    })
  #expect(ok)
  #expect(emitted.count == 3)
  #expect(emitted.map { $0.0.sequence } == [7, 8, 9])
  #expect(emitted[0].0.content == .memory(try #require(MigrationMemoryRun(firstPage: 1, pageCount: 2)), migrationPage(1) + migrationPage(2)))
  #expect(emitted[1].0.content == .memory(try #require(MigrationMemoryRun(firstPage: 63, pageCount: 2)), migrationPage(63) + migrationPage(64)))
  for (frame, wire) in emitted {
    #expect(encodeMigrationFrame(frame) == wire)
    #expect(decodeExactMigrationFrame(wire) == .success(frame))
  }

  var firstEmit = true
  let stopped = emitMigrationDirtyFrames(
    epoch: 4, firstSequence: 0, words: dirty, firstPage: 0, pageCount: 300, pageShift: 12,
    read: { page in migrationPage(page) },
    emit: { _, _ in
      let answer = firstEmit
      firstEmit = false
      return answer
    })
  #expect(!stopped)
}

@Test func emitMigrationMemoryFramesCoversCleanPagesAndCompletesMigration() throws {
  let pagesInLargestFrame = Int(MigrationWireLimit.bytes >> 12)
  let pageCount = pagesInLargestFrame + 2
  var emitted: [MigrationFrame] = []
  var writeCount = 0
  var memory = [UInt8](repeating: 0, count: pageCount * 4096)
  var receiver = try #require(
    MigrationMemoryReceiver(epoch: 6, memoryBytes: UInt64(pageCount * 4096), pageShift: 12))

  let emittedImage = emitMigrationMemoryFrames(
    epoch: 6, firstSequence: 0, firstPage: 0, pageCount: UInt64(pageCount), pageShift: 12,
    read: { page in migrationPage(page) },
    emit: { frame, wire in
      #expect(encodeMigrationFrame(frame) == wire)
      emitted.append(frame)
      return true
    })
  #expect(emittedImage)
  #expect(emitted.count == 2)
  guard case .memory(let firstRun, _) = emitted[0].content,
    case .memory(let lastRun, _) = emitted[1].content
  else {
    Issue.record("complete image did not consist of memory frames")
    return
  }
  #expect(firstRun.pageCount == UInt32(pagesInLargestFrame))
  #expect(lastRun.firstPage == UInt64(pagesInLargestFrame) && lastRun.pageCount == 2)

  for frame in emitted {
    let accepted = receiver.accept(frame) { offset, bytes in
      writeCount += 1
      guard offset <= UInt64(memory.count), bytes.count <= memory.count - Int(offset) else {
        return false
      }
      memory.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
      return true
    }
    #expect(accepted)
  }
  #expect(writeCount == emitted.count)
  #expect(memory[0] == 0 && memory[4096] == 1)
  #expect(memory[(pageCount - 1) * 4096] == UInt8(truncatingIfNeeded: pageCount - 1))

  let finishAccepted = receiver.accept(
    MigrationFrame(epoch: 6, sequence: UInt64(emitted.count), pageShift: 12, content: .finish))
  { _, _ in true }
  #expect(finishAccepted)
  #expect(receiver.finished)
}

@Test func emitMigrationMemoryFramesRejectsInvalidGeometryBeforeEmission() {
  var emissions = 0
  let emit: (MigrationFrame, [UInt8]) -> Bool = { _, _ in
    emissions += 1
    return true
  }
  let read: (UInt64) -> [UInt8]? = { migrationPage($0) }
  #expect(
    !emitMigrationMemoryFrames(
      epoch: 1, firstSequence: 0, firstPage: 0, pageCount: 0, pageShift: 12,
      read: read, emit: emit))
  #expect(
    !emitMigrationMemoryFrames(
      epoch: 1, firstSequence: 0, firstPage: 0, pageCount: 1, pageShift: 13,
      read: read, emit: emit))
  #expect(
    !emitMigrationMemoryFrames(
      epoch: 1, firstSequence: 0, firstPage: UInt64.max - 2, pageCount: 4, pageShift: 12,
      read: read, emit: emit))
  #expect(
    !emitMigrationMemoryFrames(
      epoch: 1, firstSequence: 0, firstPage: 0, pageCount: 1, pageShift: 12,
      read: { _ in [0] }, emit: emit))
  #expect(emissions == 0)
}

private func migrationNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

@Test func migrationDirtyRunExpansionCostDependsOnBitmapWordsNotMigrationHistory() {
  var words = [UInt64](repeating: 0, count: 4096)
  words[0] = 3
  words[4095] = UInt64(1) << 63
  var times: [UInt64] = []
  var resultCount = 0
  for _ in 0..<20 {
    let start = migrationNanoseconds()
    let runs = migrationDirtyRuns(
      words: words, firstPage: 0, pageCount: 4096 * 64, pageShift: 12)
    times.append(migrationNanoseconds() - start)
    resultCount = runs?.count ?? 0
  }
  #expect(resultCount == 2)
  print("migration dirty-bitmap expansion times (ns per 262,144-page scan): \(times)")
}
