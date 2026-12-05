import Foundation
import TarwinLoader
import XCTest

@testable import TarwinW0Verify

final class UserEntryTests: XCTestCase {
  func testInitialUserEntryGateAdmitsOnlyTheMeasuredSealedPair() throws {
    let dir = try XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("SystemRootCorpus")
    func read(_ name: String) throws -> Data { try Data(contentsOf: dir.appendingPathComponent(name)) }
    let archive = try read("ordinary.TIR")
    let sidecar = try read("ordinary.SIG")
    let boot = try read("boot.pub")
    let system = try read("system.pub")
    let sdk = try read("LibTessera.ridlmeta")
    let receipt = try read("sdk.SIG")
    var hashes = [BlakeCv](
      repeating: .init(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0), count: 54)
    var polynomials = [Int32](repeating: 0, count: 2048)
    var message = [UInt8](repeating: 0, count: 1024)
    let policy = W0Policy(
      machine: TarwinLoader.ElfMachine.aarch64, baselineSupported: true,
      trustedUTC: 1_795_268_738, train: (26, 11, 1), tir: (26, 11, 2),
      addressLimit: 1 << 32, securityFloor: 1, slot: 0, debugEmulator: true)

    let ran = archive.withUnsafeBytes { archiveBytes -> Bool in
      sidecar.withUnsafeBytes { signatureBytes in
        boot.withUnsafeBytes { bootBytes in
          system.withUnsafeBytes { systemBytes in
            sdk.withUnsafeBytes { sdkBytes in
              receipt.withUnsafeBytes { receiptBytes in
                hashes.withUnsafeMutableBufferPointer { hashBuffer in
                  polynomials.withUnsafeMutableBufferPointer { polynomialBuffer in
                    message.withUnsafeMutableBytes { messageBuffer in
                      withChainWork { chainWork in
                        let provisioned = withProvisionedDebugW1SDK(
                          sdkBytes, receipt: receiptBytes, systemEnrollment: systemBytes,
                          policy: policy, hashes: hashBuffer, polynomials: polynomialBuffer,
                          message: messageBuffer, chainWork: chainWork
                        ) { contract -> Bool in
                          guard
                            let set = authorizeQEMUStage1(
                              archive: archiveBytes, signature: signatureBytes,
                              enrollment: bootBytes, systemEnrollment: systemBytes,
                              policy: policy, contract: contract, hashes: hashBuffer,
                              polynomials: polynomialBuffer, message: messageBuffer,
                              chainWork: chainWork)
                          else {
                            XCTFail("the ordinary restricted W1 pair authorizes")
                            return false
                          }
                          return checkInitialUserEntry(set)
                        }
                        return provisioned ?? false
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
    XCTAssertTrue(ran)
  }

  private func checkInitialUserEntry(_ set: W1BootSet) -> Bool {
    var randomState: UInt64 = 0x243f_6a88_85a3_08d3
    let empty = UnsafeBufferPointer<Range<UInt64>>(start: nil, count: 0)
    guard
      let plan = set.addressPlan(occupied: empty, nextRandom: {
        randomState ^= randomState << 13
        randomState ^= randomState >> 7
        randomState ^= randomState << 17
        return randomState
      })
    else {
      XCTFail("the verified pair has a randomized placement")
      return false
    }

    let page = TarwinLoader.imagePage(set.machine)
    guard page != 0, set.process.layout.reservationBytes % page == 0,
      set.process.layout.reservationBytes / page <= UInt64(Int.max)
    else {
      XCTFail("the init reservation is page exact")
      return false
    }
    let pageCount = Int(set.process.layout.reservationBytes / page)
    var sharing = [UInt8](repeating: 0, count: pageCount)
    var relro = [UInt8](repeating: 0, count: pageCount)
    var coverage = [UInt16](repeating: 0, count: pageCount)
    var protections = [UInt8](repeating: 0, count: pageCount)
    let planned = sharing.withUnsafeMutableBufferPointer { sharingBuffer in
      relro.withUnsafeMutableBufferPointer { relroBuffer in
        coverage.withUnsafeMutableBufferPointer { coverageBuffer in
          protections.withUnsafeMutableBufferPointer { outputBuffer in
            planImageLoadProtections(
              set.process.layout.image, file: set.process.bytes, machine: set.machine,
              reservationBytes: Int(set.process.layout.reservationBytes),
              sharingPlan: sharingBuffer, relroPlan: relroBuffer,
              coverage: coverageBuffer, output: outputBuffer)
          }
        }
      }
    }
    guard planned else {
      XCTFail("the exact authenticated init image has a final protection plan")
      return false
    }

    let proof = W1InitMeasurementProof(archiveSHA256: set.archiveSHA256)
    let admitted = protections.withUnsafeBufferPointer { protectionBytes in
      set.admitInitialUserEntry(
        plan: plan, measurement: proof, processProtections: protectionBytes,
        bootstrapChannel: 0x5eed)
    }
    guard case .admitted(let entry) = admitted else {
      XCTFail("the measured sealed pair admits its initial entry: \(admitted)")
      return false
    }
    XCTAssertEqual(entry.pc, plan.processEntry)
    XCTAssertEqual(entry.bootstrapChannel, 0x5eed)
    XCTAssertEqual(entry.typeTag, TarwinProcessEntry.typeTag)
    XCTAssertEqual(entry.systemCallRange, plan.libraryCode)

    func admission(
      measurement: W1InitMeasurementProof? = nil,
      protections bytes: UnsafeBufferPointer<UInt8>
    ) -> W1InitialUserEntryAdmission {
      set.admitInitialUserEntry(
        plan: plan, measurement: measurement ?? proof, processProtections: bytes,
        bootstrapChannel: 0x5eed)
    }
    func expectProtectionRefusal(
      _ expected: W1InitialUserEntryRefusal, _ mutate: (inout [UInt8]) -> Void,
      _ message: String
    ) {
      var damaged = protections
      mutate(&damaged)
      let result = damaged.withUnsafeBufferPointer { admission(protections: $0) }
      guard case .refused(let refusal) = result else {
        XCTFail("\(message): unexpectedly admitted")
        return
      }
      XCTAssertEqual(refusal, expected, message)
    }

    var wrongDigest = set.archiveSHA256
    wrongDigest[0] ^= 1
    let wrongProof = W1InitMeasurementProof(archiveSHA256: wrongDigest)
    let wrongMeasurement = protections.withUnsafeBufferPointer {
      admission(measurement: wrongProof, protections: $0)
    }
    guard case .refused(let measurementRefusal) = wrongMeasurement else {
      XCTFail("a measurement of another archive was accepted")
      return false
    }
    XCTAssertEqual(measurementRefusal, .measurementMismatch)

    let entryIndex = Int(set.process.layout.image.entry / page)
    expectProtectionRefusal(.entryNotExecutable, {
      $0[entryIndex] &= ~ImagePageProtection.execute.rawValue
    }, "an entry page without execute is not a user entry")
    expectProtectionRefusal(.invalidProtectionEvidence, {
      $0[entryIndex] |= ImagePageProtection.write.rawValue
    }, "a writable executable entry page is invalid evidence")

    let processBase = plan.processReservation.range.lowerBound
    let firstSealed = Int((plan.sealReadOnly.lowerBound - processBase) / page)
    expectProtectionRefusal(.relroNotSealed, {
      $0[firstSealed] |= ImagePageProtection.write.rawValue
    }, "a writable import page is not sealed")
    expectProtectionRefusal(.invalidProtectionEvidence, {
      $0[firstSealed] = 0x80
    }, "unknown protection bits are not evidence")
    expectProtectionRefusal(.invalidProtectionEvidence, {
      $0[0] = ImagePageProtection.write.rawValue | ImagePageProtection.execute.rawValue
        | ImagePageProtection.present.rawValue
    }, "writable-executable evidence is invalid everywhere in the plan")

    let short = Array(protections.dropLast())
    let shortResult = short.withUnsafeBufferPointer { admission(protections: $0) }
    guard case .refused(let shortRefusal) = shortResult else {
      XCTFail("a protection prefix was accepted")
      return false
    }
    XCTAssertEqual(shortRefusal, .invalidProtectionEvidence)
    return true
  }
}
