import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func transportKey() -> MigrationAuthenticationKey {
  MigrationAuthenticationKey([UInt8](repeating: 0x5a, count: 32))!
}

private func transportPage(_ page: UInt64) -> [UInt8] {
  [UInt8](repeating: UInt8(truncatingIfNeeded: page &+ 1), count: 4096)
}

private func transportNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

@Test func authenticatedMemoryTransportMovesACompleteImageAcrossOneConcatenatedStream() throws {
  let key = transportKey()
  var envelopes: [[UInt8]] = []
  let emitted = emitAuthenticatedMigrationMemoryFrames(
    epoch: 12, firstSequence: 0, firstPage: 0, pageCount: 2, pageShift: 12, key: key,
    read: { page in transportPage(page) },
    emit: { frame, envelope in
      #expect(frame.sequence == UInt64(envelopes.count))
      envelopes.append(envelope)
      return true
    })
  #expect(emitted)
  #expect(envelopes.count == 1)

  let finish = MigrationFrame(epoch: 12, sequence: 1, pageShift: 12, content: .finish)
  envelopes.append(try #require(sealAuthenticatedMigrationMemoryFrame(key: key, frame: finish)))
  let stream = envelopes.reduce(into: [UInt8]()) { $0.append(contentsOf: $1) }

  var receiver = try #require(
    MigrationMemoryReceiver(epoch: 12, memoryBytes: 2 * 4096, pageShift: 12))
  var destination = [UInt8](repeating: 0, count: 2 * 4096)
  var writes = 0
  var position = 0
  while position < stream.count {
    switch acceptAuthenticatedMigrationMemoryEnvelope(
      key: key, bytes: Array(stream[position...]), receiver: &receiver,
      write: { offset, bytes in
        writes += 1
        guard offset <= UInt64(destination.count),
          bytes.count <= destination.count - Int(offset)
        else { return false }
        destination.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
        return true
      })
    {
    case .success(let consumed):
      #expect(consumed > 0)
      position += consumed
    case .failure(let error):
      Issue.record("authenticated memory stream was rejected: \(error)")
      return
    }
  }

  #expect(position == stream.count)
  #expect(writes == 1)
  #expect(receiver.finished)
  #expect(Array(destination[0..<4096]) == transportPage(0))
  #expect(Array(destination[4096..<8192]) == transportPage(1))
}

@Test func authenticatedMemoryTransportLeavesBackpressuredSequenceForRetransmission() throws {
  let key = transportKey()
  let run = try #require(MigrationMemoryRun(firstPage: 0, pageCount: 1))
  let frame = MigrationFrame(
    epoch: 3, sequence: 0, pageShift: 12, content: .memory(run, transportPage(0)))
  let envelope = try #require(sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame))
  var receiver = try #require(
    MigrationMemoryReceiver(epoch: 3, memoryBytes: 4096, pageShift: 12))

  var ready = false
  var writes = 0
  func write(_: UInt64, _: [UInt8]) -> Bool {
    writes += 1
    return ready
  }

  #expect(
    acceptAuthenticatedMigrationMemoryEnvelope(
      key: key, bytes: envelope, receiver: &receiver, write: write)
      == .failure(.receiverRejected))
  #expect(receiver.nextSequence == 0 && writes == 1)

  ready = true
  switch acceptAuthenticatedMigrationMemoryEnvelope(
    key: key, bytes: envelope, receiver: &receiver, write: write)
  {
  case .success(let consumed): #expect(consumed == envelope.count)
  case .failure(let error): Issue.record("retransmitted frame was rejected: \(error)")
  }
  #expect(receiver.nextSequence == 1 && writes == 2)

  // Exactly the same authenticated bytes remain a replay after acceptance.
  // Authentication succeeds, but no second memory effect or sequence advance
  // can occur.
  #expect(
    acceptAuthenticatedMigrationMemoryEnvelope(
      key: key, bytes: envelope, receiver: &receiver, write: write)
      == .failure(.receiverRejected))
  #expect(receiver.nextSequence == 1 && writes == 2)
}

@Test func authenticatedMemoryTransportAuthenticatesBeforeAnyWrite() throws {
  let key = transportKey()
  let run = try #require(MigrationMemoryRun(firstPage: 0, pageCount: 1))
  let frame = MigrationFrame(
    epoch: 5, sequence: 0, pageShift: 12, content: .memory(run, transportPage(0)))
  var envelope = try #require(sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame))
  envelope[envelope.count - 1] ^= 1
  var receiver = try #require(
    MigrationMemoryReceiver(epoch: 5, memoryBytes: 4096, pageShift: 12))
  var writes = 0

  #expect(
    acceptAuthenticatedMigrationMemoryEnvelope(
      key: key, bytes: envelope, receiver: &receiver,
      write: { _, _ in
        writes += 1
        return true
      }) == .failure(.envelope(.authenticationFailed)))
  #expect(writes == 0 && receiver.nextSequence == 0)
}

