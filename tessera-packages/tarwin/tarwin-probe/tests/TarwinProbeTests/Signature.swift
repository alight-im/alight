import Foundation
import Testing

@testable import TarwinProbe
@testable import TarwinProbeSecurity

private func signingInput(_ image: [UInt8]) -> [UInt8] {
  var out: [UInt8] = []
  var index: UInt64 = 0
  while index < probeSigningInputBytes(UInt64(image.count))! {
    out.append(probeSigningInputByte(index, imageLength: UInt64(image.count)) { image[Int($0)] })
    index += 1
  }
  return out
}

@Test func probeSigningInputIsCanonicalDomainLengthThenImageBytes() {
  let image: [UInt8] = [0x7f, 69, 76, 70, 0xaa]
  let input = signingInput(image)
  #expect(input.count == 30 + image.count)
  #expect(Array(input[0..<21]) == Array("Tarwin probe image v1".utf8))
  #expect(input[21] == 0)
  #expect(input[22] == UInt8(image.count))
  for index in 23..<30 { #expect(input[index] == 0) }
  #expect(Array(input[30...]) == image)

  var written: [UInt64: UInt8] = [:]
  #expect(writeProbeSigningInput(imageLength: UInt64(image.count), imageByte: { image[Int($0)] }) {
    written[$0] = $1
    return true
  })
  #expect(written.count == input.count)
  for (index, byte) in written { #expect(input[Int(index)] == byte) }

  var writes: UInt64 = 0
  #expect(!writeProbeSigningInput(imageLength: UInt64(image.count), imageByte: { image[Int($0)] }) {
    _, _ in
    writes += 1
    return writes < 4
  })
  #expect(writes == 4)
}

