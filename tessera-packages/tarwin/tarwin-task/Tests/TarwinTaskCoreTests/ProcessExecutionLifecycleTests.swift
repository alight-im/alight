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

private func lifecycleLaunch(
  _ isa: TaskISA, requiredIsaFeatures: UInt64 = 0,
  entitlements: UInt64 = 0, entitlementCeiling: UInt64 = .max,
  isMain: Bool = true, initialMainThreadQoS: UInt8 = 2,
  startSuspended: Bool = false
) -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: isa,
    identity: ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
      isMain: isMain),
    entitlements: entitlements, entitlementCeiling: entitlementCeiling, keys: lifecycleKeys(),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: isa, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14,
    requiredIsaFeatures: requiredIsaFeatures, initialMainThreadQoS: initialMainThreadQoS,
    startSuspended: startSuspended)!
}

private func lifecycleThreadGeometry(
  _ isa: TaskISA = .aarch64, id: UInt64
) -> (base: UInt64, bytes: UInt64, top: UInt64, tcb: UInt64) {
  let page = isa.pageSize
  let base = page * (32 + id * 16)
  let bytes = page * 8
  let top = base + bytes
  // Keep the default control block just beyond the stack it belongs to. A
  // fixed process-wide address range eventually overlaps these per-id scale
  // geometries, especially with x64's smaller pages, which would make the
  // test input invalid before it can exercise the behavior under test.
  return (base, bytes, top, top + page)
}

private func lifecycleThread(
  _ isa: TaskISA = .aarch64, id: UInt64, tcb: UInt64? = nil
) -> ThreadCreateContract {
  let page = isa.pageSize
  let geometry = lifecycleThreadGeometry(isa, id: id)
  let sp = isa == .x64 ? geometry.top - 8 : geometry.top
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: geometry.bytes, isa: isa)!
  return ThreadCreateContract(
    isa: isa, entry: 0x1100, argument: 0, stackPointer: sp, tcb: tcb ?? geometry.tcb,
    userStackBase: geometry.base, userStackBytes: geometry.bytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: isa),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}

private func lifecycleRuntime(_ isa: TaskISA = .aarch64, id: UInt64) -> ThreadRuntimeState {
  ThreadRuntimeState(
    isa: isa, tcb: lifecycleThreadGeometry(isa, id: id).tcb,
    availableUnits: .architecturallyPossible(for: isa))!
}

private func lifecycleResources(job: UInt64 = 2) -> ProcessResourceSummary {
  ProcessResourceSummary(
    handlesToClose: 3, memoryBytesToRelease: 128 * 1024,
    observersToNotify: 2, job: job)!
}

private func lifecyclePolicy(
  maxThreads: UInt32, realtimeLimitPpb: UInt64 = .max,
  qosCeiling: UInt8 = 5, entitlementCeiling: UInt64 = .max, denials: UInt32 = 0
) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: qosCeiling,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: maxThreads, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: entitlementCeiling, killOnClose: false,
    denials: denials, realtimeLimitPpb: realtimeLimitPpb)!
}

private func withLifecycle<T>(
  capacity: Int,
  mainQoS: UInt8 = 2,
  initiallySuspended: Bool = false,
  launch: ProcessLaunchContract? = nil,
  _ body: (inout ProcessExecutionLifecycle) throws -> T
) throws -> T {
  var storage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: capacity)
  var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
  return try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
    var jobs = JobTable(storage: jobBuffer)
    guard jobs.createRoot(id: 1, policy: lifecyclePolicy(maxThreads: UInt32(capacity))),
      jobs.createJob(parent: 1, id: 2, policy: lifecyclePolicy(maxThreads: UInt32(capacity)))
    else { throw LifecycleTestFailure.construction }
    return try storage.withUnsafeMutableBufferPointer { buffer in
      guard var lifecycle = ProcessExecutionLifecycle(
        threadStorage: buffer,
        launch: launch ?? lifecycleLaunch(
          .aarch64, initialMainThreadQoS: mainQoS, startSuspended: initiallySuspended),
        job: 2,
        processObjectKoid: 77,
        jobs: jobs,
        startTime: 123_456,
        initialResidentBytes: 128 * 1024,
        initialMappedBytes: 256 * 1024,
        mainThreadID: 1,
        mainThreadContract: lifecycleThread(id: 1),
        mainThreadRuntime: lifecycleRuntime(id: 1))
      else { throw LifecycleTestFailure.construction }
      return try body(&lifecycle)
    }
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

@Test func directThreadKillIsAcceptedOnceForStartedLiveThread() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      #expect(lifecycle.requestDirectThreadKill(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs) == .badState)
      #expect(lifecycle.activeThreadCount == 1)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.phase == .suspended)

      #expect(start(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.requestDirectThreadKill(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs) == .stopRequested)
      #expect(lifecycle.requestDirectThreadKill(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs) == .badState)
      #expect(lifecycle.activeThreadCount == 1)
      #expect(lifecycle.completeThreadStop(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
        == .ended(processEmpty: true, termination: ProcessTerminationEffects(
          reason: .lastThreadExited, exitCode: 0, resources: lifecycleResources())))
    }
  }

  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      guard case .admitted(let second) = lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs)
      else {
        Issue.record("second-thread admission failed")
        return
      }
      #expect(start(&lifecycle, lifecycle.mainThread))
      #expect(start(&lifecycle, second))
      #expect(lifecycle.requestDirectThreadKill(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs) == .stopRequested)
      #expect(lifecycle.completeThreadStop(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
        == .ended(processEmpty: false, termination: nil))
      #expect(lifecycle.requestDirectThreadKill(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs) == .badState)
      #expect(lifecycle.activeThreadCount == 1)
      #expect(lifecycle.isTerminated == false)
    }
  }

  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      #expect(start(&lifecycle, lifecycle.mainThread))
      guard case .claimed = lifecycle.terminate(
        .killedWithManage, terminationCode: 0,
        authorizedWithManage: true, resources: lifecycleResources(), jobs: &jobs)
      else {
        Issue.record("process termination was not accepted")
        return
      }
      #expect(lifecycle.requestDirectThreadKill(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs) == .badState)
      #expect(lifecycle.activeThreadCount == 1)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.phase == .stopping)
    }
  }

  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      #expect(start(&lifecycle, lifecycle.mainThread))
      let outcome = lifecycle.requestDirectThreadKill(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs
      ) { _ in true }
      guard case .stoppedAtSafePoint(let processEmpty, let termination) = outcome else {
        Issue.record("direct kill did not use exact safe-point evidence")
        return
      }
      #expect(processEmpty)
      #expect(termination?.reason == .lastThreadExited)
      #expect(lifecycle.activeThreadCount == 0)
    }
  }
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
    #expect(launchInitiallySuspended && lifecycle.launch.startSuspended)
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
          if lifecycle.chargeThreadCPU(1, to: token, now: 1, jobs: &jobs) { charged += 1 }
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

@Test func immutableMainThreadQoSIsPublishedInInitialThreadInformation() throws {
  try withLifecycle(capacity: 1, mainQoS: 4) { lifecycle in
    #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 4)
  }
}