@Test func authenticatedStateTransportMovesEveryOwnerExactlyOnce() throws {
  let key = transportKey()
  var envelopes: [[UInt8]] = []
  let emitted = emitAuthenticatedMigrationStateFrames(
    epoch: 14, firstSequence: 0, cpuCount: 2, requiredDevices: 0b0101, key: key,
    cpuState: { index in [UInt8(index + 1), 0xaa] },
    deviceState: { index in index == 0 ? [] : [0xbb, UInt8(index)] },
    emit: { _, envelope in
      envelopes.append(envelope)
      return true
    })
  #expect(emitted)
  #expect(envelopes.count == 5)

  var receiver = try #require(
    MigrationStateReceiver(epoch: 14, cpuCount: 2, requiredDevices: 0b0101))
  var applied: [MigrationStateFrameContent] = []
  let stream = envelopes.reduce(into: [UInt8]()) { $0.append(contentsOf: $1) }
  var position = 0
  while position < stream.count {
    switch acceptAuthenticatedMigrationStateEnvelope(
      key: key, bytes: Array(stream[position...]), receiver: &receiver,
      apply: { content in
        applied.append(content)
        return true
      })
    {
    case .success(let consumed): position += consumed
    case .failure(let error):
      Issue.record("authenticated state stream was rejected: \(error)")
      return
    }
  }

  #expect(position == stream.count)
  #expect(receiver.finished)
  #expect(
    applied == [
      .cpu(index: 0, payload: [1, 0xaa]),
      .cpu(index: 1, payload: [2, 0xaa]),
      .device(index: 0, payload: []),
      .device(index: 2, payload: [0xbb, 2]),
      .finish,
    ])
}

@Test func authenticatedStateTransportLeavesBackpressuredSequenceForRetransmission() throws {
  let key = transportKey()
  let frame = MigrationStateFrame(
    epoch: 16, sequence: 0, content: .cpu(index: 0, payload: [0xcc]))
  let envelope = try #require(sealAuthenticatedMigrationStateFrame(key: key, frame: frame))
  var receiver = try #require(
    MigrationStateReceiver(epoch: 16, cpuCount: 1, requiredDevices: 0))
  var ready = false
  var attempts = 0
  func apply(_: MigrationStateFrameContent) -> Bool {
    attempts += 1
    return ready
  }

  #expect(
    acceptAuthenticatedMigrationStateEnvelope(
      key: key, bytes: envelope, receiver: &receiver, apply: apply)
      == .failure(.receiverRejected))
  #expect(receiver.nextSequence == 0 && attempts == 1)

  ready = true
  switch acceptAuthenticatedMigrationStateEnvelope(
    key: key, bytes: envelope, receiver: &receiver, apply: apply)
  {
  case .success(let consumed): #expect(consumed == envelope.count)
  case .failure(let error): Issue.record("retransmitted state frame was rejected: \(error)")
  }
  #expect(receiver.nextSequence == 1 && attempts == 2)
}

@Test func authenticatedDirtyTransportPreservesResumeSequenceAndFrameFacts() throws {
  let key = transportKey()
  var words = [UInt64](repeating: 0, count: 1)
  words[0] = 0b10011
  var frames: [MigrationFrame] = []
  var envelopes: [[UInt8]] = []
  let emitted = emitAuthenticatedMigrationDirtyFrames(
    epoch: 18, firstSequence: 7, words: words, firstPage: 0, pageCount: 8,
    pageShift: 12, key: key,
    read: { page in transportPage(page) },
    emit: { frame, envelope in
      frames.append(frame)
      envelopes.append(envelope)
      return true
    })
  #expect(emitted)
  #expect(frames.map(\.sequence) == [7, 8])

  for (frame, envelope) in zip(frames, envelopes) {
    switch openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: envelope) {
    case .success(let decoded): #expect(decoded == frame)
    case .failure(let error): Issue.record("dirty envelope did not authenticate: \(error)")
    }
  }
  guard case .memory(let firstRun, _) = frames[0].content,
    case .memory(let secondRun, _) = frames[1].content
  else {
    Issue.record("dirty emission did not produce memory frames")
    return
  }
  #expect(firstRun.firstPage == 0 && firstRun.pageCount == 2)
  #expect(secondRun.firstPage == 4 && secondRun.pageCount == 1)
}

