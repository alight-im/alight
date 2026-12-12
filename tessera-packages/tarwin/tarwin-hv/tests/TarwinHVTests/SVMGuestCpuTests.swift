import Testing

@testable import TarwinHV

// A processor that replays SVM exits against the composition's real VMCB
// page: each `enter` runs the next scripted step, which plays the guest
// (changes registers and guest-owned VMCB state) and reports how it
// stopped. An exhausted script stops with a physical interrupt, so `run`
// returns.
private final class Replay {
  let vmcb = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  var memory = [UInt8](repeating: 0, count: 0x20000)
  var tsc: UInt64 = 1_000_000
  var script: [(Replay, UnsafeMutablePointer<UInt64>) -> Void] = []
  /// The event-injection control of every entry.
  var entries: [UInt64] = []
  /// The AVIC/interrupt control word of every entry.
  var avicControls: [UInt64] = []
  /// The AVIC physical-table pointer/bound word of every entry.
  var avicPhysicalControls: [UInt64] = []
  /// Machine-memory writes in the order the composition made them.
  var machineWrites: [(physical: UInt64, value: UInt64)] = []
  /// TLB_CONTROL exactly as VMRUN consumed it.
  var tlbControls: [UInt8] = []
  /// The exact TSC_RATIO argument the entry path was told to install before
  /// every VMRUN. Zero records the no-facility case rather than a ratio.
  var tscRatios: [UInt64] = []
  var failEntry = false
  var failMachineWrites = false
  var hostApicID: UInt32? = 9

  init() {
    vmcb.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
  }
  deinit { vmcb.deallocate() }

  func read<T: FixedWidthInteger>(_ offset: Int, as type: T.Type = T.self) -> T {
    vmcb.load(fromByteOffset: offset, as: T.self)
  }
  func write<T: FixedWidthInteger>(_ offset: Int, _ value: T) {
    vmcb.storeBytes(of: value, toByteOffset: offset, as: T.self)
  }

  /// Stop the entry: the exit code and information, with next-RIP `step`
  /// bytes past the trapped instruction.
  func stop(_ code: UInt64, info1: UInt64 = 0, info2: UInt64 = 0, step: UInt64 = 2) {
    write(VMCB.exitCode, code)
    write(VMCB.exitInfo1, info1)
    write(VMCB.exitInfo2, info2)
    write(VMCB.nextRip, read(VMCB.rip) &+ step)
    write(VMCB.exitInterruptInfo, UInt64(0))
  }

  /// The decode-assist bytes of the trapped instruction.
  func fetched(_ bytes: [UInt8]) {
    write(VMCB.fetchedCount, UInt8(bytes.count))
    for (i, byte) in bytes.enumerated() {
      write(VMCB.fetchedBytes + i, byte)
    }
  }
}

private struct Processor: SVMProcessor {
  let replay: Replay
  mutating func enter(
    spills: UnsafeMutablePointer<UInt64>, state: inout SVMVolatileState, tscRatio: UInt64
  ) -> Bool {
    guard !replay.failEntry else { return false }
    replay.tscRatios.append(tscRatio)
    replay.entries.append(replay.read(VMCB.eventInjection))
    replay.avicControls.append(replay.read(VMCB.virtualInterrupt))
    replay.avicPhysicalControls.append(replay.read(VMCB.avicPhysicalTable))
    replay.tlbControls.append(replay.read(VMCB.tlbControl, as: UInt8.self))
    replay.write(VMCB.eventInjection, UInt64(0))
    replay.tsc += 100
    if replay.script.isEmpty {
      replay.stop(SVMExitCode.intr)
    } else {
      replay.script.removeFirst()(replay, spills)
    }
    return true
  }
  func cpuid(_ leaf: UInt32, _ subleaf: UInt32) -> X64CpuidResult {
    switch leaf {
    case 0: return X64CpuidResult(0x16, 0x6874_6541, 0x444d_4163, 0x6974_6568)
    case 1: return X64CpuidResult(0x306c3, 0, 1 << 0 | 1 << 26, 1 << 25 | 1 << 26)
    case 0xd: return subleaf == 0 ? X64CpuidResult(7, 0, 0, 0) : X64CpuidResult(256, 576, 0, 0)
    case 0x8000_0000: return X64CpuidResult(0x8000_0008, 0, 0, 0)
    default: return .zero
    }
  }
  func timestamp() -> UInt64 { replay.tsc }
  func hostApicID() -> UInt32? { replay.hostApicID }
  func readGuest(physical: UInt64, width: Int) -> UInt64? {
    guard physical + UInt64(width) <= UInt64(replay.memory.count) else { return nil }
    var value: UInt64 = 0
    for i in 0..<width { value |= UInt64(replay.memory[Int(physical) + i]) << UInt64(8 * i) }
    return value
  }
  func readMachine(physical: UInt64, width: Int) -> UInt64? {
    readGuest(physical: physical, width: width)
  }
  func writeMachine(physical: UInt64, width: Int, value: UInt64) -> Bool {
    guard !replay.failMachineWrites,
      physical + UInt64(width) <= UInt64(replay.memory.count)
    else { return false }
    replay.machineWrites.append((physical, value))
    for i in 0..<width {
      replay.memory[Int(physical) + i] = UInt8(truncatingIfNeeded: value >> UInt64(8 * i))
    }
    return true
  }
  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer? { nil }
  func isDevice(physical: UInt64, width: UInt64) -> Bool { physical >= 0xd000_0000 }
  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool { false }
}

private final class Guest {
  let replay = Replay()
  var processor: Processor
  var bus: X64ApicBus
  var cpus: [SVMGuestCpu] = []
  var effects: [SVMGuestEffect] = []
  let storage: UnsafeMutablePointer<UInt64>
  let maps: UnsafeMutableRawPointer
  let backingStorage: UnsafeMutablePointer<UInt64>
  let backingMap: X64AvicBackingMap

