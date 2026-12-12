import Foundation
import TarwinProbe
import TarwinProbeVerified
import Testing

private func withVerificationTrust<R>(
  _ keys: VerifiedDeviceKeyFixture,
  thisDevice: Bool = true,
  keyRevoked: Bool = false,
  admissionTrain: ProbeTrainVersion? = verifiedTestTrain,
  imageRevoked: @escaping (ProbeBuildIdentifier) -> Bool = { _ in false },
  maximumImageBytes: UInt64 = 8192,
  _ body: (ProbeMemoryVerificationTrust, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<Int32>) -> R
) -> R {
  keys.edPublic.withUnsafeBytes { ed in
    keys.mlPublic.withUnsafeBytes { ml in
      let trust = ProbeMemoryVerificationTrust(
        ed25519Key: ed, mldsa65Key: ml, thisDevice: thisDevice,
        keyRevoked: keyRevoked, admissionTrain: admissionTrain, imageRevoked: imageRevoked)
      let scratchBytes = Int(ProbeSignatureVerifier<ProbeMemoryVerificationTrust>.scratchBytes(
        imageBytes: maximumImageBytes)!)
      let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: scratchBytes, alignment: 16)
      scratch.initializeMemory(as: UInt8.self, repeating: 0)
      let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)
      work.initialize(repeating: 0)
      defer {
        scratch.deallocate()
        work.deallocate()
      }
      return body(trust, scratch, work)
    }
  }
}

@Test func aValidHybridSignatureAdmitsExactlyTheCanonicalImage() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let wire = try #require(keys.signedWire(image: image))
  withVerificationTrust(keys) { trust, scratch, work in
    guard let verifier = ProbeSignatureVerifier(
      trust: trust, maximumImageBytes: 8192, scratch: scratch, work: work)
    else {
      Issue.record("verifier workspace refused")
      return
    }
    let admission = wire.withUnsafeBytes {
      admitVerifiedProbeAttachWire(
        $0, verifier: verifier, architecture: .x64,
        hardening: verifiedTestHardening, train: verifiedTestTrain)
    }
    guard case .admitted(let admitted) = admission else {
      Issue.record("signed canonical image refused: \(admission)")
      return
    }
    #expect(admitted.layout.executableBytes == UInt64(verifiedX64Text.count))
    #expect(admitted.manifest.hookIdentifier == ProbeCanonicalHookSet.kernelWide.audit)
    var scratchHash = ProbeBlake3Scratch()
    let identifier = image.withUnsafeBytes { probeBlake3($0, scratch: &scratchHash) }
    #expect(admitted.buildIdentifier == identifier)
    #expect(verifiedProbeImageMatchesAttachment(admitted, hook: .audit, hookIdentifier: ProbeCanonicalHookSet.kernelWide.audit, mapCount: 0))
    #expect(!verifiedProbeImageMatchesAttachment(admitted, hook: .tracepoint, hookIdentifier: ProbeCanonicalHookSet.kernelWide.audit, mapCount: 0))
    #expect(
      !verifiedProbeImageMatchesAttachment(
        admitted, hook: .audit, hookIdentifier: ProbeCanonicalHookSet.kernelWide.audit + 1,
        mapCount: 0))
  }
}

@Test func validlySignedForeignTargetImagesAuthenticateThenFailTargetInspection() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let targets: [(ProbeArchitecture, [UInt8])] = [
    // bti c; ret
    (.aarch64, [0x5f, 0x24, 0x03, 0xd5, 0xc0, 0x03, 0x5f, 0xd6]),
    // lpad 0; ret (jalr x0, 0(ra))
    (.rv64, [0x17, 0x00, 0x00, 0x00, 0x67, 0x80, 0x00, 0x00]),
  ]
  for (architecture, text) in targets {
    let hardening = ProbeHardeningPolicy.minimumWord(for: architecture)
    let image = try #require(
      canonicalProbeImage(
        hardening: hardening, architecture: architecture, text: text))
    let wire = try #require(keys.signedWire(image: image))
    withVerificationTrust(keys) { trust, scratch, work in
      guard let verifier = ProbeSignatureVerifier(
        trust: trust, maximumImageBytes: 8192, scratch: scratch, work: work)
      else {
        Issue.record("verifier workspace refused")
        return
      }
      let signature = Array(wire[image.count...])
      let standing = image.withUnsafeBytes { imageBuffer in
        signature.withUnsafeBytes { signatureBuffer in
          unsafe verifier.verify(image: imageBuffer, signature: signatureBuffer)
        }
      }
      if case .authentic = standing {
        // Authentication and signed-train extraction are target-independent.
        // The later attachment inspection is where this x64 composition owns
        // the exact foreign-target mismatch.
        let admission = wire.withUnsafeBytes {
          admitVerifiedProbeAttachWire(
            $0, verifier: verifier, architecture: .x64,
            hardening: verifiedTestHardening, train: verifiedTestTrain)
        }
        #expect(admission == .malformedImage)
      } else {
        Issue.record("a validly signed \(architecture) image was not authentic: \(standing)")
      }
    }
  }
}

