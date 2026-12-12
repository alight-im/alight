import TarwinTaskCore
import Testing

private enum ExceptionDeliveryTestFailure: Error {
  case construction
}

private func exceptionKey(_ low: UInt64) -> ProcessKey128 {
  ProcessKey128(low: low, high: low + 1)
}

private func exceptionKeys() -> ProcessKeySet {
  ProcessKeySet(
    ia: exceptionKey(101), ib: exceptionKey(201), da: exceptionKey(301),
    db: exceptionKey(401), ga: exceptionKey(501))
}

private func exceptionLaunch() -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: .aarch64,
    identity: ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
      isMain: false),
    entitlements: 0, entitlementCeiling: 0, keys: exceptionKeys(),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: .aarch64, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14)!
}

private func exceptionThread(id: UInt64) -> ThreadCreateContract {
  let isa = TaskISA.aarch64
  let page = isa.pageSize
  let base = page * (32 + id * 16)
  let stackBytes = page * 8
  let top = base + stackBytes
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: stackBytes, isa: isa)!
  return ThreadCreateContract(
    isa: isa, entry: 0x1100, argument: 0, stackPointer: top,
    tcb: top + page,
    userStackBase: base, userStackBytes: stackBytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: isa),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}

private func exceptionRuntime(id: UInt64) -> ThreadRuntimeState {
  let page = TaskISA.aarch64.pageSize
  let control = page * (32 + id * 16) + page * 8 + page
  return ThreadRuntimeState(
    isa: .aarch64, tcb: control,
    availableUnits: .architecturallyPossible(for: .aarch64))!
}

private func exceptionResources(job: UInt64 = 2) -> ProcessResourceSummary {
  ProcessResourceSummary(
    handlesToClose: 3, memoryBytesToRelease: 128 * 1024,
    observersToNotify: 2, job: job)!
}

private func exceptionPolicy(maxThreads: UInt32 = 65_536) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: maxThreads, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false)!
}

private func withExceptionLifecycle<T>(
  capacity: Int = 4,
  _ body: (inout ProcessExecutionLifecycle) throws -> T
) throws -> T {
  var storage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: capacity)
  var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
  return try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
    var jobs = JobTable(storage: jobBuffer)
    guard jobs.createRoot(id: 1, policy: exceptionPolicy()),
      jobs.createJob(parent: 1, id: 2, policy: exceptionPolicy())
    else { throw ExceptionDeliveryTestFailure.construction }
    return try storage.withUnsafeMutableBufferPointer { buffer in
      guard var lifecycle = ProcessExecutionLifecycle(
        threadStorage: buffer,
        launch: exceptionLaunch(),
        job: 2,
        processObjectKoid: 77,
        jobs: jobs,
        startTime: 0,
        initialResidentBytes: 0,
        initialMappedBytes: 0,
        mainThreadID: 1,
        mainThreadContract: exceptionThread(id: 1),
        mainThreadRuntime: exceptionRuntime(id: 1))
      else { throw ExceptionDeliveryTestFailure.construction }
      return try body(&lifecycle)
    }
  }
}

private func withExceptionJobs<T>(
  capacity: Int = 8,
  _ body: (inout JobTable) throws -> T
) throws -> T {
  var storage = [JobSlot](repeating: JobSlot(), count: capacity)
  return try storage.withUnsafeMutableBufferPointer { buffer in
    var jobs = JobTable(storage: buffer)
    guard jobs.createRoot(id: 1, policy: exceptionPolicy()),
      jobs.createJob(parent: 1, id: 2, policy: exceptionPolicy())
    else { throw ExceptionDeliveryTestFailure.construction }
    return try body(&jobs)
  }
}

private func withDeliveryExchangeTable<T>(
  capacity: Int = 8,
  firstSerial: UInt64 = 1,
  _ body: (inout ExceptionExchangeTable) throws -> T
) throws -> T {
  var exchangeStorage = [ExceptionExchangeSlot](
    repeating: ExceptionExchangeSlot(), count: capacity)
  var threadIndex = [Int](repeating: -1, count: 8)
  var handlerIndex = [Int](repeating: -1, count: 8)
  return try exchangeStorage.withUnsafeMutableBufferPointer { exchanges in
    try threadIndex.withUnsafeMutableBufferPointer { threadBuckets in
      try handlerIndex.withUnsafeMutableBufferPointer { handlerBuckets in
        guard var table = ExceptionExchangeTable(
          exchangeStorage: exchanges,
          threadIndex: threadBuckets,
          handlerIndex: handlerBuckets,
          firstSerial: firstSerial)
        else { throw ExceptionDeliveryTestFailure.construction }
        return try body(&table)
      }
    }
  }
}

private func startExceptionThread(
  _ lifecycle: inout ProcessExecutionLifecycle, _ token: ThreadExecutionToken
) -> Bool {
  if case .started = lifecycle.startThread(token) {
    return true
  }
  return false
}