  init(
    cpuCount: Int = 1, hostTscHz: UInt64? = nil, tscScaling: Bool = true,
    dynamicASID: Bool = false, exceptions: UInt32 = 0, avicMaxIndex: UInt32? = nil,
    x2Avic: Bool = true
  ) throws {
    processor = Processor(replay: replay)
    bus = try #require(
      X64ApicBus(
        identifiers: (0..<cpuCount).map { UInt32($0) }, running: (0..<cpuCount).map { $0 == 0 }))
    storage = .allocate(capacity: 40 * cpuCount)
    storage.initialize(repeating: 0, count: 40 * cpuCount)
    // Each CPU's control page, then its I/O map (three pages) and MSR map
    // (two), all disjoint and aligned as admission requires.
    maps = .allocate(byteCount: 6 * 4096 * cpuCount, alignment: 4096)
    maps.initializeMemory(as: UInt8.self, repeating: 0, count: 6 * 4096 * cpuCount)
    backingStorage = .allocate(capacity: cpuCount)
    backingStorage.initialize(repeating: 0, count: cpuCount)
    for index in 0..<cpuCount {
      backingStorage[index] = UInt64(0x1000 * UInt64(6 * index + 1)) + 0x3000
    }
    backingMap = try #require(
      X64AvicBackingMap(
        storage: UnsafeBufferPointer(start: backingStorage, count: cpuCount)))
    var features: UInt32 = SVMControls.requiredFeatures | 1 << 5 | 1 << 10
    if x2Avic { features |= 1 << 18 }
    if tscScaling { features |= 1 << 4 }
    for index in 0..<cpuCount {
      let base = UInt64(0x1000 * UInt64(6 * index + 1))
      let controls = try #require(
        SVMControls(
          svm: true, vmCR: 0, asidCount: 16, features: features, physicalBits: 48,
          hostSavePA: base, vmcbPA: base + 0x1000, nestedRoot: base + 0x2000,
          ioMapPA: base + 0x10000, msrMapPA: base + 0x20000))
      let vmcb = index == 0
        ? replay.vmcb : .allocate(byteCount: 4096, alignment: 4096)
      if index != 0 { vmcb.initializeMemory(as: UInt8.self, repeating: 0, count: 4096) }
      let system = storage + 40 * index + 16
      X64SystemRegisters.reset(into: UnsafeMutableBufferPointer(start: system, count: 24))
      let configuration = SVMGuestConfiguration(
        index: index, cpuCount: cpuCount, physicalBits: 40,
        cr4Allowed: 1 << 5 | 1 << 7 | 1 << 9 | 1 << 18,
        asid: dynamicASID ? 0 : UInt32(index + 1),
        tscHz: 2_000_000_000, tscOffset: 0, clockOrigin: 0, wallClock: 0,
        // Backing pages are per-vCPU; the logical and physical ID tables are
        // machine-wide hardware structures shared by every vCPU.
        avicBacking: base + 0x3000, avicLogical: 0x6000, avicPhysical: 0xc000,
        avicMaxIndex: avicMaxIndex, hostTscHz: hostTscHz, dynamicASID: dynamicASID)
      var cpu = try #require(
        SVMGuestCpu(
          controls: controls, configuration: configuration, apicIdentifier: UInt32(index),
          vmcb: vmcb, registers: storage + 40 * index, system: system,
          ioMap: maps + 6 * 4096 * index + 4096, msrMap: maps + 6 * 4096 * index + 4 * 4096))
      let installed = cpu.install(exceptions: exceptions)
      #expect(installed)
      cpus.append(cpu)
    }
  }
  deinit {
    storage.deallocate()
    maps.deallocate()
    backingStorage.deallocate()
  }

  var vmcb: UnsafeMutableRawPointer { replay.vmcb }

  func registers(_ cpu: Int = 0) -> UnsafeMutablePointer<UInt64> { storage + 40 * cpu }

  func run(_ cpu: Int = 0, slice: UInt64 = 1_000_000) -> SVMRunOutcome {
    cpus[cpu].run(&processor, bus: &bus, slice: slice, avicBacking: backingMap) {
      self.effects.append($0)
    }
  }

  func run(_ cpu: Int = 0, slice: UInt64 = 1_000_000, asidPool: inout SVMAsidPool) -> SVMRunOutcome {
    cpus[cpu].run(
      &processor, bus: &bus, slice: slice, asidPool: &asidPool, avicBacking: backingMap
    ) {
      self.effects.append($0)
    }
  }
  func exit(_ cpu: Int = 0) throws -> ExitRecord {
    guard case .exit(let record) = run(cpu) else {
      Issue.record("the run did not end in an exit for the VMM")
      throw CancellationError()
    }
    return record
  }
  /// The guest executes WRMSR.
  func wrmsr(_ index: UInt64, _ value: UInt64) {
    replay.script.append { replay, r in
      r[1] = index
      replay.write(VMCB.rax, value & 0xffff_ffff)
      r[2] = value >> 32
      replay.stop(SVMExitCode.msr, info1: 1, step: 2)
    }
  }
  func halt() {
    replay.script.append { replay, _ in replay.stop(SVMExitCode.hlt, step: 1) }
  }
  /// The guest's ICR store completed and AVIC then reported why it could
  /// not finish the message. As a trap the entry's RIP already names the
  /// successor, so next-RIP does as well.
  func avicIncompleteIPI(_ icr: UInt64, failure: UInt64, index: UInt64 = 1, length: UInt64 = 3) {
    replay.script.append { replay, _ in
      replay.write(VMCB.rip, replay.read(VMCB.rip) &+ length)
      replay.stop(
        SVMExitCode.avicIncompleteIPI, info1: icr,
        info2: failure << 32 | index, step: 0)
    }
  }
  /// Hardware writes one aligned 32-bit value into a backing page.
  func machineStore32(_ physical: UInt64, _ value: UInt32) {
    for byte in 0..<4 {
      replay.memory[Int(physical) + byte] = UInt8(truncatingIfNeeded: value >> UInt32(8 * byte))
    }
  }
  /// One aligned 32-bit value in machine memory.
  func machineLoad32(_ physical: UInt64) -> UInt32 {
    var value: UInt32 = 0
    for byte in 0..<4 {
      value |= UInt32(replay.memory[Int(physical) + byte]) << UInt32(8 * byte)
    }
    return value
  }
  /// One aligned 64-bit value in machine memory.
  func machineLoad64(_ physical: UInt64) -> UInt64 {
    var value: UInt64 = 0
    for byte in 0..<8 {
      value |= UInt64(replay.memory[Int(physical) + byte]) << UInt64(8 * byte)
    }
    return value
  }
  /// AVIC reported an access to its backing page. Trap writes are already
  /// instruction-complete, so this script advances RIP as hardware does.
  /// `backingWrites` happen inside the entry, after the run path's
  /// pre-entry publication exactly as a hardware write does.
  func avicUnaccelerated(
    offset: UInt64, write: Bool, vector: UInt64 = 0, trap: Bool = true,
    instructionLength: UInt64 = 3, backingWrites: [(UInt64, UInt32)] = []
  ) {
    let backing = backingStorage[0]
    replay.script.append { replay, _ in
      for (backingOffset, value) in backingWrites {
        for byte in 0..<4 {
          replay.memory[Int(backing + backingOffset) + byte] =
            UInt8(truncatingIfNeeded: value >> UInt32(8 * byte))
        }
      }
      if trap { replay.write(VMCB.rip, replay.read(VMCB.rip) &+ instructionLength) }
      replay.stop(
        SVMExitCode.avicUnaccelerated,
        info1: (write ? UInt64(1) << 32 : 0) | offset,
        info2: vector, step: trap ? 0 : instructionLength)
    }
  }
}

@Test func svmCpuidIsAnsweredInKernelWithNoVirtualizationLeaves() throws {
  let guest = try Guest()
  for leaf: UInt64 in [0x4000_0000, 1] {
    guest.replay.script.append { replay, r in
      replay.write(VMCB.rax, leaf)
      r[1] = 0
      replay.stop(SVMExitCode.cpuid)
    }
    guest.replay.script.append { replay, _ in replay.stop(SVMExitCode.shutdown) }
    #expect(try guest.exit().reason == .shutdown)
    let r = guest.registers()
    if leaf == 1 {
      // The hypervisor mark and x2APIC are shown, SVM is hidden.
      #expect(r[2] >> 31 & 1 == 1)
      #expect(r[2] >> 21 & 1 == 1)
      #expect(r[2] >> 2 & 1 == 0)
    } else {
      let expected = try #require(X64HypervisorLeaves.cpuid(leaf: 0x4000_0000))
      #expect(guest.replay.read(VMCB.rax) == UInt64(expected.0) && r[1] == UInt64(expected.1))
    }
  }
}

@Test func svmPortOutputAndInputRoundTripThroughTheVMM() throws {
  let guest = try Guest()
  // OUT 0x3f8, AL with AL = 0x41: size bit 4 (one byte), address size 64.
  guest.replay.script.append { replay, _ in
    replay.write(VMCB.rax, 0x1241)
    replay.stop(SVMExitCode.ioio, info1: 0x3f8 << 16 | 1 << 7 | 1 << 4, step: 1)
  }
  let out = try guest.exit()
  #expect(out.reason == .portIo && out.write && out.address == 0x3f8 && out.data == 0x41)
  let pc = guest.cpus[0].pc
  // IN AL, 0x60: the VMM supplies the byte through set 2.
  guest.replay.script.append { replay, _ in
    replay.stop(SVMExitCode.ioio, info1: 0x60 << 16 | 1 << 7 | 1 << 4 | 1, step: 2)
  }
  let input = try guest.exit()
  #expect(guest.cpus[0].pc == pc + 1)
  #expect(input.reason == .portIo && !input.write)
  guard case .incomplete = guest.run() else {
    Issue.record("a pending load was not refused")
    return
  }
  let checked = guest.cpus[0].completion.supply(0xab)
  #expect(checked)
  guard case .preempted = guest.run() else {
    Issue.record("the host interrupt did not preempt the guest")
    return
  }
  #expect(guest.registers()[0] == 0x12ab)
  #expect(guest.cpus[0].pc == pc + 3)
}

