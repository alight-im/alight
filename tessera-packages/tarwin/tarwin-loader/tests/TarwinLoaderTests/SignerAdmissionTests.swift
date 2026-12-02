import Foundation
import TarwinLoader
import TarwinSecurity
import XCTest

private func little(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<width { value |= UInt64(bytes[at + i]) << UInt64(i * 8) }
  return value
}

private func uncompressedArchiveMember(_ archive: [UInt8], _ member: String) -> Range<Int>? {
  guard archive.count >= 24 else { return nil }
  var pos = Int(little(archive, 16, 8))
  let count = Int(little(archive, 8, 4))
  for _ in 0..<count {
    guard pos < archive.count else { return nil }
    let length = Int(archive[pos])
    pos += 1
    guard length < 128, pos + length + 57 <= archive.count else { return nil }
    let path = Array(archive[pos..<(pos + length)])
    pos += length
    let offset = Int(little(archive, pos, 8))
    let size = Int(little(archive, pos + 16, 8))
    let compression = archive[pos + 24]
    if path == Array(member.utf8) {
      guard compression == 0, offset >= 0, size >= 0, offset <= archive.count,
        size <= archive.count - offset
      else { return nil }
      return offset..<(offset + size)
    }
    pos += 57
  }
  return nil
}

private func signedW1Init() throws -> [UInt8] {
  let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let archive = try Array(Data(contentsOf: root.appendingPathComponent(
    "w0/Tests/TarwinW0Tests/InteropW1/TEST-ONLY.TIR")))
  let range = try XCTUnwrap(uncompressedArchiveMember(archive, "tessera.init"))
  return Array(archive[range])
}

private func featureSet(_ features: [String]) -> [UInt8] {
  var bytes = [UInt8(truncatingIfNeeded: features.count), UInt8(truncatingIfNeeded: features.count >> 8)]
  for feature in features {
    bytes += [UInt8(truncatingIfNeeded: feature.utf8.count), UInt8(truncatingIfNeeded: feature.utf8.count >> 8)] + Array(feature.utf8)
  }
  return bytes
}

final class SignerAdmissionTests: XCTestCase {
  private let certified = LoaderSignerContext(
    installationKind: .certified, deviceKeyIsThisDevice: true, developerMode: false)
  private let standard = LoaderSignerContext(
    installationKind: .standard, deviceKeyIsThisDevice: true, developerMode: false)
  private let developer = LoaderSignerContext(
    installationKind: .certified, deviceKeyIsThisDevice: true, developerMode: true)


  func testFinalizationEvidenceMatchesBothNoteHashesExactly() {
    let input = BlakeCv(w0: 1, w1: 2, w2: 3, w3: 4, w4: 5, w5: 6, w6: 7, w7: 8)
    let runtime = BlakeCv(
      w0: 0x11, w1: 0x12, w2: 0x13, w3: 0x14, w4: 0x15, w5: 0x16, w6: 0x17, w7: 0x18)
    let evidence = LoaderFinalizationEvidence(tvisaInput: input, libtirrtBuild: runtime)
    var note = [UInt8](repeating: 0, count: 64)
    func put(_ cv: BlakeCv, _ start: Int) {
      let words = [cv.w0, cv.w1, cv.w2, cv.w3, cv.w4, cv.w5, cv.w6, cv.w7]
      for (i, word) in words.enumerated() {
        for byte in 0..<4 { note[start + i * 4 + byte] = UInt8((word >> UInt32(byte * 8)) & 255) }
      }
    }
    put(input, 0)
    put(runtime, 32)
    note.withUnsafeBytes { bytes in
      XCTAssertTrue(loaderFinalizationEvidenceMatches(bytes, note: 0..<64, evidence: evidence))
      var wrongInput = evidence
      wrongInput = LoaderFinalizationEvidence(
        tvisaInput: BlakeCv(w0: 2, w1: input.w1, w2: input.w2, w3: input.w3, w4: input.w4,
          w5: input.w5, w6: input.w6, w7: input.w7),
        libtirrtBuild: runtime)
      XCTAssertFalse(loaderFinalizationEvidenceMatches(bytes, note: 0..<64, evidence: wrongInput))
      let wrongRuntime = LoaderFinalizationEvidence(
        tvisaInput: input,
        libtirrtBuild: BlakeCv(w0: runtime.w0, w1: runtime.w1, w2: runtime.w2, w3: runtime.w3,
          w4: runtime.w4, w5: runtime.w5, w6: runtime.w6, w7: runtime.w7 + 1))
      XCTAssertFalse(loaderFinalizationEvidenceMatches(bytes, note: 0..<64, evidence: wrongRuntime))
      XCTAssertFalse(loaderFinalizationEvidenceMatches(bytes, note: 0..<63, evidence: evidence))
      XCTAssertFalse(loaderFinalizationEvidenceMatches(bytes, note: 1..<65, evidence: evidence))
    }
  }

