import TarwinTaskCore
import Testing

private enum LifecycleTestFailure: Error {
  case construction
}

private func lifecycleKey(_ low: UInt64) -> ProcessKey128 {
  ProcessKey128(low: low, high: low + 1)
}

private func lifecycleKeys() -> ProcessKeySet {
  ProcessKeySet(
    ia: lifecycleKey(101), ib: lifecycleKey(201), da: lifecycleKey(301),
    db: lifecycleKey(401), ga: lifecycleKey(501))
}

private func lifecycleLaunch(_ isa: TaskISA) -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: isa,
    identity: ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false),
    entitlements: 0, entitlementCeiling: 0, keys: lifecycleKeys(),
    memoryTagging: .disabled, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: isa, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14)!
}

private func lifecycleThread(
  _ isa: TaskISA = .aarch64, id: UInt64, tcb: UInt64? = nil
) -> ThreadCreateContract {
  let page = isa.pageSize
  let base = page * (32 + id * 16)
  let stackBytes = page * 8
  let top = base + stackBytes
  let sp = isa == .x64 ? top - 8 : top
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: stackBytes, isa: isa)!
  return ThreadCreateContract(
    isa: isa, entry: 0x1100, argument: 0, stackPointer: sp, tcb: tcb ?? (0x40_0000 + id * 0x1000),
    userStackBase: base, userStackBytes: stackBytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: isa),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}

private func lifecycleRuntime(_ isa: TaskISA = .aarch64, id: UInt64) -> ThreadRuntimeState {
  ThreadRuntimeState(isa: isa, tcb: 0x40_0000 + id * 0x1000)!
}

private func lifecycleResources(job: UInt64 = 2) -> ProcessResourceSummary {
  ProcessResourceSummary(
    handlesToClose: 3, memoryBytesToRelease: 128 * 1024,
    observersToNotify: 2, job: job)!
}

private func lifecyclePolicy(maxThreads: UInt32, realtimeLimitPpb: UInt64 = .max) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: maxThreads, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false,
    realtimeLimitPpb: realtimeLimitPpb)!
}

private func withLifecycle<T>(
  capacity: Int,
  mainQoS: UInt8 = 2,
  initiallySuspended: Bool = false,
  _ body: (inout ProcessExecutionLifecycle) throws -> T
) throws -> T {
  var storage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: capacity)
  return try storage.withUnsafeMutableBufferPointer { buffer in
    guard var lifecycle = ProcessExecutionLifecycle(
      threadStorage: buffer,
      launch: lifecycleLaunch(.aarch64),
      job: 2,
      isMain: true,
      startTime: 123_456,
      initialResidentBytes: 128 * 1024,
      initialMappedBytes: 256 * 1024,
      mainThreadID: 1,
      mainThreadContract: lifecycleThread(id: 1),
      mainThreadRuntime: lifecycleRuntime(id: 1),
      mainThreadQoS: mainQoS,
      initiallySuspended: initiallySuspended)
    else { throw LifecycleTestFailure.construction }
    return try body(&lifecycle)
  }
}

private func withJobs<T>(
  maximumThreads: UInt32, _ body: (inout JobTable) throws -> T
) rethrows -> T {
  var storage = [JobSlot](repeating: JobSlot(), count: 4)
  return try storage.withUnsafeMutableBufferPointer { buffer in
    var jobs = JobTable(storage: buffer)
    let rootCreated = jobs.createRoot(id: 1, policy: lifecyclePolicy(maxThreads: maximumThreads))
    let childCreated = jobs.createJob(parent: 1, id: 2, policy: lifecyclePolicy(maxThreads: maximumThreads))
    #expect(rootCreated)
    #expect(childCreated)
    return try body(&jobs)
  }
}

private func start(
  _ lifecycle: inout ProcessExecutionLifecycle, _ token: ThreadExecutionToken
) -> Bool {
  if case .started = lifecycle.startThread(token) {
    return true
  }
  return false
}