@Test func svmHaltWaitsAndAMessageIsInjectedOnlyWhenTheWindowIsOpen() throws {
  let guest = try Guest()
  guest.wrmsr(0x1b, 0xfee0_0000 | 1 << 8 | 1 << 10 | 1 << 11)
  guest.wrmsr(0x80f, 0x1ff)
  guest.halt()
  #expect(try guest.exit().reason == .wait)
  #expect(!guest.cpus[0].interruptPending(now: guest.replay.tsc, bus: &guest.bus))
  // A device message for vector 0x51 arrives; interrupts are disabled.
  #expect(guest.bus.deliver(address: 0xfee0_0000, data: 0x51) { _ in })
  #expect(guest.cpus[0].interruptPending(now: guest.replay.tsc, bus: &guest.bus))
  guest.replay.script.append { replay, _ in replay.stop(SVMExitCode.intr) }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  // Not injected: the guest's RFLAGS.IF is clear.
  #expect(guest.replay.entries.last.map { $0 >> 31 & 1 } == 0)
  // The guest enables interrupts inside its entry; at the next exit's
  // evaluation the pending vector is injected once, as an external
  // interrupt.
  guest.replay.script.append { replay, _ in
    replay.write(VMCB.rflags, 0x202)
    replay.stop(SVMExitCode.intr)
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  #expect(guest.replay.entries.last == 1 << 31 | 0x51)
  // A halt with something already pending does not reach the VMM.
  #expect(guest.bus.deliver(address: 0xfee0_0000, data: 0x61) { _ in })
  guest.cpus[0].flags = 2
  guest.halt()
  guard case .preempted = guest.run() else {
    Issue.record("a halt with a pending interrupt went to the VMM")
    return
  }
}

@Test func svmApicPageIsAnsweredInKernelAndDeviceMemoryGoesToTheVMM() throws {
  let guest = try Guest()
  let system = guest.registers() + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[0].systemDirty = true
  guest.cpus[0].pc = 0x1000
  guest.wrmsr(0x1b, 0xfee0_0000 | 1 << 8 | 1 << 11)
  // MOV EAX, [RBX] then MOV [RBX], EAX against the APIC page and a device.
  func fault(_ writeAccess: Bool, _ address: UInt64, bytes: [UInt8]) {
    guest.replay.script.append { replay, r in
      r[0] = address
      replay.fetched(bytes)
      replay.stop(
        SVMExitCode.nestedPageFault, info1: writeAccess ? 2 : 0, info2: address, step: 2)
    }
  }
  // A load of the APIC identifier register is answered in the kernel.
  fault(false, 0xfee0_0020, bytes: [0x8b, 0x03])
  // A store of the task priority is answered in the kernel.
  fault(true, 0xfee0_0080, bytes: [0x89, 0x03])
  // A device load reaches the VMM.
  fault(false, 0xd000_0010, bytes: [0x8b, 0x03])
  guest.replay.script.append { replay, _ in replay.stop(SVMExitCode.intr) }
  // The APIC accesses are consumed in the kernel; the device access is
  // the exit the run returns.
  guard case .exit(let record) = guest.run() else {
    Issue.record("the APIC accesses were not consumed in the kernel")
    return
  }
  #expect(record.reason == .mmio && !record.write && record.address == 0xd000_0010)
  #expect(record.width == 4)
  #expect(guest.bus.apics[0].taskPriority == 0)
  let checked = guest.cpus[0].completion.supply(0x2345_6789)
  #expect(checked)
  _ = guest.run()
  #expect(guest.registers()[0] == 0x2345_6789)
}

@Test func svmDeviceCompareCompletesIntoFlagsWithoutARegisterTarget() throws {
  let guest = try Guest()
  let system = guest.registers() + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[0].systemDirty = true
  guest.cpus[0].pc = 0x1000
  guest.cpus[0].flags = 2
  guest.replay.script.append { replay, r in
    // cmp [rbx], eax. In the SVM spill image r[0] is RBX; RAX lives in
    // the VMCB and is imported before the exit is decoded.
    r[0] = 0xd000_0010
    replay.write(VMCB.rax, UInt64(1))
    replay.fetched([0x39, 0x03])
    replay.stop(SVMExitCode.nestedPageFault, info1: 0, info2: 0xd000_0010, step: 2)
  }

  let record = try guest.exit()
  #expect(record.reason == .mmio && !record.write)
  #expect(record.address == 0xd000_0010 && record.width == 4)
  #expect(record.registerIndex == x64MMIONoTargetRegister)
  #expect(guest.cpus[0].pc == 0x1000 && guest.cpus[0].flags == 2)

  let supplied = guest.cpus[0].completion.supply(0)
  #expect(supplied)
  _ = guest.run()
  // 0 - 1 in thirty-two bits sets CF, PF, AF and SF. No GPR changes.
  #expect(guest.cpus[0].flags == 2 | 1 | 4 | 0x10 | 0x80)
  #expect(guest.registers()[0] == 1 && guest.cpus[0].pc == 0x1002)
}

@Test func svmDeviceMemorySourceAdcUsesFaultTimeCarryAndCompletesExactly() throws {
  let guest = try Guest()
  let system = guest.registers() + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[0].systemDirty = true
  guest.cpus[0].pc = 0x1000
  guest.cpus[0].flags = 2
  guest.replay.script.append { replay, r in
    // adc eax, [rbx]. In the SVM spill image r[0] is RBX; RAX is imported
    // from the VMCB before decode.
    r[0] = 0xd000_0010
    replay.write(VMCB.rax, UInt64(0xffff_ffff_ffff_ffff))
    // Hardware execution after entry has put CF into the VMCB flags image;
    // the vCPU mirror still holds the older stopped image without it.
    replay.write(VMCB.rflags, UInt64(3))
    replay.fetched([0x13, 0x03])
    replay.stop(SVMExitCode.nestedPageFault, info1: 0, info2: 0xd000_0010, step: 2)
  }

  let record = try guest.exit()
  #expect(record.reason == .mmio && !record.write && record.registerIndex == 0)
  #expect(guest.registers()[0] == 0xffff_ffff_ffff_ffff)
  #expect(guest.cpus[0].pc == 0x1000 && guest.cpus[0].flags == 3)

  let supplied = guest.cpus[0].completion.supply(0)
  #expect(supplied)
  _ = guest.run()
  #expect(guest.registers()[0] == 0)
  #expect(guest.cpus[0].flags == 0x57 && guest.cpus[0].pc == 0x1002)
}

@Test func svmDeviceMemorySourceDivisionRetiresTheExactPair() throws {
  let guest = try Guest()
  let system = guest.registers() + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[0].systemDirty = true
  guest.cpus[0].pc = 0x1000
  guest.cpus[0].flags = 2
  guest.replay.script.append { replay, r in
    // div dword [rbx]. r[0] is RBX and r[2] is RDX in the VMRUN spill
    // script; RAX is imported from the VMCB.
    r[0] = 0xd000_0010
    r[2] = 3
    replay.write(VMCB.rax, 0)
    replay.fetched([0xf7, 0x33])
    replay.stop(SVMExitCode.nestedPageFault, info1: 0, info2: 0xd000_0010, step: 2)
  }

  let record = try guest.exit()
  #expect(record.reason == .mmio && !record.write && record.width == 4)
  #expect(record.registerIndex == 0 && guest.cpus[0].pc == 0x1000)
  let supplied = guest.cpus[0].completion.supply(7)
  #expect(supplied)
  _ = guest.run()
  #expect(guest.registers()[0] == 0x6db6_db6d)
  #expect(guest.registers()[3] == 5)
  #expect(guest.cpus[0].pc == 0x1002)
}

@Test func svmDeviceMemorySourceDivisionFaultRaisesDEWithoutRetiring() throws {
  let guest = try Guest()
  let system = guest.registers() + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[0].systemDirty = true
  guest.cpus[0].pc = 0x1000
  guest.cpus[0].flags = 2
  guest.replay.script.append { replay, r in
    r[0] = 0xd000_0010
    r[2] = 0
    replay.write(VMCB.rax, 7)
    replay.fetched([0xf7, 0x33])
    replay.stop(SVMExitCode.nestedPageFault, info1: 0, info2: 0xd000_0010, step: 2)
  }

  let record = try guest.exit()
  #expect(record.reason == .mmio && !record.write && record.width == 4)
  let suppliedFault = guest.cpus[0].completion.supply(0)
  #expect(suppliedFault)
  _ = guest.run()
  #expect(guest.replay.entries.last == 1 << 31 | 3 << 8)
  #expect(guest.cpus[0].pc == 0x1000)
  #expect(guest.registers()[0] == 7 && guest.registers()[3] == 0)
}

@Test func svmDeviceMemorySourceDivisionInterceptedDEExitsWithoutRetiring() throws {
  let guest = try Guest(exceptions: 1)
  let system = guest.registers() + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[0].systemDirty = true
  guest.cpus[0].pc = 0x1000
  guest.cpus[0].flags = 2
  guest.replay.script.append { replay, r in
    r[0] = 0xd000_0010
    r[2] = 0
    replay.write(VMCB.rax, 7)
    replay.fetched([0xf7, 0x33])
    replay.stop(SVMExitCode.nestedPageFault, info1: 0, info2: 0xd000_0010, step: 2)
  }

  let record = try guest.exit()
  #expect(record.reason == .mmio && !record.write && record.width == 4)
  let supplied = guest.cpus[0].completion.supply(0)
  #expect(supplied)
  let outcome = guest.run()
  guard case .exit(let exception) = outcome else {
    Issue.record("an intercepted #DE did not become a new exit")
    return
  }
  #expect(exception.reason == .exception && exception.address == 0 && exception.data == 0)
  #expect(guest.cpus[0].pc == 0x1000)
  #expect(guest.registers()[0] == 7 && guest.registers()[3] == 0)
}

@Test func svmDeviceMemoryDestinationAddExitsReadThenWriteBeforeRetiring() throws {
  let guest = try Guest()
  let system = guest.registers() + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[0].systemDirty = true
  guest.cpus[0].pc = 0x1000
  guest.cpus[0].flags = 2
  guest.replay.script.append { replay, r in
    // add [rbx], eax. In the SVM spill image r[0] is RBX; RAX is imported
    // from the VMCB before decode.
    r[0] = 0xd000_0010
    replay.write(VMCB.rax, UInt64(5))
    replay.fetched([0x01, 0x03])
    replay.stop(SVMExitCode.nestedPageFault, info1: 2, info2: 0xd000_0010, step: 2)
  }

  let read = try guest.exit()
  #expect(read.reason == .mmio && !read.write)
  #expect(read.address == 0xd000_0010 && read.width == 4)
  #expect(read.registerIndex == x64MMIONoTargetRegister)
  #expect(guest.cpus[0].pc == 0x1000 && guest.cpus[0].flags == 2)

  let supplied = guest.cpus[0].completion.supply(7)
  #expect(supplied)
  let write = try guest.exit()
  #expect(write.reason == .mmio && write.write)
  #expect(write.address == read.address && write.width == 4 && write.data == 12)
  #expect(write.registerIndex == x64MMIONoTargetRegister)
  #expect(guest.cpus[0].pc == 0x1000 && guest.cpus[0].flags == 2)

  _ = guest.run()
  #expect(guest.cpus[0].flags == 2 | 4)
  #expect(guest.cpus[0].pc == 0x1002 && guest.registers()[0] == 5)
}

@Test func svmDeviceCompareExchangeEqualWritesBeforeRetiring() throws {
  let guest = try Guest()
  let system = guest.registers() + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[0].systemDirty = true
  guest.cpus[0].pc = 0x1000
  guest.cpus[0].flags = 2
  guest.replay.script.append { replay, r in
    // cmpxchg [rbx], ecx. r[1] is RCX in the VMRUN spill image; RAX is the
    // accumulator carried by the VMCB.
    r[0] = 0xd000_0010
    r[1] = 5
    replay.write(VMCB.rax, UInt64(7))
    replay.fetched([0x0f, 0xb1, 0x0b])
    replay.stop(SVMExitCode.nestedPageFault, info1: 2, info2: 0xd000_0010, step: 3)
  }

  let read = try guest.exit()
  #expect(read.reason == .mmio && !read.write && read.width == 4)
  let supplied = guest.cpus[0].completion.supply(7)
  #expect(supplied)
  let write = try guest.exit()
  #expect(write.write && write.data == 5 && write.width == 4)
  #expect(guest.cpus[0].pc == 0x1000 && guest.cpus[0].flags == 2)

  _ = guest.run()
  #expect(guest.cpus[0].flags == 2 | 4 | 0x40)
  #expect(guest.registers()[0] == 7 && guest.registers()[2] == 5)
  #expect(guest.cpus[0].pc == 0x1003)
}

@Test func svmDeviceCompareExchangeFailureWritesBackBeforeRetiring() throws {
  let guest = try Guest()
  let system = guest.registers() + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[0].systemDirty = true
  guest.cpus[0].pc = 0x1000
  guest.cpus[0].flags = 2
  guest.replay.script.append { replay, r in
    // A failed comparison still performs the architectural destination
    // write, with the original memory bytes as its data.
    r[0] = 0xd000_0010
    r[1] = 5
    replay.write(VMCB.rax, UInt64(7))
    replay.fetched([0x0f, 0xb1, 0x0b])
    replay.stop(SVMExitCode.nestedPageFault, info1: 2, info2: 0xd000_0010, step: 3)
  }

  let read = try guest.exit()
  #expect(read.reason == .mmio && !read.write && read.width == 4)
  let supplied = guest.cpus[0].completion.supply(9)
  #expect(supplied)
  let write = try guest.exit()
  #expect(write.write && write.data == 9 && write.width == 4)
  #expect(guest.cpus[0].pc == 0x1000 && guest.cpus[0].flags == 2)
  _ = guest.run()
  #expect(guest.cpus[0].flags == 2 | 1 | 0x10 | 0x80)
  #expect(guest.registers()[0] == 9 && guest.registers()[2] == 5)
  #expect(guest.cpus[0].pc == 0x1003)
}

@Test func svmControlRegistersFollowTheMachinePolicy() throws {
  let guest = try Guest()
  // MOV CR4, RAX with CR4.PAE set, which the machine offers.
  guest.replay.script.append { replay, r in
    r[0] = 1 << 5
    replay.fetched([0x0f, 0x22, 0xe3])
    replay.stop(0x14, step: 3)
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  #expect(guest.replay.read(VMCB.cr4) == 1 << 5)
  // A bit the machine does not offer is refused with #GP.
  guest.replay.script.append { replay, r in
    r[0] = 1 << 15
    replay.fetched([0x0f, 0x22, 0xe3])
    replay.stop(0x14, step: 3)
  }
  _ = guest.run()
  #expect(guest.replay.entries.last == 1 << 31 | 3 << 8 | 13)
  #expect(guest.replay.read(VMCB.cr4) == 1 << 5)
  // MOV RAX, CR8 reads the task priority's upper bits.
  guest.replay.script.append { replay, _ in
    replay.fetched([0x44, 0x0f, 0x20, 0xc0])
    replay.stop(0x08, step: 4)
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  #expect(guest.registers()[0] == 0)
}

@Test func svmMsrKernelEmulationAndRefusals() throws {
  let guest = try Guest()
  // RDMSR of the TSC.
  guest.replay.script.append { replay, r in
    r[1] = 0x10
    replay.stop(SVMExitCode.msr, info1: 0, step: 2)
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  #expect(guest.registers()[0] == guest.replay.tsc - 100)
  #expect(guest.registers()[3] == 0)
  // WRMSR EFER clearing LME while paging is enabled is refused with #GP.
  guest.replay.write(VMCB.cr0, 1 << 31 | 1)
  guest.replay.write(VMCB.efer, 1 << 10 | 1 << 8 | 1 | 1 << 11)
  guest.wrmsr(0xc000_0080, 1 << 11)
  _ = guest.run()
  let expectedNestedMsrExit = UInt64(1 << 31 | 3 << 8 | 1 << 11 | 13)
  #expect(guest.replay.entries.last == expectedNestedMsrExit)
  // An MSR the kernel does not emulate reaches the VMM.
  guest.wrmsr(0xc001_0115, 0xdead)
  let record = try guest.exit()
  #expect(record.reason == .systemRegister && record.write && record.address == 0xc001_0115)
  #expect(record.data == 0xdead)
}

@Test func svmTscScalingProgramsRatioForReadsWritesAndDeadlines() throws {
  // host:guest 2:1 is the exact 8.32 fixed-point ratio 0.5. Even an
  // unscaled vCPU programs identity on ratio-capable hardware so no ratio
  // left behind by a prior vCPU on the physical CPU can leak into it.
  let identity = try Guest()
  _ = identity.run()
  #expect(identity.replay.tscRatios.first == UInt64(1) << 32)

  // Hardware without TSC_RATIO has no MSR write to make. Zero is the
  // protocol's exact evidence of that, not an identity ratio.
  let incapable = try Guest(tscScaling: false)
  _ = incapable.run()
  #expect(incapable.replay.tscRatios.first == 0)

  let guest = try Guest(hostTscHz: 4_000_000_000)
  guest.replay.script.append { replay, r in
    r[1] = 0x10
    replay.stop(SVMExitCode.msr, info1: 0, step: 2)
  }
  guest.replay.script.append { replay, _ in replay.stop(SVMExitCode.shutdown) }
  #expect(try guest.exit().reason == .shutdown)
  #expect(guest.replay.tscRatios.first == UInt64(1) << 31)
  #expect(guest.registers()[0] == 500_050)
  #expect(guest.registers()[3] == 0)

  // WRMSR TSC chooses the VMCB additive offset against scaled host time,
  // so the next read continues from the exact guest value the write made.
  guest.wrmsr(0x10, 2_000_000)
  guest.replay.script.append { replay, r in
    r[1] = 0x10
    replay.stop(SVMExitCode.msr, info1: 0, step: 2)
  }
  guest.replay.script.append { replay, _ in replay.stop(SVMExitCode.shutdown) }
  #expect(try guest.exit().reason == .shutdown)
  #expect(guest.replay.read(VMCB.tscOffset, as: UInt64.self) == 1_499_850)
  #expect(guest.registers()[0] == 2_000_050)

  // A TSC deadline in guest time is inverted through the same ratio into
  // host time: twice the host frequency means twice the host ticks for the
  // same guest distance.
  let programmed = guest.bus.access(cpu: 0) { apic in
    apic.writeBase(X64LocalApicRegisters.defaultBase | 1 << 8 | 1 << 10 | 1 << 11)
      && apic.writeMsr(0x80f, value: 0x1ff) == .done
      && apic.writeMsr(0x832, value: 0xec | 2 << 17) == .done
  }
  #expect(programmed)
  guest.bus.access(cpu: 0) { $0.writeTscDeadline(2_100_000) }
  #expect(guest.cpus[0].timerDeadline(bus: guest.bus, atHost: 1_000_000) == 1_200_300)
}

@Test func svmRejectsAScaledTscTheProcessorCannotScale() throws {
  let base: UInt64 = 0x1000
  let features = (SVMControls.requiredFeatures | 1 << 5 | 1 << 10) & ~UInt32(1 << 4)
  let controls = try #require(
    SVMControls(
      svm: true, vmCR: 0, asidCount: 16, features: features, physicalBits: 48,
      hostSavePA: base, vmcbPA: base + 0x1000, nestedRoot: base + 0x2000,
      ioMapPA: base + 0x10000, msrMapPA: base + 0x20000))
  let storage = UnsafeMutablePointer<UInt64>.allocate(capacity: 40)
  let maps = UnsafeMutableRawPointer.allocate(byteCount: 6 * 4096, alignment: 4096)
  defer {
    storage.deallocate()
    maps.deallocate()
  }
  storage.initialize(repeating: 0, count: 40)
  X64SystemRegisters.reset(into: UnsafeMutableBufferPointer(start: storage + 16, count: 24))
  let configuration = SVMGuestConfiguration(
    index: 0, cpuCount: 1, physicalBits: 40, cr4Allowed: 0, asid: 1,
    tscHz: 2_000_000_000, tscOffset: 0, clockOrigin: 0, wallClock: 0,
    avicBacking: base + 0x3000, avicLogical: base + 0x4000, avicPhysical: base + 0x5000,
    hostTscHz: 4_000_000_000)
  #expect(
    SVMGuestCpu(
      controls: controls, configuration: configuration, apicIdentifier: 0,
      vmcb: maps, registers: storage, system: storage + 16,
      ioMap: maps + 4096, msrMap: maps + 4 * 4096) == nil)
}

@Test func svmExtendedStateCapturesAndRestoresScaledGuestTsc() throws {
  let guest = try Guest(hostTscHz: 4_000_000_000)
  var words = [UInt64](repeating: 0, count: X64ExtendedRegisters.wordCount)
  let captured = words.withUnsafeMutableBufferPointer {
    guest.cpus[0].captureExtended(bus: guest.bus, into: $0, atHost: 2_000_000)
  }
  #expect(captured)
  #expect(words[X64ExtendedRegisters.tsc] == 1_000_000)

  words[X64ExtendedRegisters.tsc] = 3_000_000
  words.withUnsafeBufferPointer {
    guest.cpus[0].loadExtended(bus: &guest.bus, from: $0, host: 2_000_000)
  }
  #expect(guest.replay.read(VMCB.tscOffset, as: UInt64.self) == 2_000_000)
}

@Test func svmHypercallExitsAndParavirtualKicks() throws {
  let guest = try Guest(cpuCount: 2)
  // A VMMCALL the paravirtual range does not claim reaches the VMM.
  guest.replay.script.append { replay, _ in
    replay.write(VMCB.rax, 0xdead_beef)
    replay.stop(SVMExitCode.vmmcall, step: 3)
  }
  let record = try guest.exit()
  #expect(record.reason == .hypercall && record.hypercall?.kind == .vmmcall)
}

@Test func svmInstallPublishesTheConfiguredAvicMaximumIndex() throws {
  let dense = try Guest(cpuCount: 4)
  #expect(
    dense.vmcb.load(fromByteOffset: VMCB.avicPhysicalTable, as: UInt64.self)
      == dense.cpus[0].configuration.avicPhysical | 3)
  let sparse = try Guest(cpuCount: 4, avicMaxIndex: 0x1ff)
  #expect(
    sparse.vmcb.load(fromByteOffset: VMCB.avicPhysicalTable, as: UInt64.self)
      == sparse.cpus[0].configuration.avicPhysical | 0x1ff)
}

