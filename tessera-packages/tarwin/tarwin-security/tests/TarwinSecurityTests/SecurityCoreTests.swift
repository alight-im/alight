import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private func measurement(_ seed: UInt64) -> Measurement256 {
  Measurement256(w0: seed, w1: seed &+ 0x10, w2: seed &+ 0x20, w3: seed &+ 0x30)
}

private func attestationNonce(_ seed: UInt8 = 1) -> [UInt8] {
  (0..<attestationNonceMinimumBytes).map { seed &+ UInt8($0) }
}

private func bootMeasurements(_ seed: UInt64 = 1) -> BootMeasurements {
  BootMeasurements(
    bootSet: measurement(seed), bootConfiguration: measurement(seed &+ 1), earlyProcesses: measurement(seed &+ 2),
    systemSnapshot: measurement(seed &+ 3), softRebootBootSet: measurement(seed &+ 4))
}

final class SecurityCoreTests: XCTestCase {
  func testMandatoryCpuFeaturesAndMitigations() {
    let arm: CpuFeatures = [
      .aarch64Base, .aarch64VHE, .aarch64PAN, .aarch64PAN2, .aarch64TGran16,
      .gicv3, .genericTimer, .psci11,
    ]
    XCTAssertTrue(cpuSetSupported(.aarch64, cpus: [arm, arm]))
    XCTAssertFalse(cpuSetSupported(.aarch64, cpus: [arm, arm.subtracting(.aarch64PAN)]))

    let x64Base: CpuFeatures = [
      .x64v3, .cetUser, .cetSupervisor, .smep, .smap, .umip, .x2apic,
      .invariantTsc, .tscDeadline,
    ]
    XCTAssertTrue(cpuSetSupported(.x64, cpus: [x64Base.union(.vmxEptUnrestrictedPosted)]))
    XCTAssertTrue(cpuSetSupported(.x64, cpus: [x64Base.union(.svmNptAvic)]))
    XCTAssertFalse(cpuSetSupported(.x64, cpus: [x64Base]))

    let model = CpuSecurityModel(
      architecture: .x64,
      required: [.branchHistoryClearOnEntry, .processPredictorBarrier, .guestExitFlush],
      vulnerableToSiblingLeak: true)
    XCTAssertTrue(
      mitigationsComplete(
        model,
        active: [
          .branchHistoryClearOnEntry, .processPredictorBarrier, .guestExitFlush,
          .userIndexMasking, .coreScheduling,
        ]))
    XCTAssertFalse(
      mitigationsComplete(
        model,
        active: [.branchHistoryClearOnEntry, .processPredictorBarrier, .guestExitFlush, .coreScheduling]))
    XCTAssertTrue(processSwitchNeedsPredictorBarrier(sameJob: false, model: model))
    XCTAssertFalse(processSwitchNeedsPredictorBarrier(sameJob: true, model: model))
    XCTAssertTrue(siblingPairAllowed(model: model, firstJob: 7, secondJob: 7))
    XCTAssertTrue(siblingPairAllowed(model: model, firstJob: nil, secondJob: 7))
    XCTAssertFalse(siblingPairAllowed(model: model, firstJob: 7, secondJob: 8))
  }

