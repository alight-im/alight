import TVMM
import TarwinHV
import TarwinObject
import Testing

// tvmm's system-call binding against the kernel's own call path: every
// expectation is stated on the kernel side (what the hypervisor was asked to
// do) or on tvmm's side (what it was told), never on the words in between.

private func machine(
  _ architecture: MachineCpuArchitecture, handles: Int = 64
) -> (HostedKernel, TvmmNativeHypervisor<HostedKernel>, UInt64) {
  let kernel = HostedKernel(handles: handles)
  let hypervisor = TvmmNativeHypervisor(gate: kernel)
  guard
    case .success(let vm) = hypervisor.createMachine(
      TvmmMachineConfiguration(architecture: architecture, addressBits: 40, cpuFeatures: 0))
  else { preconditionFailure() }
  return (kernel, hypervisor, vm)
}

private func failure<T>(_ result: Result<T, TvmmHypervisorError>) -> TvmmHypervisorError? {
  if case .failure(let error) = result { return error }
  return nil
}

@Test func machineCreationCarriesTheConfigurationAndEachArchitecturesController() {
  for (asked, architecture, controller) in [
    (MachineCpuArchitecture.aarch64, GuestArchitecture.aarch64,
      GuestInterruptControllerKind.vGicv3Its),
    (.x64, .x64, .localApic), (.rv64, .rv64, .aiaImsic),
  ] {
    let kernel = HostedKernel()
    let hypervisor = TvmmNativeHypervisor(gate: kernel)
    let result = hypervisor.createMachine(
      TvmmMachineConfiguration(
        architecture: asked, addressBits: 39, cpuFeatures: 0x0d, nested: asked == .x64,
        confidential: asked == .rv64))
    guard case .success = result, let made = kernel.world.configuration else {
      Issue.record("kernel refused \(asked)")
      continue
    }
    #expect(made.architecture == architecture && made.interruptController == controller)
    #expect(made.addressBits == 39 && made.cpuFeatures == 0x0d)
    #expect(made.nested == (asked == .x64) && made.confidential == (asked == .rv64))
  }
}

@Test func everyKernelRefusalReachesTvmmAsItsOwnError() {
  let (kernel, hypervisor, vm) = machine(.aarch64)
  for (refusal, expected) in [
    (HvError.accessDenied, TvmmHypervisorError.accessDenied),
    (.featureUnavailable, .unsupported), (.invalid, .invalidArgument), (.limit, .limit),
    (.busy, .busy), (.wrongThread, .badState), (.outOfMemory, .outOfMemory),
  ] {
    kernel.world.refusal = refusal
    #expect(
      failure(
        hypervisor.map(
          machine: vm, memory: 9, offset: 0, length: 4096, guestAddress: 0, permissions: .read))
        == expected)
    #expect(failure(hypervisor.inject(machine: vm, .line(3))) == expected)
  }
  kernel.world.refusal = nil
  #expect(kernel.world.mappings.isEmpty && kernel.world.lines.isEmpty)

  // A name that is not a handle, a handle of another kind, and a handle
  // without the right are told apart.
  #expect(failure(hypervisor.unmap(machine: 0x7777, guestAddress: 0, length: 4096)) == .invalidHandle)
  guard case .success(let cpu) = hypervisor.createCpu(machine: vm, index: 0),
    let (_, readOnly) = kernel.world.install(
      kind: TarwinKind.virtualMachine, rights: TarwinRights.read)
  else {
    Issue.record("fixture")
    return
  }
  #expect(failure(hypervisor.assignDevice(machine: cpu, slot: 1)) == .wrongType)
  #expect(failure(hypervisor.assignDevice(machine: readOnly, slot: 1)) == .accessDenied)
  #expect(kernel.world.slots.isEmpty)
  // A second vCPU at an index already taken.
  #expect(failure(hypervisor.createCpu(machine: vm, index: 0)) == .busy)
}