@Test func svmRunPublishesAndDeschedulesTheAvicPhysicalEntry() throws {
  let guest = try Guest()
  let table = guest.cpus[0].configuration.avicPhysical
  guest.replay.script.append { replay, _ in
    for byte in 0..<8 {
      replay.memory[0x1f000 + byte] = replay.memory[Int(table) + byte]
    }
    replay.stop(SVMExitCode.intr)
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected preemption")
    return
  }
  let running = guest.machineLoad64(0x1f000)
  #expect(running >> 63 == 1)
  #expect(running >> 62 & 1 == 1)
  #expect(running & 0xfff == 9)
  #expect(running & 0x000f_ffff_ffff_f000 == guest.cpus[0].configuration.avicBacking)
  #expect(guest.machineLoad64(table) == running & ~(UInt64(1) << 62))
}

@Test func svmRunPublishesLogicalMembershipAndRetiresTheOldIndex() throws {
  let guest = try Guest()
  let table = guest.cpus[0].configuration.avicLogical
  #expect(
    guest.bus.access(cpu: 0) {
      $0.writePage(offset: 0xd0, value: 0x08 << 24)
    } == .done)
  guard case .preempted = guest.run() else {
    Issue.record("expected preemption")
    return
  }
  #expect(guest.machineLoad32(table + 3 * 4) == UInt32(1) << 31)
  #expect(
    guest.bus.access(cpu: 0) {
      $0.writePage(offset: 0xd0, value: 0x10 << 24)
    } == .done)
  guard case .preempted = guest.run() else {
    Issue.record("expected preemption")
    return
  }
  #expect(guest.machineLoad32(table + 3 * 4) == 0)
  #expect(guest.machineLoad32(table + 4 * 4) == UInt32(1) << 31)

  // A reserved destination-format encoding is not cluster mode. It names no
  // logical membership, so the occupied table entry is retired rather than
  // left routed through the old bit.
  #expect(
    guest.bus.access(cpu: 0) {
      $0.writePage(offset: 0xe0, value: 1 << 28)
    } == .done)
  guard case .preempted = guest.run() else {
    Issue.record("expected preemption")
    return
  }
  #expect(guest.machineLoad32(table + 4 * 4) == 0)
}

