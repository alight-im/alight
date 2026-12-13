import TarwinTaskCore
import Testing

private enum FreezeCompositionTestFailure: Error {
  case construction
}

private func freezeTestKeys() -> ProcessKeySet {
  func key(_ low: UInt64) -> ProcessKey128 { ProcessKey128(low: low, high: low + 1) }
  return ProcessKeySet(
    ia: key(11), ib: key(21), da: key(31), db: key(41), ga: key(51))
}

private func freezeTestLaunch() -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: .aarch64,
    identity: ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
      isMain: false),
    entitlements: 0, entitlementCeiling: 0, keys: freezeTestKeys(),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: .aarch64, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14)!
}

private func freezeTestThread(id: UInt64, tcb: UInt64? = nil) -> ThreadCreateContract {
  let page = TaskISA.aarch64.pageSize
  let base = page * (32 + id * 16)
  let stackBytes = page * 8
  let top = base + stackBytes
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: stackBytes, isa: .aarch64)!
  // Keep the default control allocation adjacent to this thread's own
  // stack. A fixed process-wide range intersects the high scale ordinals'
  // guarded stacks, making the input invalid before freeze behavior is under
  // test.
  let threadControl = tcb ?? (top + page)
  return ThreadCreateContract(
    isa: .aarch64, entry: 0x1100, argument: 0, stackPointer: top, tcb: threadControl,
    userStackBase: base, userStackBytes: stackBytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: .aarch64),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}

private func freezeTestRuntime(id: UInt64, tcb: UInt64? = nil) -> ThreadRuntimeState {
  let page = TaskISA.aarch64.pageSize
  let base = page * (32 + id * 16)
  let defaultControl = base + page * 8 + page
  return ThreadRuntimeState(
    isa: .aarch64, tcb: tcb ?? defaultControl,
    availableUnits: .architecturallyPossible(for: .aarch64))!
}

private func freezeTestResources() -> ProcessResourceSummary {
  ProcessResourceSummary(
    handlesToClose: 2, memoryBytesToRelease: 65_536,
    observersToNotify: 1, job: 2)!
}

private func freezeTestPolicy(maxThreads: UInt32) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: maxThreads, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false)!
}

private func withFreezeComposition<T>(
  threadCapacity: Int,
  freezeCapacity: Int,
  maximumThreads: UInt32,
  _ body: (inout ProcessExecutionLifecycle, inout JobTable, inout JobFreezeController) throws -> T
) throws -> T {
  var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: threadCapacity)
  var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
  var freezeStorage = [JobFreezeSlot](repeating: JobFreezeSlot(), count: freezeCapacity)
  return try threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
    try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
      try freezeStorage.withUnsafeMutableBufferPointer { freezeBuffer in
        var jobs = JobTable(storage: jobBuffer)
        var freeze = JobFreezeController(storage: freezeBuffer)
        let rootCreated = jobs.createRoot(id: 1, policy: freezeTestPolicy(maxThreads: maximumThreads))
        let childCreated = jobs.createJob(parent: 1, id: 2, policy: freezeTestPolicy(maxThreads: maximumThreads))
        #expect(rootCreated)
        #expect(childCreated)
        guard var lifecycle = ProcessExecutionLifecycle(
          threadStorage: threadBuffer,
          launch: freezeTestLaunch(),
          job: 2,
          processObjectKoid: 77,
          jobs: jobs,
          startTime: 0,
          initialResidentBytes: 0,
          initialMappedBytes: 0,
          mainThreadID: 1,
          mainThreadContract: freezeTestThread(id: 1),
          mainThreadRuntime: freezeTestRuntime(id: 1))
        else { throw FreezeCompositionTestFailure.construction }
        return try body(&lifecycle, &jobs, &freeze)
      }
    }
  }
}

private func startFreezeTestThread(
  _ lifecycle: inout ProcessExecutionLifecycle, _ token: ThreadExecutionToken
) -> Bool {
  if case .started = lifecycle.startThread(token) { return true }
  return false
}