  func testGatedWriterAlwaysClosesAndUnmasks() {
    var writer = GatedWriter()
    var events: [String] = []
    var interruptsMasked = false
    func mask() -> Bool {
      events.append("mask")
      let prior = interruptsMasked
      interruptsMasked = true
      return prior
    }
    func unmask(_ prior: Bool) {
      interruptsMasked = prior
      events.append("unmask")
    }
    let outcome = writer.write(
      validate: {
        events.append("validate")
        return protectedWriteAllowed(
          .pageTableEntry, role: .anonymous,
          mapping: MappingRights(writable: true, executable: false, user: true))
      },
      maskInterrupts: mask,
      openAlias: {
        events.append("open")
        return true
      },
      writeBytes: {
        events.append("write")
        return true
      },
      closeAlias: {
        events.append("close")
        return true
      },
      unmaskInterrupts: unmask)
    XCTAssertEqual(outcome, .written)
    XCTAssertEqual(events, ["mask", "open", "validate", "write", "close", "unmask"])
    XCTAssertFalse(interruptsMasked)

    events = []
    let invalid = writer.write(
      validate: { false }, maskInterrupts: mask,
      openAlias: { true }, writeBytes: {
        XCTFail("invalid write ran")
        return true
      },
      closeAlias: {
        events.append("close")
        return true
      }, unmaskInterrupts: unmask)
    XCTAssertEqual(invalid, .invalid)
    XCTAssertEqual(events, ["mask", "close", "unmask"])
    XCTAssertFalse(interruptsMasked)

    events = []
    let closeFailure = writer.write(
      validate: { true }, maskInterrupts: mask,
      openAlias: { true }, writeBytes: { true },
      closeAlias: {
        events.append("close")
        return false
      }, unmaskInterrupts: unmask)
    XCTAssertEqual(closeFailure, .aliasCloseFailed)
    XCTAssertEqual(events, ["mask", "close"])
    XCTAssertTrue(interruptsMasked, "a close failure must never resume ordinary execution beside the alias")
    XCTAssertEqual(
      writer.write(
        validate: { true }, maskInterrupts: mask,
        openAlias: { true }, writeBytes: { true }, closeAlias: { true },
        unmaskInterrupts: unmask),
      .busy)
    XCTAssertEqual(events, ["mask", "close", "mask", "unmask"])
    XCTAssertTrue(interruptsMasked, "a nested restore must return to the fatal masked state")

    XCTAssertFalse(
      protectedWriteAllowed(
        .pageTableEntry, role: .anonymous,
        mapping: MappingRights(writable: true, executable: true, user: true)))
    XCTAssertTrue(protectedWriteAllowed(.handleRights, role: .protectedRecord, mapping: MappingRights(writable: false, executable: false, user: false), oldRights: 7, newRights: 3))
    XCTAssertFalse(protectedWriteAllowed(.handleRights, role: .protectedRecord, mapping: MappingRights(writable: false, executable: false, user: false), oldRights: 3, newRights: 7))
  }

  func testKeysNeverOperateLockedSealedOrRetired() {
    let measurements = bootMeasurements()
    let different = BootMeasurements(
      bootSet: measurements.bootSet, bootConfiguration: measurements.bootConfiguration,
      earlyProcesses: measurement(99), systemSnapshot: measurements.systemSnapshot,
      softRebootBootSet: measurements.softRebootBootSet)
    var sealed = KernelKey(id: 9, kind: .sealedBoot, reference: 44, sealedTo: measurements)!
    XCTAssertNil(sealed.operate { ref in ref })
    var unsealCalls = 0
    XCTAssertFalse(sealed.unseal(boot: different) { _, _ in
      unsealCalls += 1
      return true
    })
    XCTAssertEqual(unsealCalls, 0, "mismatched measurements never reach the backend")
    XCTAssertFalse(sealed.unseal(boot: measurements) { reference, actual in
      unsealCalls += 1
      return reference == 44 && actual == measurements && false
    })
    XCTAssertEqual(unsealCalls, 1)
    XCTAssertNil(sealed.operate { ref in ref }, "backend refusal leaves the key sealed")
    XCTAssertTrue(sealed.unseal(boot: measurements) { reference, actual in
      unsealCalls += 1
      return reference == 44 && actual == measurements
    })
    XCTAssertEqual(unsealCalls, 2)
    XCTAssertEqual(sealed.operate { ref in ref + 1 }, 45)

    var user = KernelKey(id: 10, kind: .user, reference: 50)!
    XCTAssertNil(user.operate { ref in ref })
    XCTAssertFalse(user.unlockUser { $0 == 49 })
    XCTAssertTrue(user.unlockUser { $0 == 50 })
    XCTAssertEqual(user.operate { ref in ref }, 50)
    XCTAssertTrue(user.lockUser())
    XCTAssertTrue(user.unlockUser { $0 == 50 })
    XCTAssertTrue(user.retire(zeroizeReference: { $0 == 50 }))
    XCTAssertNil(user.operate { ref in ref })

    var uncertain = KernelKey(id: 11, kind: .user, reference: 60)!
    XCTAssertTrue(uncertain.unlockUser { $0 == 60 })
    XCTAssertFalse(uncertain.retire(zeroizeReference: { _ in false }))
    XCTAssertEqual(uncertain.state, .retired)
    XCTAssertNil(uncertain.operate { ref in ref })
    XCTAssertFalse(uncertain.retire(zeroizeReference: { _ in true }))
  }

