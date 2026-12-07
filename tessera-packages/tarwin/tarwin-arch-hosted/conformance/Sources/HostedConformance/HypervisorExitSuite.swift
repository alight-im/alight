import Foundation
import Synchronization
import TarwinArchHostedHV
import TarwinArchHostedMachine
import TarwinHV

// Exact exit, timer, shootdown and interrupt-routing behavior of section
// 23.3 and section 23.4. These cases do not restate a conversion table: a
// synthetic guest executes through real stage-two memory, its stopped state
// is read only at an architectural exit, and the fixed `ExitRecord` is the
// record production `TarwinArchHostedHV` hands to its caller.

/// A small guest composition shared by the exit cases. The backing pages are
/// real memory, the program is fetched through stage two, and `run` always
/// enters through production tarwin-hv ownership composition.
final class HostedHVExitFixture: @unchecked Sendable {
  let machine: HostedMachine
  let unit: HostedVirtualizationUnit
  let vm: HostedVirtualMachine
  let cpu: HostedVirtualCPU
  let pages: HostedHVConformancePages
  let code: UInt64 = 0x10_0000
  let data: UInt64 = 0x80_0000
  let instructionBytes = UInt64(HostedGuestInstruction.byteCount)

  private init(
    machine: HostedMachine, unit: HostedVirtualizationUnit, vm: HostedVirtualMachine,
    cpu: HostedVirtualCPU, pages: HostedHVConformancePages
  ) {
    self.machine = machine
    self.unit = unit
    self.vm = vm
    self.cpu = cpu
    self.pages = pages
  }

  /// Builds a guest whose program and optional data page are already mapped
  /// through production extent admission. Nil means the hosted composition
  /// itself refused; cases report that as a machine-construction failure.
  static func make(
    machine: HostedMachine, instructions: [HostedGuestInstruction],
    architecture: GuestArchitecture = .aarch64, identifier: UInt16 = 1,
    mapData: Bool = false, creator: UInt64 = 11
  ) -> HostedHVExitFixture? {
    guard
      let unit = hostedHVUnit(machine),
      let vm = hostedHVMachine(unit, identifier: identifier, architecture: architecture)
    else { return nil }
    let pages = HostedHVConformancePages(count: 2, pageBytes: vm.space.pageBytes)
    let code: UInt64 = 0x10_0000
    let data: UInt64 = 0x80_0000
    HostedGuestInstruction.assemble(instructions, into: pages.page(0))
    guard
      vm.mapMemory(
        guest: code, host: pages.page(0), length: UInt64(pages.pageBytes),
        objectSize: UInt64(2 * pages.pageBytes), permissions: 5),
      !mapData
        || vm.mapMemory(
          guest: data, host: pages.page(1), length: UInt64(pages.pageBytes),
          objectSize: UInt64(2 * pages.pageBytes), permissions: 3),
      let cpu = vm.makeCPU(index: 0, present: false, count: 0, creator: creator),
      cpu.hardware.setProgramCounter(code)
    else { return nil }
    return HostedHVExitFixture(machine: machine, unit: unit, vm: vm, cpu: cpu, pages: pages)
  }

  /// Runs on a hosted machine CPU through the production virtual-CPU state.
  func run(on cpuIndex: Int = 0, budget: UInt64 = .max) -> Result<ExitRecord, HvError>? {
    machine.run(cpu: cpuIndex) { cpu.run(thread: 11, instructionBudget: budget) }
  }

  /// Runs and answers only the fixed architectural exit record.
  func exit(on cpuIndex: Int = 0, budget: UInt64 = .max) -> ExitRecord? {
    hostedHVExit(run(on: cpuIndex, budget: budget))
  }

  func failed(_ behavior: String, _ summary: String) -> HostedCaseOutcome {
    .failed(summary, rows: ["hypervisor-behavior\t\(behavior)\tcompleted-failed"])
  }
}

/// Independent fixed-point expectation for the hardware's guest-counter
/// multiplication. The conformance case compares the architectural guest
/// read against this arithmetic rather than reading an internal cache.
func hostedHVExpectedScaledCounter(_ counter: UInt64, multiplier: UInt64) -> UInt64 {
  let product = counter.multipliedFullWidth(by: multiplier)
  return (product.high &<< 32) | (product.low >> 32)
}