@Test func threadMembershipAndLastExitClaimTerminationAtomically() throws {
  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      #expect(lifecycle.liveThreadCount == 1)
      #expect(lifecycle.admitThread(
        id: 1, contract: lifecycleThread(id: 1), runtime: lifecycleRuntime(id: 1), jobs: &jobs
      ) == .duplicateIdentifier)
      #expect(lifecycle.liveThreadCount == 1)
      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs)
      else {
        Issue.record("valid second-thread admission failed")
        return
      }
      #expect(lifecycle.liveThreadCount == 2)
      #expect(lifecycle.activeThreadCount == 2)

      #expect(lifecycle.admitThread(
        id: 3, contract: lifecycleThread(id: 3), runtime: lifecycleRuntime(id: 3), jobs: &jobs
      ) == .jobLimitExceeded)
      #expect(lifecycle.liveThreadCount == 2)

      #expect(start(&lifecycle, lifecycle.mainThread))
      #expect(start(&lifecycle, second))
      #expect(lifecycle.requestThreadStop(second, resources: lifecycleResources(), jobs: &jobs) == .stopRequested)
      #expect(lifecycle.completeThreadStop(second, resources: lifecycleResources(), jobs: &jobs)
        == .ended(processEmpty: false, termination: nil))
      #expect(lifecycle.liveThreadCount == 1)

      let end = lifecycle.threadExited(lifecycle.mainThread, code: -42, resources: lifecycleResources(), jobs: &jobs)
      guard case .ended(let processEmpty, let termination) = end else {
        Issue.record("main-thread exit did not end the process")
        return
      }
      #expect(processEmpty)
      #expect(termination?.reason == .lastThreadExited)
      #expect(termination?.exitCode == -42)
      #expect(lifecycle.isTerminated == true)
      #expect(lifecycle.liveThreadCount == 0)

      var order: [ProcessTerminationStep] = []
      let commit = lifecycle.commitTermination(
        closeHandles: { count in
          #expect(count == 3)
          order.append(.closeHandles)
          return true
        },
        releaseMemory: { bytes in
          #expect(bytes == 128 * 1024)
          order.append(.releaseMemory)
          return true
        },
        notifyObservers: { count in
          #expect(count == 2)
          order.append(.notifyObservers)
          return true
        },
        updateJobAccounting: { job in
          #expect(job == 2)
          order.append(.updateJobAccounting)
          return true
        })
      #expect(commit == .complete)
      #expect(order == [.closeHandles, .releaseMemory, .notifyObservers, .updateJobAccounting])
    }
  }
}


@Test func processSuspensionIsManageAuthorizedAndGatesDispatchExactly() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    #expect(lifecycle.visibleState == .created)
    let initiallyUnsuspended = lifecycle.isSuspended
    #expect(!initiallyUnsuspended)
    #expect(lifecycle.suspend(authorizedWithManage: false) == .unauthorized)
    let stillUnsuspended = lifecycle.isSuspended
    #expect(!stillUnsuspended)
    #expect(lifecycle.suspend(authorizedWithManage: true) == .suspended)
    #expect(lifecycle.suspend(authorizedWithManage: true) == .alreadySuspended)
    #expect(lifecycle.visibleState == .suspended)

    let mainStart = lifecycle.startThread(lifecycle.mainThread)
    #expect(mainStart == .startedButSuspended)
    #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.visibleState == .running)
    #expect(lifecycle.restoreContract(for: lifecycle.mainThread) == nil)
    #expect(lifecycle.visibleState == .suspended)

    #expect(lifecycle.resume(authorizedWithManage: false) == .unauthorized)
    let stillSuspended = lifecycle.isSuspended
    #expect(stillSuspended)
    #expect(lifecycle.resume(authorizedWithManage: true) == .resumed)
    #expect(lifecycle.resume(authorizedWithManage: true) == .alreadyResumed)
    #expect(lifecycle.visibleState == .running)
    #expect(lifecycle.restoreContract(for: lifecycle.mainThread) != nil)

    #expect(lifecycle.suspend(authorizedWithManage: true) == .suspended)
    withJobs(maximumThreads: 1) { jobs in
      guard case .claimed = lifecycle.terminate(
      .processExit, terminationCode: 19, resources: lifecycleResources(), jobs: &jobs)
    else {
      Issue.record("process exit was not accepted")
      return
    }
    #expect(lifecycle.resume(authorizedWithManage: true) == .processTerminated)
    #expect(lifecycle.visibleState == .running)
    #expect(lifecycle.completeThreadStop(lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
      == .ended(processEmpty: true, termination: nil))
    #expect(lifecycle.commitTermination(
      closeHandles: { _ in true }, releaseMemory: { _ in true },
      notifyObservers: { _ in true }, updateJobAccounting: { _ in true }
    ) == .complete)
      #expect(lifecycle.visibleState == .terminated)
    }
  }
}

