import TarwinBoot
import Testing

// Device-tree admission fixtures build on the shared flattened-tree
// builder; the `/psci` node sits beside `/cpus` exactly as firmware
// publishes it.

private func psciNode(
  compatible: [String]? = ["arm,psci-1.0"], method: [UInt8]? = nil,
  methodText: String? = "smc", status: String? = nil
) -> BootInventoryTreeNode {
  var node = BootInventoryTreeNode(name: "psci")
  if let compatible {
    node.properties.append(("compatible", bootInventoryTreeList(compatible)))
  }
  if let method {
    node.properties.append(("method", method))
  } else if let methodText {
    node.properties.append(("method", bootInventoryTreeText(methodText)))
  }
  if let status {
    node.properties.append(("status", bootInventoryTreeText(status)))
  }
  return node
}

private func psciTree(_ nodes: [BootInventoryTreeNode]) -> [UInt8] {
  var root = BootInventoryTreeNode(name: "")
  root.children = nodes
  return bootInventoryFlatten(root)
}

private func psciTreeFailure(_ bytes: [UInt8]) -> AArch64PSCITreeFailure? {
  if case .failure(let failure) = admitTreePSCI(HostBytes(Array(bytes))) { return failure }
  return nil
}

private func psciTreeAdmits(_ bytes: [UInt8]) -> Bool {
  guard case .success = admitTreePSCI(HostBytes(Array(bytes))) else { return false }
  return true
}

@Test func aCompletePSCINodeAdmits() {
  #expect(psciTreeAdmits(psciTree([psciNode()])))
  // The 0.2 compatible spelling is the same standardized interface.
  #expect(psciTreeAdmits(psciTree([psciNode(compatible: ["arm,psci-0.2"])])))
  // An explicit okay status is the same evidence as an absent one.
  #expect(psciTreeAdmits(psciTree([psciNode(status: "okay")])))
}

@Test func absentAndDuplicatedNodesAreDistinctEvidence() {
  #expect(psciTreeFailure(psciTree([])) == .absentPSCINode)
  #expect(
    psciTreeFailure(psciTree([psciNode(), psciNode()])) == .duplicatedPSCINode)
}

@Test func compatibleFailuresAreExactEvidence() {
  #expect(
    psciTreeFailure(psciTree([psciNode(compatible: nil)])) == .absentCompatibleProperty)
  #expect(
    psciTreeFailure(psciTree([psciNode(compatible: ["arm,psci"])])) == .unsupportedCompatibleProperty)
  // A list entry cut short before the blob end is malformed, not unknown.
  var truncated = psciNode()
  truncated.properties = [("compatible", Array("arm,psci-1.0".utf8))]
  truncated.properties.append(("method", bootInventoryTreeText("smc")))
  #expect(
    psciTreeFailure(psciTree([truncated])) == .malformedCompatibleProperty)
}

@Test func methodFailuresAreExactEvidence() {
  #expect(
    psciTreeFailure(psciTree([psciNode(methodText: nil)])) == .absentMethodProperty)
  #expect(
    psciTreeFailure(psciTree([psciNode(methodText: "hvc")])) == .nonSMCConduit)
  #expect(
    psciTreeFailure(psciTree([psciNode(method: Array("smc".utf8))])) == .malformedMethodProperty)
}

@Test func aDisabledNodeIsAbsentMechanismEvidence() {
  #expect(
    psciTreeFailure(psciTree([psciNode(status: "disabled")])) == .psciNodeNotOkay)
}

@Test func structurallyMalformedTreesAreNamedExactly() {
  var bytes = psciTree([psciNode()])
  bytes.removeLast(4)
  #expect(psciTreeFailure(bytes) == .malformedTreeStructure)
  #expect(psciTreeFailure([]) == .malformedTreeStructure)
}

@Test func theCollapsingReaderAgreesWithAdmission() {
  #expect(treeSupportsEL2PSCI(HostBytes(Array(psciTree([psciNode()])))))
  #expect(!treeSupportsEL2PSCI(HostBytes(Array(psciTree([psciNode(methodText: "hvc")])))))
}

// ACPI fixed-table admission fixtures. The chain shape mirrors the
// composition fixture: RSDP at 0x800, XSDT at 0x840, MADT at 0x880 and
// the fixed table at 0x900.

private let psciACPIRSDP = 0x800
private let psciACPIXSDT = 0x840
private let psciACPIMADT = 0x880
private let psciACPIFADT = 0x900

private func acpiPutLE(_ memory: inout HostBytes, at offset: Int, value: UInt64, width: Int) {
  for index in 0..<width {
    memory.putByte(
      UInt64(offset + index), value: UInt8(truncatingIfNeeded: value >> UInt64(8 * index)))
  }
}

private func acpiChecksum(_ memory: inout HostBytes, start: Int, length: Int, checksumOffset: Int) {
  memory.putByte(UInt64(start + checksumOffset), value: 0)
  var sum: UInt8 = 0
  for index in 0..<length { sum &+= memory.byteAt(UInt64(start + index)) }
  memory.putByte(UInt64(start + checksumOffset), value: 0 &- sum)
}