/// `hv.exit.mmio`: an unbacked guest data access exits once with its exact
/// address, direction, width, transfer register and store data; completing
/// the trapped instruction is an explicit stopped-vCPU operation.
func makeHypervisorExitMMIOCase() -> HostedCase {
  HostedCase(
    key: "hv.exit.mmio", suite: HostedSuiteName.hypervisor,
    title: "MMIO exit record and instruction completion",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    let data: UInt64 = 0x80_0000
    guard let fixture = HostedHVExitFixture.make(
      machine: machine,
      instructions: [
        .move(register: 1, value: data), .move(register: 2, value: 0x1122_3344_5566_7788),
        .store(register: 2, base: 1, offset: 0, width: 8), .shutdown,
      ])
    else { return .failed("the guest could not be built", rows: ["hypervisor-behavior\texit-mmio\tcompleted-failed"]) }

    let first = fixture.exit()
    let storePC = fixture.code + 2 * fixture.instructionBytes
    let exact = first?.reason == .mmio && first?.address == data && first?.width == 8
      && first?.write == true && first?.data == 0x1122_3344_5566_7788
      && first?.registerIndex == 2 && fixture.cpu.hardware.programCounter == storePC
    let completed = fixture.cpu.hardware.skipInstruction()
    let second = fixture.exit()
    let continuationExact = completed && second?.reason == .shutdown

    let passed = exact && continuationExact && machine.frameFaultCount == 0
    var failures: [String] = []
    if !exact { failures.append("mmio-record") }
    if !continuationExact { failures.append("completion") }
    return hostedHVOutcome(
      behavior: "exit-mmio", passed: passed,
      rows: [
        "store-record\t\(exact ? "exact" : "wrong")",
        "completion\t\(continuationExact ? "exact" : "wrong")",
      ],
      pass: "the stage-two fault became an exact MMIO record and completion resumed the guest",
      failures: failures)
  }
}

/// `hv.exit.hypercall`: an architecture hypercall traps with the fixed kind
/// and immediate, advances architecturally and can be entered again.
func makeHypervisorExitHypercallCase() -> HostedCase {
  HostedCase(
    key: "hv.exit.hypercall", suite: HostedSuiteName.hypervisor,
    title: "hypercall exit record and continuation",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    guard let fixture = HostedHVExitFixture.make(
      machine: machine, instructions: [.hypercall(0x1234), .shutdown])
    else { return .failed("the guest could not be built", rows: ["hypervisor-behavior\texit-hypercall\tcompleted-failed"]) }

    let first = fixture.exit()
    let exact = first?.reason == .hypercall && first?.hypercall?.kind == .hvc
      && first?.hypercall?.immediate == 0x1234
      && fixture.cpu.hardware.programCounter == fixture.code + fixture.instructionBytes
    let second = fixture.exit()
    let continuationExact = second?.reason == .shutdown

    let passed = exact && continuationExact && machine.frameFaultCount == 0
    var failures: [String] = []
    if !exact { failures.append("hypercall-record") }
    if !continuationExact { failures.append("continuation") }
    return hostedHVOutcome(
      behavior: "exit-hypercall", passed: passed,
      rows: [
        "hvc-record\t\(exact ? "exact" : "wrong")",
        "continuation\t\(continuationExact ? "exact" : "wrong")",
      ],
      pass: "the hypercall carried its architectural immediate and the guest continued",
      failures: failures)
  }
}

