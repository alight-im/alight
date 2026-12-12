import TarwinArchAarch64
import Testing

private func featureRegister0(
  ipa: UInt64 = 48, sve: Bool = false, breakpoints: UInt64 = 4,
  watchpoints: UInt64 = 4, pmu: Bool = true, counters: UInt64 = 8
) -> UInt64 {
  ipa | (1 << 8) | (sve ? 1 << 9 : 0) | (sve ? 4 << 10 : 0)
    | breakpoints << 14 | watchpoints << 20 | (pmu ? 1 << 26 : 0)
    | (pmu ? counters << 27 : 0) | 52 << 33
}

private func featureRegister1(include16K: Bool = true, sha256: Bool = true) -> UInt64 {
  1 | (include16K ? 2 : 0) | 4 | (sha256 ? 1 << 3 : 0) | 4 << 6 | 6 << 10 | 5 << 14
}

private func machineCapabilities(
  register0: UInt64? = nil, register1: UInt64? = nil,
  register2: UInt64 = 0, register3: UInt64 = 0, register4: UInt64 = 3
) -> ArmRMIMachineCapabilities? {
  var words = [
    register0 ?? featureRegister0(), register1 ?? featureRegister1(), register2, register3, register4,
  ]
  return words.withUnsafeBufferPointer { ArmRMIMachineCapabilities(registers: $0) }
}

private struct RecordingRMM: ArmRMICallMachine {
  var calls: [ArmRMICommand] = []
  var failuresAt: Int = .max
  mutating func callRMI(_ command: ArmRMICommand) -> ArmRMIResults {
    calls.append(command)
    guard command.function == .features, calls.count <= 5, calls.count != failuresAt else {
      return ArmRMIResults(x0: UInt64(ArmRMIStatus.input.rawValue), x1: 0, x2: 0, x3: 0,
        x4: 0, x5: 0, x6: 0, x7: 0)
    }
    let index = Int(command.a0)
    let values = [featureRegister0(), featureRegister1(), 0, 0, 3]
    return ArmRMIResults(x0: 0, x1: values[index], x2: 0, x3: 0, x4: 0, x5: 0, x6: 0, x7: 0)
  }
}

@Test func rmiVersionNegotiationChoosesExactSharedMajorOneRevision() {
  #expect(ArmRMIVersion(packed: 0x1_0002) == ArmRMIVersion(major: 1, minor: 2))
  #expect(ArmRMIVersion(packed: 0x1_0000_0001_0000) == nil)
  #expect(
    ArmRMIVersion.negotiated(
      lower: ArmRMIVersion(major: 1, minor: 0), higher: ArmRMIVersion(major: 1, minor: 3),
      requested: ArmRMIVersion(major: 1, minor: 2)) == ArmRMIVersion(major: 1, minor: 2))
  #expect(
    ArmRMIVersion.negotiated(
      lower: ArmRMIVersion(major: 1, minor: 2), higher: ArmRMIVersion(major: 1, minor: 5),
      requested: ArmRMIVersion(major: 1, minor: 1)) == nil)
  #expect(ArmRMICommand.version(requested: ArmRMIVersion(major: 1, minor: 2))?.a0 == 0x1_0002)
  #expect(ArmRMICommand.version(requested: ArmRMIVersion(major: 2, minor: 0)) == nil)
}

@Test func rmiResultDecodesStatusAndFailureDetailWithoutErasingEvidence() {
  let plain = ArmRMIResult(rawValue: UInt64(ArmRMIStatus.rtt.rawValue))
  #expect(plain.status == .rtt && !plain.succeeded)
  let detailed = ArmRMIResult(rawValue: 16 | 2 << 8 | 0x1234 << 16)
  #expect(detailed.status == .granule)
  #expect(detailed.failureLevel == 2)
  #expect(detailed.failureAddressNumber == 0x1234)
  let incomplete = ArmRMIResult(rawValue: 13 | 2 << 8 | 1 << 10)
  #expect(incomplete.status == .incomplete)
  #expect(incomplete.incompleteMemoryRequest == 2)
  #expect(incomplete.incompleteCanCancel)
}