@Test func verificationImageAndWorkspaceExtentsAreExactAndFailBeforeEvidenceLookup() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let wire = try #require(keys.signedWire(image: image))
  var revocationLookups = 0
  withVerificationTrust(
    keys,
    imageRevoked: { _ in
      revocationLookups += 1
      return false
    },
    maximumImageBytes: UInt64(image.count)
  ) { trust, scratch, work in
    guard let verifier = ProbeSignatureVerifier(
      trust: trust, maximumImageBytes: UInt64(image.count), scratch: scratch, work: work)
    else {
      Issue.record("an exact-sized verifier workspace refused")
      return
    }

    // The boundary itself is inclusive: an image of exactly the workspace's
    // maximum is verified and admitted, not rounded out of its fixed storage.
    let exact = wire.withUnsafeBytes {
      admitVerifiedProbeAttachWire(
        $0, verifier: verifier, architecture: .x64,
        hardening: verifiedTestHardening, train: verifiedTestTrain)
    }
    guard case .admitted = exact else {
      Issue.record("an exact-sized signed image refused: \(exact)")
      return
    }
    let lookupsAfterValid = revocationLookups
    #expect(lookupsAfterValid == 2)

    let signature = Array(wire[image.count...])
    let emptyImage = UnsafeRawBufferPointer(start: nil, count: 0)
    let emptyStanding = signature.withUnsafeBytes {
      unsafe verifier.verify(image: emptyImage, signature: $0)
    }
    #expect(emptyStanding == .malformedInput)

    let oversizedImage = image + [0]
    let oversizedStanding = oversizedImage.withUnsafeBytes { imageBuffer in
      signature.withUnsafeBytes {
        unsafe verifier.verify(image: imageBuffer, signature: $0)
      }
    }
    #expect(oversizedStanding == .malformedInput)

    let shortSignatureStanding = image.withUnsafeBytes { imageBuffer in
      signature.dropLast().withUnsafeBytes {
        unsafe verifier.verify(image: imageBuffer, signature: $0)
      }
    }
    #expect(shortSignatureStanding == .malformedInput)

    // Every malformed extent is classified before the build digest and before
    // either revocation snapshot. In particular an oversized image is not a
    // signature failure: the fixed workspace boundary owns that fact.
    #expect(revocationLookups == lookupsAfterValid)
  }
}

@Test func verifierWorkspaceConstructionRequiresExactAlgorithmStorage() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  typealias Verifier = ProbeSignatureVerifier<ProbeMemoryVerificationTrust>
  let maximumImageBytes: UInt64 = 8192
  let scratchBytes = Int(Verifier.scratchBytes(imageBytes: maximumImageBytes)!)
  keys.edPublic.withUnsafeBytes { ed in
    keys.mlPublic.withUnsafeBytes { ml in
      let trust = ProbeMemoryVerificationTrust(
        ed25519Key: ed, mldsa65Key: ml, thisDevice: true,
        keyRevoked: false, admissionTrain: verifiedTestTrain, imageRevoked: { _ in false })
      let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: scratchBytes, alignment: 16)
      let shortScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: scratchBytes - 1, alignment: 16)
      let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: Verifier.workElementCount)
      let shortWork = UnsafeMutableBufferPointer<Int32>.allocate(capacity: Verifier.workElementCount - 1)
      defer {
        scratch.deallocate()
        shortScratch.deallocate()
        work.deallocate()
        shortWork.deallocate()
      }

      // Nil comparisons of the noncopyable verifier happen before the test
      // macro sees only Booleans; the macro cannot copy an optional verifier
      // into its failure representation.
      let exactWorkspace = Verifier(
        trust: trust, maximumImageBytes: maximumImageBytes, scratch: scratch, work: work) != nil
      let emptyWorkspaceRefused = Verifier(
        trust: trust, maximumImageBytes: 0, scratch: scratch, work: work) == nil
      let unrepresentableWorkspaceRefused = Verifier(
        trust: trust, maximumImageBytes: UInt64(Int.max) + 1, scratch: scratch, work: work) == nil
      let shortScratchRefused = Verifier(
        trust: trust, maximumImageBytes: maximumImageBytes, scratch: shortScratch, work: work) == nil
      let shortWorkRefused = Verifier(
        trust: trust, maximumImageBytes: maximumImageBytes, scratch: scratch, work: shortWork) == nil
      #expect(exactWorkspace)
      #expect(emptyWorkspaceRefused)
      #expect(unrepresentableWorkspaceRefused)
      #expect(shortScratchRefused)
      #expect(shortWorkRefused)
    }
  }
}

