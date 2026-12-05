import TarwinArchHostedMachine
import TarwinAttest
import TarwinAttestService
import Tarboot
import TarwinBoot
import TarwinSecurity
import TarwinSecurityService

// The security.attestation-challenge acceptance case over the hosted
// machine (Tarwin.md sections 6.4, 25.6 and 34.1). Unlike the supplemental
// mechanism cases, every step is the production composition: tarboot's own
// SoC measurement sequence extends the hosted machine's TPM through
// tarwin-boot's FIFO transport, the kernel attestation state machine's
// backend transitions commit through tarwin-attest's TPM backend against the
// same live registers, the statement is the security service's canonical
// transcript and DICE evidence, and the verifier is the production policy,
// transcript and chain validation. The hosted TPM is a real TPM 2.0 model,
// so the before/after register proofs of every transition are read back from
// device state rather than asserted by a scripted port.

private func attestationCDI(_ value: UInt8) -> [UInt8] {
  (0..<32).map { value &+ UInt8($0) }
}

private func attestationLayerKey(_ cdi: [UInt8]) -> [UInt8]? {
  var key = [UInt8](repeating: 0, count: 32)
  let derived = cdi.withUnsafeBytes { cdiBytes in
    key.withUnsafeMutableBytes { diceLayerPublicKey(cdi: cdiBytes, into: $0) }
  }
  return derived ? key : nil
}

/// The certificate chain tarboot's layer and the kernel layer hand down for
/// a device whose layers hold `cdis`: layer zero covers the boot set and
/// boot configuration, layer one the remaining three measurements (BO-013).
private func attestationCertificates(
  cdis: [[UInt8]], measurements: BootMeasurements
) -> [UInt8]? {
  let spans = [2, 3]
  var out: [UInt8] = []
  var first = 0
  for layer in 0..<spans.count {
    guard let subject = attestationLayerKey(cdis[layer + 1]) else { return nil }
    var certificate = [UInt8](repeating: 0, count: diceLayerCertificateBytes)
    let issued = cdis[layer].withUnsafeBytes { issuer in
      subject.withUnsafeBytes { subjectBytes in
        certificate.withUnsafeMutableBytes {
          issueDiceLayerCertificate(
            issuerCDI: issuer, layer: layer, first: first, count: spans[layer],
            measurements: measurements, subjectPublicKey: subjectBytes, into: $0)
        }
      }
    }
    guard issued else { return nil }
    out += certificate
    first += spans[layer]
  }
  return out
}

/// One TPM2_PCR_Read of PCRs 8 through 12 through the production command
/// encoding and response validation, answered by the hosted machine's TPM.
private func readLiveAttestationPCRs<Port: TpmPort>(_ port: inout Port) -> AttestationPCRState? {
  var command = [UInt8](repeating: 0, count: 20)
  let encoded = command.withUnsafeMutableBytes { encodeTarwinPCRReadCommand(into: $0) }
  guard encoded == 20 else { return nil }
  for index in 0..<20 { port.putByte(UInt64(index), value: command[index]) }
  let received = port.submit(20)
  guard received >= 10, received <= port.byteCount() else { return nil }
  var response = [UInt8](repeating: 0, count: Int(received))
  for index in 0..<Int(received) { response[index] = port.byteAt(UInt64(index)) }
  return response.withUnsafeBytes { bytes in
    guard case .success(let snapshot) = decodeTarwinPCRReadResponse(bytes) else { return nil }
    return snapshot.pcrs
  }
}

// MARK: security.measured-firmware

private struct HostedMeasuredFirmwareRun {
  var transport = false
  var started = false
  var initialPCRsZero = false
  var measured = false
  var exactLogBytes = false
  var eventShape = false
  var handoffVerified = false
  var wrongBootDigestRefused = false
  var wrongConfigurationDigestRefused = false
  var mutatedBootDigestRefused = false
  var mutatedPayloadRefused = false
  var truncatedLogRefused = false
  var liveMismatchRefused = false
  var wrongDeveloperExpectationRefused = false
  var reset = false

  var complete: Bool {
    transport && started && initialPCRsZero && measured && exactLogBytes && eventShape
      && handoffVerified && wrongBootDigestRefused && wrongConfigurationDigestRefused
      && mutatedBootDigestRefused && mutatedPayloadRefused && truncatedLogRefused
      && liveMismatchRefused && wrongDeveloperExpectationRefused
  }
}