private func withExceptionMessage<T>(
  kind: SynchronousFaultKind = .tagCheck,
  faultingAddress: UInt64 = 0xdead_beef,
  backtrace: [UInt64] = [0x100, 0x200],
  _ body: (ExceptionMessage) throws -> T
) rethrows -> T? {
  var registers = [UInt64](
    repeating: 0,
    count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
  registers[0] = 0xaaaa
  registers[32] = backtrace[0]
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

private func withBackingFailureEvidence<T>(
  faultingAddress: UInt64 = 0xfeed_0000,
  isa: TaskISA = .aarch64,
  backtrace: [UInt64] = [0x100, 0x200],
  _ body: (BackingFailureEvidence) throws -> T
) rethrows -> T? {
  var registers = [UInt64](
    repeating: 0,
    count: PublicCrashRegisterShape.wordCount(for: isa))
  registers[0] = 0xaaaa
  return try registers.withUnsafeBufferPointer { registerBuffer -> T? in
    try backtrace.withUnsafeBufferPointer { backtraceBuffer -> T? in
      guard let vector = PublicCrashRegisterVector(isa: isa, words: registerBuffer)
      else { return nil }
      let evidence = BackingFailureEvidence(
        faultingAddress: faultingAddress,
        registers: vector,
        backtrace: backtraceBuffer)
      return try body(evidence)
    }
  }
}

@Test func exceptionWaitStopEndsRoutingWithoutCrashOrExecutionMutation() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      #expect(lifecycle.setProcessExceptionChannel(to: 20) == true)
      let routed = withExceptionMessage { message in
        var delivered: [UInt64] = []
        var crashRecorded = false
        let outcome = lifecycle.deliverExceptionLanes(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: 99,
          threadKoid: 0x1111,
          processKoid: 0x2222,
          resources: exceptionResources(),
          deliver: { channel, _, _ in
            delivered.append(channel)
            return .waitStopped
          },
          recordCrashReport: { _ in
            crashRecorded = true
            return true
          })
        return (outcome, delivered, crashRecorded, lifecycle.threadInformation(of: lifecycle.mainThread))
      }
      guard let routed else {
        Issue.record("message construction failed")
        return
      }
      guard case .threadStopped(channel: 10) = routed.0 else {
        Issue.record("wait stop did not end exception routing: \(routed.0)")
        return
      }
      #expect(routed.1 == [10])
      #expect(routed.2 == false)
      #expect(routed.3?.state == .running)
      #expect(routed.3?.exitCode == 0)
      #expect(lifecycle.isTerminated == false)
    }
  }
}

@Test func exceptionLanesFollowExactOrderAndResumeWithoutExecutionMutation() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      #expect(lifecycle.setProcessExceptionChannel(to: 20) == true)
      #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)
      #expect(jobs.setExceptionChannel(of: 1, to: 40) == true)

      var delivered: [UInt64] = []
      let outcome = withExceptionMessage { message in
        lifecycle.deliverException(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: 50,
          resources: exceptionResources(),
          deliver: { channel, _ in
            delivered.append(channel)
            return channel == 30 ? .resumeThread : .unavailable
          },
          recordCrashReport: { _ in false })
      }

      #expect(outcome == .threadResumed(channel: 30))
      #expect(delivered == [10, 20, 30])
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.phase == .running)
      #expect(lifecycle.isTerminated == false)
    }
  }
}

@Test func exchangeBackedPublicationResumesThroughExactLifecycleLane() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      #expect(lifecycle.setProcessExceptionChannel(to: 20) == true)

      try withDeliveryExchangeTable { table in
        var outputBytes = [UInt8](repeating: 0, count: 1_024)
        var attempts: [(channel: UInt64, lane: ExceptionOfferLane, exchange: UInt64)] = []
        var offerShapeValid = true
        let outcome = outputBytes.withUnsafeMutableBytes { output in
          withExceptionMessage { message in
            lifecycle.deliverExceptionWithProjectedExchangePublication(
              message,
              faulting: lifecycle.mainThread,
              jobs: &jobs,
              systemCrashHandler: 99,
              exchangeTable: &table,
              threadKoid: 0x1111,
              processKoid: 0x2222,
              resources: exceptionResources(),
              offerOutput: output,
              recordCrashReport: { _ in
                Issue.record("a handled exception must not record a crash report")
                return false
              },
              sendAndWait: { channel, lane, exchange, _, bytes in
                attempts.append((channel, lane, exchange))
                guard case .valid(let offer) = ExceptionOfferWire.parse(bytes) else {
                  offerShapeValid = false
                  return .transportRefused
                }
                offerShapeValid = offerShapeValid
                  && offer.exchange == exchange
                  && offer.lane == lane
                  && offer.threadKoid == 0x1111
                  && offer.processKoid == 0x2222
                return channel == 10 ? .answered(.unhandled) : .answered(.resumeThread)
              })
          }
        }

        #expect(outcome == .threadResumed(channel: 20))
        #expect(attempts.map { $0.channel } == [10, 20])
        #expect(attempts.map { $0.lane } == [
          .thread(threadKoid: 0x1111), .process(processKoid: 0x2222),
        ])
        #expect(attempts.map { $0.exchange } == [1, 2])
        #expect(offerShapeValid)
        #expect(table.occupiedCount == 0)
        #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.phase == .running)
        #expect(lifecycle.isTerminated == false)
      }
    }
  }
}

@Test func exchangeBackedPublicationRejectsCollectorISAMismatchBeforeOpeningAnExchange() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      let vectorWords = [UInt64](
        repeating: 0, count: PublicCrashRegisterShape.wordCount(for: .rv64))
      let vector = vectorWords.withUnsafeBufferPointer { words in
        PublicCrashRegisterVector(isa: .rv64, words: words)
      }
      guard let vector else {
        Issue.record("rv64 public vector construction failed")
        return
      }

      try withDeliveryExchangeTable { table in
        var outputBytes = [UInt8](repeating: 0, count: 1_024)
        var attempts = 0
        let outcome = outputBytes.withUnsafeMutableBytes { output in
          withExceptionMessage { message in
            lifecycle.deliverExceptionWithExchangePublication(
              message,
              faulting: lifecycle.mainThread,
              jobs: &jobs,
              systemCrashHandler: nil,
              exchangeTable: &table,
              threadKoid: 0x1111,
              processKoid: 0x2222,
              resources: exceptionResources(),
              registers: vector,
              offerOutput: output,
              recordCrashReport: { _ in false },
              sendAndWait: { _, _, _, _, _ in
                attempts += 1
                return .answered(.resumeThread)
              })
          }
        }

        #expect(outcome == .invalidExceptionEvidence)
        #expect(attempts == 0)
        #expect(table.occupiedCount == 0)
        guard case .opened(let token, let serial) = table.open(thread: 900, handler: 901)
        else {
          Issue.record("exchange opening after ISA refusal failed")
          return
        }
        #expect(serial == 1)
        #expect(table.close(token) == .closed(.pending))
      }
    }
  }
}

