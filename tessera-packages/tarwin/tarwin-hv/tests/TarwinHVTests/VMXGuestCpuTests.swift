import Testing

@testable import TarwinHV

// A processor that replays VM exits: each `enter` runs the next scripted
// step, which plays the guest (changes registers and guest-owned VMCS
// fields) and reports how it stopped. An exhausted script stops with a host
// interrupt, so `run` returns.
private final class Replay {
  var fields: [UInt32: UInt64] = [:]
  var memory = [UInt8](repeating: 0, count: 0x20000)
  var tsc: UInt64 = 1_000_000
  var script: [(Replay, UnsafeMutablePointer<UInt64>) -> Void] = []
  /// (event injected, primary controls, preemption timer) of every entry.
  var entries: [(event: UInt64, primary: UInt64, timer: UInt64)] = []
  /// The interruptibility state of every entry.
  var blocking: [UInt64] = []
  var hostEcx1: UInt32 = 1 << 5 | 1 << 26 | 1 << 0
  var failEntry = false
  var vpidInvalidations: [VMXVpidInvalidationKind] = []
  var failVpidInvalidation = false
  /// Byte-addressed pinned machine memory for APICv backing pages and
  /// posted-interrupt descriptors. This is deliberately separate from
  /// `memory`, which is guest physical memory.
  var machine: [UInt64: UInt8] = [:]
  /// Host backing page the machine's EPT composition uses for the guest's
  /// architectural APIC page. Nil means no APIC-access mapping exists.
  var apicAccessBacking: UInt64? = nil

  func readMachine(physical: UInt64, width: Int) -> UInt64? {
    var value: UInt64 = 0
    for index in 0..<width {
      value |= UInt64(machine[physical + UInt64(index)] ?? 0) << UInt64(8 * index)
    }
    return value
  }

  func writeMachine(physical: UInt64, width: Int, value: UInt64) -> Bool {
    for index in 0..<width {
      machine[physical + UInt64(index)] = UInt8(truncatingIfNeeded: value >> UInt64(8 * index))
    }
    return true
  }

  func stop(_ reason: UInt64, qualification: UInt64 = 0, length: UInt64 = 2) {
    fields[0x4402] = reason
    fields[0x6400] = qualification
    fields[0x440c] = length
    fields[0x4408] = 0
  }
}

private struct Processor: VMXProcessor {
  let replay: Replay
  mutating func read(_ field: UInt32) -> UInt64 { replay.fields[field] ?? 0 }
  mutating func write(_ field: UInt32, _ value: UInt64) { replay.fields[field] = value }
  mutating func enter(
    launched: Bool, registers: UnsafeMutablePointer<UInt64>, state: inout VMXVolatileState
  ) -> Bool {
    guard !replay.failEntry else { return false }
    let event = replay.fields[0x4016] ?? 0
    replay.entries.append((event, replay.fields[0x4002] ?? 0, replay.fields[0x482e] ?? 0))
    replay.blocking.append(replay.fields[0x4824] ?? 0)
    replay.fields[0x4016] = event & 0x7fff_ffff
    replay.tsc += 100
    if replay.script.isEmpty {
      replay.stop(1)
    } else {
      replay.script.removeFirst()(replay, registers)
    }
    return true
  }
  func cpuid(_ leaf: UInt32, _ subleaf: UInt32) -> X64CpuidResult {
    switch leaf {
    case 0: return X64CpuidResult(0x16, 0x756e_6547, 0x6c65_746e, 0x4965_6e69)
    case 1: return X64CpuidResult(0x306c3, 0, replay.hostEcx1, 1 << 25 | 1 << 26)
    case 0xd: return subleaf == 0 ? X64CpuidResult(7, 0, 0, 0) : X64CpuidResult(256, 576, 0, 0)
    case 0x8000_0000: return X64CpuidResult(0x8000_0008, 0, 0, 0)
    default: return .zero
    }
  }
  func timestamp() -> UInt64 { replay.tsc }
  func readGuest(physical: UInt64, width: Int) -> UInt64? {
    if let apicBacking = replay.apicAccessBacking,
      physical >= X64LocalApicRegisters.defaultBase,
      physical + UInt64(width) <= X64LocalApicRegisters.defaultBase + 4096
    {
      return replay.readMachine(
        physical: apicBacking + physical - X64LocalApicRegisters.defaultBase, width: width)
    }
    guard physical + UInt64(width) <= UInt64(replay.memory.count) else { return nil }
    var value: UInt64 = 0
    for i in 0..<width { value |= UInt64(replay.memory[Int(physical) + i]) << UInt64(8 * i) }
    return value
  }
  func readMachine(physical: UInt64, width: Int) -> UInt64? {
    replay.readMachine(physical: physical, width: width)
  }
  func writeMachine(physical: UInt64, width: Int, value: UInt64) -> Bool {
    replay.writeMachine(physical: physical, width: width, value: value)
  }
  mutating func claimPostedInterrupts(physical: UInt64) -> VectorSet? {
    var vectors = VectorSet()
    for word in 0..<4 {
      guard let value = replay.readMachine(physical: physical + UInt64(word * 8), width: 8),
        replay.writeMachine(physical: physical + UInt64(word * 8), width: 8, value: 0)
      else { return nil }
      switch word {
      case 0: vectors.a = value
      case 1: vectors.b = value
      case 2: vectors.c = value
      default: vectors.d = value
      }
    }
    guard replay.readMachine(physical: physical + 32, width: 1) != nil,
      replay.writeMachine(physical: physical + 32, width: 1, value: 0)
    else { return nil }
    return vectors
  }
  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer? { nil }
  func isDevice(physical: UInt64, width: UInt64) -> Bool { physical >= 0xd000_0000 }
  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool { false }
  mutating func invalidateVPID(
    _ kind: VMXVpidInvalidationKind, vpid: UInt16, linearAddress: UInt64
  ) -> Bool {
    guard !replay.failVpidInvalidation else { return false }
    replay.vpidInvalidations.append(kind)
    return true
  }
}

private final class Guest {
  let replay = Replay()
  var processor: Processor
  var bus: X64ApicBus
  var cpus: [VMXGuestCpu] = []
  var effects: [VMXGuestEffect] = []
  let storage: UnsafeMutablePointer<UInt64>
  let bitmaps: UnsafeMutableRawPointer
  let apicvPages: [UInt64]
  let apicvDescriptors: [UInt64]

  init(
    cpuCount: Int = 1, hostTscHz: UInt64? = nil, vpid: Bool = false, apicv: Bool = false,
    exceptions: UInt32 = 0
  ) throws {
    processor = Processor(replay: replay)
    let all: UInt64 = 0xffff_ffff_0000_0000
    let controls = try #require(
      VMXGuestControls(
        VMXCapabilities(
          basic: 1 << 55 | 6 << 50 | 7, pin: all, primary: all, secondary: all, entry: all,
          exit: all, misc: 5, cr0Fixed0: 1 << 5 | 1 << 31 | 1, cr4Fixed0: 1 << 13)))
    bus = try #require(
      X64ApicBus(
        identifiers: (0..<cpuCount).map { UInt32($0) }, running: (0..<cpuCount).map { $0 == 0 }))
    apicvPages = apicv ? (0..<cpuCount).map { 0x1_0000 + UInt64($0) * 0x1000 } : []
    apicvDescriptors = apicv ? (0..<cpuCount).map { 0x1_f000 + UInt64($0) * 0x40 } : []
    storage = .allocate(capacity: 40 * cpuCount)
    storage.initialize(repeating: 0, count: 40 * cpuCount)
    bitmaps = .allocate(byteCount: 4096 * cpuCount, alignment: 4096)
    for index in 0..<cpuCount {
      let system = storage + 40 * index + 16
      X64SystemRegisters.reset(into: UnsafeMutableBufferPointer(start: system, count: 24))
      let backing = apicv
        ? X64ApicvConfiguration(
          virtualApicPage: apicvPages[index],
          postedInterruptDescriptor: apicvDescriptors[index], apicAccessPage: 0x1_e000,
          notificationVector: 0xe0)
        : nil
      let configuration = VMXGuestConfiguration(
        index: index, cpuCount: cpuCount, physicalBits: 40,
        cr4Allowed: 1 << 5 | 1 << 7 | 1 << 9 | 1 << 18, eptPointer: 0x8000 | 0x1e,
        msrBitmap: 0x9000, tscHz: 2_000_000_000, tscOffset: 0, clockOrigin: 0, wallClock: 0,
        hostTscHz: hostTscHz, vpid: vpid, apicv: backing, exceptions: exceptions)
      var cpu = try #require(
        VMXGuestCpu(
          controls: controls, configuration: configuration, apicIdentifier: UInt32(index),
          registers: storage + 40 * index, system: system, bitmap: bitmaps + 4096 * index))
      cpu.install(&processor)
      cpus.append(cpu)
    }
  }
  deinit {
    storage.deallocate()
    bitmaps.deallocate()
  }

  func registers(_ cpu: Int = 0) -> UnsafeMutablePointer<UInt64> { storage + 40 * cpu }

  func run(_ cpu: Int = 0, slice: UInt64 = 1_000_000) -> VMXRunOutcome {
    if apicvPages.isEmpty {
      return cpus[cpu].run(&processor, bus: &bus, slice: slice) { self.effects.append($0) }
    }
    return apicvPages.withUnsafeBufferPointer { pages in
      apicvDescriptors.withUnsafeBufferPointer { descriptors in
        let backing = X64ApicvBackingMap(
          pages: pages, descriptors: descriptors, apicAccessPage: 0x1_e000)
        return cpus[cpu].run(
          &processor, bus: &bus, slice: slice, apicvBacking: backing
        ) { self.effects.append($0) }
      }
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
      r[2] = index
      r[0] = value & 0xffff_ffff
      r[3] = value >> 32
      replay.stop(32)
    }
  }
  func halt() { replay.script.append { replay, _ in replay.stop(12, length: 1) } }
}


