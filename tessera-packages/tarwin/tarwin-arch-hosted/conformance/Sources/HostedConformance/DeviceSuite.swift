import TarwinArchHostedDevice
import TarwinArchHostedMachine
import TarwinDevice
import TarwinFirmware

// The Devices cases execute tarwin-device's production PCI enumeration,
// MSI and MSI-X programming sequencers and activation verification on a
// hosted virtual CPU, against the hosted PCI Express hierarchy and the
// machine's interrupt remapping. Nothing is scripted: the sequencers make
// the accesses, the hosted functions answer as their registers dictate,
// and a vector is evidence only because the machine delivered it on the
// target CPU. Hosted evidence remains development evidence under HS-017.

/// Every interrupt delivery the machine made, recorded on the CPU the case
/// already runs on: the handler and the poller are the same virtual CPU, so
/// the log needs no exclusion of its own.
private final class DeviceInterruptLog: @unchecked Sendable {
  private(set) var vectors: [Int] = []
  private(set) var sequences: [Int: UInt64] = [:]

  func append(cpu: Int, vector: Int, sequence: UInt64) {
    guard cpu == 0 else { return }
    vectors.append(vector)
    sequences[vector] = sequence
  }

  func sequence(of vector: Int) -> UInt64? {
    sequences[vector]
  }
}

private final class DeviceSuiteCard: HostedDeviceRegisters, @unchecked Sendable {
  func load(offset: UInt64, width: Int) -> UInt64 { 0 }
  func store(offset: UInt64, width: Int, value: UInt64) {}
}

private func deviceOutcome(
  _ behavior: String, _ failures: [String], machineFaults: UInt64
) -> HostedCaseOutcome {
  let passed = failures.isEmpty
  let outcome = passed && machineFaults == 0 ? "completed-passed" : "completed-failed"
  let rows = ["device-behavior\t\(behavior)\t\(outcome)"]
  if machineFaults != 0 {
    return .failed("machine-frame-faults:\(machineFaults)", rows: rows)
  }
  return passed
    ? .passed("every behavior held", rows: rows)
    : .failed(failures.joined(separator: ","), rows: rows)
}