private func measuredFirmwareDigest(_ bytes: [UInt8]) -> InlineArray<32, UInt8>? {
  bytes.withUnsafeBytes { bootMeasurementSHA256($0) }
}

private func measuredFirmwareEntries(_ bytes: [UInt8]) -> [EventLogFormat.Entry]? {
  bytes.withUnsafeBytes { log in
    guard let format = EventLogFormat(log) else { return nil }
    var entries: [EventLogFormat.Entry] = []
    var position = format.firstEvent
    while position < log.count {
      guard let event = format.event(log, at: position) else { return nil }
      entries.append(event)
      position = event.payload.upperBound
    }
    return position == log.count ? entries : nil
  }
}

private func measuredFirmwarePayload(
  _ bytes: [UInt8], _ event: EventLogFormat.Entry, _ label: StaticString
) -> Bool {
  guard event.payload.count == label.utf8CodeUnitCount else { return false }
  for index in 0..<event.payload.count
  where bytes[event.payload.lowerBound + index] != label.utf8Start[index] {
    return false
  }
  return true
}

private func measuredFirmwareDigestMatches(
  _ bytes: [UInt8], _ event: EventLogFormat.Entry, _ digest: InlineArray<32, UInt8>
) -> Bool {
  for index in 0..<32 where bytes[event.sha256 + index] != digest[index] { return false }
  return true
}

private func verifyMeasuredFirmwareHandoff(
  _ bytes: [UInt8], bootSetDigest: InlineArray<32, UInt8>,
  bootConfigurationDigest: InlineArray<32, UInt8>, expectDeveloperMode: Bool,
  livePCRs: AttestationPCRState? = nil
) -> Result<TarbootMeasurementHandoff, MeasuredBootRejection> {
  bytes.withUnsafeBytes { log in
    verifyTarbootMeasurementHandoff(
      log, bootSetDigest: bootSetDigest, bootConfigurationDigest: bootConfigurationDigest,
      expectDeveloperMode: expectDeveloperMode, livePCRs: livePCRs)
  }
}

private func measuredFirmwareRejected(
  _ result: Result<TarbootMeasurementHandoff, MeasuredBootRejection>,
  _ rejection: MeasuredBootRejection
) -> Bool {
  guard case .failure(let error) = result else { return false }
  return error == rejection
}

private func measuredFirmwareFails(
  _ result: Result<TarbootMeasurementHandoff, MeasuredBootRejection>
) -> Bool {
  if case .failure = result { return true }
  return false
}