@Test func vmxInterceptedExceptionsReachTheMonitorWithExactEvidence() throws {
  let guest = try Guest(exceptions: 1 << 1 | 1 << 3 | 1 << 14)
  let asked: UInt64 = 1 << 1 | 1 << 3 | 1 << 14
  let installed = try #require(guest.replay.fields[0x4004])
  #expect(installed & asked == asked && installed >> 18 & 1 == 1)

  // A hardware #DB is the debug exit, carries no error code and no target
  // register. Type 3 is the VMX hardware-exception encoding.
  guest.replay.script.append { replay, _ in
    replay.fields[0x4404] = 1 << 31 | 3 << 8 | 1
    replay.stop(0)
  }
  let debug = try guest.exit()
  #expect(debug.reason == .debug && debug.address == 1 && debug.data == 0)
  #expect(debug.registerIndex == 0)

  // INT3 is software-exception evidence (type 6) and reaches the same
  // machine-independent debug kind rather than a vendor-specific shape.
  guest.replay.script.append { replay, _ in
    replay.fields[0x4404] = 1 << 31 | 6 << 8 | 3
    replay.stop(0)
  }
  let breakpoint = try guest.exit()
  #expect(breakpoint.reason == .debug && breakpoint.address == 3 && breakpoint.data == 0)

  // #PF carries its error word and the faulting linear address, matching
  // the SVM run path's monitor-visible evidence.
  guest.replay.script.append { replay, _ in
    replay.fields[0x4404] = 1 << 31 | 1 << 11 | 3 << 8 | 14
    replay.fields[0x4406] = 6
    replay.fields[0x640a] = 0xffff_8000_1234_5000
    replay.stop(0)
  }
  let pageFault = try guest.exit()
  #expect(pageFault.reason == .exception && pageFault.address == 14)
  #expect(pageFault.data == 0xffff_8000_1234_5000 && pageFault.registerIndex == 0)

  // A host NMI in the same VM-exit reason remains run control rather than
  // a guest exception, even though bit two is outside the monitor's mask.
  guest.replay.script.append { replay, _ in
    replay.fields[0x4404] = 1 << 31 | 2 << 8 | 2
    replay.stop(0)
  }
  guard case .preempted = guest.run() else {
    Issue.record("a host NMI did not remain run control")
    return
  }

  // Even with every monitor bit present, #MC is host evidence rather than
  // monitor-visible guest state. The VMCS bitmap owns its interception.
  let checked = try Guest(exceptions: .max)
  checked.replay.script.append { replay, _ in
    replay.fields[0x4404] = 1 << 31 | 3 << 8 | 18
    replay.stop(0)
  }
  guard case .preempted = checked.run() else {
    Issue.record("a machine check became monitor-visible guest evidence")
    return
  }
}


@Test func vmxEveryArchitecturalExceptionVectorClassifiesByOneContract() throws {
  // The fixed x64 exception population, excluding the NMI slot and #MC,
  // which are host run control above. Hardware-exception type three is
  // valid for this whole population; whether the vector carries an error
  // word follows the architecture.
  for vector: UInt64 in [0, 1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21] {
    let guest = try Guest(exceptions: UInt32(1) << UInt32(vector))
    let carriesError = vector == 8 || (10...14).contains(vector) || vector == 17 || vector == 21
    guest.replay.script.append { replay, _ in
      let type: UInt64 = vector == 3 || vector == 4 ? 6 : 3
      replay.fields[0x4404] = 1 << 31 | (carriesError ? 1 << 11 : 0) | type << 8 | vector
      replay.fields[0x4406] = 0x40 + vector
      replay.fields[0x640a] = 0x5000 + vector
      replay.stop(0)
    }
    let record = try guest.exit()
    let debug = vector == 1 || vector == 3
    let expected: GuestExit = debug ? .debug : .exception
    #expect(record.reason == expected && record.address == vector)
    #expect(record.data == (vector == 14 ? 0x5000 + vector : (carriesError ? 0x40 + vector : 0)))
    #expect(record.registerIndex == 0)
  }

  // A monitor bit cannot make a reserved or compositionally impossible
  // exception number valid hardware evidence.
  for vector: UInt64 in [2, 15, 20, 22, 31] {
    let guest = try Guest(exceptions: UInt32(1) << UInt32(vector))
    guest.replay.script.append { replay, _ in
      replay.fields[0x4404] = 1 << 31 | 3 << 8 | vector
      replay.stop(0)
    }
    if vector == 2 {
      guard case .failed = guest.run() else {
        Issue.record("an NMI-numbered hardware exception was accepted")
        return
      }
    } else {
      guard case .failed = guest.run() else {
        Issue.record("a reserved exception vector was accepted")
        return
      }
    }
  }
}

@Test func vmxUnexpectedOrMalformedExceptionExitsFailClosed() throws {
  let guest = try Guest(exceptions: 1 << 1)

  // The monitor did not intercept #GP. If hardware reports it anyway the
  // VMCS evidence is inconsistent and the vCPU is quarantined, never given
  // to the monitor as a valid interception.
  guest.replay.script.append { replay, _ in
    replay.fields[0x4404] = 1 << 31 | 3 << 8 | 13
    replay.stop(0)
  }
  guard case .failed = guest.run() else {
    Issue.record("an unintercepted exception exit was not failed closed")
    return
  }

  // Reserved interruption information, an impossible type/vector pair and
  // wrong error-code evidence are all malformed rather than approximate.
  for exceptions: UInt32 in [1 << 1, 1 << 3, 1 << 14] {
    for information: UInt64 in [
      1 << 31 | 1 << 12 | 3 << 8 | 1,
      1 << 31 | 6 << 8 | 1,
      1 << 31 | 3 << 8 | 3,
      1 << 31 | 1 << 11 | 3 << 8 | 1,
      1 << 31 | 3 << 8 | 14,
    ] {
      guard exceptions & UInt32(1) << UInt32(information & 0xff) != 0 else { continue }
      let malformed = try Guest(exceptions: exceptions)
      malformed.replay.script.append { replay, _ in
        replay.fields[0x4404] = information
        replay.stop(0)
      }
      guard case .failed = malformed.run() else {
        Issue.record("malformed exception evidence was not failed closed")
        return
      }
    }
  }
}

@Test func vmxGuestSeesTheHypervisorLeavesAndNoVirtualizationExtensions() throws {
  let guest = try Guest()
  for leaf: UInt64 in [0x4000_0000, 1] {
    guest.replay.script.append { replay, r in
      r[0] = leaf
      r[2] = 0
      replay.stop(10)
    }
    guest.replay.script.append { replay, _ in replay.stop(2) }
    let start = guest.cpus[0].pc
    #expect(try guest.exit().reason == .shutdown)
    #expect(guest.cpus[0].pc == start + 2)
    let r = guest.registers()
    if leaf == 1 {
      // VMX is hidden, the hypervisor mark and x2APIC are shown, and
      // OSXSAVE follows the guest's CR4, which has it clear.
      #expect(r[2] >> 5 & 1 == 0)
      #expect(r[2] >> 31 & 1 == 1)
      #expect(r[2] >> 21 & 1 == 1)
      #expect(r[2] >> 27 & 1 == 0)
      #expect(r[2] >> 26 & 1 == 1)
    } else {
      let expected = try #require(X64HypervisorLeaves.cpuid(leaf: 0x4000_0000))
      #expect(r[0] == UInt64(expected.0) && r[1] == UInt64(expected.1))
    }
  }
}

@Test func vmxPortOutputAndInputRoundTripThroughTheVMM() throws {
  let guest = try Guest()
  // OUT 0x3f8, AL with AL = 0x41.
  guest.replay.script.append { replay, r in
    r[0] = 0x1241
    replay.stop(30, qualification: 0x3f8 << 16, length: 1)
  }
  let out = try guest.exit()
  #expect(out.reason == .portIo && out.write && out.address == 0x3f8 && out.data == 0x41)
  let pc = guest.cpus[0].pc
  // IN AL, 0x60: the VMM supplies the byte through set 2.
  guest.replay.script.append { replay, _ in
    replay.stop(30, qualification: 0x60 << 16 | 1 << 3, length: 2)
  }
  let input = try guest.exit()
  #expect(guest.cpus[0].pc == pc + 1)
  #expect(input.reason == .portIo && !input.write)
  // Entering without the value is refused; nothing ran.
  let entered = guest.replay.entries.count
  guard case .incomplete = guest.run() else {
    Issue.record("a pending load was not refused")
    return
  }
  #expect(guest.replay.entries.count == entered)
  let checked1 = guest.cpus[0].completion.supply(0xab)
  #expect(checked1)
  guard case .preempted = guest.run() else {
    Issue.record("the host interrupt did not preempt the guest")
    return
  }
  #expect(guest.registers()[0] == 0x12ab)
  #expect(guest.cpus[0].pc == pc + 3)
}

