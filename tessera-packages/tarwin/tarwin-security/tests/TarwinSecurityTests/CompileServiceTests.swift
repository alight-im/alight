import XCTest

@testable import TarwinSecurity

final class CompileServiceTests: XCTestCase {
  private let userRW = MappingRights(writable: true, executable: false, user: true)
  private let userRX = MappingRights(writable: false, executable: true, user: true)
  private let userRWX = MappingRights(writable: true, executable: true, user: true)
  private let userR = MappingRights(writable: false, executable: false, user: true)
  private let train = TarwinTrainVersion(year: 26, month: 11, week: 1)!
  private let digest = Measurement256(w0: 1, w1: 2, w2: 3, w3: 4)
  private let dynamicMask = UInt64(1) << KernelEntitlement.dynamicTIR.rawValue

  private func heldRole(process: UInt64 = 7) -> CompileServiceRole {
    var role = CompileServiceRole()
    XCTAssertEqual(
      role.assign(
        process: process, launchAuthority: true, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false), .assigned)
    return role
  }

  private func sealedObject(
    kind: SealedCodeKind, role: CompileServiceRole, process: UInt64 = 7
  ) -> SealedCodeObject {
    let proof = role.proof(for: process)!
    var object = SealedCodeObject(
      id: 1, kind: kind, architecture: .aarch64, pageCount: 4, creator: proof, role: role)!
    XCTAssertEqual(object.freeze(by: proof, role: role), .frozen)
    XCTAssertEqual(
      object.seal(by: proof, role: role, train: train, digest: digest) { _ in true }, .sealed)
    return object
  }

  func testRoleIsGrantedOnlyWithLaunchAuthorityToATrustedSystemImage() {
    var role = CompileServiceRole()
    XCTAssertFalse(role.isHeld)
    XCTAssertEqual(
      role.assign(
        process: 0, launchAuthority: true, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false), .invalidProcess)
    XCTAssertEqual(
      role.assign(
        process: 7, launchAuthority: false, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false), .notAuthorized)
    XCTAssertEqual(
      role.assign(
        process: 7, launchAuthority: true, signer: .release, systemProfile: false,
        certifiedInstallation: true, signerRevoked: false), .notAuthorized)
    XCTAssertEqual(
      role.assign(
        process: 7, launchAuthority: true, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: true), .notAuthorized)
    for signer in [SigningRole.developer, .device] {
      XCTAssertEqual(
        role.assign(
          process: 7, launchAuthority: true, signer: signer, systemProfile: true,
          certifiedInstallation: false, signerRevoked: false), .notAuthorized)
    }
    // The user's platform key stands in for the release key on a standard
    // installation only.
    XCTAssertEqual(
      role.assign(
        process: 7, launchAuthority: true, signer: .enrolledPlatform, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false), .notAuthorized)
    XCTAssertFalse(role.isHeld)
    XCTAssertNil(role.proof(for: 7))
    XCTAssertEqual(
      role.assign(
        process: 7, launchAuthority: true, signer: .enrolledPlatform, systemProfile: true,
        certifiedInstallation: false, signerRevoked: false), .assigned)
    XCTAssertTrue(role.isHeld)
  }

  func testThereIsOneHolderAndItsProofDiesWithIt() {
    var role = heldRole()
    let first = role.proof(for: 7)!
    XCTAssertTrue(role.holds(first))
    XCTAssertNil(role.proof(for: 8))
    XCTAssertEqual(
      role.assign(
        process: 8, launchAuthority: true, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false), .alreadyHeld)
    XCTAssertFalse(role.processExited(8))
    XCTAssertTrue(role.processExited(7))
    XCTAssertFalse(role.holds(first))
    // The same process identifier relaunched is a new holder; the old proof
    // stays dead.
    XCTAssertEqual(
      role.assign(
        process: 7, launchAuthority: true, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false), .assigned)
    XCTAssertFalse(role.holds(first))
    XCTAssertTrue(role.holds(role.proof(for: 7)!))
  }