/// `hv.exit.system-register`: writes carry the source register's value and
/// reads carry the destination register index, each exactly once and in the
/// direction the instruction encoded.
func makeHypervisorExitSystemRegisterCase() -> HostedCase {
  HostedCase(
    key: "hv.exit.system-register", suite: HostedSuiteName.hypervisor,
    title: "system-register read and write exit records",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    let value: UInt64 = 0xfeed_face_cafe_beef
    guard let fixture = HostedHVExitFixture.make(
      machine: machine,
      instructions: [
        .move(register: 4, value: value), .writeSystemRegister(id: 0x1234, register: 4),
        .readSystemRegister(id: 0x1235, register: 5), .shutdown,
      ])
    else { return .failed("the guest could not be built", rows: ["hypervisor-behavior\texit-system-register\tcompleted-failed"]) }

    let write = fixture.exit()
    let writeExact = write?.reason == .systemRegister && write?.address == 0x1234
      && write?.write == true && write?.data == value && write?.registerIndex == 4
    let writeSkipped = fixture.cpu.hardware.skipInstruction()
    let read = fixture.exit()
    let readExact = writeSkipped && read?.reason == .systemRegister && read?.address == 0x1235
      && read?.write == false && read?.data == 0 && read?.registerIndex == 5
    let readSkipped = fixture.cpu.hardware.skipInstruction()
    let end = fixture.exit()
    let completionExact = readSkipped && end?.reason == .shutdown

    let passed = writeExact && readExact && completionExact && machine.frameFaultCount == 0
    var failures: [String] = []
    if !writeExact { failures.append("write-record") }
    if !readExact { failures.append("read-record") }
    if !completionExact { failures.append("completion") }
    return hostedHVOutcome(
      behavior: "exit-system-register", passed: passed,
      rows: [
        "write-record\t\(writeExact ? "exact" : "wrong")",
        "read-record\t\(readExact ? "exact" : "wrong")",
        "completion\t\(completionExact ? "exact" : "wrong")",
      ],
      pass: "system-register exits preserved direction, identifier, register and value",
      failures: failures)
  }
}

/// `hv.exit.wait`: a wait with no deliverable interrupt exits as wait, and
/// once the interrupt controller has made one pending the same instruction
/// completes in the guest.
func makeHypervisorExitWaitCase() -> HostedCase {
  HostedCase(
    key: "hv.exit.wait", suite: HostedSuiteName.hypervisor,
    title: "wait-for-interrupt exit and interrupt completion",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    guard let fixture = HostedHVExitFixture.make(
      machine: machine, instructions: [.waitForInterrupt, .shutdown])
    else { return .failed("the guest could not be built", rows: ["hypervisor-behavior\texit-wait\tcompleted-failed"]) }

    let first = fixture.exit()
    let waitExact = first?.reason == .wait
    let injected = fixture.cpu.injectArmInterrupt(33, priority: 0x80)
    let second = fixture.exit()
    let completionExact = injected && second?.reason == .shutdown
      && fixture.cpu.hardware.instructionCount == 1

    let passed = waitExact && completionExact && machine.frameFaultCount == 0
    var failures: [String] = []
    if !waitExact { failures.append("wait-record") }
    if !completionExact { failures.append("interrupt-completion") }
    return hostedHVOutcome(
      behavior: "exit-wait", passed: passed,
      rows: [
        "wait-record\t\(waitExact ? "exact" : "wrong")",
        "interrupt-completion\t\(completionExact ? "exact" : "wrong")",
      ],
      pass: "wait exited once and the pending interrupt completed the same instruction",
      failures: failures)
  }
}

/// `hv.exit.exception`: bytes that are no instruction produce an exception
/// exit at the exact guest program counter rather than an MMIO or shutdown
/// record.
func makeHypervisorExitExceptionCase() -> HostedCase {
  HostedCase(
    key: "hv.exit.exception", suite: HostedSuiteName.hypervisor,
    title: "architectural exception exit record",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    guard let fixture = HostedHVExitFixture.make(
      machine: machine, instructions: [.move(register: 1, value: 1)])
    else { return .failed("the guest could not be built", rows: ["hypervisor-behavior\texit-exception\tcompleted-failed"]) }

    let first = fixture.exit()
    let exceptionPC = fixture.code + fixture.instructionBytes
    let exact = first?.reason == .exception && first?.address == exceptionPC
      && first?.width == 0 && fixture.cpu.hardware.programCounter == exceptionPC
      && fixture.cpu.hardware.register(1) == 1

    // Replace the undefined bytes at the stopped PC with shutdown. Re-entering
    // then proves the exception was a boundary of control, not corruption of
    // the stopped vCPU or its backing memory.
    HostedGuestInstruction.assemble(
      [.shutdown], into: fixture.pages.page(0) + Int(fixture.instructionBytes))
    let second = fixture.exit()
    let continuationExact = second?.reason == .shutdown

    let passed = exact && continuationExact && machine.frameFaultCount == 0
    var failures: [String] = []
    if !exact { failures.append("exception-record") }
    if !continuationExact { failures.append("continuation") }
    return hostedHVOutcome(
      behavior: "exit-exception", passed: passed,
      rows: [
        "undefined-instruction\t\(exact ? "exact" : "wrong")",
        "continuation\t\(continuationExact ? "exact" : "wrong")",
      ],
      pass: "the undefined instruction exited as an exception at the exact program counter",
      failures: failures)
  }
}