@Test func svmRunUsesX2AvicModeAndClampsThePhysicalIndexBound() throws {
  let guest = try Guest(avicMaxIndex: 0x1ff)
  let base: UInt64 = X64LocalApicRegisters.defaultBase | 1 << 8 | 1 << 10 | 1 << 11
  guest.wrmsr(UInt64(X64LocalApicRegisters.baseMsr), base)
  guard case .preempted = guest.run() else {
    Issue.record("expected preemption")
    return
  }
  #expect(guest.replay.tlbControls == [0, 1])
  #expect(guest.replay.avicControls.count >= 2)
  let first = try #require(guest.replay.avicControls.first)
  let last = try #require(guest.replay.avicControls.last)
  #expect(first >> 31 & 1 == 1)
  #expect(first >> 30 & 1 == 0)
  #expect(last >> 31 & 1 == 1)
  #expect(last >> 30 & 1 == 1)
  #expect(
    guest.replay.avicPhysicalControls.first == guest.cpus[0].configuration.avicPhysical | 0xfe)
  #expect(
    guest.replay.avicPhysicalControls.last == guest.cpus[0].configuration.avicPhysical | 0x1ff)
}

@Test func svmRunDeactivatesPlainAvicInX2Mode() throws {
  let guest = try Guest(x2Avic: false)
  let logical = guest.cpus[0].configuration.avicLogical
  #expect(
    guest.bus.access(cpu: 0) {
      $0.writePage(offset: 0xd0, value: 0x08 << 24)
    } == .done)
  let base: UInt64 = X64LocalApicRegisters.defaultBase | 1 << 8 | 1 << 10 | 1 << 11
  guest.wrmsr(UInt64(X64LocalApicRegisters.baseMsr), base)
  guest.wrmsr(0x80f, 0x1ff)
  let backing = guest.cpus[0].configuration.avicBacking
  // With plain AVIC the target VMCB is inactive in x2 mode, but its valid
  // physical-table entry still lets accelerated senders commit IRR bits to
  // the backing page. The exit boundary must import that hardware evidence
  // into the software x2APIC rather than leaving it invisible.
  guest.replay.script.append { replay, _ in
    for byte in 0..<4 {
      replay.memory[Int(backing + 0x210) + byte] = UInt8(byte == 0 ? 1 : 0)
    }
    replay.stop(SVMExitCode.intr)
  }
  guard case .preempted = guest.run() else {
    Issue.record("the x2APIC entries did not complete")
    return
  }
  let first = try #require(guest.replay.avicControls.first)
  let last = try #require(guest.replay.avicControls.last)
  #expect(first >> 31 & 1 == 1)
  #expect(last >> 31 & 1 == 0)
  #expect(last >> 30 & 1 == 0)
  #expect(
    guest.replay.avicPhysicalControls.last == guest.cpus[0].configuration.avicPhysical)
  // Logical membership is xAPIC state. Plain AVIC is inactive in x2 mode,
  // but the machine-wide table must still retire the old xAPIC membership.
  #expect(guest.machineLoad32(logical + 3 * 4) == 0)
  // Vector 0x20 was committed while the target VMCB was inactive. It is
  // nonetheless deliverable software x2APIC state after the exit boundary.
  #expect(guest.bus.apics[0].deliverable == 0x20)
}