@Test func changedBytesTrustPolicyAndRevocationAreAllRefusedBeforeLoading() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let goodWire = try #require(keys.signedWire(image: image))
  var changedImage = image
  changedImage[0x1000] ^= 1
  let changedWire = try #require(keys.signedWire(image: changedImage))

  func admission(
    _ wire: [UInt8], thisDevice: Bool = true, keyRevoked: Bool = false,
    imageRevoked: @escaping (ProbeBuildIdentifier) -> Bool = { _ in false }
  ) -> ProbeWireAdmission {
    withVerificationTrust(
      keys, thisDevice: thisDevice, keyRevoked: keyRevoked, imageRevoked: imageRevoked
    ) { trust, scratch, work in
      guard let verifier = ProbeSignatureVerifier(
        trust: trust, maximumImageBytes: 8192, scratch: scratch, work: work)
      else { return .malformedWire }
      return wire.withUnsafeBytes {
        admitVerifiedProbeAttachWire(
          $0, verifier: verifier, architecture: .x64,
          hardening: verifiedTestHardening, train: verifiedTestTrain)
      }
    }
  }

  // The executable byte is signed input, so the changed image is authentic;
  // losing the endbranch marker means it no longer carries canonical train
  // facts the verifier may compare, which the pre-parse train boundary names
  // before the later structural admission parse.
  #expect(admission(changedWire) == .trainMismatch)
  #expect(admission(goodWire, thisDevice: false) == .foreignDevice)
  #expect(admission(goodWire, keyRevoked: true) == .signerRevoked)
  guard case .imageRevoked = admission(goodWire, imageRevoked: { _ in true }) else {
    Issue.record("a revoked build was not refused as revoked")
    return
  }

  var tampered = goodWire
  tampered[0x1000] ^= 1
  #expect(admission(tampered) == .signatureInvalid)
  #expect(admission(Array(goodWire.prefix(Int(ProbeDeviceSignatureLayout.bytes)))) == .malformedWire)
}

@Test func verificationRequiresExactCurrentTrainEvidence() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let wire = try #require(keys.signedWire(image: image))

  func admission(train: ProbeTrainVersion?) -> ProbeWireAdmission {
    withVerificationTrust(keys, admissionTrain: train) { trust, scratch, work in
      guard let verifier = ProbeSignatureVerifier(
        trust: trust, maximumImageBytes: 8192, scratch: scratch, work: work)
      else { return .malformedWire }
      return wire.withUnsafeBytes {
        admitVerifiedProbeAttachWire(
          $0, verifier: verifier, architecture: .x64,
          hardening: verifiedTestHardening, train: verifiedTestTrain)
      }
    }
  }

  guard case .admitted = admission(train: verifiedTestTrain) else {
    Issue.record("the current-train probe was refused")
    return
  }
  #expect(admission(train: nil) == .trainUnavailable)
  #expect(
    admission(train: ProbeTrainVersion(year: 26, month: 1, week: 2)) == .trainMismatch)

  // Authentication happens before structural trust: the same bytes with a
  // broken hybrid signature never reach train comparison at all.
  var tampered = wire
  tampered[image.count] ^= 1
  let tamperedAdmission = withVerificationTrust(
    keys, admissionTrain: ProbeTrainVersion(year: 26, month: 1, week: 2)
  ) { trust, scratch, work in
    guard let verifier = ProbeSignatureVerifier(
      trust: trust, maximumImageBytes: 8192, scratch: scratch, work: work)
    else { return ProbeWireAdmission.malformedWire }
    return tampered.withUnsafeBytes {
      admitVerifiedProbeAttachWire(
        $0, verifier: verifier, architecture: .x64,
        hardening: verifiedTestHardening, train: verifiedTestTrain)
    }
  }
  #expect(tamperedAdmission == .signatureInvalid)
}