private func hybridResult(
  image: [UInt8], signature: [UInt8], edKey: [UInt8], mlKey: [UInt8],
  thisDevice: Bool = true, revoked: Bool = false, scratchBytes: Int? = nil,
  edVerify: @escaping (UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool,
  mlVerify: @escaping (
    UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer,
    UnsafeRawBufferPointer, UnsafeMutableBufferPointer<Int32>
  ) -> Bool
) -> ProbeDeviceSignatureVerification {
  var scratch = [UInt8](
    repeating: 0, count: scratchBytes ?? Int(probeSigningInputBytes(UInt64(image.count))!))
  var work = [Int32](repeating: 0, count: 2048)
  return signature.withUnsafeBytes { signature in
    edKey.withUnsafeBytes { edKey in
      mlKey.withUnsafeBytes { mlKey in
        scratch.withUnsafeMutableBytes { scratch in
          work.withUnsafeMutableBufferPointer { work in
            verifyProbeDeviceSignatureHybrid(
              imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
              signature: signature, ed25519Key: edKey, mldsa65Key: mlKey,
              thisDevice: thisDevice, revoked: revoked, scratch: scratch, work: work,
              edVerify: edVerify, mlVerify: mlVerify)
          }
        }
      }
    }
  }
}

@Test func probeByteStorageDisjointnessIsEndExclusiveAndRejectsOverflow() {
  let sixteen = UnsafeRawPointer(bitPattern: 16)
  let twenty = UnsafeRawPointer(bitPattern: 20)
  let twentyFour = UnsafeRawPointer(bitPattern: 24)
  #expect(probeByteStorageDisjoint(sixteen, 4, twenty, 4))
  #expect(probeByteStorageDisjoint(twenty, 4, sixteen, 4))
  #expect(!probeByteStorageDisjoint(sixteen, 5, twenty, 4))
  #expect(!probeByteStorageDisjoint(sixteen, 4, nil, 4))
  #expect(!probeByteStorageDisjoint(sixteen, 0, twenty, 4))

  // An end that cannot be represented is not treated as disjoint by wrap:
  // storage [UInt.max - 1, UInt.max + 1) would occupy two bytes but its
  // half-open end overflows the machine word.
  let high = UnsafeRawPointer(bitPattern: UInt.max - 1)
  #expect(!probeByteStorageDisjoint(high, 2, twentyFour, 4))
  #expect(!probeByteStorageDisjoint(twentyFour, 4, high, 2))
}

@Test func hybridProbeVerificationBindsExactInputAndSignatureHalves() {
  let image: [UInt8] = [1, 2, 3, 4, 5]
  let edKey = [UInt8](repeating: 0x11, count: 32)
  let mlKey = [UInt8](repeating: 0x22, count: 1952)
  let signature = [UInt8](repeating: 0x33, count: 64)
    + [UInt8](repeating: 0x44, count: 3309)
  var order: [String] = []
  var edKeySeen: [UInt8] = []
  var edSignatureSeen: [UInt8] = []
  var edMessage: [UInt8] = []
  var mlKeySeen: [UInt8] = []
  var mlSignatureSeen: [UInt8] = []
  var mlMessage: [UInt8] = []
  var mlContextBytes = 1

  let result = hybridResult(
    image: image, signature: signature, edKey: edKey, mlKey: mlKey,
    edVerify: { key, signature, message in
      order.append("ed")
      edKeySeen = Array(key)
      edSignatureSeen = Array(signature)
      edMessage = Array(message)
      return true
    },
    mlVerify: { key, message, context, signature, work in
      order.append("ml")
      mlKeySeen = Array(key)
      mlSignatureSeen = Array(signature)
      mlMessage = Array(message)
      mlContextBytes = context.count
      return work.count >= 2048
    })

  #expect(result == .valid)
  #expect(order == ["ed", "ml"])
  #expect(edKeySeen == edKey && mlKeySeen == mlKey)
  #expect(edSignatureSeen == Array(signature[0..<64]))
  #expect(mlSignatureSeen == Array(signature[64...]))
  #expect(edMessage == signingInput(image) && mlMessage == signingInput(image))
  #expect(mlContextBytes == 0)
}

@Test func hybridProbeVerificationRejectsMalformedPolicyAndCryptographicFailure() {
  let image: [UInt8] = [1]
  let edKey = [UInt8](repeating: 0, count: 32)
  let mlKey = [UInt8](repeating: 0, count: 1952)
  let signature = [UInt8](repeating: 0, count: Int(ProbeDeviceSignatureLayout.bytes))
  let passEd: (UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool = {
    _, _, _ in true
  }
  let passML: (
    UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer,
    UnsafeRawBufferPointer, UnsafeMutableBufferPointer<Int32>
  ) -> Bool = { _, _, _, _, _ in true }

  var cryptoCalls = 0
  let countingEd: (UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool = {
    key, signature, message in
    cryptoCalls += 1
    return passEd(key, signature, message)
  }
  let countingML: (
    UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer,
    UnsafeRawBufferPointer, UnsafeMutableBufferPointer<Int32>
  ) -> Bool = { key, message, context, signature, work in
    cryptoCalls += 1
    return passML(key, message, context, signature, work)
  }

  #expect(
    hybridResult(
      image: image, signature: Array(signature.dropLast()), edKey: edKey, mlKey: mlKey,
      edVerify: countingEd, mlVerify: countingML) == .invalid)
  #expect(cryptoCalls == 0)

  #expect(
    hybridResult(
      image: image, signature: signature, edKey: edKey, mlKey: mlKey, thisDevice: false,
      edVerify: countingEd, mlVerify: countingML) == .policyRejected)
  #expect(cryptoCalls == 0)

  #expect(
    hybridResult(
      image: image, signature: signature, edKey: edKey, mlKey: mlKey, revoked: true,
      edVerify: countingEd, mlVerify: countingML) == .policyRejected)
  #expect(cryptoCalls == 0)

  #expect(
    hybridResult(
      image: image, signature: signature, edKey: edKey, mlKey: mlKey, scratchBytes: 29,
      edVerify: countingEd, mlVerify: countingML) == .invalid)
  #expect(cryptoCalls == 0)

  let failML: (
    UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer,
    UnsafeRawBufferPointer, UnsafeMutableBufferPointer<Int32>
  ) -> Bool = { _, _, _, _, _ in false }
  #expect(
    hybridResult(
      image: image, signature: signature, edKey: edKey, mlKey: mlKey,
      edVerify: passEd, mlVerify: failML) == .signatureInvalid)
}

