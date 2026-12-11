import TarwinTaskCore
import Testing

private enum PublicationTestFailure: Error {
  case construction
}

private func publicationPolicy() -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: 65_536, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false)!
}

private func withPublicationJobs<T>(
  depth: Int = 3,
  _ body: (inout JobTable) throws -> T
) throws -> T {
  var storage = [JobSlot](repeating: JobSlot(), count: depth + 1)
  return try storage.withUnsafeMutableBufferPointer { buffer in
    var jobs = JobTable(storage: buffer)
    guard jobs.createRoot(id: 1, policy: publicationPolicy()) else {
      throw PublicationTestFailure.construction
    }
    for index in 2...depth {
      guard jobs.createJob(parent: UInt64(index - 1), id: UInt64(index), policy: publicationPolicy())
      else { throw PublicationTestFailure.construction }
    }
    return try body(&jobs)
  }
}

private func withPublicationMessage<T>(
  isa: TaskISA = .aarch64,
  kind: SynchronousFaultKind = .tagCheck,
  faultingAddress: UInt64 = 0xdead_beef,
  backtrace: [UInt64] = [0x100, 0x200],
  _ body: (ExceptionMessage) throws -> T
) rethrows -> T? {
  var registers = [UInt64](
    repeating: 0,
    count: ExceptionRegisterSnapshotShape.wordCount(for: isa))
  for index in registers.indices { registers[index] = UInt64(0x5000 + index) }
  return try registers.withUnsafeBufferPointer { registerBuffer -> T? in
    try backtrace.withUnsafeBufferPointer { backtraceBuffer -> T? in
      guard let message = ExceptionMessage(
        kind: kind,
        faultingAddress: faultingAddress,
        registers: registerBuffer,
        backtrace: backtraceBuffer)
      else { return nil }
      return try body(message)
    }
  }
}

@Test func laneRoutingVisitsExactOrderAndSubjects() throws {
  try withPublicationJobs { jobs in
    #expect(jobs.setExceptionChannel(of: 3, to: 30) == true)
    #expect(jobs.setExceptionChannel(of: 1, to: 10) == true)
    // Job 2 deliberately has no channel: absent lanes are skipped in order.
    let outcome = withPublicationMessage { message in
      var visits: [(UInt64, ExceptionOfferLane)] = []
      let resolution = ExceptionRouter.routeLanes(
        message,
        threadChannel: 100, threadKoid: 0x1111,
        processChannel: 200, processKoid: 0x2222,
        jobTable: jobs, owningJob: 3,
        systemCrashHandler: 400,
        deliver: { channel, lane, _ in
          visits.append((channel, lane))
          return .unavailable
        })
      return (resolution, visits)
    }
    guard let outcome else {
      Issue.record("message construction failed")
      return
    }
    #expect(outcome.0 == .processTerminated(recordCrashReport: true))
    #expect(outcome.1.count == 5)
    #expect(outcome.1[0] == (100, .thread(threadKoid: 0x1111)))
    #expect(outcome.1[1] == (200, .process(processKoid: 0x2222)))
    #expect(outcome.1[2] == (30, .job(jobKoid: 3)))
    #expect(outcome.1[3] == (10, .job(jobKoid: 1)))
    #expect(outcome.1[4] == (400, .systemCrashHandler))
  }
}

@Test func laneRoutingReachesSystemCrashHandlerLast() throws {
  try withPublicationJobs { jobs in
    #expect(jobs.setExceptionChannel(of: 3, to: 30) == true)
    let outcome = withPublicationMessage { message in
      var visits: [(UInt64, ExceptionOfferLane)] = []
      let resolution = ExceptionRouter.routeLanes(
        message,
        threadChannel: 0, threadKoid: 0x1111,
        processChannel: 0, processKoid: 0x2222,
        jobTable: jobs, owningJob: 3,
        systemCrashHandler: 400,
        deliver: { channel, lane, _ in
          visits.append((channel, lane))
          return .unavailable
        })
      return (resolution, visits)
    }
    guard let outcome else {
      Issue.record("message construction failed")
      return
    }
    #expect(outcome.0 == .processTerminated(recordCrashReport: true))
    #expect(outcome.1.count == 2)
    #expect(outcome.1[1] == (400, .systemCrashHandler))
  }
}

