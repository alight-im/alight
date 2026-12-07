import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

private final class KeyOperationServiceFixture {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 12) {
    storage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
  }

  deinit { storage.deallocate() }

  func install(_ bytes: [UInt8], _ keyClass: KeyringKeyClass) -> UInt64? {
    var copy = bytes
    return copy.withUnsafeMutableBytes { keyring.install(material: $0, as: keyClass) }
  }

  func capability(_ reference: UInt64, _ typeRights: UInt64) -> KernelKeyObjectCapability {
    KernelKeyObjectCapability(reference: reference, rights: typeRights)
  }
}

private final class KeyOperationRandom {
  var byte: UInt8 = 0
  var calls = 0
  let failing: Bool

  init(failing: Bool = false) { self.failing = failing }

  func fill(_ bytes: UnsafeMutableRawBufferPointer) -> Bool {
    calls += 1
    guard !failing else { return false }
    for index in 0..<bytes.count {
      byte &+= 1
      bytes[index] = byte
    }
    return true
  }
}

private func serviceOperation(
  keyring: borrowing KernelKeyring,
  operation: SecurityServiceKeyOperation,
  key: KernelKeyObjectCapability,
  input: UnsafeRawBufferPointer,
  context: UnsafeRawBufferPointer,
  output: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>? = nil,
  securityResourceAuthorized: Bool = true,
  caller: SecurityOperationCaller = .securityService,
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceKeyOperationFailure? {
  performSecurityServiceKeyOperation(
    keyring: keyring,
    request: SecurityServiceKeyOperationRequest(
      operation: operation, key: key, input: input, context: context,
      output: output, work: work),
    securityResourceAuthorized: securityResourceAuthorized,
    caller: caller,
    random: random)
}

private func emptyBytes() -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(start: nil, count: 0)
}

final class KeyOperationServiceTests: XCTestCase {
  private let authBytes = [UInt8](0..<32)
  private let signingBytes = [UInt8](32..<64)
  private let postQuantumBytes = [UInt8](64..<96)
  private let sealingBytes = [UInt8](96..<128)

  func testAuthenticationMatchesDirectKeyringOperation() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(authBytes, .authentication)!
    let capability = fixture.capability(key, KernelKeyRights.authenticate)
    let message = [UInt8](repeating: 7, count: 131)
    var direct = [UInt8](repeating: 0, count: 32)
    var service = [UInt8](repeating: 0xaa, count: 32)
    let random = KeyOperationRandom()