@Test func authenticatedEnvelopeAssemblerReassemblesArbitraryChunkBoundaries() throws {
  let key = transportKey()
  let cpu = MigrationStateFrame(epoch: 9, sequence: 0, content: .cpu(index: 0, payload: [0xaa]))
  let finish = MigrationStateFrame(epoch: 9, sequence: 1, content: .finish)
  let envelopes = [
    try #require(sealAuthenticatedMigrationStateFrame(key: key, frame: cpu)),
    try #require(sealAuthenticatedMigrationStateFrame(key: key, frame: finish)),
  ]
  let stream = envelopes.reduce(into: [UInt8]()) { $0.append(contentsOf: $1) }
  var assembler = MigrationAuthenticatedEnvelopeAssembler(stream: .stoppedState)
  var framed: [[UInt8]] = []
  var position = 0
  var chunkSize = 1

  while position < stream.count {
    let end = min(stream.count, position + chunkSize)
    switch assembler.append(Array(stream[position..<end])) {
    case .success(let completed): framed.append(contentsOf: completed)
    case .failure(let error):
      Issue.record("valid stream was rejected while reassembling: \(error)")
      return
    }
    position = end
    // Uneven non-aligned sizes cross header, payload, tag and envelope
    // boundaries without prescribing the host transport's write sizes.
    chunkSize = chunkSize % 53 + 17
  }

  #expect(framed == envelopes)
  #expect(assembler.bufferedBytes == 0)
  #expect(assembler.completedEnvelopes == 2)
  var finished = false
  if case .success = assembler.finish() { finished = true }
  #expect(finished)

  var receiver = try #require(MigrationStateReceiver(epoch: 9, cpuCount: 1, requiredDevices: 0))
  var applied: [MigrationStateFrameContent] = []
  for envelope in framed {
    switch acceptAuthenticatedMigrationStateEnvelope(
      key: key, bytes: envelope, receiver: &receiver,
      apply: { content in
        applied.append(content)
        return true
      })
    {
    case .success(let consumed): #expect(consumed == envelope.count)
    case .failure(let error):
      Issue.record("reassembled envelope was rejected: \(error)")
      return
    }
  }
  #expect(receiver.finished)
  #expect(applied == [.cpu(index: 0, payload: [0xaa]), .finish])
}

@Test func authenticatedEnvelopeDemultiplexerCarriesBothStreamsOnOneByteStream() throws {
  let key = transportKey()
  let run = try #require(MigrationMemoryRun(firstPage: 0, pageCount: 1))
  let memoryFrame = MigrationFrame(
    epoch: 31, sequence: 0, pageShift: 12, content: .memory(run, transportPage(0)))
  let memoryFinish = MigrationFrame(epoch: 31, sequence: 1, pageShift: 12, content: .finish)
  let cpu = MigrationStateFrame(epoch: 31, sequence: 0, content: .cpu(index: 0, payload: [0xaa]))
  let stateFinish = MigrationStateFrame(epoch: 31, sequence: 1, content: .finish)
  let envelopes = [
    try #require(sealAuthenticatedMigrationMemoryFrame(key: key, frame: memoryFrame)),
    try #require(sealAuthenticatedMigrationStateFrame(key: key, frame: cpu)),
    try #require(sealAuthenticatedMigrationMemoryFrame(key: key, frame: memoryFinish)),
    try #require(sealAuthenticatedMigrationStateFrame(key: key, frame: stateFinish)),
  ]
  let stream = envelopes.reduce(into: [UInt8]()) { $0.append(contentsOf: $1) }

  var demultiplexer = MigrationAuthenticatedEnvelopeDemultiplexer()
  var framed: [MigrationAuthenticatedFramedEnvelope] = []
  var position = 0
  var chunkSize = 7
  while position < stream.count {
    let end = min(stream.count, position + chunkSize)
    switch demultiplexer.append(Array(stream[position..<end])) {
    case .success(let complete): framed.append(contentsOf: complete)
    case .failure(let error):
      Issue.record("valid interleaved stream was rejected: \(error)")
      return
    }
    position = end
    chunkSize = chunkSize % 61 + 19
  }
  #expect(framed.map(\.stream) == [.memory, .stoppedState, .memory, .stoppedState])
  #expect(framed.map(\.bytes) == envelopes)
  #expect(demultiplexer.bufferedBytes == 0 && demultiplexer.completedEnvelopes == 4)
  var finished = false
  if case .success = demultiplexer.finish() { finished = true }
  #expect(finished)

  var memoryReceiver = try #require(
    MigrationMemoryReceiver(epoch: 31, memoryBytes: 4096, pageShift: 12))
  var stateReceiver = try #require(
    MigrationStateReceiver(epoch: 31, cpuCount: 1, requiredDevices: 0))
  var destination = [UInt8](repeating: 0, count: 4096)
  var applied: [MigrationStateFrameContent] = []
  for envelope in framed {
    switch envelope.stream {
    case .memory:
      switch acceptAuthenticatedMigrationMemoryEnvelope(
        key: key, bytes: envelope.bytes, receiver: &memoryReceiver,
        write: { offset, bytes in
          guard offset == 0, bytes.count == destination.count else { return false }
          destination.replaceSubrange(0..<destination.count, with: bytes)
          return true
        })
      {
      case .success(let consumed): #expect(consumed == envelope.bytes.count)
      case .failure(let error):
        Issue.record("interleaved memory envelope was rejected: \(error)")
        return
      }
    case .stoppedState:
      switch acceptAuthenticatedMigrationStateEnvelope(
        key: key, bytes: envelope.bytes, receiver: &stateReceiver,
        apply: { content in
          applied.append(content)
          return true
        })
      {
      case .success(let consumed): #expect(consumed == envelope.bytes.count)
      case .failure(let error):
        Issue.record("interleaved state envelope was rejected: \(error)")
        return
      }
    case .control, .storage:
      // Neither stream is part of this exchange; the demultiplexer frames
      // every stream, and this test's stream carries only memory and machine
      // state.
      Issue.record("unexpected control or storage envelope in a memory/state stream")
      return
    }
  }
  #expect(memoryReceiver.finished && stateReceiver.finished)
  #expect(destination == transportPage(0))
  #expect(applied == [.cpu(index: 0, payload: [0xaa]), .finish])
}