@MainActor @Test func initialMainThreadConstructionUsesTheExactJobCeilings() {
  func construct(
    rootPolicy: JobPolicy, childPolicy: JobPolicy,
    launch: ProcessLaunchContract? = nil, mainQoS: UInt8 = 2,
    processObjectKoid: UInt64 = 77,
    tightenRootTo tightenedRootPolicy: JobPolicy? = nil,
    killChildFirst: Bool = false
  ) -> Bool {
    var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 1)
    var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
    return jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
      var jobs = JobTable(storage: jobBuffer)
      guard jobs.createRoot(id: 1, policy: rootPolicy),
        jobs.createJob(parent: 1, id: 2, policy: childPolicy)
      else { return false }
      if let tightenedRootPolicy {
        guard jobs.tightenPolicy(of: 1, to: tightenedRootPolicy) == .tightened else { return false }
      }
      if killChildFirst { _ = jobs.kill(2) }
      return threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
        guard let lifecycle = ProcessExecutionLifecycle(
          threadStorage: threadBuffer,
          launch: launch ?? lifecycleLaunch(.aarch64, initialMainThreadQoS: mainQoS),
          job: 2,
          processObjectKoid: processObjectKoid,
          jobs: jobs,
          startTime: 1,
          initialResidentBytes: 1,
          initialMappedBytes: 1,
          mainThreadID: 1,
          mainThreadContract: lifecycleThread(id: 1),
          mainThreadRuntime: lifecycleRuntime(id: 1))
        else { return false }
        return lifecycle.liveThreadCount == 1
      }
    }
  }

  let wide = lifecyclePolicy(maxThreads: 1)
  let qosCappedRoot = lifecyclePolicy(maxThreads: 1, qosCeiling: 3)
  let entitlementCappedChild = lifecyclePolicy(maxThreads: 1, entitlementCeiling: 0x1)
  let launchDeniedChild = lifecyclePolicy(maxThreads: 1, denials: JobPolicy.denyLaunch)
  let entitledLaunch = lifecycleLaunch(.aarch64, entitlements: 0x2)

  #expect(construct(rootPolicy: wide, childPolicy: wide))
  #expect(!construct(
    rootPolicy: wide, childPolicy: wide, mainQoS: 4,
    tightenRootTo: qosCappedRoot))
  #expect(construct(
    rootPolicy: wide, childPolicy: wide, mainQoS: 3,
    tightenRootTo: qosCappedRoot))
  #expect(!construct(rootPolicy: wide, childPolicy: entitlementCappedChild, launch: entitledLaunch))
  #expect(!construct(rootPolicy: wide, childPolicy: launchDeniedChild))
  #expect(!construct(rootPolicy: wide, childPolicy: wide, killChildFirst: true))
  #expect(!construct(rootPolicy: wide, childPolicy: wide, processObjectKoid: 0))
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

      let qosAccepted = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 4, realtimeEntitled: false, jobs: &jobs
      ) { _, _ in (result: (), commit: true) }
      let chargeAccepted = lifecycle.chargeThreadCPU(29, to: lifecycle.mainThread, now: 10, jobs: &jobs)
      let blockAccepted = lifecycle.setThreadBlocked(true, of: lifecycle.mainThread)
      guard case .committed = qosAccepted else {
        Issue.record("runnable QoS transaction did not commit")
        return
      }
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
      let dyingQoSAccepted = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 1, realtimeEntitled: false, jobs: &jobs
      ) { _, _ in (result: (), commit: true) }
      let dyingBlockedChargeAccepted = lifecycle.chargeThreadCPU(1, to: lifecycle.mainThread, now: 11, jobs: &jobs)
      let dyingUnblockAccepted = lifecycle.setThreadBlocked(false, of: lifecycle.mainThread)
      let dyingChargeAccepted = lifecycle.chargeThreadCPU(1, to: lifecycle.mainThread, now: 11, jobs: &jobs)
      guard case .processTerminated = dyingQoSAccepted else {
        Issue.record("terminated process accepted QoS replacement")
        return
      }
      #expect(!dyingBlockedChargeAccepted)
      #expect(dyingUnblockAccepted)
      #expect(dyingChargeAccepted)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.visibleState == .running)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 4)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.cpuTime == 30)
      #expect(lifecycle.cpuTime == 30)

      #expect(lifecycle.completeThreadStop(lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
        == .ended(processEmpty: true, termination: nil))
      let endedQoSAccepted = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 1, realtimeEntitled: false, jobs: &jobs
      ) { _, _ in (result: (), commit: true) }
      let endedChargeAccepted = lifecycle.chargeThreadCPU(1, to: lifecycle.mainThread, now: 11, jobs: &jobs)
      let endedBlockAccepted = lifecycle.setThreadBlocked(true, of: lifecycle.mainThread)
      guard case .processTerminated = endedQoSAccepted else {
        Issue.record("ended thread accepted QoS replacement")
        return
      }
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
      let fullCharge = lifecycle.chargeThreadCPU(.max, to: lifecycle.mainThread, now: 10, jobs: &jobs)
      #expect(fullCharge)
      #expect(lifecycle.cpuTime == .max)
      let overflowCharge = lifecycle.chargeThreadCPU(1, to: lifecycle.mainThread, now: 11, jobs: &jobs)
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
      let secondOverflowCharge = lifecycle.chargeThreadCPU(1, to: second, now: 11, jobs: &jobs)
      #expect(!secondOverflowCharge)
      #expect(lifecycle.threadSnapshot(of: second)?.cpuTime == 0)
      #expect(lifecycle.cpuTime == .max)
    }
  }
}

@Test func cpuAdmissionSettlementComposesJobProcessAndThreadAtomically() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      #expect(start(&lifecycle, lifecycle.mainThread))
      switch lifecycle.admitThreadCPU(100, for: lifecycle.mainThread, now: 10, jobs: &jobs) {
      case .admitted(let admission):
        #expect(lifecycle.cpuTime == 0)
        #expect(jobs.cpuTime(of: 2) == 0)
        #expect(lifecycle.settleThreadCPU(
          admission, consumed: 40, for: lifecycle.mainThread, jobs: &jobs) == .settled)
      default:
        Issue.record("thread CPU admission failed")
      }
      #expect(lifecycle.cpuTime == 40)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.cpuTime == 40)
      #expect(jobs.cpuTime(of: 2) == 40)
      #expect(jobs.cpuUsedInCurrentWindow(of: 2, now: 11) == 40)

      switch lifecycle.admitThreadCPU(20, for: lifecycle.mainThread, now: 12, jobs: &jobs) {
      case .admitted(let unused):
        #expect(lifecycle.cancelThreadCPUAdmission(unused, jobs: &jobs) == .cancelled)
      default:
        Issue.record("cancellable thread CPU admission failed")
      }
      #expect(lifecycle.cpuTime == 40)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.cpuTime == 40)
      #expect(jobs.cpuTime(of: 2) == 40)

      switch lifecycle.admitThreadCPU(20, for: lifecycle.mainThread, now: 12, jobs: &jobs) {
      case .admitted(let zero):
        #expect(lifecycle.settleThreadCPU(
          zero, consumed: 0, for: lifecycle.mainThread, jobs: &jobs) == .settled)
      default:
        Issue.record("zero-length thread CPU admission failed")
      }
      #expect(lifecycle.cpuTime == 40)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.cpuTime == 40)
      #expect(jobs.cpuTime(of: 2) == 40)

      let threadBlocked = lifecycle.setThreadBlocked(true, of: lifecycle.mainThread)
      #expect(threadBlocked)
      switch lifecycle.admitThreadCPU(20, for: lifecycle.mainThread, now: 13, jobs: &jobs) {
      case .threadNotChargeable:
        break
      case .admitted(let unexpected):
        _ = lifecycle.cancelThreadCPUAdmission(unexpected, jobs: &jobs)
        Issue.record("a blocked thread admitted CPU execution")
      default:
        Issue.record("blocked-thread CPU admission failed for the wrong reason")
      }
      #expect(lifecycle.cpuTime == 40)
      #expect(jobs.cpuTime(of: 2) == 40)
    }
  }
}