@Test func laneRoutingStopsAtFirstAnswer() throws {
  try withPublicationJobs { jobs in
    #expect(jobs.setExceptionChannel(of: 3, to: 30) == true)
    #expect(jobs.setExceptionChannel(of: 2, to: 20) == true)
    let outcome = withPublicationMessage { message in
      var visits = 0
      let resolution = ExceptionRouter.routeLanes(
        message,
        threadChannel: 100, threadKoid: 0x1111,
        processChannel: 200, processKoid: 0x2222,
        jobTable: jobs, owningJob: 3,
        systemCrashHandler: 400,
        deliver: { channel, _, _ in
          visits += 1
          return channel == 30 ? .terminateThread : .unavailable
        })
      return (resolution, visits)
    }
    guard let outcome else {
      Issue.record("message construction failed")
      return
    }
    #expect(outcome.0 == .threadTerminated(channel: 30))
    #expect(outcome.1 == 3)
  }
}

@Test func laneRoutingResumeWinsChannelIdentity() throws {
  try withPublicationJobs { jobs in
    let outcome = withPublicationMessage { message in
      ExceptionRouter.routeLanes(
        message,
        threadChannel: 100, threadKoid: 0x1111,
        processChannel: 200, processKoid: 0x2222,
        jobTable: jobs, owningJob: 3,
        systemCrashHandler: 400,
        deliver: { channel, _, _ in channel == 200 ? .resumeThread : .unavailable })
    }
    guard let outcome else {
      Issue.record("message construction failed")
      return
    }
    #expect(outcome == .threadResumed(channel: 200))
  }
}

