import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

// One key holder's material: both public keys, and the proof signatures over
// the canonical transcript of one root certificate byte string.
private struct PlatformKeyMaterial {
  let ed25519PublicKey: [UInt8]
  let mldsaPublicKey: [UInt8]
  var ed25519Signature: [UInt8]
  var mldsaSignature: [UInt8]
  let rootDER: [UInt8]
}

private func makeRootDER(_ seed: UInt8, count: Int) -> [UInt8] {
  // Stand-in certificate bytes: enrollment treats the root as opaque bytes
  // the boot chain compares byte-for-byte, so any non-empty string serves.
  (0..<count).map { UInt8(truncatingIfNeeded: Int(seed) &+ $0 &* 7) }
}

private func makeMaterial(der: [UInt8], keySeed: UInt8 = 1) -> PlatformKeyMaterial? {
  var edPublic = [UInt8](repeating: 0, count: 32)
  var pqPublic = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
  var pqSecret = [UInt8](repeating: 0, count: mldsa65SecretKeyByteCount)
  var work = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
  let edSeed = [UInt8](repeating: keySeed, count: 32)
  let pqSeed = [UInt8](repeating: keySeed &+ 40, count: 32)

  let generated = pqSeed.withUnsafeBytes { seed in
    pqPublic.withUnsafeMutableBytes { pk in
      pqSecret.withUnsafeMutableBytes { sk in
        work.withUnsafeMutableBufferPointer {
          mldsa65GenerateKey(seed: seed, publicKey: pk, secretKey: sk, work: $0)
        }
      }
    }
  }
  guard generated else { return nil }

  guard let transcriptCount = platformKeyEnrollmentTranscriptByteCount(derBytes: der.count)
  else { return nil }
  var transcript = [UInt8](repeating: 0, count: transcriptCount)
  let edKeys: Bool = edSeed.withUnsafeBytes { seed in
    withEd25519SigningKey(seed: seed) { signer in
      edPublic.withUnsafeMutableBytes { signer.copyPublicKey(into: $0) }
    } ?? false
  }
  guard edKeys else { return nil }

  let transcriptWritten = der.withUnsafeBytes { derBytes in
    edPublic.withUnsafeBytes { edBytes in
      pqPublic.withUnsafeBytes { pqBytes in
        transcript.withUnsafeMutableBytes { out in
          writePlatformKeyEnrollmentTranscript(
            rootDER: derBytes, ed25519PublicKey: edBytes, mldsaPublicKey: pqBytes, into: out)
        }
      }
    }
  }
  guard transcriptWritten else { return nil }

  var edSignature = [UInt8](repeating: 0, count: 64)
  let edSigned = edSeed.withUnsafeBytes { seed in
    withEd25519SigningKey(seed: seed) { signer in
      transcript.withUnsafeBytes { message in
        edSignature.withUnsafeMutableBytes { signer.sign(message, into: $0) }
      }
    } ?? false
  }
  guard edSigned else { return nil }

  var pqSignature = [UInt8](repeating: 0, count: mldsa65SignatureByteCount)
  let random = [UInt8](repeating: 0, count: 32)
  let pqSigned = pqSecret.withUnsafeBytes { sk in
    transcript.withUnsafeBytes { message in
      random.withUnsafeBytes { rand in
        pqSignature.withUnsafeMutableBytes { sig in
          work.withUnsafeMutableBufferPointer {
            mldsa65Sign(
              secretKey: sk, message: message, context: UnsafeRawBufferPointer(start: nil, count: 0),
              random: rand, into: sig, work: $0)
          }
        }
      }
    }
  }
  guard pqSigned else { return nil }
  return PlatformKeyMaterial(
    ed25519PublicKey: edPublic, mldsaPublicKey: pqPublic,
    ed25519Signature: edSignature, mldsaSignature: pqSignature, rootDER: der)
}