  func testOnlyTheRoleHolderCreatesAndWritesCodeObjects() {
    var role = heldRole()
    let proof = role.proof(for: 7)!
    var object = SealedCodeObject(
      id: 1, kind: .shippedTIR, architecture: .x64, pageCount: 2, creator: proof, role: role)!
    XCTAssertEqual(object.state, .filling)
    XCTAssertTrue(object.writePermitted(by: proof, role: role))
    XCTAssertTrue(object.mapWritable(wanted: userRW, by: proof, role: role))
    // Writable and executable together is never admitted, even for the holder.
    XCTAssertFalse(object.mapWritable(wanted: userRWX, by: proof, role: role))
    XCTAssertEqual(
      object.mapExecutable(
        wanted: userRX, localDevice: true, targetSignedMask: 0, targetJobCeiling: 0), .notSealed)
    XCTAssertFalse(object.mapReadOnlyPermitted(wanted: userR))

    // After the holder exits nobody can create, write or seal.
    XCTAssertTrue(role.processExited(7))
    XCTAssertFalse(object.writePermitted(by: proof, role: role))
    XCTAssertFalse(object.mapWritable(wanted: userRW, by: proof, role: role))
    XCTAssertEqual(object.freeze(by: proof, role: role), .notRoleHolder)
    let none = SealedCodeObject(
      id: 2, kind: .shippedTIR, architecture: .x64, pageCount: 2, creator: proof, role: role)
    XCTAssertTrue(none == nil)

    // A successor holder cannot finish its predecessor's object.
    XCTAssertEqual(
      role.assign(
        process: 9, launchAuthority: true, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false), .assigned)
    let successor = role.proof(for: 9)!
    XCTAssertFalse(object.writePermitted(by: successor, role: role))
    XCTAssertEqual(object.freeze(by: successor, role: role), .notRoleHolder)
  }

  func testSealingClosesWritesBeforeAnyExecutableMappingExists() {
    let role = heldRole()
    let proof = role.proof(for: 7)!
    var object = SealedCodeObject(
      id: 1, kind: .shippedTIR, architecture: .rv64, pageCount: 3, creator: proof, role: role)!
    XCTAssertTrue(object.mapWritable(wanted: userRW, by: proof, role: role))
    XCTAssertEqual(object.freeze(by: proof, role: role), .writableMappingsRemain)
    XCTAssertEqual(
      object.seal(by: proof, role: role, train: train, digest: digest) { _ in true }, .wrongState)
    XCTAssertTrue(object.unmapWritable())
    XCTAssertFalse(object.unmapWritable())
    XCTAssertEqual(object.freeze(by: proof, role: role), .frozen)
    XCTAssertEqual(object.state, .frozen)
    // Frozen: no writer, not yet executable.
    XCTAssertFalse(object.writePermitted(by: proof, role: role))
    XCTAssertFalse(object.mapWritable(wanted: userRW, by: proof, role: role))
    XCTAssertEqual(object.freeze(by: proof, role: role), .wrongState)
    XCTAssertEqual(
      object.mapExecutable(
        wanted: userRX, localDevice: true, targetSignedMask: 0, targetJobCeiling: 0), .notSealed)
    XCTAssertTrue(object.mapReadOnlyPermitted(wanted: userR))
    XCTAssertFalse(object.mapReadOnlyPermitted(wanted: userRW))
    XCTAssertFalse(object.mapReadOnlyPermitted(wanted: userRX))

    XCTAssertEqual(
      object.seal(by: proof, role: role, train: train, digest: digest) { _ in true }, .sealed)
    XCTAssertEqual(object.state, .sealed)
    XCTAssertEqual(object.digest, digest)
    XCTAssertFalse(object.writePermitted(by: proof, role: role))
    XCTAssertFalse(object.mapWritable(wanted: userRW, by: proof, role: role))
    XCTAssertEqual(
      object.seal(by: proof, role: role, train: train, digest: digest) { _ in true }, .wrongState)
  }

