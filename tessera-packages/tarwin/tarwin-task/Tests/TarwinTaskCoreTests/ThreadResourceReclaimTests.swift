import TarwinTaskCore
import Testing

private func reclaimKeys() -> ProcessKeySet {
  func key(_ low: UInt64) -> ProcessKey128 { ProcessKey128(low: low, high: low + 1) }
  return ProcessKeySet(ia: key(11), ib: key(21), da: key(31), db: key(41), ga: key(51))
}

private func reclaimProcess() -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: .aarch64,
    identity: ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera,
      developerMode: false, isMain: false),
    entitlements: 0, entitlementCeiling: 0, keys: reclaimKeys(),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: .aarch64, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14)!
}

private func reclaimThread(id: UInt64) -> ThreadCreateContract {
  let isa = TaskISA.aarch64
  let page = isa.pageSize
  let base = page * (32 + id * 24)
  let bytes = page * 8
  let top = base + bytes
  // The control allocation immediately follows the stack reservation of the
  // same thread. Unlike a fixed process-wide range, this remains disjoint at
  // every scale ordinal.
  let tcb = top + page
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: bytes, isa: isa)!
  return ThreadCreateContract(
    isa: isa, entry: 0x1100, argument: 0, stackPointer: top, tcb: tcb,
    userStackBase: base, userStackBytes: bytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: isa),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}

private func withReclaimRegistry<T>(
  capacity: Int, _ body: (inout ProcessThreadRegistry) throws -> T
) rethrows -> T {
  var storage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: capacity)
  return try storage.withUnsafeMutableBufferPointer { buffer in
    var registry = ProcessThreadRegistry(storage: buffer)
    return try body(&registry)
  }
}

private func admitReclaimThread(
  _ registry: inout ProcessThreadRegistry, id: UInt64
) -> ThreadExecutionToken {
  let contract = reclaimThread(id: id)
  let runtime = ThreadRuntimeState(
    isa: .aarch64, tcb: contract.tcb,
    availableUnits: .architecturallyPossible(for: .aarch64))!
  guard case .admitted(let token) = registry.admit(
    id: id, contract: contract, runtime: runtime)
  else {
    Issue.record("admission refused")
    return ThreadExecutionToken(id: 1, generation: 1)!
  }
  return token
}

private func startReclaimThread(
  _ registry: inout ProcessThreadRegistry, _ token: ThreadExecutionToken
) {
  guard case .started = registry.start(token, process: reclaimProcess()) else {
    Issue.record("start refused")
    return
  }
}

@Test func userResourceDispositionFollowsTheExactEndCause() {
  #expect(ThreadUserResourceReclaimDisposition(endCause: .exited) == .runtimeReclaimable)
  #expect(ThreadUserResourceReclaimDisposition(endCause: .discardedBeforeStart) == .creationRollbackReclaimable)
  #expect(ThreadUserResourceReclaimDisposition(endCause: .killed) == .retainedUntilProcessTeardown)
  #expect(ThreadUserResourceReclaimDisposition(endCause: .killedBeforeStart) == .retainedUntilProcessTeardown)
  #expect(ThreadUserResourceReclaimDisposition(endCause: .exceptionTerminated) == .retainedUntilProcessTeardown)
  #expect(ThreadUserResourceReclaimDisposition(endCause: .processTerminationRequested) == .retainedUntilProcessTeardown)
  #expect(ThreadUserResourceReclaimDisposition(endCause: .exited).requiresPerThreadUserRelease)
  #expect(!ThreadUserResourceReclaimDisposition(endCause: .killed).requiresPerThreadUserRelease)
}

@Test func voluntaryExitReclaimsKernelAndUserResourcesExactlyOnceBeforeRetirement() {
  withReclaimRegistry(capacity: 1) { registry in
    let token = admitReclaimThread(&registry, id: 1)
    startReclaimThread(&registry, token)
    #expect(registry.threadExited(token, code: 9) == .ended(processEmpty: true))

    var events: [String] = []
    let drain = registry.drainEndedResources(
      maximum: 4,
      releaseKernelResources: { ended in
        events.append("kernel\(ended.id)")
        return true
      },
      releaseUserResources: { ended in
        events.append("user\(ended.id)")
        return true
      })
    #expect(events == ["kernel1", "user1"])
    #expect(drain.attempted == 1)
    #expect(drain.retired == 1)
    #expect(drain.kernelResourceCommits == 1)
    #expect(drain.userResourceCommits == 1)
    #expect(drain.retainedUserResources == 0)
    #expect(!drain.remaining)
    #expect(registry.occupiedCount == 0)
  }
}