@Test func resourceAndJobKillProofRefuseCrossJobTerminationAttribution() throws {
  try withLifecycle(capacity: 1) { lifecycle in
    withJobs(maximumThreads: 1) { jobs in
      let crossJob = lifecycleResources(job: 1)
      #expect(lifecycle.threadExited(lifecycle.mainThread, code: 0, resources: crossJob, jobs: &jobs) == .inconsistentProcessMembership)
      #expect(lifecycle.requestThreadStop(lifecycle.mainThread, resources: crossJob, jobs: &jobs) == .inconsistentProcessMembership)
      #expect(lifecycle.terminate(.processExit, terminationCode: 0, resources: crossJob, jobs: &jobs) == .inconsistentProcessMembership)
      #expect(lifecycle.isTerminated == false)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.phase == .suspended)

      #expect(lifecycle.terminate(.jobKilled, terminationCode: 0, resources: lifecycleResources(), jobs: &jobs) == .inconsistentProcessMembership)
      #expect(lifecycle.isTerminated == false)
      #expect(jobs.kill(2) == .changed)
      guard case .claimed(let effects, _) = lifecycle.terminate(
        .jobKilled, terminationCode: 0, resources: lifecycleResources(), jobs: &jobs)
      else {
        Issue.record("terminal job proof did not admit its exact job-kill claim")
        return
      }
      #expect(effects.reason == .jobKilled)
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
      let mismatched = ThreadRuntimeState(
        isa: .aarch64, tcb: 0x80_0000, availableUnits: .architecturallyPossible(for: .aarch64))!
      #expect(lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: mismatched, jobs: &jobs
      ) == .inconsistentMachineState)
      let divergentEvidence = ThreadRuntimeState(
        isa: .aarch64, tcb: 0x40_0000 + 2 * 0x1000, availableUnits: [.sme])!
      #expect(lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: divergentEvidence, jobs: &jobs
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

@Test func realtimeSchedulerTransactionCommitsAndRollsBackAcrossAllOwners() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      var mutations = 0
      let refused = lifecycle.transactThreadRealtime(
        of: lifecycle.mainThread, replacing: 0,
        period: 10_000_000, computation: 2_000_000, constraint: 5_000_000,
        realtimeEntitled: true, jobs: &jobs
      ) { contract in
        mutations += 1
        #expect(contract.reservationPpb == 200_000_000)
        return (result: 41, commit: false)
      }
      guard case .mutationRefused(let refusalEvidence) = refused else {
        Issue.record("scheduler-refused realtime transaction did not preserve its evidence")
        return
      }
      #expect(refusalEvidence == 41)
      #expect(mutations == 1)
      #expect(
        lifecycle.realtimeAdmissionTerms(for: lifecycle.mainThread, jobs: jobs)
          == TaskJobRealtimeTerms(usedPpb: 0, limitPpb: .max))
      #expect(lifecycle.realtimeAdmissionTerms(
        for: lifecycle.mainThread, replacing: 1, jobs: jobs) == nil)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == nil)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 2)
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)
      #expect(jobs.realtimeUsedPpb(for: 1) == 0)

      let committed = lifecycle.transactThreadRealtime(
        of: lifecycle.mainThread, replacing: 0,
        period: 10_000_000, computation: 2_000_000, constraint: 5_000_000,
        realtimeEntitled: true, jobs: &jobs
      ) { _ in
        mutations += 1
        return (result: 42, commit: true)
      }
      guard case .committed(let commitEvidence, let installed) = committed else {
        Issue.record("valid realtime scheduler transaction was refused")
        return
      }
      #expect(commitEvidence == 42)
      #expect(installed.reservationPpb == 200_000_000)
      #expect(mutations == 2)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == installed)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 5)
      #expect(jobs.realtimeUsedPpb(for: 2) == 200_000_000)
      #expect(jobs.realtimeUsedPpb(for: 1) == 200_000_000)
      #expect(
        lifecycle.realtimeAdmissionTerms(
          for: lifecycle.mainThread, replacing: 200_000_000, jobs: jobs)
          == TaskJobRealtimeTerms(usedPpb: 0, limitPpb: .max))
      #expect(lifecycle.realtimeAdmissionTerms(
        for: lifecycle.mainThread, replacing: 100_000_000, jobs: jobs) == nil)

      // A refused replacement restores the exact prior contract, not merely a
      // nil reservation. Job accounting likewise remains at the old charge.
      let refusedReplacement = lifecycle.transactThreadRealtime(
        of: lifecycle.mainThread, replacing: 200_000_000,
        period: 10_000_000, computation: 1_000_000, constraint: 5_000_000,
        realtimeEntitled: true, jobs: &jobs
      ) { _ in
        mutations += 1
        return (result: 43, commit: false)
      }
      guard case .mutationRefused(let replacementEvidence) = refusedReplacement else {
        Issue.record("refused realtime replacement did not preserve scheduler evidence")
        return
      }
      #expect(replacementEvidence == 43)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == installed)
      #expect(jobs.realtimeUsedPpb(for: 2) == 200_000_000)

      let replacement = lifecycle.transactThreadRealtime(
        of: lifecycle.mainThread, replacing: 200_000_000,
        period: 10_000_000, computation: 1_000_000, constraint: 5_000_000,
        realtimeEntitled: true, jobs: &jobs
      ) { _ in
        mutations += 1
        return (result: 44, commit: true)
      }
      guard case .committed(_, let replacementContract) = replacement else {
        Issue.record("valid realtime replacement transaction was refused")
        return
      }
      #expect(replacementContract.reservationPpb == 100_000_000)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == replacementContract)
      #expect(jobs.realtimeUsedPpb(for: 2) == 100_000_000)

      // Scheduler replacement evidence is authoritative input. If it does not
      // match the generationed execution ledger, the mutation is never entered
      // and neither owner is rewritten as though the stale evidence were true.
      let beforeMismatch = mutations
      let mismatched = lifecycle.transactThreadRealtime(
        of: lifecycle.mainThread, replacing: 200_000_000,
        period: 10_000_000, computation: 500_000, constraint: 5_000_000,
        realtimeEntitled: true, jobs: &jobs
      ) { _ in
        mutations += 1
        return (result: 45, commit: true)
      }
      guard case .inconsistentRealtimeAccounting = mismatched else {
        Issue.record("stale scheduler replacement evidence was not refused")
        return
      }
      #expect(mutations == beforeMismatch)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == replacementContract)
      #expect(jobs.realtimeUsedPpb(for: 2) == 100_000_000)

      let unentitled = lifecycle.transactThreadRealtime(
        of: lifecycle.mainThread, replacing: 100_000_000,
        period: 10_000_000, computation: 500_000, constraint: 5_000_000,
        realtimeEntitled: false, jobs: &jobs
      ) { _ in
        mutations += 1
        return (result: 46, commit: true)
      }
      guard case .notEntitled = unentitled else {
        Issue.record("unentitled realtime transaction was not refused before mutation")
        return
      }
      #expect(mutations == beforeMismatch)

      // Tightening below current use is valid and does not rewrite the old
      // charge, but a replacement that still exceeds the tightened ceiling is
      // job-capacity refusal before scheduler mutation rather than a partial
      // execution-state install.
      let tightening = jobs.tightenPolicy(
        of: 2, to: lifecyclePolicy(maxThreads: 2, realtimeLimitPpb: 50_000_000))
      #expect(tightening == .tightened)
      let overTightenedCeiling = lifecycle.transactThreadRealtime(
        of: lifecycle.mainThread, replacing: 100_000_000,
        period: 10_000_000, computation: 750_000, constraint: 5_000_000,
        realtimeEntitled: true, jobs: &jobs
      ) { replacement in
        mutations += 1
        #expect(replacement.reservationPpb == 75_000_000)
        return (result: 47, commit: true)
      }
      guard case .jobLimitExceeded = overTightenedCeiling else {
        Issue.record("replacement above a tightened realtime ceiling entered or misclassified refusal")
        return
      }
      #expect(mutations == beforeMismatch)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == replacementContract)
      #expect(jobs.realtimeUsedPpb(for: 2) == 100_000_000)
    }
  }
}

@Test func realtimeRevocationTransactionCommitsAndRestoresAcrossSchedulerAndJob() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      guard case .installed(let contract) = lifecycle.setThreadRealtime(
        of: lifecycle.mainThread, period: 10_000_000, computation: 2_000_000,
        constraint: 5_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("realtime installation for revocation transaction failed")
        return
      }
      var mutations = 0
      let refused = lifecycle.transactThreadRealtimeRevocation(
        of: lifecycle.mainThread, jobs: &jobs
      ) { revoked in
        mutations += 1
        #expect(revoked == contract)
        return (result: 51, commit: false)
      }
      guard case .mutationRefused(let refusalEvidence) = refused else {
        Issue.record("scheduler-refused thermal revocation did not preserve evidence")
        return
      }
      #expect(refusalEvidence == 51)
      #expect(mutations == 1)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == contract)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 5)
      #expect(jobs.realtimeUsedPpb(for: 2) == contract.reservationPpb)
      #expect(jobs.realtimeUsedPpb(for: 1) == contract.reservationPpb)

      let committed = lifecycle.transactThreadRealtimeRevocation(
        of: lifecycle.mainThread, jobs: &jobs
      ) { _ in
        mutations += 1
        return (result: 52, commit: true)
      }
      guard case .committed(let commitEvidence, let reservation) = committed else {
        Issue.record("valid thermal revocation transaction was refused")
        return
      }
      #expect(commitEvidence == 52)
      #expect(reservation == contract.reservationPpb)
      #expect(mutations == 2)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.realtime == nil)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 4)
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)
      #expect(jobs.realtimeUsedPpb(for: 1) == 0)

      let repeated = lifecycle.transactThreadRealtimeRevocation(
        of: lifecycle.mainThread, jobs: &jobs
      ) { _ in
        mutations += 1
        return (result: 53, commit: true)
      }
      guard case .noReservation = repeated else {
        Issue.record("repeated thermal revocation was not distinguished as no reservation")
        return
      }
      #expect(mutations == 2)
    }
  }
}

private func ceilingPolicy(maxThreads: UInt32, ceiling: UInt8) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: ceiling,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: maxThreads, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false,
    realtimeLimitPpb: .max)!
}

@Test func inheritedQoSCeilingGatesAdmissionMutationAndRealtimeAtomically() throws {
  try withLifecycle(capacity: 4) { lifecycle in
    withJobs(maximumThreads: 4) { jobs in
      #expect(jobs.tightenPolicy(of: 1, to: ceilingPolicy(maxThreads: 4, ceiling: 3)) == .tightened)
      let contract = lifecycleThread(id: 2)
      let runtime = lifecycleRuntime(id: 2)
      #expect(lifecycle.admitThread(
        id: 2, contract: contract, runtime: runtime, jobs: &jobs, qos: 4) == .qosCeilingExceeded)
      #expect(lifecycle.activeThreadCount == 1)
      guard case .admitted(let token) = lifecycle.admitThread(
        id: 2, contract: contract, runtime: runtime, jobs: &jobs, qos: 3)
      else {
        Issue.record("ceiling-permitted admission failed")
        return
      }
      #expect(start(&lifecycle, token))
      let aboveCeiling = lifecycle.transactThreadQoS(
        of: token, qos: 4, realtimeEntitled: false, jobs: &jobs
      ) { _, _ in (result: (), commit: true) }
      guard case .qosCeilingExceeded = aboveCeiling else {
        Issue.record("above-ceiling QoS transaction was not refused")
        return
      }
      #expect(lifecycle.threadSnapshot(of: token)?.requestedQoS == 3)
      let beneathCeiling = lifecycle.transactThreadQoS(
        of: token, qos: 2, realtimeEntitled: false, jobs: &jobs
      ) { _, _ in (result: (), commit: true) }
      guard case .committed = beneathCeiling else {
        Issue.record("ceiling-permitted QoS transaction did not commit")
        return
      }
      #expect(lifecycle.threadSnapshot(of: token)?.requestedQoS == 2)
      #expect(lifecycle.setThreadRealtime(
        of: token, period: 10_000_000, computation: 1_000, constraint: 1_000,
        realtimeEntitled: true, jobs: &jobs) == .qosCeilingExceeded)
      #expect(lifecycle.threadSnapshot(of: token)?.realtime == nil)
      #expect(jobs.realtimeUsedPpb(for: 2) == 0)
    }
  }
}

@Test func cpuFeatureProofGatesFirstStartAndMigrationRestore() throws {
  var storage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 2)
  try withJobs(maximumThreads: 2) { jobs in
    try storage.withUnsafeMutableBufferPointer { buffer in
      guard var lifecycle = ProcessExecutionLifecycle(
        threadStorage: buffer,
        launch: lifecycleLaunch(.aarch64, requiredIsaFeatures: 0b101),
        job: 2, processObjectKoid: 77, jobs: jobs, startTime: 1, initialResidentBytes: 1,
        initialMappedBytes: 1, mainThreadID: 1,
        mainThreadContract: lifecycleThread(id: 1), mainThreadRuntime: lifecycleRuntime(id: 1))
      else { throw LifecycleTestFailure.construction }
      #expect(lifecycle.startThread(lifecycle.mainThread) == .badState)
      #expect(lifecycle.startThread(lifecycle.mainThread, cpuIsaFeatures: 0b100) == .badState)
      guard case .started = lifecycle.startThread(lifecycle.mainThread, cpuIsaFeatures: 0b111) else {
        Issue.record("fully featured CPU did not start thread")
        return
      }
      #expect(lifecycle.restoreContract(for: lifecycle.mainThread, cpuIsaFeatures: 0b100) == nil)
      #expect(lifecycle.restoreContract(for: lifecycle.mainThread, cpuIsaFeatures: 0b101) != nil)
      #expect(lifecycle.restoreContract(for: lifecycle.mainThread, cpuIsaFeatures: 0b111) != nil)
    }
  }
}