private final class ProbeVerificationHold: @unchecked Sendable {
  private let lock = NSLock()
  private var enabled = false
  private var held = false
  let entered = DispatchSemaphore(value: 0)
  let release = DispatchSemaphore(value: 0)

  func enable() {
    lock.lock()
    enabled = true
    lock.unlock()
  }

  /// Parks the first verification-time key lookup after the workspace CAS has
  /// succeeded. Construction lookups happen before `enable`, so verifier
  /// creation itself cannot consume the one held rendezvous.
  func holdOnce() {
    lock.lock()
    let shouldHold = enabled && !held
    if shouldHold { held = true }
    lock.unlock()
    guard shouldHold else { return }
    entered.signal()
    _ = release.wait(timeout: .now() + 20)
  }

  func releaseFirst() { release.signal() }
}

private struct ProbeHeldVerificationTrust: ProbeVerificationTrust {
  let ed25519Key: UnsafeRawBufferPointer
  let mldsa65Key: UnsafeRawBufferPointer
  let admissionTrain: ProbeTrainVersion?
  let hold: ProbeVerificationHold

  func probeEd25519PublicKey() -> UnsafeRawBufferPointer {
    hold.holdOnce()
    return ed25519Key
  }

  func probeMLDSA65PublicKey() -> UnsafeRawBufferPointer { mldsa65Key }
  func probeDeviceKeyIsLocal() -> Bool { true }
  func probeDeviceKeyRevoked() -> Bool { false }
  func probeImageRevoked(_ identifier: ProbeBuildIdentifier) -> Bool { false }
  func probeAdmissionTrain() -> ProbeTrainVersion? { admissionTrain }
  func probeAdmissionFacts(image identifier: ProbeBuildIdentifier) -> ProbeAdmissionFacts? {
    guard let admissionTrain else { return nil }
    return ProbeAdmissionFacts(train: admissionTrain, deviceKeyRevoked: false, imageRevoked: false)
  }
}

private final class ProbeVerificationThread<T>: @unchecked Sendable {
  private struct Body: @unchecked Sendable { let run: () -> T }
  private let done = DispatchSemaphore(value: 0)
  private var value: T?

  init(_ body: @escaping () -> T) {
    let job = Body(run: body)
    Thread.detachNewThread {
      self.value = job.run()
      self.done.signal()
    }
  }

  func result() -> T? {
    guard done.wait(timeout: .now() + 20) == .success else {
      Issue.record("the verification thread never returned")
      return nil
    }
    return value
  }
}

private final class ProbeRevocationSequence {
  var lookups = 0
}

@Test func verificationRechecksOneAdmissionSnapshotAfterCryptography() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let wire = try #require(keys.signedWire(image: image))
  let sequence = ProbeRevocationSequence()

  // The first post-digest snapshot is clean, while the snapshot after the
  // hybrid primitives reports the build revoked. This is the same failure
  // shape as a monotone train update landing while verification is inside
  // Ed25519/ML-DSA: using only the earlier lookup would admit a probe the
  // publication current at the admission decision had already revoked.
  let admission = withVerificationTrust(
    keys,
    imageRevoked: { _ in
      sequence.lookups += 1
      return sequence.lookups > 1
    }
  ) { trust, scratch, work in
    guard let verifier = ProbeSignatureVerifier(
      trust: trust, maximumImageBytes: 8192, scratch: scratch, work: work)
    else { return ProbeWireAdmission.malformedWire }
    return wire.withUnsafeBytes {
      admitVerifiedProbeAttachWire(
        $0, verifier: verifier, architecture: .x64,
        hardening: verifiedTestHardening, train: verifiedTestTrain)
    }
  }

  guard case .imageRevoked = admission else {
    Issue.record("a revocation published during verification was missed: \(admission)")
    return
  }
  #expect(sequence.lookups == 2)
}

