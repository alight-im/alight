import TarwinTaskCore
import Testing

private func registryKey(_ low: UInt64) -> ProcessKey128 {
  ProcessKey128(low: low, high: low + 1)
}

private func registryKeys() -> ProcessKeySet {
  ProcessKeySet(
    ia: registryKey(101), ib: registryKey(201), da: registryKey(301),
    db: registryKey(401), ga: registryKey(501))
}

private func registryProcess(_ isa: TaskISA) -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: isa,
    identity: ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false),
    entitlements: 0, entitlementCeiling: 0, keys: registryKeys(),
    memoryTagging: .disabled, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: isa, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14)!
}

private func registryThread(
  _ isa: TaskISA, tcb: UInt64 = 0x40_0000, stackOrdinal: UInt64 = 0
) -> ThreadCreateContract {
  let page = isa.pageSize
  let base = page * (32 + stackOrdinal * 16)
  let stackBytes = page * 8
  let top = base + stackBytes
  let sp = isa == .x64 ? top - 8 : top
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: stackBytes, isa: isa)!
  return ThreadCreateContract(
    isa: isa, entry: 0x1100, argument: 0, stackPointer: sp, tcb: tcb,
    userStackBase: base, userStackBytes: stackBytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: isa),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}

private func withThreadRegistry<T>(
  capacity: Int, _ body: (inout ProcessThreadRegistry) throws -> T
) rethrows -> T {
  var storage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: capacity)
  return try storage.withUnsafeMutableBufferPointer { buffer in
    var registry = ProcessThreadRegistry(storage: buffer)
    return try body(&registry)
  }
}

private func admit(
  _ registry: inout ProcessThreadRegistry, id: UInt64, isa: TaskISA = .aarch64,
  tcb: UInt64? = nil
) -> ThreadExecutionToken {
  let threadControlBlock = tcb ?? (0x40_0000 + id * 0x1000)
  let contract = registryThread(isa, tcb: threadControlBlock, stackOrdinal: id)
  let runtime = ThreadRuntimeState(isa: isa, tcb: threadControlBlock)!
  guard case .admitted(let token) = registry.admit(id: id, contract: contract, runtime: runtime)
  else {
    Issue.record("thread admission failed")
    return ThreadExecutionToken(id: 1, generation: 1)!
  }
  return token
}

@Test func admissionStartAndRetirementProveExactMachineIdentity() {
  withThreadRegistry(capacity: 2) { registry in
    let process = registryProcess(.aarch64)
    let wrongISAProcess = registryProcess(.x64)
    let contract = registryThread(.aarch64, tcb: 0x40_0000)
    let mismatchedRuntime = ThreadRuntimeState(isa: .aarch64, tcb: 0x40_1000)!
    #expect(registry.admit(id: 7, contract: contract, runtime: mismatchedRuntime) == .inconsistentMachineState)

    let runtime = ThreadRuntimeState(isa: .aarch64, tcb: 0x40_0000)!
    guard case .admitted(let token) = registry.admit(id: 7, contract: contract, runtime: runtime)
    else {
      Issue.record("valid admission refused")
      return
    }
    #expect(registry.snapshot(of: token)?.phase == .suspended)
    #expect(registry.admit(id: 7, contract: contract, runtime: runtime) == .duplicateIdentifier)
    #expect(registry.start(token, process: wrongISAProcess) == .badState)
    #expect(registry.snapshot(of: token)?.phase == .suspended)

    guard case .started(let restore) = registry.start(token, process: process) else {
      Issue.record("valid start refused")
      return
    }
    #expect(restore.threadPointer == 0x40_0000)
    #expect(restore.processInstall(after: nil) == .installProcessState)
    #expect(registry.start(token, process: process) == .badState)
    #expect(registry.activeCount == 1)

    #expect(registry.threadExited(token, code: -73) == .ended(processEmpty: true))
    #expect(registry.snapshot(of: token)?.endCause == .exited)
    #expect(registry.snapshot(of: token)?.exitCode == -73)
    #expect(registry.threadExited(token, code: -73) == .alreadyEnded)
    #expect(registry.endedCount == 1)

    var tornDown: [UInt64] = []
    let drain = registry.drainEnded(maximum: 4) { ended in
      tornDown.append(ended.id)
      return true
    }
    #expect(drain.attempted == 1)
    #expect(drain.retired == 1)
    #expect(!drain.remaining)
    #expect(tornDown == [7])
    #expect(registry.snapshot(of: token) == nil)
    #expect(registry.occupiedCount == 0)

    let replacement = admit(&registry, id: 7, tcb: 0x40_0000)
    #expect(replacement.id == token.id)
    #expect(replacement.generation != token.generation)
    #expect(registry.start(token, process: process) == .invalidToken)
  }
}