@Test func hybridProbeVerificationRejectsOverlappingMutableVerificationStorage() {
  let image: [UInt8] = [1]
  let edKey = [UInt8](repeating: 0, count: 32)
  let mlKey = [UInt8](repeating: 0, count: 1952)
  let signature = [UInt8](repeating: 0, count: Int(ProbeDeviceSignatureLayout.bytes))
  var cryptoCalls = 0
  let edVerify: (UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool = {
    _, _, _ in
    cryptoCalls += 1
    return true
  }
  let mlVerify: (
    UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer,
    UnsafeRawBufferPointer, UnsafeMutableBufferPointer<Int32>
  ) -> Bool = { _, _, _, _, _ in
    cryptoCalls += 1
    return true
  }

  // A scratch buffer overlapping the signature could rewrite signature bytes
  // before the Ed25519 half reads them. Verification must refuse before crypto.
  let scratchBytes = Int(probeSigningInputBytes(UInt64(image.count))!)
  let signatureBytes = Int(ProbeDeviceSignatureLayout.bytes)
  let sharedSignature = UnsafeMutableRawPointer.allocate(byteCount: signatureBytes, alignment: 1)
  sharedSignature.initializeMemory(as: UInt8.self, repeating: 0, count: signatureBytes)
  defer { sharedSignature.deallocate() }
  let overlappingSignature = UnsafeRawBufferPointer(start: sharedSignature, count: signatureBytes)
  let overlappingSignatureScratch = UnsafeMutableRawBufferPointer(
    start: sharedSignature, count: scratchBytes)
  var independentWork = [Int32](repeating: 0, count: 2048)
  let scratchOverlapResult = edKey.withUnsafeBytes { edKey in
    mlKey.withUnsafeBytes { mlKey in
      independentWork.withUnsafeMutableBufferPointer { work in
        verifyProbeDeviceSignatureHybrid(
          imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
          signature: overlappingSignature, ed25519Key: edKey, mldsa65Key: mlKey,
          thisDevice: true, revoked: false,
          scratch: overlappingSignatureScratch, work: work,
          edVerify: edVerify, mlVerify: mlVerify)
      }
    }
  }
  #expect(scratchOverlapResult == .invalid)
  #expect(cryptoCalls == 0)

  // The ML-DSA primitive writes through `work`; sharing even its first bytes
  // with the canonical-message scratch would let one workspace rewrite the other.
  let sharedWork = UnsafeMutablePointer<Int32>.allocate(capacity: 2048)
  sharedWork.initialize(repeating: 0, count: 2048)
  defer {
    sharedWork.deinitialize(count: 2048)
    sharedWork.deallocate()
  }
  let overlappingWork = UnsafeMutableBufferPointer(start: sharedWork, count: 2048)
  let overlappingWorkScratch = UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(sharedWork), count: scratchBytes)
  let workOverlapResult = signature.withUnsafeBytes { signature in
    edKey.withUnsafeBytes { edKey in
      mlKey.withUnsafeBytes { mlKey in
        verifyProbeDeviceSignatureHybrid(
          imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
          signature: signature, ed25519Key: edKey, mldsa65Key: mlKey,
          thisDevice: true, revoked: false,
          scratch: overlappingWorkScratch, work: overlappingWork,
          edVerify: edVerify, mlVerify: mlVerify)
      }
    }
  }
  #expect(workOverlapResult == .invalid)
  #expect(cryptoCalls == 0)
}