@Test func svmRunDeactivatesAvicWhileTheApicIsHardwareDisabled() throws {
  let guest = try Guest()
  guest.wrmsr(
    UInt64(X64LocalApicRegisters.baseMsr), X64LocalApicRegisters.defaultBase | 1 << 8)
  guard case .preempted = guest.run() else {
    Issue.record("the APIC-disable entries did not complete")
    return
  }
  let first = try #require(guest.replay.avicControls.first)
  let last = try #require(guest.replay.avicControls.last)
  #expect(first >> 31 & 1 == 1)
  #expect(last >> 31 & 1 == 0)
  #expect(guest.replay.tlbControls == [0, 1])
  #expect(
    guest.replay.avicPhysicalControls.last == guest.cpus[0].configuration.avicPhysical)
}

@Test func svmRunFailsClosedWithoutHostApicIdentity() throws {
  let guest = try Guest()
  guest.replay.hostApicID = nil
  guard case .failed = guest.run() else {
    Issue.record("missing host APIC identity did not fail closed")
    return
  }
  #expect(guest.replay.tscRatios.isEmpty)
}

@Test func svmAvicBackingPublicationWritesTheSoftwareApicImage() throws {
  let guest = try Guest()
  guest.bus.access(cpu: 0) { apic in
    _ = apic.writePage(offset: 0x80, value: 0x40)
    _ = apic.writePage(offset: 0xf0, value: 0x1ff)
    let accepted = apic.accept(vector: 0x51, levelTriggered: false)
    #expect(accepted)
  }
  guard case .preempted = guest.run() else {
    Issue.record("the first AVIC entry did not complete")
    return
  }
  let backing = guest.cpus[0].configuration.avicBacking
  #expect(guest.machineLoad32(backing + 0x80) == 0x40)
  #expect(guest.machineLoad32(backing + 0xf0) == 0x1ff)
  #expect(guest.machineLoad32(backing + 0x30) == (0x14 | 6 << 16))
  #expect(guest.machineLoad32(backing + 0x320) == 1 << 16)
  // Vector 0x51 is bit 17 of IRR word two at 0x220.
  #expect(guest.machineLoad32(backing + 0x220) == 1 << 17)
}

@Test func svmAvicBackingImportsAnAcceleratedValueOnlyWrite() throws {
  let guest = try Guest()
  let backing = guest.cpus[0].configuration.avicBacking
  // Hardware completes a TPR write without an exit. The boundary imports the
  // completed value before any later software APIC decision uses it.
  guest.replay.script.append { replay, _ in
    let value: UInt32 = 0x60
    for byte in 0..<4 {
      replay.memory[Int(backing + 0x80) + byte] =
        UInt8(truncatingIfNeeded: value >> UInt32(8 * byte))
    }
    replay.stop(SVMExitCode.intr)
  }
  guard case .preempted = guest.run() else {
    Issue.record("the accelerated-write entry did not complete")
    return
  }
  #expect(guest.bus.apics[0].taskPriority == 0x60)
}

@Test func svmAvicBackingImportsPostedIrrBeforeSoftwarePublication() throws {
  let guest = try Guest()
  guest.bus.access(cpu: 0) { _ = $0.writePage(offset: 0xf0, value: 0x1ff) }
  let backing = guest.cpus[0].configuration.avicBacking
  // During this entry another processor's posted-interrupt doorbell leaves
  // fixed vector 0x20 in bit zero of IRR word one. Publication before the
  // next entry must not erase it before software delivery state accepts it.
  guest.replay.script.append { replay, _ in
    for byte in 0..<4 {
      replay.memory[Int(backing + 0x210) + byte] =
        UInt8(truncatingIfNeeded: UInt32(1) >> UInt32(8 * byte))
    }
    replay.stop(SVMExitCode.intr)
  }
  guard case .preempted = guest.run() else {
    Issue.record("the posted-interrupt entry did not complete")
    return
  }
  #expect(guest.bus.apics[0].deliverable == 0x20)
}

@Test func svmAvicBackingImportsCommandWithoutItsBusyBit() throws {
  let guest = try Guest()
  let backing = guest.cpus[0].configuration.avicBacking
  // Hardware progress evidence may leave read-only delivery status set in
  // the backing command. The imported register state carries the command's
  // writable value, not the transient progress bit.
  guest.replay.script.append { replay, _ in
    let value: UInt32 = 1 << 12 | 0x51
    for byte in 0..<4 {
      replay.memory[Int(backing + 0x300) + byte] =
        UInt8(truncatingIfNeeded: value >> UInt32(8 * byte))
    }
    replay.stop(SVMExitCode.intr)
  }
  guard case .preempted = guest.run() else {
    Issue.record("the busy-command entry did not complete")
    return
  }
  #expect(guest.bus.access(cpu: 0) { $0.readPage(offset: 0x300) } == 0x51)
}

@Test func svmAvicBackingPublicationRoundTripsX2ApicState() throws {
  let guest = try Guest()
  guest.wrmsr(
    0x1b, X64LocalApicRegisters.defaultBase | 1 << 8 | 1 << 10 | 1 << 11)
  guest.wrmsr(0x80f, 0x1ff)
  guest.wrmsr(0x808, 0x60)
  guard case .preempted = guest.run() else {
    Issue.record("the x2APIC AVIC entries did not complete")
    return
  }
  let backing = guest.cpus[0].configuration.avicBacking
  #expect(guest.machineLoad32(backing + 0x80) == 0x60)
  #expect(guest.machineLoad32(backing + 0xd0) == 1)
  #expect(guest.machineLoad32(backing + 0xe0) == 0xffff_ffff)
  #expect(guest.bus.apics[0].taskPriority == 0x60)
}