@Test func killWinsItsRaceButStillOwesASafePoint() {
  withThreadRegistry(capacity: 3) { registry in
    let process = registryProcess(.aarch64)
    let killed = admit(&registry, id: 1)
    let suspended = admit(&registry, id: 2)
    guard case .started = registry.start(killed, process: process) else {
      Issue.record("start refused")
      return
    }

    #expect(registry.requestStop(killed) == .stopRequested)
    #expect(registry.snapshot(of: killed)?.phase == .stopping)
    #expect(registry.threadExited(killed, code: 5) == .alreadyStopping)
    #expect(registry.activeCount == 2)
    #expect(registry.completeStop(killed) == .ended(processEmpty: false))
    #expect(registry.snapshot(of: killed)?.endCause == .killed)
    #expect(registry.snapshot(of: killed)?.exitCode == 0)

    #expect(registry.requestStop(suspended) == .stoppedBeforeStart(processEmpty: true))
    #expect(registry.snapshot(of: suspended)?.endCause == .killedBeforeStart)
    #expect(registry.activeCount == 0)
    #expect(registry.endedCount == 2)
  }
}

@Test func retirementDrainRotatesRefusalsWithoutDroppingIndependentTeardown() {
  withThreadRegistry(capacity: 3) { registry in
    let first = admit(&registry, id: 1)
    let second = admit(&registry, id: 2)
    #expect(registry.discardBeforeStart(first) == .ended(processEmpty: false))
    #expect(registry.discardBeforeStart(second) == .ended(processEmpty: true))
    #expect(registry.nextEndedForTeardown() == first)

    var firstRefused = false
    var tornDown: [UInt64] = []
    let firstDrain = registry.drainEnded(maximum: 2) { token in
      if token == first, !firstRefused {
        firstRefused = true
        return false
      }
      tornDown.append(token.id)
      return true
    }
    #expect(firstDrain.attempted == 2)
    #expect(firstDrain.retired == 1)
    #expect(firstDrain.refusals == 1)
    #expect(firstDrain.remaining)
    #expect(tornDown == [2])
    #expect(registry.nextEndedForTeardown() == first)

    let secondDrain = registry.drainEnded(maximum: 2) { token in
      tornDown.append(token.id)
      return true
    }
    #expect(secondDrain.retired == 1)
    #expect(!secondDrain.remaining)
    #expect(tornDown == [2, 1])
    #expect(registry.occupiedCount == 0)
  }
}

