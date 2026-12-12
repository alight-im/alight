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
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
      isMain: false),
    entitlements: 0, entitlementCeiling: 0, keys: registryKeys(),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: isa, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14)!
}

private func registryThreadGeometry(
  _ isa: TaskISA, stackOrdinal: UInt64
) -> (base: UInt64, bytes: UInt64, top: UInt64, tcb: UInt64) {
  let page = isa.pageSize
  let base = page * (32 + stackOrdinal * 16)
  let bytes = page * 8
  let top = base + bytes
  // Keep the default control block just beyond the stack it belongs to. A
  // fixed process-wide address range eventually overlaps these per-ordinal
  // scale geometries, especially with x64/rv64's smaller pages, which would
  // make the test input invalid before it can exercise registry behavior.
  return (base, bytes, top, top + page)
}

private func registryThread(
  _ isa: TaskISA, tcb: UInt64? = nil, stackOrdinal: UInt64 = 0
) -> ThreadCreateContract {
  let page = isa.pageSize
  let geometry = registryThreadGeometry(isa, stackOrdinal: stackOrdinal)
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
  let contract = registryThread(isa, tcb: tcb, stackOrdinal: id)
  let runtime = ThreadRuntimeState(
    isa: isa, tcb: contract.tcb, availableUnits: .architecturallyPossible(for: isa))!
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
    let mismatchedRuntime = ThreadRuntimeState(
      isa: .aarch64, tcb: 0x40_1000, availableUnits: .architecturallyPossible(for: .aarch64))!
    #expect(registry.admit(id: 7, contract: contract, runtime: mismatchedRuntime) == .inconsistentMachineState)

    let runtime = ThreadRuntimeState(
      isa: .aarch64, tcb: 0x40_0000, availableUnits: .architecturallyPossible(for: .aarch64))!
    #expect(registry.token(forObjectID: 7) == nil)
    guard case .admitted(let token) = registry.admit(id: 7, contract: contract, runtime: runtime)
    else {
      Issue.record("valid admission refused")
      return
    }
    #expect(registry.token(forObjectID: 7) == token)
    #expect(registry.token(forObjectID: 0) == nil)
    #expect(registry.token(forObjectID: 8) == nil)
    #expect(registry.snapshot(of: token)?.phase == .suspended)
    #expect(registry.admit(id: 7, contract: contract, runtime: runtime) == .duplicateIdentifier)
    #expect(registry.start(token, process: wrongISAProcess) == .badState)
    #expect(registry.snapshot(of: token)?.phase == .suspended)

    guard case .started(let restore) = registry.start(token, process: process) else {
      Issue.record("valid start refused")
      return
    }
    #expect(restore.threadPointer == contract.tcb)
    #expect(restore.processInstall(after: nil) == .installProcessState)
    #expect(registry.start(token, process: process) == .badState)
    #expect(registry.activeCount == 1)

    #expect(registry.threadExited(token, code: -73) == .ended(processEmpty: true))
    #expect(registry.snapshot(of: token)?.endCause == .exited)
    #expect(registry.snapshot(of: token)?.exitCode == -73)
    #expect(registry.threadExited(token, code: -73) == .alreadyEnded)
    #expect(registry.endedCount == 1)
    #expect(registry.token(forObjectID: 7) == token)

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
    #expect(registry.token(forObjectID: 7) == nil)
    #expect(registry.occupiedCount == 0)

    let replacement = admit(&registry, id: 7, tcb: 0x40_0000)
    #expect(replacement.id == token.id)
    #expect(replacement.generation != token.generation)
    #expect(registry.token(forObjectID: 7) == replacement)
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

@Test func threadInfoTruthTracksQoSBlockingAndExactCPU() {
  withThreadRegistry(capacity: 1) { registry in
    let process = registryProcess(.aarch64)
    let contract = registryThread(.aarch64, tcb: 0x40_0000)
    let runtime = ThreadRuntimeState(
      isa: .aarch64, tcb: 0x40_0000, availableUnits: .architecturallyPossible(for: .aarch64))!
    #expect(registry.admit(id: 8, contract: contract, runtime: runtime, qos: 6) == .invalidQoS)
    #expect(registry.activeCount == 0)

    guard case .admitted(let token) = registry.admit(
      id: 8, contract: contract, runtime: runtime, qos: 4)
    else {
      Issue.record("valid admission refused")
      return
    }
    #expect(registry.snapshot(of: token)?.visibleState == .created)
    #expect(registry.snapshot(of: token)?.requestedQoS == 4)
    #expect(registry.snapshot(of: token)?.cpuTime == 0)
    let realtimeAccepted = registry.setRequestedQoS(5, of: token)
    let invalidQoSAccepted = registry.setRequestedQoS(6, of: token)
    #expect(realtimeAccepted)
    #expect(!invalidQoSAccepted)
    #expect(registry.snapshot(of: token)?.requestedQoS == 5)
    let createdBlockAccepted = registry.setBlocked(true, of: token)
    let createdChargeAccepted = registry.chargeCPU(1, to: token)
    #expect(!createdBlockAccepted)
    #expect(!createdChargeAccepted)

    guard case .started = registry.start(token, process: process) else {
      Issue.record("start refused")
      return
    }
    #expect(registry.snapshot(of: token)?.visibleState == .running)
    let firstChargeAccepted = registry.chargeCPU(17, to: token)
    let zeroChargeAccepted = registry.chargeCPU(0, to: token)
    #expect(firstChargeAccepted)
    #expect(!zeroChargeAccepted)
    #expect(registry.snapshot(of: token)?.cpuTime == 17)
    let overflowingChargeAccepted = registry.chargeCPU(UInt64.max - 16, to: token)
    #expect(!overflowingChargeAccepted)
    #expect(registry.snapshot(of: token)?.cpuTime == 17)

    let blockAccepted = registry.setBlocked(true, of: token)
    let repeatedBlockAccepted = registry.setBlocked(true, of: token)
    #expect(blockAccepted)
    #expect(!repeatedBlockAccepted)
    #expect(registry.snapshot(of: token)?.visibleState == .blocked)
    #expect(registry.restoreContract(for: token, process: process) == nil)
    #expect(registry.firstUse(.sve, of: token) == nil)
    #expect(registry.threadExited(token, code: 9) == .badState)
    #expect(registry.endAtException(token) == .badState)
    let blockedChargeAccepted = registry.chargeCPU(1, to: token)
    #expect(!blockedChargeAccepted)
    #expect(registry.snapshot(of: token)?.cpuTime == 17)

    #expect(registry.requestStop(token) == .stopRequested)
    #expect(registry.snapshot(of: token)?.phase == .stopping)
    #expect(registry.snapshot(of: token)?.visibleState == .blocked)
    let stoppingQoSAccepted = registry.setRequestedQoS(1, of: token)
    let stoppingBlockedChargeAccepted = registry.chargeCPU(11, to: token)
    let unblockAccepted = registry.setBlocked(false, of: token)
    let stoppingChargeAccepted = registry.chargeCPU(11, to: token)
    #expect(!stoppingQoSAccepted)
    #expect(!stoppingBlockedChargeAccepted)
    #expect(unblockAccepted)
    #expect(stoppingChargeAccepted)
    #expect(registry.snapshot(of: token)?.visibleState == .running)
    #expect(registry.completeStop(token) == .ended(processEmpty: true))
    #expect(registry.snapshot(of: token)?.visibleState == .terminated)
    #expect(registry.snapshot(of: token)?.requestedQoS == 5)
    #expect(registry.snapshot(of: token)?.cpuTime == 28)
    #expect(registry.snapshot(of: token)?.exitCode == 0)
    let endedBlockAccepted = registry.setBlocked(true, of: token)
    let endedQoSAccepted = registry.setRequestedQoS(1, of: token)
    let endedChargeAccepted = registry.chargeCPU(1, to: token)
    #expect(!endedBlockAccepted)
    #expect(!endedQoSAccepted)
    #expect(!endedChargeAccepted)
  }
}

@Test func qosBlockingAndCPUUpdatesStayExactAcrossALargeThreadPopulation() {
  // Blocking state, QoS replacement and CPU charging are independent token
  // lookups. Exercise them across thousands of live generations so treap
  // lookup and intrusive-chain occupancy remain part of the measured work;
  // the assertions count exact transitions rather than host time.
  let threads = 4_096
  withThreadRegistry(capacity: threads) { registry in
    measureKernelOperations {
      let process = registryProcess(.aarch64)
      var tokens: [ThreadExecutionToken] = []
      tokens.reserveCapacity(threads)
      var failures = 0
      for rawID in 1...UInt64(threads) {
        let contract = registryThread(.aarch64, stackOrdinal: rawID)
        let runtime = ThreadRuntimeState(
          isa: .aarch64, tcb: contract.tcb, availableUnits: .architecturallyPossible(for: .aarch64))!
        guard case .admitted(let token) = registry.admit(
          id: rawID, contract: contract, runtime: runtime, qos: UInt8(rawID % 6)),
          case .started = registry.start(token, process: process),
          registry.chargeCPU(rawID % 97 + 1, to: token),
          registry.setRequestedQoS(UInt8((rawID + 1) % 6), of: token),
          rawID % 2 != 0 || registry.setBlocked(true, of: token)
        else {
          failures += 1
          continue
        }
        tokens.append(token)
      }
      #expect(failures == 0)
      #expect(tokens.count == threads)

      var blocked = 0
      var running = 0
      var wrongQoS = 0
      var uncharged = 0
      for token in tokens {
        guard let snapshot = registry.snapshot(of: token) else {
          failures += 1
          continue
        }
        switch snapshot.visibleState {
        case .blocked: blocked += 1
        case .running: running += 1
        case .created, .terminated: failures += 1
        }
        if snapshot.requestedQoS != UInt8((token.id + 1) % 6) { wrongQoS += 1 }
        if snapshot.cpuTime != token.id % 97 + 1 { uncharged += 1 }
      }
      #expect(failures == 0)
      #expect(blocked == threads / 2)
      #expect(running == threads / 2)
      #expect(wrongQoS == 0)
      #expect(uncharged == 0)

      let sweep = registry.requestStopAll()
      #expect(sweep.visited == threads)
      #expect(sweep.stopRequests == threads)
      var completions = 0
      for token in tokens {
        if registry.completeStop(token) == .ended(processEmpty: token.id == UInt64(threads)) {
          completions += 1
        }
      }
      #expect(completions == threads)
      #expect(registry.activeCount == 0)

      var retired = 0
      while registry.nextEndedForTeardown() != nil {
        let drain = registry.drainEnded(maximum: 1_024) { _ in true }
        retired += drain.retired
      }
      #expect(retired == threads)
      #expect(registry.occupiedCount == 0)
    }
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
        let contract = registryThread(.aarch64, stackOrdinal: id)
        let runtime = ThreadRuntimeState(
          isa: .aarch64, tcb: contract.tcb, availableUnits: .architecturallyPossible(for: .aarch64))!
        if case .admitted = registry.admit(id: id, contract: contract, runtime: runtime) {
        } else {
          failures += 1
        }
      }
      #expect(failures == 0)
      #expect(registry.activeCount == threads)
      #expect(registry.occupiedCount == threads)

      let overflowContract = registryThread(.aarch64, stackOrdinal: UInt64(threads + 1))
      let overflowRuntime = ThreadRuntimeState(
        isa: .aarch64, tcb: overflowContract.tcb, availableUnits: .architecturallyPossible(for: .aarch64))!
      #expect(registry.admit(
        id: UInt64(threads + 1), contract: overflowContract, runtime: overflowRuntime
      ) == .capacityExhausted)

      var random: UInt64 = 0x9E37_79B9_7F4A_7C15
      var lookupFailures = 0
      for _ in 0..<4_096 {
        random ^= random << 13
        random ^= random >> 7
        random ^= random << 17
        let id = 1 + random % UInt64(threads)
        if registry.token(forObjectID: id)?.id != id { lookupFailures += 1 }
      }
      #expect(lookupFailures == 0)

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

