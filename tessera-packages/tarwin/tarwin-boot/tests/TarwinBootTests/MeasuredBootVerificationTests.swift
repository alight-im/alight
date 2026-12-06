import KCore
import TarwinBoot
import Testing

private func le32(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func specHeader() -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + le32(0) + [0, 2, 0, 2] + le32(1)
    + [11, 0, 32, 0, 0]
  return le32(0) + le32(3) + [UInt8](repeating: 0, count: 20) + le32(UInt32(spec.count)) + spec
}

private func measurementEvent(
  _ pcr: UInt32, _ label: String, digest: [UInt8], type: UInt32 = 13
) -> [UInt8] {
  le32(pcr) + le32(type) + le32(1) + [11, 0] + digest
    + le32(UInt32(label.utf8.count)) + label.utf8
}

private func digestBytes(_ value: borrowing InlineArray<32, UInt8>) -> [UInt8] {
  var result: [UInt8] = []
  result.reserveCapacity(32)
  for i in 0..<32 { result.append(value[i]) }
  return result
}

let verificationBootSet: [UInt8] = (0..<256).map { UInt8($0 ^ 0x5a) }

private func bootSetDigest() -> [UInt8] {
  verificationBootSet.withUnsafeBytes { bytes in
    guard let digest = bootMeasurementSHA256(bytes) else { return [] }
    return digestBytes(digest)
  }
}

func verificationLog(
  configurationDigest: UInt8 = 2, developerMode: Bool = false
) -> [UInt8] {
  var records = measurementEvent(5, "firmware", digest: [UInt8](repeating: 9, count: 32))
  records += measurementEvent(8, "Tarwin boot set", digest: bootSetDigest())
  records += measurementEvent(
    9, "Tarwin boot configuration", digest: [UInt8](repeating: configurationDigest, count: 32))
  if developerMode {
    let statement = "Tarwin developer mode"
    var digest: [UInt8] = []
    Array(statement.utf8).withUnsafeBytes { bytes in
      if let hashed = bootMeasurementSHA256(bytes) { digest = digestBytes(hashed) }
    }
    records += measurementEvent(9, statement, digest: digest)
  }
  return specHeader() + records
}

func livePCRReader(
  for log: [UInt8], wrongIndex: UInt8? = nil, unreadable: UInt8? = nil
) -> (UInt8) -> InlineArray<32, UInt8>? {
  let zero = InlineArray<32, UInt8>(repeating: 0)
  var values: [UInt8: InlineArray<32, UInt8>] = [:]
  for index in [UInt8(8), UInt8(9)] {
    log.withUnsafeBytes { bytes in
      if var replayed = replayMeasuredPCR(bytes, index: index, initial: zero) {
        if wrongIndex == index { replayed[0] ^= 0xff }
        values[index] = replayed
      }
    }
  }
  return { index in
    if unreadable == index { return nil }
    return values[index]
  }
}

private func verify(
  _ log: [UInt8], bootSet: [UInt8] = verificationBootSet,
  readPCR: ((UInt8) -> InlineArray<32, UInt8>?)? = nil
) -> Result<MeasuredBootEvidence, MeasuredBootVerificationFailure> {
  log.withUnsafeBytes { logBytes in
    bootSet.withUnsafeBytes { setBytes in
      verifyMeasuredBootLog(
        logBytes, bootSet: setBytes, readPCR: readPCR ?? livePCRReader(for: log))
    }
  }
}

@Test func aCompleteLogVerifiesAgainstLivePCRs() throws {
  let log = verificationLog()
  let evidence = try verify(log).get()
  #expect(!evidence.developerMode)
  let zero = InlineArray<32, UInt8>(repeating: 0)
  log.withUnsafeBytes { bytes in
    let replayed = replayMeasuredPCR(bytes, index: 8, initial: zero)
    #expect(replayed.map { digestBytes($0) } == digestBytes(evidence.pcr8))
  }
}

@Test func aDeveloperModeBootIsEvidenceInTheVerifiedLog() throws {
  let evidence = try verify(verificationLog(developerMode: true)).get()
  #expect(evidence.developerMode)
}

