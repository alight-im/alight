import Testing

@testable import TarwinArchAarch64

/// A CPU-local SPE register model. It implements the architectural register
/// behavior the session consumes: exact register readback, writable buffer
/// pointers, optional inverse-event storage only when its feature exists and a
/// buffer-status service bit. It does not parse records; sample bytes are
/// composition evidence outside this architecture boundary.
private struct SPEMachine: ArmStatisticalProfilingMachine {
  var debugFeature0: UInt64 = UInt64(3) << 32
  var profilingID: UInt64 = SPEMachine.goodProfilingID
  var bufferID: UInt64 = 4
  var profilingControl: UInt64 = 0
  var sampleCount: UInt64 = 0
  var intervalReload: UInt64 = 0
  var filterControl: UInt64 = 0
  var eventFilter: UInt64 = 0
  var inverseEventFilter: UInt64 = 0
  var inverseDataSourceFilter: UInt64 = 0
  var latencyFilter: UInt64 = 0
  var bufferPointer: UInt64 = 0
  var bufferLimit: UInt64 = 0
  var bufferStatus: UInt64 = 0
  var inverseRegisterImplemented = true
  var dropsWrites = false
  var synchronizations = 0

  static var goodProfilingID: UInt64 {
    // FE, FT, FL, ARCHINST, LDS, ERND, FnE, FDS, EFT and CRR; a 16-bit
    // counter, 64-byte maximum records and a 1,024-operation recommended
    // minimum interval.
    (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4) | (1 << 5)
      | (1 << 6) | (1 << 7) | (1 << 25) | (1 << 26)
      | (UInt64(3) << 16) | (UInt64(6) << 12) | (UInt64(4) << 8)
  }

  mutating func readDebugFeature0() -> UInt64 { debugFeature0 }
  mutating func readProfilingID() -> UInt64 { profilingID }
  mutating func readBufferID() -> UInt64 { bufferID }
  mutating func readProfilingControl() -> UInt64 { profilingControl }
  mutating func writeProfilingControl(_ value: UInt64) {
    if !dropsWrites { profilingControl = value }
  }
  mutating func readSampleCount() -> UInt64 { sampleCount }
  mutating func writeSampleCount(_ value: UInt64) {
    if !dropsWrites { sampleCount = value }
  }
  mutating func readIntervalReload() -> UInt64 { intervalReload }
  mutating func writeIntervalReload(_ value: UInt64) {
    if !dropsWrites { intervalReload = value }
  }
  mutating func readFilterControl() -> UInt64 { filterControl }
  mutating func writeFilterControl(_ value: UInt64) {
    if !dropsWrites { filterControl = value }
  }
  mutating func readEventFilter() -> UInt64 { eventFilter }
  mutating func writeEventFilter(_ value: UInt64) {
    guard !dropsWrites else { return }
    // The first sixteen event bits are implemented in this model. All others
    // are RAZ/WI, which is how discovery measures the real support mask.
    eventFilter = value & 0xffff
  }
  mutating func readInverseEventFilter() -> UInt64 { inverseEventFilter }
  mutating func writeInverseEventFilter(_ value: UInt64) {
    guard inverseRegisterImplemented, !dropsWrites else { return }
    inverseEventFilter = value & 0xffff
  }
  mutating func readInverseDataSourceFilter() -> UInt64 { inverseDataSourceFilter }
  mutating func writeInverseDataSourceFilter(_ value: UInt64) {
    guard inverseRegisterImplemented, !dropsWrites else { return }
    inverseDataSourceFilter = value
  }
  mutating func readLatencyFilter() -> UInt64 { latencyFilter }
  mutating func writeLatencyFilter(_ value: UInt64) {
    if !dropsWrites { latencyFilter = value & 0xffff }
  }
  mutating func readBufferPointer() -> UInt64 { bufferPointer }
  mutating func writeBufferPointer(_ value: UInt64) {
    if !dropsWrites { bufferPointer = value }
  }
  mutating func readBufferLimit() -> UInt64 { bufferLimit }
  mutating func writeBufferLimit(_ value: UInt64) {
    if !dropsWrites { bufferLimit = value }
  }
  mutating func readBufferStatus() -> UInt64 { bufferStatus }
  mutating func writeBufferStatus(_ value: UInt64) {
    if !dropsWrites { bufferStatus = value }
  }
  mutating func synchronizeProfiling() { synchronizations += 1 }
}

