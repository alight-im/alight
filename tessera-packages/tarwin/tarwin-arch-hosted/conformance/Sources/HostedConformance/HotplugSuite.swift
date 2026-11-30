import TarwinArchHostedDevice
import TarwinArchHostedMachine
import TarwinDevice

// The hot-plug and removal case executes tarwin-device's production
// hot-plug slot controller (PCI Express r6 §6.7) on a hosted virtual CPU
// against the hosted hierarchy's real slot registers: the controller makes
// the accesses, the machine trains the link, completes the commands and
// cold-resets the card as its registers dictate, and every event the
// controller reports is evidence because it follows from that behavior,
// not from a script. Hosted evidence remains development evidence under
// HS-017.

/// Run the slot the way a kernel does: `service` again and again as time
/// passes, one event per call. No interrupt line is wired, so time passes
/// in quanta small enough that a command completion or a trained link is
/// serviced near the instant the machine reports it, as the port's
/// interrupt would have it. Returns the events in the order the controller
/// reported them.
private func driveHotplug(
  slot: inout PciHotPlugSlot<HostedPCIResetBus>, machine: HostedMachine,
  nanoseconds limit: UInt64, onEvent: (PciHotPlugEvent) -> Void = { _ in }
) -> [PciHotPlugEvent] {
  var events: [PciHotPlugEvent] = []
  let end = machine.counter() + limit
  var iterations = 0
  while machine.counter() < end {
    iterations += 1
    if iterations > 2_000_000 { break }
    let event = slot.service()
    if event != .none {
      events.append(event)
      onEvent(event)
      continue
    }
    let now = machine.counter()
    guard now < end else { break }
    _ = machine.advanceCounter(by: min(1_000_000, end - now))
  }
  return events
}