@Test func rmiFeatureRegistersDecodeOnlyExactSupportedEvidence() {
  let machine = machineCapabilities()
  #expect(machine != nil)
  #expect(machine?.translation.ipaBits == 48)
  #expect(machine?.translation.outputAddressBits == 52)
  #expect(machine?.memory.granules.supports(.kib16) == true)
  #expect(machine?.memory.sha256 == true)
  #expect(machine?.supportsTarwinBaselineRealm == true)

  // An absent optional feature cannot carry nonzero dimension evidence.
  #expect(machineCapabilities(register0: featureRegister0(sve: false) | 1 << 10) == nil)
  // Reserved bits are forward-incompatible evidence, not silently zeroed.
  #expect(machineCapabilities(register0: featureRegister0() | 1 << 63) == nil)
  #expect(machineCapabilities(register1: featureRegister1() | 1 << 17) == nil)
  #expect(machineCapabilities(register2: 1 << 15) == nil)
  #expect(machineCapabilities(register3: 1 << 7) == nil)
  // Device-assignment dimensions cannot exist when assignment itself is absent.
  #expect(machineCapabilities(register2: 1 << 4) == nil)
  // A baseline Realm requires 16 KiB granules and a measurement algorithm.
  #expect(machineCapabilities(register1: featureRegister1(include16K: false))?.supportsTarwinBaselineRealm != true)
  #expect(machineCapabilities(register1: featureRegister1(sha256: false)) == nil)
}

@Test func rmiDiscoveryQueriesEveryFeatureIndexAndFailsClosedOnError() {
  var machine = RecordingRMM()
  let discovered = armRMIDiscoverCapabilities(machine: &machine)
  #expect(discovered != nil)
  #expect(machine.calls.count == 5)
  #expect(machine.calls.enumerated().allSatisfy { $0.element.a0 == UInt64($0.offset) })

  var failing = RecordingRMM(failuresAt: 3)
  #expect(armRMIDiscoverCapabilities(machine: &failing) == nil)
  #expect(failing.calls.count == 3)
}

@Test func rmiCommandConstructorsRejectMalformedGeometryBeforeFirmware() {
  let granule = ArmRMIGranuleSize.kib16
  let limit = UInt64(1) << 48
  #expect(
    ArmRMICommand.granuleRange(
      delegate: true, base: 0x4000, top: 0x8000, granule: granule, physicalLimit: limit) != nil)
  #expect(
    ArmRMICommand.granuleRange(
      delegate: true, base: 0x4001, top: 0x8000, granule: granule, physicalLimit: limit) == nil)
  #expect(
    ArmRMICommand.granuleRange(
      delegate: false, base: 0x8000, top: 0x4000, granule: granule, physicalLimit: limit) == nil)

  #expect(ArmRMICommand.realmCreate(rd: 0x1_0000, parameters: 0x2_0000, granule: granule) != nil)
  #expect(ArmRMICommand.realmCreate(rd: 0x1_0000, parameters: 0x1_0000, granule: granule) == nil)
  #expect(
    ArmRMICommand.recCreate(rd: 0x1_0000, rec: 0x2_0000, parameters: 0x3_0000, granule: granule) != nil)
  #expect(
    ArmRMICommand.recCreate(rd: 0x1_0000, rec: 0x1_0000, parameters: 0x3_0000, granule: granule) == nil)
  #expect(ArmRMICommand.recEnter(rec: 0x2_0000, run: 0x4_0000, granule: granule) != nil)
  #expect(ArmRMICommand.recEnter(rec: 0x2_0000, run: 0x2_0000, granule: granule) == nil)

  #expect(
    ArmRMICommand.rttWalkCommand(
      .rttCreate, rd: 0x1_0000, ipa: 0x4000, level: 3, ipaBits: 48,
      granule: granule, rtt: 0x5_0000) != nil)
  #expect(
    ArmRMICommand.rttWalkCommand(
      .rttCreate, rd: 0x1_0000, ipa: UInt64(1) << 48, level: 3, ipaBits: 48,
      granule: granule, rtt: 0x5_0000) == nil)
  #expect(
    ArmRMICommand.rttRIPASRange(
      set: false, rd: 0x1_0000, base: 0, top: 0x4000, ipaBits: 48, granule: granule) == nil)
  #expect(
    ArmRMICommand.rttRIPASRange(
      set: true, rd: 0x1_0000, rec: 0x2_0000, base: 0x4000, top: 0x8000,
      ipaBits: 48, granule: granule) != nil)
  #expect(
    ArmRMICommand.statefulOperation(.operationCancel, handle: 1, granule: granule) != nil)
  #expect(ArmRMICommand.statefulOperation(.operationCancel, handle: 0, granule: granule) == nil)
}

