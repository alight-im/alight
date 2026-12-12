import TarwinDevice
import TarwinDeviceKit
import XCTest

private func rebarHeader(next: UInt32 = 0, id: UInt32 = 0x0015) -> UInt32 {
  id | (1 << 16) | (next << 20)
}

private func rebarControl(
  bar: UInt32, entries: UInt32, size: UInt32, first: Bool = true
) -> UInt32 {
  bar | (first ? entries << 5 : 0) | size << 8
}

private func rebarCapability(sizes: UInt32) -> UInt32 {
  sizes << 4
}

private func singleEntryChain(
  capability: UInt32? = nil, control: UInt32? = nil, offset: UInt32 = 0x100
) -> (UInt32) -> UInt32? {
  let capability = capability ?? rebarCapability(sizes: 0x29)
  let control = control ?? rebarControl(bar: 2, entries: 1, size: 3)
  return { at in
    if at == offset { return rebarHeader() }
    if at == offset + 4 { return capability }
    if at == offset + 8 { return control }
    return nil
  }
}

final class PciResizableBarCapabilityTests: XCTestCase {
  private func scanAndDecode(
    _ read: @escaping (UInt32) -> UInt32?
  ) -> Result<PciResizableBarConfigurationFacts, PciResizableBarDiscoveryRejection> {
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, width in
      width == 4 ? read(offset) : nil
    }) {
    case .success(let capabilities):
      return PciResizableBarConfigurationFacts.decode(capabilities: capabilities, read: read)
    case .failure(.malformedConfigurationRead):
      return .failure(.malformedConfigurationRead)
    case .failure(.malformedExtendedCapabilityList):
      return .failure(.malformedExtendedCapabilityList)
    case .failure(.capabilityListCycle):
      return .failure(.capabilityListCycle)
    case .failure(.duplicateCapabilities):
      return .failure(.duplicateCapabilities)
    }
  }

  func testScanUsesExactVariableProtectionAndDecodePreservesEntries() {
    let read: (UInt32) -> UInt32? = { offset in
      switch offset {
      case 0x100: return rebarHeader()
      case 0x104: return rebarCapability(sizes: 0x29)
      case 0x108: return rebarControl(bar: 2, entries: 2, size: 3)
      case 0x10c: return rebarCapability(sizes: 0x11)
      case 0x110: return rebarControl(bar: 5, entries: 0, size: 4, first: false)
      default: return nil
      }
    }

    let capabilities: PciConfigSecurityCapabilityList
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, width in
      width == 4 ? read(offset) : nil
    }) {
    case .success(let found): capabilities = found
    case .failure(let rejection): return XCTFail("scan rejected: \(rejection)")
    }
    XCTAssertEqual(capabilities.count, 1)
    XCTAssertEqual(capabilities[0].kind, .resizableBar)
    XCTAssertEqual(capabilities[0].protectedBytes.length, 20)

    guard let filter = PciConfigWriteFilter(
      headerType: 0, securityCapabilities: Array(capabilities), writableRegisters: [])
    else { return XCTFail("write filter rejected exact Resizable BAR block") }
    for offset in stride(from: UInt32(0x100), through: 0x110, by: 4) {
      XCTAssertFalse(filter.bytesAreOutsideProtectedExtents(offset: offset, width: 4))
    }
    XCTAssertTrue(filter.bytesAreOutsideProtectedExtents(offset: 0x114, width: 4))

    switch PciResizableBarConfigurationFacts.decode(capabilities: capabilities, read: read) {
    case .success(let facts):
      let capability = facts.capability
      XCTAssertEqual(capability?.entries.count, 2)
      let first = capability?.entries[ordinal: 0]
      let second = capability?.entries[ordinal: 1]
      XCTAssertEqual(first?.barIndex, 2)
      XCTAssertEqual(first?.supportedSizes, 0x29)
      XCTAssertEqual(first?.currentSizeEncoding, 3)
      XCTAssertEqual(first?.currentBytes, UInt64(8) << 20)
      XCTAssertEqual(second?.barIndex, 5)
      XCTAssertEqual(second?.supportedSizes, 0x11)
      XCTAssertEqual(second?.currentSizeEncoding, 4)
      XCTAssertEqual(capability?.entries.entry(forBar: 5)?.controlOffset, 0x110)
    case .failure(let rejection):
      XCTFail("decode rejected: \(rejection)")
    }
  }

  func testDecodeRejectsMalformedEntriesFailClosed() {
    let malformed: [(String, UInt32, UInt32)] = [
      ("capability reserved bit", rebarCapability(sizes: 0x29) | 1,
        rebarControl(bar: 2, entries: 1, size: 3)),
      ("control reserved bit", rebarCapability(sizes: 0x29),
        rebarControl(bar: 2, entries: 1, size: 3) | 0x2000),
      ("unsupported current size", rebarCapability(sizes: 0x29),
        rebarControl(bar: 2, entries: 1, size: 4)),
    ]
    for (name, capability, control) in malformed {
      switch scanAndDecode(singleEntryChain(capability: capability, control: control)) {
      case .failure(.malformedResizableBarCapability): break
      case .success: XCTFail("\(name) decoded")
      case .failure(let rejection): XCTFail("\(name) produced \(rejection)")
      }
    }

    // A zero supported-size vector is not a meaningful resizable BAR entry.
    switch scanAndDecode(singleEntryChain(capability: 0)) {
    case .failure(.malformedResizableBarCapability): break
    default: XCTFail("empty supported-size vector decoded")
    }

    // Two entries naming one BAR are ambiguous ownership, not a choice.
    let duplicateBars: (UInt32) -> UInt32? = { offset in
      switch offset {
      case 0x100: return rebarHeader()
      case 0x104: return rebarCapability(sizes: 0x29)
      case 0x108: return rebarControl(bar: 2, entries: 2, size: 3)
      case 0x10c: return rebarCapability(sizes: 0x29)
      case 0x110: return rebarControl(bar: 2, entries: 0, size: 3, first: false)
      default: return nil
      }
    }
    switch scanAndDecode(duplicateBars) {
    case .failure(.malformedResizableBarCapability): break
    default: XCTFail("duplicate BAR indices decoded")
    }
  }

  func testCapabilityFactsRejectControlOffsetsOutsideTheirEnumeratedPairs() {
    var entries = PciResizableBarEntrySet()
    XCTAssertTrue(entries.insert(PciResizableBarEntryFacts(
      controlOffset: 0x108,
      capabilityRawValue: rebarCapability(sizes: 0x29),
      controlRawValue: rebarControl(bar: 2, entries: 1, size: 3),
      firstEntry: true, entryCount: 1)!))
    XCTAssertNotNil(PciResizableBarCapabilityFacts(offset: 0x100, entries: entries))
    // The same entry evidence is not valid for a capability at 0x104: there
    // the first control pair is 0x108/0x10c. Fabricating the old 0x108 control
    // would overlap the capability dword rather than name BAR control.
    XCTAssertNil(PciResizableBarCapabilityFacts(offset: 0x104, entries: entries))
  }

  func testScanRejectsImpossibleEntryCountBeforeProtectionExists() {
    let zeroCount = singleEntryChain(control: rebarControl(bar: 2, entries: 0, size: 3))
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, width in
      width == 4 ? zeroCount(offset) : nil
    }) {
    case .failure(.malformedExtendedCapabilityList): break
    default: XCTFail("zero-entry Resizable BAR capability admitted")
    }
  }

  func testStandaloneDiscoveryTreatsInitialAllOnesAsExactAbsence() {
    switch PciResizableBarConfigurationFacts.discover(read: { _ in 0xffff_ffff }) {
    case .success(let facts):
      XCTAssertNil(facts.capability)
      XCTAssertNil(facts.vfCapability)
    case .failure(let rejection):
      XCTFail("initial extended-space absence rejected: \(rejection)")
    }
  }

  func testEntryWhoseMinimumControlPairCannotFitIsChainMalformedNotAFault() {
    let read: (UInt32) -> UInt32? = { offset in
      offset == 0xffc ? rebarHeader() : nil
    }
    // Enumeration starts at the architected first-header position, so link
    // there directly. The capability at 0xffc cannot contain even its first
    // capability/control pair inside the 4 KiB space; this is malformed chain
    // evidence before any out-of-space configuration transaction is issued.
    let chain: (UInt32) -> UInt32? = { offset in
      if offset == 0x100 { return 0x1234 | (1 << 16) | (0xffc << 20) }
      return read(offset)
    }
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, width in
      width == 4 ? chain(offset) : nil
    }) {
    case .failure(.malformedExtendedCapabilityList): break
    case .failure(let rejection): XCTFail("impossible tail produced \(rejection)")
    case .success: XCTFail("impossible tail capability admitted")
    }
  }

  func testSecurityScanWalksMoreUnknownCapabilitiesThanItsStorageCapacity() {
    // The protected-capability list holds 64 entries, but the chain-walk
    // bound is architectural. Sixty-five unknown vendor capabilities are
    // still a valid prefix and must not be mistaken for a cycle before the
    // real Resizable BAR capability is reached.
    let rebarAt = UInt32(0x100 + 65 * 8)
    let read: (UInt32) -> UInt32? = { offset in
      if offset >= 0x100, offset < rebarAt, (offset - 0x100) % 8 == 0 {
        let index = Int((offset - 0x100) / 8)
        let next = index == 64 ? rebarAt : offset + 8
        return 0x000b | (1 << 16) | (next << 20)
      }
      switch offset {
      case rebarAt: return rebarHeader()
      case rebarAt + 4: return rebarCapability(sizes: 0x29)
      case rebarAt + 8: return rebarControl(bar: 2, entries: 1, size: 3)
      default: return nil
      }
    }
    switch scanAndDecode(read) {
    case .success(let facts):
      XCTAssertEqual(facts.capability?.offset, rebarAt)
      XCTAssertEqual(facts.capability?.entries.entry(forBar: 2)?.currentSizeEncoding, 3)
    case .failure(let rejection):
      XCTFail("valid long unknown-capability prefix rejected: \(rejection)")
    }
  }

  func testCapabilityAtDwordAlignedNonPairAlignedOffsetDecodes() {
    // The first extended capability always starts at 0x100, but a later one
    // is only dword aligned. A 12-byte vendor-specific capability therefore
    // places Resizable BAR at 0x10c and its first control dword at 0x114,
    // four bytes modulo the eight-byte pair stride rather than zero.
    let read: (UInt32) -> UInt32? = { offset in
      switch offset {
      // Vendor-specific extended capability, length 12, followed at 0x10c.
      case 0x100: return 0x000b | (1 << 16) | (0x10c << 20)
      case 0x104: return 0x1af4 | (0xc << 20)
      case 0x10c: return rebarHeader()
      case 0x110: return rebarCapability(sizes: 0x29)
      case 0x114: return rebarControl(bar: 2, entries: 1, size: 3)
      default: return nil
      }
    }
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, width in
      width == 4 ? read(offset) : nil
    }) {
    case .success(let capabilities):
      XCTAssertEqual(capabilities.count, 1)
      XCTAssertEqual(capabilities[0].offset, 0x10c)
      XCTAssertEqual(capabilities[0].protectedBytes.base, 0x10c)
      XCTAssertEqual(capabilities[0].protectedBytes.length, 12)
    case .failure(let rejection):
      XCTFail("dword-aligned scan rejected: \(rejection)")
    }
    switch scanAndDecode(read) {
    case .success(let facts):
      XCTAssertEqual(facts.capability?.offset, 0x10c)
      XCTAssertEqual(facts.capability?.entries.entry(forBar: 2)?.controlOffset, 0x114)
    case .failure(let rejection):
      XCTFail("dword-aligned Resizable BAR rejected: \(rejection)")
    }
  }

  func testPhysicalAndVfCapabilitiesDecodeSeparatelyWithExactKinds() {
    let read: (UInt32) -> UInt32? = { offset in
      switch offset {
      case 0x100: return rebarHeader(next: 0x120)
      case 0x104: return rebarCapability(sizes: 0x29)
      case 0x108: return rebarControl(bar: 2, entries: 1, size: 3)
      case 0x120: return rebarHeader(id: 0x0024)
      case 0x124: return rebarCapability(sizes: 0x11)
      case 0x128: return rebarControl(bar: 4, entries: 1, size: 4)
      default: return nil
      }
    }
    switch scanAndDecode(read) {
    case .success(let facts):
      XCTAssertEqual(facts.capability?.virtualFunctions, false)
      XCTAssertEqual(facts.capability?.entries.entry(forBar: 2)?.controlOffset, 0x108)
      XCTAssertEqual(facts.vfCapability?.virtualFunctions, true)
      XCTAssertEqual(facts.vfCapability?.entries.entry(forBar: 4)?.controlOffset, 0x128)
    case .failure(let rejection):
      XCTFail("mixed physical/VF decode rejected: \(rejection)")
    }

    let duplicateVf: (UInt32) -> UInt32? = { offset in
      switch offset {
      case 0x100: return rebarHeader(next: 0x120, id: 0x0024)
      case 0x104: return rebarCapability(sizes: 0x11)
      case 0x108: return rebarControl(bar: 4, entries: 1, size: 4)
      case 0x120: return rebarHeader(id: 0x0024)
      case 0x124: return rebarCapability(sizes: 0x11)
      case 0x128: return rebarControl(bar: 5, entries: 1, size: 4)
      default: return nil
      }
    }
    switch scanAndDecode(duplicateVf) {
    case .failure(.duplicateCapabilities): break
    default: XCTFail("duplicate VF Resizable BAR capabilities decoded")
    }
  }
}