  func testDeviceSignatureCoversExactlyTheMeasuredSeal() throws {
    let role = heldRole()
    let proof = role.proof(for: 7)!
    let seed = [UInt8](repeating: 0x42, count: 32)
    var publicKey = [UInt8](repeating: 0, count: 32)
    var signature = [UInt8](repeating: 0, count: 64)
    var expected = [UInt8](repeating: 0, count: sealedCodeTranscriptByteCount)
    XCTAssertTrue(
      expected.withUnsafeMutableBytes {
        writeSealedCodeTranscript(
          kind: .dynamicTIR, architecture: .aarch64, train: train, pageBytes: 16384,
          pageCount: 4, digest: digest, into: $0)
      })
    let signed: Bool? = seed.withUnsafeBytes { seedBytes in
      withEd25519SigningKey(seed: seedBytes) { key in
        publicKey.withUnsafeMutableBytes { key.copyPublicKey(into: $0) }
          && expected.withUnsafeBytes { message in
            signature.withUnsafeMutableBytes { key.sign(message, into: $0) }
          }
      }
    }
    XCTAssertEqual(signed, true)
    func verify(_ transcript: UnsafeRawBufferPointer) -> Bool {
      publicKey.withUnsafeBytes { key in
        signature.withUnsafeBytes { ed25519Verify(publicKey: key, signature: $0, message: transcript) }
      }
    }

    // The signature was made over a four-page dynamic aarch64 object with
    // this digest in this train. Any other measured fact fails the seal.
    func attempt(
      kind: SealedCodeKind = .dynamicTIR, architecture: CpuArchitecture = .aarch64,
      pageCount: UInt64 = 4, digest measured: Measurement256, train sealTrain: TarwinTrainVersion
    ) -> (SealedCodeSealResult, SealedCodeState) {
      var object = SealedCodeObject(
        id: 1, kind: kind, architecture: architecture, pageCount: pageCount, creator: proof,
        role: role)!
      XCTAssertEqual(object.freeze(by: proof, role: role), .frozen)
      let result = object.seal(
        by: proof, role: role, train: sealTrain, digest: measured, verifyDeviceSignature: verify)
      return (result, object.state)
    }
    XCTAssertTrue(attempt(digest: digest, train: train) == (.sealed, .sealed))
    let otherDigest = Measurement256(w0: 1, w1: 2, w2: 3, w3: 5)
    let otherTrain = TarwinTrainVersion(year: 26, month: 11, week: 2)!
    XCTAssertTrue(attempt(digest: otherDigest, train: train) == (.signatureInvalid, .invalid))
    XCTAssertTrue(attempt(digest: digest, train: otherTrain) == (.signatureInvalid, .invalid))
    XCTAssertTrue(
      attempt(kind: .shippedTIR, digest: digest, train: train) == (.signatureInvalid, .invalid))
    XCTAssertTrue(
      attempt(architecture: .x64, digest: digest, train: train) == (.signatureInvalid, .invalid))
    XCTAssertTrue(
      attempt(pageCount: 5, digest: digest, train: train) == (.signatureInvalid, .invalid))
  }

  /// The whole device path: both halves of a keyring-held device key sign
  /// the seal, and the seal holds only when both halves verify under this
  /// device's public identity.
  func testSealHoldsOnlyUnderThisDevicesHybridSignature() {
    let role = heldRole()
    let proof = role.proof(for: 7)!
    let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 8)
    defer { storage.deallocate() }
    var keyring = KernelKeyring(storage: storage)!
    var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    func device(_ byte: UInt8) -> (classical: UInt64, postQuantum: UInt64, publicKey: [UInt8]) {
      var root = [UInt8](repeating: byte, count: 32)
      let parent = root.withUnsafeMutableBytes { keyring.install(material: $0, as: .derivation) }!
      let context = Array("device".utf8)
      let classical = context.withUnsafeBytes {
        keyring.derive(from: parent, context: $0, as: .signing)
      }!
      let postQuantum = context.withUnsafeBytes {
        keyring.derive(from: parent, context: $0, as: .postQuantumSigning)
      }!
      var publicKey = [UInt8](repeating: 0, count: devicePublicKeyByteCount)
      XCTAssertTrue(
        publicKey.withUnsafeMutableBytes { publicKey in
          work.withUnsafeMutableBufferPointer {
            keyring.copyDevicePublicKey(
              classical: classical, postQuantum: postQuantum, into: publicKey, work: $0)
          }
        })
      return (classical, postQuantum, publicKey)
    }
    let here = device(0x11)
    let elsewhere = device(0x22)