@Test func exceptionRoutingRejectsWrongISAShapeBeforeOfferingAnyLane() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      #expect(lifecycle.setProcessExceptionChannel(to: 20) == true)

      let malformedRegisters: [UInt64] = [1]
      var delivered: [UInt64] = []
      let outcome = malformedRegisters.withUnsafeBufferPointer { registers -> ProcessExceptionDeliveryOutcome? in
        [UInt64](repeating: 0x100, count: 1).withUnsafeBufferPointer { backtrace -> ProcessExceptionDeliveryOutcome? in
          guard let message = ExceptionMessage(
            kind: .tagCheck,
            faultingAddress: 0xdead_beef,
            registers: registers,
            backtrace: backtrace)
          else { return nil }
          return lifecycle.deliverException(
            message,
            faulting: lifecycle.mainThread,
            jobs: &jobs,
            systemCrashHandler: nil,
            resources: exceptionResources(),
            deliver: { channel, _ in
              delivered.append(channel)
              return .resumeThread
            },
            recordCrashReport: { _ in true })
        }
      }

      #expect(outcome == .invalidExceptionEvidence)
      #expect(delivered.isEmpty)
      #expect(lifecycle.isTerminated == false)
    }
  }
}

@Test func deferredCaptureEvidenceRunsOnlyAfterExecutionOwnershipValidation() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      var captureCalls = 0
      let bogus = try #require(ThreadExecutionToken(id: 999, generation: 1))
      let invalid = lifecycle.captureAndDeliverException(
        faulting: bogus,
        jobs: &jobs,
        systemCrashHandler: nil,
        resources: exceptionResources(),
        deliver: { _, _ in .resumeThread },
        recordCrashReport: { _ in true },
        captureEvidence: { _, _ in
          captureCalls += 1
          return nil
        })
      #expect(invalid.outcome == .invalidToken)
      #expect(invalid.backtraceCapture.termination == .captureNotAttempted)
      #expect(captureCalls == 0)

      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      var delivered: [UInt64] = []
      let malformed = lifecycle.captureAndDeliverException(
        faulting: lifecycle.mainThread,
        jobs: &jobs,
        systemCrashHandler: nil,
        resources: exceptionResources(),
        deliver: { channel, _ in
          delivered.append(channel)
          return .resumeThread
        },
        recordCrashReport: { _ in true },
        captureEvidence: { isa, threadPointer in
          captureCalls += 1
          #expect(isa == .aarch64)
          #expect(threadPointer == exceptionThread(id: 1).tcb)
          return nil
        })
      #expect(malformed.outcome == .invalidExceptionEvidence)
      #expect(malformed.backtraceCapture.termination == .captureNotAttempted)
      #expect(captureCalls == 1)
      #expect(delivered.isEmpty)
    }
  }
}

@Test func handlerThreadTerminationEndsAtTrapBoundaryAndLastThreadClaimsProcess() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      #expect(lifecycle.setProcessExceptionChannel(to: 20) == true)

      let outcome = withExceptionMessage { message in
        lifecycle.deliverException(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: nil,
          resources: exceptionResources(),
          deliver: { channel, _ in channel == 10 ? .terminateThread : .unavailable },
          recordCrashReport: { _ in
            Issue.record("handled thread termination must not record a crash report")
            return false
          })
      }

      guard case .some(.threadTerminated(let channel, let processTermination)) = outcome else {
        Issue.record("exception handler did not terminate the faulting thread")
        return
      }
      #expect(channel == 10)
      #expect(processTermination?.reason == .lastThreadExited)
      #expect(lifecycle.processExceptionChannel == 0)
      #expect(lifecycle.isTerminated == true)
      #expect(lifecycle.liveThreadCount == 0)
      #expect(lifecycle.activeThreadCount == 0)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.endCause == .exceptionTerminated)
      #expect(lifecycle.threadExceptionChannel(of: lifecycle.mainThread) == nil)
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 11) == false)
    }
  }
}

@Test func unhandledExceptionRecordsReportThenClaimsCrashWithTrapSafePointEvidence() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2,
        contract: exceptionThread(id: 2),
        runtime: exceptionRuntime(id: 2),
        jobs: &jobs)
      else {
        Issue.record("second-thread admission failed")
        return
      }
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(startExceptionThread(&lifecycle, second))
      #expect(lifecycle.setProcessExceptionChannel(to: 20) == true)

      var reports = 0
      var events: [String] = []
      var routed: [UInt64] = []
      let outcome = withExceptionMessage(kind: .tagCheck, faultingAddress: 0x4141) { message in
        lifecycle.deliverException(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: 50,
          resources: exceptionResources(),
          sendCrashReport: { reported in
            #expect(reported.runtimeCode == TIRRuntimeFault.tagCheck)
            events.append("send")
          },
          deliver: { channel, deliveredMessage in
            routed.append(channel)
            #expect(deliveredMessage.runtimeCode == TIRRuntimeFault.tagCheck)
            #expect(deliveredMessage.faultingAddress == 0x4141)
            return .unavailable
          },
          recordCrashReport: { reported in
            #expect(reported.runtimeCode == TIRRuntimeFault.tagCheck)
            reports += 1
            events.append("record")
            // Report persistence failure is diagnostic evidence, never a veto
            // that would leave the unhandled fault's process alive.
            return false
          },
          alreadyAtSafePoint: { _ in
            events.append("sweep")
            return false
          })
      }

      guard case .some(.processTerminated(let effects, let sweep, let reportRecorded)) = outcome else {
        Issue.record("unhandled exception did not claim process crash")
        return
      }
      #expect(reports == 1 && !reportRecorded)
      // The process reporter and system record edges are both complete before
      // death condemnation begins querying safe-point evidence for the
      // independent running member, in the canonical unhandled finish order.
      #expect(events == ["send", "record", "sweep"])
      // Zero-valued thread/job absence sentinels must not become object lane
      // zero; only the live process and system lanes are offered here.
      #expect(routed == [20, 50])
      #expect(effects.reason == .crashed)
      #expect(effects.exitCode == Int64(TIRRuntimeFault.tagCheck))
      // The faulting main thread is already at the trap safe point and ends in
      // the sweep; the independent second running thread still owes its own
      // architecture/scheduler safe point.
      #expect(sweep.visited == 2)
      #expect(sweep.stoppedAtSafePoint == 1)
      #expect(sweep.stopRequests == 1)
      #expect(lifecycle.processExceptionChannel == 0)
      #expect(lifecycle.setProcessExceptionChannel(to: 21) == false)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.endCause == .processTerminationRequested)
      #expect(lifecycle.threadSnapshot(of: second)?.phase == .stopping)
      #expect(lifecycle.commitTermination(
        closeHandles: { _ in true }, releaseMemory: { _ in true },
        notifyObservers: { _ in true }, updateJobAccounting: { _ in true }
      ) == .awaitingThreadStop(activeThreads: 1))
    }
  }
}