/// `hv.exit.debug`: a breakpoint is debug evidence with the stopped program
/// counter, distinct from an exception or shutdown.
func makeHypervisorExitDebugCase() -> HostedCase {
  HostedCase(
    key: "hv.exit.debug", suite: HostedSuiteName.hypervisor,
    title: "breakpoint debug exit record",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    guard let fixture = HostedHVExitFixture.make(
      machine: machine, instructions: [.breakpoint, .shutdown])
    else { return .failed("the guest could not be built", rows: ["hypervisor-behavior\texit-debug\tcompleted-failed"]) }

    let first = fixture.exit()
    let exact = first?.reason == .debug && first?.address == fixture.code
      && fixture.cpu.hardware.programCounter == fixture.code
    let skipped = fixture.cpu.hardware.skipInstruction()
    let second = fixture.exit()
    let completionExact = skipped && second?.reason == .shutdown

    let passed = exact && completionExact && machine.frameFaultCount == 0
    var failures: [String] = []
    if !exact { failures.append("debug-record") }
    if !completionExact { failures.append("completion") }
    return hostedHVOutcome(
      behavior: "exit-debug", passed: passed,
      rows: [
        "breakpoint-record\t\(exact ? "exact" : "wrong")",
        "completion\t\(completionExact ? "exact" : "wrong")",
      ],
      pass: "the breakpoint became a debug exit at the exact stopped program counter",
      failures: failures)
  }
}

/// `hv.exit.shutdown-reset`: shutdown and reset are separate terminal exit
/// reasons, neither collapsed into a generic cancellation nor into each
/// other.
func makeHypervisorExitShutdownResetCase() -> HostedCase {
  HostedCase(
    key: "hv.exit.shutdown-reset", suite: HostedSuiteName.hypervisor,
    title: "distinct shutdown and reset exit records",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    guard let fixture = HostedHVExitFixture.make(
      machine: machine, instructions: [.reset, .shutdown])
    else { return .failed("the guest could not be built", rows: ["hypervisor-behavior\texit-shutdown-reset\tcompleted-failed"]) }

    let first = fixture.exit()
    let resetExact = first?.reason == .reset
    let skipped = fixture.cpu.hardware.skipInstruction()
    let second = fixture.exit()
    let shutdownExact = skipped && second?.reason == .shutdown

    let passed = resetExact && shutdownExact && machine.frameFaultCount == 0
    var failures: [String] = []
    if !resetExact { failures.append("reset-record") }
    if !shutdownExact { failures.append("shutdown-record") }
    return hostedHVOutcome(
      behavior: "exit-shutdown-reset", passed: passed,
      rows: [
        "reset-record\t\(resetExact ? "exact" : "wrong")",
        "shutdown-record\t\(shutdownExact ? "exact" : "wrong")",
      ],
      pass: "reset and shutdown reached the fixed ABI as distinct terminal reasons",
      failures: failures)
  }
}