/// `device.interrupts`: enumeration discovers the hierarchy with
/// tarwin-device's own ECAM walk and probe, the production MSI and MSI-X
/// programming sequencers enable exactly the vectors the machine's
/// remapping then delivers on the target CPU, masked vectors pend rather
/// than deliver, activation refuses a substituted message without
/// publishing it, and the wired pin delivers, masks in service and
/// re-delivers a level after completion.
func makeInterruptDeliveryCase() -> HostedCase {
  HostedCase(
    key: "device.interrupts", suite: HostedSuiteName.devices,
    title: "production MSI, MSI-X and pin interrupt delivery through the remapper",
    cpuCount: 1, lineCount: 4, messageVectorCount: 16
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var failures: [String] = []
      let machine = context.machine

      guard let bridge = HostedPCIHostBridge(
        machine: machine, firstBus: 0, lastBus: 7,
        memoryBase: 0x8000_0000, memoryBytes: 0x1000_0000),
        let msiPort = bridge.addRootPort(device: 1),
        let msixPort = bridge.addRootPort(device: 2)
      else { return .notVerified("the hosted hierarchy could not be built") }

      let card = DeviceSuiteCard()
      guard let msiBar = HostedPCIBar(byteCount: 0x1000, registers: card)
      else { return .notVerified("the endpoint BARs could not be described") }
      var msiDescription = HostedPCIFunctionDescription(
        vendor: 0x1af4, device: 0x1001, classCode: 0x01_0802)
      msiDescription.messageVectors = 4
      msiDescription.interruptLine = 2
      msiDescription.bars[0] = msiBar
      var msixDescription = HostedPCIFunctionDescription(
        vendor: 0x1af4, device: 0x1002, classCode: 0x01_0802)
      msixDescription.messageTableVectors = 4
      msixDescription.messageTableBar = 0

      guard let msiEndpoint = bridge.insert(msiDescription, below: msiPort),
        let msixEndpoint = bridge.insert(msixDescription, below: msixPort)
      else { return .notVerified("the hosted endpoints could not be inserted") }
      machine.advanceCounter(by: 100_000_000)

      var enumeration = HostedPCIEnumeration(bridge: bridge)
      var access = enumeration.configurationAccess
      guard let msiPortRequester = msiPort.address?.requester,
        let msixPortRequester = msixPort.address?.requester
      else { return .notVerified("the hierarchy did not number its ports") }

      // Enumeration policy numbers the buses and opens the apertures, as on
      // hardware: bus 0 primary, 1 and 2 secondary below the two root ports.
      // An endpoint's requester exists only once the port above it has been
      // numbered, exactly as on hardware.
      access.write32(
        segment: bridge.segment, requester: msiPortRequester, offset: 0x18,
        value: 0 | 1 << 8 | 1 << 16)
      access.write32(
        segment: bridge.segment, requester: msixPortRequester, offset: 0x18,
        value: 0 | 2 << 8 | 2 << 16)
      guard let msiRequester = msiEndpoint.address?.requester,
        let msixRequester = msixEndpoint.address?.requester
      else { return .notVerified("the hierarchy did not number its functions") }
      access.write32(
        segment: bridge.segment, requester: msiPortRequester, offset: 0x20,
        value: 0x8000_8000)
      access.write32(
        segment: bridge.segment, requester: msixPortRequester, offset: 0x20,
        value: 0x8000_8000)
      access.write32(segment: bridge.segment, requester: msiPortRequester, offset: 4, value: 6)
      access.write32(segment: bridge.segment, requester: msixPortRequester, offset: 4, value: 6)
      access.write32(segment: bridge.segment, requester: msiRequester, offset: 4, value: 6)
      access.write32(segment: bridge.segment, requester: msixRequester, offset: 4, value: 6)
      access.write32(
        segment: bridge.segment, requester: msixRequester, offset: 0x10, value: 0x8000_4000)

      // Production enumeration: the walk visits both ports and both
      // endpoints and the probe reads the pin, the identities and the port
      // types.
      var scratch = PciWalkScratch()
      var visited: [PciFunction] = []
      guard enumeration.visitFunctions(scratch: &scratch, visit: { function in
        visited.append(function)
        return true
      })
      else { return .notVerified("the production ECAM walk refused the hierarchy") }
      if visited.count != 4 { failures.append("enumeration-walk-count") }
      var bridges = 0
      var endpoints = 0
      var pins = 0
      var identities = 0
      for visit in visited {
        let evidence = enumeration.probe(function: visit)
        if evidence.isBridge {
          bridges += 1
          if evidence.portType != .rootPort { failures.append("probe-port-type") }
        } else {
          endpoints += 1
          if evidence.portType != .endpoint { failures.append("probe-endpoint-type") }
          if evidence.interruptPin == 1 { pins += 1 }
          if visit.identity == 0x1001_1af4 || visit.identity == 0x1002_1af4 {
            identities += 1
          }
        }
      }
      if bridges != 2 || endpoints != 2 { failures.append("probe-function-population") }
      if pins != 1 { failures.append("probe-interrupt-pin") }
      if identities != 2 { failures.append("probe-endpoint-identities") }

      // The interrupt evidence: every delivery the machine makes on the
      // CPU the case runs on.
      let log = DeviceInterruptLog()
      machine.setInterruptHandler { interrupt in
        if case .line(let vector) = interrupt.source {
          log.append(cpu: interrupt.cpu, vector: vector, sequence: interrupt.sequence)
        }
      }
      machine.restoreInterrupts(0)

      // The wired pin: the asserted level delivers once and is masked in
      // service; completing that exact delivery unmasks, and the still
      // asserted level delivers again.
      guard machine.enableLine(2, target: 0, trigger: .level) else {
        return .notVerified("the machine refused the pin line")
      }
      let beforePin = log.vectors.count
      if !msiEndpoint.setInterruptPin(asserted: true) {
        failures.append("pin-assertion-refused")
      }
      machine.pollInterrupts()
      if log.vectors.count - beforePin != 1 {
        failures.append("pin-first-delivery")
      }
      if !machine.lineInService(2) { failures.append("pin-not-masked-in-service") }
      machine.pollInterrupts()
      if log.vectors.count - beforePin != 1 {
        failures.append("pin-redelivered-while-in-service")
      }
      guard let pinSequence = log.sequence(of: 2) else {
        return .notVerified("the pin delivery carried no sequence")
      }
      if !machine.completeLine(2, sequence: pinSequence) {
        failures.append("pin-completion-refused")
      }
      machine.pollInterrupts()
      if log.vectors.count - beforePin != 2 {
        failures.append("pin-level-redelivery-after-completion")
      }
      if msiEndpoint.setInterruptPin(asserted: false),
        let secondSequence = log.sequence(of: 2)
      {
        _ = machine.completeLine(2, sequence: secondSequence)
        machine.pollInterrupts()
      }
      if log.vectors.count - beforePin != 2 {
        failures.append("pin-deasserted-level-redelivered")
      }

      // MSI: production programming of four vectors, pending while masked,
      // exact delivery after activation, no republication of a substituted
      // message.
      let msiSlot = bridge.messageSlot(requester: msiRequester)
      guard let msiVectors = machine.allocateMessageVectors(slot: msiSlot, count: 4, target: 0),
        let msiAssignment = MsiVectorAssignment(
          count: 4, messageAddress: HostedPCIHostBridge.messageAddress,
          messageData: UInt16(msiVectors[0]))
      else { return .notVerified("the machine refused the MSI vector allocation") }
      let msiCapability = MsiCapability(
        offset: 0x50, capableVectorCount: 4, uses64BitAddress: true,
        perVectorMasking: true, maskOffset: 0x60, pendingOffset: 0x64)
      guard var msiPlatform = HostedPCIMsiConfig(bridge: bridge, requester: msiRequester),
        var msiProgramming = MsiVectorProgramming(
          capability: msiCapability, assignment: msiAssignment)
      else { return .notVerified("the MSI programming sequence could not be built") }
      if !msiProgramming.advance(platform: &msiPlatform) {
        failures.append("msi-programming-sequence")
      }
      if msiEndpoint.signalMessage(2) != .pending {
        failures.append("msi-masked-vector-not-pending")
      }
      guard var msiActivation = MsiVectorActivation(
        capability: msiCapability, assignment: msiAssignment, vector: 2)
      else { return .notVerified("the MSI activation sequence could not be built") }
      if !msiActivation.advance(platform: &msiPlatform) {
        failures.append("msi-activation-sequence")
      }
      let msiBaseline = log.vectors.count
      machine.pollInterrupts()
      if Array(log.vectors[msiBaseline...]) != [msiVectors[2]] {
        failures.append("msi-delivery-exact-on-target")
      }

      // A substituted message is not unmasked by mistake: production
      // activation verifies first and leaves the vector masked.
      if msiEndpoint.signalMessage(1) != .pending {
        failures.append("msi-second-vector-not-pending")
      }
      access.write32(
        segment: bridge.segment, requester: msiRequester, offset: 0x5c, value: 0)
      guard var wrongActivation = MsiVectorActivation(
        capability: msiCapability, assignment: msiAssignment, vector: 1)
      else { return .notVerified("the MSI activation sequence could not be rebuilt") }
      if wrongActivation.advance(platform: &msiPlatform) {
        failures.append("msi-substituted-message-activated")
      }
      machine.pollInterrupts()
      if Array(log.vectors[msiBaseline...]) != [msiVectors[2]] {
        failures.append("msi-substituted-message-delivered")
      }

      // MSI-X: batch programming leaves entries masked, activation proves
      // and publishes each entry, and delivery is exactly the programmed
      // vector in activation order.
      let msixTable = MsiXBarStructure(barIndex: 0, offset: 0, bytes: 64)
      let msixCapability = MsiXCapability(
        offset: 0x70, tableSize: 4, table: msixTable,
        pendingBits: MsiXBarStructure(barIndex: 0, offset: 4096, bytes: 8))
      let msixSlot = bridge.messageSlot(requester: msixRequester)
      guard let msixVectors = machine.allocateMessageVectors(slot: msixSlot, count: 2, target: 0),
        let firstEntry = MsiXVectorAssignment(
          vector: 0, messageAddress: HostedPCIHostBridge.messageAddress,
          messageData: UInt32(msixVectors[0])),
        let thirdEntry = MsiXVectorAssignment(
          vector: 2, messageAddress: HostedPCIHostBridge.messageAddress,
          messageData: UInt32(msixVectors[1])),
        var msixPlatform = HostedPCIMsiXTable(
          bridge: bridge, requester: msixRequester, capability: msixCapability)
      else { return .notVerified("the machine refused the MSI-X vector allocation") }
      var assignments = [thirdEntry, firstEntry]
      let msixProgrammed: Bool = assignments.withUnsafeMutableBufferPointer { buffer in
        guard var programming = MsiXVectorProgramming(
          capability: msixCapability, assignments: buffer)
        else { return false }
        return programming.advance(platform: &msixPlatform)
      }
      if !msixProgrammed { failures.append("msix-programming-sequence") }
      if msixEndpoint.signalMessage(0) != .pending {
        failures.append("msix-masked-entry-not-pending")
      }
      guard var firstActivation = MsiXEntryActivation(
        capability: msixCapability, assignment: firstEntry),
        var thirdActivation = MsiXEntryActivation(
          capability: msixCapability, assignment: thirdEntry)
      else { return .notVerified("the MSI-X activation sequences could not be built") }
      if !firstActivation.advance(platform: &msixPlatform) {
        failures.append("msix-first-activation")
      }
      machine.pollInterrupts()
      if Array(log.vectors[msiBaseline...]) != [msiVectors[2], msixVectors[0]] {
        failures.append("msix-first-delivery")
      }
      if msixEndpoint.signalMessage(2) != .pending {
        failures.append("msix-third-entry-not-pending")
      }
      if !thirdActivation.advance(platform: &msixPlatform) {
        failures.append("msix-third-activation")
      }
      machine.pollInterrupts()
      if Array(log.vectors[msiBaseline...]) != [msiVectors[2], msixVectors[0], msixVectors[1]] {
        failures.append("msix-delivery-order")
      }

      return deviceOutcome(
        "interrupt-delivery", failures, machineFaults: machine.frameFaultCount)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

func deviceCases() -> [HostedCase] {
  [
    makeInterruptDeliveryCase()
  ]
}
