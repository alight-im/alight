import Foundation
import TarwinArchHostedDevice
import TarwinArchHostedMachine
import TarwinDevice
import TarwinDeviceKernel

// Supplemental hosted device-interrupt evidence. Section 18.2's interrupt
// object lifecycle is kernel-device behavior, while the controller and
// remapping facts are the hosted port. The key remains `hosted.` because
// section 34.1 has no catalog row for this boundary alone.

private final class HostedInterruptDeliveryRecord: @unchecked Sendable {
  private let lock = NSLock()
  private var deliveries: [HostedInterrupt] = []

  func append(_ interrupt: HostedInterrupt) {
    lock.lock()
    deliveries.append(interrupt)
    lock.unlock()
  }

  var values: [HostedInterrupt] {
    lock.lock()
    defer { lock.unlock() }
    return deliveries
  }
}

private struct HostedDeviceInterruptObservation {
  var allocationBornMasked = false
  var deliveryAcknowledgeAndCompletion = false
  var releaseWithdrawsOwnership = false
}

private func conformanceInterruptLease(node: UInt64) -> GroupLease {
  GroupLease(node: node, group: node + 1, process: 20, epoch: 1)
}

private func ownedConformanceVectors(_ machine: HostedMachine, slot: UInt64) -> [Int] {
  (machine.lineCount..<(machine.lineCount + machine.messageVectorCount)).filter {
    machine.messageVectorOwner($0) == slot
  }
}

private func hostedDeviceInterruptSequence(
  _ context: HostedCaseContext
) -> HostedDeviceInterruptObservation? {
  let machine = context.machine
  let slot: UInt64 = 90
  var port = HostedDeviceInterrupts(
    machine: machine,
    wiring: HostedDeviceInterruptWiring(
      wired: [], messageSlots: [7: slot], processTargets: [20: 0]))
  let deviceLease = conformanceInterruptLease(node: 7)
  guard port.allocateVectors(lease: deviceLease, first: 2, count: 2, route: 30) else { return nil }
  let vectors = ownedConformanceVectors(machine, slot: slot)
  guard vectors.count == 2, let first = vectors.first else { return nil }

  let record = HostedInterruptDeliveryRecord()
  machine.setInterruptHandler { record.append($0) }
  var observed = HostedDeviceInterruptObservation()
  let initiallyMasked = context.onCPU(0, {
    machine.restoreInterrupts(0)
    for vector in vectors {
      if !machine.signalMessage(from: slot, vector: vector) { return false }
    }
    machine.pollInterrupts()
    return record.values.isEmpty
  }) ?? false

  let object = DeviceInterruptLine(lease: deviceLease, wired: false, index: 2, route: 30)
  port.unmask(object)
  let routed = port.route(forHardwareLine: first) == 30
  let deliveredOnce = context.onCPU(0, {
    machine.restoreInterrupts(0)
    guard machine.signalMessage(from: slot, vector: first) else { return false }
    machine.pollInterrupts()
    return record.values.count == 1
  }) ?? false
  guard let delivery = record.values.first else { return observed }
  let acknowledged = port.acknowledgeAndMask(delivery)
  let heldMasked = context.onCPU(0, {
    machine.restoreInterrupts(0)
    guard machine.signalMessage(from: slot, vector: first) else { return false }
    machine.pollInterrupts()
    return record.values.count == 1
  }) ?? false
  port.unmask(object)
  let completed = context.onCPU(0, {
    machine.restoreInterrupts(0)
    machine.pollInterrupts()
    return record.values.count == 2 && record.values.last?.source == .line(first)
  }) ?? false
  observed.allocationBornMasked = initiallyMasked && routed
  observed.deliveryAcknowledgeAndCompletion = deliveredOnce && acknowledged && heldMasked && completed

  port.releaseVectors(lease: deviceLease, first: 2, count: 2)
  observed.releaseWithdrawsOwnership = ownedConformanceVectors(machine, slot: slot).isEmpty
    && port.route(forHardwareLine: first) == nil
  return observed
}

func makeHostedDeviceInterruptCase() -> HostedCase {
  HostedCase(
    key: "hosted.devices.interrupt-controller", suite: HostedSuiteName.devices,
    title: "device interrupt port over hosted vectors acknowledgement and completion",
    cpuCount: 1, lineCount: 2, messageVectorCount: 4
  ) { context in
    guard let observed = hostedDeviceInterruptSequence(context) else {
      return .notVerified("the hosted device-interrupt composition could not be constructed")
    }
    let verdict = { $0 ? "completed-passed" : "completed-failed" }
    let rows = [
      "device-interrupts\tvectors-born-masked\t" + verdict(observed.allocationBornMasked),
      "device-interrupts\tacknowledge-completion-sequence\t" + verdict(observed.deliveryAcknowledgeAndCompletion),
      "device-interrupts\trelease-withdraws-remapping-ownership\t" + verdict(observed.releaseWithdrawsOwnership),
    ]
    let holds = observed.allocationBornMasked && observed.deliveryAcknowledgeAndCompletion
      && observed.releaseWithdrawsOwnership
    let row = "device-behavior\tinterrupt-controller-production-port\t" + verdict(holds)
    return holds
      ? .passed(
        "the device interrupt port used the hosted machine's real vector ownership and completion edges",
        rows: rows + [row])
      : .failed(
        "the hosted interrupt controller boundary violated masking, completion or ownership",
        rows: rows + [row])
  }
}
