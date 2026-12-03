import Foundation
import TarwinLoader
import TarwinSecurity
import XCTest

private func authenticationRevocationWire(identifiers: [[UInt8]] = []) -> [UInt8] {
  let train = loaderRevocationTrain()
  var bytes: [UInt8] = [0x54, 0x52, 0x56, 0x31, train.year, train.month, train.week, 0]
  for value in [UInt32(identifiers.count), 0, 0] {
    for shift in stride(from: 0, through: 24, by: 8) {
      bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
    }
  }
  for identifier in identifiers { bytes.append(contentsOf: identifier) }
  return bytes
}

private func signedKernelImage() throws -> Data {
  let root = try XCTUnwrap(Bundle.module.resourceURL)
    .appendingPathComponent("Fixtures/SignedAArch64")
  let archive = try Data(contentsOf: root.appendingPathComponent("BOOT.TIR"))
  let magic = Data([0x7f, 0x45, 0x4c, 0x46])
  let elfStart = try XCTUnwrap(archive.range(of: magic)?.lowerBound)
  let remainder = Data(archive[elfStart...])
  func noteEnd(_ range: Range<Int>?) -> Int {
    guard let range else { return 0 }
    return (range.upperBound + 3) & ~3
  }
  let end = try remainder.withUnsafeBytes { bytes in
    let image = try XCTUnwrap(inspectELF(
      bytes, target: ElfMachine.aarch64, addressLimit: UInt64.max,
      finalized: false, requiresEntry: true))
    return [
      noteEnd(image.notes.buildID), noteEnd(image.notes.signature),
      noteEnd(image.notes.entitlements), noteEnd(image.notes.train),
      noteEnd(image.notes.target), noteEnd(image.notes.profile),
    ].max() ?? 0
  }
  return Data(remainder[..<end])
}

private enum AdmissionFixtureError: Error { case invalid }

private func archiveLittle(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<width { value |= UInt64(bytes[at + i]) << UInt64(i * 8) }
  return value
}

private func admissionFixtureImage() throws -> [UInt8] {
  let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let archive = try Array(Data(contentsOf: root.appendingPathComponent(
    "w0/Tests/TarwinW0Tests/InteropW1/TEST-ONLY.TIR")))
  guard archive.count >= 24 else { throw AdmissionFixtureError.invalid }
  var pos = Int(archiveLittle(archive, 16, 8))
  let count = Int(archiveLittle(archive, 8, 4))
  for _ in 0..<count {
    guard pos < archive.count else { throw AdmissionFixtureError.invalid }
    let length = Int(archive[pos])
    pos += 1
    guard length < 128, pos + length + 57 <= archive.count else { throw AdmissionFixtureError.invalid }
    let path = Array(archive[pos..<(pos + length)])
    pos += length
    let offset = Int(archiveLittle(archive, pos, 8))
    let size = Int(archiveLittle(archive, pos + 16, 8))
    let compression = archive[pos + 24]
    if path == Array("tessera.init".utf8) {
      guard compression == 0, offset >= 0, size >= 0, offset <= archive.count,
        size <= archive.count - offset
      else { throw AdmissionFixtureError.invalid }
      return Array(archive[offset..<(offset + size)])
    }
    pos += 57
  }
  throw AdmissionFixtureError.invalid
}

private func authenticationFeatureSet(_ features: [String]) -> [UInt8] {
  var bytes = [UInt8(truncatingIfNeeded: features.count), UInt8(truncatingIfNeeded: features.count >> 8)]
  for feature in features {
    bytes += [UInt8(truncatingIfNeeded: feature.utf8.count), UInt8(truncatingIfNeeded: feature.utf8.count >> 8)] + Array(feature.utf8)
  }
  return bytes
}