@Test func threadPointerReplacementIsGeometryOwnershipAndGenerationChecked() throws {
  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 3) { jobs in
      #expect(start(&lifecycle, lifecycle.mainThread))
      let stackBase = UInt64(16 * 1024) * (32 + 16)
      let stackEnd = stackBase + UInt64(16 * 1024) * 8
      let inGuard = stackBase - 64 * 1024
      #expect(lifecycle.replaceThreadPointer(of: lifecycle.mainThread, to: 0) { _ in true } == .invalidAddress)
      #expect(lifecycle.replaceThreadPointer(of: lifecycle.mainThread, to: inGuard) { _ in true } == .invalidAddress)
      #expect(lifecycle.replaceThreadPointer(of: lifecycle.mainThread, to: stackEnd - 64) { _ in true } == .invalidAddress)
      #expect(lifecycle.replaceThreadPointer(of: lifecycle.mainThread, to: 0x41) { _ in true } == .invalidAddress)
      #expect(lifecycle.replaceThreadPointer(of: lifecycle.mainThread, to: 0x50_0000) { _ in false } == .unownedAddress)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.threadPointer == lifecycleThread(id: 1).tcb)
      #expect(lifecycle.replaceThreadPointer(of: lifecycle.mainThread, to: 0x50_0000) { _ in true } == .replaced)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.threadPointer == 0x50_0000)
      #expect(lifecycle.restoreContract(for: lifecycle.mainThread)?.threadPointer == 0x50_0000)
      #expect(lifecycle.replaceThreadPointer(of: lifecycle.mainThread, to: 0x51_0000) { _ in true } == .replaced)
      let stale = lifecycle.mainThread
      #expect(lifecycle.requestThreadStop(stale, resources: lifecycleResources(), jobs: &jobs) == .stopRequested)
      #expect(lifecycle.replaceThreadPointer(of: stale, to: 0x52_0000) { _ in true } == .badState)
      #expect(lifecycle.threadSnapshot(of: stale)?.threadPointer == 0x51_0000)
    }
  }
}

@Test func threadControlBlockCannotOverlapStackOrGuardAtCreation() {
  let page = TaskISA.aarch64.pageSize
  let base = page * (32 + 16)
  let bytes = page * 8
  let guardBytes: UInt64 = 64 * 1024
  #expect(!ThreadCreateContract.validThreadControlBlock(
    0, userStackBase: base, userStackBytes: bytes, userGuardBytes: guardBytes))
  #expect(!ThreadCreateContract.validThreadControlBlock(
    base - guardBytes, userStackBase: base, userStackBytes: bytes, userGuardBytes: guardBytes))
  #expect(!ThreadCreateContract.validThreadControlBlock(
    base + 64, userStackBase: base, userStackBytes: bytes, userGuardBytes: guardBytes))
  #expect(!ThreadCreateContract.validThreadControlBlock(
    base - guardBytes - 32, userStackBase: base, userStackBytes: bytes, userGuardBytes: guardBytes))
  #expect(ThreadCreateContract.validThreadControlBlock(
    base + bytes, userStackBase: base, userStackBytes: bytes, userGuardBytes: guardBytes))
  #expect(ThreadCreateContract.validThreadControlBlock(
    base - guardBytes - 64, userStackBase: base, userStackBytes: bytes, userGuardBytes: guardBytes))
  #expect(lifecycleThread(id: 1).tcb != 0)
}

@Test func threadPointerReplacementAtScaleUsesExactGenerationLookup() throws {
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
              Issue.record("scale replacement admission failed")
              return
            }
            tokens.append(token)
          }
          for token in tokens { #expect(start(&lifecycle, token)) }
          for (index, token) in tokens.enumerated() {
            let replacement = UInt64(0x4000_0000 + index * 0x1000)
            #expect(lifecycle.replaceThreadPointer(of: token, to: replacement) { _ in true } == .replaced)
          }
          for (index, token) in tokens.enumerated() {
            let replacement = UInt64(0x4000_0000 + index * 0x1000)
            #expect(lifecycle.threadSnapshot(of: token)?.threadPointer == replacement)
            #expect(lifecycle.restoreContract(for: token)?.threadPointer == replacement)
          }
        }
      }
    } catch {
      Issue.record("scale replacement lifecycle construction failed")
    }
  }
}

@Test func immediateSpawnAtomicallyAdmitsAndStartsOneThread() throws {
  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 3) { jobs in
      guard case .spawned(let token, let restore) = lifecycle.spawnThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs)
      else {
        Issue.record("valid immediate spawn did not start")
        return
      }
      #expect(
        lifecycle.activeThreadCount == 2
          && lifecycle.liveThreadCount == 2
          && lifecycle.threadSnapshot(of: token)?.visibleState == .running
          && restore.threadPointer == lifecycleThread(id: 2).tcb)
    }
  }
}

@Test func immediateSpawnStartRefusalLeavesNoHalfCreatedMember() throws {
  var storage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 2)
  try withJobs(maximumThreads: 2) { jobs in
    try storage.withUnsafeMutableBufferPointer { buffer in
      guard var lifecycle = ProcessExecutionLifecycle(
        threadStorage: buffer,
        launch: lifecycleLaunch(.aarch64, requiredIsaFeatures: 0b001),
        job: 2, processObjectKoid: 77, jobs: jobs, startTime: 1, initialResidentBytes: 1,
        initialMappedBytes: 1, mainThreadID: 1,
        mainThreadContract: lifecycleThread(id: 1), mainThreadRuntime: lifecycleRuntime(id: 1))
      else { throw LifecycleTestFailure.construction }
      var published = false
      var withdrawn = false
      #expect(lifecycle.spawnThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2),
        jobs: &jobs, cpuIsaFeatures: 0,
        publishBeforeStart: { _ in
          published = true
          return true
        },
        withdrawPublication: { _ in withdrawn = true }) == .startRefused)
      #expect(
        published && withdrawn
          && lifecycle.activeThreadCount == 1
          && lifecycle.liveThreadCount == 1)
    }
  }
}

@Test func immediateSpawnUnderProcessSuspensionStartsWithoutDispatchProof() throws {
  try withLifecycle(capacity: 2, initiallySuspended: true) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      guard case .spawnedButSuspended(let token) = lifecycle.spawnThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs)
      else {
        Issue.record("spawn beneath process suspension did not start")
        return
      }
      #expect(lifecycle.resume(authorizedWithManage: true) == .resumed)
      #expect(lifecycle.restoreContract(for: token) != nil)
    }
  }
}

@Test func immediateSpawnAtScaleStartsEveryAdmittedGeneration() throws {
  let threads = 1_024
  measureKernelOperations {
    do {
      try withLifecycle(capacity: threads) { lifecycle in
        withJobs(maximumThreads: UInt32(threads)) { jobs in
          var spawned = 1
          for id in 2...UInt64(threads) {
            guard case .spawned = lifecycle.spawnThread(
              id: id, contract: lifecycleThread(id: id), runtime: lifecycleRuntime(id: id), jobs: &jobs)
            else {
              Issue.record("immediate scale spawn failed")
              return
            }
            spawned += 1
          }
          #expect(spawned == threads && lifecycle.activeThreadCount == threads)
        }
      }
    } catch {
      Issue.record("immediate spawn scale lifecycle construction failed")
    }
  }
}

@Test func immediateSpawnPublishesObjectAuthorityBeforeFirstStart() throws {
  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 3) { jobs in
      var events: [String] = []
      guard case .spawned(let token, _) = lifecycle.spawnThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2), jobs: &jobs,
        publishBeforeStart: { published in
          events.append("publish:\(published.id)")
          return true
        })
      else {
        Issue.record("spawn with valid object publication refused")
        return
      }
      events.append("returned")
      #expect(
        events == ["publish:2", "returned"]
          && lifecycle.threadSnapshot(of: token)?.visibleState == .running)

      #expect(lifecycle.spawnThread(
        id: 3, contract: lifecycleThread(id: 3), runtime: lifecycleRuntime(id: 3), jobs: &jobs,
        publishBeforeStart: { published in
          events.append("publish:\(published.id)")
          return false
        },
        withdrawPublication: { withdrawn in events.append("withdraw:\(withdrawn.id)") }
      ) == .publicationRefused)
      #expect(
        events == ["publish:2", "returned", "publish:3", "withdraw:3"]
          && lifecycle.activeThreadCount == 2
          && lifecycle.liveThreadCount == 2)
    }
  }
}