    var transcript = [UInt8](repeating: 0, count: sealedCodeTranscriptByteCount)
    XCTAssertTrue(
      transcript.withUnsafeMutableBytes {
        writeSealedCodeTranscript(
          kind: .dynamicTIR, architecture: .aarch64, train: train, pageBytes: 16384,
          pageCount: 4, digest: digest, into: $0)
      })
    var signature = [UInt8](repeating: 0, count: deviceSignatureByteCount)
    let random = [UInt8](repeating: 0x5A, count: 32)
    func sign(classical: UInt64, postQuantum: UInt64) -> Bool {
      transcript.withUnsafeBytes { message in
        random.withUnsafeBytes { random in
          signature.withUnsafeMutableBytes { signature in
            work.withUnsafeMutableBufferPointer {
              keyring.signAsDevice(
                message, classical: classical, postQuantum: postQuantum, random: random,
                into: signature, work: $0)
            }
          }
        }
      }
    }
    // The halves are not interchangeable, and a refused signing leaves nothing.
    XCTAssertFalse(sign(classical: here.postQuantum, postQuantum: here.classical))
    XCTAssertFalse(sign(classical: here.classical, postQuantum: here.classical))
    XCTAssertTrue(signature.allSatisfy { $0 == 0 })
    XCTAssertTrue(sign(classical: here.classical, postQuantum: here.postQuantum))

