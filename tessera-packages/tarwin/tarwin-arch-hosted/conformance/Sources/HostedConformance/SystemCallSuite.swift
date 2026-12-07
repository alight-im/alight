import TarwinABI
import TarwinArchHostedMachine
import TarwinArchHostedSyscall
import TarwinSyscall

// The System calls suite's dispatcher case (Tarwin.md section 34.1, second
// row; sections 8.1-8.3 and Appendix A.3). It drives TarwinSyscall's
// production dispatcher, its hosted machine entry and the hardware
// architecture trap bodies on the hosted machine: LibTessera origin
// enforcement, assigned-number and signature refusals, register and
// memory-tail argument gathering, observer pairing, process-exit stack
// handoff and result register discipline on the hosted row and all three
// hardware ISAs.

let hostedLibraryCode: Range<UInt64> = 0x1000..<0x2000
let hostedUserRange: Range<UInt64> = 0x4000..<0x8000

struct HostedCallProvider: CallProvider {
  var counts: [UInt64: UInt32]
  var memory: [UInt64: UInt64]
  var copyFailures: Set<UInt64> = []
  var copies: [(number: UInt64, address: UInt64, words: Int)] = []
  var invocations: [(number: UInt64, words: [UInt64])] = []

  func argumentCount(for number: UInt64) -> UInt32? {
    counts[number]
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    copyWords(address: address, into: destination)
  }

  mutating func copyUserWords(
    number: UInt64, from address: UInt64,
    into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    copies.append((number, address, destination.count))
    guard !copyFailures.contains(number) else { return false }
    return copyWords(address: address, into: destination)
  }

  private func copyWords(
    address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    for index in destination.indices {
      guard let word = memory[address + UInt64(index * 8)] else { return false }
      destination[index] = word
    }
    return true
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invocations.append((number, Array(words)))
    return CallResult(status: 0, detail: 11, first: 22, second: 33)
  }
}

private struct HostedCallObserver: CallObserver {
  var entries: [(number: UInt64, words: [UInt64])] = []
  var exits: [(number: UInt64, words: [UInt64], result: CallResult)] = []

  mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {
    entries.append((number, Array(words)))
  }

  mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
  ) {
    exits.append((number, Array(words), result))
  }
}

/// Mutable provider and observer state behind the machine's `@Sendable`
/// exception handler. The conformance runner executes one case and one CPU
/// entry at a time; the box only crosses the handler boundary, it does not
/// introduce shared concurrent ownership.
private final class HostedMachineCallState: @unchecked Sendable {
  var provider: HostedCallProvider
  var observer = HostedCallObserver()
  var outcome: DispatchResult?

  init(provider: HostedCallProvider) {
    self.provider = provider
  }
}

func syscallScratch(_ count: Int = 8) -> UnsafeMutableBufferPointer<UInt64> {
  let buffer = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
  buffer.initialize(repeating: 0)
  return buffer
}

func releaseSyscallScratch(_ buffer: UnsafeMutableBufferPointer<UInt64>) {
  buffer.deinitialize()
  buffer.deallocate()
}

/// A valid register-carried call gathers exactly the signature's words,
/// reports entry and exit in order and returns the provider's four result
/// words unchanged.
private func syscallValidRegisterCallHolds() -> Bool {
  var provider = HostedCallProvider(
    counts: [TarwinCall.timeRead: 2], memory: [:])
  var observer = HostedCallObserver()
  let storage = syscallScratch()
  defer { releaseSyscallScratch(storage) }
  let outcome = dispatchCall(
    isa: .x64, savedPC: 0x1102, libraryCode: hostedLibraryCode,
    userRange: hostedUserRange, number: TarwinCall.timeRead,
    registers: CallRegisters(111, 222), scratch: storage,
    provider: &provider, observer: &observer)
  guard case .returned(let result) = outcome else { return false }
  return result.status == 0 && result.detail == 11 && result.first == 22
    && result.second == 33 && provider.invocations.count == 1
    && provider.invocations[0].number == TarwinCall.timeRead
    && provider.invocations[0].words == [111, 222]
    && observer.entries.count == 1 && observer.exits.count == 1
    && observer.entries[0].words == [111, 222]
    && observer.exits[0].result.detail == 11
}

/// Instructions outside the verified LibTessera text are never system calls:
/// no number lookup, argument copy or observer report happens, and the trap
/// path is told to terminate the process.
private func syscallOriginGateHolds() -> Bool {
  var provider = HostedCallProvider(counts: [TarwinCall.timeRead: 0], memory: [:])
  var observer = HostedCallObserver()
  let storage = syscallScratch()
  defer { releaseSyscallScratch(storage) }
  for savedPC in [UInt64(1), 0x1001, 0x2001, 0x3002] {
    let outcome = dispatchCall(
      isa: .x64, savedPC: savedPC, libraryCode: hostedLibraryCode,
      userRange: hostedUserRange, number: TarwinCall.timeRead,
      registers: CallRegisters(), scratch: storage,
      provider: &provider, observer: &observer)
    guard case .terminateBadOrigin = outcome else { return false }
  }
  return provider.invocations.isEmpty && provider.copies.isEmpty
    && observer.entries.isEmpty && observer.exits.isEmpty
}