private final class ResizableBarMachine {
  struct Write: Equatable {
    let offset: UInt32
    let value: UInt32
  }

  var dwords: [UInt32: UInt32]
  var writes: [Write] = []
  var dropReads = false
  var failWrites = false
  var rewriteReadback = false

  init(dwords: [UInt32: UInt32]) {
    self.dwords = dwords
  }

  func read(_ offset: UInt32) -> UInt32? {
    guard !dropReads else { return nil }
    if rewriteReadback, offset == 0x108 { return dwords[offset].map { $0 ^ 0x100 } }
    return dwords[offset] ?? 0
  }

  func write(_ offset: UInt32, _ value: UInt32) -> Bool {
    guard !failWrites else { return false }
    writes.append(Write(offset: offset, value: value))
    dwords[offset] = value
    return true
  }
}

private struct ResizableBarAccess: PciResizableBarConfigAccess {
  let machine: ResizableBarMachine

  mutating func read32(_ offset: UInt32) -> UInt32? {
    machine.read(offset)
  }

  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    machine.write(offset, value)
  }
}

private func programmingFacts(current: UInt32 = 3) -> PciResizableBarCapabilityFacts {
  var entries = PciResizableBarEntrySet()
  XCTAssertTrue(entries.insert(PciResizableBarEntryFacts(
    controlOffset: 0x108,
    capabilityRawValue: rebarCapability(sizes: 0x29),
    controlRawValue: rebarControl(bar: 2, entries: 1, size: current),
    firstEntry: true, entryCount: 1)!))
  return PciResizableBarCapabilityFacts(offset: 0x100, entries: entries)!
}

