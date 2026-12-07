import Foundation
import ProbeAnalysis
@testable import ProbeBuild
import TarwinProbe
import TarwinSecurity
import Testing

private func packageFolder(filePath: String = #filePath) -> URL {
  URL(fileURLWithPath: filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
}

@Test func sourceBuildProducesASignedBoundProbeImage() {
  let package = packageFolder()
  let source = package.appendingPathComponent("tests/ProbeFrontendTests/Fixtures/filter.swift").path
  let kit = package.appendingPathComponent("kit/ProbeKit.swift").path
  let train = ProbeTrainVersion(year: 26, month: 11, week: 1)
  let hardening = ProbeHardeningPolicy.minimumWord(for: .x64)
  var messages: [[UInt8]] = []
  let result = buildAndSignProbeUnchecked(
    source: source, kit: kit, architecture: .x64, hook: .packet, hookIdentifier: 443,
    train: train, hardening: hardening,
    ed25519Sign: { message in
      messages.append(Array(message))
      return [UInt8](repeating: 0x45, count: 64)
    },
    mldsa65Sign: { message in
      messages.append(Array(message))
      return [UInt8](repeating: 0x4d, count: 3309)
    })

  guard case .success(let signed) = result else {
    if case .failure(.compiler) = result { return }  // This host has no embedded x64 compiler.
    Issue.record("verified source did not reach a signed image: \(result)")
    return
  }

  #expect(messages.count == 2 && messages[0] == messages[1] && !messages[0].isEmpty)
  #expect(signed.signature.count == 64 + 3309)
  #expect(signed.image.count > signed.artifact.count)

  guard let bound = parseBoundProbeVerificationArtifact(
    length: UInt64(signed.artifact.count), byte: { signed.artifact[Int($0)] })
  else {
    Issue.record("emitted evidence artifact does not parse")
    return
  }
  #expect(!bound.terms.isEmpty)

  guard let layout = parseProbeELFImage(
    length: UInt64(signed.image.count), architecture: .x64,
    read: { signed.image[Int($0)] }),
    let manifest = parseProbeManifest(
      layout.manifestLength, { signed.image[Int(layout.manifestOffset + $0)] },
      architecture: .x64, hardening: hardening, train: train)
  else {
    Issue.record("signed image does not parse")
    return
  }
  #expect(manifest.hook == ProbeHook.packet && manifest.hookIdentifier == 443)
  #expect(manifest.worstCaseCost == signed.worstCaseCost)
  #expect(layout.entry == 0x1000 + signed.entryOffset)
  #expect(layout.executableBytes == UInt64(signed.text.count))
  let textStart = 0x1000
  let embeddedText = Array(signed.image[textStart ..< textStart + signed.text.count])
  #expect(embeddedText == signed.text)
}

@Test func failedPrivateKeyOperationProducesNoSignedBuild() {
  let package = packageFolder()
  let source = package.appendingPathComponent("tests/ProbeFrontendTests/Fixtures/filter.swift").path
  let kit = package.appendingPathComponent("kit/ProbeKit.swift").path
  let result = buildAndSignProbeUnchecked(
    source: source, kit: kit, architecture: .x64, hook: .packet, hookIdentifier: 443,
    train: ProbeTrainVersion(year: 26, month: 11, week: 1),
    hardening: ProbeHardeningPolicy.minimumWord(for: .x64),
    ed25519Sign: { _ in nil },
    mldsa65Sign: { _ in [UInt8](repeating: 0x4d, count: 3309) })

  if case .failure(.compiler) = result { return }  // This host has no embedded x64 compiler.
  guard case .failure(.signing(.signingFailed)) = result else {
    Issue.record("a failed device-key operation still produced a build: \(result)")
    return
  }
}

@Test func publicKeyVerifiedSigningNeverPublishesOpaqueCallbackBytes() {
  let package = packageFolder()
  let source = package.appendingPathComponent("tests/ProbeFrontendTests/Fixtures/filter.swift").path
  let kit = package.appendingPathComponent("kit/ProbeKit.swift").path
  let edPublic = [UInt8](repeating: 0x19, count: 32)
  let mlPublic = [UInt8](repeating: 0x65, count: 1952)
  var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
  let result = edPublic.withUnsafeBytes { edKey in
    mlPublic.withUnsafeBytes { mlKey in
      work.withUnsafeMutableBufferPointer { verificationWork in
        buildAndSignProbeWithPublicKeyVerification(
          source: source, kit: kit, architecture: .x64, hook: .packet, hookIdentifier: 443,
          train: ProbeTrainVersion(year: 26, month: 11, week: 1),
          hardening: ProbeHardeningPolicy.minimumWord(for: .x64),
          ed25519Sign: { _ in [UInt8](repeating: 0x45, count: 64) },
          mldsa65Sign: { _ in [UInt8](repeating: 0x4d, count: 3309) },
          ed25519PublicKey: edKey, mldsa65PublicKey: mlKey,
          verificationWork: verificationWork)
      }
    }
  }

  if case .failure(.compiler) = result { return }  // This host has no embedded x64 compiler.
  guard case .failure(.signatureInvalid) = result else {
    Issue.record("unauthenticated callback bytes became a signed build: \(result)")
    return
  }
}

@Test func keyringDeviceKeySignsAVerifiableProbeImage() {
  let package = packageFolder()
  let source = package.appendingPathComponent("tests/ProbeFrontendTests/Fixtures/filter.swift").path
  let kit = package.appendingPathComponent("kit/ProbeKit.swift").path
  let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 8)
  defer { storage.deallocate() }
  guard var keyring = KernelKeyring(storage: storage) else {
    Issue.record("keyring storage refused")
    return
  }
  var root = [UInt8](repeating: 0x51, count: 32)
  guard let parent = root.withUnsafeMutableBytes({
    keyring.install(material: $0, as: .derivation)
  }) else {
    Issue.record("root key not installed")
    return
  }
  let context = Array("probe device".utf8)
  guard let classical = context.withUnsafeBytes({
    keyring.derive(from: parent, context: $0, as: .signing)
  }), let postQuantum = context.withUnsafeBytes({
    keyring.derive(from: parent, context: $0, as: .postQuantumSigning)
  }) else {
    Issue.record("device key halves not derived")
    return
  }

  var edPublic = [UInt8](repeating: 0, count: 32)
  var mlPublic = [UInt8](repeating: 0, count: 1952)
  var keyWork = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
  let publicKeysCopied = edPublic.withUnsafeMutableBytes { edOut in
    keyring.copyPublicKey(of: classical, into: edOut)
  } && mlPublic.withUnsafeMutableBytes { mlOut in
    keyWork.withUnsafeMutableBufferPointer { work in
      keyring.copyPostQuantumPublicKey(of: postQuantum, into: mlOut, work: work)
    }
  }
  guard publicKeysCopied else {
    Issue.record("public key halves not copied")
    return
  }

  let random = [UInt8](repeating: 0, count: 32)
  var signWork = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
  let result = random.withUnsafeBytes { randomBytes in
    signWork.withUnsafeMutableBufferPointer { work in
      buildAndSignProbeWithKeyring(
        source: source, kit: kit, architecture: .x64, hook: .packet, hookIdentifier: 443,
        train: ProbeTrainVersion(year: 26, month: 11, week: 1),
        hardening: ProbeHardeningPolicy.minimumWord(for: .x64),
        keyring: keyring, classicalKey: classical, postQuantumKey: postQuantum,
        random: randomBytes, work: work)
    }
  }
  guard case .success(let signed) = result else {
    if case .failure(.compiler) = result { return }  // This host has no embedded x64 compiler.
    Issue.record("keyring did not sign the verified probe: \(result)")
    return
  }

  var message: [UInt8] = []
  guard writeProbeSigningInput(
    imageLength: UInt64(signed.image.count), imageByte: { signed.image[Int($0)] },
    write: { index, byte in
      guard index == UInt64(message.count) else { return false }
      message.append(byte)
      return true
    })
  else {
    Issue.record("signing input not canonical")
    return
  }
  let edSignature = Array(signed.signature.prefix(64))
  let mlSignature = Array(signed.signature.dropFirst(64))
  let classicalValid = edPublic.withUnsafeBytes { key in
    edSignature.withUnsafeBytes { signature in
      message.withUnsafeBytes { ed25519Verify(publicKey: key, signature: signature, message: $0) }
    }
  }
  let postQuantumValid = mlPublic.withUnsafeBytes { key in
    mlSignature.withUnsafeBytes { signature in
      message.withUnsafeBytes { message in
        signWork.withUnsafeMutableBufferPointer { work in
          verifyMLDSA65(
            key: key, message: message, context: UnsafeRawBufferPointer(start: nil, count: 0),
            signature: signature, work: work)
        }
      }
    }
  }
  #expect(classicalValid)
  #expect(postQuantumValid)

  func audit(_ candidate: ProbeSignedBuild) -> Bool {
    var auditWork = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    return edPublic.withUnsafeBytes { edKey in
      mlPublic.withUnsafeBytes { mlKey in
        auditWork.withUnsafeMutableBufferPointer { work in
          verifyProbeSignedBuild(
            candidate, ed25519PublicKey: edKey, mldsa65PublicKey: mlKey, work: work)
        }
      }
    }
  }
  #expect(audit(signed))

  // Verification is of the complete compile result, not of the signature
  // alone. Evidence bytes are outside the image signature precisely because
  // they are bound by SHA-256; changing one binding byte, the convenience
  // text copy or the claimed cost must therefore falsify the whole tuple even
  // though the detached image signature still verifies.
  var corruptedArtifact = signed.artifact
  corruptedArtifact[corruptedArtifact.count - 1] ^= 1
  #expect(
    !audit(
      ProbeSignedBuild(
        artifact: corruptedArtifact, image: signed.image, signature: signed.signature,
        text: signed.text, entryOffset: signed.entryOffset,
        worstCaseCost: signed.worstCaseCost, stackBytes: signed.stackBytes)))

  var corruptedText = signed.text
  corruptedText[0] ^= 1
  #expect(
    !audit(
      ProbeSignedBuild(
        artifact: signed.artifact, image: signed.image, signature: signed.signature,
        text: corruptedText, entryOffset: signed.entryOffset,
        worstCaseCost: signed.worstCaseCost, stackBytes: signed.stackBytes)))

  #expect(
    !audit(
      ProbeSignedBuild(
        artifact: signed.artifact, image: signed.image, signature: signed.signature,
        text: signed.text, entryOffset: signed.entryOffset,
        worstCaseCost: signed.worstCaseCost + 1, stackBytes: signed.stackBytes)))

  // The stack depth is not a hint outside the evidence chain either: the
  // compile binding covers it, so a smaller or larger claimed depth falsifies
  // the tuple even though artifact terms, text and image signature are intact.
  #expect(
    !audit(
      ProbeSignedBuild(
        artifact: signed.artifact, image: signed.image, signature: signed.signature,
        text: signed.text, entryOffset: signed.entryOffset,
        worstCaseCost: signed.worstCaseCost, stackBytes: signed.stackBytes + 8)))
  var wrongEdPublic = edPublic
  wrongEdPublic[0] ^= 1
  let wrongKeyAccepted = wrongEdPublic.withUnsafeBytes { edKey in
    mlPublic.withUnsafeBytes { mlKey in
      signWork.withUnsafeMutableBufferPointer { work in
        verifyProbeSignedBuild(
          signed, ed25519PublicKey: edKey, mldsa65PublicKey: mlKey, work: work)
      }
    }
  }
  #expect(!wrongKeyAccepted)
}