@Test func backingFailureReportsMemoryErrorThenClaimsCrashWithTrapSafePointEvidence() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2,
        contract: exceptionThread(id: 2),
        runtime: exceptionRuntime(id: 2),
        jobs: &jobs)
      else {
        Issue.record("second-thread admission failed")
        return
      }
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(startExceptionThread(&lifecycle, second))
      #expect(lifecycle.setProcessExceptionChannel(to: 20) == true)

      var events: [String] = []
      let outcome = withBackingFailureEvidence { evidence in
        lifecycle.terminateForBackingFailure(
          evidence,
          faulting: lifecycle.mainThread,
          resources: exceptionResources(),
          jobs: &jobs,
          sendCrashReport: { reported in
            #expect(reported.faultingAddress == 0xfeed_0000)
            #expect(reported.registers.wordCount == PublicCrashRegisterShape.wordCount(for: .aarch64))
            #expect(reported.backtrace.count == 2)
            events.append("send")
          },
          recordCrashReport: { reported in
            #expect(reported.faultingAddress == 0xfeed_0000)
            events.append("record")
            return true
          },
          alreadyAtSafePoint: { _ in
            events.append("sweep")
            return false
          })
      }

      guard case .some(.processTerminated(let effects, let sweep, let reportRecorded)) = outcome else {
        Issue.record("backing failure did not claim process crash")
        return
      }
      #expect(reportRecorded)
      // The reporter and system-record edges finish before death condemnation
      // queries safe-point evidence, in the same canonical order as an
      // unhandled exception. No exception lane delivery exists on this path.
      #expect(events == ["send", "record", "sweep"])
      #expect(effects.reason == .crashed)
      #expect(effects.exitCode == 0)
      #expect(sweep.visited == 2)
      #expect(sweep.stoppedAtSafePoint == 1)
      #expect(sweep.stopRequests == 1)
      #expect(lifecycle.processExceptionChannel == 0)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.endCause == .processTerminationRequested)
      #expect(lifecycle.threadSnapshot(of: second)?.phase == .stopping)
    }
  }
}

@Test func backingFailureRejectsWrongISAVectorBeforeAnyReportOrDeath() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      var events: [String] = []
      let outcome = withBackingFailureEvidence(isa: .x64) { evidence in
        lifecycle.terminateForBackingFailure(
          evidence,
          faulting: lifecycle.mainThread,
          resources: exceptionResources(),
          jobs: &jobs,
          sendCrashReport: { _ in events.append("send") },
          recordCrashReport: { _ in
            events.append("record")
            return true
          })
      }
      #expect(outcome == .invalidEvidence)
      #expect(events.isEmpty)
      #expect(lifecycle.isTerminated == false)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.phase == .running)
    }
  }
}

@Test func backingFailureRequiresOwnedRunningFaultingThreadBeforeReports() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      var reports = 0
      let notStarted = withBackingFailureEvidence { evidence in
        lifecycle.terminateForBackingFailure(
          evidence,
          faulting: lifecycle.mainThread,
          resources: exceptionResources(),
          jobs: &jobs,
          recordCrashReport: { _ in
            reports += 1
            return true
          })
      }
      #expect(notStarted == .invalidFaultingState)
      #expect(reports == 0)

      let bogus = try #require(ThreadExecutionToken(id: 999, generation: 1))
      let foreign = withBackingFailureEvidence { evidence in
        lifecycle.terminateForBackingFailure(
          evidence,
          faulting: bogus,
          resources: exceptionResources(),
          jobs: &jobs,
          recordCrashReport: { _ in
            reports += 1
            return true
          })
      }
      #expect(foreign == .invalidToken)
      #expect(reports == 0)
      #expect(lifecycle.isTerminated == false)
    }
  }
}

@Test func systemCrashHandlerIsFinalLaneAndCanTerminateOnlyTheFaultingThread() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2,
        contract: exceptionThread(id: 2),
        runtime: exceptionRuntime(id: 2),
        jobs: &jobs)
      else {
        Issue.record("second-thread admission failed")
        return
      }
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(startExceptionThread(&lifecycle, second))
      #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)

      var delivered: [UInt64] = []
      let outcome = withExceptionMessage { message in
        lifecycle.deliverException(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: 50,
          resources: exceptionResources(),
          deliver: { channel, _ in
            delivered.append(channel)
            return channel == 50 ? .terminateThread : .unavailable
          },
          recordCrashReport: { _ in
            Issue.record("a handled system-lane exception must not record a crash report")
            return false
          })
      }

      #expect(outcome == .threadTerminated(channel: 50, processTermination: nil))
      #expect(delivered == [30, 50])
      #expect(lifecycle.isTerminated == false)
      #expect(lifecycle.liveThreadCount == 1)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.endCause == .exceptionTerminated)
      #expect(lifecycle.threadSnapshot(of: second)?.phase == .running)
    }
  }
}