@Test func initiallySuspendedLaunchCannotDispatchUntilManageResume() throws {
  try withLifecycle(capacity: 1, initiallySuspended: true) { lifecycle in
    let launchInitiallySuspended = lifecycle.isSuspended
    #expect(launchInitiallySuspended)
    #expect(lifecycle.visibleState == .suspended)
    let mainStart = lifecycle.startThread(lifecycle.mainThread)
    #expect(mainStart == .startedButSuspended)
    #expect(lifecycle.restoreContract(for: lifecycle.mainThread) == nil)
    #expect(lifecycle.resume(authorizedWithManage: true) == .resumed)
    #expect(lifecycle.visibleState == .running)
    #expect(lifecycle.restoreContract(for: lifecycle.mainThread) != nil)
  }
}

@Test func processSuspensionScaleGateDoesNotEnumerateMembership() throws {
  let threads = 1_024
  do {
    try withLifecycle(capacity: threads) { lifecycle in
      withJobs(maximumThreads: UInt32(threads)) { jobs in
        var admitted: [ThreadExecutionToken] = [lifecycle.mainThread]
        admitted.reserveCapacity(threads)
        for id in 2...UInt64(threads) {
          guard case .admitted(let token) = lifecycle.admitThread(
            id: id, contract: lifecycleThread(id: id), runtime: lifecycleRuntime(id: id), jobs: &jobs
          ) else {
            Issue.record("scale suspension admission failed")
            return
          }
          admitted.append(token)
        }

        // The measured operation is only the process-level control edge. A
        // regression that scans the fixed member population is therefore not
        // hidden inside the equally large admission or verification work.
        measureKernelOperations {
          #expect(lifecycle.suspend(authorizedWithManage: true) == .suspended)
          #expect(lifecycle.resume(authorizedWithManage: true) == .resumed)
        }

        #expect(lifecycle.suspend(authorizedWithManage: true) == .suspended)
        var heldStarts = 0
        for token in admitted {
          if lifecycle.startThread(token) == .startedButSuspended {
            heldStarts += 1
          }
        }
        #expect(heldStarts == threads)
        #expect(lifecycle.visibleState == .suspended)
        var charged = 0
        for token in admitted {
          if lifecycle.chargeThreadCPU(1, to: token) { charged += 1 }
        }
        #expect(charged == threads)
        #expect(lifecycle.cpuTime == UInt64(threads))
        #expect(lifecycle.resume(authorizedWithManage: true) == .resumed)
        var dispatchable = 0
        for token in admitted where lifecycle.restoreContract(for: token) != nil {
          dispatchable += 1
        }
        #expect(dispatchable == threads)
      }
    }
  } catch {
    Issue.record("scale suspension lifecycle construction failed")
  }
}

@Test func invalidMainThreadQoSFailsConstructionBeforePublication() {
  var storage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 1)
  let invalidRejected = storage.withUnsafeMutableBufferPointer { buffer in
    guard let lifecycle = ProcessExecutionLifecycle(
      threadStorage: buffer,
      launch: lifecycleLaunch(.aarch64),
      job: 2,
      isMain: true,
      startTime: 123_456,
      initialResidentBytes: 128 * 1024,
      initialMappedBytes: 256 * 1024,
      mainThreadID: 1,
      mainThreadContract: lifecycleThread(id: 1),
      mainThreadRuntime: lifecycleRuntime(id: 1),
      mainThreadQoS: 6)
    else { return true }
    _ = lifecycle.liveThreadCount
    return false
  }
  #expect(invalidRejected)
}

