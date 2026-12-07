import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import Testing
import TarwinTrace

// Performance sessions (Tarwin.md section 28.3) through the kernel's own
// provider for the four calls, its session objects and its counter
// scheduling, on each instruction set's calling convention. See
// SessionKernel.swift for what is the kernel's and what stands in for a
// machine.

private func onEveryISA(
  _ body: (inout LibTessera<SessionGate>, SessionKernel, CallISA) throws -> Void
) rethrows {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let kernel = SessionKernel()
    var tessera = LibTessera(gate: SessionGate(isa: isa, kernel: kernel, process: kernel.caller))
    try body(&tessera, kernel, isa)
  }
}

private struct HalfSamplingGate: NativeGate {
  let isa = CallISA.aarch64
  var second: UInt64 = 0
  var closes = 0
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    if number == TarwinCall.handleClose { closes += 1 }
    if number == TarwinCall.performanceSessionCreate {
      return CallResult(first: 1, second: second)
    }
    return CallResult()
  }
}

private func code(_ body: () throws -> Void) -> ErrorCode? {
  do {
    try body()
    return nil
  } catch let error as TesseraError {
    return error.code
  } catch {
    return .internal
  }
}

@Suite struct PerformanceSessionKernelTests {
  @Test func aProcessSessionCountsItsProcessWhileStarted() throws {
    try onEveryISA { tessera, kernel, _ in
      let process = kernel.processHandle()
      let session = try tessera.performanceSessionCreate(
        scope: .process, target: Handle(raw: process.handle))
      #expect(try tessera.performanceSessionRead(session) == 0)

      kernel.switched(thread: 900, process: process.koid)
      kernel.run(50)
      #expect(try tessera.performanceSessionRead(session) == 0)

      try tessera.performanceSessionStart(session, CounterSelection(event: .instructions))
      kernel.run(1_000)
      #expect(try tessera.performanceSessionRead(session) == 1_000)
      // Kernel time is not the owner's to count.
      kernel.run(400, kernel: true)
      #expect(try tessera.performanceSessionRead(session) == 1_000)
      // Another process on the CPU is not counted.
      kernel.switched(thread: 901, process: process.koid + 1_000)
      kernel.run(5_000)
      kernel.switched(thread: 900, process: process.koid)
      kernel.run(24)
      #expect(try tessera.performanceSessionRead(session) == 1_024)

      try tessera.performanceSessionStop(session)
      kernel.run(77)
      #expect(try tessera.performanceSessionRead(session) == 1_024)
      // Started again, it adds to the same total.
      try tessera.performanceSessionStart(session, CounterSelection(event: .instructions))
      kernel.run(6)
      #expect(try tessera.performanceSessionRead(session) == 1_030)
    }
  }

  @Test func aThreadSessionCountsOnlyItsThread() throws {
    try onEveryISA { tessera, kernel, _ in
      let thread = kernel.thread()
      let session = try tessera.performanceSessionCreate(
        scope: .thread, target: Handle(raw: thread.handle))
      try tessera.performanceSessionStart(session, CounterSelection(event: .cycles))
      kernel.switched(thread: thread.koid, process: 40)
      kernel.run(300)
      kernel.switched(thread: thread.koid + 1_000, process: 40)
      kernel.run(900)
      #expect(try tessera.performanceSessionRead(session) == 300)
    }
  }

  @Test func aProcessSessionCountsOnEveryCpuAndAStopCollectsThem() throws {
    try onEveryISA { tessera, kernel, _ in
      let process = kernel.processHandle()
      let session = try tessera.performanceSessionCreate(
        scope: .process, target: Handle(raw: process.handle))
      try tessera.performanceSessionStart(session, CounterSelection(event: .instructions))
      kernel.switched(thread: 501, process: process.koid, on: 0)
      kernel.switched(thread: 502, process: process.koid, on: 1)
      kernel.tick()
      kernel.run(40, on: 0)
      kernel.run(60, on: 1)
      // The stop is answered once the other CPU has handed in its count.
      try tessera.performanceSessionStop(session)
      #expect(try tessera.performanceSessionRead(session) == 100)
      #expect(kernel.claimedCounters == 0)
    }
  }