  func testSignerAcceptanceMatrix() {
    for profile in UInt8(0)...UInt8(3) {
      XCTAssertTrue(nativeImageSignerAdmission(
        profile: profile, validatedFinalization: false, signerClass: .tesseraRelease, context: certified))
    }

    XCTAssertTrue(nativeImageSignerAdmission(
      profile: 0, validatedFinalization: true, signerClass: .device, context: certified))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 0, validatedFinalization: false, signerClass: .device, context: certified))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 0, validatedFinalization: true, signerClass: .device,
      context: LoaderSignerContext(
        installationKind: .certified, deviceKeyIsThisDevice: false, developerMode: false)))

    XCTAssertTrue(nativeImageSignerAdmission(
      profile: 0, validatedFinalization: false, signerClass: .developer, context: developer))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 0, validatedFinalization: false, signerClass: .developer, context: certified))

    XCTAssertTrue(nativeImageSignerAdmission(
      profile: 1, validatedFinalization: false, signerClass: .userPlatform, context: standard))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 0, validatedFinalization: false, signerClass: .userPlatform, context: standard))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 2, validatedFinalization: false, signerClass: .userPlatform, context: standard))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 3, validatedFinalization: false, signerClass: .userPlatform, context: standard))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 1, validatedFinalization: false, signerClass: .userPlatform, context: certified))
  }

  func testExecutionAdmissionAppliesSignerClassToValidatedImage() throws {
    let initial = try signedW1Init()
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    let scratchCount = try initial.withUnsafeBytes { image in
      try XCTUnwrap(signingInspectionScratchCount(
        image, machine: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true))
    }
    var stack = [BlakeCv](repeating: zero, count: scratchCount)
    let armFeatures =
      "bti crc dotprod fcma flagm flagm2 fp16 frintts jscvt lse lse2 pauth rcpc rcpc2 rdm sb ssbs"
      .split(separator: " ").map(String.init).sorted()
    let current = try XCTUnwrap(LoaderTrainVersion(year: 26, month: 11, week: 1))
    let entitlementPolicy: [UInt8] = try initial.withUnsafeBytes { image in
      let inspected = stack.withUnsafeMutableBufferPointer { scratch in
        inspectSigningCandidate(
          image, machine: ElfMachine.aarch64, addressLimit: UInt64.max, finalized: false,
          requiresEntry: true, scratch: scratch)
      }
      let range = try XCTUnwrap(try XCTUnwrap(inspected).notes.entitlements)
      return Array(image[range])
    }
    let emptyRevocations = try XCTUnwrap(RevocationList(train: loaderRevocationTrain(), buildIdentifiers: [], serials: []))
    func admitted(
      _ signer: LoaderSignerClass, _ context: LoaderSignerContext,
      revocations: RevocationList? = nil
    ) -> Bool {
      let activeRevocations = revocations ?? emptyRevocations
      let trusted = featureSet(armFeatures)
      return initial.withUnsafeBytes { image in
        trusted.withUnsafeBytes { cpu in
          entitlementPolicy.withUnsafeBytes { grants in
            stack.withUnsafeMutableBufferPointer { scratch in
              inspectSigningCandidatePolicyForExecution(
                image, machine: ElfMachine.aarch64, addressLimit: UInt64.max, finalized: false,
                requiresEntry: true, architectureBaselineSupported: true,
                trustedFeatures: cpu, processVScale: 1,
                authorizedEntitlements: grants,
                currentTrain: current, revocations: activeRevocations, signerClass: signer,
                signerContext: context, finalizationEvidence: nil, scratch: scratch) != nil
            }
          }
        }
      }
    }
    XCTAssertTrue(admitted(.tesseraRelease, certified))
    XCTAssertTrue(admitted(.userPlatform, standard))
    XCTAssertFalse(admitted(.userPlatform, certified))
    XCTAssertFalse(admitted(.device, certified))
    XCTAssertFalse(admitted(.developer, certified))
    XCTAssertTrue(admitted(.developer, developer))

    let imageRevocations = try initial.withUnsafeBytes { image -> RevocationList in
      let inspected = try XCTUnwrap(stack.withUnsafeMutableBufferPointer { scratch in
        inspectSigningCandidate(
          image, machine: ElfMachine.aarch64, addressLimit: UInt64.max, finalized: false,
          requiresEntry: true, scratch: scratch)
      })
      let buildID = try XCTUnwrap(inspected.notes.buildID)
      let identifier = try XCTUnwrap(RevokedBuildIdentifier(
        bytes: UnsafeRawBufferPointer(rebasing: image[buildID])))
      return try XCTUnwrap(RevocationList(train: loaderRevocationTrain(), buildIdentifiers: [identifier], serials: []))
    }
    XCTAssertFalse(
      admitted(.tesseraRelease, certified, revocations: imageRevocations),
      "a revoked build identifier rejects even a release-signed image")
  }
}