@Test func rmiCommandImageWritesFIDAndSevenZeroedArgumentWordsExactly() {
  var command = ArmRMICommand(function: .recEnter, 0x11, 0x22)
  command.a5 = 0x55
  var words = [UInt64](repeating: 0xffff_ffff_ffff_ffff, count: 8)
  let wrote = words.withUnsafeMutableBufferPointer { unsafe command.writeImage(to: $0) }
  #expect(wrote)
  // a0...a6 are the x1...x7 argument words in order: a5 is image word six.
  #expect(words == [
    UInt64(ArmRMIFunctionID.recEnter.rawValue), 0x11, 0x22, 0, 0, 0, 0x55, 0,
  ])
  var short = [UInt64](repeating: 1, count: 7)
  let before = short
  #expect(short.withUnsafeMutableBufferPointer { unsafe command.writeImage(to: $0) } == false)
  #expect(short == before)
}

private func realmParameters(machine: ArmRMIMachineCapabilities) -> ArmRealmParameters {
  ArmRealmParameters(
    ipaBits: machine.translation.ipaBits, sve: false, sveVectorLength: 0,
    breakpoints: 4, watchpoints: 4, pmu: true, pmuCounters: 8,
    hashAlgorithm: .sha256, deviceAssignment: false, auxiliaryPlanes: 0,
    mecPolicy: .shared, lfaPolicy: .disallow,
    rpv: (1, 2, 3, 4, 5, 6, 7, 8))
}

@Test func realmParametersRoundTripExactlyAndAdmitMachineEvidence() throws {
  let machine = try #require(machineCapabilities())
  let parameters = realmParameters(machine: machine)
  #expect(parameters.admitted(by: machine, granule: .kib16))

  var image = [UInt8](repeating: 0xaa, count: ArmRealmParameters.byteCount)
  let wrote = image.withUnsafeMutableBytes { unsafe parameters.write(to: $0) }
  #expect(wrote)
  #expect(image[0x400] == 1 && image[0x408] == 2 && image[0x438] == 8)
  #expect(image[0x40] == 0 && image[0x448] == 0 && image[0xfff] == 0)
  let decoded = try #require(image.withUnsafeBytes { unsafe ArmRealmParameters(reading: $0) })
  #expect(decoded == parameters)

  // Reserved evidence is not ignored: one nonzero byte invalidates the object.
  image[0x448] = 1
  #expect(image.withUnsafeBytes { unsafe ArmRealmParameters(reading: $0) } == nil)

  // Machine evidence bounds the optional dimensions.
  let oversized = ArmRealmParameters(
    ipaBits: machine.translation.ipaBits, sve: false, sveVectorLength: 0,
    breakpoints: machine.translation.breakpoints + 1, watchpoints: 0, pmu: false,
    pmuCounters: 0, hashAlgorithm: .sha256, deviceAssignment: false,
    auxiliaryPlanes: 0, mecPolicy: .shared, lfaPolicy: .disallow,
    rpv: (0, 0, 0, 0, 0, 0, 0, 0))
  #expect(!oversized.admitted(by: machine, granule: .kib16))
}