@Test func threadInformationUpdatesComposeAtomicallyAndStopAtProcessDeath() throws {
  try withLifecycle(capacity: 2, mainQoS: 1) { lifecycle in
    withJobs(maximumThreads: 4) { jobs in
      #expect(lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2),
        jobs: &jobs, qos: 6
      ) == .invalidQoS)
      #expect(lifecycle.liveThreadCount == 1)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.visibleState == .created)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 1)
      #expect(start(&lifecycle, lifecycle.mainThread))

      let qosAccepted = lifecycle.setThreadRequestedQoS(4, of: lifecycle.mainThread)
      let chargeAccepted = lifecycle.chargeThreadCPU(29, to: lifecycle.mainThread)
      let blockAccepted = lifecycle.setThreadBlocked(true, of: lifecycle.mainThread)
      #expect(qosAccepted)
      #expect(chargeAccepted)
      #expect(blockAccepted)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.visibleState == .blocked)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 4)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.cpuTime == 29)
      #expect(lifecycle.cpuTime == 29)

      let claim = lifecycle.terminate(.processExit, terminationCode: 3, resources: lifecycleResources(), jobs: &jobs)
      guard case .claimed = claim else {
        Issue.record("process exit was not accepted")
        return
      }
      let dyingQoSAccepted = lifecycle.setThreadRequestedQoS(1, of: lifecycle.mainThread)
      let dyingBlockedChargeAccepted = lifecycle.chargeThreadCPU(1, to: lifecycle.mainThread)
      let dyingUnblockAccepted = lifecycle.setThreadBlocked(false, of: lifecycle.mainThread)
      let dyingChargeAccepted = lifecycle.chargeThreadCPU(1, to: lifecycle.mainThread)
      #expect(!dyingQoSAccepted)
      #expect(!dyingBlockedChargeAccepted)
      #expect(dyingUnblockAccepted)
      #expect(dyingChargeAccepted)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.visibleState == .running)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 4)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.cpuTime == 30)
      #expect(lifecycle.cpuTime == 30)

      #expect(lifecycle.completeThreadStop(lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
        == .ended(processEmpty: true, termination: nil))
      let endedQoSAccepted = lifecycle.setThreadRequestedQoS(1, of: lifecycle.mainThread)
      let endedChargeAccepted = lifecycle.chargeThreadCPU(1, to: lifecycle.mainThread)
      let endedBlockAccepted = lifecycle.setThreadBlocked(true, of: lifecycle.mainThread)
      #expect(!endedQoSAccepted)
      #expect(!endedChargeAccepted)
      #expect(!endedBlockAccepted)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.visibleState == .terminated)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.cpuTime == 30)
      #expect(lifecycle.cpuTime == 30)

      let drain = lifecycle.drainEndedThreads(maximum: 1) { _ in true }
      #expect(drain.retired == 1)
      #expect(lifecycle.cpuTime == 30)
    }
  }
}

@Test func processCPUOverflowRefusesTheWholeAtomicCharge() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      #expect(start(&lifecycle, lifecycle.mainThread))
      let fullCharge = lifecycle.chargeThreadCPU(.max, to: lifecycle.mainThread)
      #expect(fullCharge)
      #expect(lifecycle.cpuTime == .max)
      let overflowCharge = lifecycle.chargeThreadCPU(1, to: lifecycle.mainThread)
      #expect(!overflowCharge)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.cpuTime == .max)
      #expect(lifecycle.cpuTime == .max)

      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs)
      else {
        Issue.record("second-thread admission failed")
        return
      }
      #expect(start(&lifecycle, second))
      let secondOverflowCharge = lifecycle.chargeThreadCPU(1, to: second)
      #expect(!secondOverflowCharge)
      #expect(lifecycle.threadSnapshot(of: second)?.cpuTime == 0)
      #expect(lifecycle.cpuTime == .max)
    }
  }
}