final class PciResizableBarProgrammingTests: XCTestCase {
  private func makeMachine(control: UInt32? = nil) -> ResizableBarMachine {
    ResizableBarMachine(dwords: [
      0x108: control ?? rebarControl(bar: 2, entries: 1, size: 3)
    ])
  }

  func testResizeWritesOnlySizeFieldAndVerifiesExactReadback() {
    let machine = makeMachine()
    var programmer = PciResizableBarProgrammer(
      access: ResizableBarAccess(machine: machine), facts: programmingFacts())

    XCTAssertEqual(programmer.resize(barIndex: 2, encoding: 5), .complete)
    XCTAssertEqual(machine.writes, [.init(offset: 0x108, value: rebarControl(
      bar: 2, entries: 1, size: 5))])
    XCTAssertEqual(machine.dwords[0x108], rebarControl(bar: 2, entries: 1, size: 5))

    XCTAssertEqual(programmer.resize(barIndex: 2, encoding: 5), .complete)
    XCTAssertEqual(machine.writes.count, 1)
  }

  func testResizeRejectsUnsupportedOrUnknownSelectionBeforeWriting() {
    let machine = makeMachine()
    var programmer = PciResizableBarProgrammer(
      access: ResizableBarAccess(machine: machine), facts: programmingFacts())

    XCTAssertEqual(programmer.resize(barIndex: 2, encoding: 4), .unsupportedEncoding(4))
    XCTAssertEqual(programmer.resize(barIndex: 1, encoding: 3), .unknownBar(1))
    XCTAssertEqual(programmer.resize(barIndex: 2, encoding: 32), .unsupportedEncoding(32))
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testMalformedLiveControlEvidencePreventsMutation() {
    let machine = makeMachine(
      control: rebarControl(bar: 2, entries: 1, size: 3) | 0x2000)
    var programmer = PciResizableBarProgrammer(
      access: ResizableBarAccess(machine: machine), facts: programmingFacts())

    XCTAssertEqual(
      programmer.resize(barIndex: 2, encoding: 5),
      .malformedControl(
        offset: 0x108,
        rawValue: rebarControl(bar: 2, entries: 1, size: 3) | 0x2000))
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testUnsupportedLiveCurrentSizeIsMalformedControlEvidence() {
    // Enumeration facts carry a valid current encoding (3). If the live
    // control later contradicts the entry's supported vector, the programmer
    // must not treat the dword as merely another size transition.
    let malformedLive = rebarControl(bar: 2, entries: 1, size: 4)
    let machine = makeMachine(control: malformedLive)
    var programmer = PciResizableBarProgrammer(
      access: ResizableBarAccess(machine: machine), facts: programmingFacts())

    XCTAssertEqual(
      programmer.resize(barIndex: 2, encoding: 5),
      .malformedControl(offset: 0x108, rawValue: malformedLive))
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testTransactionFaultsAndUncertainReadbackAreExactAndRetryable() {
    let machine = makeMachine()
    machine.failWrites = true
    var programmer = PciResizableBarProgrammer(
      access: ResizableBarAccess(machine: machine), facts: programmingFacts())
    XCTAssertEqual(programmer.resize(barIndex: 2, encoding: 5), .transactionFault(offset: 0x108))
    XCTAssertTrue(machine.writes.isEmpty)

    machine.failWrites = false
    machine.rewriteReadback = true
    XCTAssertEqual(programmer.resize(barIndex: 2, encoding: 5), .uncertain(offset: 0x108))
    machine.rewriteReadback = false
    XCTAssertEqual(programmer.resize(barIndex: 2, encoding: 5), .complete)
  }

  func testResizeTransitionAppliesTheSameTrustedFactsAsItsDecision() {
    let machine = makeMachine()
    guard var transition = PciResizableBarResizeTransition(
      access: ResizableBarAccess(machine: machine), facts: programmingFacts(),
      barIndex: 2, platformMaximumBytes: 64 << 20, duringEnumeration: true)
    else { return XCTFail("known resizable BAR rejected") }

    XCTAssertEqual(
      transition.decision, .resize(barIndex: 2, encoding: 5, bytes: 32 << 20))
    XCTAssertEqual(transition.apply(), .complete(bytes: 32 << 20))
    XCTAssertEqual(machine.writes, [.init(offset: 0x108, value: rebarControl(
      bar: 2, entries: 1, size: 5))])

    machine.writes.removeAll()
    XCTAssertEqual(transition.apply(), .complete(bytes: 32 << 20))
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testResizeTransitionMakesNoWriteOutsideEnumerationOrAtExistingMaximum() {
    let machine = makeMachine()
    guard var late = PciResizableBarResizeTransition(
      access: ResizableBarAccess(machine: machine), facts: programmingFacts(),
      barIndex: 2, platformMaximumBytes: 64 << 20, duringEnumeration: false)
    else { return XCTFail("known resizable BAR rejected") }
    XCTAssertEqual(late.apply(), .unchanged)
    XCTAssertTrue(machine.writes.isEmpty)

    guard var largest = PciResizableBarResizeTransition(
      access: ResizableBarAccess(machine: machine), facts: programmingFacts(current: 5),
      barIndex: 2, platformMaximumBytes: 64 << 20, duringEnumeration: true)
    else { return XCTFail("known resizable BAR rejected") }
    XCTAssertEqual(largest.apply(), .alreadyLargest(bytes: 32 << 20))
    XCTAssertTrue(machine.writes.isEmpty)

    let unknown = PciResizableBarResizeTransition(
      access: ResizableBarAccess(machine: machine), facts: programmingFacts(),
      barIndex: 1, platformMaximumBytes: 64 << 20, duringEnumeration: true)
    switch unknown {
    case .some: XCTFail("unknown resizable BAR admitted")
    case .none: break
    }
  }
}