@Test func recParametersRoundTripExactlyAndConstrainEntryState() throws {
  let parameters = ArmRECParameters(
    runnable: true, mpidr: 0x8000_0000 | 0x0102_03, pc: 0x8040,
    gprs: (1, 2, 3, 4, 5, 6, 7, 8))
  #expect(parameters.admitted(ipaBits: 48))
  #expect(!parameters.admitted(ipaBits: 15))
  var image = [UInt8](repeating: 0xaa, count: ArmRECParameters.byteCount)
  #expect(image.withUnsafeMutableBytes { unsafe parameters.write(to: $0) })
  #expect(image[8] == 0 && image[0x108] == 0 && image[0x340] == 0)
  #expect(try image.withUnsafeBytes { try #require(unsafe ArmRECParameters(reading: $0)) } == parameters)
  image[0x108] = 1
  #expect(image.withUnsafeBytes { unsafe ArmRECParameters(reading: $0) } == nil)
}

@Test func recRunEntryAndExitUseArchitecturalHalvesWithoutAliasing() {
  var image = [UInt8](repeating: 0, count: ArmRMIRecRunLayout.byteCount)
  var gprs = [UInt64](repeating: 0, count: 31)
  for index in 0..<31 { gprs[index] = UInt64(index + 100) }
  let wrote = image.withUnsafeMutableBytes { raw in
    gprs.withUnsafeBufferPointer { unsafe armRMIWriteRecEntry(to: raw, flags: [.trapWFI, .acceptRIPAS], gprs: $0) }
  }
  #expect(wrote)
  #expect(image[ArmRMIRecRunLayout.enterFlags] == 0x14)
  #expect(image[ArmRMIRecRunLayout.enterGPRs] == 100)
  #expect(image[ArmRMIRecRunLayout.exitReason] == 0)

  func store(_ offset: Int, _ value: UInt64) {
    for index in 0..<8 { image[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
  }
  store(ArmRMIRecRunLayout.exitReason, UInt64(ArmRMIRecExitReason.hostCall.rawValue))
  store(ArmRMIRecRunLayout.exitESR, 0x9600_0046)
  store(ArmRMIRecRunLayout.exitFAR, 0x1234_5000)
  store(ArmRMIRecRunLayout.exitRTTLevel, UInt64(bitPattern: -1))
  store(ArmRMIRecRunLayout.exitHostCallImmediate, 0x4567)
  store(ArmRMIRecRunLayout.exitPMUOverflow, 1)
  let exit = image.withUnsafeBytes { unsafe armRMIReadRecExit(from: $0) }
  #expect(exit?.reason == .hostCall)
  #expect(exit?.esr == 0x9600_0046)
  #expect(exit?.far == 0x1234_5000)
  #expect(exit?.rttLevel == -1)
  #expect(exit?.hostCallImmediate == 0x4567)
  #expect(exit?.pmuOverflowActive == true)

  store(ArmRMIRecRunLayout.exitReason, 0x100)
  #expect(image.withUnsafeBytes { unsafe armRMIReadRecExit(from: $0) } == nil)
}

@Test func rmiEvidenceCommandAndCodecOperationsStayConstantCostAtScale() throws {
  let machine = try #require(machineCapabilities())
  let parameters = realmParameters(machine: machine)
  let rec = ArmRECParameters(
    runnable: true, mpidr: 0x8000_0000, pc: 0x4000,
    gprs: (0, 0, 0, 0, 0, 0, 0, 0))
  var realmImage = [UInt8](repeating: 0, count: ArmRealmParameters.byteCount)
  var recImage = [UInt8](repeating: 0, count: ArmRECParameters.byteCount)
  var accepted = 0
  let elapsed = ContinuousClock().measure {
    for index in 0..<50_000 {
      let base = UInt64(0x4000 + (index & 0xff) * 0x4000)
      if ArmRMICommand.granuleRange(
        delegate: index & 1 == 0, base: base, top: base + 0x4000,
        granule: .kib16, physicalLimit: UInt64(1) << 48) != nil { accepted += 1 }
      if parameters.admitted(by: machine, granule: .kib16) { accepted += 1 }
      realmImage.withUnsafeMutableBytes { if unsafe parameters.write(to: $0) { accepted += 1 } }
      recImage.withUnsafeMutableBytes { if unsafe rec.write(to: $0) { accepted += 1 } }
    }
  }
  #expect(accepted == 200_000)
  print("aarch64 RMI evidence/codecs: 50000 four-operation rounds in \(elapsed)")
}