@Test func concurrentVerificationReportsBusyWithoutSleepingBehindCryptography() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let wire = try #require(keys.signedWire(image: image))
  let signature = Array(wire[image.count...])
  let maximumImageBytes: UInt64 = 8192
  typealias Verifier = ProbeSignatureVerifier<ProbeHeldVerificationTrust>
  let scratchBytes = Int(Verifier.scratchBytes(imageBytes: maximumImageBytes)!)

  keys.edPublic.withUnsafeBytes { ed in
    keys.mlPublic.withUnsafeBytes { ml in
      let hold = ProbeVerificationHold()
      let trust = ProbeHeldVerificationTrust(
        ed25519Key: ed, mldsa65Key: ml, admissionTrain: verifiedTestTrain, hold: hold)
      let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: scratchBytes, alignment: 16)
      scratch.initializeMemory(as: UInt8.self, repeating: 0)
      let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: Verifier.workElementCount)
      work.initialize(repeating: 0)
      defer {
        scratch.deallocate()
        work.deallocate()
      }
      guard let verifier = Verifier(
        trust: trust, maximumImageBytes: maximumImageBytes, scratch: scratch, work: work)
      else {
        Issue.record("verifier workspace refused")
        return
      }

      // Keep the noncopyable verifier in pinned storage so both system-call
      // threads name the same workspace rather than copying the appearance of
      // ownership. The first invocation is parked after its CAS succeeds but
      // before cryptography; the second must therefore fail immediately as
      // busy rather than queueing behind the fixed workspace.
      let verifierStorage = UnsafeMutablePointer<Verifier>.allocate(capacity: 1)
      verifierStorage.initialize(to: verifier)
      defer {
        verifierStorage.deinitialize(count: 1)
        verifierStorage.deallocate()
      }
      hold.enable()

      let first = ProbeVerificationThread {
        image.withUnsafeBytes { imageBuffer in
          signature.withUnsafeBytes { signatureBuffer in
            unsafe verifierStorage.pointee.verify(
              image: imageBuffer, signature: signatureBuffer)
          }
        }
      }
      guard hold.entered.wait(timeout: .now() + 20) == .success else {
        hold.releaseFirst()
        Issue.record("the first verification did not reach its held key lookup")
        return
      }

      let second = wire.withUnsafeBytes {
        admitVerifiedProbeAttachWire(
          $0, verifier: verifierStorage.pointee, architecture: .x64,
          hardening: verifiedTestHardening, train: verifiedTestTrain)
      }
      #expect(second == .busy)
      hold.releaseFirst()

      guard let firstResult = first.result() else { return }
      guard case .authentic = firstResult else {
        Issue.record("the held first verification did not complete as authentic: \(firstResult)")
        return
      }
    }
  }
}

@Test func verificationStorageOverlappingImageIsMalformedBeforeCryptography() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let wire = try #require(keys.signedWire(image: image))
  let maximumImageBytes: UInt64 = 8192
  let scratchBytes = Int(ProbeSignatureVerifier<ProbeMemoryVerificationTrust>.scratchBytes(
    imageBytes: maximumImageBytes)!)
  let signatureBytes = Int(ProbeDeviceSignatureLayout.bytes)
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: scratchBytes + image.count + signatureBytes + 64, alignment: 16)
  let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)
  defer {
    storage.deallocate()
    work.deallocate()
  }

  // The scratch extent deliberately overlaps the resident image by one byte.
  // A verifier that canonicalized into it would rewrite the evidence being
  // authenticated, so the boundary must refuse before either primitive runs.
  let imageStart = storage.baseAddress! + scratchBytes - 1
  image.withUnsafeBytes { source in
    UnsafeMutableRawBufferPointer(start: imageStart, count: image.count).copyMemory(from: source)
  }
  let signatureStart = storage.baseAddress! + scratchBytes + image.count + 32
  wire[image.count...].withUnsafeBytes { source in
    UnsafeMutableRawBufferPointer(start: signatureStart, count: signatureBytes).copyMemory(
      from: source)
  }

  keys.edPublic.withUnsafeBytes { ed in
    keys.mlPublic.withUnsafeBytes { ml in
      let trust = ProbeMemoryVerificationTrust(
        ed25519Key: ed, mldsa65Key: ml, thisDevice: true,
        keyRevoked: false, admissionTrain: verifiedTestTrain, imageRevoked: { _ in false })
      let scratch = UnsafeMutableRawBufferPointer(start: storage.baseAddress, count: scratchBytes)
      guard let verifier = ProbeSignatureVerifier(
        trust: trust, maximumImageBytes: maximumImageBytes,
        scratch: scratch, work: work)
      else {
        Issue.record("verifier workspace refused")
        return
      }
      let standing = unsafe verifier.verify(
        image: UnsafeRawBufferPointer(start: imageStart, count: image.count),
        signature: UnsafeRawBufferPointer(start: signatureStart, count: signatureBytes))
      #expect(standing == .malformedInput)
    }
  }
}

