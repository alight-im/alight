import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func migrationAdmissionNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func admissionPlan(
  architecture: MachineCpuArchitecture = .x64,
  memoryBytes: UInt64 = 4 * 4096,
  pageShift: UInt8 = 12,
  sockets: Int = 1,
  coresPerSocket: Int = 2,
  threadsPerCore: Int = 1,
  presentCpus: Int = 2,
  featureMask: UInt64 = 0x31,
  requiredDevices: UInt64 = 0b1010,
  stateRevision: UInt16 = MigrationMachinePlan.stateRevision,
  configuration: [UInt8] = [1, 3, 3, 7]
) -> MigrationMachinePlan? {
  MigrationMachinePlan(
    architecture: architecture,
    memoryBytes: memoryBytes,
    pageShift: pageShift,
    sockets: sockets,
    coresPerSocket: coresPerSocket,
    threadsPerCore: threadsPerCore,
    presentCpus: presentCpus,
    featureMask: featureMask,
    requiredDevices: requiredDevices,
    stateRevision: stateRevision,
    configuration: configuration)
}

private func admissionError(
  _ result: Result<MigrationMachineOffer, MigrationMachineAdmissionError>
) -> MigrationMachineAdmissionError? {
  if case .failure(let error) = result { return error }
  return nil
}

private func answerError(
  _ result: Result<MigrationMachineAdmissionAnswer, MigrationMachineAdmissionError>
) -> MigrationMachineAdmissionError? {
  if case .failure(let error) = result { return error }
  return nil
}

@Test func migrationMachineOfferRoundTripsItsExactCanonicalBytes() throws {
  let plan = try #require(admissionPlan())
  let offer = try #require(MigrationMachineOffer(epoch: 77, plan: plan))
  let bytes = offer.canonicalBytes()

  #expect(bytes.count == MigrationMachineOffer.fixedHeaderBytes + plan.configuration.count)
  // The complete byte string is the compatibility fixture, not merely a
  // round-trip of whatever this implementation currently emits. It pins the
  // outer magic, revision and epoch; the exact present-population field; the
  // embedded immutable identity header; little-endian architecture, memory,
  // topology, feature and device words; and the uninterpreted configuration.
  #expect(
    bytes == [
      0x54, 0x56, 0x4d, 0x48, 0x01, 0x00, 0x00, 0x00,
      0x4d, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x02, 0x00, 0x00, 0x00,
      0x54, 0x56, 0x4d, 0x49, 0x01, 0x00, 0x01, 0x00,
      0x02, 0x0c, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x01, 0x00, 0x02, 0x00, 0x01, 0x00,
      0x31, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x0a, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x01, 0x03, 0x03, 0x07,
    ])

  switch MigrationMachineOffer.decodeExact(bytes) {
  case .success(let decoded):
    #expect(decoded == offer)
    #expect(decoded.machineIdentity == plan.machineIdentity)
  case .failure(let error):
    Issue.record("valid offer rejected: \(error)")
  }

  // Present CPU count is transfer shape, not immutable machine identity. A
  // retry after hot-plug therefore still names the same machine, while every
  // creation-semantic field remains inside the digest.
  let hotter = try #require(admissionPlan(presentCpus: 1))
  #expect(hotter.machineIdentity == plan.machineIdentity)
  #expect(admissionPlan(configuration: [1, 3, 3, 8])?.machineIdentity != plan.machineIdentity)
  #expect(admissionPlan(memoryBytes: 8 * 4096)?.machineIdentity != plan.machineIdentity)
  #expect(admissionPlan(requiredDevices: 0b1000)?.machineIdentity != plan.machineIdentity)
  #expect(admissionPlan(featureMask: 0x30)?.machineIdentity != plan.machineIdentity)
  #expect(admissionPlan(stateRevision: 2)?.machineIdentity != plan.machineIdentity)
  #expect(admissionPlan(architecture: .rv64)?.machineIdentity != plan.machineIdentity)
}