@Test func userStackGuardIdentityUsesExactGenerationAndImmutableGeometry() {
  withThreadRegistry(capacity: 1) { registry in
    let id: UInt64 = 3
    let token = admit(&registry, id: id)
    let geometry = registryThreadGeometry(.aarch64, stackOrdinal: id)
    let foreign = registryThreadGeometry(.aarch64, stackOrdinal: id + 1)
    #expect(registry.isUserStackMappingBase(of: token, mappingBase: geometry.base) == true)
    #expect(registry.isUserStackMappingBase(of: token, mappingBase: foreign.base) == false)

    let stale = ThreadExecutionToken(id: token.id, generation: token.generation + 1)!
    #expect(registry.isUserStackMappingBase(of: stale, mappingBase: geometry.base) == nil)
  }
}

@Test func creationTimeSchedulingContractIsExactFromTheAdmissionEdge() {
  withThreadRegistry(capacity: 2) { registry in
    let contract = registryThread(.aarch64, stackOrdinal: 1)
    let runtime = ThreadRuntimeState(
      isa: .aarch64, tcb: contract.tcb, availableUnits: .architecturallyPossible(for: .aarch64))!
    guard let creation = ThreadSchedulingContract(relativePriority: -9, requestedSlice: 17_000_000)
    else {
      Issue.record("valid creation scheduling contract was refused")
      return
    }
    guard case .admitted(let token) = registry.admit(
      id: 1, contract: contract, runtime: runtime, scheduling: creation)
    else {
      Issue.record("scheduling-carrying admission failed")
      return
    }
    #expect(registry.snapshot(of: token)?.scheduling == creation)

    // Admission without explicit creation state is the section 12.2 default
    // of priority zero with a 3 ms request, bit-for-bit.
    let second = admit(&registry, id: 2)
    #expect(registry.snapshot(of: second)?.scheduling == .default)
  }
}
