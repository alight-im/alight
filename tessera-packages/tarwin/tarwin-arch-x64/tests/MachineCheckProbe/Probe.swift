// A small kernel that takes machine checks on an x64 CPU (Tarwin section
// 18.5; decision AX-059), on QEMU, whose monitor injects the errors
// `run.sh` names after each stage the probe announces.
//
// One CPU, the package's exception path taking vector 18 on its own stack.
// The probe checks that:
//
// - enabling reporting turns on every bank and then CR4.MCE, and a CPU with
//   no corrected-error interrupt leaves its banks to the poll;
// - stage 1, a corrected memory error: the poll reads the record with its
//   page, the disposition counts it, a second one at the threshold retires
//   the page, and acknowledging empties the bank;
// - stage 2, an uncorrected error found by the scrubber in a user page: the
//   exception arrives, the record retires the page and terminates its
//   mappings, the interrupted kernel resumes where it was, and the
//   in-progress bit is clear afterwards;
// - stage 3, damaged data consumed: in the kernel outside a user copy the
//   outcome is a panic, at a user-copy access it is that access's fixup,
//   and from user mode it is the end of the interrupted thread;
// - stage 4, processor context corrupt: a panic whatever the page.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchX64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_absent") func reportAbsent()
@_extern(c, "probe_stage") func announce(_ stage: UInt64)
@_extern(c, "probe_unexpected") func reportUnexpected(_ vector: UInt64, _ rip: UInt64)
@_extern(c, "probe_vector_stubs_address") func vectorStubsAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_stack_top") func stackTop() -> UInt64
@_extern(c, "probe_gdt_address") func gdtAddress() -> UInt64
@_extern(c, "probe_tss_address") func tssAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_pointer_address") func pointerAddress() -> UInt64

/// The bank and the page `run.sh` injects into.
let bank: UInt8 = 3
let page: UInt64 = 0x1234_5000

// Invariant: `address` is an 8-byte-aligned block Boot.S reserves and
// `offset` a word offset inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

// Invariant: Boot.S reserves `count` writable bytes at `address`.
func bytes(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer {
  unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt(address)), count: count)
}

// One CPU runs this image; the handler is the only other writer, and the
// main path reads these only after `taken` moved.
nonisolated(unsafe) var configuration: X64MachineCheckConfiguration? = nil
nonisolated(unsafe) var taken: UInt64 = 0
nonisolated(unsafe) var handlerFailure: UInt64 = 0
nonisolated(unsafe) var lastGlobal = X64MachineCheckGlobalStatus(rawValue: 0)
nonisolated(unsafe) var lastDisposition = X64MachineCheckDisposition.leave
nonisolated(unsafe) var lastOutcome = X64MachineCheckOutcome.resume
nonisolated(unsafe) var lastAtCopy = X64MachineCheckOutcome.resume
nonisolated(unsafe) var lastFromUser = X64MachineCheckOutcome.resume
nonisolated(unsafe) var lastRecords: UInt64 = 0

/// What a kernel's vector 18 handler does with the package's pieces: read
/// the global status, walk the banks, act on and acknowledge each record
/// that is this path's, decide the outcome, allow the next machine check.
func machineCheck(_ frame: UInt64) {
  guard let configuration else { fail(0x60) }
  var registers = X64LocalMachineCheckRegisters()
  var event = X64MachineCheckEvent(fromUser: false, registers: &registers)
  var user = X64MachineCheckEvent(fromUser: true, registers: &registers)
  lastGlobal = event.global
  lastRecords = 0
  var index: UInt8 = 0
  while index < configuration.bankCount {
    if let record = x64ReadMachineCheckBank(index, configuration, registers: &registers) {
      let disposition = x64MachineCheckDisposition(
        record, path: event.path, configuration, ownership: .userOnly,
        correctedErrorCount: 0, retirementThreshold: 2)
      event.note(disposition)
      user.note(disposition)
      if disposition != .leave {
        lastRecords &+= 1
        lastDisposition = disposition
        if index != bank { handlerFailure = 0x61 }
        if !x64AcknowledgeMachineCheck(record, configuration, registers: &registers) {
          handlerFailure = 0x62
        }
      }
    }
    index &+= 1
  }
  let rip = load(frame, X64TrapLayout.rip)
  lastOutcome = event.outcome(instructionPointer: rip, copyFaults: .empty)
  // The same event had the interrupted instruction been a user-copy
  // access, and had the interrupted program been a user thread.
  lastAtCopy = event.outcome(
    instructionPointer: rip,
    copyFaults: X64ExpectedUserCopyFaults(load8Access: rip, load8Fixup: rip &+ 0x40))
  lastFromUser = user.outcome(instructionPointer: rip, copyFaults: .empty)
  if lastAtCopy == .copyFixup(rip &+ 0x40) { lastAtCopy = .copyFixup(1) }
  event.finish(registers: &registers)
  taken &+= 1
}

