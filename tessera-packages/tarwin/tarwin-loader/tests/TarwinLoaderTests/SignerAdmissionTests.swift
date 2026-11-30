import Foundation
import TarwinLoader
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

  func testSignerAcceptanceMatrix() {
    for profile in UInt8(0)...UInt8(3) {
      XCTAssertTrue(nativeImageSignerAdmission(
        profile: profile, finalized: false, signerClass: .tesseraRelease, context: certified))
    }

    XCTAssertTrue(nativeImageSignerAdmission(
      profile: 0, finalized: true, signerClass: .device, context: certified))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 0, finalized: false, signerClass: .device, context: certified))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 0, finalized: true, signerClass: .device,
      context: LoaderSignerContext(
        installationKind: .certified, deviceKeyIsThisDevice: false, developerMode: false)))

    XCTAssertTrue(nativeImageSignerAdmission(
      profile: 0, finalized: false, signerClass: .developer, context: developer))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 0, finalized: false, signerClass: .developer, context: certified))

    XCTAssertTrue(nativeImageSignerAdmission(
      profile: 1, finalized: false, signerClass: .userPlatform, context: standard))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 0, finalized: false, signerClass: .userPlatform, context: standard))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 2, finalized: false, signerClass: .userPlatform, context: standard))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 3, finalized: false, signerClass: .userPlatform, context: standard))
    XCTAssertFalse(nativeImageSignerAdmission(
      profile: 1, finalized: false, signerClass: .userPlatform, context: certified))
  }

  func testExecutionAdmissionAppliesSignerClassToValidatedImage() throws {
    let initial = try signedW1Init()
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    var stack = [BlakeCv](repeating: zero, count: 54)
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
    func admitted(_ signer: LoaderSignerClass, _ context: LoaderSignerContext) -> Bool {
      let trusted = featureSet(armFeatures)
      return initial.withUnsafeBytes { image in
        trusted.withUnsafeBytes { cpu in
          entitlementPolicy.withUnsafeBytes { grants in
            stack.withUnsafeMutableBufferPointer { scratch in
              inspectSigningCandidateForExecution(
                image, machine: ElfMachine.aarch64, addressLimit: UInt64.max, finalized: false,
                requiresEntry: true, architectureBaselineSupported: true,
                trustedFeatures: cpu, processVScale: 1,
                authorizedEntitlements: grants,
                currentTrain: current, signerClass: signer,
                signerContext: context, scratch: scratch) != nil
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
  }
}