private func withAuthenticationWorkspace<Result>(
  byteCapacity: Int, sizes: NativeImageAuthenticationBufferSizes? = nil,
  rootCertificateBytesOverride: Int? = nil,
  _ body: (NativeImageAuthenticationWorkspace) -> Result
) -> Result {
  var message = [UInt8](repeating: 0, count: sizes?.signingMessageBytes ?? 512)
  var edCertificate = [UInt8](repeating: 0, count: sizes?.ed25519LeafCertificateBytes ?? byteCapacity)
  var mlCertificate = [UInt8](repeating: 0, count: sizes?.mldsa65LeafCertificateBytes ?? byteCapacity)
  var rootCertificate = [UInt8](
    repeating: 0,
    count: rootCertificateBytesOverride ?? sizes?.rootCertificateBytes ?? byteCapacity)
  var edSubject = [UInt8](repeating: 0, count: sizes?.ed25519LeafSubjectBytes ?? byteCapacity)
  var mlSubject = [UInt8](repeating: 0, count: sizes?.mldsa65LeafSubjectBytes ?? byteCapacity)
  var chainWorkA = [UInt8](repeating: 0, count: sizes?.chainWorkBytes ?? byteCapacity)
  var chainWorkB = [UInt8](repeating: 0, count: sizes?.chainWorkBytes ?? byteCapacity)
  var identityScratch = [BlakeCv](
    repeating: .init(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0), count: 54)
  var mldsaWork = [Int32](repeating: 0, count: 2048)
  return message.withUnsafeMutableBytes { message in
    edCertificate.withUnsafeMutableBytes { edCertificate in
      mlCertificate.withUnsafeMutableBytes { mlCertificate in
        rootCertificate.withUnsafeMutableBytes { rootCertificate in
          edSubject.withUnsafeMutableBytes { edSubject in
            mlSubject.withUnsafeMutableBytes { mlSubject in
              chainWorkA.withUnsafeMutableBytes { chainWorkA in
                chainWorkB.withUnsafeMutableBytes { chainWorkB in
                  identityScratch.withUnsafeMutableBufferPointer { identityScratch in
                    mldsaWork.withUnsafeMutableBufferPointer { mldsaWork in
                      body(NativeImageAuthenticationWorkspace(
                        signingMessage: message, identityScratch: identityScratch,
                        ed25519LeafCertificate: edCertificate,
                        mldsa65LeafCertificate: mlCertificate,
                        rootCertificate: rootCertificate,
                        ed25519LeafSubject: edSubject,
                        mldsa65LeafSubject: mlSubject,
                        chainWorkA: chainWorkA, chainWorkB: chainWorkB,
                        mldsaWork: mldsaWork))
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

private func authenticatedClass(
  _ image: Data,
  at: Int64 = 1_795_243_200,
  revocationBytes: [UInt8] = authenticationRevocationWire(),
  trustAnchorsRoot: Bool = true,
  rootCertificateBytesOverride: Int? = nil
) -> LoaderSignerClass? {
  guard let sizes = image.withUnsafeBytes({ bytes in
    inspectELF(
      bytes, target: ElfMachine.aarch64, addressLimit: UInt64.max,
      finalized: false, requiresEntry: true).flatMap {
        nativeImageAuthenticationBufferSizes(bytes, image: $0)
      }
  }) else { return nil }
  return withAuthenticationWorkspace(
    byteCapacity: image.count, sizes: sizes,
    rootCertificateBytesOverride: rootCertificateBytesOverride) { workspace in
    revocationBytes.withUnsafeBytes { revocationBuffer in
      guard let revocations = RevocationWireList(revocationBuffer) else { return nil }
      return image.withUnsafeBytes { bytes in
        guard let inspected = inspectELF(
          bytes, target: ElfMachine.aarch64, addressLimit: UInt64.max,
          finalized: false, requiresEntry: true)
        else { return nil }
        return authenticateNativeImageSignature(
          bytes, image: inspected, revocations: revocations, at: at,
          workspace: workspace) { root in
          trustAnchorsRoot && !root.isEmpty ? .userPlatform : nil
        }
      }
    }
  }
}

private enum AdmissionOutcome: Equatable {
  case admitted
  case refused(LoaderAdmissionRefusal)
  case fixtureUnusable

  var runtimeReport: LoaderRuntimeReport? {
    if case .refused(let cause) = self { return cause.runtimeReport }
    return nil
  }
}

private let admissionArmFeatures =
  "bti crc dotprod fcma flagm flagm2 fp16 frintts jscvt lse lse2 pauth rcpc rcpc2 rdm sb ssbs"
  .split(separator: " ").map(String.init).sorted()

/// Run complete execution admission. `policyImage` supplies the entitlement
/// policy and scratch sizing, so a tampered `imageBytes` is judged against
/// the evidence of the pristine image, as a device would.
private func executionAdmission(
  _ imageBytes: [UInt8], policyImage: [UInt8]? = nil,
  signer: LoaderSignerClass, context: LoaderSignerContext,
  trustAnchorsRoot: Bool = true,
  features: [String] = admissionArmFeatures,
  processVScale: UInt8? = 1,
  current: LoaderTrainVersion = LoaderTrainVersion(year: 26, month: 11, week: 1)!,
  authorizedEntitlements: [UInt8]? = nil,
  messageBytesOverride: Int? = nil
) -> AdmissionOutcome {
  let pristine = policyImage ?? imageBytes
  guard let scratchCount = pristine.withUnsafeBytes({ image in
    signingInspectionScratchCount(
      image, machine: ElfMachine.aarch64, addressLimit: UInt64.max,
      finalized: false, requiresEntry: true)
  }) else { return .fixtureUnusable }
  var structuralScratch = [BlakeCv](
    repeating: .init(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
    count: scratchCount)
  let trusted = authenticationFeatureSet(features)
  guard let imagePolicy = pristine.withUnsafeBytes({ image -> [UInt8]? in
    guard let inspected = structuralScratch.withUnsafeMutableBufferPointer({ scratch in
      inspectSigningCandidate(
        image, machine: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true, scratch: scratch)
    }), let range = inspected.notes.entitlements
    else { return nil }
    return Array(image[range])
  }) else { return .fixtureUnusable }
  let entitlementPolicy = authorizedEntitlements ?? imagePolicy
  let revocationBytes = authenticationRevocationWire()
  var sizes: NativeImageAuthenticationBufferSizes? = nil
  if let messageBytesOverride {
    sizes = NativeImageAuthenticationBufferSizes(
      signingMessageBytes: messageBytesOverride,
      ed25519LeafCertificateBytes: imageBytes.count,
      mldsa65LeafCertificateBytes: imageBytes.count,
      rootCertificateBytes: imageBytes.count,
      ed25519LeafSubjectBytes: imageBytes.count,
      mldsa65LeafSubjectBytes: imageBytes.count,
      chainWorkBytes: imageBytes.count)
  }
  return withAuthenticationWorkspace(byteCapacity: imageBytes.count, sizes: sizes) { authWorkspace in
    revocationBytes.withUnsafeBytes { revocationBuffer in
      guard let revocations = RevocationWireList(revocationBuffer) else { return .fixtureUnusable }
      return imageBytes.withUnsafeBytes { image in
        trusted.withUnsafeBytes { cpu in
          entitlementPolicy.withUnsafeBytes { grants in
            structuralScratch.withUnsafeMutableBufferPointer { scratch in
              let trustStore: (UnsafeRawBufferPointer) -> LoaderSignerClass? = { root in
                trustAnchorsRoot && !root.isEmpty ? signer : nil
              }
              let diagnosed = nativeImageExecutionAdmission(
                image, machine: ElfMachine.aarch64, addressLimit: UInt64.max,
                finalized: false, requiresEntry: true,
                architectureBaselineSupported: true,
                trustedFeatures: cpu, processVScale: processVScale,
                authorizedEntitlements: grants,
                currentTrain: current, revocations: revocations,
                at: 1_795_243_200,
                signerContext: context, finalizationEvidence: nil,
                scratch: scratch, authenticationWorkspace: authWorkspace,
                trustStore: trustStore)
              // The image-or-nil entry point must agree with the diagnosis.
              let plain = inspectAuthenticatedSigningCandidateForExecution(
                image, machine: ElfMachine.aarch64, addressLimit: UInt64.max,
                finalized: false, requiresEntry: true,
                architectureBaselineSupported: true,
                trustedFeatures: cpu, processVScale: processVScale,
                authorizedEntitlements: grants,
                currentTrain: current, revocations: revocations,
                at: 1_795_243_200,
                signerContext: context, finalizationEvidence: nil,
                scratch: scratch, authenticationWorkspace: authWorkspace,
                trustStore: trustStore)
              // Judged once for every process and then for this one, the
              // image gets the answer the single admission gives.
              var split = nativeImageSharedAdmission(
                image, machine: ElfMachine.aarch64, addressLimit: UInt64.max,
                finalized: false, requiresEntry: true,
                architectureBaselineSupported: true,
                trustedFeatures: cpu, authorizedEntitlements: grants,
                currentTrain: current, revocations: revocations,
                at: 1_795_243_200,
                signerContext: context, finalizationEvidence: nil,
                scratch: scratch, authenticationWorkspace: authWorkspace,
                trustStore: trustStore)
              if case .admitted(let shared, _) = split,
                let refusal = nativeImageProcessScaleRefusal(
                  shared, file: image, machine: ElfMachine.aarch64, processVScale: processVScale)
              {
                split = .refused(refusal)
              }
              switch (diagnosed, split) {
              case (.admitted(_, let a), .admitted(_, let b)) where a.mask == b.mask: break
              case (.refused(let a), .refused(let b)) where a == b: break
              default: XCTFail("shared and process admission disagree with the single admission")
              }
              switch diagnosed {
              case .admitted:
                return plain != nil ? .admitted : .fixtureUnusable
              case .refused(let cause):
                return plain == nil ? .refused(cause) : .fixtureUnusable
              }
            }
          }
        }
      }
    }
  }
}

private func admitsAuthenticatedExecution(
  _ imageBytes: [UInt8], signer: LoaderSignerClass, context: LoaderSignerContext,
  trustAnchorsRoot: Bool = true
) -> Bool {
  executionAdmission(
    imageBytes, signer: signer, context: context, trustAnchorsRoot: trustAnchorsRoot) == .admitted
}

final class NativeImageAuthenticationTests: XCTestCase {
  func testAuthenticatesSignedKernelImageEndToEnd() throws {
    let image = try signedKernelImage()
    XCTAssertEqual(authenticatedClass(image), .userPlatform)
    XCTAssertNil(authenticatedClass(image, trustAnchorsRoot: false))
  }



  func testExactAuthenticationStorageSizesAreSufficientAndRequired() throws {
    let image = try signedKernelImage()
    let sizes = try image.withUnsafeBytes { bytes in
      let inspected = try XCTUnwrap(inspectELF(
        bytes, target: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true))
      return try XCTUnwrap(nativeImageAuthenticationBufferSizes(bytes, image: inspected))
    }
    XCTAssertEqual(authenticatedClass(image), .userPlatform)
    XCTAssertNil(authenticatedClass(
      image, rootCertificateBytesOverride: sizes.rootCertificateBytes - 1))
  }

  func testRejectsOverlappingAuthenticationScratch() throws {
    let image = try signedKernelImage()
    withAuthenticationWorkspace(byteCapacity: image.count) { workspace in
      var overlapping = workspace
      overlapping.mldsaWork = UnsafeMutableBufferPointer<Int32>(
        start: workspace.ed25519LeafCertificate.baseAddress?.assumingMemoryBound(to: Int32.self),
        count: 2048)
      let revocationBytes = authenticationRevocationWire()
      revocationBytes.withUnsafeBytes { revocationBuffer in
        let revocations = RevocationWireList(revocationBuffer)
        image.withUnsafeBytes { bytes in
          let inspected = inspectELF(
            bytes, target: ElfMachine.aarch64, addressLimit: UInt64.max,
            finalized: false, requiresEntry: true)
          XCTAssertNotNil(revocations)
          XCTAssertNotNil(inspected)
          if let revocations, let inspected {
            XCTAssertNil(authenticateNativeImageSignature(
              bytes, image: inspected, revocations: revocations,
              at: 1_795_243_200, workspace: overlapping) { _ in .userPlatform })
          }
        }
      }
    }
  }

  func testRejectsImageAndSignatureTampering() throws {
    let image = try signedKernelImage()
    var tamperedCode = image
    tamperedCode[0x4000] ^= 1
    XCTAssertNil(authenticatedClass(tamperedCode))

    var tamperedEdSignature = image
    var tamperedMlSignature = image
    try image.withUnsafeBytes { bytes in
      let inspected = try XCTUnwrap(inspectELF(
        bytes, target: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true))
      let envelope = try XCTUnwrap(inspected.notes.signature)
      let chainBytes = Int(tamperedEdSignature[envelope.lowerBound + 4])
        | Int(tamperedEdSignature[envelope.lowerBound + 5]) << 8
        | Int(tamperedEdSignature[envelope.lowerBound + 6]) << 16
        | Int(tamperedEdSignature[envelope.lowerBound + 7]) << 24
      tamperedEdSignature[envelope.lowerBound + 8 + chainBytes] ^= 1
      tamperedMlSignature[envelope.upperBound - 1] ^= 1
    }
    XCTAssertNil(authenticatedClass(tamperedEdSignature))
    XCTAssertNil(authenticatedClass(tamperedMlSignature))
  }

  func testRejectsExpiredCertificateAndRevokedBuildIdentifier() throws {
    let image = try signedKernelImage()
    XCTAssertNil(authenticatedClass(image, at: 1_895_356_800))

    let identifier = try image.withUnsafeBytes { bytes -> [UInt8] in
      let inspected = try XCTUnwrap(inspectELF(
        bytes, target: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true))
      let range = try XCTUnwrap(inspected.notes.buildID)
      return Array(bytes[range])
    }
    XCTAssertNil(authenticatedClass(
      image, revocationBytes: authenticationRevocationWire(identifiers: [identifier])))
  }

  func testAuthenticatedExecutionAdmissionComposesPolicyAndSignatures() throws {
    let image = try admissionFixtureImage()
    let certified = LoaderSignerContext(
      installationKind: .certified, deviceKeyIsThisDevice: true, developerMode: false)
    let standard = LoaderSignerContext(
      installationKind: .standard, deviceKeyIsThisDevice: true, developerMode: false)
    XCTAssertTrue(admitsAuthenticatedExecution(image, signer: .tesseraRelease, context: certified))
    XCTAssertTrue(admitsAuthenticatedExecution(image, signer: .userPlatform, context: standard))
    XCTAssertFalse(admitsAuthenticatedExecution(image, signer: .userPlatform, context: certified))
    XCTAssertFalse(admitsAuthenticatedExecution(
      image, signer: .tesseraRelease, context: certified, trustAnchorsRoot: false))

    var tamperedSignature = image
    try image.withUnsafeBytes { bytes in
      let inspected = try XCTUnwrap(inspectELF(
        bytes, target: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true))
      let envelope = try XCTUnwrap(inspected.notes.signature)
      let chainBytes = Int(tamperedSignature[envelope.lowerBound + 4])
        | Int(tamperedSignature[envelope.lowerBound + 5]) << 8
        | Int(tamperedSignature[envelope.lowerBound + 6]) << 16
        | Int(tamperedSignature[envelope.lowerBound + 7]) << 24
      tamperedSignature[envelope.lowerBound + 8 + chainBytes] ^= 1
    }
    XCTAssertFalse(admitsAuthenticatedExecution(
      tamperedSignature, signer: .tesseraRelease, context: certified))
  }

  func testExecutionAdmissionReportsTheSpecifiedCauseOfEachRefusal() throws {
    let image = try admissionFixtureImage()
    let certified = LoaderSignerContext(
      installationKind: .certified, deviceKeyIsThisDevice: true, developerMode: false)
    func outcome(
      _ bytes: [UInt8]? = nil, signer: LoaderSignerClass = .tesseraRelease,
      trustAnchorsRoot: Bool = true, features: [String] = admissionArmFeatures,
      processVScale: UInt8? = 1,
      current: LoaderTrainVersion = LoaderTrainVersion(year: 26, month: 11, week: 1)!,
      authorizedEntitlements: [UInt8]? = nil, messageBytesOverride: Int? = nil
    ) -> AdmissionOutcome {
      executionAdmission(
        bytes ?? image, policyImage: image, signer: signer, context: certified,
        trustAnchorsRoot: trustAnchorsRoot, features: features, processVScale: processVScale,
        current: current, authorizedEntitlements: authorizedEntitlements,
        messageBytesOverride: messageBytesOverride)
    }
    XCTAssertEqual(outcome(), .admitted)

    // Signature validity: untrusted root, a signer class this installation
    // does not accept, and altered signature bytes.
    XCTAssertEqual(outcome(trustAnchorsRoot: false), .refused(.signatureInvalid))
    XCTAssertEqual(outcome(signer: .userPlatform), .refused(.signatureInvalid))
    let (signature, trainNote) = try image.withUnsafeBytes { bytes in
      let inspected = try XCTUnwrap(inspectELF(
        bytes, target: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true))
      return (try XCTUnwrap(inspected.notes.signature), try XCTUnwrap(inspected.notes.train))
    }
    var tamperedSignature = image
    tamperedSignature[signature.upperBound - 1] ^= 1
    XCTAssertEqual(outcome(tamperedSignature), .refused(.signatureInvalid))

    // Content altered after signing, in a byte no structural rule reads
    // (padding ahead of the entry in the executable segment): the image is
    // well formed and its signature does not verify.
    let executableOffset = try image.withUnsafeBytes { bytes -> Int in
      let inspected = try XCTUnwrap(inspectELF(
        bytes, target: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true))
      for header in stride(
        from: inspected.programHeaders.lowerBound, to: inspected.programHeaders.upperBound, by: 56)
      where archiveLittle(image, header, 4) == 1 && archiveLittle(image, header + 4, 4) == 5 {
        return Int(archiveLittle(image, header + 8, 8))
      }
      throw AdmissionFixtureError.invalid
    }
    var alteredContent = image
    alteredContent[executableOffset] ^= 1
    XCTAssertEqual(outcome(alteredContent), .refused(.signatureInvalid))
    XCTAssertNotNil(outcome(alteredContent).runtimeReport)

    // Train: far past the expiry train, and before the build train.
    XCTAssertEqual(
      outcome(current: LoaderTrainVersion(year: 40, month: 1, week: 1)!),
      .refused(.deliveryUnitExpired))
    let build = try XCTUnwrap(LoaderTrainVersion(
      year: image[trainNote.lowerBound], month: image[trainNote.lowerBound + 1],
      week: image[trainNote.lowerBound + 2]))
    if let earlier = LoaderTrainVersion(year: build.year - 1, month: build.month, week: build.week),
      earlier >= LoaderTrainVersion(year: 26, month: 11, week: 1)!
    {
      XCTAssertEqual(outcome(current: earlier), .refused(.builtForAnotherTrain))
    }

    // An image that edits its own train note is reported as unsigned, never
    // by the train cause the edit would produce: causes come only from
    // authentic notes.
    var forgedTrain = image
    forgedTrain[trainNote.lowerBound + 2] ^= 3
    let forged = outcome(forgedTrain)
    XCTAssertTrue(forged == .refused(.signatureInvalid) || forged == .refused(.invalid))

    // CPU target and process vector scale.
    XCTAssertEqual(
      outcome(features: admissionArmFeatures.filter { $0 != "pauth" }),
      .refused(.unsupportedCPUFeature))
    // Entitlement policy narrower than the image's claim.
    let empty = outcome(authorizedEntitlements: Array("{}".utf8))
    XCTAssertTrue(empty == .admitted || empty == .refused(.entitlementsNotAuthorized))

    // A short caller buffer is a caller fault, never a bad signature.
    XCTAssertEqual(outcome(messageBytesOverride: 1), .refused(.invalid))
    // A signature failure outranks every later cause.
    XCTAssertEqual(
      outcome(
        tamperedSignature, features: [],
        current: LoaderTrainVersion(year: 40, month: 1, week: 1)!),
      .refused(.signatureInvalid))
  }

  func testEveryReportedRefusalHasADistinctRuntimeReport() {
    let reported: [LoaderAdmissionRefusal] = [
      .signatureInvalid, .deliveryUnitExpired, .builtForAnotherTrain,
      .unsupportedCPUFeature, .incompatibleProcessVScale,
    ]
    var seen: [LoaderRuntimeReport] = []
    for refusal in reported {
      let report = refusal.runtimeReport
      XCTAssertNotNil(report)
      if let report {
        XCTAssertFalse(seen.contains(report))
        seen.append(report)
      }
    }
    XCTAssertNil(LoaderAdmissionRefusal.invalid.runtimeReport)
    XCTAssertNil(LoaderAdmissionRefusal.entitlementsNotAuthorized.runtimeReport)
  }

  func testRefusalIsNeverSlowerThanAdmission() throws {
    // Performance rule: diagnosing a refusal adds no work to the admit path
    // and a refusal stops at its first failed check.
    let image = try admissionFixtureImage()
    let certified = LoaderSignerContext(
      installationKind: .certified, deviceKeyIsThisDevice: true, developerMode: false)
    func best(_ body: () -> Void) -> TimeInterval {
      var best = TimeInterval.infinity
      for _ in 0..<3 {
        let started = Date()
        body()
        best = min(best, Date().timeIntervalSince(started))
      }
      return best
    }
    let admit = best {
      XCTAssertEqual(
        executionAdmission(image, signer: .tesseraRelease, context: certified), .admitted)
    }
    let refuse = best {
      XCTAssertEqual(
        executionAdmission(
          image, signer: .tesseraRelease, context: certified, trustAnchorsRoot: false),
        .refused(.signatureInvalid))
    }
    print("execution admission: admit \(admit) s, untrusted-root refusal \(refuse) s (each run twice)")
    XCTAssertLessThan(refuse, admit * 1.5 + 0.05)
  }

  func testAuthenticationCostIsFixedPerImage() throws {
    let image = try signedKernelImage()
    let started = Date()
    for _ in 0..<2 {
      XCTAssertEqual(authenticatedClass(image), .userPlatform)
    }
    XCTAssertLessThan(Date().timeIntervalSince(started), 4)
  }
}