/// One cold boot's firmware measurements on the hosted TPM. The measurement,
/// event-log publication, PCR reads, replay and rejection probes are all the
/// production tarboot/tarwin-attest paths; only the boot-set bytes are the
/// case's fixture. `resetAtEnd` models firmware rebooting after the boot, so
/// the caller can boot the next machine on the same reset domain.
private func runMeasuredFirmwareBoot(
  _ machine: HostedMachine, developerMode: Bool, resetAtEnd: Bool,
  checks: inout HostedSecurityChecks
) -> HostedMeasuredFirmwareRun? {
  machine.run(cpu: 0) {
    var result = HostedMeasuredFirmwareRun()
    let bootSetContent = [UInt8](0..<64).map { UInt8(3 &+ $0) }
    let configurationContent = [UInt8](0..<48).map { UInt8(90 &+ $0) }
    guard let bootSetDigest = measuredFirmwareDigest(bootSetContent),
      let configurationDigest = measuredFirmwareDigest(configurationContent),
      let statementDigest = tarwinDeveloperModeDigest()
    else {
      checks.expect(false, "the production measurement digests compute")
      return result
    }

    var scratchBytes = [UInt8](repeating: 0, count: 4096)
    var logBytes = [UInt8](repeating: 0, count: 4096)
    scratchBytes.withUnsafeMutableBytes { scratch in
      logBytes.withUnsafeMutableBytes { logStorage in
        defer {
          if resetAtEnd { result.reset = machine.reset(.warm) }
        }
        guard var port = TPMFIFO(
          registers: HostedTPMWindow(machine.resetDomain.rootOfTrust),
          scratch: scratch, pollLimit: 4096)
        else {
          checks.expect(false, "the production FIFO transport binds the hosted TPM window")
          return
        }
        result.transport = true
        result.started = startSoCTPM(&port)
        checks.expect(result.started, "the hosted TPM starts through the production sequence")
        guard result.started else { return }

        result.initialPCRsZero = readLiveAttestationPCRs(&port) == AttestationPCRState()
        checks.expect(
          result.initialPCRsZero,
          "the boot begins with the exact zero cold-boot PCR state")

        guard var logState = beginSoCEventLog(logStorage) else {
          checks.expect(false, "the production event-log header publishes")
          return
        }
        result.measured = bootSetContent.withUnsafeBytes { bootSet in
          configurationContent.withUnsafeBytes { configuration in
            measureSoCBootSet(
              &port, state: &logState, log: logStorage,
              bootSet: bootSet, configuration: configuration,
              developerMode: developerMode)
          }
        }
        checks.expect(
          result.measured,
          "tarboot's production measurements extend PCRs 8 and 9 through the hosted TPM")
        guard result.measured else { return }

        result.exactLogBytes = logState.used == socBootEventLogBytes(developerMode: developerMode)
        checks.expect(
          result.exactLogBytes,
          "the published log ends exactly behind its firmware measurement events")
        let usedLogBytes = Array(
          UnsafeRawBufferPointer(start: logStorage.baseAddress, count: Int(logState.used)))
        guard let entries = measuredFirmwareEntries(usedLogBytes),
          entries.count == (developerMode ? 3 : 2),
          let bootEvent = entries.first,
          let configurationEvent = entries.dropFirst().first
        else {
          checks.expect(false, "the published log walks as exactly its measurement events")
          return
        }
        result.eventShape = bootEvent.pcr == 8 && bootEvent.type == 13
          && configurationEvent.pcr == 9 && configurationEvent.type == 13
          && measuredFirmwarePayload(usedLogBytes, bootEvent, "Tarwin boot set")
          && measuredFirmwareDigestMatches(usedLogBytes, bootEvent, bootSetDigest)
          && measuredFirmwarePayload(
            usedLogBytes, configurationEvent, "Tarwin boot configuration")
          && measuredFirmwareDigestMatches(usedLogBytes, configurationEvent, configurationDigest)
          && (!developerMode
            || (entries.count == 3 && entries[2].pcr == 9 && entries[2].type == 13
              && measuredFirmwarePayload(usedLogBytes, entries[2], developerModeMeasurementLabel)
              && measuredFirmwareDigestMatches(usedLogBytes, entries[2], statementDigest)))
        checks.expect(
          result.eventShape,
          "the exact boot-set, configuration and developer-mode measurements are ordered on PCRs 8 and 9")

        guard let live = readLiveAttestationPCRs(&port) else {
          checks.expect(false, "the production PCR read answers on the hosted TPM")
          return
        }
        if case .success(let handoff) = verifyMeasuredFirmwareHandoff(
          usedLogBytes, bootSetDigest: bootSetDigest,
          bootConfigurationDigest: configurationDigest,
          expectDeveloperMode: developerMode, livePCRs: live)
        {
          result.handoffVerified = handoff.developerModeMeasured == developerMode
        }
        checks.expect(
          result.handoffVerified,
          "the complete log replays to the live hosted TPM registers exactly")

        var wrongBootDigest = bootSetDigest
        wrongBootDigest[0] ^= 1
        result.wrongBootDigestRefused = measuredFirmwareRejected(
          verifyMeasuredFirmwareHandoff(
            usedLogBytes, bootSetDigest: wrongBootDigest,
            bootConfigurationDigest: configurationDigest,
            expectDeveloperMode: developerMode),
          .invalidBootSetEvent)
        checks.expect(
          result.wrongBootDigestRefused,
          "a boot-set digest the measurements do not carry is refused")

        var wrongConfigurationDigest = configurationDigest
        wrongConfigurationDigest[0] ^= 1
        result.wrongConfigurationDigestRefused = measuredFirmwareRejected(
          verifyMeasuredFirmwareHandoff(
            usedLogBytes, bootSetDigest: bootSetDigest,
            bootConfigurationDigest: wrongConfigurationDigest,
            expectDeveloperMode: developerMode),
          .invalidBootConfigurationEvent)
        checks.expect(
          result.wrongConfigurationDigestRefused,
          "a configuration digest the measurements do not carry is refused")

        var digestMutated = usedLogBytes
        digestMutated[bootEvent.sha256] ^= 1
        result.mutatedBootDigestRefused = measuredFirmwareRejected(
          verifyMeasuredFirmwareHandoff(
            digestMutated, bootSetDigest: bootSetDigest,
            bootConfigurationDigest: configurationDigest,
            expectDeveloperMode: developerMode),
          .invalidBootSetEvent)
        checks.expect(
          result.mutatedBootDigestRefused,
          "a substituted boot-set measurement digest is refused")

        var payloadMutated = usedLogBytes
        payloadMutated[bootEvent.payload.lowerBound] ^= 1
        result.mutatedPayloadRefused = measuredFirmwareFails(
          verifyMeasuredFirmwareHandoff(
            payloadMutated, bootSetDigest: bootSetDigest,
            bootConfigurationDigest: configurationDigest,
            expectDeveloperMode: developerMode))
        checks.expect(
          result.mutatedPayloadRefused,
          "a substituted measurement-event payload is refused")

        let truncated = Array(usedLogBytes.dropLast(1))
        result.truncatedLogRefused = measuredFirmwareFails(
          verifyMeasuredFirmwareHandoff(
            truncated, bootSetDigest: bootSetDigest,
            bootConfigurationDigest: configurationDigest,
            expectDeveloperMode: developerMode))
        checks.expect(result.truncatedLogRefused, "a truncated measurement log is refused")

        result.liveMismatchRefused = measuredFirmwareRejected(
          verifyMeasuredFirmwareHandoff(
            usedLogBytes, bootSetDigest: bootSetDigest,
            bootConfigurationDigest: configurationDigest,
            expectDeveloperMode: developerMode,
            livePCRs: AttestationPCRState()),
          .livePCRMismatch)
        checks.expect(
          result.liveMismatchRefused,
          "live registers that do not match the independent replay are refused")

        let wrongExpectation = verifyMeasuredFirmwareHandoff(
          usedLogBytes, bootSetDigest: bootSetDigest,
          bootConfigurationDigest: configurationDigest,
          expectDeveloperMode: !developerMode)
        result.wrongDeveloperExpectationRefused = developerMode
          ? measuredFirmwareRejected(wrongExpectation, .invalidDeveloperModeEvent)
          : measuredFirmwareRejected(wrongExpectation, .incompleteBootChain)
        checks.expect(
          result.wrongDeveloperExpectationRefused,
          "the developer-mode measurement is required exactly when the boot mode carries it")
      }
    }
    return result
  }
}