@Test func aTruncatedLogIsMalformedEvidence() {
  let log = verificationLog()
  if case .failure(let failure) = verify(Array(log.dropLast(3))) {
    #expect(failure == .logMalformed)
  } else {
    Issue.record("a truncated log must not verify")
  }
}

@Test func missingAndMisorderedMeasurementsAreAbsentEvidence() {
  var missing = measurementEvent(8, "Tarwin boot set", digest: bootSetDigest())
  if case .failure(let failure) = verify(specHeader() + missing) {
    #expect(failure == .bootSetMeasurementAbsent)
  } else {
    Issue.record("a log without the configuration measurement must not verify")
  }
  missing = measurementEvent(9, "Tarwin boot configuration", digest: [UInt8](repeating: 2, count: 32))
    + measurementEvent(8, "Tarwin boot set", digest: bootSetDigest())
  if case .failure(let failure) = verify(specHeader() + missing) {
    #expect(failure == .bootSetMeasurementAbsent)
  } else {
    Issue.record("out-of-order measurements must not verify")
  }
}

@Test func aMeasurementOfDifferentBytesIsSubstitutionEvidence() {
  let archive = measurementEvent(
    8, "Tarwin boot set", digest: [UInt8](repeating: 7, count: 32))
  let configuration = measurementEvent(
    9, "Tarwin boot configuration", digest: [UInt8](repeating: 2, count: 32))
  if case .failure(let failure) = verify(specHeader() + archive + configuration) {
    #expect(failure == .bootSetDigestMismatch)
  } else {
    Issue.record("a measurement of other bytes must not verify")
  }
}

@Test func aMisplacedDeveloperStatementIsExactEvidence() {
  var digest: [UInt8] = []
  Array("Tarwin developer mode".utf8).withUnsafeBytes { bytes in
    if let hashed = bootMeasurementSHA256(bytes) { digest = digestBytes(hashed) }
  }
  let statement = measurementEvent(9, "Tarwin developer mode", digest: digest)
  let archive = measurementEvent(8, "Tarwin boot set", digest: bootSetDigest())
  let configuration = measurementEvent(
    9, "Tarwin boot configuration", digest: [UInt8](repeating: 2, count: 32))
  if case .failure(let failure) = verify(specHeader() + archive + statement + configuration) {
    #expect(failure == .developerModeMeasurementMalformed)
  } else {
    Issue.record("a developer statement before the configuration must not verify")
  }
}

@Test func aSeparatedDeveloperStatementIsExactEvidence() {
  var digest: [UInt8] = []
  Array("Tarwin developer mode".utf8).withUnsafeBytes { bytes in
    if let hashed = bootMeasurementSHA256(bytes) { digest = digestBytes(hashed) }
  }
  let statement = measurementEvent(9, "Tarwin developer mode", digest: digest)
  let archive = measurementEvent(8, "Tarwin boot set", digest: bootSetDigest())
  let configuration = measurementEvent(
    9, "Tarwin boot configuration", digest: [UInt8](repeating: 2, count: 32))
  let firmware = measurementEvent(5, "firmware", digest: [UInt8](repeating: 9, count: 32))
  if case .failure(let failure) = verify(
    specHeader() + archive + configuration + firmware + statement)
  {
    #expect(failure == .developerModeMeasurementMalformed)
  } else {
    Issue.record("a developer statement separated from the configuration must not verify")
  }
}

@Test func unreadableAndDisagreeingLivePCRsAreMachineEvidence() {
  let log = verificationLog()
  if case .failure(let failure) = verify(log, readPCR: livePCRReader(for: log, unreadable: 8)) {
    #expect(failure == .pcrUnreadable(index: 8))
  } else {
    Issue.record("an unreadable PCR must not verify")
  }
  if case .failure(let failure) = verify(log, readPCR: livePCRReader(for: log, wrongIndex: 9)) {
    #expect(failure == .pcrMismatch(index: 9))
  } else {
    Issue.record("a disagreeing PCR must not verify")
  }
}

private struct MeasuredBootFixture {
  var info: BootInfo
  var block: [UInt8]
  var map: [UInt8]
  var log: [UInt8]
  var bootSet: [UInt8]
  var logAddress: UInt64
  var bootSetAddress: UInt64
  var blockAddress: UInt64
  var mapAddress: UInt64
}