@Test func retiredThreadGenerationDoesNotInheritExceptionLane() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2,
        contract: exceptionThread(id: 2),
        runtime: exceptionRuntime(id: 2),
        jobs: &jobs)
      else {
        Issue.record("second-thread admission failed")
        return
      }
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(startExceptionThread(&lifecycle, second))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      let old = lifecycle.mainThread

      let outcome = withExceptionMessage { message in
        lifecycle.deliverException(
          message,
          faulting: old,
          jobs: &jobs,
          systemCrashHandler: nil,
          resources: exceptionResources(),
          deliver: { channel, _ in channel == 10 ? .terminateThread : .unavailable },
          recordCrashReport: { _ in false })
      }
      #expect(outcome == .threadTerminated(channel: 10, processTermination: nil))
      #expect(lifecycle.threadExceptionChannel(of: old) == nil)
      let drain = lifecycle.drainEndedThreads(maximum: 1) { token in token == old }
      #expect(drain.retired == 1)

      guard case .admitted(let replacement) = lifecycle.admitThread(
        id: 1,
        contract: exceptionThread(id: 1),
        runtime: exceptionRuntime(id: 1),
        jobs: &jobs)
      else {
        Issue.record("replacement admission failed")
        return
      }
      #expect(replacement.id == old.id)
      #expect(replacement.generation != old.generation)
      #expect(lifecycle.threadExceptionChannel(of: replacement) == 0)
      #expect(lifecycle.setThreadExceptionChannel(of: replacement, to: 11) == true)
      #expect(lifecycle.threadExceptionChannel(of: replacement) == 11)
    }
  }
}

@Test func terminatedOrNonrunningThreadsDoNotOfferExceptionLanes() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      var delivered = 0
      var reports = 0
      let suspendedOutcome = withExceptionMessage { message in
        lifecycle.deliverException(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: 50,
          resources: exceptionResources(),
          deliver: { _, _ in
            delivered += 1
            return .resumeThread
          },
          recordCrashReport: { _ in
            reports += 1
            return true
          })
      }
      #expect(suspendedOutcome == .invalidFaultingState)
      #expect(delivered == 0 && reports == 0)

      let missing = ThreadExecutionToken(id: 99, generation: 1)!
      let missingOutcome = withExceptionMessage { message in
        lifecycle.deliverException(
          message,
          faulting: missing,
          jobs: &jobs,
          systemCrashHandler: 50,
          resources: exceptionResources(),
          deliver: { _, _ in
            delivered += 1
            return .resumeThread
          },
          recordCrashReport: { _ in
            reports += 1
            return true
          })
      }
      #expect(missingOutcome == .invalidToken)
      #expect(delivered == 0 && reports == 0)

      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setProcessExceptionChannel(to: 20) == true)
      guard case .claimed = lifecycle.terminate(.processExit, terminationCode: 77, resources: exceptionResources(), jobs: &jobs) else {
        Issue.record("process exit claim failed")
        return
      }
      #expect(lifecycle.processExceptionChannel == 0)
      let terminatedOutcome = withExceptionMessage { message in
        lifecycle.deliverException(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: 50,
          resources: exceptionResources(),
          deliver: { _, _ in
            delivered += 1
            return .resumeThread
          },
          recordCrashReport: { _ in
            reports += 1
            return true
          })
      }
      #expect(terminatedOutcome == .processAlreadyTerminated)
      #expect(delivered == 0 && reports == 0)

      let stale = ThreadExecutionToken(id: 1, generation: 999)!
      let staleOutcome = withExceptionMessage { message in
        lifecycle.deliverException(
          message,
          faulting: stale,
          jobs: &jobs,
          systemCrashHandler: 50,
          resources: exceptionResources(),
          deliver: { _, _ in .resumeThread },
          recordCrashReport: { _ in true })
      }
      #expect(staleOutcome == .processAlreadyTerminated)
    }
  }
}

@Test func missingOwningJobIsCompositionCorruptionNotDelivery() throws {
  var jobStorage = [JobSlot](repeating: JobSlot(), count: 1)
  try jobStorage.withUnsafeMutableBufferPointer { buffer in
    var jobs = JobTable(storage: buffer)
    #expect(jobs.createRoot(id: 1, policy: exceptionPolicy()) == true)
    try withExceptionLifecycle { lifecycle in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      var deliveries = 0
      let outcome = withExceptionMessage { message in
        lifecycle.deliverException(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: 50,
          resources: exceptionResources(),
          deliver: { _, _ in
            deliveries += 1
            return .resumeThread
          },
          recordCrashReport: { _ in true })
      }
      #expect(outcome == .inconsistentJobMembership)
      #expect(deliveries == 0)
      #expect(lifecycle.isTerminated == false)
    }
  }
}

@Test func captureComposesFrameBacktraceIntoDeliveredExceptionMessage() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)

      let framePointer: UInt64 = 0x8000
      let returnAddress: UInt64 = 0x1abc
      let memory: [UInt64: UInt64] = [
        framePointer: 0,
        framePointer + 8: returnAddress,
      ]
      var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      registers[0] = 77
      registers[29] = framePointer
      registers[32] = 0x1100
      var backtraceStorage = [UInt64](repeating: 0, count: 8)
      var deliveredBacktrace: [UInt64] = []

      let result = registers.withUnsafeBufferPointer { registerBuffer in
        backtraceStorage.withUnsafeMutableBufferPointer { backtraceBuffer in
          lifecycle.captureAndDeliverException(
            faulting: lifecycle.mainThread,
            kind: .permission,
            faultingAddress: 0x2222,
            interruptedPC: 0x1100,
            framePointer: framePointer,
            registers: registerBuffer,
            backtraceStorage: backtraceBuffer,
            jobs: &jobs,
            systemCrashHandler: nil,
            resources: exceptionResources(),
            readWord: { memory[$0] },
            deliver: { channel, message in
              #expect(channel == 10)
              deliveredBacktrace = Array(message.backtrace)
              return .resumeThread
            },
            recordCrashReport: { _ in false })
        }
      }

      #expect(result.outcome == .threadResumed(channel: 10))
      #expect(result.backtraceCapture.complete)
      #expect(result.backtraceCapture.frameCount == 2)
      #expect(deliveredBacktrace == [0x1100, returnAddress])
      #expect(lifecycle.isTerminated == false)
    }
  }
}