@Test func freezeAdmissionRegistersExactlyAndExecutionRefusalRollsBack() throws {
  try withFreezeComposition(
    threadCapacity: 3, freezeCapacity: 3, maximumThreads: 3
  ) { lifecycle, jobs, freeze in
    let registeredMain = lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs)
    #expect(registeredMain)
    let mainLocation = freeze.location(of: 1)
    #expect(mainLocation == .outsideKernel)

    guard case .admitted = lifecycle.admitThreadWithFreeze(
      id: 2, contract: freezeTestThread(id: 2), runtime: freezeTestRuntime(id: 2),
      jobs: &jobs, freeze: &freeze)
    else {
      Issue.record("valid freeze-composed admission failed")
      return
    }
    let secondLocation = freeze.location(of: 2)
    #expect(secondLocation == .outsideKernel)

    let mismatched = ThreadRuntimeState(
      isa: .aarch64, tcb: 0x90_0000, availableUnits: .architecturallyPossible(for: .aarch64))!
    let mismatchOutcome = lifecycle.admitThreadWithFreeze(
      id: 3, contract: freezeTestThread(id: 3), runtime: mismatched,
      jobs: &jobs, freeze: &freeze)
    #expect(mismatchOutcome == .inconsistentMachineState)
    let thirdRegistered = freeze.containsThread(3)
    let liveCount = lifecycle.liveThreadCount
    #expect(!thirdRegistered)
    #expect(liveCount == 2)
  }
}

@Test func freezeAdmissionRollsBackWhenInheritedQoSCeilingRefuses() throws {
  try withFreezeComposition(
    threadCapacity: 3, freezeCapacity: 3, maximumThreads: 3
  ) { lifecycle, jobs, freeze in
    let mainThreadRegistered = lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs)
    #expect(mainThreadRegistered)
    let lowered = JobPolicy(
      memoryLimit: .max, jetsamBand: 0, qosCeiling: 1,
      cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
      ioCeiling: .max, maximumProcesses: 64,
      maximumThreadsPerProcess: 3, maximumHandlesPerProcess: 1_024,
      entitlementCeiling: .max, killOnClose: false)!
    #expect(jobs.tightenPolicy(of: 1, to: lowered) == .tightened)
    let admission = lifecycle.admitThreadWithFreeze(
      id: 2, contract: freezeTestThread(id: 2), runtime: freezeTestRuntime(id: 2),
      jobs: &jobs, freeze: &freeze)
    #expect(admission == .qosCeilingExceeded)
    let secondRegistered = freeze.containsThread(2)
    let liveCount = lifecycle.liveThreadCount
    let activeCount = lifecycle.activeThreadCount
    #expect(!secondRegistered)
    #expect(liveCount == 1)
    #expect(activeCount == 1)
  }
}

@Test func freezeCapacityIsRefusedBeforeExecutionMembershipChanges() throws {
  try withFreezeComposition(
    threadCapacity: 3, freezeCapacity: 1, maximumThreads: 3
  ) { lifecycle, jobs, freeze in
    let registeredMain = lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs)
    #expect(registeredMain)
    let admission = lifecycle.admitThreadWithFreeze(
      id: 2, contract: freezeTestThread(id: 2), runtime: freezeTestRuntime(id: 2),
      jobs: &jobs, freeze: &freeze)
    #expect(admission == .freezeCapacityExhausted)
    let liveCount = lifecycle.liveThreadCount
    let activeCount = lifecycle.activeThreadCount
    let secondRegistered = freeze.containsThread(2)
    #expect(liveCount == 1)
    #expect(activeCount == 1)
    #expect(!secondRegistered)
  }
}

