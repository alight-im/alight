import TarwinArchHostedMachine
import TarwinDevice

// Section 19.2 and 19.6 on the hosted machine: tarwin-device's reset,
// MSI and MSI-X sequencers run against the hosted PCI Express hierarchy.
// These adapters only translate the protocol's accesses into ECAM and BAR
// accesses; the sequencing, retries and exact verification remain
// tarwin-device's own code.

/// The ECAM offset of a requester identifier in a bridge whose first bus is
/// not necessarily zero.
private func hostedPCIConfigurationOffset(
  firstBus: UInt8, requester: UInt16
) -> UInt64? {
  let bus = UInt8(truncatingIfNeeded: requester >> 8)
  guard bus >= firstBus else { return nil }
  let device = UInt64((requester >> 3) & 0x1f)
  let function = UInt64(requester & 7)
  return UInt64(bus - firstBus) << 20 | device << 15 | function << 12
}

private func hostedPCIAccessValid(_ offset: UInt32, width: Int) -> Bool {
  (width == 1 || width == 2 || width == 4)
    && offset < 4096
    && UInt64(offset) + UInt64(width) <= 4096
    && (width == 1 || offset % UInt32(width) == 0)
}

/// Mediated configuration access for one function's reset sequences. The
/// requester identifiers are those at which enumeration placed the function
/// and the bridge above it; like the hardware access they represent, this
/// value is for the topology its creator enumerated.
public struct HostedPCIResetBus: Sendable {
  public let machine: HostedMachine
  public let configuration: HostedPCIConfigurationWindow
  public let functionOffset: UInt64
  public let bridgeOffset: UInt64?

  public init?(
    machine: HostedMachine, bridge: HostedPCIHostBridge,
    functionRequester: UInt16, bridgeRequester: UInt16?
  ) {
    guard let function = hostedPCIConfigurationOffset(
      firstBus: bridge.firstBus, requester: functionRequester)
    else { return nil }
    var above: UInt64?
    if let bridgeRequester {
      guard let offset = hostedPCIConfigurationOffset(
        firstBus: bridge.firstBus, requester: bridgeRequester)
      else { return nil }
      above = offset
    }
    self.machine = machine
    configuration = bridge.configuration
    functionOffset = function
    bridgeOffset = above
  }

  private func base(of target: PciResetTarget) -> UInt64? {
    switch target {
    case .function: functionOffset
    case .bridge: bridgeOffset
    }
  }

  public func now() -> UInt64 { machine.counter() }

  public mutating func read32(_ target: PciResetTarget, _ offset: UInt32) -> UInt32? {
    guard hostedPCIAccessValid(offset, width: 4), let base = base(of: target),
      let value = configuration.loadIfPresent(offset: base + UInt64(offset), width: 4)
    else { return nil }
    return UInt32(truncatingIfNeeded: value)
  }

  public mutating func write32(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt32) {
    guard hostedPCIAccessValid(offset, width: 4), let base = base(of: target) else { return }
    configuration.store(offset: base + UInt64(offset), width: 4, value: UInt64(value))
  }

  public mutating func write16(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt16) {
    guard hostedPCIAccessValid(offset, width: 2), let base = base(of: target) else { return }
    configuration.store(offset: base + UInt64(offset), width: 2, value: UInt64(value))
  }
}

extension HostedPCIResetBus: PciResetBus {}

/// MSI configuration access for one hosted PCI function.
public struct HostedPCIMsiConfig: Sendable {
  public let configuration: HostedPCIConfigurationWindow
  public let functionOffset: UInt64

  public init?(bridge: HostedPCIHostBridge, requester: UInt16) {
    guard let offset = hostedPCIConfigurationOffset(
      firstBus: bridge.firstBus, requester: requester)
    else { return nil }
    configuration = bridge.configuration
    functionOffset = offset
  }

  private func read(_ offset: UInt32, width: Int) -> UInt64? {
    guard hostedPCIAccessValid(offset, width: width) else { return nil }
    return configuration.loadIfPresent(offset: functionOffset + UInt64(offset), width: width)
  }