@Test func wireOptionsComposeImmediateSpawnLayoutQoSAndNameOwnership() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      let name: [UInt8] = [0x77, 0x6f, 0x72, 0x6b]
      name.withUnsafeBytes { rawName in
        guard let options = ThreadSpawnOptionsContract(
          isa: .aarch64, stackSize: 0, guardSize: 0, qos: 4,
          flags: ThreadSpawnOptionsContract.detachedFlag, name: rawName,
          defaultStackSize: 128 * 1024)
        else {
          Issue.record("valid wire spawn options refused")
          return
        }
        let regionBase = TaskISA.aarch64.pageSize * 4_096
        guard case .spawned(let token, let restore) = lifecycle.spawnThread(
          id: 2, entry: 0x1100, argument: 77, regionBase: regionBase,
          options: options, availableUnits: .architecturallyPossible(for: .aarch64), jobs: &jobs)
        else {
          Issue.record("wire-composed immediate spawn failed")
          return
        }
        guard let contract = options.layout()?.contract(
          regionBase: regionBase, entry: 0x1100, argument: 77)
        else {
          Issue.record("wire layout did not rebuild its exact contract")
          return
        }
        #expect(
          restore.threadPointer == contract.tcb
            && lifecycle.threadSnapshot(of: token)?.requestedQoS == 4
            && options.detached
            && options.name.byteCount == name.count)
      }
      #expect(lifecycle.spawnThread(
        id: 3, entry: 0x1100, argument: 0, regionBase: 1,
        options: ThreadSpawnOptionsContract(
          isa: .aarch64, stackSize: 64 * 1024, guardSize: 64 * 1024, qos: 2,
          flags: 0, name: UnsafeRawBufferPointer(start: nil, count: 0),
          defaultStackSize: 128 * 1024)!,
        availableUnits: .architecturallyPossible(for: .aarch64), jobs: &jobs) == .invalidThread)
      #expect(lifecycle.activeThreadCount == 2)
    }
  }
}

@Test func immutableIdentitySuppliesTheMainProcessInformationBit() throws {
  try withLifecycle(
    capacity: 1,
    launch: lifecycleLaunch(.aarch64, isMain: false)
  ) { lifecycle in
    #expect(!lifecycle.isMain && !lifecycle.information.isMain)
  }
  try withLifecycle(capacity: 1) { lifecycle in
    #expect(lifecycle.isMain && lifecycle.information.isMain)
  }
}

@Test func processInformationDerivesExecutionIdentityAndCommitBoundaries() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      let initial = lifecycle.information
      #expect(
        initial.processId == 44 && initial.jobId == 2 && initial.appId == 3
          && initial.state == .created && initial.isMain && initial.exitCode == 0
          && initial.startTime == 123_456 && initial.cpuTime == 0 && initial.threadCount == 1
          && initial.handleCount == 1 && initial.residentBytes == 128 * 1024
          && initial.mappedBytes == 256 * 1024 && initial.terminationReason == nil)

      let handlesPublished = lifecycle.publishHandleCount(7)
      #expect(handlesPublished)
      let memoryPublished = lifecycle.publishMemoryUse(residentBytes: 64 * 1024, mappedBytes: 96 * 1024)
      #expect(memoryPublished)
      #expect(
        lifecycle.information.handleCount == 7 && lifecycle.information.residentBytes == 64 * 1024
          && lifecycle.information.mappedBytes == 96 * 1024)

      #expect(start(&lifecycle, lifecycle.mainThread))
      #expect(lifecycle.information.state == .running)
      let cpuCharged = lifecycle.chargeThreadCPU(500, to: lifecycle.mainThread, now: 1, jobs: &jobs)
      #expect(cpuCharged)
      #expect(lifecycle.information.cpuTime == 500 && lifecycle.information.threadCount == 1)
      #expect(lifecycle.suspend(authorizedWithManage: true) == .suspended)
      #expect(lifecycle.information.state == .suspended)
      #expect(lifecycle.resume(authorizedWithManage: true) == .resumed)
      #expect(lifecycle.information.state == .running)

      guard case .claimed = lifecycle.terminate(
        .processExit, terminationCode: 42, resources: lifecycleResources(), jobs: &jobs)
      else {
        Issue.record("process exit was not accepted")
        return
      }
      // The claim is exact immediately, but transitional cleanup still reports
      // running: only the completed effect sequence is the terminated public edge.
      #expect(
        lifecycle.information.exitCode == 42 && lifecycle.information.terminationReason == .exited
          && lifecycle.information.state == .running && lifecycle.information.threadCount == 1)
      #expect(
        lifecycle.commitTermination(
          closeHandles: { _ in true }, releaseMemory: { _ in true },
          notifyObservers: { _ in true }, updateJobAccounting: { _ in true }
        ) == .awaitingThreadStop(activeThreads: 1))
      #expect(
        lifecycle.completeThreadStop(lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
          == .ended(processEmpty: true, termination: nil))

      // A refused memory release stops the sequence after handles have
      // committed: the close boundary already zeroes handle count and refuses
      // later resurrection, while memory remains the last live publication.
      var memoryRefused = true
      #expect(
        lifecycle.commitTermination(
          closeHandles: { _ in true },
          releaseMemory: { _ in !memoryRefused },
          notifyObservers: { _ in true },
          updateJobAccounting: { _ in true }
        ) == .pending(.releaseMemory))
      #expect(
        lifecycle.information.handleCount == 0 && lifecycle.information.residentBytes == 64 * 1024
          && lifecycle.information.mappedBytes == 96 * 1024)
      let handlesRepublished = lifecycle.publishHandleCount(9)
      #expect(!handlesRepublished)
      #expect(lifecycle.information.handleCount == 0)
      let memoryRepublished = lifecycle.publishMemoryUse(residentBytes: 32 * 1024, mappedBytes: 48 * 1024)
      #expect(memoryRepublished)

      memoryRefused = false
      #expect(
        lifecycle.commitTermination(
          closeHandles: { _ in true },
          releaseMemory: { _ in !memoryRefused },
          notifyObservers: { _ in true },
          updateJobAccounting: { _ in true }
        ) == .complete)
      // The release commit zeroes memory even though the owner has no later
      // publication edge, and stale level state cannot resurrect either resource.
      #expect(
        lifecycle.information.state == .terminated && lifecycle.information.residentBytes == 0
          && lifecycle.information.mappedBytes == 0)
      let staleMemoryPublished = lifecycle.publishMemoryUse(residentBytes: 1, mappedBytes: 1)
      #expect(!staleMemoryPublished)
      #expect(lifecycle.information.residentBytes == 0)
    }
  }
}

@Test func processInformationTerminationReasonFollowsOnlyTheFirstClaimant() throws {
  func reasonAfterClaim(
    _ body: (inout ProcessExecutionLifecycle, inout JobTable) -> Void
  ) throws -> (ProcessInformationTerminationReason?, Int64)? {
    try withLifecycle(capacity: 1) { lifecycle in
      withJobs(maximumThreads: 1) { jobs in
        body(&lifecycle, &jobs)
        let information = lifecycle.information
        return (information.terminationReason, information.exitCode)
      }
    }
  }

  #expect(
    try reasonAfterClaim { lifecycle, jobs in
      _ = lifecycle.terminate(.processExit, terminationCode: 7, resources: lifecycleResources(), jobs: &jobs)
    }?.0 == .exited)
  #expect(
    try reasonAfterClaim { lifecycle, jobs in
      _ = lifecycle.terminate(.killedWithManage, terminationCode: 0, resources: lifecycleResources(), jobs: &jobs)
    }?.0 == .killed)
  #expect(
    try reasonAfterClaim { lifecycle, jobs in
      _ = lifecycle.terminate(.crashed, terminationCode: 12, resources: lifecycleResources(), jobs: &jobs)
    }?.0 == .crashed)
  #expect(
    try reasonAfterClaim { lifecycle, jobs in
      _ = lifecycle.terminate(.jetsam, terminationCode: 0, resources: lifecycleResources(), jobs: &jobs)
    }?.0 == .outOfMemory)
  #expect(
    try reasonAfterClaim { lifecycle, jobs in
      _ = jobs.kill(2)
      _ = lifecycle.terminate(.jobKilled, terminationCode: 0, resources: lifecycleResources(), jobs: &jobs)
    }?.0 == .jobKilled)

  // A voluntary last-thread exit derives `.exited` with that thread's exact
  // code even though no external claimant ever ran.
  #expect(
    try reasonAfterClaim { lifecycle, jobs in
      _ = start(&lifecycle, lifecycle.mainThread)
      _ = lifecycle.threadExited(lifecycle.mainThread, code: 5, resources: lifecycleResources(), jobs: &jobs)
    }?.1 == 5)

  // The first claimant owns cause and code; a later racing claimant is refused
  // and rewrites nothing.
  let firstClaimantWins = try reasonAfterClaim { lifecycle, jobs in
    _ = lifecycle.terminate(.killedWithManage, terminationCode: 0, resources: lifecycleResources(), jobs: &jobs)
    #expect(
      lifecycle.terminate(.crashed, terminationCode: 99, resources: lifecycleResources(), jobs: &jobs)
        == .alreadyTerminated)
  }
  #expect(firstClaimantWins?.0 == .killed && firstClaimantWins?.1 == 0)

  // A kill without Manage authority never becomes a claimant at all.
  var unauthorizedRefused = false
  let unauthorizedOutcome = try reasonAfterClaim { lifecycle, jobs in
    let outcome = lifecycle.terminate(
      .killedWithManage, terminationCode: 0, authorizedWithManage: false,
      resources: lifecycleResources(), jobs: &jobs)
    unauthorizedRefused = outcome == .unauthorized
  }
  #expect(unauthorizedRefused)
  #expect(unauthorizedOutcome?.0 == nil)
}