@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  let disposition = x64ExceptionDisposition(
    vector: vector, errorCode: 0, instructionPointer: load(frame, X64TrapLayout.rip),
    fromUser: false, copyFaults: .empty)
  guard disposition == .machineCheck else {
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }
  machineCheck(frame)
}

@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x2f) }

/// Wait for the monitor's injection: `run.sh` bounds the wait.
func waitUntil(_ done: () -> Bool) {
  while !done() { x64SpinPause() }
}

/// The poll's read of the probe's bank.
func polled(_ registers: inout X64LocalMachineCheckRegisters) -> X64MachineCheckRecord? {
  guard let configuration else { return nil }
  return x64ReadMachineCheckBank(bank, configuration, registers: &registers)
}

@_cdecl("probe_main")
func main() -> UInt64 {
  // This CPU's control block, descriptor tables and interrupt entry.
  let perCPU = perCPUAddress()
  let tss = tssAddress()
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU)), count: 16)
  guard
    unsafe initializeX64PerCPUControlBlock(
      words, exceptionStackTop: exceptionStackTop(), syscallStackTop: stackTop(),
      speculation: .none),
    x64InstallPerCPUBase(perCPU, bytes: 128)
  else { return 0x01 }
  let exceptionTop = exceptionStackTop()
  guard
    x64WriteTSS(
      into: bytes(tss, 104), rsp0: stackTop(),
      ist: (
        exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop,
        exceptionTop
      )),
    x64WriteGDT(into: bytes(gdtAddress(), X64GDTLayout.byteCount), tssBase: tss)
  else { return 0x02 }
  let pointer = pointerAddress()
  // The pseudo-descriptor LGDT reads: a 16-bit limit, then the base.
  unsafe bytes(pointer, 10).storeBytes(
    of: UInt16(X64GDTLayout.byteCount - 1), toByteOffset: 0, as: UInt16.self)
  unsafe bytes(pointer, 10).storeBytes(of: gdtAddress(), toByteOffset: 2, as: UInt64.self)
  guard
    unsafe x64InstallSegmentation(
      gdtPointer: UnsafeRawBufferPointer(bytes(pointer, 10)),
      tssSelector: X64GDTLayout.tssSelector)
  else { return 0x03 }
  // Reloading GS with a selector cleared its base.
  guard x64InstallPerCPUBase(perCPU, bytes: 128) else { return 0x03 }
  let idt = idtAddress()
  for vector in 0..<256 {
    guard
      let gate = X64InterruptDescriptor(offset: vectorStubsAddress() + UInt64(vector) * 16)
    else { return 0x04 }
    store(idt, vector * 16, gate.low)
    store(idt, vector * 16 + 8, gate.high)
  }
  guard x64WriteIDTPointer(into: bytes(pointer, 10), base: idt, entries: 256),
    unsafe x64InstallIDT(pointer: UnsafeRawBufferPointer(bytes(pointer, 10))),
    unsafe x64PublishThreadStack(
      top: stackTop(), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tss))!)
  else { return 0x05 }


  // The machine-check architecture the probe drives: Intel's records with
  // software error recovery. Another processor model cannot run it.
  var leaf = (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
  // Invariant: the tuple is four contiguous aligned UInt32 on this frame.
  withUnsafeMutableBytes(of: &leaf) { raw in
    _ = unsafe x64ReadCPUID(leaf: 0, subleaf: 0, into: raw.bindMemory(to: UInt32.self))
  }
  let intel = leaf.1 == 0x756e_6547 && leaf.3 == 0x4965_6e69 && leaf.2 == 0x6c65_746e
  withUnsafeMutableBytes(of: &leaf) { raw in
    _ = unsafe x64ReadCPUID(leaf: 1, subleaf: 0, into: raw.bindMemory(to: UInt32.self))
  }
  let features = leaf.3
  withUnsafeMutableBytes(of: &leaf) { raw in
    _ = unsafe x64ReadCPUID(leaf: 0x8000_0008, subleaf: 0, into: raw.bindMemory(to: UInt32.self))
  }
  let physicalBits = UInt8(truncatingIfNeeded: leaf.0)
  guard intel, features & (1 << 7) != 0, features & (1 << 14) != 0 else {
    reportAbsent()
    while true {}
  }
  var registers = X64LocalMachineCheckRegisters()
  let capabilities = X64MachineCheckCapabilities(
    rawValue: registers.readMSR(X64MachineCheckMSR.capabilities))
  guard capabilities.hasSoftwareRecovery, capabilities.bankCount > bank else {
    reportAbsent()
    while true {}
  }
  guard
    let found = X64MachineCheckConfiguration(
      cpuid1EDX: features, capabilities: capabilities.rawValue, vendor: .intel,
      physicalBits: physicalBits, amdMemoryBanks: 0)
  else { return 0x10 }
  configuration = found

  // Enabling: an unusable vector is refused with nothing changed; then
  // every bank reports and the exception is allowed.
  guard x64ReadControl4() & (1 << 6) == 0 else { return 0x11 }
  guard x64EnableMachineChecks(found, correctedInterruptVector: 18, registers: &registers) == nil,
    x64ReadControl4() & (1 << 6) == 0
  else { return 0x12 }
  guard
    let enabled = x64EnableMachineChecks(
      found, correctedInterruptVector: capabilities.hasCorrectedInterrupt ? 0x52 : nil,
      registers: &registers)
  else { return 0x13 }
  guard x64ReadControl4() & (1 << 6) != 0, !enabled.localMachineChecks,
    capabilities.hasCorrectedInterrupt || enabled.correctedInterruptBanks == 0,
    registers.readMSR(X64MachineCheckMSR.control(bank: bank)) == .max,
    polled(&registers) == nil
  else { return 0x14 }

  // Stage 1: a corrected memory error. No exception; the poll finds it.
  announce(1)
  waitUntil { polled(&registers) != nil }
  guard let corrected = polled(&registers), taken == 0 else { return 0x20 }
  guard corrected.physicalPage(found) == page, !corrected.status.uncorrected else { return 0x21 }
  // A machine check would leave this record to the poll.
  guard
    x64MachineCheckDisposition(
      corrected, path: .exception(X64MachineCheckGlobalStatus(rawValue: 5)), found,
      ownership: .userOnly, correctedErrorCount: 0, retirementThreshold: 2) == .leave
  else { return 0x22 }
  guard
    case .memory(let first, consumed: false) = x64MachineCheckDisposition(
      corrected, path: .poll, found, ownership: .userOnly, correctedErrorCount: 0,
      retirementThreshold: 2),
    first.physicalPage == page, first.countCorrected, !first.retirePage,
    !first.terminateUserMappings, !first.panic
  else { return 0x23 }
  guard
    case .memory(let second, consumed: false) = x64MachineCheckDisposition(
      corrected, path: .poll, found, ownership: .kernel, correctedErrorCount: 1,
      retirementThreshold: 2),
    second.countCorrected, second.retirePage, !second.terminateUserMappings, !second.panic
  else { return 0x24 }
  guard x64AcknowledgeMachineCheck(corrected, found, registers: &registers),
    polled(&registers) == nil,
    !x64AcknowledgeMachineCheck(corrected, found, registers: &registers)
  else { return 0x25 }

  // Stage 2: the scrubber found an uncorrected error in a user page. The
  // exception is taken here, in the kernel, which did not use the data.
  announce(2)
  waitUntil { taken == 1 }
  guard handlerFailure == 0 else { return handlerFailure }
  guard lastGlobal.inProgress, lastGlobal.restartValid, !lastGlobal.errorPointerValid,
    lastRecords == 1
  else { return 0x30 }
  guard case .memory(let scrubbed, consumed: false) = lastDisposition,
    scrubbed.physicalPage == page, scrubbed.retirePage, scrubbed.terminateUserMappings,
    !scrubbed.panic, !scrubbed.countCorrected
  else { return 0x31 }
  guard lastOutcome == .resume, lastAtCopy == .resume, lastFromUser == .resume else { return 0x32 }
  guard registers.readMSR(X64MachineCheckMSR.globalStatus) == 0, polled(&registers) == nil
  else { return 0x33 }

  // Stage 3: the interrupted program loaded the damaged data.
  announce(3)
  waitUntil { taken == 2 }
  guard handlerFailure == 0 else { return handlerFailure }
  guard lastGlobal.inProgress, lastGlobal.restartValid, lastGlobal.errorPointerValid,
    lastRecords == 1
  else { return 0x40 }
  guard case .memory(let loaded, consumed: true) = lastDisposition,
    loaded.physicalPage == page, loaded.retirePage, loaded.terminateUserMappings, !loaded.panic
  else { return 0x41 }
  guard lastOutcome == .panic, lastAtCopy == .copyFixup(1),
    lastFromUser == .terminateInterruptedThread
  else { return 0x42 }
  guard registers.readMSR(X64MachineCheckMSR.globalStatus) == 0, polled(&registers) == nil
  else { return 0x43 }

  // Stage 4: the processor's own state is damaged.
  announce(4)
  waitUntil { taken == 3 }
  guard handlerFailure == 0 else { return handlerFailure }
  guard lastGlobal.inProgress, !lastGlobal.restartValid, lastRecords == 1,
    lastDisposition == .fatal
  else { return 0x50 }
  guard lastOutcome == .panic, lastAtCopy == .panic, lastFromUser == .panic else { return 0x51 }
  guard registers.readMSR(X64MachineCheckMSR.globalStatus) == 0 else { return 0x52 }

  guard load(perCPU, X64PerCPULayout.exceptionNesting) == 0 else { return 0x53 }
  return 0
}