private func measuredBootFixture() -> MeasuredBootFixture {
  var regions = [
    PhysicalRegion(base: 0x10000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x12000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x20000, length: 0x1800, kind: 7, attributes: 0),
    PhysicalRegion(base: 0x30000, length: 0x800, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x30800, length: 0x800, kind: 5, attributes: 0),
    PhysicalRegion(base: 0x40000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x50000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x100000, length: 0x800000, kind: 0, attributes: 0),
  ]
  regions.sort { $0.base < $1.base }
  let log = verificationLog()
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = 0x12000
  info.deviceTree = 0x50000
  info.rsdp = 0x50800
  info.mapCount = UInt64(regions.count)
  info.bootSet = 0x20000
  info.bootSetSize = UInt64(verificationBootSet.count)
  info.logAddress = 0x30000
  info.logSize = UInt64(log.count)
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x40000
  info.slot = 1
  info.security = 1
  info.entropy0 = 0x9e37_79b9_7f4a_7c15
  var map: [UInt8] = []
  for region in regions {
    for offset in 0..<32 { map.append(regionByte(region, offset: UInt64(offset))) }
  }
  return MeasuredBootFixture(
    info: info, block: (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) },
    map: map, log: log, bootSet: verificationBootSet,
    logAddress: 0x30000, bootSetAddress: 0x20000,
    blockAddress: 0x10000, mapAddress: 0x12000)
}

private func admitMeasuredFixture(
  _ fixture: MeasuredBootFixture, into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  let trainHistory = [TarwinTrainVersion.current]
  return trainHistory.withUnsafeBufferPointer { history in
    fixture.block.withUnsafeBytes { block in
      fixture.map.withUnsafeBytes { map in
        if case .failure(let failure) = composition.admitHandoff(
          block: block, at: fixture.blockAddress, map: map, at: fixture.mapAddress,
          currentTrain: .current, trainHistory: history)
        { return failure }
        return nil
      }
    }
  }
}

private func admitMeasuredBoot(
  _ fixture: MeasuredBootFixture, into composition: inout EarlyBootComposition,
  logAddress: UInt64? = nil, bootSetAddress: UInt64? = nil
) -> Result<MeasuredBootEvidence, EarlyBootCompositionFailure> {
  fixture.log.withUnsafeBytes { log in
    fixture.bootSet.withUnsafeBytes { set in
      composition.admitMeasuredBoot(
        log: log, at: logAddress ?? fixture.logAddress,
        bootSet: set, at: bootSetAddress ?? fixture.bootSetAddress,
        readPCR: livePCRReader(for: fixture.log))
    }
  }
}

@Test func compositionAdmitsVerifiedMeasuredBootEvidence() throws {
  let fixture = measuredBootFixture()
  var composition = EarlyBootComposition()
  #expect(admitMeasuredFixture(fixture, into: &composition) == nil)
  let evidence = try admitMeasuredBoot(fixture, into: &composition).get()
  #expect(!evidence.developerMode)
  #expect(composition.measuredBootEvidence != nil)
}

@Test func measuredBootAdmissionRequiresTheHandoffAndIsOneShot() throws {
  let fixture = measuredBootFixture()
  var composition = EarlyBootComposition()
  if case .failure(let failure) = admitMeasuredBoot(fixture, into: &composition) {
    #expect(failure == .ordering(.handoffNotAdmitted))
  } else {
    Issue.record("measured-boot admission before the handoff must be refused")
  }
  #expect(admitMeasuredFixture(fixture, into: &composition) == nil)
  guard case .success = admitMeasuredBoot(fixture, into: &composition) else {
    Issue.record("first admission must succeed")
    return
  }
  if case .failure(let failure) = admitMeasuredBoot(fixture, into: &composition) {
    #expect(failure == .measuredBootAlreadyAdmitted)
  } else {
    Issue.record("re-admission must be exact one-shot evidence")
  }
}