    let directDone = message.withUnsafeBytes { message in
      direct.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: key, into: $0) }
    }
    let failure = message.withUnsafeBytes { message in
      service.withUnsafeMutableBytes {
        serviceOperation(
          keyring: fixture.keyring, operation: .authenticate, key: capability,
          input: message, context: emptyBytes(), output: $0, random: random.fill)
      }
    }
    XCTAssertTrue(directDone)
    XCTAssertNil(failure)
    XCTAssertEqual(service, direct)
    XCTAssertEqual(random.calls, 0, "HMAC consumes no machine randomness")
  }

  func testAuthenticationVerificationServiceAcceptsMatchingTagWithoutRandomness() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(authBytes, .authentication)!
    let capability = fixture.capability(key, KernelKeyRights.authenticate)
    let message = [UInt8](repeating: 7, count: 131)
    var tag = [UInt8](repeating: 0, count: 32)
    var verdict = [UInt8(0xff)]
    let random = KeyOperationRandom(failing: true)
    let tagged = message.withUnsafeBytes { message in
      tag.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: key, into: $0) }
    }
    let failure = message.withUnsafeBytes { message in
      tag.withUnsafeBytes { tag in
        verdict.withUnsafeMutableBytes {
          serviceOperation(
            keyring: fixture.keyring, operation: .verifyAuthentication, key: capability,
            input: message, context: tag, output: $0, random: random.fill)
        }
      }
    }
    XCTAssertTrue(tagged && failure == nil && verdict == [1] && random.calls == 0)
  }

  func testAuthenticationVerificationServiceWritesZeroForWrongTag() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(authBytes, .authentication)!
    let capability = fixture.capability(key, KernelKeyRights.authenticate)
    let message = [UInt8](repeating: 7, count: 131)
    var tag = [UInt8](repeating: 0, count: 32)
    var verdict = [UInt8(0xff)]
    let random = KeyOperationRandom(failing: true)
    _ = message.withUnsafeBytes { message in
      tag.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: key, into: $0) }
    }
    tag[0] ^= 0x80
    let failure = message.withUnsafeBytes { message in
      tag.withUnsafeBytes { tag in
        verdict.withUnsafeMutableBytes {
          serviceOperation(
            keyring: fixture.keyring, operation: .verifyAuthentication, key: capability,
            input: message, context: tag, output: $0, random: random.fill)
        }
      }
    }
    XCTAssertTrue(failure == nil && verdict == [0] && random.calls == 0)
  }

  func testAuthenticationVerificationRequiresExactTagAndVerdictShape() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(authBytes, .authentication)!
    let capability = fixture.capability(key, KernelKeyRights.authenticate)
    let message: [UInt8] = [1, 2, 3]
    let shortTag = [UInt8](repeating: 0, count: 31)
    var output = [UInt8(0xff)]
    let random = KeyOperationRandom()
    let failure = message.withUnsafeBytes { message in
      shortTag.withUnsafeBytes { tag in
        output.withUnsafeMutableBytes {
          serviceOperation(
            keyring: fixture.keyring, operation: .verifyAuthentication, key: capability,
            input: message, context: tag, output: $0, random: random.fill)
        }
      }
    }
    XCTAssertTrue(failure == .malformedRequest && output == [0xff] && random.calls == 0)
  }

  func testAuthenticationVerificationRefusesOutputOverlappingTagBeforeWriting() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(authBytes, .authentication)!
    let capability = fixture.capability(key, KernelKeyRights.authenticate)
    let random = KeyOperationRandom()
    var bytes = [UInt8](repeating: 0x5a, count: 64)
    let original = bytes
    let failure = bytes.withUnsafeMutableBytes { storage in
      let message = UnsafeRawBufferPointer(rebasing: storage[0..<8])
      let tag = UnsafeRawBufferPointer(rebasing: storage[16..<48])
      let verdict = UnsafeMutableRawBufferPointer(rebasing: storage[47..<48])
      return serviceOperation(
        keyring: fixture.keyring, operation: .verifyAuthentication, key: capability,
        input: message, context: tag, output: verdict, random: random.fill)
    }
    XCTAssertTrue(failure == .malformedRequest && bytes == original && random.calls == 0)
  }

  func testEd25519SigningAndPublicKeyMatchDirectOperations() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(signingBytes, .signing)!
    let capability = fixture.capability(
      key, KernelKeyRights.sign | KernelKeyRights.publicKey)
    let message: [UInt8] = [9, 1, 2, 3, 5, 8]
    var directSignature = [UInt8](repeating: 0, count: 64)
    var serviceSignature = [UInt8](repeating: 0, count: 64)
    var directPublic = [UInt8](repeating: 0, count: 32)
    var servicePublic = [UInt8](repeating: 0, count: 32)
    let random = KeyOperationRandom()

    XCTAssertTrue(
      message.withUnsafeBytes { message in
        directSignature.withUnsafeMutableBytes {
          fixture.keyring.sign(message, with: key, into: $0)
        }
      })
    XCTAssertTrue(
      directPublic.withUnsafeMutableBytes { fixture.keyring.copyPublicKey(of: key, into: $0) })

    let signFailure = message.withUnsafeBytes { message in
      serviceSignature.withUnsafeMutableBytes {
        serviceOperation(
          keyring: fixture.keyring, operation: .signEd25519, key: capability,
          input: message, context: emptyBytes(), output: $0, random: random.fill)
      }
    }
    XCTAssertNil(signFailure)
    XCTAssertEqual(serviceSignature, directSignature)

    let publicFailure = servicePublic.withUnsafeMutableBytes {
      serviceOperation(
        keyring: fixture.keyring, operation: .copyEd25519PublicKey, key: capability,
        input: emptyBytes(), context: emptyBytes(), output: $0, random: random.fill)
    }
    XCTAssertNil(publicFailure)
    XCTAssertEqual(servicePublic, directPublic)
    XCTAssertEqual(random.calls, 0)
  }

  func testMLDSASigningUsesInternalRandomnessAndMatchesDirectOperation() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(postQuantumBytes, .postQuantumSigning)!
    let capability = fixture.capability(
      key, KernelKeyRights.sign | KernelKeyRights.publicKey)
    let random = KeyOperationRandom()
    let message: [UInt8] = [4, 5, 6, 7]
    let context: [UInt8] = [1, 9]
    var serviceSignature = [UInt8](repeating: 0, count: mldsa65SignatureByteCount)
    var directSignature = [UInt8](repeating: 0, count: mldsa65SignatureByteCount)
    let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: mldsa65SeedSigningWorkCount)
    defer { work.deallocate() }
    work.initialize(repeating: 0)

    let randomBytes = [UInt8](1...32)
    let directDone = message.withUnsafeBytes { message in
      context.withUnsafeBytes { context in
        randomBytes.withUnsafeBytes { randomBytes in
          directSignature.withUnsafeMutableBytes {
            fixture.keyring.signPostQuantum(
              message, context: context, with: key, random: randomBytes,
              into: $0, work: work)
          }
        }
      }
    }
    XCTAssertTrue(directDone)

    let failure = message.withUnsafeBytes { message in
      context.withUnsafeBytes { context in
        serviceSignature.withUnsafeMutableBytes {
          serviceOperation(
            keyring: fixture.keyring, operation: .signMLDSA65, key: capability,
            input: message, context: context, output: $0, work: work,
            random: random.fill)
        }
      }
    }
    XCTAssertNil(failure)
    XCTAssertEqual(random.calls, 1)
    XCTAssertEqual(serviceSignature, directSignature)
  }

  func testMLDSAPublicKeyMatchesDirectOperation() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(postQuantumBytes, .postQuantumSigning)!
    let capability = fixture.capability(key, KernelKeyRights.publicKey)
    var direct = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    var service = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: mldsa65SigningWorkCount)
    defer { work.deallocate() }
    work.initialize(repeating: 0)
    let random = KeyOperationRandom()

    XCTAssertTrue(
      direct.withUnsafeMutableBytes {
        fixture.keyring.copyPostQuantumPublicKey(of: key, into: $0, work: work)
      })
    let failure = service.withUnsafeMutableBytes {
      serviceOperation(
        keyring: fixture.keyring, operation: .copyMLDSA65PublicKey, key: capability,
        input: emptyBytes(), context: emptyBytes(), output: $0, work: work,
        random: random.fill)
    }
    XCTAssertNil(failure)
    XCTAssertEqual(service, direct)
    XCTAssertEqual(random.calls, 0)
  }

  func testMLDSARightsFailureConsumesNoRandomnessAndWritesNothing() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(postQuantumBytes, .postQuantumSigning)!
    let capability = fixture.capability(key, KernelKeyRights.publicKey)
    let random = KeyOperationRandom()
    let message: [UInt8] = [1]
    var signature = [UInt8](repeating: 0xcc, count: mldsa65SignatureByteCount)
    let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: mldsa65SeedSigningWorkCount)
    defer { work.deallocate() }
    work.initialize(repeating: 0)

    let failure = message.withUnsafeBytes { message in
      signature.withUnsafeMutableBytes {
        serviceOperation(
          keyring: fixture.keyring, operation: .signMLDSA65, key: capability,
          input: message, context: emptyBytes(), output: $0, work: work,
          random: random.fill)
      }
    }
    XCTAssertEqual(failure, .insufficientRights)
    XCTAssertEqual(random.calls, 0)
    XCTAssertEqual(signature, [UInt8](repeating: 0xcc, count: signature.count))
  }

  func testMLDSARandomFailureIsDistinctAndWritesNothing() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(postQuantumBytes, .postQuantumSigning)!
    let capability = fixture.capability(key, KernelKeyRights.sign)
    let random = KeyOperationRandom(failing: true)
    let message: [UInt8] = [1]
    var signature = [UInt8](repeating: 0x77, count: mldsa65SignatureByteCount)
    let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: mldsa65SeedSigningWorkCount)
    defer { work.deallocate() }
    work.initialize(repeating: 0)

    let failure = message.withUnsafeBytes { message in
      signature.withUnsafeMutableBytes {
        serviceOperation(
          keyring: fixture.keyring, operation: .signMLDSA65, key: capability,
          input: message, context: emptyBytes(), output: $0, work: work,
          random: random.fill)
      }
    }
    XCTAssertEqual(failure, .randomUnavailable)
    XCTAssertEqual(random.calls, 1)
    XCTAssertEqual(signature, [UInt8](repeating: 0x77, count: signature.count))
  }

  func testSealUsesServiceNonceAndOpenRoundTrips() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(sealingBytes, .sealing)!
    let capability = fixture.capability(key, KernelKeyRights.seal | KernelKeyRights.open)
    let plaintext: [UInt8] = [10, 11, 12, 13]
    let context: [UInt8] = [8, 8]
    let total = sealedStorageByteCount(payloadBytes: plaintext.count, contextBytes: context.count)!
    var serviceSealed = [UInt8](repeating: 0, count: total)
    var directSealed = [UInt8](repeating: 0, count: total)
    let random = KeyOperationRandom()

    let sealFailure = plaintext.withUnsafeBytes { plaintext in
      context.withUnsafeBytes { context in
        serviceSealed.withUnsafeMutableBytes {
          serviceOperation(
            keyring: fixture.keyring, operation: .seal, key: capability,
            input: plaintext, context: context, output: $0, random: random.fill)
        }
      }
    }
    XCTAssertNil(sealFailure)
    XCTAssertEqual(random.calls, 1)
    XCTAssertEqual(Array(serviceSealed[20..<36]), [UInt8](1...16))

    let nonce = [UInt8](1...16)
    let directDone = plaintext.withUnsafeBytes { plaintext in
      context.withUnsafeBytes { context in
        nonce.withUnsafeBytes { nonce in
          directSealed.withUnsafeMutableBytes {
            sealStorage(
              keyring: fixture.keyring, key: key, context: context,
              plaintext: plaintext, nonce: nonce, into: $0)
          }
        }
      }
    }
    XCTAssertTrue(directDone)
    XCTAssertEqual(serviceSealed, directSealed)

    var opened = [UInt8](repeating: 0, count: plaintext.count)
    let openFailure = serviceSealed.withUnsafeBytes { sealed in
      context.withUnsafeBytes { context in
        opened.withUnsafeMutableBytes {
          serviceOperation(
            keyring: fixture.keyring, operation: .open, key: capability,
            input: sealed, context: context, output: $0, random: random.fill)
        }
      }
    }
    XCTAssertNil(openFailure)
    XCTAssertEqual(opened, plaintext)
  }

  func testSealRefusalConsumesNoRandomnessAndRandomFailureIsDistinct() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(sealingBytes, .sealing)!
    let noSeal = fixture.capability(key, KernelKeyRights.open)
    let plaintext: [UInt8] = [1]
    let context: [UInt8] = [2]
    let total = sealedStorageByteCount(payloadBytes: plaintext.count, contextBytes: context.count)!
    var sealed = [UInt8](repeating: 0x99, count: total)
    let random = KeyOperationRandom()

    let failure = plaintext.withUnsafeBytes { plaintext in
      context.withUnsafeBytes { context in
        sealed.withUnsafeMutableBytes {
          serviceOperation(
            keyring: fixture.keyring, operation: .seal, key: noSeal,
            input: plaintext, context: context, output: $0, random: random.fill)
        }
      }
    }
    XCTAssertEqual(failure, .insufficientRights)
    XCTAssertEqual(random.calls, 0)
    XCTAssertEqual(sealed, [UInt8](repeating: 0x99, count: total))

    let capability = fixture.capability(key, KernelKeyRights.seal)
    let failingRandom = KeyOperationRandom(failing: true)
    let randomFailure = plaintext.withUnsafeBytes { plaintext in
      context.withUnsafeBytes { context in
        sealed.withUnsafeMutableBytes {
          serviceOperation(
            keyring: fixture.keyring, operation: .seal, key: capability,
            input: plaintext, context: context, output: $0, random: failingRandom.fill)
        }
      }
    }
    XCTAssertEqual(randomFailure, .randomUnavailable)
    XCTAssertEqual(failingRandom.calls, 1)
    XCTAssertEqual(sealed, [UInt8](repeating: 0x99, count: total))
  }

  func testOpenWithWrongContextWritesNothing() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(sealingBytes, .sealing)!
    let capability = fixture.capability(key, KernelKeyRights.seal | KernelKeyRights.open)
    let plaintext: [UInt8] = [3, 4]
    let context: [UInt8] = [5]
    let wrong: [UInt8] = [6]
    let total = sealedStorageByteCount(payloadBytes: plaintext.count, contextBytes: context.count)!
    var sealed = [UInt8](repeating: 0, count: total)
    let random = KeyOperationRandom()
    XCTAssertNil(
      plaintext.withUnsafeBytes { plaintext in
        context.withUnsafeBytes { context in
          sealed.withUnsafeMutableBytes {
            serviceOperation(
              keyring: fixture.keyring, operation: .seal, key: capability,
              input: plaintext, context: context, output: $0, random: random.fill)
          }
        }
      })

    var opened = [UInt8](repeating: 0x5a, count: plaintext.count)
    let failure = sealed.withUnsafeBytes { sealed in
      wrong.withUnsafeBytes { wrong in
        opened.withUnsafeMutableBytes {
          serviceOperation(
            keyring: fixture.keyring, operation: .open, key: capability,
            input: sealed, context: wrong, output: $0, random: random.fill)
        }
      }
    }
    XCTAssertEqual(failure, .operationFailed)
    XCTAssertEqual(opened, [UInt8](repeating: 0x5a, count: opened.count))
  }

  func testServiceAuthorityIsRequiredBeforeShapeOrRandomness() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(sealingBytes, .sealing)!
    let capability = fixture.capability(key, KernelKeyRights.seal)
    let plaintext: [UInt8] = [1]
    let context: [UInt8] = [2]
    let total = sealedStorageByteCount(payloadBytes: plaintext.count, contextBytes: context.count)!
    var sealed = [UInt8](repeating: 0x99, count: total)
    let random = KeyOperationRandom()

    func attempt(
      securityResourceAuthorized: Bool, caller: SecurityOperationCaller
    ) -> SecurityServiceKeyOperationFailure? {
      plaintext.withUnsafeBytes { plaintext in
        context.withUnsafeBytes { context in
          sealed.withUnsafeMutableBytes {
            serviceOperation(
              keyring: fixture.keyring, operation: .seal, key: capability,
              input: plaintext, context: context, output: $0,
              securityResourceAuthorized: securityResourceAuthorized,
              caller: caller, random: random.fill)
          }
        }
      }
    }

    XCTAssertEqual(attempt(securityResourceAuthorized: true, caller: .application), .applicationCaller)
    XCTAssertEqual(attempt(securityResourceAuthorized: false, caller: .securityService), .missingSecurityResource)
    XCTAssertEqual(attempt(securityResourceAuthorized: true, caller: .otherSystemService), .wrongService)
    XCTAssertEqual(random.calls, 0)
    XCTAssertEqual(sealed, [UInt8](repeating: 0x99, count: sealed.count))
  }

  func testMalformedShapeAndOverlapRefuseBeforeWriting() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(authBytes, .authentication)!
    let capability = fixture.capability(key, KernelKeyRights.authenticate)
    let random = KeyOperationRandom()
    let message: [UInt8] = [1, 2]
    var tag = [UInt8](repeating: 0xa5, count: 32)
    let context: [UInt8] = [9]

    let contextFailure = message.withUnsafeBytes { message in
      context.withUnsafeBytes { context in
        tag.withUnsafeMutableBytes {
          serviceOperation(
            keyring: fixture.keyring, operation: .authenticate, key: capability,
            input: message, context: context, output: $0, random: random.fill)
        }
      }
    }
    XCTAssertEqual(contextFailure, .malformedRequest)
    XCTAssertEqual(tag, [UInt8](repeating: 0xa5, count: tag.count))

    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0x33)
    let input = UnsafeRawBufferPointer(start: memory.baseAddress, count: 32)
    let overlappedOutput = UnsafeMutableRawBufferPointer(
      start: memory.baseAddress!.advanced(by: 16), count: 32)
    let overlapFailure = serviceOperation(
      keyring: fixture.keyring, operation: .authenticate, key: capability,
      input: input, context: emptyBytes(), output: overlappedOutput,
      random: random.fill)
    XCTAssertEqual(overlapFailure, .malformedRequest)
    XCTAssertEqual(Array(memory), [UInt8](repeating: 0x33, count: 64))

    let touchingOutput = UnsafeMutableRawBufferPointer(
      start: memory.baseAddress!.advanced(by: 32), count: 32)
    let touchingFailure = serviceOperation(
      keyring: fixture.keyring, operation: .authenticate, key: capability,
      input: input, context: emptyBytes(), output: touchingOutput,
      random: random.fill)
    XCTAssertNil(touchingFailure, "end-to-start intervals remain valid")
  }

  func testUnusedInputAndWorkAreMalformed() {
    let fixture = KeyOperationServiceFixture()
    let key = fixture.install(signingBytes, .signing)!
    let capability = fixture.capability(key, KernelKeyRights.publicKey)
    let random = KeyOperationRandom()
    let input: [UInt8] = [1]
    var output = [UInt8](repeating: 0x44, count: 32)
    let failure = input.withUnsafeBytes { input in
      output.withUnsafeMutableBytes {
        serviceOperation(
          keyring: fixture.keyring, operation: .copyEd25519PublicKey, key: capability,
          input: input, context: emptyBytes(), output: $0, random: random.fill)
      }
    }
    XCTAssertEqual(failure, .malformedRequest)
    XCTAssertEqual(output, [UInt8](repeating: 0x44, count: output.count))

    let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 1)
    defer { work.deallocate() }
    work.initialize(repeating: 0)
    let message: [UInt8] = [1]
    var tag = [UInt8](repeating: 0x44, count: 32)
    let auth = fixture.install(authBytes, .authentication)!
    let authCapability = fixture.capability(auth, KernelKeyRights.authenticate)
    let workFailure = message.withUnsafeBytes { message in
      tag.withUnsafeMutableBytes {
        serviceOperation(
          keyring: fixture.keyring, operation: .authenticate, key: authCapability,
          input: message, context: emptyBytes(), output: $0, work: work,
          random: random.fill)
      }
    }
    XCTAssertEqual(workFailure, .malformedRequest)
    XCTAssertEqual(tag, [UInt8](repeating: 0x44, count: tag.count))
    XCTAssertEqual(random.calls, 0)
  }

  func testStaleCapabilityCannotUseReplacementKey() {
    let fixture = KeyOperationServiceFixture()
    let first = fixture.install(authBytes, .authentication)!
    let stale = fixture.capability(first, KernelKeyRights.authenticate)
    XCTAssertTrue(fixture.keyring.destroy(first))
    let replacement = fixture.install(signingBytes, .authentication)!
    XCTAssertEqual(replacement & 0xffff_ffff, first & 0xffff_ffff)
    let message: [UInt8] = [1]
    var tag = [UInt8](repeating: 0x66, count: 32)
    let random = KeyOperationRandom()

    let failure = message.withUnsafeBytes { message in
      tag.withUnsafeMutableBytes {
        serviceOperation(
          keyring: fixture.keyring, operation: .authenticate, key: stale,
          input: message, context: emptyBytes(), output: $0, random: random.fill)
      }
    }
    XCTAssertEqual(failure, .noSuchKey)
    XCTAssertEqual(tag, [UInt8](repeating: 0x66, count: tag.count))
  }
}