func makeHotplugRemovalCase() -> HostedCase {
  HostedCase(
    key: "device.hotplug-removal", suite: HostedSuiteName.devices,
    title: "production hot-plug arrival, orderly, cancelled, surprise and faulted removal",
    cpuCount: 1, lineCount: 1
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var failures: [String] = []
      let machine = context.machine

      guard let bridge = HostedPCIHostBridge(
        machine: machine, firstBus: 0, lastBus: 7,
        memoryBase: 0x8000_0000, memoryBytes: 0x1000_0000),
        let port = bridge.addRootPort(device: 1, hotPlug: true, powerController: true)
      else { return .notVerified("the hosted hierarchy could not be built") }

      let enumeration = HostedPCIEnumeration(bridge: bridge)
      var access = enumeration.configurationAccess
      guard let portRequester = port.address?.requester
      else { return .notVerified("the hierarchy did not number its port") }
      // Enumeration policy numbers the port's buses before anything below
      // it can answer, exactly as on hardware: bus 0 primary, 1 secondary
      // and subordinate below the root port.
      access.write32(
        segment: bridge.segment, requester: portRequester, offset: 0x18,
        value: 0 | 1 << 8 | 1 << 16)

      // The card below the port is device 0 function 0 of bus 1.
      guard let resetBus = HostedPCIResetBus(
        machine: machine, bridge: bridge,
        functionRequester: 0x0100, bridgeRequester: portRequester)
      else { return .notVerified("the slot's mediated bus could not be built") }

      // Production discovery reads the port's real capability list.
      var discoveryBus = resetBus
      guard let facts = PciHotPlugSlotFacts.discover(read: { discoveryBus.read32(.bridge, $0) })
      else { return .notVerified("production discovery found no hot-plug slot") }
      if !facts.attentionButton || !facts.powerController || !facts.powerIndicator {
        failures.append("discovery-slot-features")
      }

      var slot = PciHotPlugSlot(bus: resetBus, facts: facts)
      if !slot.start() { return .notVerified("the slot controller refused the port") }

      func makeCard(_ device: UInt16) -> HostedPCIFunctionDescription {
        HostedPCIFunctionDescription(vendor: 0x1af4, device: device, classCode: 0x01_0802)
      }

      // Arrival: an empty slot takes a card, powers it, waits out the link
      // and the settle time, reads its identity and reports it exactly once.
      guard bridge.insert(makeCard(0x1101), below: port) != nil
      else { return .notVerified("the first card could not be inserted") }
      let arrival = driveHotplug(slot: &slot, machine: machine, nanoseconds: 4_000_000_000)
      if arrival != [.arrived] { failures.append("arrival-events") }
      if slot.phase != .on { failures.append("arrival-phase") }

      // Orderly removal: the button starts the abort interval, nobody
      // cancels, the owner is asked to stop the driver, and `release` takes
      // the power away and reports the orderly removal.
      if !bridge.pressAttentionButton(on: port) {
        failures.append("orderly-press-refused")
      }
      let request = driveHotplug(slot: &slot, machine: machine, nanoseconds: 6_000_000_000)
      if request != [.removalRequested] { failures.append("orderly-request-events") }
      if !slot.release() { failures.append("orderly-release-refused") }
      let released = driveHotplug(slot: &slot, machine: machine, nanoseconds: 1_000_000_000)
      if released != [.removed(.orderly)] { failures.append("orderly-release-events") }

      // The user takes the powered-off card out and plugs another in.
      if bridge.remove(below: port) != 1 { failures.append("orderly-pull-count") }
      _ = driveHotplug(slot: &slot, machine: machine, nanoseconds: 200_000_000)
      guard bridge.insert(makeCard(0x1102), below: port) != nil
      else { return .notVerified("the second card could not be inserted") }
      let secondArrival = driveHotplug(slot: &slot, machine: machine, nanoseconds: 5_000_000_000)
      if secondArrival != [.arrived] { failures.append("replug-arrival-events") }

      // Cancelled removal: a second press inside the abort interval keeps
      // the card, and no removal is ever requested of the owner.
      if !bridge.pressAttentionButton(on: port) {
        failures.append("cancel-first-press-refused")
      }
      _ = driveHotplug(slot: &slot, machine: machine, nanoseconds: 2_000_000_000)
      if !bridge.pressAttentionButton(on: port) {
        failures.append("cancel-second-press-refused")
      }
      let cancelled = driveHotplug(slot: &slot, machine: machine, nanoseconds: 6_000_000_000)
      if !cancelled.isEmpty { failures.append("cancel-events") }
      if slot.phase != .on { failures.append("cancel-phase") }

      // Surprise removal: the card is pulled while in service. The same
      // service that reads the loss reports it before any register is
      // written, and nothing else follows.
      if bridge.remove(below: port) != 1 { failures.append("surprise-pull-count") }
      let surprise = driveHotplug(slot: &slot, machine: machine, nanoseconds: 1_000_000_000)
      if surprise != [.removed(.surprise)] { failures.append("surprise-events") }

      // Power fault in service: the controller reports the loss as a
      // surprise removal and, once the slot is safely powered down, the
      // power fault the operator must clear.
      _ = driveHotplug(slot: &slot, machine: machine, nanoseconds: 200_000_000)
      guard bridge.insert(makeCard(0x1103), below: port) != nil
      else { return .notVerified("the third card could not be inserted") }
      let thirdArrival = driveHotplug(slot: &slot, machine: machine, nanoseconds: 5_000_000_000)
      if thirdArrival != [.arrived] { failures.append("fault-arrival-events") }
      if !bridge.injectSlotPowerFault(on: port) {
        failures.append("power-fault-injection-refused")
      }
      let faulted = driveHotplug(slot: &slot, machine: machine, nanoseconds: 2_000_000_000)
      if faulted != [.removed(.surprise), .failed(.power)] {
        failures.append("power-fault-events")
      }

      return deviceOutcome(
        "hotplug-removal", failures, machineFaults: machine.frameFaultCount)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}