/// `hv.exit.port-io`: x64 port output carries the port, width and low data
/// bits; input is completed by the stopped-vCPU register bank and skipped
/// instruction, with no fake memory access.
func makeHypervisorExitPortIOCase() -> HostedCase {
  HostedCase(
    key: "hv.exit.port-io", suite: HostedSuiteName.hypervisor,
    title: "x64 port input and output exit records",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    guard let fixture = HostedHVExitFixture.make(
      machine: machine,
      instructions: [
        .move(register: 3, value: 0x1_abcd), .writePort(port: 0x3f8, register: 3, width: 2),
        .readPort(port: 0x3f9, register: 4, width: 1), .shutdown,
      ], architecture: .x64)
    else { return .failed("the x64 guest could not be built", rows: ["hypervisor-behavior\texit-port-io\tcompleted-failed"]) }

    let output = fixture.exit()
    let outputExact = output?.reason == .portIo && output?.write == true
      && output?.address == 0x3f8 && output?.width == 2 && output?.data == 0xabcd
      && output?.portIO?.port == 0x3f8 && output?.portIO?.width == 2
      && output?.portIO?.input == false && output?.portIO?.data == 0xabcd
    let outputSkipped = fixture.cpu.hardware.skipInstruction()
    let input = fixture.exit()
    let inputExact = outputSkipped && input?.reason == .portIo && input?.write == false
      && input?.address == 0x3f9 && input?.width == 1 && input?.data == 0
      && input?.portIO?.input == true && input?.portIO?.width == 1
    let supplied = fixture.cpu.hardware.setRegister(4, 0x5a)
    let inputSkipped = fixture.cpu.hardware.skipInstruction()
    let end = fixture.exit()
    let inputCompletionExact = supplied && inputSkipped && end?.reason == .shutdown
      && fixture.cpu.hardware.register(4) == 0x5a

    let passed = outputExact && inputExact && inputCompletionExact && machine.frameFaultCount == 0
    var failures: [String] = []
    if !outputExact { failures.append("output-record") }
    if !inputExact { failures.append("input-record") }
    if !inputCompletionExact { failures.append("input-completion") }
    return hostedHVOutcome(
      behavior: "exit-port-io", passed: passed,
      rows: [
        "output-record\t\(outputExact ? "exact" : "wrong")",
        "input-record\t\(inputExact ? "exact" : "wrong")",
        "input-completion\t\(inputCompletionExact ? "exact" : "wrong")",
      ],
      pass: "x64 port I/O preserved direction, port, width, data and input completion",
      failures: failures)
  }
}

/// `hv.timer-offset`: the architectural guest counter is the machine counter
/// less the stopped-vCPU offset. Advancing only the machine counter moves
/// the guest reading by exactly the same delta, and changing the offset
/// while stopped moves only the base.
func makeHypervisorTimerOffsetCase() -> HostedCase {
  HostedCase(
    key: "hv.timer-offset", suite: HostedSuiteName.hypervisor,
    title: "guest architectural timer offset",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    guard let fixture = HostedHVExitFixture.make(
      machine: machine, instructions: [.readCounter(register: 1), .shutdown])
    else { return .failed("the timer guest could not be built", rows: ["hypervisor-behavior\ttimer-offset\tcompleted-failed"]) }

    let initialHost = machine.counter()
    let offsetSet = fixture.cpu.hardware.setCounterOffset(200)
    let first = fixture.exit()
    let firstRead = fixture.cpu.hardware.register(1)
    let firstExact = offsetSet && first?.reason == .shutdown && firstRead == initialHost &- 200

    let advanced = machine.advanceCounter(by: 100)
    let reprogrammed = fixture.cpu.hardware.setProgramCounter(fixture.code)
    let second = fixture.exit()
    let secondRead = fixture.cpu.hardware.register(1)
    let advancedExact = advanced && reprogrammed && second?.reason == .shutdown
      && secondRead == initialHost &+ 100 &- 200

    let offsetChanged = fixture.cpu.hardware.setCounterOffset(50)
      && fixture.cpu.hardware.setProgramCounter(fixture.code)
    let third = fixture.exit()
    let thirdRead = fixture.cpu.hardware.register(1)
    let offsetExact = offsetChanged && third?.reason == .shutdown
      && thirdRead == initialHost &+ 100 &- 50

    let passed = firstExact && advancedExact && offsetExact && machine.frameFaultCount == 0
    var failures: [String] = []
    if !firstExact { failures.append("initial-offset") }
    if !advancedExact { failures.append("counter-advance") }
    if !offsetExact { failures.append("offset-change") }
    return hostedHVOutcome(
      behavior: "timer-offset", passed: passed,
      rows: [
        "initial-offset\t\(firstExact ? "exact" : "wrong")",
        "counter-advance\t\(advancedExact ? "exact" : "wrong")",
        "offset-change\t\(offsetExact ? "exact" : "wrong")",
      ],
      pass: "guest counter reads followed exact wrapping offset arithmetic",
      failures: failures)
  }
}

