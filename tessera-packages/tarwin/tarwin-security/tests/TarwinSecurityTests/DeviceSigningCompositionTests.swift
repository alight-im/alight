import XCTest

@testable import TarwinSecurity

private final class DeviceCompositionFixture {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 8) {
    storage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
  }

  deinit { storage.deallocate() }
}

private final class DeviceObjectCompositionFixture {
  let keyStorage: UnsafeMutableBufferPointer<KeyringSlot>
  let referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  let objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>
  let ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>
  var keyring: KernelKeyring
  var objects: KernelKeyObjectTable

  init?(keyringCapacity: Int = 4, objectCapacity: Int = 4) {
    keyStorage = .allocate(capacity: keyringCapacity + 1)
    referenceStorage = .allocate(capacity: objectCapacity + 1)
    objectStorage = .allocate(capacity: objectCapacity + 1)
    ownerStorage = .allocate(capacity: keyringCapacity + 1)
    guard let keyring = KernelKeyring(storage: keyStorage),
      let objects = KernelKeyObjectTable(
        referenceStorage: referenceStorage, objectStorage: objectStorage,
        backendOwnerStorage: ownerStorage, keyringCapacity: keyringCapacity)
    else {
      keyStorage.deallocate()
      referenceStorage.deallocate()
      objectStorage.deallocate()
      ownerStorage.deallocate()
      return nil
    }
    self.keyring = keyring
    self.objects = objects
  }

  deinit {
    keyStorage.deallocate()
    referenceStorage.deallocate()
    objectStorage.deallocate()
    ownerStorage.deallocate()
  }

  func installDevicePairObjects(
    classical: UInt64, postQuantum: UInt64
  ) -> (classicalObject: UInt64, postQuantumObject: UInt64)? {
    let rights = KernelKeyRights.sign | KernelKeyRights.publicKey
    guard
      let classicalObject = objects.install(
        kind: .user, backendReference: classical,
        maximumTypeRights: rights, keyring: keyring),
      let postQuantumObject = objects.install(
        kind: .user, backendReference: postQuantum,
        maximumTypeRights: rights, keyring: keyring)
    else { return nil }
    return (classicalObject, postQuantumObject)
  }
}

private let compositionTrain = TarwinTrainVersion(year: 26, month: 11, week: 1)!
private let compositionDigest = Measurement256(w0: 0x11, w1: 0x22, w2: 0x33, w3: 0x44)

final class DeviceSigningCompositionTests: XCTestCase {
  private func generatedPair(_ fixture: DeviceCompositionFixture) -> DeviceSigningKeyPair {
    var byte: UInt8 = 0
    guard let pair = fixture.keyring.generateDeviceSigningKeys(fill: { output in
      byte &+= 1
      for index in 0..<output.count { output[index] = byte &+ UInt8(truncatingIfNeeded: index) }
      return true
    }) else {
      XCTFail("device key generation refused")
      return DeviceSigningKeyPair(classical: 1, postQuantum: 2)!
    }
    return pair
  }

  private func generatedObjectPair(
    _ fixture: DeviceObjectCompositionFixture
  ) -> DeviceSigningKeyPair {
    var byte: UInt8 = 0x40
    guard let pair = fixture.keyring.generateDeviceSigningKeys(fill: { output in
      byte &+= 1
      for index in 0..<output.count { output[index] = byte &+ UInt8(truncatingIfNeeded: index) }
      return true
    }) else {
      XCTFail("object device key generation refused")
      return DeviceSigningKeyPair(classical: 1, postQuantum: 2)!
    }
    return pair
  }

