import TarwinArchRv64
import Testing

private func contextCapabilities(extra: UInt64 = 0) -> UInt64 {
  UInt64(0x10)
    | UInt64(1) << 9 | UInt64(1) << 10 | UInt64(1) << 11
    | UInt64(1) << 15
    | UInt64(1) << 17 | UInt64(1) << 18 | UInt64(1) << 19
    | UInt64(1) << 22 | UInt64(1) << 24 | UInt64(1) << 25 | UInt64(1) << 26
    | UInt64(56) << 32
    | UInt64(1) << 38 | UInt64(1) << 39 | UInt64(1) << 40
    | extra
}

@Test func hostDomainBuildsExactValidatedDeviceContextMemoryWords() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: contextCapabilities()))
  let control = try #require(RvIOMMUTranslationControl())
  let root: UInt64 = 0x8100_0000
  let context = try #require(RvIOMMUDeviceContext.hostDomain(
    firstStageMode: .sv48, firstStageRoot: root, processSoftContextID: 0x12345,
    control: control, capabilities: capabilities))
  let words = context.words
  #expect(words[0] == 1)
  #expect(words[1] == 0)
  #expect(words[2] == UInt64(0x12345) << 12)
  #expect(words[3] >> 60 == RvIOMMUFirstStageMode.sv48.rawValue)
  #expect((words[3] & ((UInt64(1) << 44) - 1)) << 12 == root)
  #expect(words[7] == 0)
}

@Test func deviceContextValidationRejectsCapabilityAndReservedMismatches() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: contextCapabilities()))
  var words = InlineArray<8, UInt64>(repeating: 0)
  let control = try #require(RvIOMMUTranslationControl())
  let root: UInt64 = 0x8200_0000
  let fsc = try #require(rvIOMMUFirstStagePointer(
    mode: .sv48, physicalRoot: root, capabilities: capabilities))
  words[0] = control.rawValue
  words[2] = UInt64(7) << 12
  words[3] = fsc
  #expect(RvIOMMUDeviceContext(words: words, capabilities: capabilities) != nil)

  var reserved = words
  reserved[0] |= UInt64(1) << 20
  #expect(RvIOMMUDeviceContext(words: reserved, capabilities: capabilities) == nil)
  var profile = words
  profile[0] |= UInt64(1) << 11
  #expect(RvIOMMUDeviceContext(words: profile, capabilities: capabilities) == nil)
  var scratch = words
  scratch[7] = 1
  #expect(RvIOMMUDeviceContext(words: scratch, capabilities: capabilities) == nil)
  var badTA = words
  badTA[2] |= 1
  #expect(RvIOMMUDeviceContext(words: badTA, capabilities: capabilities) == nil)
}

@Test func deviceContextRequiresCapabilitiesForNestedTranslationAndMSITables() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: contextCapabilities()))
  let noATS = try #require(RvIOMMUCapabilities(
    rawValue: contextCapabilities() & ~(UInt64(1) << 25)))
  let control = try #require(RvIOMMUTranslationControl(enableATS: true))
  #expect(RvIOMMUDeviceContext.hostDomain(
    firstStageMode: .sv48, firstStageRoot: 0x8300_0000, processSoftContextID: 1,
    control: control, capabilities: noATS) == nil)
  #expect(RvIOMMUDeviceContext.hostDomain(
    firstStageMode: .sv48, firstStageRoot: 0x8300_0000, processSoftContextID: 1,
    control: control, capabilities: capabilities) != nil)

  let guestRoot: UInt64 = 0x8400_0000
  let aligned = try #require(rvIOMMUSecondStagePointer(
    mode: .sv48x4, physicalRoot: guestRoot, guestSoftContextID: 9,
    capabilities: capabilities))
  #expect(aligned >> 60 == RvIOMMUSecondStageMode.sv48x4.rawValue)
  #expect((aligned >> 44) & 0xffff == 9)
  #expect(rvIOMMUSecondStagePointer(
    mode: .sv48x4, physicalRoot: guestRoot + 4096, guestSoftContextID: 9,
    capabilities: capabilities) == nil)
  #expect(rvIOMMUSecondStagePointer(
    mode: .sv48x4, physicalRoot: guestRoot, guestSoftContextID: 0,
    capabilities: capabilities) != nil)

  #expect(rvIOMMUMSITablePointer(
    mode: .flat, physicalRoot: 0x8500_0000, capabilities: capabilities) != nil)
  #expect(rvIOMMUMSITablePointer(
    mode: .off, physicalRoot: 1, capabilities: capabilities) == nil)
}

@Test func processDirectoryModesFollowCapabilityEvidence() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: contextCapabilities()))
  #expect(rvIOMMUProcessDirectoryPointer(
    mode: .pd20, physicalRoot: 0x8600_0000, capabilities: capabilities) != nil)
  let withoutPD20 = try #require(RvIOMMUCapabilities(
    rawValue: contextCapabilities() & ~(UInt64(1) << 40)))
  #expect(rvIOMMUProcessDirectoryPointer(
    mode: .pd20, physicalRoot: 0x8600_0000, capabilities: withoutPD20) == nil)
  #expect(rvIOMMUProcessDirectoryPointer(
    mode: .bare, physicalRoot: 0, capabilities: withoutPD20) == 0)
}

@Test func directoryLinksAndProcessContextsPreserveExactRadixState() throws {
  let capabilities = try #require(RvIOMMUCapabilities(rawValue: contextCapabilities()))
  let child: UInt64 = 0x8700_0000
  let link = try #require(rvIOMMUDirectoryLink(
    physicalChild: child, capabilities: capabilities))
  #expect(rvIOMMUDirectoryLinkPhysical(link) == child)
  #expect(rvIOMMUDirectoryLinkPhysical(link | 2) == nil)
  #expect(rvIOMMUDirectoryLink(physicalChild: child + 1, capabilities: capabilities) == nil)

  let path = try #require(RvIOMMUProcessIDPath(processID: 0x9abcd, mode: .pd20))
  #expect(path.indices[0] == 0xcd)
  #expect(path.indices[1] == 0x1ab)
  #expect(path.indices[2] == 4)
  #expect(RvIOMMUProcessIDPath(processID: 1 << 17, mode: .pd17) == nil)

  let process = try #require(RvIOMMUProcessContext(
    firstStageMode: .sv48, firstStageRoot: 0x8800_0000,
    processSoftContextID: 0x2468, enableSupervisorAccess: true,
    supervisorUserMemoryAccess: true, capabilities: capabilities))
  #expect(process.processSoftContextID == 0x2468)
  #expect(process.enableSupervisorAccess)
  #expect(process.supervisorUserMemoryAccess)
  let decoded = try #require(RvIOMMUProcessContext(
    words: process.words, capabilities: capabilities))
  #expect(decoded == process)
  #expect(RvIOMMUProcessContext(
    firstStageMode: .sv48, firstStageRoot: 0x8800_0000,
    processSoftContextID: 1, enableSupervisorAccess: false,
    supervisorUserMemoryAccess: true, capabilities: capabilities) == nil)
  var invalid = process.words
  invalid.0 |= UInt64(1) << 3
  #expect(RvIOMMUProcessContext(words: invalid, capabilities: capabilities) == nil)
}