@Test func vmxHaltWaitsAndAMessageIsInjectedWhenTheGuestCanTakeIt() throws {
  let guest = try Guest()
  guest.wrmsr(0x1b, 0xfee0_0000 | 1 << 8 | 1 << 10 | 1 << 11)
  guest.wrmsr(0x80f, 0x1ff)
  guest.halt()
  #expect(try guest.exit().reason == .wait)
  let checked2 = guest.cpus[0].interruptPending(now: guest.replay.tsc, bus: &guest.bus)
  #expect(!checked2)
  // A device message for vector 0x51 arrives; interrupts are disabled.
  let checked3 = guest.bus.deliver(address: 0xfee0_0000, data: 0x51) { _ in }
  #expect(checked3)
  let checked4 = guest.cpus[0].interruptPending(now: guest.replay.tsc, bus: &guest.bus)
  #expect(checked4)
  // The guest enables interrupts; the window exit follows.
  guest.replay.script.append { replay, _ in
    replay.fields[0x6820] = 0x202
    replay.stop(7)
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  let entries = guest.replay.entries.suffix(2)
  let first = try #require(entries.first), last = try #require(entries.last)
  // Not injected while it could not be taken, with the window requested;
  // injected once, as an external interrupt, when it could.
  #expect(first.event >> 31 & 1 == 0 && first.primary >> 2 & 1 == 1)
  #expect(last.event == 1 << 31 | 0x51 && last.primary >> 2 & 1 == 0)
  // A halt with something already pending does not reach the VMM.
  let checked5 = guest.bus.deliver(address: 0xfee0_0000, data: 0x61) { _ in }
  #expect(checked5)
  guest.cpus[0].flags = 2
  guest.halt()
  guard case .preempted = guest.run() else {
    Issue.record("a halt with a pending interrupt went to the VMM")
    return
  }
}

@Test func vmxApicTimerDeadlineBoundsTheGuestSliceAndFires() throws {
  let guest = try Guest()
  guest.wrmsr(0x1b, 0xfee0_0000 | 1 << 8 | 1 << 10 | 1 << 11)
  guest.wrmsr(0x80f, 0x1ff)
  guest.wrmsr(0x832, 0xec | 2 << 17)
  let deadline = guest.replay.tsc + 100_000
  guest.wrmsr(0x6e0, deadline)
  guest.replay.script.append { replay, _ in
    replay.fields[0x6820] = 0x202
    replay.stop(52)
  }
  guest.replay.script.append { replay, _ in
    // The deadline passes while the guest runs.
    replay.tsc = deadline + 10
    replay.stop(52)
  }
  guard case .preempted = guest.run(slice: 1 << 40) else {
    Issue.record("expected the host interrupt")
    return
  }
  let entries = guest.replay.entries
  let armed = entries[entries.count - 2], fired = try #require(entries.last)
  // The guest cannot run past its timer: the preemption timer (in units
  // of 32 TSC ticks here) ends the entry by then.
  #expect(armed.timer <= 100_000 >> 5 && armed.timer > 0)
  #expect(armed.event >> 31 & 1 == 0)
  #expect(fired.event == 1 << 31 | 0xec)
  #expect(guest.cpus[0].timerDeadline(bus: guest.bus, atHost: guest.replay.tsc) == nil)
}

@Test func vmxEnablingPagingWithLongModeEnabledEntersLongMode() throws {
  let guest = try Guest()
  guest.wrmsr(0xc000_0080, 1 << 8 | 1 << 11)
  // MOV CR0, RAX after the guest set CR4.PAE itself.
  guest.replay.script.append { replay, r in
    replay.fields[0x6804] = (replay.fields[0x6804] ?? 0) | 1 << 5
    r[0] = 1 << 31 | 1 << 5 | 1
    replay.stop(28, qualification: 0, length: 3)
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  #expect((guest.replay.fields[0x4012] ?? 0) >> 9 & 1 == 1)
  #expect((guest.replay.fields[0x2806] ?? 0) >> 10 & 1 == 1)
  guest.cpus[0].captureSystem(&guest.processor)
  let system = guest.registers() + 16
  #expect(system[0] >> 31 & 1 == 1 && system[3] >> 10 & 1 == 1 && system[2] == 1 << 5)
  // Changing LME under paging is refused with #GP, as the processor does.
  guest.wrmsr(0xc000_0080, 1 << 11)
  _ = guest.run()
  #expect(guest.replay.entries.last?.event == 1 << 31 | 3 << 8 | 1 << 11 | 13)
}

@Test func vmxApicPageIsAnsweredInKernelAndDeviceMemoryGoesToTheVMM() throws {
  let guest = try Guest(cpuCount: 2)
  // Flat 32-bit protected mode on CPU 1's state, with identifier 1.
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  // MOV EAX, [disp32] twice: the APIC identifier register, then a device.
  func load(_ at: Int, _ address: UInt32) {
    guest.replay.memory[at] = 0x8b
    guest.replay.memory[at + 1] = 0x05
    for i in 0..<4 { guest.replay.memory[at + 2 + i] = UInt8(address >> UInt32(8 * i) & 0xff) }
  }
  load(0x1000, 0xfee0_0020)
  load(0x1006, 0xd000_0010)
  for address: UInt64 in [0xfee0_0020, 0xd000_0010] {
    guest.replay.script.append { replay, _ in
      replay.fields[0x2400] = address
      replay.stop(48, qualification: 1 | 1 << 7, length: 6)
    }
  }
  let record = try guest.exit(1)
  #expect(guest.registers(1)[0] == 1 << 24)
  #expect(record.reason == .mmio && !record.write && record.address == 0xd000_0010)
  #expect(record.width == 4 && guest.cpus[1].pc == 0x1006)
  let checked6 = guest.cpus[1].completion.supply(0x1_2345_6789)
  #expect(checked6)
  _ = guest.run(1)
  #expect(guest.registers(1)[0] == 0x2345_6789 && guest.cpus[1].pc == 0x100c)
}

@Test func vmxDeviceCompareCompletesIntoFlagsWithoutARegisterTarget() throws {
  let guest = try Guest(cpuCount: 2)
  // Flat 32-bit protected mode on CPU 1, as in the ordinary MMIO test.
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.cpus[1].flags = 2
  guest.registers(1)[0] = 1
  // cmp [0xd0000010], eax. Memory is the minuend; EAX is captured when the
  // instruction faults and only RFLAGS is architecturally written.
  let bytes: [UInt8] = [0x39, 0x05, 0x10, 0x00, 0x00, 0xd0]
  for (index, byte) in bytes.enumerated() { guest.replay.memory[0x1000 + index] = byte }
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0010
    replay.stop(48, qualification: 1 | 1 << 7, length: 6)
  }

  let record = try guest.exit(1)
  #expect(record.reason == .mmio && !record.write)
  #expect(record.address == 0xd000_0010 && record.width == 4)
  #expect(record.registerIndex == x64MMIONoTargetRegister)
  #expect(guest.cpus[1].pc == 0x1000 && guest.cpus[1].flags == 2)

  let supplied = guest.cpus[1].completion.supply(0)
  #expect(supplied)
  _ = guest.run(1)
  // 0 - 1 in thirty-two bits sets CF, PF, AF and SF. No GPR changes.
  #expect(guest.cpus[1].flags == 2 | 1 | 4 | 0x10 | 0x80)
  #expect(guest.registers(1)[0] == 1 && guest.cpus[1].pc == 0x1006)
}

@Test func vmxDeviceMemorySourceAdcUsesFaultTimeCarryAndCompletesExactly() throws {
  let guest = try Guest(cpuCount: 2)
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.cpus[1].flags = 2
  guest.registers(1)[0] = 0xffff_ffff_ffff_ffff
  // adc eax, [0xd0000010].
  let bytes: [UInt8] = [0x13, 0x05, 0x10, 0x00, 0x00, 0xd0]
  for (index, byte) in bytes.enumerated() { guest.replay.memory[0x1000 + index] = byte }
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0010
    // Hardware execution after entry has put CF into the VMCS flags image;
    // the vCPU mirror still holds the older stopped image without it.
    replay.fields[0x6820] = 3
    replay.stop(48, qualification: 1 | 1 << 7, length: 6)
  }

  let record = try guest.exit(1)
  #expect(record.reason == .mmio && !record.write && record.registerIndex == 0)
  #expect(guest.registers(1)[0] == 0xffff_ffff_ffff_ffff)
  #expect(guest.cpus[1].pc == 0x1000 && guest.cpus[1].flags == 3)

  let supplied = guest.cpus[1].completion.supply(0)
  #expect(supplied)
  _ = guest.run(1)
  // 0xffffffff + 0 + the fault-time carry wraps the thirty-two-bit result
  // to zero with CF, PF, AF and ZF. The write is zero-extended into RAX.
  #expect(guest.registers(1)[0] == 0)
  #expect(guest.cpus[1].flags == 0x57 && guest.cpus[1].pc == 0x1006)
}