@Test func everyVerificationStoragePairOverlapIsMalformedBeforeCryptography() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let wire = try #require(keys.signedWire(image: image))
  let maximumImageBytes: UInt64 = 8192
  let scratchBytes = Int(ProbeSignatureVerifier<ProbeMemoryVerificationTrust>.scratchBytes(
    imageBytes: maximumImageBytes)!)
  let signatureBytes = Int(ProbeDeviceSignatureLayout.bytes)
  let workCount = ProbeSignatureVerifier<ProbeMemoryVerificationTrust>.workElementCount
  let labels = ["scratch", "signature", "ed25519-key", "mldsa65-key", "work", "image"]
  let spacing = 0x4000
  var pairs: [(Int, Int)] = []
  for first in 0..<labels.count {
    for second in (first + 1)..<labels.count {
      pairs.append((first, second))
    }
  }

  // Every pair gets one independently arranged arena. Regions are otherwise
  // separated by wide gaps; the tested second region is moved a few bytes into
  // the first. Authentication must never begin in such a layout: scratch is
  // written while signature and keys are read, and the ML-DSA work lanes are
  // written beside all of them.
  for (first, second) in pairs {
    var positions = (0..<labels.count).map { $0 * spacing }
    positions[second] = positions[first] + (first == 4 || second == 4 ? 4 : 1)
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: labels.count * spacing + max(image.count, scratchBytes) + spacing, alignment: 16)
    defer { storage.deallocate() }
    let base = storage.baseAddress!
    base.initializeMemory(as: UInt8.self, repeating: 0, count: storage.count)

    func copy(_ bytes: [UInt8], at position: Int) {
      bytes.withUnsafeBytes { source in
        UnsafeMutableRawBufferPointer(start: base + position, count: bytes.count).copyMemory(
          from: source)
      }
    }
    copy(image, at: positions[5])
    copy(Array(wire[image.count...]), at: positions[1])
    copy(keys.edPublic, at: positions[2])
    copy(keys.mlPublic, at: positions[3])

    let scratch = UnsafeMutableRawBufferPointer(
      start: base + positions[0], count: scratchBytes)
    let signature = UnsafeRawBufferPointer(
      start: base + positions[1], count: signatureBytes)
    let edKey = UnsafeRawBufferPointer(
      start: base + positions[2], count: keys.edPublic.count)
    let mlKey = UnsafeRawBufferPointer(
      start: base + positions[3], count: keys.mlPublic.count)
    let work = UnsafeMutableBufferPointer<Int32>(
      start: (base + positions[4]).assumingMemoryBound(to: Int32.self), count: workCount)
    let imageBuffer = UnsafeRawBufferPointer(
      start: base + positions[5], count: image.count)
    var evidenceLookups = 0
    let trust = ProbeMemoryVerificationTrust(
      ed25519Key: edKey, mldsa65Key: mlKey, thisDevice: true,
      keyRevoked: false, admissionTrain: verifiedTestTrain,
      imageRevoked: { _ in
        evidenceLookups += 1
        return false
      })
    guard let verifier = ProbeSignatureVerifier(
      trust: trust, maximumImageBytes: maximumImageBytes, scratch: scratch, work: work)
    else {
      Issue.record("verifier workspace refused for \(labels[first])/\(labels[second])")
      continue
    }
    let before = Array(UnsafeRawBufferPointer(start: base, count: storage.count))
    let standing = unsafe verifier.verify(image: imageBuffer, signature: signature)
    let after = Array(UnsafeRawBufferPointer(start: base, count: storage.count))
    #expect(
      standing == .malformedInput,
      "\(labels[first])/\(labels[second]) overlap reached \(standing)")
    #expect(
      after == before,
      "\(labels[first])/\(labels[second]) overlap rewrote verification storage")
    #expect(
      evidenceLookups == 0,
      "\(labels[first])/\(labels[second]) overlap reached revocation evidence")
  }
}