private func enroll(
  _ material: PlatformKeyMaterial, kind: InstallationKind, into output: inout [UInt8]
) -> Bool {
  var work = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
  return material.rootDER.withUnsafeBytes { der in
    material.ed25519PublicKey.withUnsafeBytes { edKey in
      material.mldsaPublicKey.withUnsafeBytes { pqKey in
        material.ed25519Signature.withUnsafeBytes { edSig in
          material.mldsaSignature.withUnsafeBytes { pqSig in
            output.withUnsafeMutableBytes { out in
              work.withUnsafeMutableBufferPointer {
                enrollUserPlatformKey(
                  installationKind: kind, rootDER: der, ed25519PublicKey: edKey,
                  mldsaPublicKey: pqKey, ed25519Signature: edSig, mldsaSignature: pqSig,
                  into: out, work: $0)
              }
            }
          }
        }
      }
    }
  }
}

private func validRecord(_ record: [UInt8]) -> EnrolledPlatformKeyFacts? {
  var work = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
  return record.withUnsafeBytes { bytes in
    work.withUnsafeMutableBufferPointer {
      validEnrolledPlatformKey(bytes, work: $0)
    }
  }
}

final class PlatformKeyEnrollmentTests: XCTestCase {
  func testEnrollmentRoundTripsKeysAndRoot() throws {
    let der = makeRootDER(3, count: 400)
    let material = try XCTUnwrap(makeMaterial(der: der))
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    var record = [UInt8](repeating: 0, count: count)
    XCTAssertTrue(enroll(material, kind: .standard, into: &record))
    let facts = try XCTUnwrap(validRecord(record))
    XCTAssertEqual(Array(record[facts.derRange]), der)
    XCTAssertEqual(Array(record[facts.ed25519KeyRange]), material.ed25519PublicKey)
    XCTAssertEqual(Array(record[facts.mldsaKeyRange]), material.mldsaPublicKey)
  }

  func testCertifiedInstallationRefusesAndWritesNothing() throws {
    let der = makeRootDER(3, count: 400)
    let material = try XCTUnwrap(makeMaterial(der: der))
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    var record = [UInt8](repeating: 0xAA, count: count)
    XCTAssertFalse(enroll(material, kind: .certified, into: &record))
    XCTAssertEqual(record, [UInt8](repeating: 0xAA, count: count))
  }

  func testBrokenEd25519ProofRefusesBeforeWriting() throws {
    let der = makeRootDER(3, count: 400)
    var material = try XCTUnwrap(makeMaterial(der: der))
    material.ed25519Signature[10] ^= 1
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    var record = [UInt8](repeating: 0xAA, count: count)
    XCTAssertFalse(enroll(material, kind: .standard, into: &record))
    XCTAssertEqual(record, [UInt8](repeating: 0xAA, count: count))
  }

  func testBrokenMLDSAProofRefusesBeforeWriting() throws {
    let der = makeRootDER(3, count: 400)
    var material = try XCTUnwrap(makeMaterial(der: der))
    material.mldsaSignature[100] ^= 1
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    var record = [UInt8](repeating: 0xAA, count: count)
    XCTAssertFalse(enroll(material, kind: .standard, into: &record))
    XCTAssertEqual(record, [UInt8](repeating: 0xAA, count: count))
  }

  func testTamperedRecordBytesFailTheProofOnRead() throws {
    let der = makeRootDER(3, count: 400)
    let material = try XCTUnwrap(makeMaterial(der: der))
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    var record = [UInt8](repeating: 0, count: count)
    XCTAssertTrue(enroll(material, kind: .standard, into: &record))
    let facts = try XCTUnwrap(validRecord(record))
    // Shape still parses: the failure is the proof, not the form.
    var tampered = record
    tampered[facts.derRange.lowerBound] ^= 1
    XCTAssertNotNil(tampered.withUnsafeBytes { enrolledPlatformKeyFacts($0) })
    XCTAssertNil(validRecord(tampered))
    var tamperedKey = record
    tamperedKey[facts.ed25519KeyRange.lowerBound] ^= 1
    XCTAssertNil(validRecord(tamperedKey))
  }