/// `security.measured-firmware`: two independent boots on one platform,
/// release mode and developer mode, prove the exact firmware measurement
/// chain. The warm reset between them makes the second boot's zero PCR state
/// platform behavior rather than a fresh-model assumption.
private func runMeasuredFirmwareConformance(context: HostedCaseContext) -> HostedCaseOutcome {
  var checks = HostedSecurityChecks()
  guard let first = runMeasuredFirmwareBoot(
    context.machine, developerMode: false, resetAtEnd: true, checks: &checks)
  else {
    return .notVerified("the hosted machine refused the measured-firmware CPU")
  }
  checks.expect(first.complete, "the release-mode firmware measurement sequence completes exactly")
  checks.expect(first.reset, "the first measured boot resets through firmware")
  guard context.machine.isReset, context.machine.powerOff() else {
    checks.expect(false, "the reset measured-firmware machine tears down for the next boot")
    let rows = ["security-behavior\tmeasured-firmware\tfailed-incomplete"]
      + checks.failures.map { "security-observation\t" + $0 }
    return .failed("the measured-firmware machine did not reset exactly", rows: rows)
  }
  guard let secondMachine = HostedMachine(
    cpuCount: 1, counter: .manual(start: 2_000), resetDomain: context.machine.resetDomain)
  else {
    return .notVerified("the platform refused the developer-mode measured-firmware boot")
  }
  guard let second = runMeasuredFirmwareBoot(
    secondMachine, developerMode: true, resetAtEnd: false, checks: &checks)
  else {
    return .notVerified("the second hosted machine refused the measured-firmware CPU")
  }
  checks.expect(
    second.complete, "the developer-mode firmware measurement sequence completes exactly")

  let passed = first.complete && first.reset && second.complete && checks.failureCount == 0
  let row = "security-behavior\tmeasured-firmware\t"
    + (passed ? "completed-passed" : "completed-failed")
  let rows = [row] + checks.failures.map { "security-observation\t" + $0 }
  return passed
    ? .passed(
      "release and developer-mode firmware measurements replayed to the live TPM exactly",
      rows: rows)
    : .failed("the production measured-firmware chain did not hold", rows: rows)
}