@Test func tightlyAdjacentVerificationStorageRemainsValid() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let wire = try #require(keys.signedWire(image: image))
  let maximumImageBytes: UInt64 = 8192
  let scratchBytes = Int(ProbeSignatureVerifier<ProbeMemoryVerificationTrust>.scratchBytes(
    imageBytes: maximumImageBytes)!)
  let signatureBytes = Int(ProbeDeviceSignatureLayout.bytes)
  let workCount = ProbeSignatureVerifier<ProbeMemoryVerificationTrust>.workElementCount
  let workBytes = workCount * MemoryLayout<Int32>.stride

  // End-exclusive disjointness must not reject extents that merely touch.
  // Put every input immediately after the previous one in one arena; only the
  // typed work extent needs alignment, so it is first.
  var position = 0
  let workPosition = position
  position += workBytes
  let scratchPosition = position
  position += scratchBytes
  let signaturePosition = position
  position += signatureBytes
  let edPosition = position
  position += keys.edPublic.count
  let mlPosition = position
  position += keys.mlPublic.count
  let imagePosition = position
  position += image.count

  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: position, alignment: 16)
  defer { storage.deallocate() }
  let base = storage.baseAddress!
  base.initializeMemory(as: UInt8.self, repeating: 0, count: position)
  func copy(_ bytes: [UInt8], at offset: Int) {
    bytes.withUnsafeBytes { source in
      UnsafeMutableRawBufferPointer(start: base + offset, count: bytes.count).copyMemory(
        from: source)
    }
  }
  copy(image, at: imagePosition)
  copy(Array(wire[image.count...]), at: signaturePosition)
  copy(keys.edPublic, at: edPosition)
  copy(keys.mlPublic, at: mlPosition)

  let work = UnsafeMutableBufferPointer<Int32>(
    start: (base + workPosition).assumingMemoryBound(to: Int32.self), count: workCount)
  let trust = ProbeMemoryVerificationTrust(
    ed25519Key: UnsafeRawBufferPointer(start: base + edPosition, count: keys.edPublic.count),
    mldsa65Key: UnsafeRawBufferPointer(start: base + mlPosition, count: keys.mlPublic.count),
    thisDevice: true, keyRevoked: false, admissionTrain: verifiedTestTrain,
    imageRevoked: { _ in false })
  guard let verifier = ProbeSignatureVerifier(
    trust: trust, maximumImageBytes: maximumImageBytes,
    scratch: UnsafeMutableRawBufferPointer(start: base + scratchPosition, count: scratchBytes),
    work: work)
  else {
    Issue.record("verifier workspace refused")
    return
  }
  let standing = unsafe verifier.verify(
    image: UnsafeRawBufferPointer(start: base + imagePosition, count: image.count),
    signature: UnsafeRawBufferPointer(start: base + signaturePosition, count: signatureBytes))
  guard case .authentic = standing else {
    Issue.record("byte-adjacent disjoint verification storage refused: \(standing)")
    return
  }
}

@Test func admissionValidatesAttachmentMapsFromTheAuthenticatedImage() throws {
  let shape = ProbeMapShape(kind: .arrayMap, capacity: 16, elementSize: 8)
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage(maps: [shape]))
  let wire = try #require(keys.signedWire(image: image))
  withVerificationTrust(keys) { trust, scratch, work in
    guard let verifier = ProbeSignatureVerifier(
      trust: trust, maximumImageBytes: 8192, scratch: scratch, work: work)
    else {
      Issue.record("verifier workspace refused")
      return
    }
    let admission = wire.withUnsafeBytes {
      admitVerifiedProbeAttachWire(
        $0, verifier: verifier, architecture: .x64,
        hardening: verifiedTestHardening, train: verifiedTestTrain)
    }
    guard let admitted = admission.admittedImage else {
      Issue.record("signed image with one map refused")
      return
    }
    let accepted = verifiedProbeImageAcceptedForAttachment(
      admitted, hook: .audit, hookIdentifier: ProbeCanonicalHookSet.kernelWide.audit, mapCount: 1,
      cpus: 2, byteQuota: 1024,
      imageRead: { image[Int($0)] },
      attachmentMap: { $0 == 0 ? shape : nil })
    #expect(accepted)
    #expect(
      !verifiedProbeImageAcceptedForAttachment(
        admitted, hook: .audit, hookIdentifier: ProbeCanonicalHookSet.kernelWide.audit, mapCount: 0,
        cpus: 2, byteQuota: 1024,
        imageRead: { image[Int($0)] },
        attachmentMap: { _ in shape }))
    let wrong = ProbeMapShape(kind: .arrayMap, capacity: 16, elementSize: 16)
    #expect(
      !verifiedProbeImageAcceptedForAttachment(
        admitted, hook: .audit, hookIdentifier: ProbeCanonicalHookSet.kernelWide.audit, mapCount: 1,
        cpus: 2, byteQuota: 1024,
        imageRead: { image[Int($0)] },
        attachmentMap: { _ in wrong }))
  }
}