  func testGeneratedPairHasExactClassesAndPartialGenerationCleansUp() {
    let fixture = DeviceCompositionFixture()
    let pair = generatedPair(fixture)
    XCTAssertEqual(fixture.keyring.keyClass(of: pair.classical), .signing)
    XCTAssertEqual(fixture.keyring.keyClass(of: pair.postQuantum), .postQuantumSigning)
    XCTAssertTrue(fixture.keyring.usableDeviceSigningPair(pair))
    XCTAssertEqual(fixture.keyring.liveCount, 2)

    var draws = 0
    XCTAssertNil(
      fixture.keyring.generateDeviceSigningKeys(fill: { output in
        draws += 1
        if draws == 1 {
          for index in 0..<output.count { output[index] = 0xA5 }
          return true
        }
        return false
      }))
    XCTAssertEqual(fixture.keyring.liveCount, 2, "the failed second half must not leave the first")

    XCTAssertTrue(fixture.keyring.destroy(pair.postQuantum))
    XCTAssertFalse(fixture.keyring.usableDeviceSigningPair(pair))
    XCTAssertNil(
      fixture.keyring.deviceSigningPair(
        classical: pair.classical, postQuantum: pair.postQuantum))
  }

  func testCanonicalSealSigningAndVerificationRoundTrip() {
    let fixture = DeviceCompositionFixture()
    let pair = generatedPair(fixture)
    var transcript = [UInt8](repeating: 0, count: sealedCodeTranscriptByteCount)
    var signature = [UInt8](repeating: 0, count: deviceSignatureByteCount)
    var publicKey = [UInt8](repeating: 0, count: devicePublicKeyByteCount)
    var signingWork = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    var verifyWork = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
    let random = [UInt8](repeating: 0x42, count: 32)

    XCTAssertTrue(
      publicKey.withUnsafeMutableBytes { publicKey in
        signingWork.withUnsafeMutableBufferPointer {
          fixture.keyring.copyDevicePublicKey(
            classical: pair.classical, postQuantum: pair.postQuantum,
            into: publicKey, work: $0)
        }
      })
    random.withUnsafeBytes { random in
      transcript.withUnsafeMutableBytes { transcript in
        signature.withUnsafeMutableBytes { signature in
          signingWork.withUnsafeMutableBufferPointer { work in
            XCTAssertTrue(
              fixture.keyring.writeAndSignSealedCodeTranscript(
                kind: .dynamicTIR, architecture: .aarch64, train: compositionTrain,
                pageBytes: 16_384, pageCount: 4, digest: compositionDigest,
                pair: pair, random: random, transcript: transcript,
                signature: signature, work: work))
          }
        }
      }
    }
    XCTAssertEqual(Array(transcript.prefix(7)), Array("TWSEAL1".utf8))
    XCTAssertFalse(signature.allSatisfy { $0 == 0 })

    publicKey.withUnsafeBytes { publicKey in
      signature.withUnsafeBytes { signature in
        verifyWork.withUnsafeMutableBufferPointer { work in
          XCTAssertTrue(
            sealedCodeDeviceSignatureValid(
              kind: .dynamicTIR, architecture: .aarch64, train: compositionTrain,
              pageBytes: 16_384, pageCount: 4, digest: compositionDigest,
              publicKey: publicKey, signature: signature, work: work))
          XCTAssertFalse(
            sealedCodeDeviceSignatureValid(
              kind: .dynamicTIR, architecture: .aarch64, train: compositionTrain,
              pageBytes: 16_384, pageCount: 5, digest: compositionDigest,
              publicKey: publicKey, signature: signature, work: work))
          XCTAssertFalse(
            sealedCodeDeviceSignatureValid(
              kind: .shippedTIR, architecture: .aarch64, train: compositionTrain,
              pageBytes: 16_384, pageCount: 4, digest: compositionDigest,
              publicKey: publicKey, signature: signature, work: work))
        }
      }
    }
  }

