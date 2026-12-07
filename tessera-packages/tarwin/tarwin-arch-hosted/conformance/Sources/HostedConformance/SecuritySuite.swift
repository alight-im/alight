import TarwinArchHostedMachine

// Hosted security-mechanism evidence. These are deliberately supplemental
// `hosted.*` cases: most prove the hosted machine's own execution-protection,
// shadow-stack and speculation behavior, while the acceptance security keys
// also require the kernel composition's production policy over those
// mechanisms. Keeping that distinction in the keys prevents machine evidence
// from being read as the missing kernel composition evidence. The boot
// entropy case is the reverse boundary: it exercises production boot
// composition, but remains supplemental because the acceptance catalog has
// no boot-entropy row.

private func securityOutcome(_ behavior: String, holds: Bool) -> HostedCaseOutcome {
  let row = "security-behavior\t\(behavior)\t\(holds ? "completed-passed" : "completed-failed")"
  return holds
    ? .passed("the hosted security mechanism behaved exactly", rows: [row])
    : .failed("the hosted security mechanism violated its boundary", rows: [row])
}

private func hostedSecurityCase(
  key: String, behavior: String, title: String,
  body: @escaping @Sendable (HostedMachine) -> Bool
) -> HostedCase {
  HostedCase(key: key, suite: HostedSuiteName.security, title: title) { context in
    guard let holds = context.onCPU(0, { body(context.machine) }) else {
      return .notVerified("the hosted machine refused the security case CPU")
    }
    return securityOutcome(behavior, holds: holds)
  }
}

private func check(_ holds: inout Bool, _ value: Bool) {
  holds = holds && value
}

/// Allocates host memory in the exact granule the address space uses. The
/// hosted machine's page size is the host's (16 KiB on Apple silicon macOS),
/// so fixing 4 KiB here would make the evidence host-dependent in the wrong
/// way.
private func allocatePages(_ pageBytes: Int, count: Int) -> UnsafeMutableRawPointer? {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: pageBytes * count, alignment: pageBytes)
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: pageBytes * count)
  return memory
}

// MARK: hosted.security.user-memory

/// Kernel execution and direct access of user memory are open only while
/// the CPU has not enabled the controls, become exact privileged faults once
/// it has, and never close the checked user-copy window.
private func userMemorySequence(_ machine: HostedMachine) -> Bool {
  let space = HostedAddressSpace(machine: machine)
  let page = space.pageBytes
  guard let memory = allocatePages(page, count: 2) else { return false }
  defer { memory.deallocate() }
  let codeAt = UInt(0x2000_0000)
  let dataAt = UInt(0x3000_0000)
  guard space.map(codeAt, host: memory, pageCount: 1, access: [.read, .execute]),
    space.map(dataAt, host: memory + page, pageCount: 1, access: [.read, .write])
  else { return false }
  machine.activate(space)

  var holds = true
  let copy = HostedUserCopy(machine: machine)
  check(&holds, machine.kernelFetch(at: UInt64(codeAt)) == nil)
  check(&holds, machine.kernelUserExecutionCount == 1)
  check(&holds, copy.storeUserByte(7, to: UInt64(dataAt)))
  if case .success(7) = machine.kernelDirectLoad(from: UInt64(dataAt)) {
    check(&holds, true)
  } else {
    check(&holds, false)
  }
  check(&holds, machine.kernelDirectStore(9, to: UInt64(dataAt)) == nil)
  check(&holds, machine.kernelUserAccessCount == 2)

  check(&holds, machine.setExecutionControls([.neverAccessUser, .neverExecuteUser]))
  check(
    &holds,
    machine.kernelFetch(at: UInt64(codeAt))
      == .privileged(address: UInt64(codeAt), access: .execute))
  check(&holds, machine.kernelUserExecutionCount == 1)
  check(
    &holds,
    machine.kernelDirectLoad(from: UInt64(dataAt))
      == .failure(.privileged(address: UInt64(dataAt), access: .read)))
  check(
    &holds,
    machine.kernelDirectStore(1, to: UInt64(dataAt))
      == .privileged(address: UInt64(dataAt), access: .write))
  check(&holds, machine.kernelUserAccessCount == 2)
  check(&holds, copy.loadUserByte(from: UInt64(dataAt)) == 9)
  check(&holds, copy.storeUserByte(3, to: UInt64(dataAt)))
  check(&holds, machine.userFetch(at: UInt64(codeAt)) == nil)

  var frame = HostedTrapFrame(origin: .kernel)
  check(
    &holds,
    machine.takeExecutionFault(
      .privileged(address: UInt64(codeAt), access: .execute), frame: &frame) == .kernelPanic)
  return holds
}