@Test func freezeAdmissionRequiresInitialUserMemoryOwnershipBeforeEitherMembership() throws {
  try withFreezeComposition(
    threadCapacity: 2, freezeCapacity: 2, maximumThreads: 2
  ) { lifecycle, jobs, freeze in
    #expect(lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs) == true)
    #expect(lifecycle.admitThreadWithFreezeAndMemoryOwnership(
      id: 2, contract: freezeTestThread(id: 2), runtime: freezeTestRuntime(id: 2),
      jobs: &jobs, freeze: &freeze,
      memoryOwnsGuardedUserStack: { _, _, _ in false },
      memoryOwnsWritableControlBlock: { _ in true }
    ) == .unownedMemory)
    let unownedSecondRegistered = freeze.containsThread(2)
    let unownedActiveCount = lifecycle.activeThreadCount
    #expect(!unownedSecondRegistered)
    #expect(unownedActiveCount == 1)

    guard case .admitted = lifecycle.admitThreadWithFreezeAndMemoryOwnership(
      id: 2, contract: freezeTestThread(id: 2), runtime: freezeTestRuntime(id: 2),
      jobs: &jobs, freeze: &freeze,
      memoryOwnsGuardedUserStack: { _, _, _ in true },
      memoryOwnsWritableControlBlock: { _ in true }
    ) else {
      Issue.record("proved freeze-aware admission refused")
      return
    }
    let provedSecondRegistered = freeze.containsThread(2)
    let provedActiveCount = lifecycle.activeThreadCount
    #expect(provedSecondRegistered)
    #expect(provedActiveCount == 2)
  }
}

@Test func frozenUserReturnStopsRunnableThreadAndKillSafePointWins() throws {
  try withFreezeComposition(
    threadCapacity: 2, freezeCapacity: 2, maximumThreads: 2
  ) { lifecycle, jobs, freeze in
    let registeredMain = lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs)
    #expect(registeredMain)
    let mainStarted = startFreezeTestThread(&lifecycle, lifecycle.mainThread)
    #expect(mainStarted)
    let entered = freeze.enterKernel(1, in: jobs)
    let frozen = freeze.freeze(2, in: &jobs)
    #expect(entered)
    #expect(frozen)
    let outcome = lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true })
    #expect(outcome == .stoppedByFreeze)
    let location = freeze.location(of: 1)
    let activeCount = lifecycle.activeThreadCount
    #expect(location == .stoppedAtUserReturn)
    #expect(activeCount == 1)
  }

  try withFreezeComposition(
    threadCapacity: 2, freezeCapacity: 2, maximumThreads: 2
  ) { lifecycle, jobs, freeze in
    let registeredMain = lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs)
    #expect(registeredMain)
    let mainStarted = startFreezeTestThread(&lifecycle, lifecycle.mainThread)
    #expect(mainStarted)
    let entered = freeze.enterKernel(1, in: jobs)
    let frozen = freeze.freeze(2, in: &jobs)
    #expect(entered)
    #expect(frozen)
    let stopRequest = lifecycle.requestThreadStop(lifecycle.mainThread, resources: freezeTestResources(), jobs: &jobs)
    #expect(stopRequest == .stopRequested)
    let outcome = lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true })
    guard case .stopCompleted(let processEmpty, let termination) = outcome else {
      Issue.record("kill safe point did not win over freeze at user return")
      return
    }
    let location = freeze.location(of: 1)
    #expect(processEmpty)
    #expect(termination?.reason == .lastThreadExited)
    #expect(location != .stoppedAtUserReturn)
  }
}