@Test func verificationStorageLayoutBoundsAlignsAndSeparatesBootMemory() throws {
  typealias Layout = ProbeVerificationStorageLayout<ProbeMemoryVerificationTrust>
  #expect(Layout(maximumImageBytes: 0) == nil)
  #expect(Layout(maximumImageBytes: UInt64.max) == nil)
  let layout = try #require(Layout(maximumImageBytes: 8192))
  #expect(layout.scratchOffset == 0)
  #expect(
    layout.scratchBytes
      == Int(ProbeSignatureVerifier<ProbeMemoryVerificationTrust>.scratchBytes(imageBytes: 8192)!))
  #expect(layout.workCount == ProbeSignatureVerifier<ProbeMemoryVerificationTrust>.workElementCount)
  #expect(layout.workOffset % MemoryLayout<Int32>.alignment == 0)
  #expect(layout.workOffset >= layout.scratchBytes)
  #expect(layout.totalBytes % 4096 == 0)

  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 16)
  defer { backing.deallocate() }
  #expect(layout.valid(storage: backing))
  let scratch = try #require(layout.scratch(in: backing))
  let work = try #require(layout.work(in: backing))
  #expect(scratch.count == layout.scratchBytes)
  #expect(work.count == layout.workCount)
  let scratchStart = UInt(bitPattern: scratch.baseAddress!)
  let workStart = UInt(bitPattern: work.baseAddress!)
  #expect(scratchStart + UInt(scratch.count) <= workStart)

  let misaligned = UnsafeMutableRawBufferPointer(
    start: backing.baseAddress!.advanced(by: 1), count: layout.totalBytes)
  #expect(!layout.valid(storage: misaligned))
  let short = UnsafeMutableRawBufferPointer(
    start: backing.baseAddress, count: layout.totalBytes - 1)
  #expect(!layout.valid(storage: short))

  let keys = try #require(VerifiedDeviceKeyFixture())
  keys.edPublic.withUnsafeBytes { ed in
    keys.mlPublic.withUnsafeBytes { ml in
      let trust = ProbeMemoryVerificationTrust(
        ed25519Key: ed, mldsa65Key: ml, thisDevice: true,
        keyRevoked: false, admissionTrain: verifiedTestTrain, imageRevoked: { _ in false })
      typealias Verifier = ProbeSignatureVerifier<ProbeMemoryVerificationTrust>

      // An object inside its own backing memory is never initialized: it
      // would make later exclusive scratch writes overwrite the verifier.
      let inside = backing.baseAddress!.assumingMemoryBound(to: Verifier.self)
      #expect(layout.install(storage: backing, verifierAt: inside, trust: trust) == nil)

      // End-exclusive storage means exact adjacency is not overlap. Boot
      // memory may pack the verifier object immediately behind the backing
      // extent without wasting a separating byte.
      let verifierBytes = MemoryLayout<Verifier>.stride
      let arena = UnsafeMutableRawBufferPointer.allocate(
        byteCount: layout.totalBytes + verifierBytes, alignment: 16)
      defer { arena.deallocate() }
      let adjacentBacking = UnsafeMutableRawBufferPointer(
        start: arena.baseAddress, count: layout.totalBytes)
      let adjacentVerifier = arena.baseAddress!.advanced(by: layout.totalBytes)
        .assumingMemoryBound(to: Verifier.self)
      let adjacentInstall = layout.install(
        storage: adjacentBacking, verifierAt: adjacentVerifier, trust: trust)
      #expect(adjacentInstall == adjacentVerifier)
      if adjacentInstall != nil { adjacentVerifier.deinitialize(count: 1) }

      let outside = UnsafeMutablePointer<Verifier>.allocate(capacity: 1)
      defer { outside.deallocate() }
      let verifier = layout.install(storage: backing, verifierAt: outside, trust: trust)
      #expect(verifier == outside)
      if verifier != nil { outside.deinitialize(count: 1) }
    }
  }
}