/// Refusals before a handler are exact: unassigned numbers are invalid-call,
/// an assigned number with no signature is unimplemented, and scratch too
/// small for a declared signature is refused before user memory is touched.
private func syscallPreHandlerRefusalsHold() -> Bool {
  var provider = HostedCallProvider(counts: [TarwinCall.timeRead: 8], memory: [:])
  var observer = HostedCallObserver()
  let storage = syscallScratch(2)
  defer { releaseSyscallScratch(storage) }

  let unassigned = dispatchCall(
    isa: .x64, savedPC: 0x1102, libraryCode: hostedLibraryCode,
    userRange: hostedUserRange, number: 136,
    registers: CallRegisters(), scratch: storage,
    provider: &provider, observer: &observer)
  guard case .returned(let invalid) = unassigned,
    invalid.status == syscallStatus(1, 1)
  else { return false }

  let unsupported = dispatchCall(
    isa: .x64, savedPC: 0x1102, libraryCode: hostedLibraryCode,
    userRange: hostedUserRange, number: TarwinCall.channelRead,
    registers: CallRegisters(), scratch: storage,
    provider: &provider, observer: &observer)
  guard case .returned(let missing) = unsupported,
    missing.status == syscallStatus(10, 1)
  else { return false }

  let smallScratch = dispatchCall(
    isa: .x64, savedPC: 0x1102, libraryCode: hostedLibraryCode,
    userRange: hostedUserRange, number: TarwinCall.timeRead,
    registers: CallRegisters(), scratch: storage,
    provider: &provider, observer: &observer)
  guard case .returned(let scratchRefusal) = smallScratch,
    scratchRefusal.status == syscallStatus(90, 1)
  else { return false }

  return provider.invocations.isEmpty && provider.copies.isEmpty
    && observer.entries.count == 3 && observer.exits.count == 3
    && observer.entries.allSatisfy { $0.words.isEmpty }
}

/// x64's five register argument slots are followed by the user-memory tail
/// pointer in the sixth. The copy is exact and aligned in the user range; a
/// bad tail consumes nothing beyond the register words and never reaches the
/// handler.
private func syscallArgumentTailHolds() -> Bool {
  let tail = UInt64(0x5000)
  var provider = HostedCallProvider(
    counts: [TarwinCall.memoryMap: 8],
    memory: [tail: 101, tail + 8: 102, tail + 16: 103])
  var observer = HostedCallObserver()
  let storage = syscallScratch()
  defer { releaseSyscallScratch(storage) }
  let registers = CallRegisters(1, 2, 3, 4, 5, tail)
  let valid = dispatchCall(
    isa: .x64, savedPC: 0x1102, libraryCode: hostedLibraryCode,
    userRange: hostedUserRange, number: TarwinCall.memoryMap,
    registers: registers, scratch: storage,
    provider: &provider, observer: &observer)
  guard case .returned(let result) = valid, result.status == 0,
    provider.copies.count == 1, provider.copies[0].address == tail,
    provider.copies[0].words == 3,
    provider.invocations.count == 1,
    provider.invocations[0].words == [1, 2, 3, 4, 5, 101, 102, 103]
  else { return false }

  for address in [tail + 1, 0x7ff0, 0x3000] {
    let refused = dispatchCall(
      isa: .x64, savedPC: 0x1102, libraryCode: hostedLibraryCode,
      userRange: hostedUserRange, number: TarwinCall.memoryMap,
      registers: CallRegisters(1, 2, 3, 4, 5, address), scratch: storage,
      provider: &provider, observer: &observer)
    guard case .returned(let failure) = refused,
      failure.status == syscallStatus(1, 1)
    else { return false }
  }
  provider.copyFailures.insert(TarwinCall.memoryMap)
  let failedCopy = dispatchCall(
    isa: .x64, savedPC: 0x1102, libraryCode: hostedLibraryCode,
    userRange: hostedUserRange, number: TarwinCall.memoryMap,
    registers: registers, scratch: storage,
    provider: &provider, observer: &observer)
  guard case .returned(let copyFailure) = failedCopy,
    copyFailure.status == syscallStatus(1, 1),
    provider.invocations.count == 1,
    observer.exits.count == 5,
    observer.entries[1].words == [1, 2, 3, 4, 5]
  else { return false }
  return true
}