@Test func directKillEndsFrozenThreadAtItsExistingSafePoint() throws {
  try withFreezeComposition(
    threadCapacity: 1, freezeCapacity: 1, maximumThreads: 1
  ) { lifecycle, jobs, freeze in
    let registeredMain = lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs)
    #expect(registeredMain)
    let mainStarted = startFreezeTestThread(&lifecycle, lifecycle.mainThread)
    #expect(mainStarted)
    let entered = freeze.enterKernel(1, in: jobs)
    let frozen = freeze.freeze(2, in: &jobs)
    #expect(entered)
    #expect(frozen)
    let returnOutcome = lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true })
    #expect(returnOutcome == .stoppedByFreeze)

    let killOutcome = lifecycle.requestDirectThreadKillWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(), jobs: &jobs, freeze: &freeze)
    guard case .stoppedAtSafePoint(let processEmpty, let termination) = killOutcome else {
      Issue.record("direct kill did not use the frozen user-return safe point")
      return
    }
    let activeCount = lifecycle.activeThreadCount
    let repeatedKill = lifecycle.requestDirectThreadKillWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(), jobs: &jobs, freeze: &freeze)
    #expect(processEmpty)
    #expect(termination?.reason == .lastThreadExited)
    #expect(activeCount == 0)
    #expect(repeatedKill == .badState)

    let thaw = freeze.thaw(2, in: &jobs) { _ in true }
    #expect(thaw == .complete(released: 0))

    var kernelReleases = 0
    var userReleases = 0
    let drain = lifecycle.drainEndedThreadResourcesWithFreeze(
      maximum: 1,
      freeze: &freeze,
      releaseKernelResources: { _ in
        kernelReleases += 1
        return true
      },
      releaseUserResources: { _ in
        userReleases += 1
        return true
      })
    let stillRegistered = freeze.containsThread(1)
    #expect(drain.retired == 1)
    #expect(drain.kernelResourceCommits == 1)
    #expect(drain.userResourceCommits == 0)
    #expect(drain.retainedUserResources == 1)
    #expect(kernelReleases == 1)
    #expect(userReleases == 0)
    #expect(!stillRegistered)
  }
}

@Test func processTerminationEndsFrozenUserReturnStopsInTheCondemnationSweep() throws {
  try withFreezeComposition(
    threadCapacity: 3, freezeCapacity: 3, maximumThreads: 3
  ) { lifecycle, jobs, freeze in
    let registeredMain = lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs)
    #expect(registeredMain)
    guard case .admitted(let second) = lifecycle.admitThreadWithFreeze(
      id: 2, contract: freezeTestThread(id: 2), runtime: freezeTestRuntime(id: 2),
      jobs: &jobs, freeze: &freeze)
    else {
      Issue.record("second thread admission failed")
      return
    }
    let mainStarted = startFreezeTestThread(&lifecycle, lifecycle.mainThread)
    #expect(mainStarted)
    let secondStarted = startFreezeTestThread(&lifecycle, second)
    #expect(secondStarted)
    let entered = freeze.enterKernel(1, in: jobs)
    let frozen = freeze.freeze(2, in: &jobs)
    #expect(entered)
    #expect(frozen)
    let outcome = lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true })
    #expect(outcome == .stoppedByFreeze)

    guard case .claimed(let effects, let sweep) = lifecycle.terminateWithFreeze(
      .killedWithManage, terminationCode: 0, resources: freezeTestResources(), jobs: &jobs, freeze: &freeze)
    else {
      Issue.record("freeze-aware process termination was not claimed")
      return
    }
    let activeAfterSweep = lifecycle.activeThreadCount
    #expect(effects.reason == .killedWithManage)
    #expect(sweep.visited == 2)
    #expect(sweep.stoppedAtSafePoint == 1)
    #expect(sweep.stopRequests == 1)
    #expect(activeAfterSweep == 1)

    let completion = lifecycle.completeThreadStop(second, resources: freezeTestResources(), jobs: &jobs)
    let activeAfterCompletion = lifecycle.activeThreadCount
    #expect(completion == .ended(processEmpty: true, termination: nil))
    #expect(activeAfterCompletion == 0)

    var tornDown = 0
    let drain = lifecycle.drainEndedThreadsWithFreeze(maximum: 8, freeze: &freeze) { _ in
      tornDown += 1
      return true
    }
    let firstRegistered = freeze.containsThread(1)
    let secondRegistered = freeze.containsThread(2)
    #expect(drain.retired == 2)
    #expect(tornDown == 2)
    #expect(!firstRegistered)
    #expect(!secondRegistered)
  }
}