@Test func svmInitDoesNotResurrectBackedInterruptEvidence() throws {
  let guest = try Guest()
  guest.bus.access(cpu: 0) { _ = $0.writePage(offset: 0xf0, value: 0x1ff) }
  let backing = guest.cpus[0].configuration.avicBacking
  guest.replay.script.append { replay, _ in
    for byte in 0..<4 {
      replay.memory[Int(backing + 0x210) + byte] = UInt8(byte == 0 ? 1 : 0)
    }
    replay.stop(SVMExitCode.intr)
  }
  guard case .preempted = guest.run() else {
    Issue.record("the first AVIC publication did not complete")
    return
  }
  #expect(guest.bus.apics[0].deliverable == 0x20)
  _ = guest.bus.access(cpu: 0) { $0.acknowledge() }
  guest.cpus[0].initialize()
  // The backing page is machine memory and is not zeroed by INIT. Its stale
  // pre-reset bits are not evidence for the reset APIC; the next publication
  // replaces them wholesale rather than importing vector 0x21 back to life.
  guest.machineStore32(backing + 0x210, 2)
  guard case .preempted = guest.run() else {
    Issue.record("the post-INIT AVIC publication did not complete")
    return
  }
  #expect(guest.bus.apics[0].deliverable == nil)
  #expect(guest.machineLoad32(backing + 0x210) == 0)
}

@Test func svmAvicUnpublishedBackingIsNotHardwareEvidence() throws {
  let guest = try Guest()
  guest.bus.access(cpu: 0) { _ = $0.writePage(offset: 0xf0, value: 0x1ff) }
  let backing = guest.cpus[0].configuration.avicBacking
  // Before software has ever established this page its bytes are stale memory,
  // not posted-interrupt evidence. First publication replaces them.
  guest.machineStore32(backing + 0x200, 1 << 16)
  guard case .preempted = guest.run() else {
    Issue.record("the first AVIC publication did not complete")
    return
  }
  #expect(guest.bus.apics[0].deliverable == nil)
  #expect(guest.machineLoad32(backing + 0x200) == 0)
}

@Test func svmAvicInvalidBackedRegisterFailsClosed() throws {
  let guest = try Guest()
  let backing = guest.cpus[0].configuration.avicBacking
  // Task priority is architecturally eight bits. A backing byte outside that
  // shape is machine-memory corruption, not a guest register import.
  guest.replay.script.append { replay, _ in
    replay.memory[Int(backing + 0x80)] = 0
    replay.memory[Int(backing + 0x81)] = 1
    replay.stop(SVMExitCode.intr)
  }
  guard case .failed = guest.run() else {
    Issue.record("an invalid AVIC register image did not fail the vCPU")
    return
  }
}

@Test func svmAvicMissingBackingMapRefusesEntry() throws {
  let guest = try Guest()
  let outcome = guest.cpus[0].run(
    &guest.processor, bus: &guest.bus, slice: 1_000_000, avicBacking: nil
  ) { _ in }
  guard case .failed = outcome else {
    Issue.record("AVIC entered without its machine-wide backing ownership proof")
    return
  }
  #expect(guest.replay.entries.isEmpty)
}

@Test func svmAvicPublicationFailureRefusesEntry() throws {
  let guest = try Guest()
  guest.replay.failMachineWrites = true
  guard case .failed = guest.run() else {
    Issue.record("an unpublished AVIC backing page did not fail the vCPU")
    return
  }
  #expect(guest.replay.entries.isEmpty)
}

@Test func svmAvicIncompleteFixedIpiReachesATarget() throws {
  let guest = try Guest(cpuCount: 2)
  // CPU1 is an xAPIC target with the spurious vector enabled.
  guest.bus.access(cpu: 1) { _ = $0.writePage(offset: 0xf0, value: 0x1ff) }
  // xAPIC ICR: destination 1 in the high half, fixed vector 0x51 low.
  guest.avicIncompleteIPI(UInt64(1) << 56 | 0x51, failure: 2)
  guard case .preempted = guest.run() else {
    Issue.record("an incomplete AVIC IPI was not consumed in the kernel")
    return
  }
  #expect(guest.effects.contains(.ipi(.interrupt(cpu: 1))))
  #expect(guest.bus.apics[1].deliverable == 0x51)
}

@Test func svmAvicInvalidTypeStartupIpiStartsTheWaitingCpu() throws {
  let guest = try Guest(cpuCount: 2)
  #expect(guest.bus.waitingForStartup[1])
  // AVIC accelerates fixed edge-triggered interrupts only. A startup IPI
  // therefore reports the invalid-type failure, and software completes it.
  guest.avicIncompleteIPI(UInt64(1) << 56 | 6 << 8 | 0x42, failure: 0)
  guard case .preempted = guest.run() else {
    Issue.record("an incomplete AVIC startup IPI was not consumed in the kernel")
    return
  }
  #expect(guest.effects.contains(.ipi(.started(cpu: 1, vector: 0x42))))
  #expect(!guest.bus.waitingForStartup[1])
}

@Test func svmAvicIncompleteX2IpiClearsBusyAndUsesTheWideDestination() throws {
  let guest = try Guest(cpuCount: 2)
  let targetEnabled = guest.bus.access(cpu: 1) { apic in
    apic.writeBase(X64LocalApicRegisters.defaultBase | 1 << 10 | 1 << 11)
      && apic.writeMsr(0x80f, value: 0x1ff) == .done
  }
  #expect(targetEnabled)
  guest.wrmsr(
    0x1b, X64LocalApicRegisters.defaultBase | 1 << 8 | 1 << 10 | 1 << 11)
  guest.wrmsr(0x80f, 0x1ff)
  // Hardware can report the delivery-status bit still set in the command
  // it trapped. It is read-only in the architectural register: completing
  // the write clears it while sending the one message.
  guest.avicIncompleteIPI(UInt64(1) << 32 | 1 << 12 | 0x51, failure: 2)
  guard case .preempted = guest.run() else {
    Issue.record("an incomplete x2AVIC IPI was not consumed in the kernel")
    return
  }
  #expect(guest.effects.contains(.ipi(.interrupt(cpu: 1))))
  #expect(guest.bus.apics[1].deliverable == 0x51)
  #expect((guest.bus.apics[0].readMsr(0x830) ?? 0) & 1 << 12 == 0)
}

@Test func svmAvicTargetNotRunningImportsBackedIrrAndWakesTarget() throws {
  let guest = try Guest(cpuCount: 2)
  guest.bus.access(cpu: 1) { _ = $0.writePage(offset: 0xf0, value: 0x1ff) }
  // Hardware has already committed vector 0x51 (word 2, bit 17) in CPU1's
  // backing-page IRR before reporting that only the target wake is missing.
  guest.machineStore32(guest.backingStorage[1] + 0x220, 1 << 17)
  guest.avicIncompleteIPI(UInt64(1) << 56 | 0x51, failure: 1)
  guard case .preempted = guest.run() else {
    Issue.record("a target-not-running AVIC exit was not consumed in the kernel")
    return
  }
  #expect(guest.effects.contains(.ipi(.interrupt(cpu: 1))))
  #expect(guest.bus.apics[1].deliverable == 0x51)
}

@Test func svmAvicTrapEndOfInterruptConsumesTheInServiceVector() throws {
  let guest = try Guest()
  guest.bus.access(cpu: 0) { apic in
    _ = apic.writePage(offset: 0xf0, value: 0x1ff)
    _ = apic.accept(vector: 0x51, levelTriggered: false)
    let acknowledged = apic.acknowledge()
    #expect(acknowledged == 0x51)
  }
  // EOI is a completed backing-page write whose value is architecturally
  // zero; the side effect is performed once by the software APIC.
  guest.avicUnaccelerated(offset: 0xb0, write: true, backingWrites: [(0xb0, 0)])
  guard case .preempted = guest.run() else {
    Issue.record("an AVIC EOI trap was not consumed in the kernel")
    return
  }
  #expect(guest.bus.apics[0].inService.highest() == 0)
}