private func psciACPIMemory(
  armBootFlags: UInt16 = 1, fadtBytes: Int = 116, includeFADT: Bool = true,
  duplicateFADT: Bool = false
) -> HostBytes {
  var memory = HostBytes(count: 0x2000)

  acpiPutLE(&memory, at: psciACPIRSDP, value: ACPIFirmwareTableLayout.rsdpSignature, width: 8)
  acpiPutLE(&memory, at: psciACPIRSDP + 15, value: 2, width: 1)
  acpiPutLE(&memory, at: psciACPIRSDP + 20, value: ACPIFirmwareTableLayout.rsdpBytes, width: 4)
  acpiPutLE(&memory, at: psciACPIRSDP + 24, value: UInt64(psciACPIXSDT), width: 8)
  acpiChecksum(&memory, start: psciACPIRSDP, length: 20, checksumOffset: 8)
  acpiChecksum(&memory, start: psciACPIRSDP, length: 36, checksumOffset: 32)

  var entries = [psciACPIMADT]
  if includeFADT {
    entries.append(psciACPIFADT)
    if duplicateFADT { entries.append(psciACPIFADT + 0x100) }
  }
  let xsdtBytes = 36 + 8 * entries.count
  acpiPutLE(&memory, at: psciACPIXSDT, value: UInt64(ACPIFirmwareTableLayout.xsdtSignature), width: 4)
  acpiPutLE(&memory, at: psciACPIXSDT + 4, value: UInt64(xsdtBytes), width: 4)
  acpiPutLE(&memory, at: psciACPIXSDT + 8, value: 2, width: 1)
  for (index, entry) in entries.enumerated() {
    acpiPutLE(&memory, at: psciACPIXSDT + 36 + 8 * index, value: UInt64(entry), width: 8)
  }
  acpiChecksum(&memory, start: psciACPIXSDT, length: xsdtBytes, checksumOffset: 9)

  // The MADT must validate as a child envelope even though PSCI discovery
  // never interprets it; a minimal empty-record table is enough.
  let madtBytes = 44
  acpiPutLE(&memory, at: psciACPIMADT, value: UInt64(ACPIFirmwareTableLayout.madtSignature), width: 4)
  acpiPutLE(&memory, at: psciACPIMADT + 4, value: UInt64(madtBytes), width: 4)
  acpiPutLE(&memory, at: psciACPIMADT + 8, value: 6, width: 1)
  acpiChecksum(&memory, start: psciACPIMADT, length: madtBytes, checksumOffset: 9)

  for table in [psciACPIFADT, psciACPIFADT + 0x100] where includeFADT {
    acpiPutLE(&memory, at: table, value: 0x5043_4146, width: 4)
    acpiPutLE(&memory, at: table + 4, value: UInt64(fadtBytes), width: 4)
    acpiPutLE(&memory, at: table + 8, value: 6, width: 1)
    acpiPutLE(&memory, at: table + 109, value: UInt64(armBootFlags), width: 2)
    acpiChecksum(&memory, start: table, length: fadtBytes, checksumOffset: 9)
  }
  return memory
}

private func psciACPIFailure(_ memory: HostBytes) -> AArch64PSCIACPIFailure? {
  if case .failure(let failure) = admitACPIAArch64PSCI(memory, rsdp: UInt64(psciACPIRSDP)) {
    return failure
  }
  return nil
}

@Test func aCompliantSMCFixedTableAdmits() {
  #expect(psciACPIFailure(psciACPIMemory()) == nil)
}

@Test func theFixedTableIsRequiredExactlyOnce() {
  #expect(psciACPIFailure(psciACPIMemory(includeFADT: false)) == .missingFADT)
  #expect(
    psciACPIFailure(psciACPIMemory(duplicateFADT: true)) == .duplicateFADT(entryIndex: 2))
}

@Test func flagEvidenceIsExact() {
  #expect(psciACPIFailure(psciACPIMemory(armBootFlags: 0)) == .psciNotCompliant)
  #expect(psciACPIFailure(psciACPIMemory(armBootFlags: 3)) == .psciConduitNotSMC)
  #expect(
    psciACPIFailure(psciACPIMemory(armBootFlags: 5))
      == .nonzeroARMBootArchitectureReserved(bits: 4))
}

@Test func tableEnvelopeFailuresAreExactEvidence() {
  #expect(
    psciACPIFailure(psciACPIMemory(fadtBytes: 109)) == .fadtHeaderTooSmall(length: 109))
  var corrupt = psciACPIMemory()
  corrupt.putByte(UInt64(psciACPIFADT + 40), value: corrupt.byteAt(UInt64(psciACPIFADT + 40)) &+ 1)
  #expect(psciACPIFailure(corrupt) == .fadtChecksumMismatch)
}

@Test func chainFailuresKeepTheirUnchangedEvidence() {
  if case .failure(let failure) = admitACPIAArch64PSCI(HostBytes(count: 0x2000), rsdp: 0) {
    #expect(failure == .firmware(.nullRSDP))
  } else {
    Issue.record("a null RSDP admitted")
  }
  var badRevision = psciACPIMemory()
  badRevision.putByte(UInt64(psciACPIRSDP + 15), value: 0)
  #expect(
    psciACPIFailure(badRevision) == .firmware(.unsupportedRSDPRevision(0)))
}