@Test func vmxDeviceMemorySourceDivisionRetiresTheExactPair() throws {
  let guest = try Guest(cpuCount: 2)
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.cpus[1].flags = 2
  // EDX:EAX is 3:0. Architectural RDX is word three in the VMX spill order.
  guest.registers(1)[0] = 0
  guest.registers(1)[3] = 3
  // div dword [0xd0000010].
  let bytes: [UInt8] = [0xf7, 0x35, 0x10, 0x00, 0x00, 0xd0]
  for (index, byte) in bytes.enumerated() { guest.replay.memory[0x1000 + index] = byte }
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0010
    replay.stop(48, qualification: 1 | 1 << 7, length: 6)
  }

  let record = try guest.exit(1)
  #expect(record.reason == .mmio && !record.write && record.width == 4)
  #expect(record.registerIndex == 0 && guest.cpus[1].pc == 0x1000)
  let supplied = guest.cpus[1].completion.supply(7)
  #expect(supplied)
  _ = guest.run(1)
  // 3*2^32 / 7 is quotient 0x6db6db6d remainder five. Both dword writes
  // zero-extend, and division retires at the supplied instruction length.
  #expect(guest.registers(1)[0] == 0x6db6_db6d)
  #expect(guest.registers(1)[3] == 5)
  #expect(guest.cpus[1].pc == 0x1006)
}

@Test func vmxDeviceMemorySourceDivisionFaultRaisesDEWithoutRetiring() throws {
  let guest = try Guest(cpuCount: 2)
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.cpus[1].flags = 2
  guest.registers(1)[0] = 7
  guest.registers(1)[3] = 0
  // div dword [0xd0000010] with a zero divisor supplied by the machine owner.
  let bytes: [UInt8] = [0xf7, 0x35, 0x10, 0x00, 0x00, 0xd0]
  for (index, byte) in bytes.enumerated() { guest.replay.memory[0x1000 + index] = byte }
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0010
    replay.stop(48, qualification: 1 | 1 << 7, length: 6)
  }

  let record = try guest.exit(1)
  #expect(record.reason == .mmio && !record.write && record.width == 4)
  let suppliedFault = guest.cpus[1].completion.supply(0)
  #expect(suppliedFault)
  _ = guest.run(1)
  // #DE is vector zero, a hardware exception with no error-code word. The
  // faulting division does not retire: RIP and both output registers are
  // exactly those captured before the device bytes arrived.
  #expect(guest.replay.entries.last?.event == 1 << 31 | 3 << 8)
  #expect(guest.cpus[1].pc == 0x1000)
  #expect(guest.registers(1)[0] == 7 && guest.registers(1)[3] == 0)
}

@Test func vmxDeviceMemorySourceDivisionInterceptedDEExitsWithoutRetiring() throws {
  let guest = try Guest(cpuCount: 2, exceptions: 1)
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.cpus[1].flags = 2
  guest.registers(1)[0] = 7
  guest.registers(1)[3] = 0
  let bytes: [UInt8] = [0xf7, 0x35, 0x10, 0x00, 0x00, 0xd0]
  for (index, byte) in bytes.enumerated() { guest.replay.memory[0x1000 + index] = byte }
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0010
    replay.stop(48, qualification: 1 | 1 << 7, length: 6)
  }

  let record = try guest.exit(1)
  #expect(record.reason == .mmio && !record.write && record.width == 4)
  let supplied = guest.cpus[1].completion.supply(0)
  #expect(supplied)
  let outcome = guest.run(1)
  guard case .exit(let exception) = outcome else {
    Issue.record("an intercepted #DE did not become a new exit")
    return
  }
  #expect(exception.reason == .exception && exception.address == 0 && exception.data == 0)
  #expect(guest.cpus[1].pc == 0x1000)
  #expect(guest.registers(1)[0] == 7 && guest.registers(1)[3] == 0)
}

@Test func vmxDeviceMemoryDestinationAddExitsReadThenWriteBeforeRetiring() throws {
  let guest = try Guest(cpuCount: 2)
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.cpus[1].flags = 2
  guest.registers(1)[0] = 5
  // add [0xd0000010], eax. The instruction's memory operand is read first
  // even though the stage-two violation evidence is for its write class.
  let bytes: [UInt8] = [0x01, 0x05, 0x10, 0x00, 0x00, 0xd0]
  for (index, byte) in bytes.enumerated() { guest.replay.memory[0x1000 + index] = byte }
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0010
    replay.stop(48, qualification: 2 | 1 << 7, length: 6)
  }

  let read = try guest.exit(1)
  #expect(read.reason == .mmio && !read.write)
  #expect(read.address == 0xd000_0010 && read.width == 4)
  #expect(read.registerIndex == x64MMIONoTargetRegister)
  #expect(guest.cpus[1].pc == 0x1000 && guest.cpus[1].flags == 2)

  let supplied = guest.cpus[1].completion.supply(7)
  #expect(supplied)
  let write = try guest.exit(1)
  #expect(write.reason == .mmio && write.write)
  #expect(write.address == read.address && write.width == 4 && write.data == 12)
  #expect(write.registerIndex == x64MMIONoTargetRegister)
  // The write is still outstanding: neither flags nor the program counter
  // may expose a half-retired instruction.
  #expect(guest.cpus[1].pc == 0x1000 && guest.cpus[1].flags == 2)

  _ = guest.run(1)
  #expect(guest.cpus[1].flags == 2 | 4)
  #expect(guest.cpus[1].pc == 0x1006 && guest.registers(1)[0] == 5)
}

@Test func vmxDeviceCompareExchangeEqualWritesBeforeRetiring() throws {
  let guest = try Guest(cpuCount: 2)
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.cpus[1].flags = 2
  guest.registers(1)[0] = 7
  // RCX is word two in the vCPU's spill layout.
  guest.registers(1)[2] = 5
  // cmpxchg [0xd0000010], ecx.
  let bytes: [UInt8] = [0x0f, 0xb1, 0x0d, 0x10, 0x00, 0x00, 0xd0]
  for (index, byte) in bytes.enumerated() { guest.replay.memory[0x1000 + index] = byte }
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0010
    replay.stop(48, qualification: 2 | 1 << 7, length: 7)
  }

  let read = try guest.exit(1)
  #expect(read.reason == .mmio && !read.write && read.width == 4)
  #expect(read.address == 0xd000_0010 && read.registerIndex == x64MMIONoTargetRegister)
  let supplied = guest.cpus[1].completion.supply(7)
  #expect(supplied)
  let write = try guest.exit(1)
  #expect(write.write && write.data == 5 && write.width == 4)
  // The replacement write is still outstanding, so neither the comparison
  // flags nor the program counter may be visible yet.
  #expect(guest.cpus[1].flags == 2 && guest.cpus[1].pc == 0x1000)

  _ = guest.run(1)
  #expect(guest.cpus[1].flags == 2 | 4 | 0x40)
  #expect(guest.registers(1)[0] == 7 && guest.registers(1)[2] == 5)
  #expect(guest.cpus[1].pc == 0x1007)
}

@Test func vmxDeviceCompareExchangeFailureWritesBackBeforeRetiring() throws {
  let guest = try Guest(cpuCount: 2)
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.cpus[1].flags = 2
  guest.registers(1)[0] = 7
  guest.registers(1)[2] = 5
  // cmpxchg [0xd0000010], ecx. A failed comparison still performs the
  // architectural destination write, with the original memory bytes as data.
  let bytes: [UInt8] = [0x0f, 0xb1, 0x0d, 0x10, 0x00, 0x00, 0xd0]
  for (index, byte) in bytes.enumerated() { guest.replay.memory[0x1000 + index] = byte }
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0010
    replay.stop(48, qualification: 2 | 1 << 7, length: 7)
  }

  let read = try guest.exit(1)
  #expect(read.reason == .mmio && !read.write && read.width == 4)
  let supplied = guest.cpus[1].completion.supply(9)
  #expect(supplied)
  let write = try guest.exit(1)
  #expect(write.write && write.data == 9 && write.width == 4)
  #expect(guest.cpus[1].flags == 2 && guest.cpus[1].pc == 0x1000)
  _ = guest.run(1)
  // Seven minus nine sets CF, AF and SF. The device bytes retire into EAX,
  // zero-extending into RAX, only after their writeback has completed.
  #expect(guest.cpus[1].flags == 2 | 1 | 0x10 | 0x80)
  #expect(guest.registers(1)[0] == 9 && guest.registers(1)[2] == 5)
  #expect(guest.cpus[1].pc == 0x1007)
}