@Test func substitutedExtentsAreExactCallerEvidence() {
  let fixture = measuredBootFixture()
  var composition = EarlyBootComposition()
  #expect(admitMeasuredFixture(fixture, into: &composition) == nil)
  if case .failure(let failure) = admitMeasuredBoot(
    fixture, into: &composition, logAddress: fixture.logAddress + 0x100)
  {
    #expect(
      failure == .measuredBootLogExtentMismatch(
        admittedAddress: fixture.logAddress, admittedBytes: UInt64(fixture.log.count),
        presentedAddress: fixture.logAddress + 0x100, presentedBytes: UInt64(fixture.log.count)))
  } else {
    Issue.record("a substituted log extent must be refused")
  }
  if case .failure(let failure) = admitMeasuredBoot(
    fixture, into: &composition, bootSetAddress: fixture.bootSetAddress + 0x100)
  {
    #expect(
      failure == .measuredBootSetExtentMismatch(
        admittedAddress: fixture.bootSetAddress, admittedBytes: UInt64(fixture.bootSet.count),
        presentedAddress: fixture.bootSetAddress + 0x100,
        presentedBytes: UInt64(fixture.bootSet.count)))
  } else {
    Issue.record("a substituted boot-set extent must be refused")
  }
}

@Test func aHandoffWithoutALogIsExactAbsenceEvidence() {
  var fixture = measuredBootFixture()
  fixture.info.logAddress = 0
  fixture.info.logSize = 0
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  #expect(admitMeasuredFixture(fixture, into: &composition) == nil)
  if case .failure(let failure) = admitMeasuredBoot(fixture, into: &composition) {
    #expect(failure == .measuredBootLogAbsentInHandoff)
  } else {
    Issue.record("a handoff without a log must be exact absence evidence")
  }
}

@Test func verificationFailureSurfacesExactlyThroughComposition() {
  var fixture = measuredBootFixture()
  fixture.log = Array(fixture.log.dropLast(3))
  fixture.info.logSize = UInt64(fixture.log.count)
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  #expect(admitMeasuredFixture(fixture, into: &composition) == nil)
  if case .failure(let failure) = admitMeasuredBoot(fixture, into: &composition) {
    #expect(failure == .measuredBootVerification(.logMalformed))
  } else {
    Issue.record("a malformed log must surface its exact evidence")
  }
  #expect(composition.measuredBootEvidence == nil)
}

@available(macOS 26, *)
private struct ContinuationPort: TpmPort {
  var bytes = [UInt8](repeating: 0, count: 256)
  var pcrs: [UInt32: InlineArray<32, UInt8>] = [:]
  var commands: [UInt32] = []

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  mutating func submit(_ size: UInt64) -> UInt64 {
    func be(_ at: Int, _ count: Int) -> Int {
      bytes[at..<at + count].reduce(0) { $0 << 8 | Int($1) }
    }
    guard size == be(2, 4), size >= 10 else { return 0 }
    let code = be(6, 4)
    commands.append(UInt32(code))
    var result: [UInt8]
    switch code {
    case 0x17e:
      guard size == 20, be(0, 2) == 0x8001, be(10, 4) == 1, be(14, 2) == 11 else { return 0 }
      let mask = bytes[18]
      var index: UInt32 = 8
      while index < 12, mask != UInt8(1) << UInt8(index - 8) { index += 1 }
      let digest = pcrs[index] ?? InlineArray<32, UInt8>(repeating: 0)
      result = [0x80, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 1, 0, 11,
        3, 0, mask, 0, 0, 0, 0, 1, 0, 32]
      for i in 0..<32 { result.append(digest[i]) }
    case 0x182:
      guard size >= 65, be(0, 2) == 0x8002 else { return 0 }
      let index = UInt32(be(10, 4))
      var digest = InlineArray<32, UInt8>(repeating: 0)
      for i in 0..<32 { digest[i] = bytes[33 + i] }
      pcrs[index] = extendSHA256PCR(
        previous: pcrs[index] ?? InlineArray<32, UInt8>(repeating: 0), event: digest)
      result = [0x80, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]
    default:
      return 0
    }
    bytes.replaceSubrange(..<result.count, with: result)
    return UInt64(result.count)
  }
}

