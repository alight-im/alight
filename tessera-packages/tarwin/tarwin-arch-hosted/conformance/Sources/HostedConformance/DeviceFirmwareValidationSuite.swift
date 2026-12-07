import TarwinArchHostedDevice
import TarwinDevice
import TarwinDeviceKernel

// Supplemental mediated-firmware evidence. Section 19.2's trusted
// enumeration contract is validated at the final invocation edge: lease
// epoch, service row, scalar input shape and completed-answer shape. The
// case is supplemental because the section 34.1 device rows are behavioral
// device cases rather than a host validation row for this adapter.

private struct HostedFirmwareValidationObservation {
  var exactInvocation = false
  var closedLeasePreflight = false
  var malformedAnswerFault = false
}

private func conformanceFirmwareNode(_ id: UInt64) -> RegistryNode {
  RegistryNode(
    id: id, parentID: 0,
    device: HardwareDevice(
      location: .firmware(id), parent: nil,
      stable: StableDeviceID(high: 0, low: id), identity: id, deviceClass: 0,
      group: nil, mmio: MmioApertureList(), wiredInterrupts: 0, powerStates: 0,
      wakeCapable: false))
}

private func conformanceFirmwareLease(_ node: UInt64, epoch: UInt64 = 1) -> GroupLease {
  GroupLease(node: node, group: node + 100, process: node + 200, epoch: epoch)
}

private func invokeConformanceFirmware(
  _ firmware: HostedDeviceFirmware, node: UInt64, lease: GroupLease,
  service: UInt32, input: [UInt64]
) -> FirmwareInvocation {
  input.withUnsafeBufferPointer { words in
    firmware.invoke(
      node: conformanceFirmwareNode(node), lease: lease, service: service, input: words)
  }
}

private func hostedDeviceFirmwareSequence() -> HostedFirmwareValidationObservation? {
  guard let exactContract = FirmwareService(inputs: 2, outputs: 1),
    let malformedContract = FirmwareService(inputs: 0, outputs: 2)
  else { return nil }
  var entered = 0
  var observedInput: [UInt64] = []
  let exactOperation: HostedFirmwareOperation = { _, _, _, input in
    entered += 1
    observedInput = Array(input)
    return .completed([input[0] + input[1]])
  }
  let malformedOperation: HostedFirmwareOperation = { _, _, _, _ in .completed([1]) }
  guard let row = HostedFirmwareNodeServices(node: 7, services: [
    HostedFirmwareServiceBinding(service: exactContract, operation: exactOperation),
    HostedFirmwareServiceBinding(service: malformedContract, operation: malformedOperation),
  ]), let firmware = HostedDeviceFirmware(nodes: [row])
  else { return nil }

  var observed = HostedFirmwareValidationObservation()
  let lease = conformanceFirmwareLease(7)
  let unpublished = invokeConformanceFirmware(
    firmware, node: 7, lease: lease, service: 0, input: [40, 2])
  guard firmware.publishLease(node: 7, epoch: 1) else { return nil }
  let exact = invokeConformanceFirmware(
    firmware, node: 7, lease: lease, service: 0, input: [40, 2])
  if case .completed(let words) = exact {
    observed.exactInvocation = words.count == 1 && words[0] == 42
      && observedInput == [40, 2] && entered == 1
      && firmware.invocationCount(node: 7, service: 0) == 1
  }
  let stale = invokeConformanceFirmware(
    firmware, node: 7, lease: conformanceFirmwareLease(7, epoch: 2), service: 0,
    input: [40, 2])
  let wrongShape = invokeConformanceFirmware(
    firmware, node: 7, lease: lease, service: 0, input: [40])
  observed.closedLeasePreflight = unpublished == .unsupported && stale == .unsupported
    && wrongShape == .fault && entered == 1 && firmware.rejectedInvocationCount == 3

  let malformed = invokeConformanceFirmware(
    firmware, node: 7, lease: lease, service: 1, input: [])
  observed.malformedAnswerFault = malformed == .fault
    && firmware.invocationCount(node: 7, service: 1) == 1
    && firmware.malformedAnswerCount == 1
  return observed
}

func makeHostedDeviceFirmwareCase() -> HostedCase {
  HostedCase(
    key: "hosted.devices.mediated-firmware", suite: HostedSuiteName.devices,
    title: "mediated firmware lease and scalar contract validation at the hosted edge"
  ) { _ in
    guard let observed = hostedDeviceFirmwareSequence() else {
      return .notVerified("the hosted mediated-firmware composition could not be constructed")
    }
    let verdict = { $0 ? "completed-passed" : "completed-failed" }
    let rows = [
      "mediated-firmware\texact-scalar-invocation\t" + verdict(observed.exactInvocation),
      "mediated-firmware\tlease-and-input-preflight\t" + verdict(observed.closedLeasePreflight),
      "mediated-firmware\tmalformed-answer-fault\t" + verdict(observed.malformedAnswerFault),
    ]
    let holds = observed.exactInvocation && observed.closedLeasePreflight
      && observed.malformedAnswerFault
    let row = "device-behavior\tmediated-firmware-validation-port\t" + verdict(holds)
    return holds
      ? .passed(
        "the hosted mediated-firmware edge enforced the lease and scalar answer contract",
        rows: rows + [row])
      : .failed(
        "the hosted mediated-firmware edge violated admission or answer-shape behavior",
        rows: rows + [row])
  }
}