  private func write(_ offset: UInt32, width: Int, value: UInt64) {
    guard hostedPCIAccessValid(offset, width: width) else { return }
    configuration.store(offset: functionOffset + UInt64(offset), width: width, value: value)
  }

  private func readControl(_ capability: MsiCapability) -> UInt16? {
    guard let value = read(capability.controlOffset, width: 2) else { return nil }
    return UInt16(truncatingIfNeeded: value)
  }

  private func writeControl(_ capability: MsiCapability, _ value: UInt16) {
    write(capability.controlOffset, width: 2, value: UInt64(value))
  }

  private func messageReadsBack(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    guard let low = read(capability.messageAddressLowOffset, width: 4),
      UInt32(truncatingIfNeeded: low) == UInt32(truncatingIfNeeded: assignment.messageAddress)
    else { return false }
    if capability.uses64BitAddress {
      guard let highOffset = capability.messageAddressHighOffset,
        let high = read(highOffset, width: 4),
        UInt32(truncatingIfNeeded: high) == UInt32(truncatingIfNeeded: assignment.messageAddress >> 32)
      else { return false }
    } else if assignment.messageAddress > 0xffff_ffff {
      return false
    }
    guard let data = read(capability.messageDataOffset, width: 2),
      UInt16(truncatingIfNeeded: data) == assignment.messageData,
      let control = readControl(capability)
    else { return false }
    return control & 0x70 == assignment.multipleMessageExponent << 4
  }

  private func maskReadsBack(
    capability: MsiCapability, mask: UInt32, required: UInt32, cleared: UInt32 = 0
  ) -> Bool {
    guard let maskOffset = capability.maskOffset,
      let value = read(maskOffset, width: 4)
    else { return false }
    let current = UInt32(truncatingIfNeeded: value)
    return current & mask == required && current & cleared == 0
  }
}

extension HostedPCIMsiConfig: MsiConfigPlatform {
  public mutating func disableMsi(capability: MsiCapability) -> Bool {
    guard let control = readControl(capability) else { return false }
    let desired = control & ~1
    writeControl(capability, desired)
    return readControl(capability) == desired
  }

  public mutating func writeMessageAddress(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    if !capability.uses64BitAddress, assignment.messageAddress > 0xffff_ffff { return false }
    write(
      capability.messageAddressLowOffset, width: 4,
      value: UInt64(UInt32(truncatingIfNeeded: assignment.messageAddress)))
    if capability.uses64BitAddress, let highOffset = capability.messageAddressHighOffset {
      write(
        highOffset, width: 4,
        value: UInt64(UInt32(truncatingIfNeeded: assignment.messageAddress >> 32)))
    }
    guard let low = read(capability.messageAddressLowOffset, width: 4),
      UInt32(truncatingIfNeeded: low) == UInt32(truncatingIfNeeded: assignment.messageAddress)
    else { return false }
    if capability.uses64BitAddress {
      guard let highOffset = capability.messageAddressHighOffset,
        let high = read(highOffset, width: 4),
        UInt32(truncatingIfNeeded: high)
          == UInt32(truncatingIfNeeded: assignment.messageAddress >> 32)
      else { return false }
    }
    return true
  }

  public mutating func writeMessageData(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    write(capability.messageDataOffset, width: 2, value: UInt64(assignment.messageData))
    guard let data = read(capability.messageDataOffset, width: 2) else { return false }
    return UInt16(truncatingIfNeeded: data) == assignment.messageData
  }

  public mutating func writeMultipleMessageCount(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    guard let control = readControl(capability), control & 1 == 0 else { return false }
    let desired = control & ~0x70 | assignment.multipleMessageExponent << 4
    writeControl(capability, desired)
    guard let readback = readControl(capability) else { return false }
    return readback & 1 == 0 && readback & 0x70 == assignment.multipleMessageExponent << 4
  }

  public mutating func verifyMessage(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    messageReadsBack(capability: capability, assignment: assignment)
  }

  public mutating func maskAllocatedVectors(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    guard capability.perVectorMasking, let maskOffset = capability.maskOffset,
      let old = read(maskOffset, width: 4)
    else { return false }
    let desired = UInt32(truncatingIfNeeded: old) | assignment.allocationMask
    write(maskOffset, width: 4, value: UInt64(desired))
    return maskReadsBack(
      capability: capability, mask: assignment.allocationMask, required: assignment.allocationMask)
  }