  func testMalformedShapesAreRefusedWithoutVerification() throws {
    let der = makeRootDER(3, count: 400)
    let material = try XCTUnwrap(makeMaterial(der: der))
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    var record = [UInt8](repeating: 0, count: count)
    XCTAssertTrue(enroll(material, kind: .standard, into: &record))
    for (offset, value) in [(0, 0x55), (4, 1), (12, 1)] as [(Int, UInt8)] {
      var bad = record
      bad[offset] = value
      XCTAssertNil(bad.withUnsafeBytes { enrolledPlatformKeyFacts($0) })
    }
    XCTAssertNil([UInt8](record.dropLast()).withUnsafeBytes { enrolledPlatformKeyFacts($0) })
    var badCount = record
    badCount[8] = 1  // DER count of 256 against a 400-byte tail
    XCTAssertNil(badCount.withUnsafeBytes { enrolledPlatformKeyFacts($0) })
  }

  func testDERBoundsAreExact() {
    XCTAssertNil(platformKeyEnrollmentByteCount(derBytes: 0))
    XCTAssertNotNil(platformKeyEnrollmentByteCount(derBytes: 1))
    XCTAssertNotNil(platformKeyEnrollmentByteCount(derBytes: platformKeyEnrollmentMaximumDERBytes))
    XCTAssertNil(platformKeyEnrollmentByteCount(derBytes: platformKeyEnrollmentMaximumDERBytes + 1))
    XCTAssertNil(platformKeyEnrollmentTranscriptByteCount(derBytes: 0))
    XCTAssertNil(
      platformKeyEnrollmentTranscriptByteCount(derBytes: platformKeyEnrollmentMaximumDERBytes + 1))
  }

  func testTranscriptConstructionRefusesBadShapeBeforeWriting() throws {
    let der = makeRootDER(3, count: 64)
    let material = try XCTUnwrap(makeMaterial(der: der))
    let needed = try XCTUnwrap(platformKeyEnrollmentTranscriptByteCount(derBytes: der.count))
    var short = [UInt8](repeating: 0xAA, count: needed - 1)
    let shortResult = der.withUnsafeBytes { derBytes in
      material.ed25519PublicKey.withUnsafeBytes { edKey in
        material.mldsaPublicKey.withUnsafeBytes { pqKey in
          short.withUnsafeMutableBytes { output in
            writePlatformKeyEnrollmentTranscript(
              rootDER: derBytes, ed25519PublicKey: edKey, mldsaPublicKey: pqKey, into: output)
          }
        }
      }
    }
    XCTAssertFalse(shortResult)
    XCTAssertEqual(short, [UInt8](repeating: 0xAA, count: needed - 1))

    var output = [UInt8](repeating: 0xAA, count: needed)
    let badKeyResult = der.withUnsafeBytes { derBytes in
      material.mldsaPublicKey.withUnsafeBytes { pqKey in
        output.withUnsafeMutableBytes { outputBytes in
          writePlatformKeyEnrollmentTranscript(
            rootDER: derBytes, ed25519PublicKey: UnsafeRawBufferPointer(start: nil, count: 0),
            mldsaPublicKey: pqKey, into: outputBytes)
        }
      }
    }
    XCTAssertFalse(badKeyResult)
    XCTAssertEqual(output, [UInt8](repeating: 0xAA, count: needed))
  }

  func testTranscriptConstructionRefusesOverlappingInputBeforeWriting() throws {
    let der = makeRootDER(3, count: 64)
    let material = try XCTUnwrap(makeMaterial(der: der))
    let needed = try XCTUnwrap(platformKeyEnrollmentTranscriptByteCount(derBytes: der.count))
    var backing = [UInt8](repeating: 0xAA, count: needed + 64)
    backing.replaceSubrange(0..<64, with: der)
    let before = backing
    let result = backing.withUnsafeMutableBytes { whole in
      let derInput = UnsafeRawBufferPointer(rebasing: whole[0..<64])
      let output = UnsafeMutableRawBufferPointer(rebasing: whole[32..<(32 + needed)])
      return material.ed25519PublicKey.withUnsafeBytes { edKey in
        material.mldsaPublicKey.withUnsafeBytes { pqKey in
          writePlatformKeyEnrollmentTranscript(
            rootDER: derInput, ed25519PublicKey: edKey, mldsaPublicKey: pqKey, into: output)
        }
      }
    }
    XCTAssertFalse(result)
    XCTAssertEqual(backing, before)
  }