  func testAttestationBindsNonceMeasurementKindAndModes() {
    let measurements = bootMeasurements()
    let mode = InstallationMode(kind: .standard, developerMode: true, debugImage: false)
    let statement = AttestationStatement(
      bootMeasurements: measurements, nonce: attestationNonce(1), identityCertificate: [4], quote: [5],
      mode: mode)
    guard let catalog = AttestationMeasurementCatalog([measurements]) else {
      XCTFail("one measurement set must form a valid catalog")
      return
    }
    XCTAssertTrue(
      validAttestation(
        statement, expectedNonce: attestationNonce(1), trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: true, measuredDebugImage: false,
        quoteValid: { $0.quote == [5] }, identityChainValid: { $0 == [4] }))
    XCTAssertFalse(
      validAttestation(
        statement, expectedNonce: attestationNonce(2), trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: true, measuredDebugImage: false,
        quoteValid: { _ in true }, identityChainValid: { _ in true }))
    XCTAssertFalse(
      validAttestation(
        statement, expectedNonce: attestationNonce(1), trustedMeasurements: catalog,
        certifiedReleaseRoot: true, enrolledUserRoot: false,
        measuredDeveloperMode: true, measuredDebugImage: false,
        quoteValid: { _ in true }, identityChainValid: { _ in true }))
    XCTAssertFalse(
      validAttestation(
        statement, expectedNonce: attestationNonce(1), trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: false, measuredDebugImage: false,
        quoteValid: { _ in true }, identityChainValid: { _ in true }))

    // Every independent §6.4 measurement participates in identity. Replacing
    // any one PCR-level value must make the statement unknown even when all
    // other measurements, the nonce, the root and the modes still match.
    let changed = measurement(99)
    let wrongSets = [
      BootMeasurements(
        bootSet: changed, bootConfiguration: measurements.bootConfiguration, earlyProcesses: measurements.earlyProcesses,
        systemSnapshot: measurements.systemSnapshot, softRebootBootSet: measurements.softRebootBootSet),
      BootMeasurements(
        bootSet: measurements.bootSet, bootConfiguration: changed, earlyProcesses: measurements.earlyProcesses,
        systemSnapshot: measurements.systemSnapshot, softRebootBootSet: measurements.softRebootBootSet),
      BootMeasurements(
        bootSet: measurements.bootSet, bootConfiguration: measurements.bootConfiguration, earlyProcesses: changed,
        systemSnapshot: measurements.systemSnapshot, softRebootBootSet: measurements.softRebootBootSet),
      BootMeasurements(
        bootSet: measurements.bootSet, bootConfiguration: measurements.bootConfiguration, earlyProcesses: measurements.earlyProcesses,
        systemSnapshot: changed, softRebootBootSet: measurements.softRebootBootSet),
      BootMeasurements(
        bootSet: measurements.bootSet, bootConfiguration: measurements.bootConfiguration, earlyProcesses: measurements.earlyProcesses,
        systemSnapshot: measurements.systemSnapshot, softRebootBootSet: changed),
    ]
    for wrong in wrongSets {
      let wrongStatement = AttestationStatement(
        bootMeasurements: wrong, nonce: statement.nonce,
        identityCertificate: statement.identityCertificate, quote: statement.quote,
        mode: statement.mode)
      XCTAssertFalse(
        validAttestation(
          wrongStatement, expectedNonce: attestationNonce(1), trustedMeasurements: catalog,
          certifiedReleaseRoot: false, enrolledUserRoot: true,
          measuredDeveloperMode: true, measuredDebugImage: false,
          quoteValid: { _ in true }, identityChainValid: { _ in true }))
    }
  }