@Test func guestMemoryInterruptsAndDevicesArriveAsAsked() {
  let (kernel, hypervisor, vm) = machine(.x64)
  #expect(
    failure(
      hypervisor.map(
        machine: vm, memory: 21, offset: 0x2000, length: 0x40_0000, guestAddress: 0x10_0000,
        permissions: [.read, .write])) == nil)
  #expect(
    failure(
      hypervisor.map(
        machine: vm, memory: 22, offset: 0, length: 0x1000, guestAddress: 0xf000,
        permissions: [.read, .execute])) == nil)
  #expect(
    kernel.world.mappings == [
      GuestMapping(
        memory: 21, offset: 0x2000, length: 0x40_0000, guestAddress: 0x10_0000, permissions: 3),
      GuestMapping(memory: 22, offset: 0, length: 0x1000, guestAddress: 0xf000, permissions: 5),
    ])
  // An overlap is the kernel's to refuse; nothing is replaced.
  #expect(
    failure(
      hypervisor.map(
        machine: vm, memory: 23, offset: 0, length: 0x2000, guestAddress: 0xf000,
        permissions: .read)) == .busy)
  #expect(failure(hypervisor.unmap(machine: vm, guestAddress: 0xf000, length: 0x1000)) == nil)
  #expect(kernel.world.mappings.count == 1 && kernel.world.mappings[0].memory == 21)

  #expect(failure(hypervisor.inject(machine: vm, .line(33))) == nil)
  #expect(
    failure(hypervisor.inject(machine: vm, .message(first: 0xfee0_1000, second: 0x41, third: 0x18)))
      == nil)
  #expect(kernel.world.lines == [33])
  #expect(kernel.world.messages == [[0xfee0_1000, 0x41, 0x18]])

  #expect(failure(hypervisor.assignDevice(machine: vm, slot: 0x55)) == nil)
  #expect(failure(hypervisor.assignDevice(machine: vm, slot: 0x55)) == .busy)
  #expect(kernel.world.slots == [0x55])
}

@Test func dirtyLogOfALargeRangeReturnsEachDirtyPageExactlyOnce() {
  let (kernel, hypervisor, vm) = machine(.aarch64)
  let base: UInt64 = 0x4000_0000
  // 1 GiB and a ragged tail: more than one call, and a last call that is
  // neither a whole chunk nor a whole word.
  let pages: UInt64 = 262_144 + 77
  var expected = Set<UInt64>()
  var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
  for _ in 0..<5000 {
    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    expected.insert(base / 4096 + (seed >> 33) % pages)
  }
  expected.insert(base / 4096)
  expected.insert(base / 4096 + pages - 1)
  // Dirty pages either side of the range stay dirty.
  let outside: Set<UInt64> = [base / 4096 - 1, base / 4096 + pages]
  kernel.world.dirty = expected.union(outside)

  var seen = Set<UInt64>()
  var duplicates = 0
  var next = base
  let result = hypervisor.dirtyLog(
    machine: vm, guestAddress: base, length: pages * 4096, pageSize: 4096
  ) { address, words in
    #expect(address == next)
    next = address + UInt64(words.count) * 64 * 4096
    for (index, word) in words.enumerated() {
      var bits = word
      while bits != 0 {
        let page = address / 4096 + UInt64(index * 64 + bits.trailingZeroBitCount)
        if !seen.insert(page).inserted { duplicates += 1 }
        bits &= bits - 1
      }
    }
  }
  #expect(failure(result) == nil)
  #expect(seen == expected && duplicates == 0)
  #expect(kernel.world.dirty == outside)
  #expect(kernel.world.dirtyCalls > 1)

  // Reading again finds the range clean.
  var again = 0
  _ = hypervisor.dirtyLog(machine: vm, guestAddress: base, length: pages * 4096, pageSize: 4096) {
    _, words in
    for word in words { again += word.nonzeroBitCount }
  }
  #expect(again == 0)
}