@Test func malformedFrameChainStillDeliversProvedExceptionPrefix() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      registers[29] = 0x8004
      registers[32] = 0x1200
      var backtraceStorage = [UInt64](repeating: 0, count: 4)
      var deliveredBacktrace: [UInt64] = []
      let result = registers.withUnsafeBufferPointer { registerBuffer in
        backtraceStorage.withUnsafeMutableBufferPointer { backtraceBuffer in
          lifecycle.captureAndDeliverException(
            faulting: lifecycle.mainThread,
            kind: .alignment,
            faultingAddress: 0x3333,
            interruptedPC: 0x1200,
            framePointer: 0x8004,
            registers: registerBuffer,
            backtraceStorage: backtraceBuffer,
            jobs: &jobs,
            systemCrashHandler: nil,
            resources: exceptionResources(),
            readWord: { _ in
              Issue.record("a misaligned frame pointer must be rejected before memory reads")
              return 0
            },
            deliver: { channel, message in
              #expect(channel == 10)
              deliveredBacktrace = Array(message.backtrace)
              return .resumeThread
            },
            recordCrashReport: { _ in false })
        }
      }

      #expect(result.outcome == .threadResumed(channel: 10))
      #expect(result.backtraceCapture.termination == .misalignedFramePointer)
      #expect(result.backtraceCapture.frameCount == 1)
      #expect(deliveredBacktrace == [0x1200])
      #expect(lifecycle.isTerminated == false)
    }
  }
}

@Test func invalidCaptureEvidenceDoesNotRouteOrTerminate() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      let registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      var backtraceStorage = [UInt64](repeating: 0, count: 4)
      var deliveries = 0
      var reports = 0
      let result = registers.withUnsafeBufferPointer { registerBuffer in
        backtraceStorage.withUnsafeMutableBufferPointer { backtraceBuffer in
          lifecycle.captureAndDeliverException(
            faulting: lifecycle.mainThread,
            kind: .undefinedInstruction,
            faultingAddress: 0,
            interruptedPC: 0,
            framePointer: 0,
            registers: registerBuffer,
            backtraceStorage: backtraceBuffer,
            jobs: &jobs,
            systemCrashHandler: 50,
            resources: exceptionResources(),
            readWord: { _ in 0 },
            deliver: { _, _ in
              deliveries += 1
              return .resumeThread
            },
            recordCrashReport: { _ in
              reports += 1
              return true
            })
        }
      }

      #expect(result.outcome == .invalidExceptionEvidence)
      #expect(result.backtraceCapture.termination == .invalidProgramCounter)
      #expect(deliveries == 0 && reports == 0)
      #expect(lifecycle.isTerminated == false)
    }
  }
}

@Test func streamedJobLanesMatchBufferedNearestFirstOrder() throws {
  try withExceptionJobs(capacity: 8) { jobs in
    #expect(jobs.createJob(parent: 2, id: 3, policy: exceptionPolicy()) == true)
    #expect(jobs.createJob(parent: 3, id: 4, policy: exceptionPolicy()) == true)
    #expect(jobs.setExceptionChannel(of: 1, to: 10) == true)
    #expect(jobs.setExceptionChannel(of: 3, to: 30) == true)
    #expect(jobs.setExceptionChannel(of: 4, to: 40) == true)

    var streamed: [UInt64] = []
    let completed = jobs.forEachExceptionChannel(of: 4) { channel in
      streamed.append(channel)
      return true
    }
    var buffered = [UInt64](repeating: 0, count: 4)
    let count = buffered.withUnsafeMutableBufferPointer { buffer in
      jobs.exceptionChannelChain(of: 4, into: buffer)
    }
    #expect(completed)
    #expect(count == 3)
    #expect(streamed == Array(buffered[..<3]))
    #expect(streamed == [40, 30, 10])

    var stopped: [UInt64] = []
    let stoppedEarly = jobs.forEachExceptionChannel(of: 4) { channel in
      stopped.append(channel)
      return false
    }
    #expect(!stoppedEarly)
    #expect(stopped == [40])
  }
}

@Test func deepJobExceptionRoutingStreamsAtScaleWithoutScratch() throws {
  let depth = 1_024
  var storage = [JobSlot](repeating: JobSlot(), count: depth + 1)
  try storage.withUnsafeMutableBufferPointer { buffer in
    var jobs = JobTable(storage: buffer)
    #expect(jobs.createRoot(id: 1, policy: exceptionPolicy()) == true)
    var parent: UInt64 = 1
    for level in 1...depth {
      let id = level == depth ? 2 : 10_000 + UInt64(level)
      #expect(jobs.createJob(parent: parent, id: id, policy: exceptionPolicy()) == true)
      parent = id
    }
    #expect(parent == 2)
    #expect(jobs.setExceptionChannel(of: 1, to: 99) == true)

    try withExceptionLifecycle { lifecycle in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      var deliveries = 0
      var lastOutcome: ProcessExceptionDeliveryOutcome?
      measureKernelOperations {
        let outcome = withExceptionMessage { message in
          lifecycle.deliverException(
            message,
            faulting: lifecycle.mainThread,
            jobs: &jobs,
            systemCrashHandler: nil,
            resources: exceptionResources(),
            deliver: { channel, _ in
              deliveries += 1
              return channel == 99 ? .resumeThread : .unavailable
            },
            recordCrashReport: { _ in false })
        }
        lastOutcome = outcome
      }
      #expect(lastOutcome == .threadResumed(channel: 99))
      #expect(deliveries == 10)
      #expect(lifecycle.isTerminated == false)
    }
  }
}