@Test func processDeathClaimCondemnsThreadsBeforeEffectsCommit() throws {
  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 4) { jobs in
      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs)
      else {
        Issue.record("second-thread admission failed")
        return
      }
      #expect(start(&lifecycle, lifecycle.mainThread))
      #expect(start(&lifecycle, second))

      let claim = lifecycle.terminate(.processExit, terminationCode: 77, resources: lifecycleResources(), jobs: &jobs)
      guard case .claimed(let effects, let sweep) = claim else {
        Issue.record("process exit was not accepted as the first death claim")
        return
      }
      #expect(effects.reason == .processExit)
      #expect(effects.exitCode == 77)
      #expect(sweep.visited == 2)
      #expect(sweep.stopRequests == 2)
      #expect(!sweep.processEmpty)
      #expect(lifecycle.activeThreadCount == 2)
      #expect(lifecycle.liveThreadCount == 0)
      #expect(lifecycle.commitTermination(
        closeHandles: { _ in true }, releaseMemory: { _ in true },
        notifyObservers: { _ in true }, updateJobAccounting: { _ in true }
      ) == .awaitingThreadStop(activeThreads: 2))

      #expect(lifecycle.threadExited(lifecycle.mainThread, code: -42, resources: lifecycleResources(), jobs: &jobs)
        == .alreadyStopping)
      #expect(lifecycle.completeThreadStop(lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
        == .ended(processEmpty: false, termination: nil))
      #expect(lifecycle.completeThreadStop(second, resources: lifecycleResources(), jobs: &jobs)
        == .ended(processEmpty: true, termination: nil))
      #expect(lifecycle.activeThreadCount == 0)
      #expect(lifecycle.terminationEffects?.reason == .processExit)
      #expect(lifecycle.terminationEffects?.exitCode == 77)
      #expect(lifecycle.terminate(.jetsam, terminationCode: 0, resources: lifecycleResources(), jobs: &jobs) == .alreadyTerminated)

      #expect(lifecycle.commitTermination(
        closeHandles: { _ in true }, releaseMemory: { _ in true },
        notifyObservers: { _ in true }, updateJobAccounting: { _ in true }
      ) == .complete)
    }
  }
}

@Test func unauthorizedKillAndCreationRollbackDoNotInventDeathClaims() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 4) { jobs in
      #expect(lifecycle.terminate(
        .killedWithManage, terminationCode: 0, authorizedWithManage: false, resources: lifecycleResources(), jobs: &jobs
      ) == .unauthorized)
      #expect(lifecycle.isTerminated == false)
      #expect(lifecycle.activeThreadCount == 1)

      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs)
      else {
        Issue.record("second-thread admission failed")
        return
      }
      #expect(lifecycle.liveThreadCount == 2)
      #expect(lifecycle.discardBeforeStart(second, jobs: &jobs) == .ended(processEmpty: false, termination: nil))
      #expect(lifecycle.liveThreadCount == 1)
      #expect(lifecycle.isTerminated == false)
      #expect(lifecycle.endedThreadCount == 1)

      var retired: [UInt64] = []
      let drain = lifecycle.drainEndedThreads(maximum: 2) { token in
        retired.append(token.id)
        return true
      }
      #expect(drain.retired == 1)
      #expect(retired == [2])
      #expect(lifecycle.endedThreadCount == 0)
    }
  }
}

@Test func capacityAndMachineStateAdmissionFailuresRollBackMembership() throws {
  try withLifecycle(capacity: 1) { lifecycle in
    withJobs(maximumThreads: 4) { jobs in
      #expect(lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs
      ) == .capacityExhausted)
      #expect(lifecycle.liveThreadCount == 1)
      #expect(lifecycle.isTerminated == false)
    }
  }

  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 4) { jobs in
      let mismatched = ThreadRuntimeState(isa: .aarch64, tcb: 0x80_0000)!
      #expect(lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: mismatched, jobs: &jobs
      ) == .inconsistentMachineState)
      #expect(lifecycle.liveThreadCount == 1)
      #expect(lifecycle.isTerminated == false)
    }
  }
}

@Test func processLifecycleScaleSweepAndTeardownStayExact() throws {
  let threads = 4_096
  measureKernelOperations {
    do {
      try withLifecycle(capacity: threads) { lifecycle in
        withJobs(maximumThreads: UInt32(threads)) { jobs in
          var failures = 0
          for id in 2...UInt64(threads) {
            if case .admitted = lifecycle.admitThread(
              id: id, contract: lifecycleThread(id: id), runtime: lifecycleRuntime(id: id), jobs: &jobs
            ) {
            } else {
              failures += 1
            }
          }
          #expect(failures == 0)
          #expect(lifecycle.activeThreadCount == threads)
          #expect(lifecycle.liveThreadCount == UInt32(threads))

          guard case .claimed(_, let sweep) = lifecycle.terminate(
            .processExit, terminationCode: 77, resources: lifecycleResources(), jobs: &jobs)
          else {
            Issue.record("scale process termination was refused")
            return
          }
          #expect(sweep.visited == threads)
          #expect(sweep.stoppedBeforeStart == threads)
          #expect(sweep.processEmpty)
          #expect(lifecycle.activeThreadCount == 0)
          #expect(lifecycle.endedThreadCount == threads)

          var retired = 0
          while lifecycle.nextEndedThreadForTeardown() != nil {
            let drain = lifecycle.drainEndedThreads(maximum: 1_024) { _ in true }
            retired += drain.retired
            #expect(drain.refusals == 0)
          }
          #expect(retired == threads)
          #expect(lifecycle.endedThreadCount == 0)
        }
      }
    } catch {
      Issue.record("scale lifecycle construction failed")
    }
  }
}