private func discoveredCapabilities(_ machine: inout SPEMachine) throws -> ArmStatisticalProfilingCapabilities {
  try #require(ArmStatisticalProfilingCapabilities.discover(machine: &machine))
}

private func program(
  capabilities: ArmStatisticalProfilingCapabilities,
  scope: ArmStatisticalProfilingScope = .user,
  typeFilter: ArmStatisticalProfilingTypeFilter = [.branch, .load],
  eventFilter: UInt64 = 0,
  inverseEventFilter: UInt64 = 0,
  inverseDataSourceFilter: UInt64 = 0,
  minimumLatency: UInt16 = 0,
  randomizeInterval: Bool = false,
  discardWhenFull: Bool = false
) throws -> ArmStatisticalProfilingProgram {
  try #require(ArmStatisticalProfilingProgram(
    scope: scope,
    interval: 1024,
    randomizeInterval: randomizeInterval,
    typeFilter: typeFilter,
    eventFilter: eventFilter,
    inverseEventFilter: inverseEventFilter,
    inverseDataSourceFilter: inverseDataSourceFilter,
    minimumLatency: minimumLatency,
    discardWhenFull: discardWhenFull,
    capabilities: capabilities))
}

private func buffer(
  capabilities: ArmStatisticalProfilingCapabilities,
  base: UInt64 = 0xffff_8000_0040_0000,
  length: UInt64 = 0x4000
) throws -> ArmStatisticalProfilingBuffer {
  try #require(ArmStatisticalProfilingBuffer(
    baseAddress: base, length: length, capabilities: capabilities))
}

@Test func discoveryDecodesExactSPEEvidenceAndRestoresEventFiltering() throws {
  var machine = SPEMachine()
  let capabilities = try discoveredCapabilities(&machine)
  #expect(capabilities.version == .v1p2)
  #expect(capabilities.alignment == 16)
  #expect(capabilities.maximumRecordSize == 64)
  #expect(capabilities.counterBits == 16)
  #expect(capabilities.recommendedMinimumInterval == 1024)
  #expect(capabilities.supportedEventMask == 0xffff)
  #expect(capabilities.features.contains(.inverseEventFilter))
  #expect(machine.eventFilter == 0)
  #expect(machine.profilingControl == 0)
  #expect(machine.bufferLimit == 0)
  #expect(machine.synchronizations == 1)
}

@Test func discoveryRefusesUnsupportedOrForeignHardwareInsteadOfAssumingIt() throws {
  var higherOwner = SPEMachine()
  higherOwner.bufferID |= 1 << 4
  #expect(ArmStatisticalProfilingCapabilities.discover(machine: &higherOwner) == nil)

  var noSPE = SPEMachine()
  noSPE.debugFeature0 = 0
  #expect(ArmStatisticalProfilingCapabilities.discover(machine: &noSPE) == nil)

  var unknownCounter = SPEMachine()
  unknownCounter.profilingID = (unknownCounter.profilingID & ~(0xf << 16)) | (UInt64(1) << 16)
  #expect(ArmStatisticalProfilingCapabilities.discover(machine: &unknownCounter) == nil)

  var unknownInterval = SPEMachine()
  unknownInterval.profilingID = (unknownInterval.profilingID & ~(0xf << 8)) | (UInt64(1) << 8)
  #expect(ArmStatisticalProfilingCapabilities.discover(machine: &unknownInterval) == nil)

  var tooCoarse = SPEMachine()
  tooCoarse.bufferID = 12
  #expect(ArmStatisticalProfilingCapabilities.discover(machine: &tooCoarse) == nil)
}