@Test func dirtyLogKeepsWhatWasReadBeforeAFailureAndRefusesUnalignedRanges() {
  let (kernel, hypervisor, vm) = machine(.aarch64)
  var consumed = 0
  for (address, length) in [(UInt64(0x1001), UInt64(4096)), (0x1000, 100), (0x1000, 0)] {
    #expect(
      failure(
        hypervisor.dirtyLog(machine: vm, guestAddress: address, length: length, pageSize: 4096) {
          _, _ in consumed += 1
        }) == .invalidArgument)
  }
  #expect(consumed == 0 && kernel.world.dirtyCalls == 0)

  // The kernel fails the second call: the first call's pages were already
  // handed over, and the rest are still dirty in the kernel.
  let chunkPages = UInt64(TvmmNativeHypervisor<HostedKernel>.dirtyLogChunkWords * 64)
  kernel.world.dirty = [1, chunkPages + 1]
  var pagesSeen: [UInt64] = []
  let result = hypervisor.dirtyLog(
    machine: vm, guestAddress: 0, length: chunkPages * 2 * 4096, pageSize: 4096
  ) { address, words in
    for (index, word) in words.enumerated() where word != 0 {
      pagesSeen.append(address / 4096 + UInt64(index * 64 + word.trailingZeroBitCount))
    }
    kernel.world.refusal = .outOfMemory
  }
  #expect(failure(result) == .outOfMemory)
  #expect(pagesSeen == [1] && kernel.world.dirty == [chunkPages + 1])
}

private func tables() -> (GuestAperture, [GuestAperture]) {
  (
    GuestAperture(base: 0x20_0000, length: 0x10000),
    [
      GuestAperture(base: 0x100_0000, length: 0x80_0000),
      GuestAperture(base: 0x9000, length: 0x3000),
    ]
  )
}

@Test func x64BootCpuEntryIsAdmittedByTheKernelsOwnStateChecks() {
  let (kernel, hypervisor, vm) = machine(.x64)
  guard case .success(let handle) = hypervisor.createCpu(machine: vm, index: 0),
    let environment = TvmmX64BootEnvironment.compose(tables: tables().0, identity: tables().1)
  else {
    Issue.record("fixture")
    return
  }
  let cpu = TvmmNativeCpu(architecture: .x64, handle: handle, index: 0, port: hypervisor)
  let kernelCpu = kernel.world.cpus[0]
  let reset = kernelCpu.system
  #expect(cpu.systemState()?.words == reset)

  #expect(
    cpu.prepareInitialBoot(
      entry: 0x100_0040, state: .x64(rdi: 0x9000), system: environment.system))
  // The kernel holds the long-mode state tvmm composed, the entry address
  // and the boot information pointer, and nothing else in the bank.
  #expect(kernelCpu.system == environment.system.words && kernelCpu.system != reset)
  #expect(kernelCpu.pc == 0x100_0040)
  let integers = kernelCpu.integers()
  #expect(integers[7] == 0x9000)
  #expect(integers.enumerated().allSatisfy { $0.offset == 7 || $0.element == 0 })
  #expect(cpu.systemState() == environment.system)

  // The guest runs and the first exit comes back.
  #expect(cpu.run()?.reason == .shutdown)
  #expect(kernelCpu.entries == 1)
}

@Test func aStateTheProcessorWouldRefuseLeavesTheVcpuUntouched() {
  let (kernel, hypervisor, vm) = machine(.x64)
  guard case .success(let handle) = hypervisor.createCpu(machine: vm, index: 0),
    let environment = TvmmX64BootEnvironment.compose(tables: tables().0, identity: tables().1)
  else {
    Issue.record("fixture")
    return
  }
  let cpu = TvmmNativeCpu(architecture: .x64, handle: handle, index: 0, port: hypervisor)
  let kernelCpu = kernel.world.cpus[0]
  let before = (kernelCpu.system, kernelCpu.integers(), kernelCpu.pc)
  var words = environment.system.words
  words[2] = 0  // paging in long mode without PAE
  guard let broken = TvmmX64SystemState(words: words) else {
    Issue.record("fixture")
    return
  }
  #expect(!cpu.prepareInitialBoot(entry: 0x100_0040, state: .x64(rdi: 0x9000), system: broken))
  #expect(kernelCpu.system == before.0 && kernelCpu.integers() == before.1)
  #expect(kernelCpu.pc == before.2 && !cpu.started)
  #expect(cpu.run() == nil && kernelCpu.entries == 0)
}