@Test func authenticatedEnvelopeDemultiplexerFailsClosedOnDirectionAndUnknownStream() throws {
  let key = transportKey()
  let frame = MigrationStateFrame(epoch: 32, sequence: 0, content: .finish)
  let envelope = try #require(sealAuthenticatedMigrationStateFrame(key: key, frame: frame))

  var reversed = envelope
  reversed[8] = UInt8(MigrationAuthenticationDirection.destinationToSource.rawValue)
  var wrongDirection = MigrationAuthenticatedEnvelopeDemultiplexer()
  #expect(wrongDirection.append(reversed) == .failure(.wrongDirection))
  #expect(wrongDirection.append(envelope) == .failure(.wrongDirection))

  var unknown = envelope
  unknown[6] = 99
  var demultiplexer = MigrationAuthenticatedEnvelopeDemultiplexer()
  #expect(demultiplexer.append(unknown) == .failure(.wrongStream))
  #expect(demultiplexer.append(envelope) == .failure(.wrongStream))
}

/// Demultiplexing one fixed-size envelope is constant work no matter how much
/// interleaved migration traffic preceded it.
@Test func authenticatedEnvelopeDemultiplexCostDoesNotGrowWithStreamHistory() throws {
  let key = transportKey()
  let frame = MigrationStateFrame(
    epoch: 33, sequence: 0, content: .cpu(index: 0, payload: [1, 2, 3]))
  let envelope = try #require(sealAuthenticatedMigrationStateFrame(key: key, frame: frame))
  let iterations = 2_000
  let batch = 200
  var batchTimes: [UInt64] = []
  var completed = 0
  var demultiplexer = MigrationAuthenticatedEnvelopeDemultiplexer()
  var start = transportNanoseconds()

  for iteration in 0..<iterations {
    let split = envelope.count / 2
    guard case .success(let first) = demultiplexer.append(Array(envelope[..<split])),
      case .success(let second) = demultiplexer.append(Array(envelope[split...]))
    else { continue }
    completed += first.count + second.count
    if (iteration + 1) % batch == 0 {
      let end = transportNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(completed == iterations)
  #expect(demultiplexer.bufferedBytes == 0)
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].min() ?? 0
  let late = batchTimes[halves...].min() ?? 0
  print("authenticated envelope demultiplex batch times (ns per \(batch)): \(batchTimes)")
  #expect(late <= max(early * 2, 1_000_000))
}

@Test func authenticatedEnvelopeAssemblerFailsClosedOnGrammarAndTruncation() throws {
  let key = transportKey()
  let frame = MigrationStateFrame(epoch: 4, sequence: 0, content: .finish)
  let envelope = try #require(sealAuthenticatedMigrationStateFrame(key: key, frame: frame))

  var wrongStream = envelope
  wrongStream[6] = UInt8(MigrationAuthenticatedStream.memory.rawValue)
  var assembler = MigrationAuthenticatedEnvelopeAssembler(stream: .stoppedState)
  #expect(assembler.append(wrongStream) == .failure(.wrongStream))
  // There is no resynchronization position in a byte stream after fixed
  // grammar is violated; later bytes cannot reinterpret the failure.
  #expect(assembler.append(envelope) == .failure(.wrongStream))

  var oversized = envelope
  let tooLarge = UInt64(MigrationAuthenticationLimit.frameBytes) + 1
  for index in 0..<4 {
    oversized[28 + index] = UInt8(truncatingIfNeeded: tooLarge >> UInt64(index * 8))
  }
  var bounded = MigrationAuthenticatedEnvelopeAssembler(stream: .stoppedState)
  #expect(bounded.append(oversized) == .failure(.malformed))

  var truncated = MigrationAuthenticatedEnvelopeAssembler(stream: .stoppedState)
  #expect(truncated.append(Array(envelope[..<10])) == .success([]))
  #expect(truncated.bufferedBytes == 10)
  var truncationFailures = 0
  if case .failure(.truncated) = truncated.finish() { truncationFailures += 1 }
  if case .failure(.truncated) = truncated.finish() { truncationFailures += 1 }
  #expect(truncationFailures == 2)
}

/// Framing one fixed-size envelope is constant work no matter how much
/// migration traffic preceded it, including when each envelope arrives in two
/// arbitrary transport chunks.
@Test func authenticatedEnvelopeAssemblyCostDoesNotGrowWithStreamHistory() throws {
  let key = transportKey()
  let frame = MigrationStateFrame(
    epoch: 22, sequence: 0, content: .cpu(index: 0, payload: [1, 2, 3]))
  let envelope = try #require(sealAuthenticatedMigrationStateFrame(key: key, frame: frame))
  let iterations = 2_000
  let batch = 200
  var batchTimes: [UInt64] = []
  var completed = 0
  var assembler = MigrationAuthenticatedEnvelopeAssembler(stream: .stoppedState)
  var start = transportNanoseconds()

  for iteration in 0..<iterations {
    let split = envelope.count / 2
    guard case .success(let first) = assembler.append(Array(envelope[..<split])),
      case .success(let second) = assembler.append(Array(envelope[split...]))
    else { continue }
    completed += first.count + second.count
    if (iteration + 1) % batch == 0 {
      let end = transportNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(completed == iterations)
  #expect(assembler.bufferedBytes == 0)
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].min() ?? 0
  let late = batchTimes[halves...].min() ?? 0
  print("authenticated envelope assembly batch times (ns per \(batch)): \(batchTimes)")
  #expect(late <= max(early * 2, 1_000_000))
}

/// The integrated seal/open/receiver path does fixed work for one fixed-size
/// frame. Accepting more migration history must not make the next frame more
/// expensive, even when a page is legitimately dirtied and redelivered.
@Test func authenticatedMigrationTransportCostDoesNotGrowWithFrameHistory() throws {
  let key = transportKey()
  var receiver = try #require(
    MigrationMemoryReceiver(epoch: 21, memoryBytes: 4096, pageShift: 12))
  var destination = [UInt8](repeating: 0, count: 4096)
  let payload = transportPage(0)
  let run = try #require(MigrationMemoryRun(firstPage: 0, pageCount: 1))
  let iterations = 1_000
  let batch = 100
  var batchTimes: [UInt64] = []
  var accepted = 0
  var start = transportNanoseconds()

  for iteration in 0..<iterations {
    let frame = MigrationFrame(
      epoch: 21, sequence: UInt64(iteration), pageShift: 12,
      content: .memory(run, payload))
    guard let envelope = sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame),
      case .success = acceptAuthenticatedMigrationMemoryEnvelope(
        key: key, bytes: envelope, receiver: &receiver,
        write: { offset, bytes in
          guard offset == 0, bytes.count == destination.count else { return false }
          destination.replaceSubrange(0..<destination.count, with: bytes)
          return true
        })
    else { continue }
    accepted += 1
    if (iteration + 1) % batch == 0 {
      let end = transportNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(accepted == iterations)
  let halves = batchTimes.count / 2
  // Minima are the scaling evidence under a shared CI host: interference can
  // only add time to a batch, so compare the least-interfered early and late
  // fixed-size operations rather than treating scheduler noise as crypto cost.
  let early = batchTimes[..<halves].min() ?? 0
  let late = batchTimes[halves...].min() ?? 0
  print("authenticated migration transport batch times (ns per \(batch)): \(batchTimes)")
  #expect(late <= max(early * 2, 2_000_000))
}