@Test func hybridProbeVerificationRejectsAliasedIndependentInputs() {
  let image: [UInt8] = [1]
  var scratch = [UInt8](
    repeating: 0, count: Int(probeSigningInputBytes(UInt64(image.count))!))
  var work = [Int32](repeating: 0, count: 2048)
  let sizes = [
    Int(ProbeDeviceSignatureLayout.bytes),
    32,
    1952,
  ]
  let labels = ["signature", "ed25519 key", "ML-DSA-65 key"]
  let spacing = 4096
  var cryptoCalls = 0
  let edVerify: (UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool = {
    _, _, _ in
    cryptoCalls += 1
    return true
  }
  let mlVerify: (
    UnsafeRawBufferPointer, UnsafeRawBufferPointer, UnsafeRawBufferPointer,
    UnsafeRawBufferPointer, UnsafeMutableBufferPointer<Int32>
  ) -> Bool = { _, _, _, _, _ in
    cryptoCalls += 1
    return true
  }

  for pair in [(0, 1), (0, 2), (1, 2)] {
    let storageBytes = spacing * sizes.count
    let base = UnsafeMutableRawPointer.allocate(byteCount: storageBytes, alignment: 16)
    base.initializeMemory(as: UInt8.self, repeating: 0, count: storageBytes)
    defer { base.deallocate() }
    var positions = [0, spacing, 2 * spacing]
    positions[pair.1] = positions[pair.0] + 1
    let buffers = positions.enumerated().map { index, offset in
      UnsafeRawBufferPointer(start: base + offset, count: sizes[index])
    }
    for index in scratch.indices { scratch[index] = 0xa5 }
    for index in work.indices { work[index] = 0x5a5a5a5a }
    scratch.withUnsafeMutableBytes { scratch in
      work.withUnsafeMutableBufferPointer { work in
        let result = verifyProbeDeviceSignatureHybrid(
          imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
          signature: buffers[0], ed25519Key: buffers[1], mldsa65Key: buffers[2],
          thisDevice: true, revoked: false, scratch: scratch, work: work,
          edVerify: edVerify, mlVerify: mlVerify)
        #expect(
          result == .invalid,
          "\(labels[pair.0]) aliasing \(labels[pair.1]) reached \(result)")
        #expect(
          scratch.allSatisfy { $0 == 0xa5 },
          "\(labels[pair.0]) aliasing \(labels[pair.1]) rewrote canonical-input scratch")
      }
    }
    #expect(
      work.allSatisfy { $0 == 0x5a5a5a5a },
      "\(labels[pair.0]) aliasing \(labels[pair.1]) rewrote ML-DSA work")
  }
  #expect(cryptoCalls == 0)
}

@Test func hybridProbeVerificationAcceptsExactlyAdjacentIndependentInputs() {
  let image: [UInt8] = [1]
  let signatureBytes = Int(ProbeDeviceSignatureLayout.bytes)
  let edBytes = 32
  let mlBytes = 1952
  let totalBytes = signatureBytes + edBytes + mlBytes
  let base = UnsafeMutableRawPointer.allocate(byteCount: totalBytes, alignment: 16)
  defer { base.deallocate() }
  let immutableStorage = UnsafeMutableRawBufferPointer(start: base, count: totalBytes)
  for index in 0..<totalBytes {
    immutableStorage[index] = UInt8(truncatingIfNeeded: 19 &+ index &* 31)
  }

  // End-exclusive ranges may touch. The detached signature ends exactly where
  // the Ed25519 key begins, and that key ends exactly where the ML-DSA-65 key
  // begins; none of those facts makes either independent input alias another.
  let signature = UnsafeRawBufferPointer(start: base, count: signatureBytes)
  let edKey = UnsafeRawBufferPointer(start: base + signatureBytes, count: edBytes)
  let mlKey = UnsafeRawBufferPointer(start: base + signatureBytes + edBytes, count: mlBytes)
  var scratch = [UInt8](
    repeating: 0, count: Int(probeSigningInputBytes(UInt64(image.count))!))
  var work = [Int32](repeating: 0, count: 2048)
  var cryptoCalls = 0
  let result = scratch.withUnsafeMutableBytes { scratch in
    work.withUnsafeMutableBufferPointer { work in
      verifyProbeDeviceSignatureHybrid(
        imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
        signature: signature, ed25519Key: edKey, mldsa65Key: mlKey,
        thisDevice: true, revoked: false, scratch: scratch, work: work,
        edVerify: { key, signature, message in
          cryptoCalls += 1
          return key.count == edBytes && signature.count == 64
            && message.count == image.count + 30
        },
        mlVerify: { key, message, context, signature, work in
          cryptoCalls += 1
          return key.count == mlBytes && message.count == image.count + 30
            && context.count == 0 && signature.count == 3309 && work.count >= 2048
        })
    }
  }
  #expect(result == .valid)
  #expect(cryptoCalls == 2)
}