@Test func migrationMachineOfferRejectsMalformedAndNoncanonicalWire() throws {
  let plan = try #require(admissionPlan())
  let offer = try #require(MigrationMachineOffer(epoch: 3, plan: plan))
  let bytes = offer.canonicalBytes()

  #expect(admissionError(MigrationMachineOffer.decodeExact(Array(bytes.dropLast()))) == .truncated)
  #expect(admissionError(MigrationMachineOffer.decodeExact(bytes + [0])) == .trailingBytes)
  #expect(admissionError(MigrationMachineOffer.decodeExact(Array(bytes.prefix(20)))) == .truncated)

  var unsupported = bytes
  unsupported[4] = 2
  #expect(admissionError(MigrationMachineOffer.decodeExact(unsupported)) == .unsupportedVersion)

  var reserved = bytes
  reserved[6] = 1
  #expect(admissionError(MigrationMachineOffer.decodeExact(reserved)) == .malformed)

  var badArchitecture = bytes
  badArchitecture[28] = 9
  #expect(admissionError(MigrationMachineOffer.decodeExact(badArchitecture)) == .malformed)

  var badMemory = bytes
  // The memory-bytes field begins at identity offset 10 inside the outer
  // header: make it no longer page aligned.
  badMemory[20 + 10] = 1
  #expect(admissionError(MigrationMachineOffer.decodeExact(badMemory)) == .malformed)

  var badConfigurationLength = bytes
  badConfigurationLength[20 + 40] = 255
  #expect(admissionError(MigrationMachineOffer.decodeExact(badConfigurationLength)) == .truncated)
}

@Test func migrationAdmissionDecisionsAreOrderedAndExact() throws {
  let plan = try #require(admissionPlan(featureMask: 0b1101))
  let offer = try #require(MigrationMachineOffer(epoch: 8, plan: plan))

  let accepted = evaluateMigrationMachineOffer(
    offer, hostArchitecture: .x64, hostCommonFeatures: 0b1111) { _ in true }
  #expect(accepted.decision == .accepted)
  #expect(accepted.machineIdentity == offer.machineIdentity)

  #expect(
    evaluateMigrationMachineOffer(
      offer, hostArchitecture: .aarch64, hostCommonFeatures: 0b1111) { _ in true }
      .decision == .incompatibleArchitecture)
  #expect(
    evaluateMigrationMachineOffer(
      offer, hostArchitecture: .x64, hostCommonFeatures: 0b0101) { _ in true }
      .decision == .insufficientCpuFeatures)
  #expect(
    evaluateMigrationMachineOffer(
      offer, hostArchitecture: .x64, hostCommonFeatures: 0b1111) { _ in false }
      .decision == .machineRefused)

  // An unsupported stopped-state format is refused before the machine
  // composer is consulted, even when architecture and features match.
  var composerCalled = false
  let futurePlan = try #require(admissionPlan(stateRevision: 2))
  let future = try #require(MigrationMachineOffer(epoch: 8, plan: futurePlan))
  let unsupported = evaluateMigrationMachineOffer(
    future, hostArchitecture: .x64, hostCommonFeatures: .max) { _ in
      composerCalled = true
      return true
    }
  #expect(unsupported.decision == .unsupportedStateRevision)
  #expect(!composerCalled)
  #expect(future.makeSourceTransfer() == nil)
  #expect(future.makeDestinationTransfer() == nil)
}

@Test func migrationAdmissionAnswerRoundTripsAndBindsOneMachineOnce() throws {
  let plan = try #require(admissionPlan())
  let offer = try #require(MigrationMachineOffer(epoch: 9, plan: plan))
  let answer = evaluateMigrationMachineOffer(
    offer, hostArchitecture: .x64, hostCommonFeatures: plan.featureMask) { _ in true }
  let bytes = answer.canonicalBytes()
  #expect(bytes.count == MigrationMachineAdmissionAnswer.byteCount)

  switch MigrationMachineAdmissionAnswer.decodeExact(bytes) {
  case .success(let decoded): #expect(decoded == answer)
  case .failure(let error): Issue.record("valid answer rejected: \(error)")
  }

  var admission = MigrationSourceAdmission(offer: offer)
  switch admission.acceptAnswerBytes(bytes) {
  case .success(let outcome): #expect(outcome == .admitted)
  case .failure(let error): Issue.record("valid source admission rejected: \(error)")
  }
  #expect(admission.outcome == .admitted)

  if case .failure(let error) = admission.acceptAnswerBytes(bytes) {
    #expect(error == .duplicateAnswer)
  } else {
    Issue.record("a second admission answer was accepted")
  }

  let otherPlan = try #require(admissionPlan(configuration: [9]))
  let otherOffer = try #require(MigrationMachineOffer(epoch: 9, plan: otherPlan))
  var otherAdmission = MigrationSourceAdmission(offer: otherOffer)
  if case .failure(let error) = otherAdmission.acceptAnswerBytes(bytes) {
    #expect(error == .wrongMachine)
  } else {
    Issue.record("an answer for another machine was accepted")
  }

  #expect(answerError(MigrationMachineAdmissionAnswer.decodeExact(Array(bytes.dropLast()))) == .truncated)
  #expect(answerError(MigrationMachineAdmissionAnswer.decodeExact(bytes + [0])) == .trailingBytes)
  var wrongDecision = bytes
  wrongDecision[6] = 99
  #expect(answerError(MigrationMachineAdmissionAnswer.decodeExact(wrongDecision)) == .malformed)
}