@Test func publicKeyVerifiedSigningRejectsMalformedIdentityBeforeCompiling() {
  var edInvoked = false
  var work = [Int32](repeating: 0, count: 2048)
  let shortEd = [UInt8](repeating: 1, count: 31)
  let mlPublic = [UInt8](repeating: 2, count: 1952)
  let result = shortEd.withUnsafeBytes { edKey in
    mlPublic.withUnsafeBytes { mlKey in
      work.withUnsafeMutableBufferPointer { work in
        buildAndSignProbeWithPublicKeyVerification(
          source: "missing.swift", kit: "missing-kit.swift", architecture: .x64,
          hook: .packet, hookIdentifier: 1,
          train: ProbeTrainVersion(year: 26, month: 11, week: 1),
          hardening: ProbeHardeningPolicy.minimumWord(for: .x64),
          ed25519Sign: { _ in
            edInvoked = true
            return nil
          },
          mldsa65Sign: { _ in nil },
          ed25519PublicKey: edKey, mldsa65PublicKey: mlKey,
          verificationWork: work)
      }
    }
  }
  guard case .failure(.signing(.signingFailed)) = result else {
    Issue.record("malformed public identity reached compilation: \(result)")
    return
  }
  #expect(!edInvoked)
}

@Test func keyringSigningRequiresOneCanonicalDeviceKeyPairBeforeCompiling() {
  let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 6)
  defer { storage.deallocate() }
  guard var keyring = KernelKeyring(storage: storage) else {
    Issue.record("keyring storage refused")
    return
  }
  var seed = [UInt8](repeating: 3, count: 32)
  guard let signing = seed.withUnsafeMutableBytes({
    keyring.install(material: $0, as: .signing)
  }) else {
    Issue.record("signing key not installed")
    return
  }
  var authenticationSeed = [UInt8](repeating: 4, count: 32)
  guard let authentication = authenticationSeed.withUnsafeMutableBytes({
    keyring.install(material: $0, as: .authentication)
  }) else {
    Issue.record("authentication key not installed")
    return
  }
  let random = [UInt8](repeating: 0, count: 32)
  var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
  let result = random.withUnsafeBytes { randomBytes in
    work.withUnsafeMutableBufferPointer { work in
      buildAndSignProbeWithKeyring(
        source: "missing.swift", kit: "missing-kit.swift", architecture: .x64,
        hook: .packet, hookIdentifier: 1,
        train: ProbeTrainVersion(year: 26, month: 11, week: 1),
        hardening: ProbeHardeningPolicy.minimumWord(for: .x64),
        keyring: keyring, classicalKey: signing, postQuantumKey: authentication,
        random: randomBytes, work: work)
    }
  }
  guard case .failure(.signing(.signingFailed)) = result else {
    Issue.record("a non-pair reached compilation: \(result)")
    return
  }
}

@Test func signedBuildAttachWireIsExactlyTheImageThenDetachedSignature() {
  let build = ProbeSignedBuild(
    artifact: [0xaa], image: [1, 2, 3, 4], signature: [UInt8](repeating: 0x51, count: 3373),
    text: [2, 3], entryOffset: 0, worstCaseCost: 9, stackBytes: 16)
  let wire = build.attachWire
  #expect(wire?.count == 4 + 3373)
  #expect(wire?.prefix(4).map { $0 } == [1, 2, 3, 4])
  #expect(wire?[4] == 0x51)
  #expect(wire?.suffix(1).first == 0x51)

  let malformed = ProbeSignedBuild(
    artifact: [], image: [1], signature: [0x51], text: [], entryOffset: 0,
    worstCaseCost: 0, stackBytes: 0)
  #expect(malformed.attachWire == nil)

  var written = 0
  #expect(
    writeProbeSignedBuildAttachWire(build, write: { index, byte in
      written += 1
      return index == UInt64(written - 1) && byte == (index < 4 ? build.image[Int(index)] : 0x51)
    }))
  #expect(written == 4 + 3373)
}