@Test func realtimeReservationLifecycleReleasesExactlyAtEveryEndEdge() throws {
  #expect(ThreadRealtimeContract.reservationPpb(computation: 1, period: 3) == 333_333_334)
  #expect(ThreadRealtimeContract(period: 10, computation: 0, constraint: 1) == nil)
  #expect(ThreadRealtimeContract(period: 10, computation: 6, constraint: 5) == nil)

  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 3) { jobs in
      let unentitled = lifecycle.setThreadRealtime(
        of: lifecycle.mainThread, period: 10_000_000, computation: 2_000_000,
        constraint: 5_000_000, realtimeEntitled: false, jobs: &jobs)
      #expect(unentitled == .notEntitled)
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)

      guard case .installed(let contract) = lifecycle.setThreadRealtime(
        of: lifecycle.mainThread, period: 10_000_000, computation: 2_000_000,
        constraint: 5_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("valid realtime reservation was refused")
        return
      }
      #expect(contract.reservationPpb == 200_000_000)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == contract)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 5)
      #expect(jobs.realtimeUsedPpb(for: 2) == 200_000_000)
      #expect(jobs.realtimeUsedPpb(for: 1) == 200_000_000)

      guard case .installed(let replacement) = lifecycle.setThreadRealtime(
        of: lifecycle.mainThread, period: 10_000_000, computation: 1_000_000,
        constraint: 5_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("valid realtime replacement was refused")
        return
      }
      #expect(replacement.reservationPpb == 100_000_000)
      #expect(jobs.realtimeUsedPpb(for: 2) == 100_000_000)

      #expect(start(&lifecycle, lifecycle.mainThread))
      let end = lifecycle.threadExited(
        lifecycle.mainThread, code: 7, resources: lifecycleResources(), jobs: &jobs)
      guard case .ended(let processEmpty, let termination) = end else {
        Issue.record("realtime main-thread exit did not end")
        return
      }
      #expect(processEmpty)
      #expect(termination?.reason == .lastThreadExited)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == nil)
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)
      #expect(jobs.realtimeUsedPpb(for: 1) == 0)
    }
  }
}

@Test func realtimeCreationRollbackAndProcessSweepKeepJobAccountingExact() throws {
  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 3) { jobs in
      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs)
      else {
        Issue.record("second-thread admission failed")
        return
      }
      guard case .installed(let rollbackContract) = lifecycle.setThreadRealtime(
        of: second, period: 10_000_000, computation: 1_000_000,
        constraint: 1_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("rollback reservation was refused")
        return
      }
      #expect(jobs.realtimeUsedPpb(for: 2) == rollbackContract.reservationPpb)
      let rollbackEnd = lifecycle.discardBeforeStart(second, jobs: &jobs)
      #expect(rollbackEnd == .ended(processEmpty: false, termination: nil))
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)

      guard case .admitted(let third) = lifecycle.admitThread(
        id: 3, contract: lifecycleThread(id: 3), runtime: lifecycleRuntime(id: 3), jobs: &jobs),
        case .installed = lifecycle.setThreadRealtime(
          of: lifecycle.mainThread, period: 10_000_000, computation: 1_000_000,
          constraint: 1_000_000, realtimeEntitled: true, jobs: &jobs),
        case .installed = lifecycle.setThreadRealtime(
          of: third, period: 10_000_000, computation: 1_000_000,
          constraint: 1_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("process-sweep realtime setup failed")
        return
      }
      #expect(jobs.realtimeUsedPpb(for: 2) == 200_000_000)
      guard case .claimed(_, let sweep) = lifecycle.terminate(
        .processExit, terminationCode: 4, resources: lifecycleResources(), jobs: &jobs)
      else {
        Issue.record("realtime process termination was refused")
        return
      }
      #expect(sweep.visited == 2)
      #expect(sweep.processEmpty)
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)
      #expect(jobs.realtimeUsedPpb(for: 1) == 0)
    }
  }
}