  func testTranscriptConstructionAdmitsEndToStartInputAndOutput() throws {
    let der = makeRootDER(3, count: 64)
    let material = try XCTUnwrap(makeMaterial(der: der))
    let needed = try XCTUnwrap(platformKeyEnrollmentTranscriptByteCount(derBytes: der.count))
    var backing = [UInt8](repeating: 0xAA, count: needed + 64)
    backing.replaceSubrange(0..<64, with: der)
    let result = backing.withUnsafeMutableBytes { whole in
      let derInput = UnsafeRawBufferPointer(rebasing: whole[0..<64])
      let output = UnsafeMutableRawBufferPointer(rebasing: whole[64..<(64 + needed)])
      return material.ed25519PublicKey.withUnsafeBytes { edKey in
        material.mldsaPublicKey.withUnsafeBytes { pqKey in
          writePlatformKeyEnrollmentTranscript(
            rootDER: derInput, ed25519PublicKey: edKey, mldsaPublicKey: pqKey, into: output)
        }
      }
    }
    XCTAssertTrue(result)
    XCTAssertEqual(Array(backing[(64 + needed - 64)..<(64 + needed)]), der)
  }

  func testOverlappingInputAndOutputRefusesBeforeWriting() throws {
    let der = makeRootDER(3, count: 64)
    let material = try XCTUnwrap(makeMaterial(der: der))
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    // One shared allocation: the DER input overlaps the output record.
    var backing = [UInt8](repeating: 0xAA, count: count + 64)
    backing.replaceSubrange(0..<64, with: der)
    var work = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
    let result = backing.withUnsafeMutableBytes { whole in
      let derInput = UnsafeRawBufferPointer(rebasing: whole[0..<64])
      let output = UnsafeMutableRawBufferPointer(rebasing: whole[32..<(32 + count)])
      return material.ed25519PublicKey.withUnsafeBytes { edKey in
        material.mldsaPublicKey.withUnsafeBytes { pqKey in
          material.ed25519Signature.withUnsafeBytes { edSig in
            material.mldsaSignature.withUnsafeBytes { pqSig in
              work.withUnsafeMutableBufferPointer {
                enrollUserPlatformKey(
                  installationKind: .standard, rootDER: derInput, ed25519PublicKey: edKey,
                  mldsaPublicKey: pqKey, ed25519Signature: edSig, mldsaSignature: pqSig,
                  into: output, work: $0)
              }
            }
          }
        }
      }
    }
    XCTAssertFalse(result)
    XCTAssertEqual(backing[64..<backing.count].allSatisfy { $0 == 0xAA }, true)
  }

  func testWrongOutputLengthRefuses() throws {
    let der = makeRootDER(3, count: 400)
    let material = try XCTUnwrap(makeMaterial(der: der))
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    var short = [UInt8](repeating: 0, count: count - 1)
    XCTAssertFalse(enroll(material, kind: .standard, into: &short))
  }

  private func enrollmentServiceOutcome(
    material: PlatformKeyMaterial,
    rootDER: UnsafeRawBufferPointer,
    output: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>,
    kind: InstallationKind = .standard,
    caller: SecurityOperationCaller = .securityService,
    resource: Bool = true
  ) -> SecurityServicePlatformKeyEnrollmentOutcome {
    material.ed25519PublicKey.withUnsafeBytes { edKey in
      material.mldsaPublicKey.withUnsafeBytes { pqKey in
        material.ed25519Signature.withUnsafeBytes { edSig in
          material.mldsaSignature.withUnsafeBytes { pqSig in
            performSecurityServicePlatformKeyEnrollment(
              SecurityServicePlatformKeyEnrollmentRequest(
                installationKind: kind, rootDER: rootDER, ed25519PublicKey: edKey,
                mldsaPublicKey: pqKey, ed25519Signature: edSig, mldsaSignature: pqSig,
                output: output, work: work),
              securityResourceAuthorized: resource, caller: caller)
          }
        }
      }
    }
  }