// MARK: hosted.security.control-flow

/// Indirect branches are admitted only at landing pads in declared kernel
/// code once branch-target enforcement is on, and signed pointers
/// authenticate only with the exact key, modifier and signature.
private func controlFlowSequence(_ machine: HostedMachine) -> Bool {
  let code = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 16)
  let data = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 16)
  defer {
    code.deallocate()
    data.deallocate()
  }
  code.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  data.initializeMemory(as: UInt8.self, repeating: 0, count: 16)
  HostedBranchTarget.write(to: code + 16)
  HostedBranchTarget.write(to: code + 60)
  HostedBranchTarget.write(to: data)
  let base = UInt64(UInt(bitPattern: code))
  let dataAddress = UInt64(UInt(bitPattern: data))
  let codeBuffer = UnsafeRawBufferPointer(start: code, count: 64)
  guard machine.declareKernelCode(codeBuffer) else { return false }
  defer { _ = machine.removeKernelCode(codeBuffer) }

  var holds = true
  check(&holds, machine.kernelIndirectBranch(to: base + 32) == nil)
  check(&holds, machine.untrackedKernelBranchCount == 1)
  check(&holds, machine.setExecutionControls(.branchTargets))
  check(&holds, machine.kernelIndirectBranch(to: base + 16) == nil)
  check(&holds, machine.kernelIndirectBranch(to: base + 60) == nil)
  check(
    &holds,
    machine.kernelIndirectBranch(to: base + 32) == .branchTarget(address: base + 32))
  check(
    &holds,
    machine.kernelIndirectBranch(to: dataAddress)
      == .access(address: dataAddress, access: .execute))
  check(&holds, machine.untrackedKernelBranchCount == 1)

  check(&holds, machine.setExecutionControls(.pointerSigning))
  var keys = HostedPointerKeys()
  keys.instructionA = HostedPointerKeyValue(low: 0x1111, high: 0x2222)
  keys.instructionB = HostedPointerKeyValue(low: 0x3333, high: 0x4444)
  keys[.dataA] = HostedPointerKeyValue(low: 0x5555, high: 0x6666)
  check(&holds, machine.installPointerKeys(keys))
  let pointer: UInt64 = 0x7fff_1234_5678
  let slot: UInt64 = 0xffff_8000_0000_1000
  guard let signed = machine.signPointer(pointer, modifier: slot, key: .instructionA) else {
    return false
  }
  check(&holds, signed != pointer)
  check(&holds, HostedSignedPointer.strip(signed) == pointer)
  check(
    &holds,
    machine.authenticatePointer(signed, modifier: slot, key: .instructionA) == .success(pointer))
  check(
    &holds,
    machine.authenticatePointer(signed, modifier: slot + 8, key: .instructionA)
      == .failure(.authentication(pointer: signed)))
  check(
    &holds,
    machine.authenticatePointer(signed, modifier: slot, key: .instructionB)
      == .failure(.authentication(pointer: signed)))
  check(
    &holds,
    machine.authenticatePointer(pointer, modifier: slot, key: .instructionA)
      == .failure(.authentication(pointer: pointer)))
  return holds
}

// MARK: hosted.security.shadow-stack