  func testAttestationMeasurementCatalogIndexesUnsortedInputAndRejectsDuplicates() {
    let low = bootMeasurements(1)
    let middle = bootMeasurements(2)
    let high = bootMeasurements(3)
    let catalog = AttestationMeasurementCatalog([high, low, middle])
    XCTAssertNotNil(catalog)
    XCTAssertTrue(catalog!.contains(low))
    XCTAssertTrue(catalog!.contains(middle))
    XCTAssertTrue(catalog!.contains(high))
    XCTAssertFalse(catalog!.contains(bootMeasurements(4)))
    XCTAssertNil(AttestationMeasurementCatalog([middle, middle]))
    XCTAssertNotNil(AttestationMeasurementCatalog([]))
    XCTAssertFalse(AttestationMeasurementCatalog([])!.contains(low))
  }

  func testEveryPageInIsVerifiedAndMismatchReportsTerminationCauseOnce() {
    var pager = CodeImagePager(pageCount: 2, loaderAuthenticationValid: true, signerPolicyValid: true)
    XCTAssertNotNil(pager)
    XCTAssertNil(pager!.pageIn(0, verifyPage: { _ in true }))
    XCTAssertTrue(pager!.sealExecutable())
    var verified: [UInt64] = []
    XCTAssertEqual(
      pager!.pageIn(0, verifyPage: {
        verified.append($0)
        return true
      }), .prepared)
    XCTAssertEqual(
      pager!.pageIn(0, verifyPage: {
        verified.append($0)
        return true
      }), .prepared)
    XCTAssertEqual(verified, [0, 0])
    XCTAssertEqual(
      pager!.pageIn(1, verifyPage: { _ in false }), .invalidated(.codeSignatureInvalid))
    XCTAssertEqual(
      pager!.pageIn(1, verifyPage: { _ in true }), .alreadyInvalid)
    XCTAssertNil(pager!.pageIn(2, verifyPage: { _ in true }))

    XCTAssertTrue(entitlementGranted(.hypervisor, signedMask: 0b100000, jobCeiling: 0b111111))
    XCTAssertFalse(entitlementGranted(.hypervisor, signedMask: 0b100000, jobCeiling: 0b011111))
    XCTAssertFalse(entitlementGranted(.networkServer, signedMask: 0b100000, jobCeiling: 0b111111))
  }