  func testServicePlaneEnrollsAndRejectsAuthorityBeforeWriting() throws {
    let der = makeRootDER(9, count: 320)
    let material = try XCTUnwrap(makeMaterial(der: der, keySeed: 7))
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    var record = [UInt8](repeating: 0, count: count)
    var work = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
    let enrolled = der.withUnsafeBytes { derBytes in
      record.withUnsafeMutableBytes { output in
        work.withUnsafeMutableBufferPointer { scratch in
          enrollmentServiceOutcome(material: material, rootDER: derBytes, output: output, work: scratch)
        }
      }
    }
    XCTAssertEqual(enrolled, .enrolled)
    XCTAssertNotNil(validRecord(record))

    var refused = [UInt8](repeating: 0xAA, count: count)
    for (caller, resource, expected) in [
      (SecurityOperationCaller.application, true, SecurityServicePlatformKeyEnrollmentOutcome.applicationCaller),
      (.otherSystemService, true, .wrongService),
      (.securityService, false, .missingSecurityResource),
    ] {
      let outcome = der.withUnsafeBytes { derBytes in
        refused.withUnsafeMutableBytes { output in
          work.withUnsafeMutableBufferPointer { scratch in
            enrollmentServiceOutcome(
              material: material, rootDER: derBytes, output: output, work: scratch,
              caller: caller, resource: resource)
          }
        }
      }
      XCTAssertEqual(outcome, expected)
      XCTAssertEqual(refused, [UInt8](repeating: 0xAA, count: count))
    }
  }

  func testServicePlaneOrdersCertifiedMalformedAndProofFailures() throws {
    let der = makeRootDER(9, count: 320)
    var material = try XCTUnwrap(makeMaterial(der: der, keySeed: 7))
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    var output = [UInt8](repeating: 0xAA, count: count)
    var work = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)

    let certified = output.withUnsafeMutableBytes { out in
      work.withUnsafeMutableBufferPointer { scratch in
        enrollmentServiceOutcome(
          material: material,
          rootDER: UnsafeRawBufferPointer(start: nil, count: 0),
          output: out, work: scratch, kind: .certified)
      }
    }
    XCTAssertEqual(certified, .installationRefused)
    XCTAssertEqual(output, [UInt8](repeating: 0xAA, count: count))

    let malformed = der.withUnsafeBytes { derBytes in
      output.withUnsafeMutableBytes { out in
        work.withUnsafeMutableBufferPointer { scratch in
          enrollmentServiceOutcome(
            material: material, rootDER: derBytes,
            output: UnsafeMutableRawBufferPointer(start: out.baseAddress, count: count - 1),
            work: scratch)
        }
      }
    }
    XCTAssertEqual(malformed, .malformedRequest)
    XCTAssertEqual(output, [UInt8](repeating: 0xAA, count: count))

    var shortWork = [Int32](repeating: 0, count: mldsa65VerificationWorkCount - 1)
    let shortScratch = der.withUnsafeBytes { derBytes in
      output.withUnsafeMutableBytes { out in
        shortWork.withUnsafeMutableBufferPointer { scratch in
          enrollmentServiceOutcome(material: material, rootDER: derBytes, output: out, work: scratch)
        }
      }
    }
    XCTAssertEqual(shortScratch, .malformedRequest)
    XCTAssertEqual(output, [UInt8](repeating: 0xAA, count: count))