@Test func processSuspensionHoldsUserReturnBeforeFreezeRegistration() throws {
  try withFreezeComposition(
    threadCapacity: 1, freezeCapacity: 1, maximumThreads: 1
  ) { lifecycle, jobs, freeze in
    #expect(lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs) == true)
    #expect(startFreezeTestThread(&lifecycle, lifecycle.mainThread))
    let enteredKernel = freeze.enterKernel(1, in: jobs)
    #expect(enteredKernel)
    #expect(lifecycle.suspend(authorizedWithManage: true) == .suspended)
    #expect(freeze.freeze(2, in: &jobs) == true)

    let held = lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true })
    #expect(held == .heldByProcessSuspension)
    #expect(freeze.location(of: 1) == .insideKernel)
    #expect(lifecycle.restoreContract(for: lifecycle.mainThread) == nil)

    #expect(lifecycle.resume(authorizedWithManage: true) == .resumed)
    let frozen = lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true })
    #expect(frozen == .stoppedByFreeze)
    #expect(freeze.location(of: 1) == .stoppedAtUserReturn)
  }
}

@Test func processSuspensionDoesNotCaptureFreezeStopsOrBlockTerminalEvidence() throws {
  try withFreezeComposition(
    threadCapacity: 1, freezeCapacity: 1, maximumThreads: 1
  ) { lifecycle, jobs, freeze in
    #expect(lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs) == true)
    #expect(startFreezeTestThread(&lifecycle, lifecycle.mainThread))
    let enteredKernel = freeze.enterKernel(1, in: jobs)
    #expect(enteredKernel)
    #expect(freeze.freeze(2, in: &jobs) == true)
    #expect(lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true }
    ) == .stoppedByFreeze)

    #expect(lifecycle.suspend(authorizedWithManage: true) == .suspended)
    #expect(freeze.thaw(2, in: &jobs, releaseStop: { _ in true }) == .complete(released: 1))
    #expect(lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true }
    ) == .heldByProcessSuspension)
    #expect(freeze.location(of: 1) == .outsideKernel)
    #expect(lifecycle.restoreContract(for: lifecycle.mainThread) == nil)

    #expect(lifecycle.resume(authorizedWithManage: true) == .resumed)
    #expect(lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true }
    ) == .resumed)
    #expect(lifecycle.restoreContract(for: lifecycle.mainThread) != nil)
  }

  try withFreezeComposition(
    threadCapacity: 1, freezeCapacity: 1, maximumThreads: 1
  ) { lifecycle, jobs, freeze in
    #expect(lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs) == true)
    #expect(startFreezeTestThread(&lifecycle, lifecycle.mainThread))
    let enteredKernel = freeze.enterKernel(1, in: jobs)
    #expect(enteredKernel)
    let terminalKill = jobs.kill(2)
    #expect(terminalKill == .changed)
    #expect(lifecycle.suspend(authorizedWithManage: true) == .suspended)

    let outcome = lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true })
    #expect(outcome == .stoppedByTermination)
    #expect(freeze.location(of: 1) == .stoppedAtTerminalUserReturn)
  }
}