@Test func realtimeReleaseAtScaleDoesNotScanOrLeakStoppedGenerations() throws {
  let threads = 1_024
  measureKernelOperations {
    do {
      try withLifecycle(capacity: threads) { lifecycle in
        withJobs(maximumThreads: UInt32(threads)) { jobs in
          var tokens: [ThreadExecutionToken] = [lifecycle.mainThread]
          for id in 2...UInt64(threads) {
            guard case .admitted(let token) = lifecycle.admitThread(
              id: id, contract: lifecycleThread(id: id), runtime: lifecycleRuntime(id: id), jobs: &jobs)
            else {
              Issue.record("scale realtime admission failed")
              return
            }
            tokens.append(token)
          }
          for token in tokens {
            guard case .installed = lifecycle.setThreadRealtime(
              of: token, period: 10_000_000, computation: 1_000,
              constraint: 1_000, realtimeEntitled: true, jobs: &jobs)
            else {
              Issue.record("scale realtime installation failed")
              return
            }
          }
          guard let reservation = ThreadRealtimeContract(
            period: 10_000_000, computation: 1_000, constraint: 1_000)?.reservationPpb
          else {
            Issue.record("scale reservation construction failed")
            return
          }
          #expect(jobs.realtimeUsedPpb(for: 2) == reservation * UInt64(threads))
          guard case .claimed(_, let sweep) = lifecycle.terminate(
            .jetsam, terminationCode: 0, resources: lifecycleResources(), jobs: &jobs)
          else {
            Issue.record("scale realtime termination was refused")
            return
          }
          #expect(sweep.visited == threads)
          #expect(sweep.processEmpty)
          #expect(jobs.realtimeUsedPpb(for: 2) == 0)
          #expect(jobs.realtimeUsedPpb(for: 1) == 0)
        }
      }
    } catch {
      Issue.record("scale realtime lifecycle construction failed")
    }
  }
}

@Test func realtimeThermalRevocationDropsToUserInteractiveAndReleasesOnce() throws {
  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 3) { jobs in
      guard case .installed(let contract) = lifecycle.setThreadRealtime(
        of: lifecycle.mainThread, period: 10_000_000, computation: 2_000_000,
        constraint: 5_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("realtime installation before revocation was refused")
        return
      }
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 5)
      #expect(jobs.realtimeUsedPpb(for: 2) == contract.reservationPpb)

      let revocation = lifecycle.revokeThreadRealtime(of: lifecycle.mainThread, jobs: &jobs)
      #expect(revocation == .revoked(reservationPpb: contract.reservationPpb))
      // The thermal drop is exactly the report LibTessera requires through
      // ThreadInfo: no reservation and the UserInteractive class, in one edge.
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == nil)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 4)
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)
      #expect(jobs.realtimeUsedPpb(for: 1) == 0)

      // Repeating the thermal decision is not new evidence and must not debit
      // the job a second time.
      #expect(lifecycle.revokeThreadRealtime(of: lifecycle.mainThread, jobs: &jobs) == .noReservation)
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)

      // A later voluntary exit releases nothing further: revocation already
      // owned the exact once-only release for this generation.
      #expect(start(&lifecycle, lifecycle.mainThread))
      let end = lifecycle.threadExited(
        lifecycle.mainThread, code: 0, resources: lifecycleResources(), jobs: &jobs)
      guard case .ended = end else {
        Issue.record("post-revocation exit did not end")
        return
      }
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)
      #expect(jobs.realtimeUsedPpb(for: 1) == 0)
    }
  }
}