@Test func programValidationUsesMeasuredCapabilitiesBeforeAnyRegisterWrite() throws {
  var machine = SPEMachine()
  let capabilities = try discoveredCapabilities(&machine)

  #expect(ArmStatisticalProfilingProgram(
    scope: .user, interval: 0, capabilities: capabilities) == nil)
  #expect(ArmStatisticalProfilingProgram(
    scope: .user, interval: 0x1_000_000, capabilities: capabilities) == nil)
  #expect(ArmStatisticalProfilingProgram(
    scope: .user, interval: 1024, typeFilter: ArmStatisticalProfilingTypeFilter(rawValue: 1 << 5),
    capabilities: capabilities) == nil)
  #expect(ArmStatisticalProfilingProgram(
    scope: .user, interval: 1024, eventFilter: 1 << 20, capabilities: capabilities) == nil)

  var noInverseMachine = SPEMachine()
  noInverseMachine.profilingID &= ~(1 << 6)
  let noInverse = try discoveredCapabilities(&noInverseMachine)
  #expect(ArmStatisticalProfilingProgram(
    scope: .user, interval: 1024, inverseEventFilter: 1, capabilities: noInverse) == nil)

  var noDataSourceMachine = SPEMachine()
  noDataSourceMachine.profilingID &= ~(1 << 7)
  let noDataSource = try discoveredCapabilities(&noDataSourceMachine)
  #expect(ArmStatisticalProfilingProgram(
    scope: .user, interval: 1024, inverseDataSourceFilter: 1, capabilities: noDataSource) == nil)

  var noLatencyMachine = SPEMachine()
  noLatencyMachine.profilingID &= ~(1 << 2)
  let noLatency = try discoveredCapabilities(&noLatencyMachine)
  #expect(ArmStatisticalProfilingProgram(
    scope: .user, interval: 1024, minimumLatency: 8, capabilities: noLatency) == nil)

  var v1Machine = SPEMachine()
  v1Machine.debugFeature0 = UInt64(1) << 32
  let v1 = try discoveredCapabilities(&v1Machine)
  #expect(ArmStatisticalProfilingProgram(
    scope: .user, interval: 1024, discardWhenFull: true, capabilities: v1) == nil)
}

@Test func registerProgrammingEncodesTheEL2HostProfilingContractExactly() throws {
  var machine = SPEMachine()
  let capabilities = try discoveredCapabilities(&machine)
  let userProgram = try program(
    capabilities: capabilities,
    typeFilter: [.branch, .load],
    eventFilter: 0x31,
    inverseEventFilter: 0x20,
    inverseDataSourceFilter: 0x5555,
    minimumLatency: 7,
    randomizeInterval: true,
    discardWhenFull: true)
  let registers = ArmStatisticalProfilingRegisterProgram(program: userProgram)

  #expect(registers.profilingControl & 0b11 == 0b01)
  #expect(registers.profilingControl & (1 << 5) != 0)
  #expect(registers.profilingControl & (1 << 6) == 0)
  #expect(registers.intervalReload == (UInt64(1024) << 8) | 1)
  #expect(registers.initialCount == 1024)
  #expect(registers.filterControl & 0b1_1111 == 0b1_1111)
  #expect(registers.filterControl & ArmStatisticalProfilingTypeFilter.branch.rawValue != 0)
  #expect(registers.filterControl & ArmStatisticalProfilingTypeFilter.load.rawValue != 0)
  #expect(registers.eventFilter == 0x31)
  #expect(registers.inverseEventFilter == 0x20)
  #expect(registers.inverseDataSourceFilter == 0x5555)
  #expect(registers.latencyFilter == 7)

  let kernelProgram = try #require(ArmStatisticalProfilingProgram(
    scope: .kernel,
    interval: 256,
    timestampCounter: .physical,
    physicalAddresses: true,
    contextIdentifiers: true,
    capabilities: capabilities))
  let kernelControl = ArmStatisticalProfilingRegisterProgram(program: kernelProgram).profilingControl
  #expect(kernelControl & 0b11 == 0b10)
  #expect(kernelControl & (1 << 3) != 0)
  #expect(kernelControl & (1 << 4) != 0)
  #expect(kernelControl & (1 << 6) != 0)

  let systemProgram = try #require(ArmStatisticalProfilingProgram(
    scope: .system, interval: 256, capabilities: capabilities))
  #expect(ArmStatisticalProfilingRegisterProgram(program: systemProgram).profilingControl & 0b11 == 0b11)
}