@Test func exceptionThreadTerminationReleasesRealtimeReservation() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      guard case .installed(let contract) = lifecycle.setThreadRealtime(
        of: lifecycle.mainThread, period: 10_000_000, computation: 1_000_000,
        constraint: 1_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("realtime installation before exception termination failed")
        return
      }
      #expect(jobs.realtimeUsedPpb(for: 2) == contract.reservationPpb)
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      let outcome = withExceptionMessage { message in
        lifecycle.deliverException(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: nil,
          resources: exceptionResources(),
          deliver: { channel, _ in channel == 10 ? .terminateThread : .unavailable },
          recordCrashReport: { _ in false })
      }
      guard case .some(.threadTerminated(_, let processTermination)) = outcome else {
        Issue.record("exception handler did not terminate the realtime thread")
        return
      }
      #expect(processTermination?.reason == .lastThreadExited)
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)
      #expect(jobs.realtimeUsedPpb(for: 1) == 0)
    }
  }
}

@Test func laneTypedDeliveryCarriesExactLaneFactsThroughTheTrapBoundary() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      #expect(lifecycle.setProcessExceptionChannel(to: 20) == true)
      #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)
      #expect(jobs.setExceptionChannel(of: 1, to: 40) == true)

      var delivered: [(UInt64, ExceptionOfferLane)] = []
      let outcome = withExceptionMessage { message in
        lifecycle.deliverExceptionLanes(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: 50,
          threadKoid: 0x1111,
          processKoid: 0x2222,
          resources: exceptionResources(),
          deliver: { channel, lane, _ in
            delivered.append((channel, lane))
            return .unavailable
          },
          recordCrashReport: { _ in false })
      }

      guard case .processTerminated = outcome else {
        Issue.record("expected process termination, got \(outcome)")
        return
      }
      #expect(delivered.count == 5)
      #expect(delivered[0] == (10, .thread(threadKoid: 0x1111)))
      #expect(delivered[1] == (20, .process(processKoid: 0x2222)))
      #expect(delivered[2] == (30, .job(jobKoid: 2)))
      #expect(delivered[3] == (40, .job(jobKoid: 1)))
      #expect(delivered[4] == (50, .systemCrashHandler))
      #expect(lifecycle.isTerminated == true)
    }
  }
}

@Test func laneTypedTerminationAnswerEndsTheFaultingThreadAtTheSameBoundary() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)

      var lanes: [ExceptionOfferLane] = []
      let outcome = withExceptionMessage { message in
        lifecycle.deliverExceptionLanes(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: nil,
          threadKoid: 0x1111,
          processKoid: 0x2222,
          resources: exceptionResources(),
          deliver: { _, lane, _ in
            lanes.append(lane)
            return .terminateThread
          },
          recordCrashReport: { _ in false })
      }

      guard case .threadTerminated(let channel, let processTermination) = outcome else {
        Issue.record("expected thread termination, got \(outcome)")
        return
      }
      #expect(channel == 10)
      #expect(lanes == [.thread(threadKoid: 0x1111)])
      // The main thread is the process's only thread, so ending it is the
      // ordinary last-thread-exited death, exactly as in channel-only delivery.
      #expect(processTermination != nil)
    }
  }
}

@Test func offerPublicationInsideLaneTypedDeliveryProducesCanonicalBytesAtTheTrapBoundary() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10) == true)
      #expect(jobs.setExceptionChannel(of: 2, to: 30) == true)

      var offers: [(ExceptionOfferLane, [UInt8])] = []
      let outcome = withExceptionMessage { message in
        lifecycle.deliverExceptionLanes(
          message,
          faulting: lifecycle.mainThread,
          jobs: &jobs,
          systemCrashHandler: nil,
          threadKoid: 0x1111,
          processKoid: 0x2222,
          resources: exceptionResources(),
          deliver: { _, lane, laneMessage in
            var bytes = [UInt8](repeating: 0, count: 1024)
            let written = bytes.withUnsafeMutableBytes { output in
              ExceptionOfferPublication.writeProjectingDiagnostic(
                exchange: 0xAA55,
                lane: lane,
                message: laneMessage,
                isa: .aarch64,
                threadKoid: 0x1111,
                processKoid: 0x2222,
                into: output)
            }
            guard case .written(let count) = written else { return .unavailable }
            offers.append((lane, Array(bytes[0..<count])))
            return .unavailable
          },
          recordCrashReport: { _ in false })
      }

      guard case .processTerminated = outcome else {
        Issue.record("expected process termination, got \(outcome)")
        return
      }
      #expect(offers.count == 2)
      for (lane, bytes) in offers {
        let parsed = bytes.withUnsafeBytes { ExceptionOfferWire.parse($0) }
        guard case .valid(let offer) = parsed else {
          Issue.record("offer for \(lane) did not parse: \(parsed)")
          return
        }
        #expect(offer.lane == lane)
        #expect(offer.threadKoid == 0x1111)
        #expect(offer.processKoid == 0x2222)
        #expect(offer.registerCount == 34)
      }
    }
  }
}

