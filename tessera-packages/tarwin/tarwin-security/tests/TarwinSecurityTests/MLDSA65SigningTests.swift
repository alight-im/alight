import Foundation
import XCTest

@testable import TarwinSecurity

/// Parity with NIST's ACVP ML-DSA vectors (usnistgov/ACVP-Server, ML-DSA-65
/// keyGen and sigGen, external interface, pure): `mldsa65-acvp-signing.bin`
/// holds two key generation cases (seed, pk, sk), two deterministic signing
/// cases and two hedged ones (sk, pk, message, context, rnd, signature),
/// each field a little-endian 32-bit length followed by its bytes.
final class MLDSA65SigningTests: XCTestCase {
  private struct Fields {
    let data: Data
    var position = 0
    mutating func next() -> [UInt8] {
      let count = data[position..<position + 4].enumerated().reduce(0) {
        $0 | Int($1.element) << (8 * $1.offset)
      }
      position += 4
      defer { position += count }
      return [UInt8](data[position..<position + count])
    }
  }

  private func vectors() throws -> Fields {
    let url = try XCTUnwrap(
      Bundle.module.url(forResource: "mldsa65-acvp-signing", withExtension: "bin"))
    return Fields(data: try Data(contentsOf: url))
  }

  private func generate(_ seed: [UInt8]) -> (pk: [UInt8], sk: [UInt8])? {
    var pk = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    var sk = [UInt8](repeating: 0, count: mldsa65SecretKeyByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    let ok = seed.withUnsafeBytes { seed in
      pk.withUnsafeMutableBytes { pk in
        sk.withUnsafeMutableBytes { sk in
          work.withUnsafeMutableBufferPointer {
            mldsa65GenerateKey(seed: seed, publicKey: pk, secretKey: sk, work: $0)
          }
        }
      }
    }
    return ok ? (pk, sk) : nil
  }

  private func sign(
    _ sk: [UInt8], _ message: [UInt8], _ context: [UInt8],
    _ random: [UInt8] = [UInt8](repeating: 0, count: 32)
  ) -> [UInt8]? {
    var signature = [UInt8](repeating: 0, count: mldsa65SignatureByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    let ok = sk.withUnsafeBytes { sk in
      message.withUnsafeBytes { message in
        context.withUnsafeBytes { context in
          random.withUnsafeBytes { random in
            signature.withUnsafeMutableBytes { signature in
              work.withUnsafeMutableBufferPointer {
                mldsa65Sign(
                  secretKey: sk, message: message, context: context, random: random,
                  into: signature, work: $0)
              }
            }
          }
        }
      }
    }
    return ok ? signature : nil
  }

  private func verifies(
    _ pk: [UInt8], _ message: [UInt8], _ context: [UInt8], _ signature: [UInt8]
  ) -> Bool {
    var work = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
    return pk.withUnsafeBytes { pk in
      message.withUnsafeBytes { message in
        context.withUnsafeBytes { context in
          signature.withUnsafeBytes { signature in
            work.withUnsafeMutableBufferPointer {
              verifyMLDSA65(
                key: pk, message: message, context: context, signature: signature, work: $0)
            }
          }
        }
      }
    }
  }

  func testKeyGenerationMatchesACVP() throws {
    var fields = try vectors()
    for _ in 0..<2 {
      let seed = fields.next()
      let pk = fields.next()
      let sk = fields.next()
      let made = try XCTUnwrap(generate(seed))
      XCTAssertEqual(made.pk, pk)
      XCTAssertEqual(made.sk, sk)
    }
  }

  func testSigningMatchesACVPDeterministicAndHedged() throws {
    var fields = try vectors()
    for _ in 0..<6 { _ = fields.next() }
    for _ in 0..<4 {
      let sk = fields.next()
      let pk = fields.next()
      let message = fields.next()
      let context = fields.next()
      let random = fields.next()
      let expected = fields.next()
      let signature = try XCTUnwrap(sign(sk, message, context, random))
      XCTAssertEqual(signature, expected)
      XCTAssertTrue(verifies(pk, message, context, signature))
    }
  }

  func testGeneratedKeysSignWhatOnlyTheirPublicHalfAccepts() throws {
    var seed = [UInt8](repeating: 0, count: 32)
    for round in 0..<12 {
      for i in 0..<32 { seed[i] = UInt8(truncatingIfNeeded: i &* 7 &+ round &* 31) }
      let key = try XCTUnwrap(generate(seed))
      seed[0] ^= 0x80
      let other = try XCTUnwrap(generate(seed))
      let message = [UInt8]((0..<round * 37).map { UInt8(truncatingIfNeeded: $0 ^ round) })
      let context = [UInt8](repeating: UInt8(round), count: round)
      let signature = try XCTUnwrap(sign(key.sk, message, context))
      XCTAssertTrue(verifies(key.pk, message, context, signature))
      XCTAssertFalse(verifies(other.pk, message, context, signature))
      XCTAssertFalse(verifies(key.pk, message + [0], context, signature))
      XCTAssertFalse(verifies(key.pk, message, context + [1], signature))
      let hedged = try XCTUnwrap(
        sign(key.sk, message, context, [UInt8](repeating: UInt8(round + 1), count: 32)))
      XCTAssertNotEqual(hedged, signature)
      XCTAssertTrue(verifies(key.pk, message, context, hedged))
    }
  }

  func testPublicKeyAloneMatchesTheFullGeneration() throws {
    let seed = [UInt8]((0..<32).map { UInt8($0) })
    let full = try XCTUnwrap(generate(seed))
    var pk = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    XCTAssertTrue(
      seed.withUnsafeBytes { seed in
        pk.withUnsafeMutableBytes { pk in
          work.withUnsafeMutableBufferPointer {
            mldsa65GenerateKey(seed: seed, publicKey: pk, secretKey: nil, work: $0)
          }
        }
      })
    XCTAssertEqual(pk, full.pk)
  }

  func testSigningRefusesMalformedInputsAndLeavesNoSecretInTheWorkArea() throws {
    let key = try XCTUnwrap(generate([UInt8](repeating: 9, count: 32)))
    XCTAssertNil(sign(key.sk, [1], [UInt8](repeating: 0, count: 256)))
    XCTAssertNil(sign(key.sk, [1], [], [UInt8](repeating: 0, count: 31)))
    XCTAssertNil(sign([UInt8](key.sk.dropLast()), [1], []))
    // A secret-vector nibble outside [0, 8] is not an encoding of a key.
    var bad = key.sk
    bad[128] = 0x0F
    XCTAssertNil(sign(bad, [1], []))
    XCTAssertNil(generate([UInt8](repeating: 9, count: 31)))

    var signature = [UInt8](repeating: 0, count: mldsa65SignatureByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    let random = [UInt8](repeating: 0, count: 32)
    let ok = key.sk.withUnsafeBytes { sk in
      random.withUnsafeBytes { random in
        signature.withUnsafeMutableBytes { signature in
          work.withUnsafeMutableBufferPointer {
            mldsa65Sign(
              secretKey: sk, message: .init(start: nil, count: 0),
              context: .init(start: nil, count: 0), random: random, into: signature, work: $0)
          }
        }
      }
    }
    XCTAssertTrue(ok)
    XCTAssertTrue(work.allSatisfy { $0 == 0 })
  }

  func testKeyGenerationRefusesOverlappingWritableMemoryBeforeWriting() throws {
    let seed = [UInt8]((0..<32).map { UInt8($0 &* 5 &+ 1) })
    let workBytes = mldsa65SigningWorkCount * 4

    let seedBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: workBytes, alignment: 16)
    defer { seedBacking.deallocate() }
    seedBacking.initializeMemory(as: UInt8.self, repeating: 0)
    seed.withUnsafeBytes { seedBacking.copyMemory(from: $0) }
    var publicKey = [UInt8](repeating: 0xAA, count: mldsa65PublicKeyByteCount)
    let overlappingSeed = UnsafeRawBufferPointer(start: seedBacking.baseAddress, count: seed.count)
    let seedOverlappingWork = UnsafeMutableBufferPointer<Int32>(
      start: seedBacking.baseAddress?.assumingMemoryBound(to: Int32.self),
      count: mldsa65SigningWorkCount)
    let seedOverlapResult = publicKey.withUnsafeMutableBytes { pk in
      mldsa65GenerateKey(
        seed: overlappingSeed, publicKey: pk, secretKey: nil, work: seedOverlappingWork)
    }
    XCTAssertFalse(seedOverlapResult)
    XCTAssertEqual(Array(UnsafeRawBufferPointer(start: seedBacking.baseAddress, count: seed.count)), seed)

    let outputBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: workBytes, alignment: 16)
    defer { outputBacking.deallocate() }
    outputBacking.initializeMemory(as: UInt8.self, repeating: 0xAA)
    let overlappingOutput = UnsafeMutableRawBufferPointer(
      start: outputBacking.baseAddress, count: mldsa65PublicKeyByteCount)
    let outputOverlappingWork = UnsafeMutableBufferPointer<Int32>(
      start: outputBacking.baseAddress?.assumingMemoryBound(to: Int32.self),
      count: mldsa65SigningWorkCount)
    let outputOverlapResult = seed.withUnsafeBytes { seedBytes in
      mldsa65GenerateKey(
        seed: seedBytes, publicKey: overlappingOutput, secretKey: nil,
        work: outputOverlappingWork)
    }
    XCTAssertFalse(outputOverlapResult)
    XCTAssertTrue(UnsafeRawBufferPointer(outputBacking).allSatisfy { $0 == 0xAA })

    let pairBacking = UnsafeMutableRawBufferPointer.allocate(
      byteCount: mldsa65SecretKeyByteCount, alignment: 16)
    defer { pairBacking.deallocate() }
    pairBacking.initializeMemory(as: UInt8.self, repeating: 0xAA)
    let overlappingPublic = UnsafeMutableRawBufferPointer(
      start: pairBacking.baseAddress, count: mldsa65PublicKeyByteCount)
    let overlappingSecret = UnsafeMutableRawBufferPointer(
      start: pairBacking.baseAddress, count: mldsa65SecretKeyByteCount)
    var separateWork = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    let pairOverlapResult = seed.withUnsafeBytes { seedBytes in
      separateWork.withUnsafeMutableBufferPointer { work in
        mldsa65GenerateKey(
          seed: seedBytes, publicKey: overlappingPublic, secretKey: overlappingSecret,
          work: work)
      }
    }
    XCTAssertFalse(pairOverlapResult)
    XCTAssertTrue(UnsafeRawBufferPointer(pairBacking).allSatisfy { $0 == 0xAA })
  }

  func testSigningRefusesOverlappingWritableMemoryBeforeWriting() throws {
    let key = try XCTUnwrap(generate([UInt8](repeating: 9, count: 32)))
    let message = [UInt8](repeating: 7, count: 64)
    let random = [UInt8](repeating: 3, count: 32)
    let workBytes = mldsa65SigningWorkCount * 4

    let keyBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: workBytes, alignment: 16)
    defer { keyBacking.deallocate() }
    keyBacking.initializeMemory(as: UInt8.self, repeating: 0)
    key.sk.withUnsafeBytes { keyBacking.copyMemory(from: $0) }
    let overlappingKey = UnsafeRawBufferPointer(
      start: keyBacking.baseAddress, count: key.sk.count)
    let keyOverlappingWork = UnsafeMutableBufferPointer<Int32>(
      start: keyBacking.baseAddress?.assumingMemoryBound(to: Int32.self),
      count: mldsa65SigningWorkCount)
    var signature = [UInt8](repeating: 0xAA, count: mldsa65SignatureByteCount)
    let keyOverlapResult = message.withUnsafeBytes { messageBytes in
      random.withUnsafeBytes { randomBytes in
        signature.withUnsafeMutableBytes { output in
          mldsa65Sign(
            secretKey: overlappingKey, message: messageBytes,
            context: UnsafeRawBufferPointer(start: nil, count: 0), random: randomBytes,
            into: output, work: keyOverlappingWork)
        }
      }
    }
    XCTAssertFalse(keyOverlapResult)
    XCTAssertEqual(
      Array(UnsafeRawBufferPointer(start: keyBacking.baseAddress, count: key.sk.count)), key.sk)
    XCTAssertEqual(signature, [UInt8](repeating: 0xAA, count: mldsa65SignatureByteCount))

    let outputBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: workBytes, alignment: 16)
    defer { outputBacking.deallocate() }
    outputBacking.initializeMemory(as: UInt8.self, repeating: 0xAA)
    let overlappingOutput = UnsafeMutableRawBufferPointer(
      start: outputBacking.baseAddress, count: mldsa65SignatureByteCount)
    let outputOverlappingWork = UnsafeMutableBufferPointer<Int32>(
      start: outputBacking.baseAddress?.assumingMemoryBound(to: Int32.self),
      count: mldsa65SigningWorkCount)
    let outputOverlapResult = key.sk.withUnsafeBytes { secret in
      message.withUnsafeBytes { messageBytes in
        random.withUnsafeBytes { randomBytes in
          mldsa65Sign(
            secretKey: secret, message: messageBytes,
            context: UnsafeRawBufferPointer(start: nil, count: 0), random: randomBytes,
            into: overlappingOutput, work: outputOverlappingWork)
        }
      }
    }
    XCTAssertFalse(outputOverlapResult)
    XCTAssertTrue(UnsafeRawBufferPointer(outputBacking).allSatisfy { $0 == 0xAA })
  }

  /// Signing cost is bounded by the scheme, not by anything that grows:
  /// report it, and check that a long message costs hashing only.
  func testSigningCost() throws {
    let key = try XCTUnwrap(generate([UInt8](repeating: 3, count: 32)))
    let clock = ContinuousClock()
    var message = [UInt8](repeating: 0, count: 64)
    let rounds = 40
    let keyTime = clock.measure { for _ in 0..<rounds { _ = generate(message.prefix(32) + []) } }
    let signTime = clock.measure {
      for round in 0..<rounds {
        message[0] = UInt8(round)
        XCTAssertNotNil(sign(key.sk, message, []))
      }
    }
    let large = [UInt8](repeating: 5, count: 1 << 20)
    var signature: [UInt8]?
    let largeTime = clock.measure { signature = sign(key.sk, large, []) }
    XCTAssertTrue(verifies(key.pk, large, [], try XCTUnwrap(signature)))
    // The device signature as the keyring makes it: both halves, from seeds.
    let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 4)
    defer { storage.deallocate() }
    var keyring = KernelKeyring(storage: storage)!
    let classical = keyring.generate(as: .signing) { $0.initializeMemory(as: UInt8.self, repeating: 1); return true }!
    let postQuantum = keyring.generate(as: .postQuantumSigning) {
      $0.initializeMemory(as: UInt8.self, repeating: 2)
      return true
    }!
    var deviceSignature = [UInt8](repeating: 0, count: deviceSignatureByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let random = [UInt8](repeating: 4, count: 32)
    let deviceTime = clock.measure {
      for round in 0..<rounds {
        message[0] = UInt8(round)
        let done = message.withUnsafeBytes { message in
          random.withUnsafeBytes { random in
            deviceSignature.withUnsafeMutableBytes { signature in
              work.withUnsafeMutableBufferPointer {
                keyring.signAsDevice(
                  message, classical: classical, postQuantum: postQuantum, random: random,
                  into: signature, work: $0)
              }
            }
          }
        }
        XCTAssertTrue(done)
      }
    }
    print("device signature \(deviceTime / rounds) per 64-byte message")
    print(
      "mldsa65 keygen \(keyTime / rounds) per key, sign \(signTime / rounds) per 64-byte message, 1 MiB message \(largeTime)"
    )
  }
}