/// Process.exit success is not an ordinary return: the entry reports the
/// result then tells the machine to switch off the calling stack. Failure or
/// a nonzero status remains an ordinary return.
private func syscallProcessExitHandoffHolds() -> Bool {
  var provider = HostedCallProvider(counts: [TarwinCall.processExit: 1], memory: [:])
  var observer = HostedCallObserver()
  let storage = syscallScratch()
  defer { releaseSyscallScratch(storage) }
  let outcome = dispatchCall(
    isa: .x64, savedPC: 0x1102, libraryCode: hostedLibraryCode,
    userRange: hostedUserRange, number: TarwinCall.processExit,
    registers: CallRegisters(7), scratch: storage,
    provider: &provider, observer: &observer)
  guard case .stopCaller = outcome else { return false }
  return provider.invocations.count == 1 && provider.invocations[0].words == [7]
    && observer.entries.count == 1 && observer.exits.count == 1
    && observer.exits[0].result.status == 0
}

/// The hosted architecture row is entered as a machine exception rather
/// than as a direct dispatcher call. The machine supplies the exception,
/// program-counter, interrupt-mask and thread-pointer mechanics; the port
/// translates the frame into the same production dispatcher and writes only
/// the ordinary return's four result registers.
private func syscallHostedMachineEntryHolds(machine: HostedMachine) -> Bool {
  let state = HostedMachineCallState(
    provider: HostedCallProvider(counts: [TarwinCall.timeRead: 2], memory: [:]))
  guard let scratch = HostedSystemCallScratch(machine: machine, wordsPerCPU: 8)
  else { return false }
  machine.setExceptionHandler { frame, cause, disposition in
    guard cause == .systemCall, disposition == .systemCall,
      let words = scratch.scratch(on: machine)
    else { return }
    state.outcome = dispatchHostedSystemCall(
      frame: &frame,
      libraryCode: hostedLibraryCode, userRange: hostedUserRange,
      scratch: words, provider: &state.provider, observer: &state.observer)
  }

  machine.userThreadPointer = 0x7000
  var frame = HostedTrapFrame(origin: .user)
  frame.programCounter = 0x1100
  frame.stackPointer = 0x7800
  frame.flags = 0x34
  guard let returned = machine.executeSystemCall(
    &frame, number: TarwinCall.timeRead,
    arguments: HostedSystemCallArguments(111, 222)),
    case .returned(let result)? = state.outcome
  else { return false }
  return result.status == 0 && result.detail == 11 && result.first == 22
    && result.second == 33
    && returned.status == 0 && returned.detail == 11
    && returned.value0 == 22 && returned.value1 == 33
    && returned.preservedState
    && frame[HostedSystemCallConvention.numberRegister] == TarwinCall.timeRead
    && frame.stackPointer == 0x7800 && frame.flags == 0x34
    && frame.threadPointer == 0x7000
    && state.provider.invocations.count == 1
    && state.provider.invocations[0].words == [111, 222]
    && state.observer.entries.count == 1 && state.observer.exits.count == 1
    && machine.exceptionCount == 1
}

/// The x64 trap body supplies rcx as origin evidence, takes arguments from
/// the x64 argument registers, writes only the four architectural result
/// registers and preserves every other general register bit-for-bit.
private func syscallX64TrapRegisterDisciplineHolds() -> Bool {
  var provider = HostedCallProvider(counts: [TarwinCall.timeRead: 2], memory: [:])
  var frame = X64SyscallFrame()
  frame.rax = TarwinCall.timeRead
  frame.rbx = 0xbbbb
  frame.rcx = 0x1102
  frame.rdi = 111
  frame.rsi = 222
  frame.rbp = 0xbbbb0
  frame.rsp = 0x7000
  frame.r8 = 8
  frame.r9 = 9
  frame.r10 = 10
  frame.r11 = 11
  frame.r12 = 12
  frame.r13 = 13
  frame.r14 = 14
  frame.r15 = 15
  let storage = syscallScratch()
  defer { releaseSyscallScratch(storage) }
  let outcome = dispatchX64Syscall(
    frame: &frame, libraryCode: hostedLibraryCode, userRange: hostedUserRange,
    scratch: storage, provider: &provider)
  return outcome == .resumeUser && frame.rax == 0 && frame.rdx == 11
    && frame.rsi == 22 && frame.rdi == 33 && frame.rbx == 0xbbbb
    && frame.rbp == 0xbbbb0 && frame.rsp == 0x7000 && frame.r8 == 8
    && frame.r9 == 9 && frame.r10 == 10 && frame.r11 == 11 && frame.r12 == 12
    && frame.r13 == 13 && frame.r14 == 14 && frame.r15 == 15
}

