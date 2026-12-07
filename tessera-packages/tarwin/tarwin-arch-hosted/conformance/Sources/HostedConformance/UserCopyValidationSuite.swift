import TarwinArchHostedMachine
import TarwinArchHostedSecurity
import TarwinSecurity

// Supplemental user-copy evidence. The copy gate is tarwin-security's
// bounded-copy contract, while user-access control, interrupt masking and
// user memory execution are hosted CPU behavior. The row is `hosted.` because
// section 34.1 does not name this architecture boundary by itself.

private final class HostedUserCopyValidationMemory {
  let user: UnsafeMutableRawPointer
  let kernel: UnsafeMutableRawPointer
  let userBytes: Int

  init(userBytes: Int) {
    self.userBytes = userBytes
    user = UnsafeMutableRawPointer.allocate(byteCount: userBytes, alignment: userBytes)
    kernel = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 16)
    user.initializeMemory(as: UInt8.self, repeating: 0, count: userBytes)
    kernel.initializeMemory(as: UInt8.self, repeating: 0, count: 16)
  }

  deinit {
    user.deallocate()
    kernel.deallocate()
  }
}

private struct HostedUserCopyObservation {
  var controlledCopy = false
  var restorationAfterFailure = false
  var nestedAndInvalidRefused = false
}

private func hostedUserCopySequence(
  _ machine: HostedMachine
) -> HostedUserCopyObservation? {
  let space = HostedAddressSpace(machine: machine)
  let memory = HostedUserCopyValidationMemory(userBytes: space.pageBytes)
  let userAddress: UInt64 = 0x3000_0000
  guard space.map(
    UInt(userAddress), host: memory.user, pageCount: 1, access: [.read, .write])
  else { return nil }
  let gate = HostedUserCopyGate(machine: machine)
  return machine.run(cpu: 0) {
    guard machine.activate(space) else { return HostedUserCopyObservation() }
    let kernelBase = UInt64(UInt(bitPattern: memory.kernel))
    let controls: HostedExecutionControls = [
      .neverExecuteUser, .neverAccessUser, .branchTargets, .pointerSigning,
    ]
    guard machine.setExecutionControls(controls) else { return HostedUserCopyObservation() }
    machine.restoreInterrupts(0)
    let userRange = userAddress..<(userAddress + UInt64(memory.userBytes))
    let kernelRange = kernelBase..<(kernelBase + 16)

    var entered = false
    var windowOpen = false
    var maskedInside = false
    let copied = gate.copy(
      userRange: userRange, userAddress: userAddress,
      kernelRange: kernelRange, kernelAddress: kernelBase,
      byteCount: 8,
      copyBytes: {
        entered = true
        maskedInside = machine.interruptsMasked
        windowOpen = machine.executionControls == controls.subtracting(.neverAccessUser)
        return HostedUserCopy(machine: machine).storeUserWord(
          0x1122_3344_5566_7788, to: userAddress)
      })
    let controlled = copied == .copied && entered && maskedInside && windowOpen
      && !machine.interruptsMasked && machine.executionControls == controls
      && HostedUserCopy(machine: machine).loadUserWord(from: userAddress)
        == 0x1122_3344_5566_7788

    var failureEntered = false
    let failed = gate.copy(
      userRange: userRange, userAddress: userAddress,
      kernelRange: kernelRange, kernelAddress: kernelBase,
      byteCount: 8,
      copyBytes: {
        failureEntered = true
        return false
      })
    let failureRestored = failed == .copyFailed && failureEntered
      && !machine.interruptsMasked && machine.executionControls == controls

    var nestedOutcome: UserCopyOutcome?
    let outer = gate.copy(
      userRange: userRange, userAddress: userAddress,
      kernelRange: kernelRange, kernelAddress: kernelBase,
      byteCount: 8,
      copyBytes: {
        nestedOutcome = gate.copy(
          userRange: userRange, userAddress: userAddress,
          kernelRange: kernelRange, kernelAddress: kernelBase,
          byteCount: 8,
          copyBytes: { true })
        return true
      })
    var invalidEntered = false
    let invalid = gate.copy(
      userRange: userRange, userAddress: userAddress,
      kernelRange: userRange, kernelAddress: userAddress,
      byteCount: 8,
      copyBytes: {
        invalidEntered = true
        return true
      })
    let refusals = outer == .copied && nestedOutcome == .busy
      && invalid == .invalidRange && !invalidEntered
      && !machine.interruptsMasked && machine.executionControls == controls

    return HostedUserCopyObservation(
      controlledCopy: controlled, restorationAfterFailure: failureRestored,
      nestedAndInvalidRefused: refusals)
  }
}

func makeHostedUserCopyGateCase() -> HostedCase {
  HostedCase(
    key: "hosted.security.user-copy-gate", suite: HostedSuiteName.security,
    title: "production user-copy gate over hosted user-access controls",
    cpuCount: 1
  ) { context in
    guard let observed = hostedUserCopySequence(context.machine) else {
      return .notVerified("the hosted user-copy composition could not be constructed")
    }
    let verdict = { $0 ? "completed-passed" : "completed-failed" }
    let rows = [
      "user-copy\tcontrolled-window-and-copy\t" + verdict(observed.controlledCopy),
      "user-copy\tfailure-restores-control-and-interrupts\t" + verdict(observed.restorationAfterFailure),
      "user-copy\tnested-and-invalid-refusals\t" + verdict(observed.nestedAndInvalidRefused),
    ]
    let holds = observed.controlledCopy && observed.restorationAfterFailure
      && observed.nestedAndInvalidRefused
    let row = "security-behavior\tuser-copy-production-gate\t" + verdict(holds)
    return holds
      ? .passed(
        "the production copy gate opened and closed the hosted user-access window exactly",
        rows: rows + [row])
      : .failed(
        "the hosted user-copy boundary opened the wrong window or failed to restore state",
        rows: rows + [row])
  }
}