@Test func vmxDeviceRepeatStoreIteratesOncePerExitUntilTheCountEnds() throws {
  let guest = try Guest(cpuCount: 2)
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.cpus[1].flags = 2
  guest.registers(1)[0] = 0xdead_beef
  guest.registers(1)[2] = 2
  guest.registers(1)[5] = 0x100
  // rep stos dword [edi], eax. Each iteration is one store exit; the
  // repetition keeps the program counter on the instruction until the
  // count ends.
  guest.replay.memory[0x1000] = 0xf3
  guest.replay.memory[0x1001] = 0xab
  for _ in 0..<2 {
    guest.replay.script.append { replay, _ in
      replay.fields[0x2400] = 0xd000_0010
      replay.stop(48, qualification: 2 | 1 << 7, length: 2)
    }
  }

  let first = try guest.exit(1)
  #expect(first.reason == .mmio && first.write && first.width == 4)
  #expect(first.data == 0xdead_beef && first.registerIndex == x64MMIONoTargetRegister)
  #expect(guest.cpus[1].pc == 0x1000)

  // The completing run retires the first iteration — EDI advances four,
  // ECX decrements to one and the continuing repetition steps nowhere —
  // and re-executing the instruction produces the second iteration's
  // store exit in the same run.
  guard case .exit(let second) = guest.run(1) else {
    Issue.record("the completing run did not produce the next iteration's exit")
    return
  }
  #expect(guest.registers(1)[5] == 0x104 && guest.registers(1)[2] == 1)
  #expect(guest.cpus[1].pc == 0x1000)
  #expect(second.write && second.data == 0xdead_beef)

  // The count ending retires the instruction: the program counter steps
  // off both bytes.
  _ = guest.run(1)
  #expect(guest.registers(1)[5] == 0x108 && guest.registers(1)[2] == 0)
  #expect(guest.cpus[1].pc == 0x1002)
}

@Test func vmxDeviceRepeatComparePublishesFlagsAndEqualityTermination() throws {
  let guest = try Guest(cpuCount: 2)
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.cpus[1].flags = 2
  guest.registers(1)[0] = 5
  guest.registers(1)[2] = 3
  guest.registers(1)[5] = 0x200
  // repne scas byte [edi], al: unequal iterations continue, the first equal
  // comparison ends the repetition.
  guest.replay.memory[0x1000] = 0xf2
  guest.replay.memory[0x1001] = 0xae
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0010
    replay.stop(48, qualification: 1 | 1 << 7, length: 2)
  }

  let read = try guest.exit(1)
  #expect(read.reason == .mmio && !read.write && read.width == 1)

  // An unequal byte continues the repetition: the flags publish the
  // comparison, EDI and ECX advance, and the program counter stays.
  let supplied4 = guest.cpus[1].completion.supply(4)
  #expect(supplied4)
  _ = guest.run(1)
  #expect(guest.cpus[1].flags & 0x40 == 0)
  #expect(guest.registers(1)[5] == 0x201 && guest.registers(1)[2] == 2)
  #expect(guest.cpus[1].pc == 0x1000)

  // The next iteration compares equal: REPNE ends and the instruction
  // retires with ZF set.
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0011
    replay.stop(48, qualification: 1 | 1 << 7, length: 2)
  }
  let second = try guest.exit(1)
  #expect(second.reason == .mmio && !second.write)
  let supplied5 = guest.cpus[1].completion.supply(5)
  #expect(supplied5)
  _ = guest.run(1)
  #expect(guest.cpus[1].flags & 0x40 != 0)
  #expect(guest.registers(1)[5] == 0x202 && guest.registers(1)[2] == 1)
  #expect(guest.cpus[1].pc == 0x1002)
}

@Test func vmxUnknownRegisterFaultsAndFailuresEndTheCpu() throws {
  let guest = try Guest()
  guest.replay.script.append { replay, r in
    r[2] = 0x48
    replay.stop(31)
  }
  let pc = guest.cpus[0].pc
  _ = guest.run()
  // #GP with no error code pushed in real mode; the instruction is not skipped.
  #expect(guest.replay.entries.last?.event == 1 << 31 | 3 << 8 | 13)
  #expect(guest.cpus[0].pc == pc)
  guest.replay.script.append { replay, _ in replay.stop(2) }
  #expect(try guest.exit().reason == .shutdown)
  // A VM-entry failure quarantines the vCPU: it is never entered again.
  guest.replay.script.append { replay, _ in replay.stop(1 << 31 | 33) }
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

@Test func vmxInitAndStartupMessagesStartASecondProcessorInRealMode() throws {
  let guest = try Guest(cpuCount: 2)
  let checked7 = guest.cpus[1].interruptPending(now: guest.replay.tsc, bus: &guest.bus)
  #expect(!checked7)
  guest.wrmsr(0x1b, 0xfee0_0000 | 1 << 8 | 1 << 10 | 1 << 11)
  guest.wrmsr(0x830, 1 << 32 | 5 << 8 | 1 << 14)
  guest.wrmsr(0x830, 1 << 32 | 6 << 8 | 0x9a)
  _ = guest.run()
  #expect(
    guest.effects == [.ipi(.initialized(cpu: 1)), .ipi(.started(cpu: 1, vector: 0x9a))])
  guest.cpus[1].initialize()
  guest.cpus[1].start(vector: 0x9a)
  _ = guest.run(1)
  // CS (VMCS segment 1): selector, base; RIP zero.
  #expect(guest.replay.entries.count > 3)
  #expect(guest.replay.fields[0x802] == 0x9a00 && guest.replay.fields[0x6808] == 0x9a000)
  #expect(guest.cpus[1].pc == 0)
}

@Test func vmxControlsRefuseAProcessorWithoutAnUnrestrictedGuest() {
  let all: UInt64 = 0xffff_ffff_0000_0000
  func controls(secondary: UInt64 = all, pin: UInt64 = all) -> VMXGuestControls? {
    VMXGuestControls(
      VMXCapabilities(
        basic: 1 << 55 | 6 << 50 | 7, pin: pin, primary: all, secondary: secondary, entry: all,
        exit: all, misc: 5, cr0Fixed0: 1 << 5, cr4Fixed0: 1 << 13))
  }
  #expect(controls() != nil)
  #expect(controls(secondary: all & ~(1 << 39)) == nil)
  #expect(controls(secondary: all & ~(1 << 33)) == nil)
  #expect(controls(pin: all & ~(1 << 38)) == nil)
  // Optional instructions and TSC scaling are enabled only where the processor has them.
  #expect(controls(secondary: all & ~(1 << 35))?.rdtscp == false)
  #expect(controls()?.tscScaling == true)
  #expect(controls(secondary: all & ~(1 << 57))?.tscScaling == false)
}

@Test func vmxTscScalingUsesTheMultiplierForReadsWritesAndDeadlines() throws {
  // Identical frequencies do not spend the processor's scaling control.
  let identity = try Guest()
  #expect(identity.replay.fields[0x2032] == nil)
  #expect((identity.replay.fields[0x401e] ?? 0) >> 25 & 1 == 0)

  let guest = try Guest(hostTscHz: 4_000_000_000)
  // host:guest 2:1 is the exact 16.48 fixed-point multiplier 0.5.
  #expect(guest.replay.fields[0x2032] == UInt64(1) << 47)
  #expect((guest.replay.fields[0x401e] ?? 0) >> 25 & 1 == 1)

  // RDMSR TSC reads scaled host time. The replay processor advances the
  // host counter by one hundred ticks on the entry that takes the exit.
  guest.replay.script.append { replay, r in
    r[2] = 0x10
    replay.stop(31)
  }
  guest.replay.script.append { replay, _ in replay.stop(2) }
  #expect(try guest.exit().reason == .shutdown)
  #expect(guest.registers()[0] == 500_050)
  #expect(guest.registers()[3] == 0)

  // WRMSR TSC chooses the additive offset against scaled host time, so a
  // later read continues from the guest value the write established.
  guest.wrmsr(0x10, 2_000_000)
  guest.replay.script.append { replay, r in
    r[2] = 0x10
    replay.stop(31)
  }
  guest.replay.script.append { replay, _ in replay.stop(2) }
  #expect(try guest.exit().reason == .shutdown)
  #expect(guest.replay.fields[0x2010] == 1_499_850)
  #expect(guest.registers()[0] == 2_000_050)

  // A TSC-deadline in guest time is inverted through the same ratio for
  // the host preemption timer: twice the host frequency means twice the
  // host ticks for the same guest distance.
  let programmed = guest.bus.access(cpu: 0) { apic in
    apic.writeBase(X64LocalApicRegisters.defaultBase | 1 << 8 | 1 << 10 | 1 << 11)
      && apic.writeMsr(0x80f, value: 0x1ff) == .done
      && apic.writeMsr(0x832, value: 0xec | 2 << 17) == .done
  }
  #expect(programmed)
  guest.bus.access(cpu: 0) { $0.writeTscDeadline(2_100_000) }
  #expect(guest.cpus[0].timerDeadline(bus: guest.bus, atHost: 1_000_000) == 1_200_300)
}