@Test func noncooperativeEndsRetainUserMemoryUntilProcessTeardown() {
  withReclaimRegistry(capacity: 6) { registry in
    let killed = admitReclaimThread(&registry, id: 1)
    startReclaimThread(&registry, killed)
    _ = registry.requestStop(killed, alreadyAtSafePoint: { _ in true })
    #expect(registry.snapshot(of: killed)?.endCause == .killed)

    let killedBeforeStart = admitReclaimThread(&registry, id: 2)
    _ = registry.requestStop(killedBeforeStart)
    #expect(registry.snapshot(of: killedBeforeStart)?.endCause == .killedBeforeStart)

    let exception = admitReclaimThread(&registry, id: 3)
    startReclaimThread(&registry, exception)
    _ = registry.endAtException(exception)
    #expect(registry.snapshot(of: exception)?.endCause == .exceptionTerminated)

    let processStopped = admitReclaimThread(&registry, id: 4)
    _ = processStopped
    let sweep = registry.requestStopAll()
    #expect(sweep.visited == 1)

    var userReleases: [UInt64] = []
    let drain = registry.drainEndedResources(
      maximum: 8,
      releaseKernelResources: { _ in true },
      releaseUserResources: { ended in
        userReleases.append(ended.id)
        return true
      })
    #expect(userReleases.isEmpty)
    #expect(drain.attempted == 4)
    #expect(drain.retired == 4)
    #expect(drain.kernelResourceCommits == 4)
    #expect(drain.userResourceCommits == 0)
    #expect(drain.retainedUserResources == 4)
    #expect(registry.occupiedCount == 0)
  }
}

@Test func creationRollbackReclaimsUserResourcesWithoutTreatingThemAsKilled() {
  withReclaimRegistry(capacity: 1) { registry in
    let token = admitReclaimThread(&registry, id: 5)
    #expect(registry.discardBeforeStart(token) == .ended(processEmpty: true))
    var userReleases: [UInt64] = []
    let drain = registry.drainEndedResources(
      maximum: 1,
      releaseKernelResources: { _ in true },
      releaseUserResources: { ended in
        userReleases.append(ended.id)
        return true
      })
    #expect(userReleases == [5])
    #expect(drain.retired == 1)
    #expect(drain.retainedUserResources == 0)
  }
}

@Test func retrySkipsCommittedResourceClassesAndNeverRepeatsThem() {
  withReclaimRegistry(capacity: 1) { registry in
    let token = admitReclaimThread(&registry, id: 7)
    startReclaimThread(&registry, token)
    #expect(registry.threadExited(token, code: 0) == .ended(processEmpty: true))

    var kernelCalls = 0
    var userCalls = 0
    let first = registry.drainEndedResources(
      maximum: 1,
      releaseKernelResources: { _ in
        kernelCalls += 1
        return true
      },
      releaseUserResources: { _ in
        userCalls += 1
        return false
      })
    #expect(first.attempted == 1)
    #expect(first.retired == 0)
    #expect(first.refusals == 1)
    #expect(first.kernelResourceCommits == 1)
    #expect(first.userResourceCommits == 0)
    #expect(registry.occupiedCount == 1)

    let second = registry.drainEndedResources(
      maximum: 1,
      releaseKernelResources: { _ in
        kernelCalls += 1
        return true
      },
      releaseUserResources: { _ in
        userCalls += 1
        return true
      })
    #expect(kernelCalls == 1)
    #expect(userCalls == 2)
    #expect(second.retired == 1)
    #expect(second.kernelResourceCommits == 0)
    #expect(second.userResourceCommits == 1)
    #expect(registry.occupiedCount == 0)
  }
}