/// Calls and returns are a strict stack: a mismatched or skipped return is
/// refused without consuming the expected frame, and the same violation is a
/// user fault or a kernel panic according to where it happened.
private func shadowStackSequence(_ machine: HostedMachine) -> Bool {
  guard let stack = HostedShadowStack() else { return false }
  var holds = true
  check(&holds, machine.selectShadowStack(stack))
  check(&holds, machine.shadowCall(0x1000) == nil)
  check(&holds, machine.shadowCall(0x2000) == nil)
  check(
    &holds,
    machine.shadowReturn(to: 0xBAD) == .mismatch(expected: 0x2000, found: 0xBAD))
  check(&holds, stack.depth == 2)
  check(&holds, machine.shadowReturn(to: 0x2000) == nil)
  check(
    &holds,
    machine.shadowReturn(to: 0x2000) == .mismatch(expected: 0x1000, found: 0x2000))
  check(&holds, machine.shadowReturn(to: 0x1000) == nil)
  check(&holds, stack.depth == 0)

  var user = HostedTrapFrame(origin: .user)
  check(
    &holds,
    machine.takeShadowStackFault(.mismatch(expected: 1, found: 2), frame: &user)
      == .userFault(.shadowStack))
  var kernel = HostedTrapFrame(origin: .kernel)
  check(
    &holds,
    machine.takeShadowStackFault(.mismatch(expected: 1, found: 2), frame: &kernel)
      == .kernelPanic)
  return holds
}

// MARK: hosted.security.speculation

/// User branch training steers the kernel on an exposed CPU until admission
/// installs the model's entry sequence; process boundaries then take the
/// prediction barrier exactly when the jobs differ.
private func speculationSequence(_ machine: HostedMachine) -> Bool {
  guard let row = HostedSpeculationModelTable.row(at: 1) else { return false }
  machine.installProcessorModel(
    HostedProcessorModel(
      identifier: row.identifier, isolatesPrivilege: false, hasHistoryClear: false,
      hasPredictionBarrier: true, historyDepth: row.sequenceLength))
  var holds = true
  check(&holds, machine.entrySpeculationControl == nil)
  machine.runUserBranches(target: 0xBAD)
  var first = HostedTrapFrame(origin: .user)
  _ = machine.takeException(&first, cause: .systemCall)
  check(&holds, machine.userSteeredKernelBranchTarget == 0xBAD)
  check(&holds, machine.entryHistoryClearCount == 0)
  check(&holds, machine.admitSpeculation() == .mitigated(.branchSequence(row.sequenceLength)))
  machine.runUserBranches(target: 0xBAD)
  var second = HostedTrapFrame(origin: .user)
  _ = machine.takeException(&second, cause: .systemCall)
  check(&holds, machine.userSteeredKernelBranchTarget == nil)
  check(&holds, machine.entryHistoryClearCount == 1)

  machine.runUserBranches(target: 0x1111)
  check(&holds, !machine.crossProcessBoundary(fromJob: 7, toJob: 7))
  check(&holds, machine.inheritedUserBranchTarget == 0x1111)
  check(&holds, machine.crossProcessBoundary(fromJob: 7, toJob: 8))
  check(&holds, machine.inheritedUserBranchTarget == nil)
  machine.runUserBranches(target: 0x2222)
  check(&holds, machine.crossProcessBoundary(fromJob: 0, toJob: 0))
  check(&holds, machine.inheritedUserBranchTarget == nil)
  check(&holds, machine.predictionBarrierCount == 2)
  return holds
}

/// Supplemental hosted security evidence. The keys are not acceptance keys:
/// they certify the machine mechanisms hosted kernel validation stands on,
/// not the whole kernel security composition.
public func securityCases() -> [HostedCase] {
  securityAcceptanceCases() + [
    hostedSecurityCase(
      key: "hosted.security.user-memory", behavior: "user-memory-access-from-kernel",
      title: "kernel user-memory execution and direct-access controls",
      body: userMemorySequence),
    hostedSecurityCase(
      key: "hosted.security.control-flow",
      behavior: "return-oriented-and-jump-oriented-attacks",
      title: "landing pads and pointer authentication",
      body: controlFlowSequence),
    hostedSecurityCase(
      key: "hosted.security.shadow-stack", behavior: "shadow-stack-violation",
      title: "exact shadow-call return matching and violation disposition",
      body: shadowStackSequence),
    hostedSecurityCase(
      key: "hosted.security.speculation",
      behavior: "speculative-execution-per-cpu-model",
      title: "entry history clearing and cross-job prediction barriers",
      body: speculationSequence),
    makeHostedBootEntropyCase(), makeHostedProtectedMemoryCase(),
    makeHostedUserCopyGateCase(),
  ]
}