@Test func vmxRejectsAScaledTscTheProcessorCannotScale() throws {
  let all: UInt64 = 0xffff_ffff_0000_0000
  let controls = try #require(
    VMXGuestControls(
      VMXCapabilities(
        basic: 1 << 55 | 6 << 50 | 7, pin: all, primary: all,
        secondary: all & ~(UInt64(1) << 57), entry: all, exit: all, misc: 5,
        cr0Fixed0: 1 << 5, cr4Fixed0: 1 << 13)))
  let storage = UnsafeMutablePointer<UInt64>.allocate(capacity: 40)
  let bitmap = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer {
    storage.deallocate()
    bitmap.deallocate()
  }
  storage.initialize(repeating: 0, count: 40)
  X64SystemRegisters.reset(into: UnsafeMutableBufferPointer(start: storage + 16, count: 24))
  let configuration = VMXGuestConfiguration(
    index: 0, cpuCount: 1, physicalBits: 40, cr4Allowed: 0, eptPointer: 0x8000,
    msrBitmap: 0x9000, tscHz: 2_000_000_000, tscOffset: 0, clockOrigin: 0,
    wallClock: 0, hostTscHz: 4_000_000_000)
  #expect(
    VMXGuestCpu(
      controls: controls, configuration: configuration, apicIdentifier: 0,
      registers: storage, system: storage + 16, bitmap: bitmap) == nil)
}

@Test func x64GuestWalkFollowsFourLevelTablesAndLargePages() {
  var tables: [UInt64: UInt64] = [:]
  let linear: UInt64 = 0xffff_8000_0020_3456
  tables[0x1000 + 256 * 8] = 0x2000 | 3
  tables[0x2000] = 0x3000 | 3
  tables[0x3000 + 8] = 0x40_0000 | 0x83
  let read: (UInt64, Int) -> UInt64? = { address, _ in tables[address] }
  #expect(
    x64GuestTranslate(linear: linear, paging: .long, cr3: 0x1000, read: read) == 0x40_3456)
  tables[0x3000 + 8] = 0x4000 | 3
  tables[0x4000 + 3 * 8] = 0x7000 | 1
  #expect(x64GuestTranslate(linear: linear, paging: .long, cr3: 0x1000, read: read) == 0x7456)
  // Not present, and not canonical.
  #expect(x64GuestTranslate(linear: linear + 0x1000, paging: .long, cr3: 0x1000, read: read) == nil)
  #expect(x64GuestTranslate(linear: 1 << 50, paging: .long, cr3: 0x1000, read: read) == nil)
  #expect(x64GuestTranslate(linear: 0x1234, paging: .none, cr3: 0, read: read) == 0x1234)
}

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// An exit the kernel handles itself costs the same on the millionth as on
/// the first, whatever came before it.
@Test func vmxInKernelExitCostDoesNotGrowWithExits() throws {
  let guest = try Guest()
  func now() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }
  guest.wrmsr(0x1b, 0xfee0_0000 | 1 << 8 | 1 << 10 | 1 << 11)
  _ = guest.run()
  let batch = 20_000
  var times: [UInt64] = []
  for _ in 0..<8 {
    var left = batch
    // One step replays itself: CPUID, an APIC register read, a hypercall.
    func step(_ replay: Replay, _ r: UnsafeMutablePointer<UInt64>) {
      left -= 1
      if left > 0 { replay.script.append(step) }
      switch left % 3 {
      case 0:
        r[0] = 1
        replay.stop(10)
      case 1:
        r[2] = 0x802
        replay.stop(31)
      default:
        r[0] = ParavirtualABI.x64Kick
        r[2] = 0
        replay.stop(18, length: 3)
      }
    }
    guest.replay.script.append(step)
    let start = now()
    _ = guest.run(slice: .max)
    times.append(now() - start)
    guest.replay.entries.removeAll(keepingCapacity: true)
    guest.effects.removeAll(keepingCapacity: true)
  }
  let early = try #require(times.prefix(3).min()), late = try #require(times.suffix(3).min())
  print("vmx in-kernel exit handling: \(late / UInt64(batch)) ns per replayed exit")
  #expect(late < early * 3)
}