  func testBoundAttestationQuotesTheExactCanonicalTranscript() throws {
    let measurements = bootMeasurements()
    let mode = InstallationMode(kind: .standard, developerMode: true, debugImage: true)
    let statement = AttestationStatement(
      bootMeasurements: measurements, nonce: attestationNonce(9), identityCertificate: [1, 2, 3, 4],
      quote: [5, 6], mode: mode)
    let catalog = AttestationMeasurementCatalog([measurements])!
    let transcriptBytes = try! XCTUnwrap(attestationTranscriptByteCount(nonceBytes: statement.nonce.count, identityCertificateBytes: 4))
    XCTAssertEqual(transcriptBytes, 212)
    var transcriptStorage = [UInt8](repeating: 0, count: transcriptBytes)
    var quotedTranscript: [UInt8] = []
    var quotedQuote: [UInt8] = []
    let accepted = transcriptStorage.withUnsafeMutableBytes { storage in
      validBoundAttestation(
        statement, expectedNonce: attestationNonce(9), trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: true, measuredDebugImage: true,
        transcriptStorage: storage,
        quoteValid: { transcript, quote in
          quotedTranscript = Array(transcript)
          quotedQuote = Array(quote)
          return true
        },
        identityChainValid: { $0 == [1, 2, 3, 4] })
    }
    XCTAssertTrue(accepted)
    XCTAssertEqual(quotedQuote, [5, 6])
    XCTAssertEqual(quotedTranscript.count, transcriptBytes)
    XCTAssertEqual(Array(quotedTranscript[0..<21]), Array("Tarwin attestation v1".utf8))
    XCTAssertEqual(quotedTranscript[21], 0)
    XCTAssertEqual(quotedTranscript[182], 1)
    XCTAssertEqual(quotedTranscript[183], 3)
    XCTAssertEqual(Array(quotedTranscript[184..<188]), [UInt8(attestationNonceMinimumBytes), 0, 0, 0])
    XCTAssertEqual(Array(quotedTranscript[188..<204]), attestationNonce(9))
    XCTAssertEqual(Array(quotedTranscript[204..<208]), [4, 0, 0, 0])
    XCTAssertEqual(Array(quotedTranscript[208..<212]), [1, 2, 3, 4])

    var quoteCalled = false
    let rejected = transcriptStorage.withUnsafeMutableBytes { storage in
      validBoundAttestation(
        statement, expectedNonce: attestationNonce(10), trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: true, measuredDebugImage: true,
        transcriptStorage: storage,
        quoteValid: { _, _ in
          quoteCalled = true
          return true
        },
        identityChainValid: { _ in true })
    }
    XCTAssertFalse(rejected)
    XCTAssertFalse(quoteCalled)
  }

  func testBootSecurityStateFormsTheAttestationModeInTheTranscript() throws {
    let state = try XCTUnwrap(BootSecurityState(byte: 8 | 4 | 2))
    let bootMode = InstallationMode(bootSecurity: state)
    let explicit = InstallationMode(kind: .standard, developerMode: true, debugImage: true)
    let unlike = InstallationMode(kind: .standard, developerMode: true, debugImage: false)
    let measurements = bootMeasurements()
    let nonce = attestationNonce(5)
    let certificate: [UInt8] = [1, 2, 3, 4]
    let transcriptBytes = try XCTUnwrap(
      attestationTranscriptByteCount(nonceBytes: nonce.count, identityCertificateBytes: certificate.count))

    func transcript(_ mode: InstallationMode) -> [UInt8] {
      var storage = [UInt8](repeating: 0, count: transcriptBytes)
      let written = storage.withUnsafeMutableBytes { output in
        nonce.withUnsafeBytes { nonceBytes in
          certificate.withUnsafeBytes { certificateBytes in
            writeAttestationTranscript(
              measurements: measurements, nonce: nonceBytes,
              identityCertificate: certificateBytes, mode: mode, into: output)
          }
        }
      }
      return Array(storage[0..<(written ?? 0)])
    }

    XCTAssertEqual(transcript(bootMode), transcript(explicit))
    XCTAssertNotEqual(transcript(bootMode), transcript(unlike))
  }