@Test func crashReportPublicationLifecycleSendsCanonicalReportBeforeRecording() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      let outcome = withExceptionMessage(kind: .tagCheck, faultingAddress: 0xfeed) { message in
        var events: [String] = []
        var transported: [UInt8] = []
        var observed: [CrashReportTransportOutcome] = []
        var scratch = [UInt8](repeating: 0, count: 1024)
        let result = scratch.withUnsafeMutableBytes { reportOutput in
          lifecycle.deliverExceptionWithProjectedCrashReportPublication(
            message,
            faulting: lifecycle.mainThread,
            jobs: &jobs,
            systemCrashHandler: nil,
            threadKoid: 0x1111,
            processKoid: 0x2222,
            resources: exceptionResources(),
            reportOutput: reportOutput,
            sendReportBytes: { bytes in
              events.append("send")
              transported = Array(bytes)
              return true
            },
            observeCrashReportOutcome: { outcome in
              observed.append(outcome)
            },
            deliver: { _, _, _ in .unavailable },
            recordCrashReport: { _ in
              events.append("record")
              return true
            })
        }
        return (result, events, transported, observed)
      }
      guard let outcome else {
        Issue.record("message construction failed")
        return
      }
      let expectedCount = 64 + 34 * 8 + 2 * 8
      guard case .processTerminated(_, _, let crashReportRecorded) = outcome.0 else {
        Issue.record("expected process termination, got \(outcome.0)")
        return
      }
      #expect(crashReportRecorded)
      #expect(outcome.1 == ["send", "record"])
      #expect(outcome.3 == [.sent(byteCount: expectedCount)])
      #expect(outcome.2.count == expectedCount)
      let parsed = outcome.2.withUnsafeBytes { CrashReportWire.parse($0) }
      guard case .valid(let report) = parsed else {
        Issue.record("crash report did not parse: \(parsed)")
        return
      }
      #expect(report.cause == .exception(.tagCheck))
      #expect(report.threadKoid == 0x1111)
      #expect(report.faultingAddress == 0xfeed)
      #expect(report.registerCount == 34)
      #expect(report.backtraceCount == 2)
    }
  }
}

@Test func crashReportPublicationLifecycleRejectsISAMismatchedVectorBeforeRouting() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      let outcome = withExceptionMessage { message in
        let x64Words = [UInt64](repeating: 0, count: 27)
        let vector = x64Words.withUnsafeBufferPointer {
          PublicCrashRegisterVector(isa: .x64, words: $0)!
        }
        var calls = 0
        var scratch = [UInt8](repeating: 0, count: 1024)
        let result = scratch.withUnsafeMutableBytes { reportOutput in
          lifecycle.deliverExceptionWithCrashReportPublication(
            message,
            faulting: lifecycle.mainThread,
            jobs: &jobs,
            systemCrashHandler: nil,
            threadKoid: 0x1111,
            processKoid: 0x2222,
            resources: exceptionResources(),
            registers: vector,
            reportOutput: reportOutput,
            sendReportBytes: { _ in
              calls += 1
              return true
            },
            deliver: { _, _, _ in
              calls += 1
              return .unavailable
            },
            recordCrashReport: { _ in
              calls += 1
              return true
            })
        }
        return (result, calls)
      }
      guard let outcome else {
        Issue.record("message construction failed")
        return
      }
      #expect(outcome.0 == .invalidExceptionEvidence)
      #expect(outcome.1 == 0)
    }
  }
}

@Test func backingFailurePublicationLifecycleReportsMemoryErrorBeforeRecording() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      let outcome = withBackingFailureEvidence(faultingAddress: 0xbad0) { evidence in
        var events: [String] = []
        var transported: [UInt8] = []
        var observed: [CrashReportTransportOutcome] = []
        var scratch = [UInt8](repeating: 0, count: 1024)
        let result = scratch.withUnsafeMutableBytes { reportOutput in
          lifecycle.terminateForBackingFailureWithCrashReportPublication(
            evidence,
            faulting: lifecycle.mainThread,
            threadKoid: 0x1111,
            resources: exceptionResources(),
            jobs: &jobs,
            reportOutput: reportOutput,
            sendReportBytes: { bytes in
              events.append("send")
              transported = Array(bytes)
              return false
            },
            observeCrashReportOutcome: { outcome in
              observed.append(outcome)
            },
            recordCrashReport: { _ in
              events.append("record")
              return true
            })
        }
        return (result, events, transported, observed)
      }
      guard let outcome else {
        Issue.record("backing-failure evidence construction failed")
        return
      }
      let expectedCount = 64 + 34 * 8 + 2 * 8
      guard case .processTerminated(_, _, let crashReportRecorded) = outcome.0 else {
        Issue.record("expected backing-failure termination, got \(outcome.0)")
        return
      }
      #expect(crashReportRecorded)
      #expect(outcome.1 == ["send", "record"])
      #expect(outcome.3 == [.transportRefused(byteCount: expectedCount)])
      let parsed = outcome.2.withUnsafeBytes { CrashReportWire.parse($0) }
      guard case .valid(let report) = parsed else {
        Issue.record("backing-failure report did not parse: \(parsed)")
        return
      }
      #expect(report.cause == .memoryError)
      #expect(report.threadKoid == 0x1111)
      #expect(report.faultingAddress == 0xbad0)
      #expect(report.registerCount == 34)
      #expect(report.backtraceCount == 2)
    }
  }
}

@Test func backingFailurePublicationLifecycleRejectsZeroThreadKoidBeforeMutation() throws {
  try withExceptionLifecycle { lifecycle in
    try withExceptionJobs { jobs in
      #expect(startExceptionThread(&lifecycle, lifecycle.mainThread))
      let outcome = withBackingFailureEvidence { evidence in
        var calls = 0
        var scratch = [UInt8](repeating: 0, count: 1024)
        let result = scratch.withUnsafeMutableBytes { reportOutput in
          lifecycle.terminateForBackingFailureWithCrashReportPublication(
            evidence,
            faulting: lifecycle.mainThread,
            threadKoid: 0,
            resources: exceptionResources(),
            jobs: &jobs,
            reportOutput: reportOutput,
            sendReportBytes: { _ in
              calls += 1
              return true
            },
            recordCrashReport: { _ in
              calls += 1
              return true
            })
        }
        return (result, calls)
      }
      guard let outcome else {
        Issue.record("backing-failure evidence construction failed")
        return
      }
      #expect(outcome.0 == .invalidEvidence)
      #expect(outcome.1 == 0)
    }
  }
}