@Test func bufferValidationRequiresExactRepresentablePinnedMemory() throws {
  var machine = SPEMachine()
  let capabilities = try discoveredCapabilities(&machine)
  let exact = try buffer(capabilities: capabilities)
  #expect(exact.limitAddress == 0xffff_8000_0040_4000)
  #expect(exact.limitControl(discardWhenFull: false) & 0b111 == 1)
  #expect(exact.limitControl(discardWhenFull: true) & 0b111 == 0b101)

  #expect(ArmStatisticalProfilingBuffer(baseAddress: 0xffff_8000_0040_0008, length: 0x4000,
    capabilities: capabilities) == nil)
  #expect(ArmStatisticalProfilingBuffer(baseAddress: 0xffff_8000_0040_0000, length: 32,
    capabilities: capabilities) == nil)
  #expect(ArmStatisticalProfilingBuffer(baseAddress: 0xffff_8000_0040_0000, length: 0x3100,
    capabilities: capabilities) == nil)
  #expect(ArmStatisticalProfilingBuffer(baseAddress: UInt64.max - 0x1000, length: 0x4000,
    capabilities: capabilities) == nil)
}

@Test func armingProgramsQuiescedRegistersInOrderAndStartsTheExactHostScope() throws {
  var machine = SPEMachine()
  machine.profilingControl = 0xffff
  machine.bufferLimit = 0xffff
  let capabilities = try discoveredCapabilities(&machine)
  let program = try program(
    capabilities: capabilities, eventFilter: 3, inverseEventFilter: 2, inverseDataSourceFilter: 0x55)
  let buffer = try buffer(capabilities: capabilities)
  var session = ArmStatisticalProfilingSession(
    capabilities: capabilities, program: program, buffer: buffer)

  let armed = session.arm(&machine)
  #expect(armed)
  #expect(session.running)
  #expect(machine.profilingControl == session.registers.profilingControl)
  #expect(machine.filterControl == session.registers.filterControl)
  #expect(machine.eventFilter == 3)
  #expect(machine.inverseEventFilter == 2)
  #expect(machine.inverseDataSourceFilter == 0x55)
  #expect(machine.intervalReload == session.registers.intervalReload)
  #expect(machine.sampleCount == 1024)
  #expect(machine.bufferPointer == buffer.baseAddress)
  #expect(machine.bufferLimit == buffer.limitControl(discardWhenFull: false))
  #expect(machine.synchronizations >= 2)
}

@Test func aDroppedArmWriteLeavesNoHalfOwnedProfilingSession() throws {
  var machine = SPEMachine()
  let capabilities = try discoveredCapabilities(&machine)
  let program = try program(capabilities: capabilities)
  let buffer = try buffer(capabilities: capabilities)
  var session = ArmStatisticalProfilingSession(
    capabilities: capabilities, program: program, buffer: buffer)
  machine.dropsWrites = true
  let armRefused = !session.arm(&machine)
  #expect(armRefused)
  #expect(!session.running)
  #expect(machine.profilingControl != session.registers.profilingControl)
}

@Test func serviceAttributionPreservesFullCollisionAndLossEvidenceUntilConsumed() throws {
  var machine = SPEMachine()
  let capabilities = try discoveredCapabilities(&machine)
  let program = try program(capabilities: capabilities)
  let buffer = try buffer(capabilities: capabilities)
  var session = ArmStatisticalProfilingSession(
    capabilities: capabilities, program: program, buffer: buffer)
  let armed = session.arm(&machine)
  #expect(armed)

  machine.bufferPointer = buffer.baseAddress + 0x1300
  machine.bufferStatus = (UInt64(1) << 17) | (UInt64(1) << 19) | (UInt64(1) << 16) | 1
  let service = try #require(session.service(&machine))
  #expect(service.kind == .full)
  #expect(service.bytesWritten == 0x1300)
  #expect(service.dataLost)
  #expect(service.collision)
  #expect(machine.bufferStatus != 0)

  let rearmed = session.rearm(offset: 0, machine: &machine)
  #expect(rearmed)
  #expect(session.running)
  #expect(machine.bufferStatus == 0)
  #expect(machine.bufferPointer == buffer.baseAddress)
  #expect(machine.bufferLimit == buffer.limitControl(discardWhenFull: false))
  #expect(machine.profilingControl == session.registers.profilingControl)
}