@Test func migrationAdmissionBytesComposeOfferEvaluationAndSourceAcceptance() throws {
  let plan = try #require(admissionPlan())
  let offer = try #require(MigrationMachineOffer(epoch: 10, plan: plan))
  var composerPlans: [MigrationMachinePlan] = []

  switch answerMigrationMachineOfferBytes(
    offer.canonicalBytes(), hostArchitecture: .x64,
    hostCommonFeatures: plan.featureMask | 0x100,
    machineComposerAdmits: { plan in
      composerPlans.append(plan)
      return true
    }
  ) {
  case .failure(let error):
    Issue.record("valid offer bytes rejected: \(error)")
  case .success(let answered):
    #expect(answered.offer == offer)
    #expect(answered.answer.decision == .accepted)
    #expect(composerPlans == [plan])
    var source = MigrationSourceAdmission(offer: offer)
    let outcome = try source.acceptAnswerBytes(answered.answer.canonicalBytes()).get()
    #expect(outcome == .admitted)
  }
}

@Test func migrationAdmissionCarriesTheLargestTopologyAndConfigurationBound() throws {
  let configuration = [UInt8](repeating: 0xa5, count: MigrationMachinePlan.configurationByteLimit)
  let plan = try #require(
    admissionPlan(
      sockets: 512, coresPerSocket: 1, threadsPerCore: 1,
      presentCpus: 512, configuration: configuration))
  #expect(plan.maximumCpus == 512)
  let offer = try #require(MigrationMachineOffer(epoch: 11, plan: plan))
  let bytes = offer.canonicalBytes()
  #expect(bytes.count == MigrationMachineOffer.fixedHeaderBytes + configuration.count)

  switch MigrationMachineOffer.decodeExact(bytes) {
  case .success(let decoded):
    #expect(decoded.plan.presentCpus == 512)
    #expect(decoded.plan.configuration.count == MigrationMachinePlan.configurationByteLimit)
    #expect(decoded.makeSourceTransfer()?.cpuCount == 512)
    #expect(decoded.makeDestinationTransfer()?.cpuCount == 512)
  case .failure(let error):
    Issue.record("maximum bounded offer rejected: \(error)")
  }

  #expect(
    admissionPlan(configuration: [UInt8](repeating: 0, count: MigrationMachinePlan.configurationByteLimit + 1)) == nil)
  #expect(admissionPlan(sockets: 513, coresPerSocket: 1, threadsPerCore: 1, presentCpus: 513) == nil)
}

/// §1.3 scale rule for machine admission: decoding and evaluating one bounded
/// offer is work proportional to that offer's bytes only. No admission table,
/// digest cache or history grows as attempts are repeated, so the cost of a
/// fixed maximum-size offer must not increase with the number of prior
/// admissions handled by the process.
@Test func migrationAdmissionWireCostDoesNotGrowWithAttemptHistory() throws {
  let configuration = [UInt8](repeating: 0x5a, count: MigrationMachinePlan.configurationByteLimit)
  let plan = try #require(admissionPlan(configuration: configuration))
  let offer = try #require(MigrationMachineOffer(epoch: 12, plan: plan))
  let bytes = offer.canonicalBytes()
  let iterations = 600
  let batch = 100
  var batchTimes: [UInt64] = []
  var accepted = 0
  var start = migrationAdmissionNanoseconds()
  for iteration in 0..<iterations {
    switch answerMigrationMachineOfferBytes(
      bytes, hostArchitecture: .x64, hostCommonFeatures: 0x31,
      machineComposerAdmits: { candidate in candidate == plan }
    ) {
    case .success(let answered) where answered.answer.decision == .accepted:
      accepted += 1
    default:
      break
    }
    if (iteration + 1) % batch == 0 {
      let end = migrationAdmissionNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }
  #expect(accepted == iterations)
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].sorted()[halves / 2]
  let late = batchTimes[halves...].sorted()[halves / 2]
  print("migration admission batch times (ns per \(batch)): \(batchTimes)")
  #expect(late <= max(early * 2, 2_000_000))
}