  @Test func theScopeMustMatchTheTargetAndAProcessMustBeTheCallersToManage() throws {
    try onEveryISA { tessera, kernel, _ in
      let own = kernel.processHandle()
      let watched = kernel.processHandle(kernel.launch(), manage: false)
      let before = kernel.entries
      #expect(
        code {
          _ = try tessera.performanceSessionCreate(
            scope: .process, target: Handle(raw: watched.handle))
        } == .accessDenied)
      #expect(
        code {
          _ = try tessera.performanceSessionCreate(scope: .thread, target: Handle(raw: own.handle))
        } == .wrongType)
      #expect(
        code {
          _ = try tessera.performanceSessionCreate(scope: .process, target: Handle(raw: 0x7777))
        } == .invalidHandle)
      #expect(kernel.entries == before + 3)
      // The owner entry point never asks for the whole machine.
      #expect(
        code {
          _ = try tessera.performanceSessionCreate(scope: .system, target: Handle(raw: own.handle))
        } == .invalidArgument)
      #expect(kernel.entries == before + 3)
      #expect(kernel.sessionCount == 0)
    }
  }

  @Test func aSystemSessionNeedsTheDebugResourceAndCountsTheKernelToo() throws {
    try onEveryISA { tessera, kernel, _ in
      let debug = kernel.debugResource()
      func refusal(_ handle: UInt64) -> ErrorCode? {
        code { _ = try tessera.performanceSessionCreateSystem(debug: Handle(raw: handle)) }
      }
      #expect(refusal(kernel.probeResource()) == .accessDenied)
      #expect(refusal(kernel.counterfeitResource()) == .accessDenied)
      // The Debug resource held without the right to look at it.
      #expect(refusal(kernel.debugResource(rights: Rights.transfer.rawValue)) == .accessDenied)
      #expect(refusal(kernel.thread().handle) == .wrongType)
      #expect(kernel.sessionCount == 0)

      let session = try tessera.performanceSessionCreateSystem(debug: Handle(raw: debug))
      try tessera.performanceSessionStart(
        session, CounterSelection(event: .cacheMisses, user: true, kernel: true))
      kernel.tick()
      kernel.switched(thread: 1, process: 2)
      kernel.run(10)
      kernel.run(5, kernel: true)
      kernel.switched(thread: 3, process: 4)
      kernel.run(7)
      #expect(try tessera.performanceSessionRead(session) == 22)

      // An owner's session cannot count the kernel, and the refusal leaves
      // it startable.
      let own = kernel.processHandle()
      let mine = try tessera.performanceSessionCreate(
        scope: .process, target: Handle(raw: own.handle))
      let running = kernel.runningCounters
      #expect(
        code {
          try tessera.performanceSessionStart(
            mine, CounterSelection(event: .cycles, user: true, kernel: true))
        } == .accessDenied)
      #expect(kernel.runningCounters == running)
      try tessera.performanceSessionStart(mine, CounterSelection(event: .cycles))
    }
  }

  @Test func aSelectionNoSessionCanCountIsRefusedBeforeTheKernel() throws {
    try onEveryISA { tessera, kernel, _ in
      let own = kernel.processHandle()
      let session = try tessera.performanceSessionCreate(
        scope: .process, target: Handle(raw: own.handle))
      kernel.switched(thread: 1, process: own.koid)
      let before = kernel.entries
      #expect(
        code {
          try tessera.performanceSessionStart(
            session, CounterSelection(event: .cycles, user: false, kernel: false))
        } == .invalidArgument)
      #expect(
        code {
          try tessera.performanceSessionStart(session, CounterSelection(event: .cycles, raw: 0x11))
        } == .invalidArgument)
      #expect(kernel.entries == before)
      // The kernel's own limits on a period are the kernel's to refuse.
      #expect(
        code {
          try tessera.performanceSessionStart(session, CounterSelection(event: .cycles, period: 3))
        } == .invalidArgument)
      #expect(kernel.entries == before + 1 && kernel.runningCounters == 0)

      // A raw event reaches the unit with its number.
      try tessera.performanceSessionStart(session, CounterSelection(event: .raw, raw: 0x1c2))
      #expect(kernel.rawEvents == [0x1c2])
    }
  }

  @Test func startingTwiceOrStoppingAStoppedSessionIsRefused() throws {
    try onEveryISA { tessera, kernel, _ in
      let own = kernel.processHandle()
      let session = try tessera.performanceSessionCreate(
        scope: .process, target: Handle(raw: own.handle))
      kernel.switched(thread: 1, process: own.koid)
      #expect(code { try tessera.performanceSessionStop(session) } == .badState)
      try tessera.performanceSessionStart(session, CounterSelection(event: .branches))
      #expect(
        code { try tessera.performanceSessionStart(session, CounterSelection(event: .branches)) }
          == .badState)
      #expect(kernel.runningCounters == 1)
      try tessera.performanceSessionStop(session)
      #expect(code { try tessera.performanceSessionStop(session) } == .badState)
      // A handle of another type is not a session.
      #expect(
        code { _ = try tessera.performanceSessionRead(Handle(raw: own.handle)) } == .wrongType)
    }
  }

  @Test func readingNeedsReadAndStartingAndStoppingNeedWrite() throws {
    try onEveryISA { tessera, kernel, _ in
      let own = kernel.processHandle()
      let session = try tessera.performanceSessionCreate(
        scope: .process, target: Handle(raw: own.handle))
      let reader = try tessera.handleDuplicate(session, rights: .read)
      let writer = try tessera.handleDuplicate(session, rights: .write)
      kernel.switched(thread: 1, process: own.koid)
      let selection = CounterSelection(event: .instructions)
      #expect(code { try tessera.performanceSessionStart(reader, selection) } == .accessDenied)
      try tessera.performanceSessionStart(writer, selection)
      kernel.run(9)
      #expect(code { _ = try tessera.performanceSessionRead(writer) } == .accessDenied)
      #expect(try tessera.performanceSessionRead(reader) == 9)
      #expect(code { try tessera.performanceSessionStop(reader) } == .accessDenied)
      try tessera.performanceSessionStop(writer)
    }
  }

  @Test func closingTheLastHandleFreesTheCounter() throws {
    try onEveryISA { tessera, kernel, _ in
      let own = kernel.processHandle()
      kernel.switched(thread: 1, process: own.koid)
      let session = try tessera.performanceSessionCreate(
        scope: .process, target: Handle(raw: own.handle))
      try tessera.performanceSessionStart(session, CounterSelection(event: .branchMisses))
      let second = try tessera.handleDuplicate(session, rights: .same)
      #expect(kernel.runningCounters == 1)
      try tessera.handleClose(session)
      kernel.run(12)
      #expect(kernel.runningCounters == 1)
      #expect(try tessera.performanceSessionRead(second) == 12)
      try tessera.handleClose(second)
      #expect(kernel.runningCounters == 0 && kernel.sessionCount == 0)
      #expect(code { _ = try tessera.performanceSessionRead(second) } == .invalidHandle)
    }
  }

  @Test func aSessionSentToAnotherProcessIsRefusedThereAndEndsWithItsLastHandle() throws {
    try onEveryISA { tessera, kernel, isa in
      let own = kernel.processHandle()
      kernel.switched(thread: 1, process: own.koid)
      let session = try tessera.performanceSessionCreate(
        scope: .process, target: Handle(raw: own.handle))
      try tessera.performanceSessionStart(session, CounterSelection(event: .cycles))
      kernel.run(5)

      let other = kernel.launch()
      var theirs = LibTessera(gate: SessionGate(isa: isa, kernel: kernel, process: other))
      let received = Handle(raw: kernel.transfer(session.raw, from: kernel.caller, to: other))
      #expect(code { _ = try theirs.performanceSessionRead(received) } == .accessDenied)
      #expect(code { try theirs.performanceSessionStop(received) } == .accessDenied)
      #expect(try tessera.performanceSessionRead(session) == 5)

      // The receiver's handle keeps the session counting after its creator
      // closed; the last close ends it.
      try tessera.handleClose(session)
      #expect(kernel.runningCounters == 1 && kernel.sessionCount == 1)
      try theirs.handleClose(received)
      #expect(kernel.runningCounters == 0 && kernel.sessionCount == 0)
    }
  }

  @Test func aFullSessionPoolRefusesUntilAClosedSessionIsReclaimed() throws {
    try onEveryISA { tessera, kernel, _ in
      let own = Handle(raw: kernel.processHandle().handle)
      var sessions: [Handle] = []
      while let session = try? tessera.performanceSessionCreate(scope: .process, target: own) {
        sessions.append(session)
        guard sessions.count < 64 else { break }
      }
      #expect(sessions.count == kernel.sessionCount && sessions.count < 64)
      #expect(
        code { _ = try tessera.performanceSessionCreate(scope: .process, target: own) }
          == .tooManyHandles)
      // The refused creation left no handle behind: every session is still
      // usable and one more close makes room for exactly one.
      for session in sessions { #expect(try tessera.performanceSessionRead(session) == 0) }
      try tessera.handleClose(sessions.removeLast())
      // Its storage comes back once no handle lookup can still see it.
      for _ in 0..<4 { kernel.tick() }
      sessions.append(try tessera.performanceSessionCreate(scope: .process, target: own))
      #expect(
        code { _ = try tessera.performanceSessionCreate(scope: .process, target: own) }
          == .tooManyHandles)
    }
  }

  @Test func samplingCreationReturnsTheSessionAndCanonicalRingHandles() throws {
    try onEveryISA { tessera, kernel, _ in
      let process = kernel.processHandle()
      let created = try tessera.performanceSessionCreateWithSampleRing(
        scope: .process, target: Handle(raw: process.handle))
      #expect(created.session.isValid && created.sampleRing.isValid)
      #expect(created.session != created.sampleRing)
      #expect(kernel.sampleRingRegions.count == 1)

      // Result order is not cosmetic: the first word is the authority-bearing
      // session, the second the separately transferable transport Memory.
      let sessionInfo = try tessera.handleInfo(created.session)
      #expect(sessionInfo.type == .performanceSession)
      let ringInfo = try tessera.handleInfo(created.sampleRing)
      #expect(ringInfo.type == .memory)
      #expect(ringInfo.rights == [.duplicate, .transfer, .read, .map, .inspect])
      #expect(ringInfo.rights.rawValue & (Rights.write.rawValue | Rights.manage.rawValue) == 0)

      // The backing is initialized as canonical TPSR transport before the
      // first counter starts. Read the header through the kernel package's
      // independent layout rather than restating LibTessera's reader.
      let region = kernel.sampleRingRegions[0]
      let view = try #require(TarwinTrace.PerformanceSampleRingView(mapping: region))
      #expect(TarwinTrace.PerformanceSampleRingLayout.validCapacity(view.capacity))
      #expect(view.head() == 0 && view.tail() == 0)

      // A plain creation beside it remains the original one-handle shape.
      let plain = try tessera.performanceSessionCreate(
        scope: .process, target: Handle(raw: process.handle))
      #expect(plain.isValid)
      #expect(kernel.sampleRingRegions.count == 1)
    }
  }

  @Test func threadAndSystemSamplingCreationsUseTheirExactScopes() throws {
    try onEveryISA { tessera, kernel, _ in
      let thread = kernel.thread()
      let threadSession = try tessera.performanceSessionCreateWithSampleRing(
        scope: .thread, target: Handle(raw: thread.handle))
      #expect(threadSession.session.isValid && threadSession.sampleRing.isValid)

      let debug = kernel.debugResource()
      let system = try tessera.performanceSessionCreateSystemWithSampleRing(
        debug: Handle(raw: debug))
      #expect(system.session.isValid && system.sampleRing.isValid)
      #expect(kernel.sampleRingRegions.count == 2)

      // The owner entry point still refuses a system scope locally, before
      // the kernel, and sampling does not weaken target authority.
      let before = kernel.entries
      let watched = kernel.processHandle(kernel.launch(), manage: false)
      #expect(
        code {
          _ = try tessera.performanceSessionCreateWithSampleRing(
            scope: .system, target: Handle(raw: watched.handle))
        } == .invalidArgument)
      #expect(
        code {
          _ = try tessera.performanceSessionCreateWithSampleRing(
            scope: .process, target: Handle(raw: watched.handle))
        } == .accessDenied)
      #expect(kernel.entries == before + 1)
      #expect(kernel.sampleRingRegions.count == 2)
    }
  }

  @Test func sampleRingHandlesOutliveCountingAndRepeatedPairsReclaim() throws {
    try onEveryISA { tessera, kernel, _ in
      let process = kernel.processHandle()
      for round in 0..<24 {
        let created = try tessera.performanceSessionCreateWithSampleRing(
          scope: .process, target: Handle(raw: process.handle))
        try tessera.performanceSessionStart(
          created.session, CounterSelection(event: .instructions, period: 128))
        kernel.switched(thread: 900 + UInt64(round), process: process.koid)
        kernel.run(300)
        try tessera.performanceSessionStop(created.session)
        try tessera.handleClose(created.session)
        // Destruction of the session's kernel reference is asynchronous
        // object lifetime, not revocation of the independently owned ring.
        for _ in 0..<4 { kernel.tick() }
        let ringInfo = try tessera.handleInfo(created.sampleRing)
        #expect(ringInfo.type == .memory)
        try tessera.handleClose(created.sampleRing)
        for _ in 0..<4 { kernel.tick() }
      }
      #expect(kernel.sessionCount == 0)
      let again = try tessera.performanceSessionCreateWithSampleRing(
        scope: .process, target: Handle(raw: process.handle))
      #expect(again.session.isValid && again.sampleRing.isValid)
    }
  }

  @Test func aMalformedHalfPairCannotEscapeSamplingCreation() throws {
    var tessera = LibTessera(gate: HalfSamplingGate())
    #expect(
      code {
        _ = try tessera.performanceSessionCreateWithSampleRing(
          scope: .process, target: Handle(raw: 3))
      } == .badState)
    #expect(tessera.gate.closes == 1)
  }

  @Test func plainCreationRejectsAKernelAnswerWithAnUnexpectedRing() throws {
    var tessera = LibTessera(gate: HalfSamplingGate(second: 2))
    #expect(
      code {
        _ = try tessera.performanceSessionCreate(scope: .process, target: Handle(raw: 3))
      } == .badState)
    #expect(tessera.gate.closes == 2)
  }

  @Test func aSampleRecordReadsAsTheKernelWroteIt() throws {
    let frames: [UInt64] = [0x4010, 0x4020, 0x4030]
    let shadows: [UInt64] = [0x5010, 0x5020]
    for backend in UInt8(1)...5 {
      let record = kernelSampleRecord(
        time: 123_456_789, target: 77, backend: backend, sampledPC: 0x4000, frames: frames,
        shadows: shadows)
      try record.withUnsafeBytes { bytes in
        let sample = try #require(PerformanceSample(bytes))
        #expect(sample.time == 123_456_789 && sample.target == 77)
        #expect(sample.source.rawValue == backend)
        #expect((0..<sample.frameCount).map { sample.frame($0)! } == [0x4000] + frames)
        #expect((0..<sample.shadowCount).map { sample.shadow($0)! } == shadows)
        #expect(sample.frame(sample.frameCount) == nil && sample.shadow(-1) == nil)
      }
    }
    // The longest chains the kernel writes are read whole.
    let deep = (1...200).map { UInt64($0) * 16 }
    let longest = kernelSampleRecord(
      time: 1, target: 2, backend: 1, sampledPC: 0, frames: deep, shadows: deep)
    try longest.withUnsafeBytes { bytes in
      let sample = try #require(PerformanceSample(bytes))
      let kernel = try #require(kernelParsesSample(longest))
      #expect(sample.frameCount == kernel.frames && sample.shadowCount == kernel.shadows)
      #expect(sample.frame(sample.frameCount - 1) == deep[sample.frameCount - 1])
    }
  }

  @Test func aDamagedSampleRecordIsRefusedExactlyWhereTheKernelRefusesIt() {
    let record = kernelSampleRecord(
      time: 9, target: 5, backend: 2, sampledPC: 0x10, frames: [0x20], shadows: [0x30])
    func agree(_ bytes: [UInt8]) -> Bool {
      bytes.withUnsafeBytes { PerformanceSample($0) != nil } == (kernelParsesSample(bytes) != nil)
    }
    #expect(agree(record) && kernelParsesSample(record) != nil)
    var accepted = 0
    // Every single-byte change, every truncation and one byte too many.
    for index in record.indices {
      for value in [UInt8(0), 1, 6, 0x80, 0xff] where value != record[index] {
        var changed = record
        changed[index] = value
        #expect(agree(changed))
        if kernelParsesSample(changed) != nil { accepted += 1 }
      }
      #expect(agree(Array(record[0..<index])))
    }
    #expect(agree(record + [0]))
    #expect(agree([]))
    // The comparison saw both outcomes.
    #expect(accepted > 0)
    #expect(record.withUnsafeBytes { bytes in
      var broken = Array(bytes)
      broken[0] = 2
      return broken.withUnsafeBytes { PerformanceSample($0) == nil }
    })
  }
}

