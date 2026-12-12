import TarwinTaskCore
import Testing

private enum ExceptionExchangeRoutingTestFailure: Error {
  case construction
}

private func exchangeRoutingPolicy() -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: 65_536, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false)!
}

private func withExchangeRoutingFixture<T>(
  capacity: Int = 16,
  firstSerial: UInt64 = 1,
  isa: TaskISA = .aarch64,
  outputBytes: Int = 1_024,
  _ body: (
    inout ExceptionExchangeTable,
    inout JobTable,
    ExceptionMessage,
    UnsafeMutableRawBufferPointer
  ) throws -> T
) throws -> T {
  var exchangeStorage = [ExceptionExchangeSlot](
    repeating: ExceptionExchangeSlot(), count: capacity)
  var threadIndex = [Int](repeating: -1, count: 16)
  var handlerIndex = [Int](repeating: -1, count: 16)
  var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
  var registers = [UInt64](
    repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: isa))
  var backtrace: [UInt64] = [0x1_0000, 0x2_0000]
  var output = [UInt8](repeating: 0, count: outputBytes)

  registers[0] = 0xaaaa_0000
  if isa == .aarch64 { registers[32] = backtrace[0] }

  return try exchangeStorage.withUnsafeMutableBufferPointer { exchangeBuffer in
    try threadIndex.withUnsafeMutableBufferPointer { threadBuckets in
      try handlerIndex.withUnsafeMutableBufferPointer { handlerBuckets in
        guard var table = ExceptionExchangeTable(
          exchangeStorage: exchangeBuffer,
          threadIndex: threadBuckets,
          handlerIndex: handlerBuckets,
          firstSerial: firstSerial)
        else { throw ExceptionExchangeRoutingTestFailure.construction }
        return try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
          var jobs = JobTable(storage: jobBuffer)
          guard jobs.createRoot(id: 1, policy: exchangeRoutingPolicy()),
            jobs.createJob(parent: 1, id: 2, policy: exchangeRoutingPolicy())
          else { throw ExceptionExchangeRoutingTestFailure.construction }
          return try registers.withUnsafeBufferPointer { registerBuffer in
            try backtrace.withUnsafeBufferPointer { backtraceBuffer in
              guard let message = ExceptionMessage(
                kind: .tagCheck,
                faultingAddress: 0xfeed_beef,
                registers: registerBuffer,
                backtrace: backtraceBuffer)
              else { throw ExceptionExchangeRoutingTestFailure.construction }
              return try output.withUnsafeMutableBytes { outputBuffer in
                try body(&table, &jobs, message, outputBuffer)
              }
            }
          }
        }
      }
    }
  }
}

private func exchangePublicVector(isa: TaskISA = .aarch64) throws
  -> PublicCrashRegisterVector
{
  var words = [UInt64](
    repeating: 0, count: PublicCrashRegisterShape.wordCount(for: isa))
  words[0] = 0xaaaa_0000
  return try words.withUnsafeBufferPointer { buffer in
    guard let vector = PublicCrashRegisterVector(isa: isa, words: buffer)
    else { throw ExceptionExchangeRoutingTestFailure.construction }
    return vector
  }
}

private func openSerial(
  _ table: inout ExceptionExchangeTable,
  thread: UInt64,
  handler: UInt64
) -> UInt64 {
  guard case .opened(let token, let serial) = table.open(thread: thread, handler: handler)
  else {
    Issue.record("exchange opening failed")
    return 0
  }
  #expect(table.close(token) == .closed(.pending))
  return serial
}

@Test func exchangeRoutePublishesExactCanonicalSerialLaneAndDecision() throws {
  try withExchangeRoutingFixture { table, jobs, message, output in
    #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)
    var attempts: [(channel: UInt64, lane: ExceptionOfferLane, exchange: UInt64, bytes: Int)] = []
    var wireEvidenceValid = true
    let resolution = ExceptionExchangeRoutePublication.routeProjectingDiagnostic(
      table: &table,
      message: message,
      threadChannel: 10,
      processChannel: 20,
      jobTable: jobs,
      owningJob: 2,
      systemCrashHandler: 40,
      isa: .aarch64,
      threadKoid: 44,
      processKoid: 77,
      output: output,
      sendAndWait: { channel, lane, exchange, _, bytes in
        attempts.append((channel, lane, exchange, bytes.count))
        guard case .valid(let offer) = ExceptionOfferWire.parse(bytes) else {
          wireEvidenceValid = false
          return .transportRefused
        }
        wireEvidenceValid = wireEvidenceValid
          && offer.exchange == exchange
          && offer.lane == lane
          && offer.threadKoid == 44
          && offer.processKoid == 77
          && offer.faultingAddress == 0xfeed_beef
          && offer.registerCount == PublicCrashRegisterShape.wordCount(for: .aarch64)
          && offer.backtraceCount == 2
        return .answered(.resumeThread)
      })

    #expect(resolution == .threadResumed(channel: 10))
    #expect(attempts.count == 1)
    #expect(attempts[0].channel == 10)
    #expect(attempts[0].lane == .thread(threadKoid: 44))
    #expect(attempts[0].exchange == 1)
    #expect(wireEvidenceValid)
    #expect(table.occupiedCount == 0)
  }
}