@Test func terminalJobStopIsAProcessTerminationSafePointNeverReleasedByThaw() throws {
  try withFreezeComposition(
    threadCapacity: 1, freezeCapacity: 1, maximumThreads: 1
  ) { lifecycle, jobs, freeze in
    let registered = lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs)
    let started = startFreezeTestThread(&lifecycle, lifecycle.mainThread)
    let entered = freeze.enterKernel(1, in: jobs)
    let killed = jobs.kill(2)

    let outcome = lifecycle.returnToUserWithFreeze(
      lifecycle.mainThread, resources: freezeTestResources(),
      freeze: &freeze, jobs: &jobs, installStop: { _ in true })
    let stoppedLocation = freeze.location(of: 1)
    #expect(registered && started && entered && killed == .changed)
    #expect(outcome == .stoppedByTermination && stoppedLocation == .stoppedAtTerminalUserReturn)

    guard case .claimed(let effects, let sweep) = lifecycle.terminateWithFreeze(
      .jobKilled, terminationCode: 0, resources: freezeTestResources(), jobs: &jobs, freeze: &freeze)
    else {
      Issue.record("job-kill termination was not claimed")
      return
    }
    let activeCount = lifecycle.activeThreadCount
    let stillRegistered = freeze.containsThread(1)
    #expect(effects.reason == .jobKilled)
    #expect(sweep.visited == 1 && sweep.stoppedAtSafePoint == 1 && sweep.processEmpty)
    #expect(activeCount == 0 && !stillRegistered)

    // The terminal stop has no thaw chain membership. A thaw attempt is
    // terminally unreachable and cannot resurrect the ended execution slot.
    let thaw = freeze.thaw(2, in: &jobs, releaseStop: { _ in true })
    let phase = lifecycle.threadSnapshot(of: lifecycle.mainThread)?.phase
    #expect(thaw == nil && phase == .ended)

    let commit = lifecycle.commitTermination(
      closeHandles: { _ in true }, releaseMemory: { _ in true },
      notifyObservers: { _ in true }, updateJobAccounting: { _ in true })
    #expect(commit == .complete)
  }
}

@Test func frozenTerminationSweepScalesWithMemberThreadsOnly() throws {
  let threads = 1_024
  measureKernelOperations {
    do {
      try withFreezeComposition(
        threadCapacity: threads, freezeCapacity: threads, maximumThreads: UInt32(threads)
      ) { lifecycle, jobs, freeze in
        let registeredMain = lifecycle.registerMainThreadWithFreeze(freeze: &freeze, jobs: &jobs)
        #expect(registeredMain)
        var tokens = [lifecycle.mainThread]
        var failures = 0
        for id in 2...UInt64(threads) {
          switch lifecycle.admitThreadWithFreeze(
            id: id, contract: freezeTestThread(id: id), runtime: freezeTestRuntime(id: id),
            jobs: &jobs, freeze: &freeze)
          {
          case .admitted(let token): tokens.append(token)
          default: failures += 1
          }
        }
        let frozen = freeze.freeze(2, in: &jobs)
        #expect(failures == 0)
        #expect(frozen)
        var stopFailures = 0
        for token in tokens {
          guard startFreezeTestThread(&lifecycle, token), freeze.enterKernel(token.id, in: jobs),
            lifecycle.returnToUserWithFreeze(
              token, resources: freezeTestResources(), freeze: &freeze, jobs: &jobs,
              installStop: { _ in true }) == .stoppedByFreeze
          else {
            stopFailures += 1
            continue
          }
        }
        #expect(stopFailures == 0)
        guard case .claimed(_, let sweep) = lifecycle.terminateWithFreeze(
          .processExit, terminationCode: 77, resources: freezeTestResources(), jobs: &jobs, freeze: &freeze)
        else {
          Issue.record("scale freeze termination was refused")
          return
        }
        let activeAfterSweep = lifecycle.activeThreadCount
        #expect(sweep.visited == threads)
        #expect(sweep.stoppedAtSafePoint == threads)
        #expect(sweep.processEmpty)
        #expect(activeAfterSweep == 0)

        var retired = 0
        while lifecycle.nextEndedThreadForTeardown() != nil {
          let drain = lifecycle.drainEndedThreadsWithFreeze(maximum: 256, freeze: &freeze) { _ in true }
          retired += drain.retired
          #expect(drain.refusals == 0)
        }
        let firstRegistered = freeze.containsThread(1)
        let lastRegistered = freeze.containsThread(UInt64(threads))
        #expect(retired == threads)
        #expect(!firstRegistered)
        #expect(!lastRegistered)
      }
    } catch {
      Issue.record("scale freeze composition construction failed")
    }
  }
}
