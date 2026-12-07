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
      let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)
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

      let outside = UnsafeMutablePointer<Verifier>.allocate(capacity: 1)
      defer { outside.deallocate() }
      let verifier = layout.install(storage: backing, verifierAt: outside, trust: trust)
      #expect(verifier == outside)
      if verifier != nil { outside.deinitialize(count: 1) }
    }
  }
}