private func serviceBestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<repetitions {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let cost = DispatchTime.now().uptimeNanoseconds - start
    if cost < best { best = cost }
  }
  return best
}

final class KeyOperationServiceScaleTests: XCTestCase {
  /// Service dispatch resolves each generation-checked reference directly.
  /// The repeated request uses a live authentication key but omits the
  /// authenticate right, so it measures canonical shape and capability
  /// admission without charging the fixed HMAC payload to dispatcher scale.
  func testDispatcherDoesNotScanLiveKeys() {
    let capacity = 4095
    let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: capacity + 1)
    defer { storage.deallocate() }
    guard var keyring = KernelKeyring(storage: storage) else {
      return XCTFail("scale keyring rejected")
    }
    var reference: UInt64 = 0
    for index in 0..<capacity {
      var material = [UInt8](repeating: 0, count: 32)
      material[0] = UInt8(truncatingIfNeeded: index)
      reference = material.withUnsafeMutableBytes {
        keyring.install(material: $0, as: .authentication)
      } ?? 0
      XCTAssertNotEqual(reference, 0)
    }
    let capability = KernelKeyObjectCapability(reference: reference, rights: 0)
    let message = [UInt8](repeating: 3, count: 64)
    var tag = [UInt8](repeating: 0, count: 32)
    let random = KeyOperationRandom()
    let best = serviceBestOf(3) {
      for _ in 0..<10_000 {
        let failure = message.withUnsafeBytes { message in
          tag.withUnsafeMutableBytes {
            serviceOperation(
              keyring: keyring, operation: .authenticate, key: capability,
              input: message, context: emptyBytes(), output: $0, random: random.fill)
          }
        }
        XCTAssertEqual(failure, .insufficientRights)
      }
    }
    XCTAssertLessThan(best, 1_000_000_000, "10k service key admissions at 4095 keys")
  }
}