@available(macOS 26, *)
@Test func continuationCopiesTheVerifiedPrefixExactlyOnce() throws {
  let fixture = measuredBootFixture()
  var composition = EarlyBootComposition()
  try #require(admitMeasuredFixture(fixture, into: &composition) == nil)
  _ = try admitMeasuredBoot(fixture, into: &composition).get()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 256)
  try memory.withUnsafeMutableBytes { buffer in
    switch composition.admitMeasuredBootLogContinuation(into: buffer) {
    case .success(let continuation):
      let usedBytes = continuation.usedBytes
      let capacityBytes = continuation.capacityBytes
      let stopped = continuation.stopped
      let firstByte = continuation.byteAt(0)
      let lastByte = continuation.byteAt(UInt64(fixture.log.count - 1))
      #expect(usedBytes == UInt64(fixture.log.count))
      #expect(capacityBytes == buffer.count)
      #expect(!stopped)
      #expect(firstByte == fixture.log[0])
      #expect(lastByte == fixture.log.last)
    case .failure(let failure):
      Issue.record("continuation admission failed: \(failure)")
    }
  }
  memory.withUnsafeMutableBytes { buffer in
    if case .failure(let failure) = composition.admitMeasuredBootLogContinuation(into: buffer) {
      #expect(failure == .measuredBootLogContinuationAlreadyAdmitted)
    } else {
      Issue.record("the machine's one measurement continuation was issued twice")
    }
  }
}

@available(macOS 26, *)
@Test func continuationRejectsMutationCapacityAndBootBlockOverlapBeforeWriting() throws {
  var fixture = measuredBootFixture()
  var composition = EarlyBootComposition()
  try #require(admitMeasuredFixture(fixture, into: &composition) == nil)
  _ = try admitMeasuredBoot(fixture, into: &composition).get()
  var small = [UInt8](repeating: 0, count: fixture.log.count)
  small.withUnsafeMutableBytes { buffer in
    if case .failure(let failure) = composition.admitMeasuredBootLogContinuation(into: buffer) {
      guard case .measuredBootLogContinuationCapacityTooSmall(let required, let provided) = failure
      else {
        Issue.record("small continuation memory did not expose exact capacity evidence")
        return
      }
      #expect(provided == buffer.count && required > buffer.count)
    } else {
      Issue.record("continuation memory without spare event capacity was accepted")
    }
  }
  #expect(!composition.measuredBootLogContinuationAdmitted)
  fixture.log[fixture.log.count - 1] ^= 1
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 128)
  memory.withUnsafeMutableBytes { buffer in
    if case .failure(let failure) = composition.admitMeasuredBootLogContinuation(into: buffer) {
      #expect(failure == .measuredBootLogMutated)
    } else {
      Issue.record("a substituted verified log became continuation evidence")
    }
  }
  #expect(!composition.measuredBootLogContinuationAdmitted)
  #expect(memory.allSatisfy { $0 == 0 })
}

@available(macOS 26, *)
@Test func continuationMeasurementsExtendTrackedPCRChainsWithoutReplayingHistory() throws {
  let fixture = measuredBootFixture()
  var composition = EarlyBootComposition()
  try #require(admitMeasuredFixture(fixture, into: &composition) == nil)
  _ = try admitMeasuredBoot(fixture, into: &composition).get()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 8192)
  try memory.withUnsafeMutableBytes { buffer in
    switch composition.admitMeasuredBootLogContinuation(into: buffer) {
    case .success(var continuation):
      var expected = InlineArray<32, UInt8>(repeating: 0)
      var port = ContinuationPort()
      for round in 0..<64 {
        var measurement = InlineArray<32, UInt8>(repeating: 0)
        measurement[0] = UInt8(round + 1)
        let used = continuation.usedBytes
        let measured = continuation.measureSystemSnapshotRoot(
          expected: measurement, observed: measurement, port: &port, label: "r")
        let usedAfter = continuation.usedBytes
        #expect(measured)
        #expect(usedAfter > used)
        expected = extendSHA256PCR(previous: expected, event: measurement)
      }
      for i in 0..<32 { #expect(continuation.pcr11[i] == expected[i]) }
      #expect(port.commands.filter { $0 == 0x182 }.count == 64)
    case .failure(let failure):
      Issue.record("continuation admission failed: \(failure)")
    }
  }
}