@Test func exchangeRouteUsesTableEndStatesForEscalationAndTermination() throws {
  try withExchangeRoutingFixture(firstSerial: 101) { table, jobs, message, output in
    #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)
    var channels: [UInt64] = []
    var serials: [UInt64] = []
    let resolution = ExceptionExchangeRoutePublication.routeProjectingDiagnostic(
      table: &table,
      message: message,
      threadChannel: 10,
      processChannel: 20,
      jobTable: jobs,
      owningJob: 2,
      systemCrashHandler: 40,
      isa: .aarch64,
      threadKoid: 44,
      processKoid: 77,
      output: output,
      sendAndWait: { channel, _, exchange, _, _ in
        channels.append(channel)
        serials.append(exchange)
        switch channel {
        case 10: return .answered(.unhandled)
        case 20: return .handlerClosed
        case 30: return .answered(.terminateThread)
        default: return .answered(.unhandled)
        }
      })

    #expect(resolution == .threadTerminated(channel: 30))
    #expect(channels == [10, 20, 30])
    #expect(serials == [101, 102, 103])
    #expect(table.occupiedCount == 0)
  }
}

@Test func exchangeRouteWaitStopEndsRoutingWithoutLaterLanes() throws {
  try withExchangeRoutingFixture { table, jobs, message, output in
    #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)
    var channels: [UInt64] = []
    let resolution = ExceptionExchangeRoutePublication.routeProjectingDiagnostic(
      table: &table,
      message: message,
      threadChannel: 10,
      processChannel: 20,
      jobTable: jobs,
      owningJob: 2,
      systemCrashHandler: 40,
      isa: .aarch64,
      threadKoid: 44,
      processKoid: 77,
      output: output,
      sendAndWait: { channel, _, _, _, _ in
        channels.append(channel)
        return .waitStopped
      })

    #expect(resolution == .threadStopped(channel: 10))
    #expect(channels == [10])
    #expect(table.occupiedCount == 0)
  }
}

@Test func exchangeRouteTransportRefusalClosesEveryPendingOfferBeforeEscalating() throws {
  try withExchangeRoutingFixture(firstSerial: 41) { table, jobs, message, output in
    #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)
    var channels: [UInt64] = []
    var serials: [UInt64] = []
    let resolution = ExceptionExchangeRoutePublication.routeProjectingDiagnostic(
      table: &table,
      message: message,
      threadChannel: 10,
      processChannel: 20,
      jobTable: jobs,
      owningJob: 2,
      systemCrashHandler: 40,
      isa: .aarch64,
      threadKoid: 44,
      processKoid: 77,
      output: output,
      sendAndWait: { channel, _, exchange, _, _ in
        channels.append(channel)
        serials.append(exchange)
        return .transportRefused
      })

    #expect(resolution == .processTerminated(recordCrashReport: true))
    #expect(channels == [10, 20, 30, 40])
    #expect(serials == [41, 42, 43, 44])
    #expect(table.occupiedCount == 0)
  }
}

@Test func exchangeRoutePublicationFailureConsumesSerialsWithoutSendingOrLeakingSlots() throws {
  try withExchangeRoutingFixture(firstSerial: 7, outputBytes: 16) { table, jobs, message, output in
    #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)
    var sends = 0
    let resolution = ExceptionExchangeRoutePublication.routeProjectingDiagnostic(
      table: &table,
      message: message,
      threadChannel: 10,
      processChannel: 20,
      jobTable: jobs,
      owningJob: 2,
      systemCrashHandler: 40,
      isa: .aarch64,
      threadKoid: 44,
      processKoid: 77,
      output: output,
      sendAndWait: { _, _, _, _, _ in
        sends += 1
        return .answered(.resumeThread)
      })

    #expect(resolution == .processTerminated(recordCrashReport: true))
    #expect(sends == 0)
    #expect(table.occupiedCount == 0)
    // Four lanes opened and closed through the publication-failure cleanup path;
    // never-reused serials remain consumed even though no byte was offered.
    #expect(openSerial(&table, thread: 900, handler: 901) == 11)
  }
}