  func testObjectFirstDeviceSigningRoundTripAndRightsRefusal() throws {
    let fixture = try XCTUnwrap(DeviceObjectCompositionFixture())
    let pair = generatedObjectPair(fixture)
    let objects = try XCTUnwrap(
      fixture.installDevicePairObjects(
        classical: pair.classical, postQuantum: pair.postQuantum))
    var transcript = [UInt8](repeating: 0, count: sealedCodeTranscriptByteCount)
    var signature = [UInt8](repeating: 0, count: deviceSignatureByteCount)
    var publicKey = [UInt8](repeating: 0x99, count: devicePublicKeyByteCount)
    var signingWork = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    var verifyWork = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
    let random = [UInt8](repeating: 0x42, count: 32)

    publicKey.withUnsafeMutableBytes { publicKey in
      signingWork.withUnsafeMutableBufferPointer { work in
        XCTAssertFalse(
          fixture.keyring.copyDeviceObjectPublicKey(
            objects: fixture.objects,
            classicalObjectReference: objects.classicalObject,
            classicalRights: KernelKeyRights.sign,
            postQuantumObjectReference: objects.postQuantumObject,
            postQuantumRights: KernelKeyRights.publicKey,
            into: publicKey, work: work))
      }
    }
    XCTAssertTrue(publicKey.allSatisfy { $0 == 0x99 })
    publicKey = [UInt8](repeating: 0, count: devicePublicKeyByteCount)

    publicKey.withUnsafeMutableBytes { publicKey in
      signingWork.withUnsafeMutableBufferPointer { work in
        XCTAssertTrue(
          fixture.keyring.copyDeviceObjectPublicKey(
            objects: fixture.objects,
            classicalObjectReference: objects.classicalObject,
            classicalRights: KernelKeyRights.publicKey,
            postQuantumObjectReference: objects.postQuantumObject,
            postQuantumRights: KernelKeyRights.publicKey,
            into: publicKey, work: work))
      }
    }
    random.withUnsafeBytes { random in
      transcript.withUnsafeMutableBytes { transcript in
        signature.withUnsafeMutableBytes { signature in
          signingWork.withUnsafeMutableBufferPointer { work in
            XCTAssertTrue(
              fixture.keyring.writeAndSignSealedCodeObjectTranscript(
                kind: .dynamicTIR, architecture: .aarch64, train: compositionTrain,
                pageBytes: 16_384, pageCount: 4, digest: compositionDigest,
                objects: fixture.objects,
                classicalObjectReference: objects.classicalObject,
                classicalRights: KernelKeyRights.sign,
                postQuantumObjectReference: objects.postQuantumObject,
                postQuantumRights: KernelKeyRights.sign,
                random: random, transcript: transcript,
                signature: signature, work: work))
          }
        }
      }
    }
    publicKey.withUnsafeBytes { publicKey in
      signature.withUnsafeBytes { signature in
        verifyWork.withUnsafeMutableBufferPointer { work in
          XCTAssertTrue(
            sealedCodeDeviceSignatureValid(
              kind: .dynamicTIR, architecture: .aarch64, train: compositionTrain,
              pageBytes: 16_384, pageCount: 4, digest: compositionDigest,
              publicKey: publicKey, signature: signature, work: work))
        }
      }
    }

    transcript = [UInt8](repeating: 0xc1, count: sealedCodeTranscriptByteCount)
    signature = [UInt8](repeating: 0xc2, count: deviceSignatureByteCount)
    random.withUnsafeBytes { random in
      transcript.withUnsafeMutableBytes { transcript in
        signature.withUnsafeMutableBytes { signature in
          signingWork.withUnsafeMutableBufferPointer { work in
            XCTAssertFalse(
              fixture.keyring.writeAndSignSealedCodeObjectTranscript(
                kind: .dynamicTIR, architecture: .aarch64, train: compositionTrain,
                pageBytes: 16_384, pageCount: 4, digest: compositionDigest,
                objects: fixture.objects,
                classicalObjectReference: objects.classicalObject,
                classicalRights: KernelKeyRights.publicKey,
                postQuantumObjectReference: objects.postQuantumObject,
                postQuantumRights: KernelKeyRights.sign,
                random: random, transcript: transcript,
                signature: signature, work: work))
          }
        }
      }
    }
    XCTAssertTrue(transcript.allSatisfy { $0 == 0xc1 })
    XCTAssertTrue(signature.allSatisfy { $0 == 0xc2 })

    XCTAssertEqual(
      fixture.objects.retire(objects.postQuantumObject, keyring: &fixture.keyring)?.complete,
      true)
    random.withUnsafeBytes { random in
      transcript.withUnsafeMutableBytes { transcript in
        signature.withUnsafeMutableBytes { signature in
          signingWork.withUnsafeMutableBufferPointer { work in
            XCTAssertFalse(
              fixture.keyring.writeAndSignSealedCodeObjectTranscript(
                kind: .dynamicTIR, architecture: .aarch64, train: compositionTrain,
                pageBytes: 16_384, pageCount: 4, digest: compositionDigest,
                objects: fixture.objects,
                classicalObjectReference: objects.classicalObject,
                classicalRights: KernelKeyRights.sign,
                postQuantumObjectReference: objects.postQuantumObject,
                postQuantumRights: KernelKeyRights.sign,
                random: random, transcript: transcript,
                signature: signature, work: work))
          }
        }
      }
    }
    XCTAssertTrue(transcript.allSatisfy { $0 == 0xc1 })
    XCTAssertTrue(signature.allSatisfy { $0 == 0xc2 })
  }