@Test func secondaryCpusStartAtTheirEntryOnEveryArchitecture() {
  for (architecture, argument) in [
    (MachineCpuArchitecture.aarch64, 0), (.rv64, 11),
  ] {
    let (kernel, hypervisor, vm) = machine(architecture)
    guard case .success = hypervisor.createCpu(machine: vm, index: 0),
      case .success(let handle) = hypervisor.createCpu(machine: vm, index: 1)
    else {
      Issue.record("fixture")
      continue
    }
    let cpu = TvmmNativeCpu(architecture: architecture, handle: handle, index: 1, port: hypervisor)
    #expect(cpu.start(entry: 0x8020_0000, context: 0xabcd))
    let kernelCpu = kernel.world.cpus[1]
    #expect(kernelCpu.pc == 0x8020_0000)
    #expect(kernelCpu.integers()[argument] == 0xabcd)
    if architecture == .rv64 { #expect(kernelCpu.integers()[10] == 1) }
    #expect(kernel.world.cpus[0].pc == 0)
    // An entry the architecture cannot execute is refused by the kernel.
    let (_, other, otherVm) = machine(architecture)
    guard case .success(let second) = other.createCpu(machine: otherVm, index: 0) else { continue }
    let misaligned = TvmmNativeCpu(architecture: architecture, handle: second, index: 0, port: other)
    #expect(!misaligned.start(entry: 0x8020_0001, context: 0))
    #expect(!misaligned.started)
  }
}

@Test func exitsAndTheirCompletionsRoundTripThroughTheKernel() {
  let (kernel, hypervisor, vm) = machine(.aarch64)
  guard case .success(let handle) = hypervisor.createCpu(machine: vm, index: 0) else {
    Issue.record("fixture")
    return
  }
  let cpu = TvmmNativeCpu(architecture: .aarch64, handle: handle, index: 0, port: hypervisor)
  let kernelCpu = kernel.world.cpus[0]
  kernelCpu.script = [
    ExitRecord(
      reason: .mmio, address: 0x0900_0018, width: 4, write: false, data: 0, registerIndex: 9),
    ExitRecord(
      reason: .mmio, address: 0x0900_0000, width: 1, write: true, data: 0x41, registerIndex: 0),
    ExitRecord(
      reason: .hypercall, address: 0, width: 0, write: false, data: 0, registerIndex: 0,
      hypercall: HypercallInfo(kind: .hvc, immediate: 0, aarch32: false)),
    ExitRecord(reason: .wait, address: 0, width: 0, write: false, data: 0, registerIndex: 0),
  ]
  #expect(cpu.start(entry: 0x4000_0000, context: 0x4800_0000))

  // A device read: tvmm sees the access the guest made, and the value it
  // supplies lands in the register the instruction named.
  guard let read = cpu.run() else {
    Issue.record("no exit")
    return
  }
  #expect(read.reason == .mmio && read.address == 0x0900_0018 && read.width == 4 && !read.write)
  #expect(read.registerIndex == 9)

  // Entering again without the value would invent one; the kernel refuses
  // and the guest has not moved.
  #expect(cpu.run() == nil)
  #expect(kernelCpu.entries == 1 && kernelCpu.pc == 0x4000_0000)

  #expect(cpu.completeMmioRead(register: 9, width: 4, value: 0x90))
  guard let write = cpu.run() else {
    Issue.record("no exit")
    return
  }
  #expect(kernelCpu.integers()[9] == 0x90 && kernelCpu.pc == 0x4000_0004)
  #expect(write.reason == .mmio && write.write && write.data == 0x41 && write.width == 1)
  #expect(cpu.completeMmioWrite(width: 1, data: 0x41))

  // A hypercall: its return value goes back in the first argument register.
  guard let call = cpu.run() else {
    Issue.record("no exit")
    return
  }
  #expect(call.reason == .hypercall && call.hypercall?.kind == .hvc)
  #expect(cpu.integerRegister(0) == 0x4800_0000)
  #expect(cpu.completeHypercall(returnValue: 0xffff_ffff_ffff_fffe))
  #expect(cpu.run()?.reason == .wait)
  #expect(kernelCpu.integers()[0] == 0xffff_ffff_ffff_fffe && kernelCpu.pc == 0x4000_000c)
  // The guest is idle; a device interrupt injected through tvmm lets the
  // next run in.
  #expect(failure(hypervisor.inject(machine: vm, .line(27))) == nil)
  #expect(cpu.run()?.reason == .shutdown)
  #expect(kernelCpu.entries == 5 && kernelCpu.interruptsTaken == 1)
}

@Test func anExitRequestCancelsTheNextEntryAndOnlyTheCreatorMayRun() {
  let (kernel, hypervisor, vm) = machine(.rv64)
  guard case .success(let handle) = hypervisor.createCpu(machine: vm, index: 0) else {
    Issue.record("fixture")
    return
  }
  let cpu = TvmmNativeCpu(architecture: .rv64, handle: handle, index: 0, port: hypervisor)
  #expect(cpu.start(entry: 0x8000_0000, context: 0))
  #expect(cpu.requestExit())
  #expect(cpu.run()?.reason == .canceled)
  #expect(kernel.world.cpus[0].entries == 0)
  // The request was consumed: the next run enters.
  #expect(cpu.run()?.reason == .shutdown)
  #expect(kernel.world.cpus[0].entries == 1)

  // Another thread holding the handle cannot enter the guest.
  kernel.world.thread = 2
  #expect(cpu.run() == nil)
  #expect(kernel.world.cpus[0].entries == 1)
}

@Test func anIdleGuestIsResumedByItsNextInterruptNotByTvmmSpinning() {
  let (kernel, hypervisor, vm) = machine(.aarch64)
  guard case .success(let handle) = hypervisor.createCpu(machine: vm, index: 0) else {
    Issue.record("fixture")
    return
  }
  let cpu = TvmmNativeCpu(architecture: .aarch64, handle: handle, index: 0, port: hypervisor)
  let kernelCpu = kernel.world.cpus[0]
  let wait = ExitRecord(reason: .wait, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
  kernelCpu.script = [wait, wait]
  #expect(cpu.start(entry: 0x4000_0000, context: 0))

  // tvmm's vCPU loop parks on a wait exit and enters again. The kernel
  // holds that entry until the controller has an interrupt for the guest,
  // here one a device model injects while the vCPU thread sleeps.
  var parks = 0
  kernel.world.whileAsleep = {
    #expect(kernelCpu.entries == parks)
    kernel.world.whileAsleep = { Issue.record("slept with an interrupt pending") }
    // Injection is a system call of its own; the kernel is re-entered on
    // the thread standing in for the device model's.
    kernel.world.cpus[0].interruptPending = true
    _ = kernel.world.cpus[0].state.interruptArrived()
  }
  let end = tvmmRunCpu(
    cpu,
    service: { exit, _ in
      switch exit.reason {
      case .wait: return .park
      case .shutdown: return .shutdown
      default: return .fault(.unexpectedExit(exit.reason))
      }
    },
    wait: {
      parks += 1
      if parks == 2 {
        kernel.world.whileAsleep = {
          kernel.world.whileAsleep = nil
          kernel.world.cpus[0].interruptPending = true
          _ = kernel.world.cpus[0].state.interruptArrived()
        }
      }
      return true
    })
  #expect(end == .action(.shutdown))
  // Two waits, two sleeps, one interrupt taken per wake, three entries.
  #expect(parks == 2 && kernel.world.sleeps == 2)
  #expect(kernelCpu.entries == 3 && kernelCpu.interruptsTaken == 2)
}

@Test func callCostDoesNotGrowWithTheNumberOfHandlesOrVcpus() {
  // One register round trip and one run, on a machine with one vCPU and on
  // one with many handles and vCPUs: each is a fixed number of kernel calls
  // and its time does not follow the table size.
  func measure(cpus: Int, handles: Int) -> (calls: Int, nanoseconds: UInt64) {
    let (kernel, hypervisor, vm) = machine(.aarch64, handles: handles)
    var last: UInt64 = 0
    for index in 0..<cpus {
      guard case .success(let handle) = hypervisor.createCpu(machine: vm, index: UInt64(index))
      else { preconditionFailure() }
      last = handle
    }
    let cpu = TvmmNativeCpu(architecture: .aarch64, handle: last, index: cpus - 1, port: hypervisor)
    precondition(cpu.start(entry: 0x4000_0000, context: 0))
    let rounds = 2000
    let before = kernel.calls
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      for round in 0..<rounds {
        precondition(cpu.writeIntegerRegister(1, value: UInt64(round)))
        precondition(cpu.run() != nil)
        precondition(cpu.integerRegister(1) == UInt64(round))
      }
    }
    let nanoseconds =
      UInt64(elapsed.components.seconds) * 1_000_000_000
      + UInt64(elapsed.components.attoseconds / 1_000_000_000)
    return ((kernel.calls - before) / rounds, nanoseconds / UInt64(rounds))
  }
  let small = measure(cpus: 1, handles: 8)
  let large = measure(cpus: 1, handles: 4096)
  #expect(small.calls == large.calls && small.calls <= 3)
  // Generous against scheduler noise on a shared machine; a table scan
  // would be hundreds of times slower.
  #expect(large.nanoseconds < small.nanoseconds * 8 + 20_000)
}

/// tvmm's names for the x64 feature groups are the kernel's (HV-030,
/// VM-052): the same words are feature sets, name the same CPUID bits and
/// extended state, and the same processor has the same groups.
@Test func tvmmNamesTheX64FeatureGroupsAsTheKernelDoes() {
  func same(_ a: TvmmCpuidWords, _ b: X64CpuidResult) -> Bool {
    a.eax == b.eax && a.ebx == b.ebx && a.ecx == b.ecx && a.edx == b.edx
  }
  let leaves: [(UInt32, UInt32)] = [
    (0, 0), (1, 0), (6, 0), (7, 0), (7, 1), (7, 2), (0xd, 0), (0xd, 1), (0x8000_0001, 0),
    (0x8000_0008, 0),
  ]
  for word in UInt64(0)..<256 {
    let kernel = X64GuestFeatures(word: word), monitor = TvmmX64Features(word: word)
    #expect(kernel?.rawValue == monitor?.rawValue)
    guard let kernel, let monitor else { continue }
    #expect(kernel.withheldExtendedState == monitor.withheldExtendedState)
    for (leaf, subleaf) in leaves {
      #expect(
        same(
          monitor.withheld(leaf: leaf, subleaf: subleaf),
          kernel.withheld(leaf: leaf, subleaf: subleaf)))
    }
  }
  // Processors made of every combination of the bits either side reads.
  var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
  func next() -> UInt32 {
    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return UInt32(truncatingIfNeeded: seed >> 33) | UInt32(truncatingIfNeeded: seed >> 13)
  }
  for _ in 0..<2000 {
    let limit: UInt32 = next() & 1 == 0 ? 0x16 : 0xb
    let one = (next(), next()), seven = (next(), next(), next()), state = next()
    let kernel = X64GuestFeatures.host { leaf, subleaf in
      switch (leaf, subleaf) {
      case (0, _): return X64CpuidResult(limit, 0, 0, 0)
      case (1, _): return X64CpuidResult(0, 0, one.0, one.1)
      case (7, 0): return X64CpuidResult(0, seven.0, seven.1, seven.2)
      case (0xd, 0): return X64CpuidResult(state, 0, 0, 0)
      default: return .zero
      }
    }
    let monitor = TvmmX64Features.host { leaf, subleaf in
      switch (leaf, subleaf) {
      case (0, _): return TvmmCpuidWords(limit, 0, 0, 0)
      case (1, _): return TvmmCpuidWords(0, 0, one.0, one.1)
      case (7, 0): return TvmmCpuidWords(0, seven.0, seven.1, seven.2)
      case (0xd, 0): return TvmmCpuidWords(state, 0, 0, 0)
      default: return .zero
      }
    }
    #expect(kernel.rawValue == monitor.rawValue)
  }
}