@Test func processLaunchISACannotDivergeAtConstructionOrThreadAdmission() throws {
  func construct(
    launch: ProcessLaunchContract, contractISA: TaskISA, runtimeISA: TaskISA
  ) -> Bool {
    var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 2)
    var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
    return jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
      var jobs = JobTable(storage: jobBuffer)
      guard jobs.createRoot(id: 1, policy: lifecyclePolicy(maxThreads: 2)),
        jobs.createJob(parent: 1, id: 2, policy: lifecyclePolicy(maxThreads: 2))
      else { return false }
      guard let contract = Optional(lifecycleThread(contractISA, id: 1)),
        let runtime = Optional(lifecycleRuntime(runtimeISA, id: 1))
      else { return false }
      return threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
        guard let lifecycle = ProcessExecutionLifecycle(
          threadStorage: threadBuffer,
          launch: launch,
          job: 2,
          processObjectKoid: 77,
          jobs: jobs,
          startTime: 1,
          initialResidentBytes: 1,
          initialMappedBytes: 1,
          mainThreadID: 1,
          mainThreadContract: contract,
          mainThreadRuntime: runtime)
        else { return false }
        return lifecycle.liveThreadCount == 1
      }
    }
  }

  let aarch64Launch = lifecycleLaunch(.aarch64)
  #expect(construct(launch: aarch64Launch, contractISA: .aarch64, runtimeISA: .aarch64))
  #expect(!construct(launch: aarch64Launch, contractISA: .x64, runtimeISA: .x64))
  #expect(!construct(launch: aarch64Launch, contractISA: .aarch64, runtimeISA: .x64))
  #expect(!construct(launch: aarch64Launch, contractISA: .x64, runtimeISA: .aarch64))

  // The same divergence is refused at additional-thread admission in the same
  // serialized edge, before process membership or execution backing is consumed.
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      #expect(
        lifecycle.admitThread(
          id: 2, contract: lifecycleThread(.x64, id: 2), runtime: lifecycleRuntime(.x64, id: 2),
          jobs: &jobs) == .inconsistentMachineState)
      #expect(
        lifecycle.admitThread(
          id: 2, contract: lifecycleThread(.rv64, id: 2), runtime: lifecycleRuntime(.rv64, id: 2),
          jobs: &jobs) == .inconsistentMachineState)
      #expect(lifecycle.liveThreadCount == 1 && lifecycle.activeThreadCount == 1)
    }
  }
}

@Test func invalidMainThreadQoSFailsConstructionBeforePublication() {
  // A class outside LibTessera's zero-through-five classes is malformed input:
  // the launch contract itself cannot exist, so no lifecycle edge ever sees it.
  #expect(
    ProcessLaunchContract(
      isa: .aarch64,
      identity: ProcessIdentity(
        application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
        isMain: true),
      entitlements: 0, entitlementCeiling: .max, keys: lifecycleKeys(),
      memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
      shadowStackConfiguration: ProcessShadowStackConfiguration(
        isa: .aarch64, hardwareShadowStackPresent: true)!,
      syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
      bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
      addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14,
      initialMainThreadQoS: 6) == nil)

  // A structurally valid class above the inherited ceiling fails construction
  // atomically: no execution backing, process membership or half-published
  // main thread can escape the refused edge.
  func construct(mainQoS: UInt8, ceiling: UInt8) -> Bool {
    var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 1)
    var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
    return jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
      var jobs = JobTable(storage: jobBuffer)
      guard jobs.createRoot(id: 1, policy: lifecyclePolicy(maxThreads: 1, qosCeiling: ceiling)),
        jobs.createJob(parent: 1, id: 2, policy: lifecyclePolicy(maxThreads: 1, qosCeiling: ceiling))
      else { return false }
      return threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
        guard let lifecycle = ProcessExecutionLifecycle(
          threadStorage: threadBuffer,
          launch: lifecycleLaunch(.aarch64, initialMainThreadQoS: mainQoS),
          job: 2,
          processObjectKoid: 77,
          jobs: jobs,
          startTime: 1,
          initialResidentBytes: 1,
          initialMappedBytes: 1,
          mainThreadID: 1,
          mainThreadContract: lifecycleThread(id: 1),
          mainThreadRuntime: lifecycleRuntime(id: 1))
        else { return false }
        return lifecycle.liveThreadCount == 1
      }
    }
  }
  #expect(!construct(mainQoS: 5, ceiling: 4))
  #expect(!construct(mainQoS: 1, ceiling: 0))
  #expect(construct(mainQoS: 4, ceiling: 4))
  #expect(construct(mainQoS: 0, ceiling: 0))
}

@Test func threadInformationProjectsTheExactGenerationAndImmutableProcessIdentity() throws {
  try withLifecycle(capacity: 1, mainQoS: 4) { lifecycle in
    #expect(
      lifecycle.threadInformation(of: lifecycle.mainThread)
        == ThreadInformation(
          threadId: 1, processId: 44, state: .created, qos: 4, exitCode: 0, cpuTime: 0))
  }
}

@Test func threadInformationFollowsTheSameTerminalExecutionEdge() throws {
  try withLifecycle(capacity: 1) { lifecycle in
    withJobs(maximumThreads: 1) { jobs in
      #expect(start(&lifecycle, lifecycle.mainThread))
      guard case .ended = lifecycle.threadExited(
        lifecycle.mainThread, code: -31, resources: lifecycleResources(), jobs: &jobs)
      else {
        Issue.record("main-thread exit was not ended")
        return
      }
      #expect(
        lifecycle.threadInformation(of: lifecycle.mainThread)
          == ThreadInformation(
            threadId: 1, processId: 44, state: .terminated, qos: 2, exitCode: -31, cpuTime: 0))
    }
  }
}

@Test func processInformationPublicationWritesTheOwnedSnapshotWithoutPartialOutput() throws {
  try withLifecycle(capacity: 1) { lifecycle in
    var output = [UInt8](repeating: 0, count: ProcessInformationWire.byteCount)
    output.withUnsafeMutableBytes { bytes in
      let outcome = lifecycle.writeInformation(into: bytes)
      #expect(outcome == .written)
    }
    let expectedInformation = lifecycle.information
    output.withUnsafeBytes { bytes in
      #expect(ProcessInformationWire.parse(bytes) == .valid(expectedInformation))
    }

    var short = [UInt8](repeating: 0xa5, count: ProcessInformationWire.byteCount - 1)
    let before = short
    short.withUnsafeMutableBytes { bytes in
      let outcome = lifecycle.writeInformation(into: bytes)
      #expect(outcome == .outputTooSmall)
    }
    #expect(short == before)
  }
}

@Test func threadInformationPublicationUsesExactGenerationAndRefusesUnknownOrShortOutput() throws {
  try withLifecycle(capacity: 1, mainQoS: 4) { lifecycle in
    var output = [UInt8](repeating: 0, count: ThreadInformationWire.byteCount)
    output.withUnsafeMutableBytes { bytes in
      let outcome = lifecycle.writeThreadInformation(of: lifecycle.mainThread, into: bytes)
      #expect(outcome == .written)
    }
    let expected = ThreadInformation(
      threadId: 1, processId: 44, state: .created, qos: 4, exitCode: 0, cpuTime: 0)
    output.withUnsafeBytes { bytes in
      #expect(ThreadInformationWire.parse(bytes) == .valid(expected))
    }

    var unknownOutput = [UInt8](repeating: 0xa5, count: ThreadInformationWire.byteCount)
    let beforeUnknown = unknownOutput
    let unknownToken = ThreadExecutionToken(id: 99, generation: 1)!
    unknownOutput.withUnsafeMutableBytes { bytes in
      let outcome = lifecycle.writeThreadInformation(of: unknownToken, into: bytes)
      #expect(outcome == .unknownThread)
    }
    #expect(unknownOutput == beforeUnknown)

    var short = [UInt8](repeating: 0xa5, count: ThreadInformationWire.byteCount - 1)
    let beforeShort = short
    short.withUnsafeMutableBytes { bytes in
      let outcome = lifecycle.writeThreadInformation(of: lifecycle.mainThread, into: bytes)
      #expect(outcome == .outputTooSmall)
    }
    #expect(short == beforeShort)
  }
}

@Test func threadAdmissionRequiresExactInitialUserMemoryOwnership() throws {
  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      let contract = lifecycleThread(id: 2)
      let runtime = lifecycleRuntime(id: 2)
      #expect(lifecycle.admitThreadWithMemoryOwnership(
        id: 2, contract: contract, runtime: runtime, jobs: &jobs,
        memoryOwnsGuardedUserStack: { _, _, _ in false },
        memoryOwnsWritableControlBlock: { _ in true }
      ) == .unownedMemory)
      #expect(lifecycle.admitThreadWithMemoryOwnership(
        id: 2, contract: contract, runtime: runtime, jobs: &jobs,
        memoryOwnsGuardedUserStack: { _, _, _ in true },
        memoryOwnsWritableControlBlock: { _ in false }
      ) == .unownedMemory)
      #expect(lifecycle.liveThreadCount == 1)
      #expect(lifecycle.activeThreadCount == 1)

      guard case .admitted = lifecycle.admitThreadWithMemoryOwnership(
        id: 2, contract: contract, runtime: runtime, jobs: &jobs,
        memoryOwnsGuardedUserStack: { _, _, _ in true },
        memoryOwnsWritableControlBlock: { _ in true }
      ) else {
        Issue.record("proved initial user memory was refused")
        return
      }
      #expect(lifecycle.liveThreadCount == 2)
      #expect(lifecycle.activeThreadCount == 2)
    }
  }
}