    func seal(_ signature: [UInt8], under publicKey: [UInt8]) -> SealedCodeSealResult {
      var object = SealedCodeObject(
        id: 1, kind: .dynamicTIR, architecture: .aarch64, pageCount: 4, creator: proof,
        role: role)!
      XCTAssertEqual(object.freeze(by: proof, role: role), .frozen)
      var verifyWork = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
      return object.seal(by: proof, role: role, train: train, digest: digest) { message in
        publicKey.withUnsafeBytes { publicKey in
          signature.withUnsafeBytes { signature in
            verifyWork.withUnsafeMutableBufferPointer {
              deviceSignatureValid(
                publicKey: publicKey, message: message, signature: signature, work: $0)
            }
          }
        }
      }
    }
    XCTAssertEqual(seal(signature, under: here.publicKey), .sealed)
    XCTAssertEqual(seal(signature, under: elsewhere.publicKey), .signatureInvalid)
    // Each half is needed: break one and keep the other.
    var classicalBroken = signature
    classicalBroken[10] ^= 1
    XCTAssertEqual(seal(classicalBroken, under: here.publicKey), .signatureInvalid)
    var postQuantumBroken = signature
    postQuantumBroken[64 + 100] ^= 1
    XCTAssertEqual(seal(postQuantumBroken, under: here.publicKey), .signatureInvalid)
    // A signature whose post-quantum half comes from another device.
    let genuine = signature
    XCTAssertTrue(sign(classical: here.classical, postQuantum: elsewhere.postQuantum))
    XCTAssertEqual(seal(signature, under: here.publicKey), .signatureInvalid)
    XCTAssertEqual(seal([UInt8](genuine.dropLast()), under: here.publicKey), .signatureInvalid)
  }

  func testFailedSealIsNeverExecutable() {
    let role = heldRole()
    let proof = role.proof(for: 7)!
    var object = SealedCodeObject(
      id: 1, kind: .shippedTIR, architecture: .x64, pageCount: 1, creator: proof, role: role)!
    XCTAssertEqual(object.freeze(by: proof, role: role), .frozen)
    XCTAssertEqual(
      object.seal(by: proof, role: role, train: train, digest: digest) { _ in false },
      .signatureInvalid)
    XCTAssertEqual(object.state, .invalid)
    XCTAssertEqual(
      object.seal(by: proof, role: role, train: train, digest: digest) { _ in true }, .wrongState)
    XCTAssertEqual(
      object.mapExecutable(
        wanted: userRX, localDevice: true, targetSignedMask: ~0, targetJobCeiling: ~0),
      .notSealed)
    XCTAssertFalse(object.mapReadOnlyPermitted(wanted: userR))
    XCTAssertNil(object.pageIn(0) { _, _ in true })
  }

  func testExecutableMappingsAreReadExecuteOnThisDeviceWithTheEntitlement() {
    let role = heldRole()
    var shipped = sealedObject(kind: .shippedTIR, role: role)
    XCTAssertEqual(
      shipped.mapExecutable(
        wanted: userRWX, localDevice: true, targetSignedMask: 0, targetJobCeiling: 0),
      .rightsRefused)
    XCTAssertEqual(
      shipped.mapExecutable(
        wanted: userRW, localDevice: true, targetSignedMask: 0, targetJobCeiling: 0),
      .rightsRefused)
    XCTAssertEqual(
      shipped.mapExecutable(
        wanted: MappingRights(writable: false, executable: true, user: false),
        localDevice: true, targetSignedMask: 0, targetJobCeiling: 0), .rightsRefused)
    XCTAssertEqual(
      shipped.mapExecutable(
        wanted: userRX, localDevice: false, targetSignedMask: 0, targetJobCeiling: 0),
      .notLocalDevice)
    // Code generated from shipped TIR needs no entitlement.
    XCTAssertEqual(
      shipped.mapExecutable(
        wanted: userRX, localDevice: true, targetSignedMask: 0, targetJobCeiling: 0), .mapped)
    XCTAssertEqual(shipped.executableMappings, 1)
    XCTAssertTrue(shipped.unmapExecutable())
    XCTAssertFalse(shipped.unmapExecutable())

    var dynamic = sealedObject(kind: .dynamicTIR, role: role)
    XCTAssertEqual(
      dynamic.mapExecutable(
        wanted: userRX, localDevice: true, targetSignedMask: 0, targetJobCeiling: ~0),
      .entitlementMissing)
    // The job ceiling removes an entitlement the image was signed with.
    XCTAssertEqual(
      dynamic.mapExecutable(
        wanted: userRX, localDevice: true, targetSignedMask: dynamicMask, targetJobCeiling: 0),
      .entitlementMissing)
    XCTAssertEqual(
      dynamic.mapExecutable(
        wanted: userRX, localDevice: true, targetSignedMask: dynamicMask,
        targetJobCeiling: dynamicMask), .mapped)
    XCTAssertEqual(dynamic.executableMappings, 1)
  }

  func testSealedCodeOutlivesTheServiceThatSealedIt() {
    var role = heldRole()
    var object = sealedObject(kind: .shippedTIR, role: role)
    XCTAssertTrue(role.processExited(7))
    // The code cache keeps serving sealed, signed code across a restart of
    // the service; nothing can write it in the meantime.
    XCTAssertEqual(
      object.mapExecutable(
        wanted: userRX, localDevice: true, targetSignedMask: 0, targetJobCeiling: 0), .mapped)
    XCTAssertEqual(
      role.assign(
        process: 9, launchAuthority: true, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false), .assigned)
    let successor = role.proof(for: 9)!
    XCTAssertFalse(object.writePermitted(by: successor, role: role))
    XCTAssertFalse(object.mapWritable(wanted: userRW, by: successor, role: role))
  }

  func testATamperedPageInvalidatesTheObjectForEveryone() {
    let role = heldRole()
    var object = sealedObject(kind: .shippedTIR, role: role)
    var seenRoot: Measurement256?
    XCTAssertEqual(
      object.pageIn(0) { _, root in
        seenRoot = root
        return true
      }, .prepared)
    XCTAssertEqual(seenRoot, digest)
    XCTAssertNil(object.pageIn(4) { _, _ in true })
    XCTAssertEqual(object.pageIn(2) { _, _ in false }, .invalidated(.codeSignatureInvalid))
    XCTAssertEqual(object.state, .invalid)
    // No page is published again, even one that would verify.
    XCTAssertEqual(object.pageIn(0) { _, _ in true }, .alreadyInvalid)
    XCTAssertEqual(
      object.mapExecutable(
        wanted: userRX, localDevice: true, targetSignedMask: 0, targetJobCeiling: 0), .notSealed)
  }

  func testTranscriptDistinguishesEveryField() {
    func transcript(
      _ kind: SealedCodeKind, _ architecture: CpuArchitecture, _ sealTrain: TarwinTrainVersion,
      _ pageBytes: UInt32, _ pageCount: UInt64, _ measured: Measurement256
    ) -> [UInt8] {
      var bytes = [UInt8](repeating: 0xff, count: sealedCodeTranscriptByteCount)
      XCTAssertTrue(
        bytes.withUnsafeMutableBytes {
          writeSealedCodeTranscript(
            kind: kind, architecture: architecture, train: sealTrain, pageBytes: pageBytes,
            pageCount: pageCount, digest: measured, into: $0)
        })
      return bytes
    }
    let base = transcript(.shippedTIR, .x64, train, 4096, 9, digest)
    XCTAssertEqual(base, transcript(.shippedTIR, .x64, train, 4096, 9, digest))
    let variants = [
      transcript(.dynamicTIR, .x64, train, 4096, 9, digest),
      transcript(.shippedTIR, .rv64, train, 4096, 9, digest),
      transcript(.shippedTIR, .x64, TarwinTrainVersion(year: 27, month: 11, week: 1)!, 4096, 9, digest),
      transcript(.shippedTIR, .x64, TarwinTrainVersion(year: 26, month: 12, week: 1)!, 4096, 9, digest),
      transcript(.shippedTIR, .x64, TarwinTrainVersion(year: 26, month: 11, week: 2)!, 4096, 9, digest),
      transcript(.shippedTIR, .x64, train, 16384, 9, digest),
      transcript(.shippedTIR, .x64, train, 4096, 10, digest),
      transcript(.shippedTIR, .x64, train, 4096, 9, Measurement256(w0: 0, w1: 2, w2: 3, w3: 4)),
      transcript(.shippedTIR, .x64, train, 4096, 9, Measurement256(w0: 1, w1: 2, w2: 3, w3: 0)),
    ]
    for (index, variant) in variants.enumerated() {
      XCTAssertNotEqual(variant, base, "variant \(index)")
    }
    XCTAssertEqual(Set(variants).count, variants.count)
    var short = [UInt8](repeating: 0, count: sealedCodeTranscriptByteCount - 1)
    XCTAssertFalse(
      short.withUnsafeMutableBytes {
        writeSealedCodeTranscript(
          kind: .shippedTIR, architecture: .x64, train: train, pageBytes: 4096, pageCount: 9,
          digest: digest, into: $0)
      })
  }

  // Scale benchmark (repository performance rule): role checks, mapping
  // admission and page-in are constant work per call, independent of how
  // many mappings or earlier page-ins an object has seen.
  func testMappingAndPageInCostDoesNotGrowWithHistory() {
    let role = heldRole()
    var object = sealedObject(kind: .dynamicTIR, role: role)
    func round(_ count: Int) -> UInt64 {
      let start = DispatchTime.now().uptimeNanoseconds
      for i in 0..<count {
        XCTAssertEqual(
          object.mapExecutable(
            wanted: userRX, localDevice: true, targetSignedMask: dynamicMask,
            targetJobCeiling: dynamicMask), .mapped)
        XCTAssertEqual(object.pageIn(UInt64(i & 3)) { _, _ in true }, .prepared)
      }
      return DispatchTime.now().uptimeNanoseconds - start
    }
    _ = round(10_000)
    let early = round(200_000)
    _ = round(600_000)
    let late = round(200_000)
    XCTAssertEqual(object.executableMappings, 1_010_000)
    XCTAssertLessThan(late, early * 4 + 50_000_000, "admission cost grew with mapping history")
  }
}