  public mutating func enableMsi(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool {
    guard let control = readControl(capability),
      control & 0x70 == assignment.multipleMessageExponent << 4
    else { return false }
    writeControl(capability, control | 1)
    guard let readback = readControl(capability) else { return false }
    return readback & 1 != 0 && readback & 0x70 == assignment.multipleMessageExponent << 4
  }

  public mutating func unmaskVector(
    capability: MsiCapability, assignment: MsiVectorAssignment, vector: UInt16
  ) -> Bool {
    guard vector < assignment.count,
      messageReadsBack(capability: capability, assignment: assignment),
      let maskOffset = capability.maskOffset,
      let old = read(maskOffset, width: 4)
    else { return false }
    let bit = UInt32(1) << UInt32(vector)
    let current = UInt32(truncatingIfNeeded: old)
    if current & bit == 0 { return true }
    write(maskOffset, width: 4, value: UInt64(current & ~bit))
    return maskReadsBack(capability: capability, mask: bit, required: 0, cleared: bit)
      && messageReadsBack(capability: capability, assignment: assignment)
  }
}

/// MSI-X configuration and in-BAR table access for one hosted PCI function.
/// BAR addresses are read from the function on every access: the model
/// therefore tests the same ordering and resource bookkeeping a kernel uses
/// on hardware rather than a memorized pointer that a reset could stale.
public struct HostedPCIMsiXTable: Sendable {
  public let bridge: HostedPCIHostBridge
  public let configuration: HostedPCIConfigurationWindow
  public let memory: HostedPCIMemoryWindow
  public let functionOffset: UInt64
  public let controlOffset: UInt32

  public init?(bridge: HostedPCIHostBridge, requester: UInt16, capability: MsiXCapability) {
    guard let function = hostedPCIConfigurationOffset(
      firstBus: bridge.firstBus, requester: requester),
      let memory = bridge.memoryWindow(at: bridge.memoryBase, byteCount: bridge.memoryBytes)
    else { return nil }
    self.bridge = bridge
    configuration = bridge.configuration
    self.memory = memory
    functionOffset = function
    controlOffset = capability.offset + 2
  }

  private func readConfig(_ offset: UInt32, width: Int) -> UInt64? {
    guard hostedPCIAccessValid(offset, width: width) else { return nil }
    return configuration.loadIfPresent(offset: functionOffset + UInt64(offset), width: width)
  }

  private func writeConfig(_ offset: UInt32, width: Int, value: UInt64) {
    guard hostedPCIAccessValid(offset, width: width) else { return }
    configuration.store(offset: functionOffset + UInt64(offset), width: width, value: value)
  }

  private func readControl() -> UInt16? {
    guard let value = readConfig(controlOffset, width: 2) else { return nil }
    return UInt16(truncatingIfNeeded: value)
  }

  private func writeControl(_ value: UInt16) {
    writeConfig(controlOffset, width: 2, value: UInt64(value))
  }

  /// The bus address in a memory BAR, nil when the BAR is absent, not memory,
  /// reserved, or a malformed 64-bit pair.
  private func barBase(_ index: UInt8) -> UInt64? {
    guard index < 6 else { return nil }
    let offset = 0x10 + UInt32(index) * 4
    guard let lowValue = readConfig(offset, width: 4) else { return nil }
    let low = UInt32(truncatingIfNeeded: lowValue)
    guard low & 1 == 0 else { return nil }
    let type = low >> 1 & 3
    let lowBase = UInt64(low & 0xffff_fff0)
    switch type {
    case 0:
      return lowBase
    case 2:
      guard index < 5, let highValue = readConfig(offset + 4, width: 4) else { return nil }
      return UInt64(UInt32(truncatingIfNeeded: highValue)) << 32 | lowBase
    default:
      return nil
    }
  }