@Test func kernelResourceRefusalDoesNotCommitUserTeardownOutOfOrder() {
  withReclaimRegistry(capacity: 1) { registry in
    let token = admitReclaimThread(&registry, id: 8)
    startReclaimThread(&registry, token)
    #expect(registry.threadExited(token, code: 0) == .ended(processEmpty: true))
    var kernelCalls = 0
    var userCalls = 0
    let first = registry.drainEndedResources(
      maximum: 1,
      releaseKernelResources: { _ in
        kernelCalls += 1
        return false
      },
      releaseUserResources: { _ in
        userCalls += 1
        return true
      })
    #expect(kernelCalls == 1)
    #expect(userCalls == 0)
    #expect(first.retired == 0)
    #expect(first.kernelResourceCommits == 0)
    #expect(registry.occupiedCount == 1)

    let second = registry.drainEndedResources(
      maximum: 1,
      releaseKernelResources: { _ in true },
      releaseUserResources: { _ in true })
    #expect(second.kernelResourceCommits == 1)
    #expect(second.userResourceCommits == 1)
    #expect(second.retired == 1)
    #expect(registry.occupiedCount == 0)
  }
}

@Test func refusedUserTeardownRotatesWithoutBlockingIndependentThreads() {
  withReclaimRegistry(capacity: 2) { registry in
    let firstToken = admitReclaimThread(&registry, id: 1)
    let secondToken = admitReclaimThread(&registry, id: 2)
    startReclaimThread(&registry, firstToken)
    startReclaimThread(&registry, secondToken)
    let activeBeforeExit = registry.activeCount
    #expect(activeBeforeExit == 2)
    #expect(registry.threadExited(firstToken, code: 0) == .ended(processEmpty: false))
    #expect(registry.threadExited(secondToken, code: 0) == .ended(processEmpty: true))
    let activeBeforeTeardown = registry.activeCount
    let occupiedBeforeTeardown = registry.occupiedCount
    #expect(activeBeforeTeardown == 0)
    #expect(occupiedBeforeTeardown == 2)
    var userOrder: [UInt64] = []
    let first = registry.drainEndedResources(
      maximum: 2,
      releaseKernelResources: { _ in true },
      releaseUserResources: { ended in
        userOrder.append(ended.id)
        return ended.id != 1
      })
    #expect(userOrder == [1, 2])
    #expect(first.attempted == 2)
    #expect(first.retired == 1)
    #expect(first.refusals == 1)
    #expect(first.remaining)

    let second = registry.drainEndedResources(
      maximum: 2,
      releaseKernelResources: { _ in true },
      releaseUserResources: { _ in true })
    #expect(second.retired == 1)
    #expect(!second.remaining)
    #expect(registry.occupiedCount == 0)
  }
}

@Test func resourceTeardownAtScaleRetainsOnlyNoncooperativeUserMemory() {
  withReclaimRegistry(capacity: 10_240) { registry in
    // Ten repetitions of a 1,024-thread teardown are pre-admitted so the
    // measured region contains only drain work. The ended FIFO therefore
    // supplies a fresh large population to every repetition instead of
    // measuring an already empty registry nine times.
    var setupFailed = false
    for id in 1...UInt64(10_240) {
      let token = admitReclaimThread(&registry, id: id)
      if id % 2 == 0 {
        startReclaimThread(&registry, token)
        _ = registry.threadExited(token, code: 0)
        if registry.snapshot(of: token)?.endCause != .exited { setupFailed = true }
      } else {
        _ = registry.requestStop(token)
        if registry.snapshot(of: token)?.endCause != .killedBeforeStart { setupFailed = true }
      }
    }
    #expect(!setupFailed)
    var userReleases = 0
    var total = ThreadResourceTeardownDrain()
    measureKernelOperations {
      var retiredInRepetition = 0
      while retiredInRepetition < 1_024 {
        let drain = registry.drainEndedResources(
          maximum: 64,
          releaseKernelResources: { _ in true },
          releaseUserResources: { _ in
            userReleases += 1
            return true
          })
        retiredInRepetition += drain.retired
        total.attempted += drain.attempted
        total.retired += drain.retired
        total.kernelResourceCommits += drain.kernelResourceCommits
        total.userResourceCommits += drain.userResourceCommits
        total.retainedUserResources += drain.retainedUserResources
        if drain.retired == 0 { break }
      }
    }
    #expect(total.retired == 10_240)
    #expect(total.kernelResourceCommits == 10_240)
    #expect(total.userResourceCommits == 5_120)
    #expect(total.retainedUserResources == 5_120)
    #expect(userReleases == 5_120)
    #expect(registry.occupiedCount == 0)
  }
}