@Test func processStopSweepCondemnsEveryActiveMemberExactlyOnce() {
  withThreadRegistry(capacity: 5) { registry in
    let process = registryProcess(.aarch64)
    let suspended = admit(&registry, id: 1)
    let running = admit(&registry, id: 2)
    let alreadyStopping = admit(&registry, id: 3)
    guard case .started = registry.start(running, process: process),
      case .started = registry.start(alreadyStopping, process: process)
    else {
      Issue.record("start refused")
      return
    }
    #expect(registry.requestStop(alreadyStopping) == .stopRequested)

    let sweep = registry.requestStopAll()
    #expect(sweep.visited == 3)
    #expect(sweep.stoppedBeforeStart == 1)
    #expect(sweep.stopRequests == 1)
    #expect(sweep.alreadyStopping == 1)
    #expect(!sweep.processEmpty)
    #expect(registry.snapshot(of: suspended)?.endCause == .processTerminationRequested)
    #expect(registry.activeCount == 2)

    var activeIDs: [UInt64] = []
    registry.forEachActive { activeIDs.append($0.id) }
    #expect(activeIDs == [2, 3])
    #expect(registry.completeStop(running) == .ended(processEmpty: false))
    #expect(registry.completeStop(alreadyStopping) == .ended(processEmpty: true))
    #expect(registry.activeCount == 0)
  }
}

@Test func lazyVectorStateJoinsTheRegistryMachineRestore() {
  withThreadRegistry(capacity: 1) { registry in
    let process = registryProcess(.aarch64)
    let token = admit(&registry, id: 4)
    guard case .started = registry.start(token, process: process) else {
      Issue.record("start refused")
      return
    }
    #expect(registry.firstUse(.sve, of: token) == .trapOnceAndEnable)
    #expect(registry.firstUse(.sve, of: token) == .alreadyEnabled)
    let restore = registry.restoreContract(for: token, process: process)
    #expect(restore?.saveMask.baseFloatingPointAndVector == true)
    #expect(restore?.saveMask.sve == true)
    #expect(restore?.saveMask.sme == false)
    #expect(registry.threadExited(token, code: -73) == .ended(processEmpty: true))
    #expect(registry.firstUse(.sme, of: token) == nil)
    #expect(registry.restoreContract(for: token, process: process) == nil)
  }
}

@Test func maximumThreadPopulationAdmissionStopAndRetirementStayExact() {
  // §32's creator-selected maximum width for one process. The registry is
  // fixed backing: admission fills it exactly, one more is refused, process
  // termination visits every member once and retirement drains exactly the
  // ended population. The repetition keeps lookup and chain manipulation in
  // the benchmark workload rather than asserting a host timing constant.
  let threads = 65_536
  withThreadRegistry(capacity: threads) { registry in
    measureKernelOperations {
      var failures = 0
      for id in 1...UInt64(threads) {
        let threadControlBlock = 0x40_0000 + id * 0x1000
        let contract = registryThread(.aarch64, tcb: threadControlBlock, stackOrdinal: id)
        let runtime = ThreadRuntimeState(isa: .aarch64, tcb: threadControlBlock)!
        if case .admitted = registry.admit(id: id, contract: contract, runtime: runtime) {
        } else {
          failures += 1
        }
      }
      #expect(failures == 0)
      #expect(registry.activeCount == threads)
      #expect(registry.occupiedCount == threads)

      let overflowContract = registryThread(.aarch64, tcb: 0x80_0000, stackOrdinal: UInt64(threads + 1))
      let overflowRuntime = ThreadRuntimeState(isa: .aarch64, tcb: 0x80_0000)!
      #expect(registry.admit(
        id: UInt64(threads + 1), contract: overflowContract, runtime: overflowRuntime
      ) == .capacityExhausted)

      var visited = 0
      registry.forEachActive { _ in visited += 1 }
      #expect(visited == threads)
      let sweep = registry.requestStopAll()
      #expect(sweep.visited == threads)
      #expect(sweep.stoppedBeforeStart == threads)
      #expect(sweep.processEmpty)
      #expect(registry.endedCount == threads)

      var retired = 0
      while registry.nextEndedForTeardown() != nil {
        let drain = registry.drainEnded(maximum: 4_096) { _ in true }
        retired += drain.retired
        #expect(drain.refusals == 0)
      }
      #expect(retired == threads)
      #expect(registry.occupiedCount == 0)

      // Empty the registry before the next repetition. The slots are then
      // reusable with fresh generations, which is the scale behavior being
      // measured rather than repeated one-shot allocation.
    }
  }
}