@Test func exchangeRouteSerialExhaustionStopsLaterOffersWithoutWrapping() throws {
  try withExchangeRoutingFixture(firstSerial: UInt64.max) { table, jobs, message, output in
    #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)
    var channels: [UInt64] = []
    var serials: [UInt64] = []
    let resolution = ExceptionExchangeRoutePublication.routeProjectingDiagnostic(
      table: &table,
      message: message,
      threadChannel: 10,
      processChannel: 20,
      jobTable: jobs,
      owningJob: 2,
      systemCrashHandler: 40,
      isa: .aarch64,
      threadKoid: 44,
      processKoid: 77,
      output: output,
      sendAndWait: { channel, _, exchange, _, _ in
        channels.append(channel)
        serials.append(exchange)
        return .transportRefused
      })

    #expect(resolution == .processTerminated(recordCrashReport: true))
    #expect(channels == [10])
    #expect(serials == [UInt64.max])
    #expect(table.serialExhausted == true)
    #expect(table.occupiedCount == 0)
    #expect(table.open(thread: 900, handler: 901) == .refused(.serialExhausted))
  }
}

@Test func x64DiagnosticProjectionIsNotRelabeledAsPublicRegisters() throws {
  try withExchangeRoutingFixture(isa: .x64) { table, _, message, output in
    var sends = 0
    let result = ExceptionExchangeRoutePublication.deliverProjectingDiagnostic(
      table: &table,
      channel: 10,
      lane: .thread(threadKoid: 44),
      message: message,
      isa: .x64,
      threadKoid: 44,
      processKoid: 77,
      output: output,
      sendAndWait: { _, _, _, _, _ in
        sends += 1
        return .answered(.resumeThread)
      })

    #expect(result == .unavailable)
    #expect(sends == 0)
    #expect(table.occupiedCount == 0)
    // Open-plus-projection refusal is the TA-131 exact cleanup edge: the serial
    // was consumed with the pending offer even though no byte escaped.
    #expect(openSerial(&table, thread: 900, handler: 901) == 2)
  }
}

@Test func exchangeRouteCollectorVectorKeepsISAEvidenceExact() throws {
  let vector = try exchangePublicVector(isa: .rv64)
  try withExchangeRoutingFixture(isa: .aarch64) { table, _, message, output in
    var sends = 0
    let result = ExceptionExchangeRoutePublication.deliver(
      table: &table,
      channel: 10,
      lane: .thread(threadKoid: 44),
      message: message,
      registers: vector,
      isa: .aarch64,
      threadKoid: 44,
      processKoid: 77,
      output: output,
      sendAndWait: { _, _, _, _, _ in
        sends += 1
        return .answered(.resumeThread)
      })

    #expect(result == .unavailable)
    #expect(sends == 0)
    #expect(table.occupiedCount == 0)
    #expect(openSerial(&table, thread: 900, handler: 901) == 2)
  }
}

@Test func exchangeRouteHandlerClosureSettlesEveryPendingWaitOnThatHandler() throws {
  try withExchangeRoutingFixture(capacity: 4) { table, jobs, message, output in
    guard case .opened(let independentToken, let independentSerial) = table.open(
      thread: 900, handler: 10)
    else {
      Issue.record("independent exchange opening failed")
      return
    }
    var routed = false
    let resolution = ExceptionExchangeRoutePublication.routeProjectingDiagnostic(
      table: &table,
      message: message,
      threadChannel: 10,
      processChannel: nil,
      jobTable: jobs,
      owningJob: 2,
      systemCrashHandler: nil,
      isa: .aarch64,
      threadKoid: 44,
      processKoid: 77,
      output: output,
      sendAndWait: { _, _, _, _, _ in
        routed = true
        return .handlerClosed
      })

    #expect(routed)
    #expect(resolution == .processTerminated(recordCrashReport: true))
    #expect(table.endState(of: independentToken) == .unhandled)
    #expect(table.close(independentToken) == .closed(.unhandled))
    #expect(table.occupiedCount == 0)
    #expect(independentSerial == 1)
  }
}

@Test func exchangeRouteZeroCapacityIsLaneUnavailableWithoutInvokingTransport() throws {
  try withExchangeRoutingFixture(capacity: 0) { table, jobs, message, output in
    #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)
    var sends = 0
    let resolution = ExceptionExchangeRoutePublication.routeProjectingDiagnostic(
      table: &table,
      message: message,
      threadChannel: 10,
      processChannel: 20,
      jobTable: jobs,
      owningJob: 2,
      systemCrashHandler: 40,
      isa: .aarch64,
      threadKoid: 44,
      processKoid: 77,
      output: output,
      sendAndWait: { _, _, _, _, _ in
        sends += 1
        return .answered(.resumeThread)
      })

    #expect(resolution == .processTerminated(recordCrashReport: true))
    #expect(sends == 0)
    #expect(table.occupiedCount == 0)
  }
}