@Test func serviceDistinguishesFaultAndMalformedEvidenceFromBufferCompletion() throws {
  var machine = SPEMachine()
  let capabilities = try discoveredCapabilities(&machine)
  let program = try program(capabilities: capabilities)
  let buffer = try buffer(capabilities: capabilities)
  let session = ArmStatisticalProfilingSession(
    capabilities: capabilities, program: program, buffer: buffer)

  #expect(session.service(&machine) == nil)

  machine.bufferStatus = (UInt64(0b100100) << 26) | (UInt64(1) << 17)
  #expect(session.service(&machine)?.kind == .stageOneFault)
  machine.bufferStatus = (UInt64(0b100101) << 26) | (UInt64(1) << 17)
  #expect(session.service(&machine)?.kind == .stageTwoFault)
  machine.bufferStatus = (UInt64(0b011110) << 26) | (UInt64(1) << 17)
  #expect(session.service(&machine)?.kind == .granuleProtectionFault)
  machine.bufferStatus = (UInt64(0b011111) << 26) | (UInt64(1) << 17)
  #expect(session.service(&machine)?.kind == .implementationDefinedFault)
  machine.bufferStatus = (UInt64(0b000001) << 26) | (UInt64(1) << 17)
  #expect(session.service(&machine)?.kind == .unknown)
}

@Test func impossibleWritePointerEvidenceNeverBecomesAByteCount() throws {
  var machine = SPEMachine()
  let capabilities = try discoveredCapabilities(&machine)
  let program = try program(capabilities: capabilities)
  let buffer = try buffer(capabilities: capabilities)
  let session = ArmStatisticalProfilingSession(
    capabilities: capabilities, program: program, buffer: buffer)

  machine.bufferPointer = buffer.baseAddress - 1
  machine.bufferStatus = UInt64(1) << 17 | 1
  #expect(session.service(&machine)?.bytesWritten == nil)
  machine.bufferPointer = buffer.limitAddress + 16
  #expect(session.service(&machine)?.bytesWritten == nil)
  machine.bufferPointer = buffer.limitAddress
  #expect(session.service(&machine)?.bytesWritten == buffer.length)
}

@Test func stoppingDrainsDisablesAndReturnsExactCounterAndBufferState() throws {
  var machine = SPEMachine()
  let capabilities = try discoveredCapabilities(&machine)
  let program = try program(capabilities: capabilities)
  let buffer = try buffer(capabilities: capabilities)
  var session = ArmStatisticalProfilingSession(
    capabilities: capabilities, program: program, buffer: buffer)
  let armed = session.arm(&machine)
  #expect(armed)
  machine.bufferPointer = buffer.baseAddress + 0x100
  machine.sampleCount = 117
  machine.bufferStatus = UInt64(1) << 17

  let stopped = session.stop(&machine)
  #expect(stopped.bytesWritten == 0x100)
  #expect(stopped.sampleCount == 117)
  #expect(stopped.rawStatus == UInt64(1) << 17)
  #expect(machine.profilingControl == 0)
  #expect(machine.bufferLimit == 0)
  #expect(!session.running)
}

@Test func rearmRejectsUnalignedOrOutsideWriteOffsetsWithoutResuming() throws {
  var machine = SPEMachine()
  let capabilities = try discoveredCapabilities(&machine)
  let program = try program(capabilities: capabilities)
  let buffer = try buffer(capabilities: capabilities)
  var session = ArmStatisticalProfilingSession(
    capabilities: capabilities, program: program, buffer: buffer)
  let armed = session.arm(&machine)
  #expect(armed)

  machine.profilingControl = 0
  let misalignedRearmRefused = !session.rearm(offset: 8, machine: &machine)
  #expect(misalignedRearmRefused)
  #expect(!session.running)
  let outsideRearmRefused = !session.rearm(offset: buffer.length, machine: &machine)
  #expect(outsideRearmRefused)
  #expect(!session.running)
}

@Test func statisticalProfilingDiscoveryAndEncodingStayConstantCostAtScale() throws {
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  let elapsed = clock.measure {
    for iteration in 0..<100_000 {
      var machine = SPEMachine(
        debugFeature0: UInt64(1 + iteration % 6) << 32,
        profilingID: SPEMachine.goodProfilingID,
        bufferID: UInt64(iteration % 8))
      if let capabilities = ArmStatisticalProfilingCapabilities.discover(machine: &machine),
        let program = ArmStatisticalProfilingProgram(
          scope: iteration & 1 == 0 ? .user : .system,
          interval: UInt32(1 + iteration % 4096),
          capabilities: capabilities)
      {
        let registers = ArmStatisticalProfilingRegisterProgram(program: program)
        checksum &+= registers.profilingControl &+ registers.intervalReload &+ capabilities.alignment
      }
    }
  }
  #expect(checksum != 0)
  print("aarch64 statistical profiling: 100000 discovery/configuration rounds in \(elapsed)")
}