/// `hv.tsc-offset-scale`: x64 TSC scaling is fixed-point multiplication of
/// the machine counter before the architectural offset, including the
/// fractional low bits, and can be reprogrammed only while the vCPU is
/// stopped.
func makeHypervisorTscOffsetScaleCase() -> HostedCase {
  HostedCase(
    key: "hv.tsc-offset-scale", suite: HostedSuiteName.hypervisor,
    title: "x64 TSC offset and fixed-point scaling",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    guard let fixture = HostedHVExitFixture.make(
      machine: machine,
      instructions: [.readCounter(register: 1), .shutdown], architecture: .x64)
    else { return .failed("the x64 timer guest could not be built", rows: ["hypervisor-behavior\ttsc-offset-scale\tcompleted-failed"]) }

    let host = machine.counter()
    let multiplier = HostedVirtualizationUnit.guestCounterScaleOne + HostedVirtualizationUnit.guestCounterScaleOne / 2
    let scaled = hostedHVExpectedScaledCounter(host, multiplier: multiplier)
    let programmed = fixture.unit.setCounterScaling(fixture.cpu.hardware, multiplier: multiplier)
      && fixture.cpu.hardware.setCounterOffset(100)
    let first = fixture.exit()
    let firstRead = fixture.cpu.hardware.register(1)
    let scaleExact = programmed && first?.reason == .shutdown && firstRead == scaled &- 100
      && fixture.cpu.hardware.counterScaling == multiplier

    let advanced = machine.advanceCounter(by: 40)
    let scaledAfter = hostedHVExpectedScaledCounter(host + 40, multiplier: multiplier)
    let reentered = fixture.cpu.hardware.setProgramCounter(fixture.code)
    let second = fixture.exit()
    let secondRead = fixture.cpu.hardware.register(1)
    let advanceExact = advanced && reentered && second?.reason == .shutdown
      && secondRead == scaledAfter &- 100

    let zeroRefused = !fixture.unit.setCounterScaling(fixture.cpu.hardware, multiplier: 0)
    let passed = scaleExact && advanceExact && zeroRefused && machine.frameFaultCount == 0
    var failures: [String] = []
    if !scaleExact { failures.append("scaled-read") }
    if !advanceExact { failures.append("scaled-advance") }
    if !zeroRefused { failures.append("zero-scale") }
    return hostedHVOutcome(
      behavior: "tsc-offset-scale", passed: passed,
      rows: [
        "scaled-read\t\(scaleExact ? "exact" : "wrong")",
        "scaled-advance\t\(advanceExact ? "exact" : "wrong")",
        "zero-scale\t\(zeroRefused ? "refused" : "accepted")",
      ],
      pass: "x64 guest time followed fixed-point scaling before its exact offset",
      failures: failures)
  }
}

/// `hv.remote-shootdown`: a translation cached on one hosted CPU cannot
/// survive an unmap initiated on another. The first run primes only CPU 0's
/// stage-two cache, CPU 1 retires the extent through production mapping
/// lifecycle, and CPU 0's next read faults instead of using stale memory.
func makeHypervisorRemoteShootdownCase() -> HostedCase {
  HostedCase(
    key: "hv.remote-shootdown", suite: HostedSuiteName.hypervisor,
    title: "remote stage-two translation shootdown",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    guard let fixture = HostedHVExitFixture.make(
      machine: machine,
      instructions: [
        .move(register: 1, value: 0x80_0000), .load(register: 2, base: 1, offset: 0, width: 8),
        .shutdown,
      ], mapData: true)
    else { return .failed("the shootdown guest could not be built", rows: ["hypervisor-behavior\tremote-shootdown\tcompleted-failed"]) }
    fixture.pages.page(1).storeBytes(of: UInt64(0x777), as: UInt64.self)

    let primedRun = fixture.exit(on: 0)
    let primed = primedRun?.reason == .shutdown && fixture.cpu.hardware.register(2) == 0x777
    let reprogrammed = fixture.cpu.hardware.setProgramCounter(fixture.code)
    let unmapped = Atomic<UInt64>(0)
    let worker = machine.start(cpu: 1) {
      if fixture.vm.unmapMemory(guest: fixture.data, length: UInt64(fixture.pages.pageBytes)) {
        unmapped.store(1, ordering: .releasing)
      }
    }
    worker?.join()
    let remoteRetired = worker != nil && unmapped.load(ordering: .acquiring) == 1

    let after = fixture.exit(on: 0)
    let faultExact = reprogrammed && remoteRetired && after?.reason == .mmio
      && after?.write == false && after?.address == fixture.data && after?.width == 8
      && after?.registerIndex == 2

    let passed = primed && faultExact && machine.frameFaultCount == 0
    var failures: [String] = []
    if !primed { failures.append("prime-cache") }
    if !remoteRetired { failures.append("remote-unmap") }
    if !faultExact { failures.append("stale-translation") }
    return hostedHVOutcome(
      behavior: "remote-shootdown", passed: passed,
      rows: [
        "prime-cache\t\(primed ? "exact" : "wrong")",
        "remote-unmap\t\(remoteRetired ? "exact" : "wrong")",
        "stale-translation\t\(faultExact ? "refused" : "used")",
      ],
      pass: "an unmap on another host CPU invalidated the running CPU's cached translation",
      failures: failures)
  }
}