  func testSigningRefusalWritesNeitherTranscriptNorSignature() {
    let fixture = DeviceCompositionFixture()
    let pair = generatedPair(fixture)
    XCTAssertTrue(fixture.keyring.destroy(pair.postQuantum))
    var transcript = [UInt8](repeating: 0xC1, count: sealedCodeTranscriptByteCount)
    var signature = [UInt8](repeating: 0xC2, count: deviceSignatureByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let random = [UInt8](repeating: 1, count: 32)
    random.withUnsafeBytes { random in
      transcript.withUnsafeMutableBytes { transcript in
        signature.withUnsafeMutableBytes { signature in
          work.withUnsafeMutableBufferPointer { work in
            XCTAssertFalse(
              fixture.keyring.writeAndSignSealedCodeTranscript(
                kind: .dynamicTIR, architecture: .x64, train: compositionTrain,
                pageBytes: 4096, pageCount: 1, digest: compositionDigest,
                pair: pair, random: random, transcript: transcript,
                signature: signature, work: work))
          }
        }
      }
    }
    XCTAssertTrue(transcript.allSatisfy { $0 == 0xC1 })
    XCTAssertTrue(signature.allSatisfy { $0 == 0xC2 })
  }

  func testOverlappingTranscriptAndSignatureRefusesBeforeWriting() {
    let fixture = DeviceCompositionFixture()
    let pair = generatedPair(fixture)
    var bytes = [UInt8](repeating: 0x77, count: deviceSignatureByteCount + 32)
    var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let random = [UInt8](repeating: 2, count: 32)
    let before = bytes
    random.withUnsafeBytes { random in
      bytes.withUnsafeMutableBytes { storage in
        let transcript = UnsafeMutableRawBufferPointer(rebasing: storage[0..<64])
        let signature = UnsafeMutableRawBufferPointer(rebasing: storage[32...])
        work.withUnsafeMutableBufferPointer { work in
          XCTAssertFalse(
            fixture.keyring.writeAndSignSealedCodeTranscript(
              kind: .dynamicTIR, architecture: .rv64, train: compositionTrain,
              pageBytes: 4096, pageCount: 2, digest: compositionDigest,
              pair: pair, random: random, transcript: transcript,
              signature: signature, work: work))
        }
      }
    }
    XCTAssertEqual(bytes, before)
  }

  func testEndToEndProducerFeedsSealedCodeVerification() {
    let fixture = DeviceCompositionFixture()
    let pair = generatedPair(fixture)
    var transcript = [UInt8](repeating: 0, count: sealedCodeTranscriptByteCount)
    var signature = [UInt8](repeating: 0, count: deviceSignatureByteCount)
    var publicKey = [UInt8](repeating: 0, count: devicePublicKeyByteCount)
    var signingWork = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    var verifyWork = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
    let random = [UInt8](repeating: 0x99, count: 32)
    random.withUnsafeBytes { random in
      transcript.withUnsafeMutableBytes { transcript in
        signature.withUnsafeMutableBytes { signature in
          signingWork.withUnsafeMutableBufferPointer { work in
            XCTAssertTrue(
              fixture.keyring.writeAndSignSealedCodeTranscript(
                kind: .shippedTIR, architecture: .x64, train: compositionTrain,
                pageBytes: 4096, pageCount: 8, digest: compositionDigest,
                pair: pair, random: random, transcript: transcript,
                signature: signature, work: work))
          }
        }
      }
    }
    publicKey.withUnsafeMutableBytes { publicKey in
      signingWork.withUnsafeMutableBufferPointer {
        XCTAssertTrue(
          fixture.keyring.copyDevicePublicKey(
            classical: pair.classical, postQuantum: pair.postQuantum,
            into: publicKey, work: $0))
      }
    }
    publicKey.withUnsafeBytes { publicKey in
      signature.withUnsafeBytes { signature in
        verifyWork.withUnsafeMutableBufferPointer { work in
          XCTAssertTrue(
            sealedCodeDeviceSignatureValid(
              kind: .shippedTIR, architecture: .x64, train: compositionTrain,
              pageBytes: 4096, pageCount: 8, digest: compositionDigest,
              publicKey: publicKey, signature: signature, work: work))
        }
      }
    }
  }

  func testSealedCodeObjectConsumesCanonicalDeviceSignatureEvidence() {
    let fixture = DeviceCompositionFixture()
    let pair = generatedPair(fixture)
    var transcript = [UInt8](repeating: 0, count: sealedCodeTranscriptByteCount)
    var signature = [UInt8](repeating: 0, count: deviceSignatureByteCount)
    var publicKey = [UInt8](repeating: 0, count: devicePublicKeyByteCount)
    var signingWork = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    var verifyWork = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
    let random = [UInt8](repeating: 0x31, count: 32)

    publicKey.withUnsafeMutableBytes { publicKey in
      signingWork.withUnsafeMutableBufferPointer {
        XCTAssertTrue(
          fixture.keyring.copyDevicePublicKey(
            classical: pair.classical, postQuantum: pair.postQuantum,
            into: publicKey, work: $0))
      }
    }
    random.withUnsafeBytes { random in
      transcript.withUnsafeMutableBytes { transcript in
        signature.withUnsafeMutableBytes { signature in
          signingWork.withUnsafeMutableBufferPointer { work in
            XCTAssertTrue(
              fixture.keyring.writeAndSignSealedCodeTranscript(
                kind: .shippedTIR, architecture: .x64, train: compositionTrain,
                pageBytes: 4096, pageCount: 8, digest: compositionDigest,
                pair: pair, random: random, transcript: transcript,
                signature: signature, work: work))
          }
        }
      }
    }

    publicKey.withUnsafeBytes { publicKey in
      signature.withUnsafeBytes { signature in
        verifyWork.withUnsafeMutableBufferPointer { work in
          var goodRole = CompileServiceRole()
          XCTAssertEqual(
            goodRole.assign(
              process: 7, launchAuthority: true, signer: .release, systemProfile: true,
              certifiedInstallation: true, signerRevoked: false), .assigned)
          let goodProof = goodRole.proof(for: 7)!
          var goodObject = SealedCodeObject(
            id: 1, kind: .shippedTIR, architecture: .x64, pageCount: 8,
            creator: goodProof, role: goodRole)!
          XCTAssertEqual(goodObject.freeze(by: goodProof, role: goodRole), .frozen)
          XCTAssertEqual(
            goodObject.sealWithDeviceSignature(
              by: goodProof, role: goodRole, train: compositionTrain,
              digest: compositionDigest, publicKey: publicKey,
              signature: signature, work: work), .sealed)

          var brokenBytes = Array(signature)
          brokenBytes[64 + 40] ^= 1
          brokenBytes.withUnsafeBytes { broken in
            var badRole = CompileServiceRole()
            XCTAssertEqual(
              badRole.assign(
                process: 7, launchAuthority: true, signer: .release, systemProfile: true,
                certifiedInstallation: true, signerRevoked: false), .assigned)
            let badProof = badRole.proof(for: 7)!
            var badObject = SealedCodeObject(
              id: 1, kind: .shippedTIR, architecture: .x64, pageCount: 8,
              creator: badProof, role: badRole)!
            XCTAssertEqual(badObject.freeze(by: badProof, role: badRole), .frozen)
            XCTAssertEqual(
              badObject.sealWithDeviceSignature(
                by: badProof, role: badRole, train: compositionTrain,
                digest: compositionDigest, publicKey: publicKey,
                signature: broken, work: work), .signatureInvalid)
            XCTAssertNotEqual(badObject.state, .sealed)
          }
        }
      }
    }
  }
}