@Test func vmxInterruptWhoseDeliveryAnExitCutShortIsDeliveredAgain() throws {
  let guest = try Guest()
  guest.wrmsr(0x1b, 0xfee0_0000 | 1 << 8 | 1 << 10 | 1 << 11)
  guest.wrmsr(0x80f, 0x1ff)
  guest.replay.script.append { replay, _ in
    replay.fields[0x6820] = 0x202
    replay.stop(1)
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  let accepted = guest.bus.deliver(address: 0xfee0_0000, data: 0x51) { _ in }
  #expect(accepted)
  // The host's interrupt arrives while the processor is delivering the
  // guest's: the exit reports the guest's vector as not yet delivered.
  guest.replay.script.append { replay, _ in
    replay.stop(1)
    replay.fields[0x4408] = 1 << 31 | 0x51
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
  #expect(first.event == 1 << 31 | 0x51)
  #expect(last.event == first.event)
  #expect(guest.bus.apics[0].deliverable == nil)
}

// MARK: - Register set 4 (HV-028)

@Test func vmxExtendedStateMovesARunningGuestToAFreshCpu() throws {
  let guest = try Guest()
  // The guest enables x2APIC and its paravirtual clock, loads a system-call
  // target, sets its counter and halts with interrupts shadowed by STI.
  guest.wrmsr(0x1b, 0xfee0_0000 | 1 << 8 | 1 << 10 | 1 << 11)
  guest.wrmsr(0x80f, 0x1ff)
  guest.replay.script.append { replay, _ in
    // SYSENTER_CS and PAT are the guest's to write without an exit.
    replay.fields[0x482a] = 0x10
    replay.fields[0x2804] = 0x0007_0406_0007_0106
    replay.fields[0x4824] = 1
    replay.stop(12, length: 1)
  }
  guest.cpus[0].volatile.lstar = 0xffff_ffff_8100_0000
  guest.cpus[0].volatile.cr2 = 0x1234_5000
  #expect(try guest.exit().reason == .wait)

  var saved = [UInt64](repeating: 0, count: 24)
  let captured = saved.withUnsafeMutableBufferPointer {
    guest.cpus[0].captureExtended(&guest.processor, bus: guest.bus, into: $0)
  }
  #expect(captured)
  typealias R = X64ExtendedRegisters
  // The thread context's debug registers, which the caller fills.
  saved[R.dr6] = 0xffff_0ff0
  let valid = saved.withUnsafeBufferPointer { guest.cpus[0].validExtended($0, guest.processor) }
  #expect(valid)
  #expect(saved[R.activity] & R.halted != 0)

  // Another machine, later: its processor's counter is elsewhere.
  let other = try Guest()
  other.replay.tsc = 77_000_000_000
  saved.withUnsafeBufferPointer {
    other.cpus[0].loadExtended(&other.processor, bus: &other.bus, from: $0)
  }
  var again = [UInt64](repeating: 0, count: 24)
  let recaptured = again.withUnsafeMutableBufferPointer {
    other.cpus[0].captureExtended(&other.processor, bus: other.bus, into: $0)
  }
  #expect(recaptured)
  for i in 0..<5 { again[R.dr0 + i] = saved[R.dr0 + i] }
  #expect(again == saved)
  // The guest's counter continues from where it stopped, not from the new
  // processor's: RDTSC is host TSC plus the offset the kernel wrote.
  #expect(other.replay.fields[0x2010]! &+ other.replay.tsc == saved[R.tsc])
  #expect(other.cpus[0].volatile.lstar == 0xffff_ffff_8100_0000)

  // It was halted: it is halted still, and runs only once something
  // arrives.
  #expect(try other.exit().reason == .wait)
  #expect(other.replay.entries.isEmpty)
  #expect(other.cpus[0].volatile.cr2 == 0x1234_5000)
}

@Test func vmxExtendedStateIsRefusedWhileAnExitIsOwedItsCompletion() throws {
  let guest = try Guest()
  // IN from a port: the VMM owes the value.
  guest.replay.script.append { replay, _ in replay.stop(30, qualification: 0x60 << 16 | 8, length: 1) }
  #expect(try guest.exit().reason == .portIo)
  var words = [UInt64](repeating: 0, count: 24)
  let early = words.withUnsafeMutableBufferPointer {
    guest.cpus[0].captureExtended(&guest.processor, bus: guest.bus, into: $0)
  }
  #expect(!early)
  // Supplied and completed by a run that the host cuts short at once.
  let supplied = guest.cpus[0].completion.supply(0x5a)
  #expect(supplied)
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  let settled = words.withUnsafeMutableBufferPointer {
    guest.cpus[0].captureExtended(&guest.processor, bus: guest.bus, into: $0)
  }
  #expect(settled)
}

@Test func vmxPendingEventSurvivesExtendedStateTransfer() throws {
  let guest = try Guest()
  // A page fault's delivery is cut short by an exit the host handles.
  guest.replay.script.append { replay, _ in
    replay.stop(1)
    replay.fields[0x4408] = 1 << 31 | 3 << 8 | 1 << 11 | 14
    replay.fields[0x440a] = 6
  }
  guard case .preempted = guest.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  var saved = [UInt64](repeating: 0, count: 24)
  let captured = saved.withUnsafeMutableBufferPointer {
    guest.cpus[0].captureExtended(&guest.processor, bus: guest.bus, into: $0)
  }
  #expect(captured)
  saved[X64ExtendedRegisters.dr6] = 0xffff_0ff0
  let other = try Guest()
  let valid = saved.withUnsafeBufferPointer { other.cpus[0].validExtended($0, other.processor) }
  #expect(valid)
  saved.withUnsafeBufferPointer {
    other.cpus[0].loadExtended(&other.processor, bus: &other.bus, from: $0)
  }
  guard case .preempted = other.run() else {
    Issue.record("expected the host interrupt")
    return
  }
  // The restored vCPU's first entry delivers the same fault with its code.
  let entry = try #require(other.replay.entries.first)
  #expect(entry.event == 1 << 31 | 3 << 8 | 1 << 11 | 14)
  #expect(other.replay.fields[0x4018] == 6)
}

// MARK: - Findings of the vmx-guest fuzz target

/// A long-mode guest over identity tables in the replay's memory.
private func longModeGuest() throws -> Guest {
  let guest = try Guest()
  func table(_ at: Int, _ entry: UInt64) {
    for i in 0..<8 { guest.replay.memory[at + i] = UInt8(entry >> UInt64(8 * i) & 0xff) }
  }
  table(0x10000, 0x11000 | 3)
  table(0x11000, 0x12000 | 3)
  table(0x12000, 0x83)
  let system = guest.registers() + 16
  system[0] = 1 << 31 | 1 << 5 | 1
  system[1] = 0x10000
  system[2] = 1 << 5
  system[3] = 1 << 8 | 1 << 10
  system[8] = 8 | 0xa9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[0].systemDirty = true
  guest.cpus[0].pc = 0x1000
  return guest
}

@Test func vmxDeviceAccessesUseTheHighRegistersOfTheEntryOrder() throws {
  let guest = try longModeGuest()
  // MOV [0xd0000010], R15 then MOV R9, [0xd0000010].
  let code: [UInt8] = [
    0x4c, 0x89, 0x3c, 0x25, 0x10, 0x00, 0x00, 0xd0,
    0x4c, 0x8b, 0x0c, 0x25, 0x10, 0x00, 0x00, 0xd0,
  ]
  for (i, byte) in code.enumerated() { guest.replay.memory[0x1000 + i] = byte }
  // The entry stub's order: RAX, RBX, RCX, RDX, RSI, RDI, RBP, R8...R15.
  guest.replay.script.append { replay, r in
    for i in 0..<15 { r[i] = 0x1111_0000_0000_0000 | UInt64(i) }
    replay.fields[0x681c] = 0x7000
    replay.fields[0x2400] = 0xd000_0010
    replay.stop(48, qualification: 2 | 1 << 7, length: 8)
  }
  let store = try guest.exit()
  #expect(store.reason == .mmio && store.write && store.data == 0x1111_0000_0000_0000 | 14)
  guest.replay.script.append { replay, _ in
    replay.fields[0x2400] = 0xd000_0010
    replay.stop(48, qualification: 1 | 1 << 7, length: 8)
  }
  let load = try guest.exit()
  #expect(load.reason == .mmio && !load.write)
  let supplied = guest.cpus[0].completion.supply(0x2222_3333_4444_5555)
  #expect(supplied)
  _ = guest.run()
  let r = guest.registers()
  // R9 took the value; no other register, the stack pointer included, did.
  #expect(r[8] == 0x2222_3333_4444_5555)
  for i in 0..<15 where i != 8 { #expect(r[i] == 0x1111_0000_0000_0000 | UInt64(i)) }
  #expect(r[15] == 0x7000)
}

@Test func vmxNmiWhoseDeliveryAnExitCutShortIsEnteredUnblocked() throws {
  let guest = try Guest()
  // The processor blocked NMIs when delivery began; the exit reports the
  // NMI as not delivered.
  guest.replay.script.append { replay, _ in
    replay.stop(1)
    replay.fields[0x4408] = 1 << 31 | 2 << 8 | 2
    replay.fields[0x4824] = 8
  }
  _ = guest.run()
  _ = guest.run()
  let entry = try #require(guest.replay.entries.last)
  let blocking = try #require(guest.replay.blocking.last)
  #expect(entry.event == 1 << 31 | 2 << 8 | 2)
  #expect(blocking & 0xb == 0)
  #expect(!guest.cpus[0].failed)
}

@Test func vmxInitEndsEveryKindOfInterruptBlocking() throws {
  let guest = try Guest()
  // Preempted in the instruction after STI, inside an NMI handler.
  guest.replay.script.append { replay, _ in
    replay.fields[0x6820] = 0x202
    replay.fields[0x4824] = 1 | 8
    replay.stop(1)
  }
  _ = guest.run()
  guest.cpus[0].initialize()
  var saved = [UInt64](repeating: 0, count: 24)
  let captured = saved.withUnsafeMutableBufferPointer {
    guest.cpus[0].captureExtended(&guest.processor, bus: guest.bus, into: $0)
  }
  typealias R = X64ExtendedRegisters
  #expect(captured)
  #expect(saved[R.activity] & (R.blockedBySti | R.blockedByMovSs | R.nmiBlocked) == 0)
  _ = guest.run()
  #expect(guest.replay.blocking.last == 0)
  #expect(guest.cpus[0].flags >> 9 & 1 == 0)
}

@Test func vmxParavirtualRecordOffItsAlignmentIsRefused() throws {
  let bits: UInt8 = 40
  let clock = ParavirtualABI.x64SystemTimeMSR
  #expect(x64ParavirtualWrite(msr: clock, value: 0x3000 | 1, physicalBits: bits) != nil)
  #expect(x64ParavirtualWrite(msr: clock, value: 0x3002 | 1, physicalBits: bits) == nil)
  let guest = try Guest()
  for (msr, value) in [(UInt64(clock), UInt64(0x3002 | 1)), (UInt64(ParavirtualABI.x64WallClockMSR), 0x3002)] {
    let pc = guest.cpus[0].pc
    guest.wrmsr(msr, value)
    _ = guest.run()
    // The guest takes #GP and the instruction is not skipped.
    #expect(guest.replay.entries.last?.event == 1 << 31 | 3 << 8 | 13)
    #expect(guest.cpus[0].pc == pc)
  }
}

@Test func vmxVpidRunInstallsControlAndLeasesAStableIdentifier() throws {
  let guest = try Guest(vpid: true)
  var pool = try #require(VMXVpidPool(owner: 0))
  let outcome = guest.cpus[0].run(
    &guest.processor, bus: &guest.bus, slice: 1_000, vpidPool: &pool
  ) { guest.effects.append($0) }
  guard case .preempted = outcome else {
    Issue.record("the first VPID run did not enter and reach the slice boundary")
    return
  }
  #expect((guest.replay.fields[0x401e] ?? 0) >> 5 & 1 == 1)
  let vpid = UInt16(truncatingIfNeeded: guest.replay.fields[0x0000] ?? 0)
  #expect(vpid != 0)
  #expect(guest.cpus[0].vpidIdentifier == vpid)
  let generation = guest.cpus[0].vpidGeneration
  _ = guest.cpus[0].run(
    &guest.processor, bus: &guest.bus, slice: 1_000, vpidPool: &pool
  ) { guest.effects.append($0) }
  #expect(guest.cpus[0].vpidIdentifier == vpid)
  #expect(guest.cpus[0].vpidGeneration == generation)
  #expect(guest.cpus[0].vpidOwner == 0)
  #expect(guest.replay.vpidInvalidations.isEmpty)

  // Another CPU's pool may choose the same numeric identifier, but it is a
  // different lease. Migration must therefore replace the ownership evidence
  // rather than treating number+generation as a machine-wide token.
  var foreign = try #require(VMXVpidPool(owner: 1))
  _ = guest.cpus[0].run(
    &guest.processor, bus: &guest.bus, slice: 1_000, vpidPool: &foreign
  ) { guest.effects.append($0) }
  #expect(guest.cpus[0].vpidOwner == 1)
  _ = guest.cpus[0].run(
    &guest.processor, bus: &guest.bus, slice: 1_000, vpidPool: &pool
  ) { guest.effects.append($0) }
  #expect(guest.cpus[0].vpidOwner == 0)
  #expect(!guest.cpus[0].failed)
}

@Test func vmxVpidMachineRefusesTheNoPoolEntryPath() throws {
  let guest = try Guest(vpid: true)
  let outcome = guest.run()
  guard case .failed = outcome else {
    Issue.record("a VPID machine entered without its per-CPU allocator")
    return
  }
  #expect(guest.replay.entries.isEmpty)
  #expect(guest.cpus[0].failed)
}

@Test func vmxVpidPoolWrapInvalidatesBeforeIdentifierReuse() throws {
  var pool = try #require(VMXVpidPool(limit: 2, owner: 0))
  let firstLease = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) { true }
  guard let first = firstLease else {
    Issue.record("the fresh VPID pool could not lease")
    return
  }
  #expect(first.vpid == 1 && first.generation == 1 && !first.flushedWrap)
  // An arrival whose assignment is absent or foreign exhausts the tiny pool.
  // The reuse is gated by all-context invalidation and then moves generation.
  var invalidations = 0
  let secondLease = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) {
    invalidations += 1
    return true
  }
  guard let second = secondLease else {
    Issue.record("the wrapping VPID pool could not lease")
    return
  }
  #expect(second.vpid == 1 && second.generation == 2 && second.flushedWrap)
  #expect(invalidations == 1)
  // A same-generation lease is stable; a lease from the old generation is not.
  let retained = pool.assign(current: 1, currentGeneration: 2, currentOwner: 0) { false }
  #expect(
    retained?.vpid == second.vpid && retained?.generation == second.generation
      && retained?.owner == second.owner && retained?.flushedWrap == false)
  let replacementLease = pool.assign(current: 1, currentGeneration: 1, currentOwner: 0) { true }
  guard let replacement = replacementLease else {
    Issue.record("an old-generation VPID was not replaced")
    return
  }
  #expect(replacement.generation == 3 && replacement.vpid != 0)
}