  func testAttestationNoncePolicyBoundsChallengerControlledTranscripts() {
    let certificate: [UInt8] = [1]
    XCTAssertNil(
      attestationTranscriptByteCount(
        nonceBytes: attestationNonceMinimumBytes - 1, identityCertificateBytes: certificate.count))
    XCTAssertNotNil(
      attestationTranscriptByteCount(
        nonceBytes: attestationNonceMinimumBytes, identityCertificateBytes: certificate.count))
    XCTAssertNotNil(
      attestationTranscriptByteCount(
        nonceBytes: attestationNonceMaximumBytes, identityCertificateBytes: certificate.count))
    XCTAssertNil(
      attestationTranscriptByteCount(
        nonceBytes: attestationNonceMaximumBytes + 1, identityCertificateBytes: certificate.count))

    let measurements = bootMeasurements()
    let shortNonce = [UInt8](repeating: 7, count: attestationNonceMinimumBytes - 1)
    let statement = AttestationStatement(
      bootMeasurements: measurements, nonce: shortNonce, identityCertificate: certificate,
      quote: [1], mode: InstallationMode(kind: .certified, developerMode: false, debugImage: false))
    let catalog = AttestationMeasurementCatalog([measurements])!
    var quoteCalled = false
    XCTAssertFalse(
      validAttestation(
        statement, expectedNonce: shortNonce, trustedMeasurements: catalog,
        certifiedReleaseRoot: true, enrolledUserRoot: false,
        measuredDeveloperMode: false, measuredDebugImage: false,
        quoteValid: { _ in
          quoteCalled = true
          return true
        }, identityChainValid: { _ in true }))
    XCTAssertFalse(quoteCalled)

    var transcriptStorage = [UInt8](repeating: 0, count: 512)
    var quoteStorage = [UInt8](repeating: 0, count: 8)
    var backendCalls = 0
    let longNonce = [UInt8](repeating: 8, count: attestationNonceMaximumBytes + 1)
    transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        XCTAssertNil(
          issueAttestationStatement(
            currentMeasurements: measurements, challengerNonce: longNonce,
            deviceIdentityCertificate: certificate,
            installation: InstallationMode(kind: .certified, developerMode: false, debugImage: false),
            transcriptStorage: transcript, quoteStorage: quote,
            quoteBackend: { _, _ in
              backendCalls += 1
              return 1
            }))
      }
    }
    XCTAssertEqual(backendCalls, 0)
  }

  func testAttestationTranscriptRejectsOverlappingInputAndOutput() {
    var storage = [UInt8](repeating: 0, count: 220)
    let written = storage.withUnsafeMutableBytes { whole -> Int? in
      let nonce = UnsafeRawBufferPointer(rebasing: whole[0..<16])
      let certificate = UnsafeRawBufferPointer(rebasing: whole[24..<28])
      let overlapping = UnsafeMutableRawBufferPointer(rebasing: whole[2..<220])
      return writeAttestationTranscript(
        measurements: bootMeasurements(), nonce: nonce, identityCertificate: certificate,
        mode: InstallationMode(kind: .certified, developerMode: false, debugImage: false),
        into: overlapping)
    }
    XCTAssertNil(written)
  }

  func testIssueAttestationProducesAStatementOverTheCanonicalTranscript() throws {
    let measurements = bootMeasurements()
    let mode = InstallationMode(kind: .standard, developerMode: true, debugImage: false)
    let nonce = attestationNonce(9)
    let certificate: [UInt8] = [1, 2, 3, 4]
    let transcriptBytes = try XCTUnwrap(
      attestationTranscriptByteCount(nonceBytes: nonce.count, identityCertificateBytes: certificate.count))
    var transcriptStorage = [UInt8](repeating: 0, count: transcriptBytes)
    var quoteStorage = [UInt8](repeating: 0, count: 8)
    var backendInput: [UInt8] = []
    var backendCalls = 0

    let statement = transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        issueAttestationStatement(
          currentMeasurements: measurements, challengerNonce: nonce,
          deviceIdentityCertificate: certificate, installation: mode,
          transcriptStorage: transcript, quoteStorage: quote,
          quoteBackend: { input, output in
            backendCalls += 1
            backendInput = Array(input)
            output[0] = 0xaa
            output[1] = 0xbb
            return 2
          })
      }
    }

    let produced = try XCTUnwrap(statement)
    XCTAssertEqual(backendCalls, 1)
    XCTAssertEqual(backendInput.count, transcriptBytes)
    XCTAssertEqual(Array(backendInput[0..<21]), Array("Tarwin attestation v1".utf8))
    XCTAssertEqual(backendInput[21], 0)
    XCTAssertEqual(backendInput[182], 1)
    XCTAssertEqual(backendInput[183], 1)
    XCTAssertEqual(Array(backendInput[188..<204]), nonce)
    XCTAssertEqual(Array(backendInput[208..<212]), certificate)
    XCTAssertEqual(produced.bootMeasurements, measurements)
    XCTAssertEqual(produced.nonce, nonce)
    XCTAssertEqual(produced.identityCertificate, certificate)
    XCTAssertEqual(produced.quote, [0xaa, 0xbb])
    XCTAssertEqual(produced.mode, mode)

    let catalog = AttestationMeasurementCatalog([measurements])!
    let verified = transcriptStorage.withUnsafeMutableBytes { storage in
      validBoundAttestation(
        produced, expectedNonce: nonce, trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: true, measuredDebugImage: false,
        transcriptStorage: storage,
        quoteValid: { transcript, quote in
          Array(transcript) == backendInput && Array(quote) == produced.quote
        },
        identityChainValid: { $0 == certificate })
    }
    XCTAssertTrue(verified)
  }

  func testIssueAttestationFailsClosedForBadEvidenceQuoteOrStorage() {
    let measurements = bootMeasurements()
    let mode = InstallationMode(kind: .certified, developerMode: false, debugImage: false)
    var transcriptStorage = [UInt8](repeating: 0, count: 220)
    var quoteStorage = [UInt8](repeating: 0, count: 8)

    var backendCalls = 0
    transcriptStorage.withUnsafeMutableBytes { transcript in
      quoteStorage.withUnsafeMutableBytes { quote in
        XCTAssertNil(
          issueAttestationStatement(
            currentMeasurements: measurements, challengerNonce: [],
            deviceIdentityCertificate: [1], installation: mode,
            transcriptStorage: transcript, quoteStorage: quote,
            quoteBackend: { _, _ in
              backendCalls += 1
              return 1
            }))
        XCTAssertEqual(backendCalls, 0)
        XCTAssertNil(
          issueAttestationStatement(
            currentMeasurements: measurements, challengerNonce: attestationNonce(1),
            deviceIdentityCertificate: [1], installation: mode,
            transcriptStorage: transcript, quoteStorage: quote,
            quoteBackend: { _, _ in
              backendCalls += 1
              return 0
            }))
        XCTAssertNil(
          issueAttestationStatement(
            currentMeasurements: measurements, challengerNonce: attestationNonce(1),
            deviceIdentityCertificate: [1], installation: mode,
            transcriptStorage: transcript, quoteStorage: quote,
            quoteBackend: { _, _ in 9 }))
      }
    }

    transcriptStorage.withUnsafeMutableBytes { whole in
      let nonce = attestationNonce(1)
      let transcriptBytes = attestationTranscriptByteCount(
        nonceBytes: nonce.count, identityCertificateBytes: 1)!
      whole.initializeMemory(as: UInt8.self, repeating: 0x5a)
      let transcript = UnsafeMutableRawBufferPointer(rebasing: whole[0..<transcriptBytes])
      let overlappingQuote = UnsafeMutableRawBufferPointer(rebasing: whole[100..<108])
      backendCalls = 0
      XCTAssertNil(
        issueAttestationStatement(
          currentMeasurements: measurements, challengerNonce: nonce,
          deviceIdentityCertificate: [1], installation: mode,
          transcriptStorage: transcript, quoteStorage: overlappingQuote,
          quoteBackend: { _, _ in
            backendCalls += 1
            return 1
          }))
      XCTAssertEqual(backendCalls, 0)
      XCTAssertTrue(whole.allSatisfy { $0 == 0x5a })

      let adjacentQuote = UnsafeMutableRawBufferPointer(
        rebasing: whole[transcriptBytes..<(transcriptBytes + 8)])
      let adjacentStatement = issueAttestationStatement(
        currentMeasurements: measurements, challengerNonce: nonce,
        deviceIdentityCertificate: [1], installation: mode,
        transcriptStorage: transcript, quoteStorage: adjacentQuote,
        quoteBackend: { _, output in
          output[0] = 1
          return 1
        })
      XCTAssertEqual(adjacentStatement?.quote, [1])
    }
  }
}