/// The arm64 and rv64 trap bodies use their own call-number and argument
/// registers but the same production dispatcher, origin gate, four-result
/// protocol and process-exit handoff.
private func syscallArchitectureTrapBodiesHold() -> Bool {
  var armProvider = HostedCallProvider(counts: [TarwinCall.timeRead: 2], memory: [:])
  let arm = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 31)
  arm.initialize(repeating: 0)
  defer {
    arm.deinitialize()
    arm.deallocate()
  }
  arm[0] = 111
  arm[1] = 222
  arm[16] = TarwinCall.timeRead
  let armScratch = syscallScratch()
  defer { releaseSyscallScratch(armScratch) }
  let armOutcome = dispatchArm64EL0(
    esr: (UInt64(0x15) << 26) | (1 << 25), spsr: 0, elr: 0x1104,
    gprs: arm, libraryCode: hostedLibraryCode, userRange: hostedUserRange,
    scratch: armScratch, provider: &armProvider)
  guard armOutcome == .resumeEL0, arm[0] == 0, arm[1] == 11, arm[2] == 22,
    arm[3] == 33, armProvider.invocations.first?.words == [111, 222]
  else { return false }

  var rvProvider = HostedCallProvider(counts: [TarwinCall.timeRead: 2], memory: [:])
  let rv = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 32)
  rv.initialize(repeating: 0)
  defer {
    rv.deinitialize()
    rv.deallocate()
  }
  rv[0] = 999
  rv[10] = 111
  rv[11] = 222
  rv[17] = TarwinCall.timeRead
  let rvScratch = syscallScratch()
  defer { releaseSyscallScratch(rvScratch) }
  let rvOutcome = dispatchRv64EL0(
    scause: 8, sstatus: 0, sepc: 0x1100,
    gprs: rv, libraryCode: hostedLibraryCode, userRange: hostedUserRange,
    scratch: rvScratch, provider: &rvProvider)
  guard rvOutcome == .resumeUser, rv[0] == 0, rv[10] == 0, rv[11] == 11,
    rv[12] == 22, rv[13] == 33, rvProvider.invocations.first?.words == [111, 222]
  else { return false }

  let nonSvc = dispatchArm64EL0(
    esr: UInt64(0x15) << 26, spsr: 0, elr: 0x1104,
    gprs: arm, libraryCode: hostedLibraryCode, userRange: hostedUserRange,
    scratch: armScratch, provider: &armProvider)
  guard nonSvc == .otherSynchronousException else { return false }
  let nonEcall = dispatchRv64EL0(
    scause: 9, sstatus: 0, sepc: 0x1100,
    gprs: rv, libraryCode: hostedLibraryCode, userRange: hostedUserRange,
    scratch: rvScratch, provider: &rvProvider)
  return nonEcall == .otherSynchronousException
}

private func syscallEvidence(
  _ rows: inout [String], _ failures: inout [String], behavior: String, passed: Bool
) {
  rows.append("system-calls\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
  if !passed { failures.append(behavior) }
}

/// Supplemental `hosted.syscall.dispatch-origin-arguments`: production
/// dispatcher and trap-body behavior for valid calls, pre-handler refusals, user-memory tails,
/// process-exit handoff and cross-ISA register discipline.
func makeSystemCallDispatchCase() -> HostedCase {
  HostedCase(
    key: "hosted.syscall.dispatch-origin-arguments", suite: HostedSuiteName.systemCalls,
    title: "system-call origin, argument and trap dispatch semantics"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      syscallEvidence(
        &rows, &failures, behavior: "valid-register-call-observer-pairing",
        passed: syscallValidRegisterCallHolds())
      syscallEvidence(
        &rows, &failures, behavior: "libtessera-origin-gate",
        passed: syscallOriginGateHolds())
      syscallEvidence(
        &rows, &failures, behavior: "pre-handler-refusal-statuses",
        passed: syscallPreHandlerRefusalsHold())
      syscallEvidence(
        &rows, &failures, behavior: "x64-user-argument-tail",
        passed: syscallArgumentTailHolds())
      syscallEvidence(
        &rows, &failures, behavior: "process-exit-stack-handoff",
        passed: syscallProcessExitHandoffHolds())
      syscallEvidence(
        &rows, &failures, behavior: "hosted-machine-entry-register-discipline",
        passed: syscallHostedMachineEntryHolds(machine: context.machine))
      syscallEvidence(
        &rows, &failures, behavior: "x64-result-register-discipline",
        passed: syscallX64TrapRegisterDisciplineHolds())
      syscallEvidence(
        &rows, &failures, behavior: "aarch64-rv64-trap-bodies",
        passed: syscallArchitectureTrapBodiesHold())
      if failures.isEmpty {
        return .passed(
          "origin, argument gathering, refusal, exit handoff, hosted entry and ISA register discipline held",
          rows: rows)
      }
      return .failed(failures.joined(separator: ","), rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}