@Test func svmAvicTrapInterruptCommandRoutesTheCompletedBackingValue() throws {
  let guest = try Guest(cpuCount: 2)
  guest.bus.access(cpu: 1) { _ = $0.writePage(offset: 0xf0, value: 0x1ff) }
  // The low ICR write is complete before the trap. The high half carries
  // xAPIC destination 1 in bits 24...31 and the low half fixed vector 0x51.
  guest.avicUnaccelerated(
    offset: 0x300, write: true, backingWrites: [(0x300, 0x51), (0x310, 1 << 24)])
  guard case .preempted = guest.run() else {
    Issue.record("an AVIC ICR trap was not consumed in the kernel")
    return
  }
  #expect(guest.effects.contains(.ipi(.interrupt(cpu: 1))))
  #expect(guest.bus.apics[1].deliverable == 0x51)
}

@Test func svmAvicLdrTrapPublishesLogicalMembershipAtTheExitBoundary() throws {
  let guest = try Guest()
  let logical = guest.cpus[0].configuration.avicLogical
  // A completed LDR trap chooses flat logical bit three. The machine-wide
  // logical table is written while the exit is handled, not deferred until
  // the next pre-entry table publication.
  guest.avicUnaccelerated(offset: 0xd0, write: true, backingWrites: [(0xd0, 0x08 << 24)])
  guard case .preempted = guest.run() else {
    Issue.record("an AVIC LDR trap was not consumed in the kernel")
    return
  }
  #expect(guest.machineLoad32(logical + 3 * 4) == UInt32(1) << 31)
  let logicalWrite = try #require(
    guest.replay.machineWrites.firstIndex { $0.physical == logical + 3 * 4 })
  // Publication into this vCPU's backing page happens again before the next
  // VMRUN. The logical-table write must precede that boundary: if it were
  // deferred into the next pre-entry table publication it would instead be
  // after those backing writes.
  let backing = guest.cpus[0].configuration.avicBacking
  #expect(
    guest.replay.machineWrites[logicalWrite...].dropFirst().contains {
      $0.physical >= backing && $0.physical < backing + X64AvicBacking.pageBytes
    })
}

@Test func svmAvicFaultTaskPriorityReadUsesTheSoftwareApicValue() throws {
  let guest = try Guest()
  guest.bus.access(cpu: 0) { _ = $0.writePage(offset: 0x80, value: 0x40) }
  // MOV eax, [rbx]: a scalar four-byte read completed by the kernel when
  // AVIC reports a fault-style unaccelerated backing-page access.
  guest.replay.fetched([0x8b, 0x03])
  guest.avicUnaccelerated(offset: 0x80, write: false, trap: false, instructionLength: 2)
  guard case .preempted = guest.run() else {
    Issue.record("an AVIC scalar read fault was not consumed in the kernel")
    return
  }
  #expect(guest.registers()[0] == 0x40)
  #expect(guest.cpus[0].pc == 0xfff2)
}

@Test func svmAvicInvalidBackingPageFailsTheVCpu() throws {
  let guest = try Guest(cpuCount: 2)
  guest.avicIncompleteIPI(UInt64(1) << 56 | 0x51, failure: 3)
  guard case .failed = guest.run() else {
    Issue.record("an invalid AVIC backing page did not fail the vCPU")
    return
  }
}

@Test func svmInterruptedDeliveryIsRedeliveredAtTheNextEntry() throws {
  let guest = try Guest()
  guest.wrmsr(0x1b, 0xfee0_0000 | 1 << 8 | 1 << 10 | 1 << 11)
  guest.wrmsr(0x80f, 0x1ff)
  guest.replay.script.append { replay, _ in
    replay.write(VMCB.rflags, 0x202)
    replay.stop(SVMExitCode.intr)
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  #expect(guest.bus.deliver(address: 0xfee0_0000, data: 0x51) { _ in })
  // The host's interrupt arrives while the processor is delivering the
  // guest's: the exit-interrupt information reports it not yet delivered.
  guest.replay.script.append { replay, _ in
    replay.stop(SVMExitCode.intr)
    replay.write(VMCB.exitInterruptInfo, UInt64(1) << 31 | 0x51)
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  let entries = guest.replay.entries.suffix(2)
  let first = try #require(entries.first), last = try #require(entries.last)
  // The vector left the APIC once and reaches the guest on the next entry.
  #expect(first == 1 << 31 | 0x51)
  #expect(last == first)
  #expect(guest.bus.apics[0].deliverable == nil)
}

@Test func svmFailedEntryQuarantinesTheCpu() throws {
  let guest = try Guest()
  guest.replay.failEntry = true
  guard case .failed = guest.run() else {
    Issue.record("a failed entry was not reported")
    return
  }
  let entered = guest.replay.entries.count
  guard case .failed = guest.run() else {
    Issue.record("a failed vCPU ran again")
    return
  }
  #expect(guest.replay.entries.count == entered && guest.cpus[0].failed)
}

@Test func svmSystemStateRoundTripsThroughTheVMCB() throws {
  let guest = try Guest()
  guest.replay.script.append { replay, _ in replay.stop(SVMExitCode.intr) }
  _ = guest.run()
  guest.cpus[0].captureSystem()
  let system = guest.registers() + 16
  // CS is the reset segment, its selector and base in the exact words.
  let cs = 8 + 2 * X64SystemRegisters.cs
  #expect(system[cs] & 0xffff == 0xf000)
  #expect(system[cs + 1] == 0xffff_0000)
  #expect(system[0] == 0x6000_0010)
}

@Test func svmDynamicAsidMachineRefusesTheNoPoolEntryPath() throws {
  let guest = try Guest(dynamicASID: true)
  guard case .failed = guest.run() else {
    Issue.record("a dynamic-ASID machine entered without its per-CPU allocator")
    return
  }
  #expect(guest.replay.entries.isEmpty && guest.cpus[0].failed)
}

@Test func svmDynamicAsidRunLeasesStableOwnedIdentifiersAcrossMigration() throws {
  let guest = try Guest(dynamicASID: true)
  var firstPool = try #require(SVMAsidPool(count: 4, owner: 0))
  guard case .preempted = guest.run(asidPool: &firstPool) else {
    Issue.record("the first dynamic-ASID run did not enter")
    return
  }
  let firstAsid = guest.cpus[0].asidIdentifier
  #expect(firstAsid != 0 && guest.cpus[0].asidOwner == 0)
  #expect(guest.replay.read(VMCB.asid, as: UInt32.self) == firstAsid)
  #expect(guest.replay.tlbControls == [0])

  _ = guest.run(asidPool: &firstPool)
  #expect(guest.cpus[0].asidIdentifier == firstAsid)
  #expect(guest.cpus[0].asidGeneration == firstPool.generation)

  var foreignPool = try #require(SVMAsidPool(count: 4, owner: 1))
  _ = guest.run(asidPool: &foreignPool)
  #expect(guest.cpus[0].asidOwner == 1)
  _ = guest.run(asidPool: &firstPool)
  #expect(guest.cpus[0].asidOwner == 0)
  #expect(!guest.cpus[0].failed)
}

@Test func svmDynamicAsidWrapFlushIsConsumedByTheFirstVMRUNOnly() throws {
  let guest = try Guest(dynamicASID: true)
  var pool = try #require(SVMAsidPool(count: 2, owner: 0))
  guard pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) != nil else {
    Issue.record("the priming ASID allocation failed")
    return
  }
  guard case .preempted = guest.run(asidPool: &pool) else {
    Issue.record("the generation-wrap ASID run did not enter")
    return
  }
  #expect(guest.cpus[0].asidGeneration == 2)
  #expect(guest.replay.tlbControls == [1])
  guest.replay.script.append { replay, _ in replay.stop(SVMExitCode.intr) }
  _ = guest.run(asidPool: &pool)
  #expect(guest.replay.tlbControls.last == 0)
}

@Test func svmVectorValidationUsesTheCoherentCpuidLayout() throws {
  let guest = try Guest()
  var image = [UInt8](repeating: 0, count: X64VectorState.byteCount)
  image[X64VectorState.mxcsr] = 0x80
  image[X64VectorState.mxcsr + 1] = 0x1f
  var accepted = false
  image.withUnsafeBytes {
    accepted = guest.cpus[0].validVector($0, mxcsrMask: 0xffbf, guest.processor)
  }
  #expect(accepted)

  // The fixture's AVX component ends at byte 832. A nonzero byte after it is
  // outside the machine's standard XSAVE area and cannot migrate hidden state.
  image[832] = 1
  image.withUnsafeBytes {
    accepted = guest.cpus[0].validVector($0, mxcsrMask: 0xffbf, guest.processor)
  }
  #expect(!accepted)
}