  private func tableWordOffset(
    table: MsiXBarStructure, vector: UInt16, word: UInt16
  ) -> UInt64? {
    guard vector < 2048, word < 4 else { return nil }
    let relative = UInt64(vector) * 16 + UInt64(word) * 4
    guard relative <= table.bytes, 4 <= table.bytes - relative else { return nil }
    let (insideBar, insideOverflow) = table.offset.addingReportingOverflow(relative)
    guard !insideOverflow, let base = barBase(table.barIndex) else { return nil }
    let (address, addressOverflow) = base.addingReportingOverflow(insideBar)
    guard !addressOverflow, address >= memory.base else { return nil }
    let offset = address - memory.base
    guard offset <= bridge.memoryBytes, 4 <= bridge.memoryBytes - offset else { return nil }
    return offset
  }

  private func writeEntryWord(
    table: MsiXBarStructure, vector: UInt16, word: UInt16, value: UInt32
  ) -> Bool {
    guard let offset = tableWordOffset(table: table, vector: vector, word: word) else {
      return false
    }
    memory.store(offset: offset, width: 4, value: UInt64(value))
    return true
  }

  private func readEntryWord(
    table: MsiXBarStructure, vector: UInt16, word: UInt16
  ) -> UInt32? {
    guard let offset = tableWordOffset(table: table, vector: vector, word: word) else {
      return nil
    }
    return UInt32(truncatingIfNeeded: memory.load(offset: offset, width: 4))
  }

  private func entryReadsBack(
    table: MsiXBarStructure, assignment: MsiXVectorAssignment, masked: Bool?
  ) -> Bool {
    let words = assignment.maskedEntryWords
    guard readEntryWord(table: table, vector: assignment.vector, word: 0) == words.0,
      readEntryWord(table: table, vector: assignment.vector, word: 1) == words.1,
      readEntryWord(table: table, vector: assignment.vector, word: 2) == words.2,
      let control = readEntryWord(table: table, vector: assignment.vector, word: 3),
      control & ~1 == 0
    else { return false }
    switch masked {
    case .some(true): return control == 1
    case .some(false): return control == 0
    case nil: return control == 0 || control == 1
    }
  }
}

extension HostedPCIMsiXTable: MsiXTablePlatform {
  public mutating func setFunctionMask() -> Bool {
    guard let control = readControl() else { return false }
    let desired = control | 0x4000
    writeControl(desired)
    return readControl() == desired
  }

  public mutating func writeMaskedEntry(
    table: MsiXBarStructure, assignment: MsiXVectorAssignment
  ) -> Bool {
    let words = assignment.maskedEntryWords
    guard writeEntryWord(table: table, vector: assignment.vector, word: 0, value: words.0),
      writeEntryWord(table: table, vector: assignment.vector, word: 1, value: words.1),
      writeEntryWord(table: table, vector: assignment.vector, word: 2, value: words.2),
      writeEntryWord(table: table, vector: assignment.vector, word: 3, value: words.3)
    else { return false }
    return entryReadsBack(table: table, assignment: assignment, masked: true)
  }

  public mutating func verifyMaskedEntry(
    table: MsiXBarStructure, assignment: MsiXVectorAssignment
  ) -> Bool {
    entryReadsBack(table: table, assignment: assignment, masked: true)
  }

  public mutating func enableAndClearFunctionMask() -> Bool {
    guard let control = readControl() else { return false }
    let desired = control & ~0x4000 | 0x8000
    writeControl(desired)
    return readControl() == desired
  }

  public mutating func maskEntry(table: MsiXBarStructure, vector: UInt16) -> Bool {
    guard let control = readEntryWord(table: table, vector: vector, word: 3), control & ~1 == 0
    else { return false }
    guard writeEntryWord(table: table, vector: vector, word: 3, value: control | 1),
      let readback = readEntryWord(table: table, vector: vector, word: 3)
    else { return false }
    return readback == control | 1
  }

  public mutating func unmaskEntry(table: MsiXBarStructure, assignment: MsiXVectorAssignment) -> Bool {
    guard entryReadsBack(table: table, assignment: assignment, masked: nil),
      let control = readEntryWord(table: table, vector: assignment.vector, word: 3)
    else { return false }
    if control == 0 { return true }
    guard control == 1,
      writeEntryWord(table: table, vector: assignment.vector, word: 3, value: 0)
    else { return false }
    return entryReadsBack(table: table, assignment: assignment, masked: false)
  }
}