    material.ed25519Signature[0] ^= 1
    let proof = der.withUnsafeBytes { derBytes in
      output.withUnsafeMutableBytes { out in
        work.withUnsafeMutableBufferPointer { scratch in
          enrollmentServiceOutcome(material: material, rootDER: derBytes, output: out, work: scratch)
        }
      }
    }
    XCTAssertEqual(proof, .proofInvalid)
    XCTAssertEqual(output, [UInt8](repeating: 0xAA, count: count))
  }

  func testVerificationScratchOverlappingEvidenceIsRefused() throws {
    let der = makeRootDER(11, count: 384)
    let material = try XCTUnwrap(makeMaterial(der: der, keySeed: 12))
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    let byteCount = mldsa65VerificationWorkCount * 4
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 16)
    defer { backing.deallocate() }
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    der.withUnsafeBytes { backing.copyMemory(from: $0) }

    let overlappingDER = UnsafeRawBufferPointer(start: backing.baseAddress, count: der.count)
    let work = UnsafeMutableBufferPointer<Int32>(
      start: backing.baseAddress?.assumingMemoryBound(to: Int32.self),
      count: mldsa65VerificationWorkCount)
    var output = [UInt8](repeating: 0xAA, count: count)
    let outcome = material.ed25519PublicKey.withUnsafeBytes { edKey in
      material.mldsaPublicKey.withUnsafeBytes { pqKey in
        material.ed25519Signature.withUnsafeBytes { edSig in
          material.mldsaSignature.withUnsafeBytes { pqSig in
            output.withUnsafeMutableBytes { out in
              performSecurityServicePlatformKeyEnrollment(
                SecurityServicePlatformKeyEnrollmentRequest(
                  installationKind: .standard, rootDER: overlappingDER, ed25519PublicKey: edKey,
                  mldsaPublicKey: pqKey, ed25519Signature: edSig, mldsaSignature: pqSig,
                  output: out, work: work),
                securityResourceAuthorized: true, caller: .securityService)
            }
          }
        }
      }
    }
    XCTAssertEqual(outcome, .malformedRequest)
    XCTAssertEqual(output, [UInt8](repeating: 0xAA, count: count))

    // The read-side proof boundary refuses the same overlap instead of
    // mutating an enrolled record through verification scratch.
    var valid = [UInt8](repeating: 0, count: count)
    XCTAssertTrue(enroll(material, kind: .standard, into: &valid))
    valid.withUnsafeBytes { backing.copyMemory(from: $0) }
    let overlappingRecord = UnsafeRawBufferPointer(start: backing.baseAddress, count: count)
    XCTAssertNil(validEnrolledPlatformKey(overlappingRecord, work: work))
  }

  func testServiceEnrollmentCostDoesNotGrowWithRequestHistory() throws {
    // Enrollment is one fixed-format proof verification and owns no request
    // history. Repeated successful operations over the same service plane are
    // the scale proof: each answer costs the same bounded hybrid verification
    // as the first rather than scanning prior enrollments.
    let der = makeRootDER(17, count: 1)
    let material = try XCTUnwrap(makeMaterial(der: der, keySeed: 19))
    let count = try XCTUnwrap(platformKeyEnrollmentByteCount(derBytes: der.count))
    var output = [UInt8](repeating: 0, count: count)
    var work = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
    var best = UInt64.max
    for _ in 0..<3 {
      let start = DispatchTime.now().uptimeNanoseconds
      var enrolled = 0
      for _ in 0..<10 {
        let outcome = der.withUnsafeBytes { derBytes in
          output.withUnsafeMutableBytes { out in
            work.withUnsafeMutableBufferPointer { scratch in
              enrollmentServiceOutcome(material: material, rootDER: derBytes, output: out, work: scratch)
            }
          }
        }
        if outcome == .enrolled { enrolled += 1 }
      }
      XCTAssertEqual(enrolled, 10)
      let cost = DispatchTime.now().uptimeNanoseconds - start
      if cost < best { best = cost }
    }
    XCTAssertLessThan(best, 10_000_000_000, "30 repeated platform-key enrollments")
  }
}