@Test func realtimeRevocationRefusalsAndReinstallKeepExecutionStateExact() throws {
  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 3) { jobs in
      // A thread that never held a reservation has nothing to revoke, and a
      // stale token is distinct from both that and a stopped generation.
      #expect(lifecycle.revokeThreadRealtime(of: lifecycle.mainThread, jobs: &jobs) == .noReservation)
      if let stale = ThreadExecutionToken(id: 99, generation: 1) {
        #expect(lifecycle.revokeThreadRealtime(of: stale, jobs: &jobs) == .invalidToken)
      }

      guard case .installed(let contract) = lifecycle.setThreadRealtime(
        of: lifecycle.mainThread, period: 10_000_000, computation: 1_000_000,
        constraint: 1_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("realtime installation for refusal pass was refused")
        return
      }
      #expect(start(&lifecycle, lifecycle.mainThread))

      // Admit the reinstall subject before membership can empty: ending the
      // main thread while it is the only member would claim process death and
      // close admission before the reinstall half of this test runs.
      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs)
      else {
        Issue.record("second-thread admission for reinstall pass failed")
        return
      }

      // A thread under kill authority has its release owned by the end edge;
      // revocation must neither steal nor duplicate that release.
      let stop = lifecycle.requestThreadStop(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
      #expect(stop == .stopRequested)
      #expect(lifecycle.revokeThreadRealtime(of: lifecycle.mainThread, jobs: &jobs) == .badState)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == contract)
      #expect(jobs.realtimeUsedPpb(for: 2) == contract.reservationPpb)

      let completion = lifecycle.completeThreadStop(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
      guard case .ended = completion else {
        Issue.record("safe-point completion after refused revocation did not end")
        return
      }
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)
      #expect(lifecycle.revokeThreadRealtime(of: lifecycle.mainThread, jobs: &jobs) == .badState)

      // Revocation is not a permanent denial: an ordinary thread can admit a
      // fresh reservation later through the entitled installation path.
      guard case .installed = lifecycle.setThreadRealtime(
        of: second, period: 10_000_000, computation: 1_000_000,
        constraint: 1_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("realtime installation on second thread was refused")
        return
      }
      #expect(lifecycle.revokeThreadRealtime(of: second, jobs: &jobs)
        == .revoked(reservationPpb: contract.reservationPpb))
      guard case .installed = lifecycle.setThreadRealtime(
        of: second, period: 10_000_000, computation: 1_000_000,
        constraint: 1_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("reinstallation after revocation was refused")
        return
      }
      #expect(lifecycle.threadSnapshot(of: second)?.requestedQoS == 5)
      #expect(jobs.realtimeUsedPpb(for: 2) == contract.reservationPpb)
    }
  }
}

@Test func realtimeRevocationAtScaleReleasesWithoutScanning() throws {
  let threads = 1_024
  measureKernelOperations {
    do {
      try withLifecycle(capacity: threads) { lifecycle in
        withJobs(maximumThreads: UInt32(threads)) { jobs in
          var tokens: [ThreadExecutionToken] = [lifecycle.mainThread]
          for id in 2...UInt64(threads) {
            guard case .admitted(let token) = lifecycle.admitThread(
              id: id, contract: lifecycleThread(id: id), runtime: lifecycleRuntime(id: id), jobs: &jobs)
            else {
              Issue.record("scale revocation admission failed")
              return
            }
            tokens.append(token)
          }
          for token in tokens {
            guard case .installed = lifecycle.setThreadRealtime(
              of: token, period: 10_000_000, computation: 1_000,
              constraint: 1_000, realtimeEntitled: true, jobs: &jobs)
            else {
              Issue.record("scale revocation installation failed")
              return
            }
          }
          guard let reservation = ThreadRealtimeContract(
            period: 10_000_000, computation: 1_000, constraint: 1_000)?.reservationPpb
          else {
            Issue.record("scale revocation reservation construction failed")
            return
          }
          #expect(jobs.realtimeUsedPpb(for: 2) == reservation * UInt64(threads))
          // Thermal pressure withdraws admission generation by generation.
          // Each revocation is one exact serialized edge over its own slot and
          // the job ancestry; nothing scans the registry capacity or the
          // slots of unrelated generations.
          for token in tokens {
            #expect(lifecycle.revokeThreadRealtime(of: token, jobs: &jobs)
              == .revoked(reservationPpb: reservation))
          }
          #expect(jobs.realtimeUsedPpb(for: 2) == 0)
          #expect(jobs.realtimeUsedPpb(for: 1) == 0)
          for token in tokens {
            #expect(lifecycle.threadSnapshot(of: token)?.realtime == nil)
            #expect(lifecycle.threadSnapshot(of: token)?.requestedQoS == 4)
          }
        }
      }
    } catch {
      Issue.record("scale revocation lifecycle construction failed")
    }
  }
}