@Test func vmxVpidPoolFailedWrapInvalidationConsumesNoIdentifier() throws {
  var pool = try #require(VMXVpidPool(limit: 2, owner: 0))
  let primed = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) { true }
  guard primed != nil else {
    Issue.record("the priming VPID allocation failed")
    return
  }
  let failedWrap = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) { false }
  #expect(failedWrap == nil)
  let generation = pool.generation
  let retriedLease = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0) { true }
  guard let retried = retriedLease else {
    Issue.record("the retried VPID wrap did not lease")
    return
  }
  #expect(pool.generation == generation + 1)
  #expect(retried.flushedWrap)
}

@Test func vmxApicvProgramsBackingAndSynchronizesHardwareDelivery() throws {
  let guest = try Guest(apicv: true)
  let page = try #require(guest.apicvPages.first)
  // VMCS installation wires the complete composition rather than exposing
  // unrelated partial acceleration bits.
  #expect(guest.replay.fields[0x4002]! & (1 << 21) != 0)
  let apicvSecondary = UInt64(1 | 1 << 4 | 1 << 8 | 1 << 9)
  #expect(guest.replay.fields[0x401e]! & apicvSecondary == apicvSecondary)
  #expect(guest.replay.fields[0x4000]! & (1 << 7) != 0)
  #expect(guest.replay.fields[0x2012] == page)
  #expect(guest.replay.fields[0x2014] == 0x1_e000)
  #expect(guest.replay.fields[0x2016] == guest.apicvDescriptors[0])
  #expect(guest.replay.fields[0x0002] == 0xe0)

  // A software-pending edge is published into the virtual-APIC page. During
  // the scripted entry hardware consumes it (clearing IRR) and marks it in
  // service; the exit boundary must move the software model exactly once.
  _ = guest.bus.access(cpu: 0) { $0.writePage(offset: 0xf0, value: 0x1ff) }
  #expect(guest.bus.access(cpu: 0) { $0.accept(vector: 0x24, levelTriggered: false) })
  guest.replay.script.append { replay, _ in
    _ = replay.writeMachine(physical: page + 0x210, width: 4, value: 0)
    _ = replay.writeMachine(physical: page + 0x110, width: 4, value: 1 << 4)
    replay.stop(1)
  }
  guard case .preempted = guest.run() else {
    Issue.record("the APICv synchronization run did not finish on a host interrupt")
    return
  }
  let apic = guest.bus.apics[0]
  #expect(apic.pending.a & (UInt64(1) << 0x24) == 0)
  #expect(apic.inService.a & (UInt64(1) << 0x24) != 0)
}

@Test func vmxApicvClaimsPostedDescriptorBeforeEntry() throws {
  let guest = try Guest(cpuCount: 1, apicv: true)
  _ = guest.bus.access(cpu: 0) { $0.writePage(offset: 0xf0, value: 0x1ff) }
  let page = try #require(guest.apicvPages.first)
  let descriptor = try #require(guest.apicvDescriptors.first)
  // Vector 0x52 is bit 18 of the descriptor's second 64-bit vector word.
  _ = guest.replay.writeMachine(physical: descriptor + 8, width: 8, value: UInt64(1) << 18)
  _ = guest.replay.writeMachine(physical: descriptor + 32, width: 1, value: 1)
  guest.replay.script.append { replay, _ in replay.stop(1) }
  guard case .preempted = guest.run() else {
    Issue.record("the posted-interrupt synchronization run did not finish")
    return
  }
  #expect(guest.bus.apics[0].pending.b & (UInt64(1) << 18) != 0)
  let descriptorVector = guest.replay.readMachine(physical: descriptor + 8, width: 8) ?? 1
  let notification = guest.replay.readMachine(physical: descriptor + 32, width: 1) ?? 1
  #expect(descriptorVector == 0 && notification == 0)
  // The claimed edge was published into the architectural IRR word hardware
  // evaluates during entry.
  let publishedRequest = guest.replay.readMachine(physical: page + 0x220, width: 4) ?? 0
  #expect(publishedRequest & (UInt64(1) << 18) != 0)
}

@Test func vmxApicvCompletedInterruptCommandSendsExactlyOnce() throws {
  let guest = try Guest(cpuCount: 2, apicv: true)
  _ = guest.bus.access(cpu: 1) { $0.writePage(offset: 0xf0, value: 0x1ff) }
  let page = try #require(guest.apicvPages.first)
  let start = guest.cpus[0].pc
  guest.replay.script.append { replay, _ in
    // Hardware committed both halves before reporting the low-half write:
    // physical destination CPU 1, fixed vector 0x55.
    _ = replay.writeMachine(physical: page + 0x310, width: 4, value: 1 << 24)
    _ = replay.writeMachine(physical: page + 0x300, width: 4, value: 0x55)
    replay.stop(56, qualification: 0x300, length: 2)
  }
  guard case .preempted = guest.run() else {
    Issue.record("the completed APIC write did not resume to the slice end")
    return
  }
  #expect(guest.effects.contains(.ipi(.interrupt(cpu: 1))))
  #expect(guest.effects.count == 1)
  // APIC-write exits are trap-like: the writing instruction was already
  // complete, so applying its side effect must not step it again.
  #expect(guest.cpus[0].pc == start)
}

@Test func vmxApicvEndOfInterruptIsTrapLikeAndSynchronizesService() throws {
  let guest = try Guest(cpuCount: 1, apicv: true)
  _ = guest.bus.access(cpu: 0) { $0.writePage(offset: 0xf0, value: 0x1ff) }
  #expect(guest.bus.access(cpu: 0) { $0.accept(vector: 0x40, levelTriggered: false) })
  var backedService = VectorSet()
  backedService.change(0x40, true)
  let movedIntoService = guest.bus.access(cpu: 0) {
    $0.synchronizeBackedDelivery(requested: VectorSet(), inService: backedService)
  }
  #expect(movedIntoService)
  let page = try #require(guest.apicvPages.first)
  let start = guest.cpus[0].pc
  guest.replay.script.append { replay, _ in
    // Vector 0x40 is bit 0 of the third strided ISR word. Virtualized EOI
    // cleared it in backing before the trap-like exit.
    _ = replay.writeMachine(physical: page + 0x120, width: 4, value: 0)
    replay.stop(45, qualification: 0x40, length: 1)
  }
  guard case .preempted = guest.run() else {
    Issue.record("the virtualized EOI did not resume to the slice end")
    return
  }
  #expect(guest.bus.apics[0].inService.b & 1 == 0)
  #expect(guest.cpus[0].pc == start)
}

@Test func vmxApicAccessExitEmulatesTheUnacceleratedRead() throws {
  let guest = try Guest(cpuCount: 2, apicv: true)
  guest.replay.apicAccessBacking = 0x1_e000
  // Flat 32-bit protected mode on CPU 1, with MOV EAX, [APIC ID] at its PC.
  let system = guest.registers(1) + 16
  system[0] = 1 | 1 << 4
  system[8] = 8 | 0xc9b << 16 | 0xffff_ffff << 32
  system[9] = 0
  guest.cpus[1].systemDirty = true
  guest.cpus[1].pc = 0x1000
  guest.replay.memory[0x1000] = 0x8b
  guest.replay.memory[0x1001] = 0x05
  let apicIdentifierAddress = UInt32(0xfee0_0020)
  for i in 0..<4 {
    guest.replay.memory[0x1002 + i] = UInt8(apicIdentifierAddress >> UInt32(8 * i) & 0xff)
  }
  guest.replay.script.append { replay, _ in
    replay.stop(44, qualification: 0x20, length: 6)
  }
  guard case .preempted = guest.run(1) else {
    Issue.record("the APIC-access read did not resume to the slice end")
    return
  }
  #expect(guest.registers(1)[0] == 1 << 24)
  #expect(guest.cpus[1].pc == 0x1006)
}

@Test func vmxVectorValidationUsesTheCoherentCpuidLayout() throws {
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