/// `hv.interrupt-routing`: a message vector remapped to a guest interrupt
/// file is posted there rather than to the host, enters the guest through
/// its vector, is acknowledged without a host exit, and remains exact when
/// the interrupt file reports direct delivery.
func makeHypervisorInterruptRoutingCase() -> HostedCase {
  HostedCase(
    key: "hv.interrupt-routing", suite: HostedSuiteName.hypervisor,
    title: "message interrupt routing into a guest file",
    cpuCount: 1, lineCount: 1, messageVectorCount: 2
  ) { context in
    let machine = context.machine
    let code: UInt64 = 0x10_0000
    let size = UInt64(HostedGuestInstruction.byteCount)
    let handler = code + 4 * size
    guard let fixture = HostedHVExitFixture.make(
      machine: machine,
      instructions: [
        .setInterruptVector(handler), .unmaskInterrupts, .waitForInterrupt, .shutdown,
        .acknowledgeInterrupt(register: 2), .endInterrupt(register: 2), .returnFromInterrupt,
      ])
    else { return .failed("the routed guest could not be built", rows: ["hypervisor-behavior\tinterrupt-routing\tcompleted-failed"]) }
    guard
      let file = fixture.vm.makeInterruptFile(interruptCount: 128),
      fixture.cpu.attachInterruptFile(file),
      let vectors = machine.allocateMessageVectors(slot: 9, count: 1, target: 0),
      let vector = vectors.first
    else { return fixture.failed("interrupt-routing", "the interrupt route could not be built") }

    let routed = machine.routeMessageVector(slot: 9, vector, toGuest: file, interrupt: 37)
    let signalled = machine.signalMessage(from: 9, vector: vector)
    let target = machine.messageVectorGuestTarget(vector)
    let targetExact = target?.file === file && target?.interrupt == 37
    let blockedBefore = machine.blockedMessageCount

    let first = fixture.exit()
    let directExact = routed && signalled && targetExact && first?.reason == .wait
      && file.directDeliveryCount == 1 && file.pendingCount == 0
      && fixture.cpu.hardware.register(2) == 37
      && machine.blockedMessageCount == blockedBefore

    // Wrong-slot signalling is blocked by the remapper even while the vector
    // is guest-routed; routing back to the host removes the guest target.
    let wrongBlocked = machine.signalMessage(from: 10, vector: vector) == false
      && machine.blockedMessageCount == blockedBefore + 1
    let hostRouted = machine.routeMessageVector(slot: 9, vector, to: 0)
      && machine.messageVectorGuestTarget(vector) == nil
      && machine.messageVectorTarget(vector) == 0

    let passed = directExact && wrongBlocked && hostRouted && machine.frameFaultCount == 0
    var failures: [String] = []
    if !directExact { failures.append("direct-delivery") }
    if !wrongBlocked { failures.append("wrong-slot") }
    if !hostRouted { failures.append("host-reroute") }
    return hostedHVOutcome(
      behavior: "interrupt-routing", passed: passed,
      rows: [
        "direct-delivery\t\(directExact ? "exact" : "wrong")",
        "wrong-slot\t\(wrongBlocked ? "blocked" : "delivered")",
        "host-reroute\t\(hostRouted ? "exact" : "wrong")",
      ],
      pass: "a remapped message entered the guest file directly and wrong ownership was blocked",
      failures: failures)
  }
}