@Test func productionProbeSignatureVerificationRejectsAWellFormedButWrongSignature() {
  let image: [UInt8] = [0x7f, 69, 76, 70]
  let signature = [UInt8](repeating: 0, count: Int(ProbeDeviceSignatureLayout.bytes))
  let edKey = [UInt8](repeating: 0, count: 32)
  let mlKey = [UInt8](repeating: 0, count: 1952)
  var scratch = [UInt8](
    repeating: 0, count: Int(probeSigningInputBytes(UInt64(image.count))!))
  var work = [Int32](repeating: 0, count: 2048)
  let result = signature.withUnsafeBytes { signature in
    edKey.withUnsafeBytes { edKey in
      mlKey.withUnsafeBytes { mlKey in
        scratch.withUnsafeMutableBytes { scratch in
          work.withUnsafeMutableBufferPointer { work in
            verifyProbeDeviceImageSignature(
              imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
              signature: signature, ed25519Key: edKey, mldsa65Key: mlKey,
              thisDevice: true, revoked: false, scratch: scratch, work: work)
          }
        }
      }
    }
  }
  #expect(result == .signatureInvalid)
}

private func base64Bytes(_ string: String) -> [UInt8] {
  Array(Data(base64Encoded: string)!)
}

@Test func productionProbeSignatureVerificationAcceptsValidHybridVector() {
  let image = base64Bytes(
    "f0VMRgIBAQA=")
  let edpk = base64Bytes(
    "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=")
  let edsig = base64Bytes(
    "bmUibZfJiAnDNJn3XWYaEbf21GlSGY77m1k8rn5zqXh1jm5uVkC1PnMTXZz+5+bX4nzJW6zRaPwiVI5Q7DAyCg==")
  let mlpk = base64Bytes(
    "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" +
    "8PC0Gpt7KM8=")
  let mlsig = base64Bytes(
    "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")
  let signature = edsig + mlsig
  var scratch = [UInt8](
    repeating: 0, count: Int(probeSigningInputBytes(UInt64(image.count))!))
  var work = [Int32](repeating: 0, count: 2048)
  func verify(_ image: [UInt8]) -> ProbeDeviceSignatureVerification {
    signature.withUnsafeBytes { signature in
      edpk.withUnsafeBytes { edKey in
        mlpk.withUnsafeBytes { mlKey in
          scratch.withUnsafeMutableBytes { scratch in
            work.withUnsafeMutableBufferPointer { work in
              verifyProbeDeviceImageSignature(
                imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
                signature: signature, ed25519Key: edKey, mldsa65Key: mlKey,
                thisDevice: true, revoked: false, scratch: scratch, work: work)
            }
          }
        }
      }
    }
  }
  var pinCalls = 0
  func verifyAndPin(_ image: [UInt8]) -> UInt64 {
    signature.withUnsafeBytes { signature in
      edpk.withUnsafeBytes { edKey in
        mlpk.withUnsafeBytes { mlKey in
          scratch.withUnsafeMutableBytes { scratch in
            work.withUnsafeMutableBufferPointer { work in
              verifyAndPinProbeDeviceImage(
                module: 91, hookToken: 77,
                imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
                signature: signature, ed25519Key: edKey, mldsa65Key: mlKey,
                thisDevice: true, revoked: false, scratch: scratch, work: work,
                pin: { module, hook in
                  pinCalls += 1
                  return module == 91 && hook == 77 ? 123 : 0
                })
            }
          }
        }
      }
    }
  }
  #expect(image.count == 8 && edpk.count == 32 && edsig.count == 64)
  #expect(mlpk.count == 1952 && mlsig.count == 3309)
  #expect(verify(image) == .valid)
  #expect(verifyAndPin(image) == 123)
  var tampered = image
  tampered[0] ^= 1
  #expect(verify(tampered) == .signatureInvalid)
  let pinsBeforeTamper = pinCalls
  #expect(verifyAndPin(tampered) == 0)
  #expect(pinCalls == pinsBeforeTamper)
}