@Test func offerPublicationRoundtripsExactEvidence() throws {
  let outcome = withPublicationMessage(
    kind: .tagCheck, faultingAddress: 0xdead_beef, backtrace: [0x100, 0x200, 0x300]
  ) { message in
    var bytes = [UInt8](repeating: 0, count: 1024)
    let written = bytes.withUnsafeMutableBytes { output in
      ExceptionOfferPublication.writeProjectingDiagnostic(
        exchange: 0xAA55,
        lane: .process(processKoid: 0x2222),
        message: message,
        isa: .aarch64,
        threadKoid: 0x1111,
        processKoid: 0x2222,
        into: output)
    }
    return (written, bytes)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  guard case .written(let count) = outcome.0 else {
    Issue.record("publication refused: \(outcome.0)")
    return
  }
  #expect(count == 88 + 34 * 8 + 3 * 8)
  let parsed = outcome.1[0..<count].withUnsafeBytes { ExceptionOfferWire.parse($0) }
  guard case .valid(let offer) = parsed else {
    Issue.record("parse refused: \(parsed)")
    return
  }
  #expect(offer.kind == .tagCheck)
  #expect(offer.runtimeCode == TIRRuntimeFault.tagCheck)
  #expect(offer.exchange == 0xAA55)
  #expect(offer.lane == .process(processKoid: 0x2222))
  #expect(offer.threadKoid == 0x1111)
  #expect(offer.processKoid == 0x2222)
  #expect(offer.faultingAddress == 0xdead_beef)
  #expect(offer.registerCount == 34)
  #expect(offer.backtraceCount == 3)
  outcome.1[0..<count].withUnsafeBytes { wire in
    // The aarch64 public vector is the leading 34 diagnostic words: word
    // index zero carries diagnostic 0x5000 and word 33 diagnostic 0x5021.
    #expect(offer.registerWord(in: wire, at: 0) == 0x5000)
    #expect(offer.registerWord(in: wire, at: 33) == 0x5021)
    #expect(offer.backtraceWord(in: wire, at: 0) == 0x100)
    #expect(offer.backtraceWord(in: wire, at: 2) == 0x300)
  }
}

@Test func offerPublicationRefusesX64DiagnosticProjection() throws {
  let outcome = withPublicationMessage(isa: .x64) { message in
    var bytes = [UInt8](repeating: 0xA5, count: 1024)
    let written = bytes.withUnsafeMutableBytes { output in
      ExceptionOfferPublication.writeProjectingDiagnostic(
        exchange: 0xAA55,
        lane: .thread(threadKoid: 0x1111),
        message: message,
        isa: .x64,
        threadKoid: 0x1111,
        processKoid: 0x2222,
        into: output)
    }
    return (written, bytes)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  #expect(outcome.0 == .diagnosticNotProjectable)
  #expect(outcome.1.allSatisfy { $0 == 0xA5 })
}

@Test func offerPublicationRefusesWrongDiagnosticWidth() throws {
  // A 27-word payload is x64 diagnostic shape, not aarch64's 40: projection
  // must refuse rather than truncate into the public vector.
  var registers = [UInt64](repeating: 0, count: 27)
  for index in registers.indices { registers[index] = UInt64(0x6000 + index) }
  let backtrace: [UInt64] = [0x100]
  let outcome = registers.withUnsafeBufferPointer { registerBuffer in
    backtrace.withUnsafeBufferPointer { backtraceBuffer in
      let message = ExceptionMessage(
        kind: .breakpoint, faultingAddress: 0,
        registers: registerBuffer, backtrace: backtraceBuffer)!
      var bytes = [UInt8](repeating: 0xA5, count: 1024)
      return bytes.withUnsafeMutableBytes { output in
        ExceptionOfferPublication.writeProjectingDiagnostic(
          exchange: 0xAA55,
          lane: .systemCrashHandler,
          message: message,
          isa: .aarch64,
          threadKoid: 0x1111,
          processKoid: 0x2222,
          into: output)
      }
    }
  }
  #expect(outcome == .diagnosticNotProjectable)
}

@Test func collectorVectorPublicationWritesOnX64() throws {
  let outcome = withPublicationMessage(isa: .x64, kind: .breakpoint) { message in
    var words = [UInt64](repeating: 0, count: 27)
    for index in words.indices { words[index] = UInt64(0x9000 + index) }
    let vector = words.withUnsafeBufferPointer { PublicCrashRegisterVector(isa: .x64, words: $0)! }
    var offerBytes = [UInt8](repeating: 0, count: 1024)
    let offer = offerBytes.withUnsafeMutableBytes { output in
      ExceptionOfferPublication.write(
        exchange: 0xAA55,
        lane: .thread(threadKoid: 0x1111),
        message: message,
        registers: vector,
        isa: .x64,
        threadKoid: 0x1111,
        processKoid: 0x2222,
        into: output)
    }
    var reportBytes = [UInt8](repeating: 0, count: 1024)
    let report = reportBytes.withUnsafeMutableBytes { output in
      CrashReportPublication.write(
        message: message,
        registers: vector,
        isa: .x64,
        threadKoid: 0x1111,
        into: output)
    }
    return (offer, report)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  guard case .written = outcome.0 else {
    Issue.record("offer publication refused: \(outcome.0)")
    return
  }
  guard case .written = outcome.1 else {
    Issue.record("report publication refused: \(outcome.1)")
    return
  }
}

@Test func offerPublicationRefusesISAMismatchedVector() throws {
  let outcome = withPublicationMessage(isa: .aarch64) { message in
    let words = [UInt64](repeating: 0, count: 27)
    let vector = words.withUnsafeBufferPointer { PublicCrashRegisterVector(isa: .x64, words: $0)! }
    var bytes = [UInt8](repeating: 0xA5, count: 1024)
    return bytes.withUnsafeMutableBytes { output in
      ExceptionOfferPublication.write(
        exchange: 0xAA55,
        lane: .thread(threadKoid: 0x1111),
        message: message,
        registers: vector,
        isa: .aarch64,
        threadKoid: 0x1111,
        processKoid: 0x2222,
        into: output)
    }
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  #expect(outcome == .refused(.registerWidthMismatch(expected: 34, actual: 27)))
}

@Test func crashReportPublicationRoundtripsExactEvidence() throws {
  let outcome = withPublicationMessage(
    kind: .stackOverflowGuard, faultingAddress: 0xfeed, backtrace: [0x900]
  ) { message in
    var bytes = [UInt8](repeating: 0, count: 1024)
    let written = bytes.withUnsafeMutableBytes { output in
      CrashReportPublication.writeProjectingDiagnostic(
        message: message,
        isa: .aarch64,
        threadKoid: 0x1111,
        into: output)
    }
    return (written, bytes)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  guard case .written(let count) = outcome.0 else {
    Issue.record("publication refused: \(outcome.0)")
    return
  }
  #expect(count == 64 + 34 * 8 + 1 * 8)
  let parsed = outcome.1[0..<count].withUnsafeBytes { CrashReportWire.parse($0) }
  guard case .valid(let report) = parsed else {
    Issue.record("parse refused: \(parsed)")
    return
  }
  #expect(report.cause == .exception(.stackOverflowGuard))
  #expect(report.threadKoid == 0x1111)
  #expect(report.faultingAddress == 0xfeed)
  #expect(report.registerCount == 34)
  #expect(report.backtraceCount == 1)
  outcome.1[0..<count].withUnsafeBytes { wire in
    #expect(report.backtraceWord(in: wire, at: 0) == 0x900)
  }
}

@Test func crashReportPublicationRefusesX64DiagnosticProjection() throws {
  let outcome = withPublicationMessage(isa: .x64) { message in
    var bytes = [UInt8](repeating: 0xA5, count: 1024)
    let written = bytes.withUnsafeMutableBytes { output in
      CrashReportPublication.writeProjectingDiagnostic(
        message: message,
        isa: .x64,
        threadKoid: 0x1111,
        into: output)
    }
    return (written, bytes)
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  #expect(outcome.0 == .diagnosticNotProjectable)
  #expect(outcome.1.allSatisfy { $0 == 0xA5 })
}

@Test func crashReportPublicationPublishesCanonicalTirTrap() throws {
  let outcome = withPublicationMessage(kind: .tirTrap(code: 7)) { message in
    var bytes = [UInt8](repeating: 0, count: 1024)
    return bytes.withUnsafeMutableBytes { output in
      CrashReportPublication.writeProjectingDiagnostic(
        message: message,
        isa: .aarch64,
        threadKoid: 0x1111,
        into: output)
    }
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  guard case .written = outcome else {
    Issue.record("canonical trap publication refused: \(outcome)")
    return
  }
}

@Test func exceptionLaneStreamingCarriesExactJobKoids() throws {
  try withPublicationJobs { jobs in
    #expect(jobs.setExceptionChannel(of: 3, to: 30) == true)
    #expect(jobs.setExceptionChannel(of: 2, to: 20) == true)
    #expect(jobs.setExceptionChannel(of: 1, to: 10) == true)
    var lanes: [(UInt64, UInt64)] = []
    let completed = jobs.forEachExceptionLane(of: 3) { jobKoid, channel in
      lanes.append((jobKoid, channel))
      return true
    }
    #expect(completed)
    #expect(lanes.count == 3)
    #expect(lanes[0] == (3, 30))
    #expect(lanes[1] == (2, 20))
    #expect(lanes[2] == (1, 10))
  }
}

@Test func exceptionLaneStreamingStopsEarly() throws {
  try withPublicationJobs { jobs in
    #expect(jobs.setExceptionChannel(of: 3, to: 30) == true)
    #expect(jobs.setExceptionChannel(of: 2, to: 20) == true)
    var lanes: [(UInt64, UInt64)] = []
    let completed = jobs.forEachExceptionLane(of: 3) { jobKoid, channel in
      lanes.append((jobKoid, channel))
      return false
    }
    #expect(!completed)
    #expect(lanes.count == 1)
    #expect(lanes[0] == (3, 30))
  }
}

@Test func publicationWriteStaysFixedCostAtMaximumShape() throws {
  // Maximum-shape evidence: 34 public register words and the largest
  // backtrace the wire admits. Publication cost must be proportional to the
  // message extent alone, never to any process or job population.
  let backtrace = [UInt64](repeating: 0x1000, count: 7_000)
  let outcome = withPublicationMessage(
    kind: .tagCheck, faultingAddress: 0xdead_beef, backtrace: backtrace
  ) { message in
    measureKernelOperations {
      var bytes = [UInt8](repeating: 0, count: 65_536)
      let written = bytes.withUnsafeMutableBytes { output in
        ExceptionOfferPublication.writeProjectingDiagnostic(
          exchange: 0xAA55,
          lane: .systemCrashHandler,
          message: message,
          isa: .aarch64,
          threadKoid: 0x1111,
          processKoid: 0x2222,
          into: output)
      }
      guard case .written = written else {
        Issue.record("maximum-shape publication refused: \(written)")
        return
      }
    }
    var bytes = [UInt8](repeating: 0, count: 65_536)
    return bytes.withUnsafeMutableBytes { output in
      ExceptionOfferPublication.writeProjectingDiagnostic(
        exchange: 0xAA55,
        lane: .systemCrashHandler,
        message: message,
        isa: .aarch64,
        threadKoid: 0x1111,
        processKoid: 0x2222,
        into: output)
    }
  }
  guard let outcome else {
    Issue.record("message construction failed")
    return
  }
  guard case .written(let count) = outcome else {
    Issue.record("publication refused: \(outcome)")
    return
  }
  #expect(count == 88 + 34 * 8 + 7_000 * 8)
}