@Test func spawnMemoryProofUsesTheExactContractGeometryBeforePublication() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      let contract = lifecycleThread(id: 2)
      let runtime = lifecycleRuntime(id: 2)
      var stackProofs: [(base: UInt64, bytes: UInt64, guardBytes: UInt64)] = []
      var controlProofs: [UInt64] = []
      var publications = 0
      guard case .spawned(let token, _) = lifecycle.spawnThreadWithMemoryOwnership(
        id: 2, contract: contract, runtime: runtime, jobs: &jobs,
        memoryOwnsGuardedUserStack: { base, bytes, guardBytes in
          stackProofs.append((base, bytes, guardBytes))
          return true
        },
        memoryOwnsWritableControlBlock: { control in
          controlProofs.append(control)
          return true
        },
        publishBeforeStart: { _ in
          publications += 1
          return true
        })
      else {
        Issue.record("proved spawn was refused")
        return
      }
      #expect(token.id == 2)
      #expect(stackProofs.count == 1)
      #expect(stackProofs.first?.base == contract.userStackBase)
      #expect(stackProofs.first?.bytes == contract.userStackBytes)
      #expect(stackProofs.first?.guardBytes == contract.userGuardBytes)
      #expect(controlProofs == [contract.tcb])
      #expect(publications == 1)
      #expect(lifecycle.activeThreadCount == 2)
    }
  }
}

@Test func unownedInitialThreadMemoryValidationStaysBoundedAtScale() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      var refusals = 0
      measureKernelOperations {
        for id in 2...UInt64(1_025) {
          if lifecycle.admitThreadWithMemoryOwnership(
            id: id, contract: lifecycleThread(id: id), runtime: lifecycleRuntime(id: id), jobs: &jobs,
            memoryOwnsGuardedUserStack: { _, _, _ in false },
            memoryOwnsWritableControlBlock: { _ in true }
          ) == .unownedMemory {
            refusals += 1
          }
        }
      }
      #expect(refusals == 10_240)
      #expect(lifecycle.liveThreadCount == 1)
      #expect(lifecycle.activeThreadCount == 1)
    }
  }
}

@Test func schedulingTransactionCommitsAndRestoresExactGenerationState() throws {
  try withLifecycle(capacity: 2) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      let initial = ThreadSchedulingContract.default
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.scheduling == initial)
      var mutations = 0

      let refused = lifecycle.transactThreadScheduling(
        of: lifecycle.mainThread, relativePriority: 7, requestedSlice: 11_000_000
      ) { old, replacement in
        mutations += 1
        #expect(old == initial)
        #expect(replacement.relativePriority == 7)
        #expect(replacement.requestedSlice == 11_000_000)
        return (result: 61, commit: false)
      }
      guard case .mutationRefused(let refusalEvidence) = refused else {
        Issue.record("scheduler-refused scheduling transaction did not preserve evidence")
        return
      }
      #expect(refusalEvidence == 61)
      #expect(mutations == 1)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.scheduling == initial)

      let committed = lifecycle.transactThreadScheduling(
        of: lifecycle.mainThread, relativePriority: 7, requestedSlice: 11_000_000
      ) { _, _ in
        mutations += 1
        return (result: 62, commit: true)
      }
      guard case .committed(let commitEvidence, let installed) = committed else {
        Issue.record("valid scheduling transaction was refused")
        return
      }
      #expect(commitEvidence == 62)
      #expect(installed.relativePriority == 7)
      #expect(installed.requestedSlice == 11_000_000)
      #expect(mutations == 2)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.scheduling == installed)

      // A deadline reservation owns QoS, not the orthogonal section 12.2
      // weight/slice pair. The replacement remains legal and becomes the exact
      // ordinary-QoS state a later thermal withdrawal returns to.
      guard case .installed = lifecycle.setThreadRealtime(
        of: lifecycle.mainThread, period: 10_000_000, computation: 2_000_000,
        constraint: 5_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("realtime installation for scheduling transaction failed")
        return
      }
      let realtimeReplacement = lifecycle.transactThreadScheduling(
        of: lifecycle.mainThread, relativePriority: -3, requestedSlice: 4_000_000
      ) { old, replacement in
        mutations += 1
        #expect(old == installed)
        #expect(replacement.weight == 14)
        return (result: 63, commit: true)
      }
      guard case .committed(_, let ordinaryAfterDeadline) = realtimeReplacement else {
        Issue.record("deadline-owned thread could not replace orthogonal scheduling state")
        return
      }
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.scheduling == ordinaryAfterDeadline)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 5)

      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        Issue.record("main-thread start for scheduling mutation failed")
        return
      }
      #expect(lifecycle.setThreadBlocked(true, of: lifecycle.mainThread) == true)
      let blockedReplacement = lifecycle.transactThreadScheduling(
        of: lifecycle.mainThread, relativePriority: 15, requestedSlice: 20_000_000
      ) { old, _ in
        mutations += 1
        #expect(old == ordinaryAfterDeadline)
        return (result: 64, commit: true)
      }
      guard case .committed(_, let blockedInstalled) = blockedReplacement else {
        Issue.record("blocked live thread could not replace scheduling state")
        return
      }
      #expect(blockedInstalled.relativePriority == 15)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.scheduling == blockedInstalled)

      let beforeInvalid = mutations
      let invalid = lifecycle.transactThreadScheduling(
        of: lifecycle.mainThread, relativePriority: 16, requestedSlice: 20_000_000
      ) { _, _ in
        mutations += 1
        return (result: 65, commit: true)
      }
      guard case .invalidScheduling(.priorityAboveMaximum(16)) = invalid else {
        Issue.record("out-of-range priority was not refused before scheduler mutation")
        return
      }
      #expect(mutations == beforeInvalid)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.scheduling == blockedInstalled)
    }
  }
}

@Test func schedulingTransactionStopsAtKillAndProcessDeathBoundaries() throws {
  try withLifecycle(capacity: 1) { lifecycle in
    withJobs(maximumThreads: 1) { jobs in
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        Issue.record("main-thread start failed")
        return
      }
      #expect(lifecycle.requestThreadStop(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs) == .stopRequested)
      var mutations = 0
      let stopping = lifecycle.transactThreadScheduling(
        of: lifecycle.mainThread, relativePriority: 1, requestedSlice: 2_000_000
      ) { _, _ in
        mutations += 1
        return (result: 71, commit: true)
      }
      guard case .badState = stopping else {
        Issue.record("stopping thread accepted a new scheduling domain")
        return
      }
      #expect(mutations == 0)

      let end = lifecycle.completeThreadStop(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
      guard case .ended(let processEmpty, let termination) = end else {
        Issue.record("safe-point completion did not end the killed thread")
        return
      }
      #expect(processEmpty)
      #expect(termination?.reason == .lastThreadExited)
      let dead = lifecycle.transactThreadScheduling(
        of: lifecycle.mainThread, relativePriority: 1, requestedSlice: 2_000_000
      ) { _, _ in
        mutations += 1
        return (result: 72, commit: true)
      }
      guard case .processTerminated = dead else {
        Issue.record("terminated process accepted thread scheduling mutation")
        return
      }
      #expect(mutations == 0)
    }
  }
}

@Test func schedulingTransactionsStayExactAcrossALargeThreadPopulation() throws {
  let capacity = 513
  try withLifecycle(capacity: capacity) { lifecycle in
    withJobs(maximumThreads: UInt32(capacity)) { jobs in
      var tokens: [ThreadExecutionToken] = [lifecycle.mainThread]
      tokens.reserveCapacity(capacity)
      for id in 2...UInt64(capacity) {
        guard case .admitted(let token) = lifecycle.admitThread(
          id: id, contract: lifecycleThread(id: id), runtime: lifecycleRuntime(id: id), jobs: &jobs)
        else {
          Issue.record("thread admission for scheduling scale test failed")
          return
        }
        tokens.append(token)
      }

      var mutations = 0
      var failures = 0
      measureKernelOperations {
        for token in tokens {
          let priority = Int(token.id % 32) - 16
          let slice = 1_000_000 + (token.id % 20) * 1_000_000
          let outcome = lifecycle.transactThreadScheduling(
            of: token, relativePriority: priority, requestedSlice: slice
          ) { _, replacement in
            mutations += 1
            guard replacement.relativePriority == priority,
              replacement.requestedSlice == slice
            else { return (result: false, commit: false) }
            return (result: true, commit: true)
          }
          guard case .committed(let evidence, _) = outcome, evidence else {
            failures += 1
            continue
          }
        }
      }
      #expect(failures == 0)
      #expect(mutations == tokens.count * 10)

      var wrong = 0
      for token in tokens {
        let expectedPriority = Int(token.id % 32) - 16
        let expectedSlice = 1_000_000 + (token.id % 20) * 1_000_000
        let scheduling = lifecycle.threadSnapshot(of: token)?.scheduling
        if scheduling?.relativePriority != expectedPriority
          || scheduling?.requestedSlice != expectedSlice
        {
          wrong += 1
        }
      }
      #expect(wrong == 0)
    }
  }
}