func makeMeasuredFirmwareCase() -> HostedCase {
  HostedCase(
    key: "security.measured-firmware", suite: HostedSuiteName.security,
    title: "release and developer-mode firmware measurement against live PCRs",
    body: runMeasuredFirmwareConformance)
}

/// The complete finite sequence of challenge observations, in measurement
/// order. False only when the hosted machine itself refused to run the
/// composition; individual production-behavior observations are checks.
@Sendable private func attestationChallenge(
  _ machine: HostedMachine, _ checks: inout HostedSecurityChecks
) -> Bool {
  let window = HostedTPMWindow(machine.resetDomain.rootOfTrust)
  var scratchBytes = [UInt8](repeating: 0, count: 4096)
  var logBytes = [UInt8](repeating: 0, count: 4096)

  let bootSetContent = [UInt8](0..<64).map { UInt8(3 &+ $0) }
  let configurationContent = [UInt8](0..<48).map { UInt8(90 &+ $0) }
  var bootSetDigest = InlineArray<32, UInt8>(repeating: 0)
  var configurationDigest = InlineArray<32, UInt8>(repeating: 0)
  let digestsComputed = bootSetContent.withUnsafeBytes { bootSet in
    configurationContent.withUnsafeBytes { configuration in
      withUnsafeMutableBytes(of: &bootSetDigest) { bootSetOut in
        withUnsafeMutableBytes(of: &configurationDigest) { configurationOut in
          guard let first = bootMeasurementSHA256(bootSet),
            let second = bootMeasurementSHA256(configuration)
          else { return false }
          for index in 0..<32 {
            bootSetOut[index] = first[index]
            configurationOut[index] = second[index]
          }
          return true
        }
      }
    }
  }
  checks.expect(digestsComputed, "the production measurement digest of the boot content computes")

  return scratchBytes.withUnsafeMutableBytes { scratch in
    logBytes.withUnsafeMutableBytes { logStorage in
      guard var port = TPMFIFO(registers: window, scratch: scratch, pollLimit: 4096) else {
        checks.expect(false, "the production FIFO transport binds the hosted TPM window")
        return true
      }
      checks.expect(
        startSoCTPM(&port),
        "the hosted TPM starts for tarboot's production startup sequence")
      guard var logState = beginSoCEventLog(logStorage) else {
        checks.expect(false, "the production event log header publishes in the log storage")
        return true
      }

      // tarboot's half: PCRs 8 and 9 measured by the production SoC sequence
      // through the hosted TPM, the events appended first-to-last.
      let bootMeasured = bootSetContent.withUnsafeBytes { bootSet in
        configurationContent.withUnsafeBytes { configuration in
          measureSoCBootSet(
            &port, state: &logState, log: logStorage,
            bootSet: bootSet, configuration: configuration)
        }
      }
      checks.expect(
        bootMeasured,
        "tarboot's production measurement sequence extends the hosted TPM's PCRs 8 and 9")

      // The handoff proof is complete only against the exact log and the
      // live registers of the same boot; every deviation is a rejection.
      let usedLog = UnsafeRawBufferPointer(
        start: logStorage.baseAddress, count: Int(logState.used))
      let liveAfterBoot = readLiveAttestationPCRs(&port)
      let handoffResult = verifyTarbootMeasurementHandoff(
        usedLog, bootSetDigest: bootSetDigest, bootConfigurationDigest: configurationDigest,
        expectDeveloperMode: false, livePCRs: liveAfterBoot)
      guard case .success(let handoff) = handoffResult else {
        checks.expect(
          false, "the exact log and the hosted TPM's live registers verify as the tarboot handoff")
        return true
      }
      checks.expect(
        liveAfterBoot != nil,
        "the production PCR read encoding and validation answer on the hosted TPM")

      var wrongDigest = bootSetDigest
      wrongDigest[0] ^= 1
      if case .failure = verifyTarbootMeasurementHandoff(
        usedLog, bootSetDigest: wrongDigest, bootConfigurationDigest: configurationDigest,
        expectDeveloperMode: false, livePCRs: liveAfterBoot)
      {} else {
        checks.expect(false, "a boot-set digest the measurements do not carry is refused")
      }
      if case .failure = verifyTarbootMeasurementHandoff(
        usedLog, bootSetDigest: bootSetDigest, bootConfigurationDigest: configurationDigest,
        expectDeveloperMode: false, livePCRs: AttestationPCRState())
      {} else {
        checks.expect(false, "live registers that do not match the replay are refused")
      }
      let truncatedLog = UnsafeRawBufferPointer(start: logStorage.baseAddress, count: 80)
      if case .failure = verifyTarbootMeasurementHandoff(
        truncatedLog, bootSetDigest: bootSetDigest, bootConfigurationDigest: configurationDigest,
        expectDeveloperMode: false)
      {} else {
        checks.expect(false, "a truncated measurement log is refused")
      }
      if case .failure = verifyTarbootMeasurementHandoff(
        usedLog, bootSetDigest: bootSetDigest, bootConfigurationDigest: configurationDigest,
        expectDeveloperMode: true)
      {} else {
        checks.expect(false, "a boot without the developer-mode measurement is not developer mode")
      }

      // The kernel half: the attestation state machine admits software
      // transitions only in order, and each admitted transition commits
      // through the production TPM backend against the live registers.
      guard
        var state = TarwinAttestationState(
          handoff: handoff,
          bootSecurity: BootSecurityState(
            secureBoot: true, debugImage: false, developerMode: false,
            installationKind: .standard, softReboot: false),
          earlyProcessCount: 1)
      else {
        checks.expect(false, "a verified handoff and matching boot security state initialize")
        return true
      }
      checks.expect(
        state.attestationMeasurements == nil && state.readiness == .booting,
        "no measurements are quotable while the boot chain is incomplete")

      var prematureBackendCalls = 0
      var transcriptScratch = [UInt8](repeating: 0, count: 512)
      var quoteScratch = [UInt8](repeating: 0, count: 512)
      let prematureStatement = transcriptScratch.withUnsafeMutableBytes { transcript in
        quoteScratch.withUnsafeMutableBytes { quote in
          issueMeasuredAttestationStatement(
            state: state, challengerNonce: [UInt8](repeating: 5, count: 16),
            deviceIdentityCertificate: [1], transcriptStorage: transcript,
            quoteStorage: quote) { _, _ in
              prematureBackendCalls += 1
              return 3
            }
        }
      }
      checks.expect(
        prematureStatement == nil && prematureBackendCalls == 0,
        "a statement requested before readiness never reaches the quote backend")

      var eventWindow = RawByteWindow(logStorage)
      let processDigest = InlineArray<32, UInt8>(repeating: 17)
      let snapshotRefusedBeforeProcesses = !state.measureSystemSnapshot(
        rootDigest: InlineArray<32, UInt8>(repeating: 31)
      ) { transition in
        commitSystemSnapshotTransitionToTPM(
          transition, port: &port, measurementLog: &logState, eventLog: &eventWindow)
      }
      checks.expect(
        snapshotRefusedBeforeProcesses && state.readiness == .booting,
        "a system snapshot measured before the early processes are complete is refused")

      checks.expect(
        state.measureEarlyProcess(imageDigest: processDigest) { transition in
          commitEarlyProcessTransitionToTPM(
            transition, processEvent: "Tarwin early process", port: &port,
            measurementLog: &logState, eventLog: &eventWindow)
        },
        "the early-process transition commits through the hosted TPM with exact before/after proofs")
      let snapshotDigest = InlineArray<32, UInt8>(repeating: 31)
      checks.expect(
        state.measureSystemSnapshot(rootDigest: snapshotDigest) { transition in
          commitSystemSnapshotTransitionToTPM(
            transition, port: &port, measurementLog: &logState, eventLog: &eventWindow)
        } && state.readiness == .ready,
        "the first system snapshot completes the measured boot chain")

      // The complete log the production sequence wrote replays exactly, and
      // the replay is the live register state of the hosted TPM.
      let completeLog = UnsafeRawBufferPointer(
        start: logStorage.baseAddress, count: Int(logState.used))
      let verification = verifyMeasuredBootLog(
        completeLog, bootSetDigest: bootSetDigest,
        bootConfigurationDigest: configurationDigest, expectDeveloperMode: false,
        earlyProcessCount: { _ in 1 },
        earlyProcessDigest: { _, _ in processDigest },
        systemSnapshotDigest: { _ in snapshotDigest },
        softRebootBootSetDigest: { _ in nil })
      guard case .success(let verifiedBoot) = verification else {
        checks.expect(false, "the complete production log verifies end to end")
        return true
      }
      let liveFinal = readLiveAttestationPCRs(&port)
      var liveMatch = false
      if let liveFinal, case .success = verifyMeasuredBootTPMPCRs(verifiedBoot, live: liveFinal) {
        liveMatch = true
      }
      checks.expect(
        liveMatch,
        "the hosted TPM's live registers are exactly the independently replayed measurements")
      checks.expect(
        state.attestationMeasurements == verifiedBoot.measurements,
        "the quotable measurements are the verified chain's and no others")

      // The challenge: a verifier nonce enters the canonical transcript, the
      // production DICE evidence signs it, and the production verifier binds
      // nonce, measurements, installation facts and identity chain.
      guard let measurements = state.attestationMeasurements else {
        checks.expect(false, "a ready state publishes its measurements")
        return true
      }
      let cdis = [attestationCDI(1), attestationCDI(60), attestationCDI(120)]
      guard let rootKey = attestationLayerKey(cdis[0]),
        let certificates = attestationCertificates(cdis: cdis, measurements: measurements)
      else {
        checks.expect(false, "the production layer certificates issue for the measured chain")
        return true
      }
      let certificate = [0xC0, 0xDE] + rootKey
      let nonce = [UInt8](0..<16).map { UInt8(3 &+ $0) }
      var backendTranscripts = 0
      let statement = transcriptScratch.withUnsafeMutableBytes { transcript in
        quoteScratch.withUnsafeMutableBytes { quote in
          issueMeasuredAttestationStatement(
            state: state, challengerNonce: nonce,
            deviceIdentityCertificate: certificate,
            transcriptStorage: transcript, quoteStorage: quote) { input, output in
              backendTranscripts += 1
              var evidenceCount: Int?
              certificates.withUnsafeBytes { chain in
                evidenceCount = cdis[cdis.count - 1].withUnsafeBytes { leaf in
                  writeDiceEvidence(
                    cdi: leaf, certificates: chain, transcript: input, into: output)
                }
              }
              return evidenceCount
            }
        }
      }
      guard let statement, backendTranscripts == 1 else {
        checks.expect(false, "a ready state issues exactly one quoted statement per challenge")
        return true
      }
      checks.expect(
        statement.nonce == nonce && statement.bootMeasurements == measurements
          && statement.mode == InstallationMode(
            kind: .standard, developerMode: false, debugImage: false),
        "the statement carries the verifier's nonce, the verified measurements and measured facts")

      guard let catalog = attestationMeasurementCatalog(verifiedBoots: [verifiedBoot])
      else {
        checks.expect(false, "the verifier's measurement catalog builds from verified boots")
        return true
      }
      func verify(
        _ candidate: AttestationStatement, nonce expected: [UInt8],
        catalog trusted: AttestationMeasurementCatalog,
        enrolledUserRoot: Bool = true, measuredDeveloperMode: Bool = false,
        measuredDebugImage: Bool = false
      ) -> Bool {
        transcriptScratch.withUnsafeMutableBytes { transcript in
          validDiceBoundAttestation(
            candidate, expectedNonce: expected, trustedMeasurements: trusted,
            certifiedReleaseRoot: false, enrolledUserRoot: enrolledUserRoot,
            measuredDeveloperMode: measuredDeveloperMode,
            measuredDebugImage: measuredDebugImage,
            transcriptStorage: transcript,
            identityPublicKey: { identity, output in
              guard identity.count == 34, identity[0] == 0xC0, identity[1] == 0xDE,
                output.count >= 32
              else { return false }
              for index in 0..<32 { output[index] = identity[2 + index] }
              return true
            },
            identityChainValid: { identity in
              identity.count == 34 && identity[0] == 0xC0 && identity[1] == 0xDE
            })
        }
      }
      checks.expect(
        verify(statement, nonce: nonce, catalog: catalog),
        "the exact challenge verifies through the production DICE chain and policy")
      checks.expect(
        !verify(statement, nonce: [UInt8](repeating: 5, count: 16), catalog: catalog),
        "a statement answering another challenge's nonce is refused")
      checks.expect(
        !verify(statement, nonce: nonce, catalog: catalog, enrolledUserRoot: false),
        "a standard installation without its enrolled user root is refused")
      checks.expect(
        !verify(statement, nonce: nonce, catalog: catalog, measuredDeveloperMode: true),
        "a developer-mode expectation the measurements do not carry is refused")
      checks.expect(
        !verify(statement, nonce: nonce, catalog: catalog, measuredDebugImage: true),
        "a debug-image expectation the measurements do not carry is refused")

      if let emptyCatalog = AttestationMeasurementCatalog([]) {
        checks.expect(
          !verify(statement, nonce: nonce, catalog: emptyCatalog),
          "measurements outside the verifier's trusted catalog are refused")
      } else {
        checks.expect(false, "an empty trusted-measurement catalog builds")
      }
      let tampered = AttestationStatement(
        bootMeasurements: statement.bootMeasurements, nonce: statement.nonce,
        identityCertificate: statement.identityCertificate,
        quote: [UInt8](repeating: 0, count: statement.quote.count), mode: statement.mode)
      checks.expect(
        !verify(tampered, nonce: nonce, catalog: catalog),
        "a zeroed quote fails the chain verification regardless of policy")

      // A failed backend transition ends attestation for the boot: the
      // registers may now describe software that never ran.
      guard
        var failedState = TarwinAttestationState(
          handoff: handoff,
          bootSecurity: BootSecurityState(
            secureBoot: true, debugImage: false, developerMode: false,
            installationKind: .standard, softReboot: false),
          earlyProcessCount: 1)
      else {
        checks.expect(false, "a second state over the same verified handoff initializes")
        return true
      }
      checks.expect(
        !failedState.measureEarlyProcess(imageDigest: processDigest) { _ in false }
          && failedState.readiness == .measurementFailed,
        "a backend failure after a possible extension is terminal for attestation")
      let failedStatement = transcriptScratch.withUnsafeMutableBytes { transcript in
        quoteScratch.withUnsafeMutableBytes { quote in
          issueMeasuredAttestationStatement(
            state: failedState, challengerNonce: nonce,
            deviceIdentityCertificate: certificate,
            transcriptStorage: transcript, quoteStorage: quote) { _, _ in 3 }
        }
      }
      checks.expect(
        failedStatement == nil,
        "a measurement-failed boot never issues another statement")

      // Measuring the next boot set ends this kernel's readiness through the
      // same production backend on the hosted TPM's PCR 12.
      checks.expect(
        state.measureSoftRebootBootSet(
          bootSetDigest: InlineArray<32, UInt8>(repeating: 55)
        ) { transition in
          commitSoftRebootTransitionToTPM(
            transition, port: &port, measurementLog: &logState, eventLog: &eventWindow)
        } && state.readiness == .handingOff,
        "the soft-reboot boot set measurement commits on the hosted TPM and ends readiness")
      var handoffBackendCalls = 0
      let handingOffStatement = transcriptScratch.withUnsafeMutableBytes { transcript in
        quoteScratch.withUnsafeMutableBytes { quote in
          issueMeasuredAttestationStatement(
            state: state, challengerNonce: nonce,
            deviceIdentityCertificate: certificate,
            transcriptStorage: transcript, quoteStorage: quote) { _, _ in
              handoffBackendCalls += 1
              return 3
            }
        }
      }
      checks.expect(
        handingOffStatement == nil && handoffBackendCalls == 0,
        "once PCR 12 names a not-yet-running kernel no statement is issued")
      return true
    }
  }
}

/// The implemented attestation acceptance case, in catalog order.
func attestationAcceptanceCases() -> [HostedCase] {
  [
    hostedAcceptanceSecurityMachineCase(
      key: "security.attestation-challenge", behavior: "attestation-challenge",
      title: "measured-boot attestation challenge over the hosted TPM",
      body: attestationChallenge),
  ]
}