@Test func creationTimeSchedulingSurvivesAdmissionSpawnAndRollbackExactly() throws {
  try withLifecycle(capacity: 3) { lifecycle in
    withJobs(maximumThreads: 3) { jobs in
      // The main thread is kernel-created launch state: it carries the
      // section 12.2 default rather than invented launch parameters.
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.scheduling == .default)

      guard let creation = ThreadSchedulingContract(relativePriority: 12, requestedSlice: 9_000_000)
      else {
        Issue.record("valid creation scheduling contract was refused")
        return
      }
      guard case .admitted(let admitted) = lifecycle.admitThread(
        id: 2, contract: lifecycleThread(id: 2), runtime: lifecycleRuntime(id: 2),
        jobs: &jobs, scheduling: creation)
      else {
        Issue.record("creation-scheduling admission failed")
        return
      }
      #expect(lifecycle.threadSnapshot(of: admitted)?.scheduling == creation)

      // The atomic spawn edge installs the same contract before the first
      // start, so no scheduler observation can ever see default state for a
      // thread created with explicit section 12.2 parameters.
      guard let spawnContract = ThreadSchedulingContract(
        relativePriority: -16, requestedSlice: 1_000_000)
      else {
        Issue.record("valid spawn scheduling contract was refused")
        return
      }
      guard case .spawned(let spawned, _) = lifecycle.spawnThread(
        id: 3, contract: lifecycleThread(id: 3), runtime: lifecycleRuntime(id: 3),
        jobs: &jobs, scheduling: spawnContract)
      else {
        Issue.record("creation-scheduling spawn failed")
        return
      }
      #expect(lifecycle.threadSnapshot(of: spawned)?.scheduling == spawnContract)

      // Creation state is generationed execution truth, not a starting
      // point the first mutation merely agrees with: the replacement
      // transaction observes the exact creation contract as its old state.
      var observedOld: ThreadSchedulingContract?
      let outcome = lifecycle.transactThreadScheduling(
        of: admitted, relativePriority: 0, requestedSlice: 3_000_000
      ) { old, _ in
        observedOld = old
        return (result: true, commit: true)
      }
      guard case .committed = outcome else {
        Issue.record("scheduling mutation after creation-state admission failed")
        return
      }
      #expect(observedOld == creation)
    }
  }
}

@Test func qosTransactionCommitsAndRestoresExactGenerationState() throws {
  try withLifecycle(capacity: 2, mainQoS: 1) { lifecycle in
    withJobs(maximumThreads: 2) { jobs in
      var mutations: [(old: UInt8, replacement: UInt8)] = []
      let refused = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 4, realtimeEntitled: false, jobs: &jobs
      ) { old, replacement in
        mutations.append((old, replacement))
        return (result: 81, commit: false)
      }
      guard case .mutationRefused(let refusalEvidence) = refused else {
        Issue.record("scheduler-refused QoS transaction did not preserve evidence")
        return
      }
      #expect(refusalEvidence == 81)
      #expect(mutations.count == 1)
      #expect(mutations.first?.old == 1)
      #expect(mutations.first?.replacement == 4)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 1)

      let committed = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 4, realtimeEntitled: false, jobs: &jobs
      ) { old, replacement in
        mutations.append((old, replacement))
        return (result: 82, commit: true)
      }
      guard case .committed(let commitEvidence, let installed) = committed else {
        Issue.record("valid QoS transaction was refused")
        return
      }
      #expect(commitEvidence == 82)
      #expect(installed == 4)
      #expect(mutations.count == 2)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 4)

      let beforeInvalid = mutations.count
      let invalid = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 6, realtimeEntitled: false, jobs: &jobs
      ) { _, _ in
        mutations.append((99, 99))
        return (result: 83, commit: true)
      }
      guard case .invalidQoS = invalid else {
        Issue.record("out-of-domain QoS reached or misclassified the transaction")
        return
      }
      #expect(mutations.count == beforeInvalid)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 4)
    }
  }
}


@Test func qosTransactionRealtimeClassRequiresExactEntitlementEvidence() throws {
  try withLifecycle(capacity: 1, mainQoS: 2) { lifecycle in
    withJobs(maximumThreads: 1) { jobs in
      var mutations: [(old: UInt8, replacement: UInt8)] = []
      let unentitled = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 5, realtimeEntitled: false, jobs: &jobs
      ) { old, replacement in
        mutations.append((old, replacement))
        return (result: 91, commit: true)
      }
      guard case .notEntitled = unentitled else {
        Issue.record("realtime QoS class committed without entitlement evidence")
        return
      }
      #expect(mutations.isEmpty)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 2)

      let unreserved = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 5, realtimeEntitled: true, jobs: &jobs
      ) { old, replacement in
        mutations.append((old, replacement))
        return (result: 92, commit: true)
      }
      guard case .missingRealtimeReservation = unreserved else {
        Issue.record("entitled realtime QoS class committed without a reservation")
        return
      }
      #expect(mutations.isEmpty)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 2)

      let reservation = lifecycle.transactThreadRealtime(
        of: lifecycle.mainThread,
        replacing: 0,
        period: 10_000_000,
        computation: 2_000_000,
        constraint: 5_000_000,
        realtimeEntitled: true,
        jobs: &jobs
      ) { _ in (result: true, commit: true) }
      guard case .committed = reservation else {
        Issue.record("realtime reservation for class-five reaffirmation failed")
        return
      }
      let reaffirmed = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 5, realtimeEntitled: true, jobs: &jobs
      ) { old, replacement in
        mutations.append((old, replacement))
        return (result: 93, commit: true)
      }
      guard case .committed(let evidence, let installed) = reaffirmed else {
        Issue.record("reserved realtime QoS class did not reaffirm")
        return
      }
      #expect(evidence == 93)
      #expect(installed == 5)
      #expect(mutations.count == 1)
      #expect(mutations.first?.old == 5)
      #expect(mutations.first?.replacement == 5)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 5)
    }
  }
}

@Test func qosTransactionRollbackIgnoresLaterCeilingTighteningExactly() throws {
  try withLifecycle(capacity: 1, mainQoS: 4) { lifecycle in
    withJobs(maximumThreads: 1) { jobs in
      // Tighten after the thread already carries class four. A later mutation
      // down to class three is legal, but if the scheduler declines it the
      // compensation must restore the preexisting class four even though a
      // fresh user request for class four would now exceed the ceiling.
      #expect(jobs.tightenPolicy(of: 1, to: ceilingPolicy(maxThreads: 1, ceiling: 3)) == .tightened)
      var mutations = 0
      let outcome = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 3, realtimeEntitled: false, jobs: &jobs
      ) { old, replacement in
        mutations += 1
        #expect(old == 4)
        #expect(replacement == 3)
        return (result: false, commit: false)
      }
      guard case .mutationRefused(let evidence) = outcome else {
        Issue.record("scheduler-refused QoS transaction beneath a tightened ceiling failed")
        return
      }
      #expect(evidence == false)
      #expect(mutations == 1)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 4)

      let upward = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 4, realtimeEntitled: false, jobs: &jobs
      ) { _, _ in
        mutations += 1
        return (result: true, commit: true)
      }
      guard case .qosCeilingExceeded = upward else {
        Issue.record("a fresh move to the old above-ceiling class was not refused")
        return
      }
      #expect(mutations == 1)
      #expect(lifecycle.threadSnapshot(of: lifecycle.mainThread)?.requestedQoS == 4)
    }
  }
}

@Test func qosTransactionStopsAtRealtimeKillAndProcessDeathBoundaries() throws {
  try withLifecycle(capacity: 1) { lifecycle in
    withJobs(maximumThreads: 1) { jobs in
      var mutations = 0
      guard case .installed = lifecycle.setThreadRealtime(
        of: lifecycle.mainThread, period: 10_000_000, computation: 2_000_000,
        constraint: 5_000_000, realtimeEntitled: true, jobs: &jobs)
      else {
        Issue.record("realtime installation for QoS transaction test failed")
        return
      }
      let realtimeOwned = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 1, realtimeEntitled: false, jobs: &jobs
      ) { _, _ in
        mutations += 1
        return (result: true, commit: true)
      }
      guard case .realtimeOwned = realtimeOwned else {
        Issue.record("deadline-owned thread accepted independent QoS replacement")
        return
      }
      #expect(mutations == 0)

      guard case .revoked = lifecycle.revokeThreadRealtime(of: lifecycle.mainThread, jobs: &jobs)
      else {
        Issue.record("realtime revocation for stop-boundary test failed")
        return
      }
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        Issue.record("main-thread start failed")
        return
      }
      #expect(lifecycle.requestThreadStop(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs) == .stopRequested)
      let stoppingAfterRevocation = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 1, realtimeEntitled: false, jobs: &jobs
      ) { _, _ in
        mutations += 1
        return (result: true, commit: true)
      }
      guard case .badState = stoppingAfterRevocation else {
        Issue.record("stopping thread accepted a new QoS domain")
        return
      }
      #expect(mutations == 0)

      let completion = lifecycle.completeThreadStop(
        lifecycle.mainThread, resources: lifecycleResources(), jobs: &jobs)
      guard case .ended(let processEmpty, let termination) = completion else {
        Issue.record("safe-point completion did not end the killed thread")
        return
      }
      #expect(processEmpty)
      #expect(termination != nil)
      let dead = lifecycle.transactThreadQoS(
        of: lifecycle.mainThread, qos: 1, realtimeEntitled: false, jobs: &jobs
      ) { _, _ in
        mutations += 1
        return (result: true, commit: true)
      }
      guard case .processTerminated = dead else {
        Issue.record("terminated process accepted QoS mutation")
        return
      }
      #expect(mutations == 0)
    }
  }
}
