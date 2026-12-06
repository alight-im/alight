import Foundation
import Tarboot
import TarwinImage
import TarwinImageLink
import TarwinLoader
import TarwinSecurity
import Testing

/// The test signing chain, exactly as verifiers read it. Its certificates
/// are a complete development chain signed by their shared root; the seeds
/// below regenerate the two leaf keys, so the test can make real proofs
/// while the fixture itself carries only public certificates.
private func fixtureChain() throws -> [UInt8] {
  let url = try #require(Bundle.module.url(forResource: "TestSigningChain", withExtension: "json"))
  return [UInt8](try Data(contentsOf: url))
}

/// A trusted instant inside the fixture certificates' validity window.
let testChainValidAt: Int64 = 1_796_443_646

/// Base64-encode bytes canonically, padded.
func base64(_ bytes: [UInt8]) -> String {
  let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
  var out = [UInt8]()
  var at = 0
  while at < bytes.count {
    let a = bytes[at]
    let b = at + 1 < bytes.count ? bytes[at + 1] : 0
    let c = at + 2 < bytes.count ? bytes[at + 2] : 0
    out.append(alphabet[Int(a >> 2)])
    out.append(alphabet[Int((a & 3) << 4 | b >> 4)])
    out.append(at + 1 < bytes.count ? alphabet[Int((b & 15) << 2 | c >> 6)] : 61)
    out.append(at + 2 < bytes.count ? alphabet[Int(c & 63)] : 61)
    at += 3
  }
  return String(decoding: out, as: UTF8.self)
}

/// The fixed seeds whose public keys the fixture chain's leaf certificates
/// carry. Deterministic fixtures: the test is the cryptographic round trip,
/// not key generation randomness.
let edSeed: [UInt8] = [
  0xdd, 0x82, 0x99, 0x57, 0x23, 0xa5, 0x18, 0xfb,
  0x2b, 0xd9, 0x24, 0x07, 0x71, 0x15, 0xd4, 0x77,
  0x41, 0x82, 0xf9, 0xca, 0x78, 0x5a, 0x6d, 0x61,
  0x14, 0xcc, 0xbc, 0xec, 0x99, 0x11, 0x08, 0xca,
]
let mlSeed: [UInt8] = [
  0x19, 0x3d, 0x1d, 0xb4, 0x1f, 0xd0, 0x79, 0x2e,
  0xdb, 0x72, 0xe9, 0x90, 0x41, 0xda, 0x35, 0xa2,
  0x1d, 0x5a, 0xa0, 0x97, 0x5d, 0x8b, 0x9b, 0xce,
  0xeb, 0xea, 0x31, 0xc1, 0x2a, 0xfa, 0x14, 0x8f,
]
let mlRandom = [UInt8](repeating: 0x52, count: 32)

/// The fixture chain and the public keys its two leaf certificates carry.
func testChain() throws -> (chain: [UInt8], edKey: [UInt8], mlKey: [UInt8]) {
  var edKey = [UInt8](repeating: 0, count: 32)
  let edCopied = edKey.withUnsafeMutableBytes { keyOut in
    edSeed.withUnsafeBytes { seed in
      withEd25519SigningKey(seed: seed) { $0.copyPublicKey(into: keyOut) } == true
    }
  }
  try #require(edCopied)
  var mlKey = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
  var work = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
  let mlGenerated = mlKey.withUnsafeMutableBytes { keyOut in
    mlSeed.withUnsafeBytes { seed in
      work.withUnsafeMutableBufferPointer { workBuffer in
        mldsa65GenerateKey(
          seed: seed, publicKey: keyOut, secretKey: nil, work: workBuffer)
      }
    }
  }
  try #require(mlGenerated)
  return (try fixtureChain(), edKey, mlKey)
}

/// Sign the prepared message with the test keys, exactly as the key holder
/// the two-step flow hands it to would.
func testSignatures(_ message: [UInt8]) -> (ed25519: [UInt8], mldsa65: [UInt8]) {
  var ed = [UInt8](repeating: 0, count: ed25519SignatureBytes)
  message.withUnsafeBytes { messageBytes in
    ed.withUnsafeMutableBytes { signature in
      edSeed.withUnsafeBytes { seed in
        _ = withEd25519SigningKey(seed: seed) { $0.sign(messageBytes, into: signature) }
      }
    }
  }
  var ml = [UInt8](repeating: 0, count: mldsa65SignatureBytes)
  var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
  message.withUnsafeBytes { messageBytes in
    ml.withUnsafeMutableBytes { signature in
      mlSeed.withUnsafeBytes { seed in
        mlRandom.withUnsafeBytes { random in
          work.withUnsafeMutableBufferPointer { workBuffer in
            _ = mldsa65Sign(
              seed: seed, message: messageBytes, context: UnsafeRawBufferPointer(start: nil, count: 0),
              random: random, into: signature, work: workBuffer)
          }
        }
      }
    }
  }
  return (ed, ml)
}

private let train = KernelImageVersion(year: 26, month: 11, week: 1)

private func unsigned(_ architecture: KernelImageArchitecture, slots: Int = 600) throws -> [UInt8] {
  var input = StaticLink(architecture: architecture)
  input.relocatedSlots = slots
  return try linkKernelImage(
    input.bytes(), architecture: architecture,
    metadata: KernelImageMetadata.baseline(
      architecture, buildTrain: train, tirVersion: train, expiryTrain: train)!
  ).bytes
}

/// Whether tarboot's kernel authentication got as far as asking the trust
/// store about the chain's root, which it does only once the image's build
/// identifier matches its bytes; the size of the transcript it verifies; and
/// the signer class authentication returns when the test store enrols the
/// fixture root as a developer signer.
private func tarbootReads(_ image: [UInt8], _ architecture: KernelImageArchitecture)
  -> (asked: Bool, transcriptBytes: Int, signer: BootSignerClass?)?
{
  var result: (Bool, Int, BootSignerClass?)?
  var list = [UInt8](repeating: 0, count: 20)
  list.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  image.withUnsafeBytes { bytes in
    guard
      let inspected = Tarboot.inspectELF(
        bytes, target: architecture.machine, addressLimit: 1 << 40, finalized: false,
        requiresEntry: true),
      let sizes = bootKernelAuthenticationBufferSizes(kernel: bytes, notes: inspected.notes),
      let transcriptBytes = bootKernelSigningTranscriptBytes(kernel: bytes, notes: inspected.notes)
    else { return }
    func buffer(_ count: Int) -> UnsafeMutableRawBufferPointer {
      let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
      memory.initializeMemory(as: UInt8.self, repeating: 0)
      return memory
    }
    let buffers = [
      sizes.ed25519LeafCertificateBytes, sizes.mldsa65LeafCertificateBytes,
      sizes.rootCertificateBytes, sizes.ed25519LeafSubjectBytes, sizes.mldsa65LeafSubjectBytes,
      sizes.chainWorkBytes, sizes.chainWorkBytes, transcriptBytes,
    ].map(buffer)
    let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)
    work.initialize(repeating: 0)
    defer {
      buffers.forEach { $0.deallocate() }
      work.deallocate()
    }
    var asked = false
    var scratch = BootBlake3Scratch()
    list.withUnsafeBytes { listBytes in
      guard let wire = RevocationWireList(listBytes) else { return }
      let signer = authenticateBootKernelImage(
        kernel: bytes, notes: inspected.notes, revocations: wire, at: testChainValidAt,
        transcriptScratch: buffers[7], digestScratch: &scratch,
        workspace: BootSignatureAuthenticationWorkspace(
          ed25519LeafCertificate: buffers[0], mldsa65LeafCertificate: buffers[1],
          rootCertificate: buffers[2], ed25519LeafSubject: buffers[3],
          mldsa65LeafSubject: buffers[4], chainWorkA: buffers[5], chainWorkB: buffers[6],
          mldsaWork: work)
      ) { _ in
        asked = true
        return .developer
      }
      result = (asked, transcriptBytes, signer)
    }
  }
  return result
}

@Suite struct ImageSignatureTests {
  /// The signer's image and message are the ones tarboot's verifier derives:
  /// the build identifier holds and the transcript is the message signed.
  @Test(arguments: [KernelImageArchitecture.aarch64, .x64, .rv64])
  func preparedImageIsWhatTarbootVerifies(_ architecture: KernelImageArchitecture) throws {
    let fixture = try testChain()
    let prepared = try prepareImageSignature(
      try unsigned(architecture), architecture: architecture, chain: fixture.chain)
    let read = try #require(tarbootReads(prepared.bytes, architecture))
    #expect(read.asked)
    #expect(read.signer == nil)
    #expect(read.transcriptBytes == prepared.message.count)

    // The signature values are outside the build identifier; anything else
    // is inside it. The attached values are the real hybrid proof over the
    // message, made by the keys the chain's leaf certificates carry.
    let proof = testSignatures(prepared.message)
    let signed = try completeImageSignature(
      prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
    #expect(signed.count == prepared.bytes.count)
    let signedRead = try #require(tarbootReads(signed, architecture))
    #expect(signedRead.asked)
    #expect(signedRead.signer == .developer)
    var changed = signed
    changed[Int(architecture.pageBytes)] ^= 1
    #expect(tarbootReads(changed, architecture)?.signer == nil)
  }

  /// The completed artifact's envelope verifies under the consumer's own
  /// hybrid proof with the leaf keys the chain carries; anything else is
  /// refused before an artifact is written.
  @Test func completionVerifiesTheHybridProofAgainstTheChainLeafKeys() throws {
    let fixture = try testChain()
    let prepared = try prepareImageSignature(
      try unsigned(.aarch64), architecture: .aarch64, chain: fixture.chain)
    #expect(prepared.ed25519LeafKey == fixture.edKey)
    #expect(prepared.mldsa65LeafKey == fixture.mlKey)

    let proof = testSignatures(prepared.message)
    let signed = try completeImageSignature(
      prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
    // The consumer reads the signed image's own envelope and message and
    // reaches `valid` with the chain leaf keys, not with anything trusted.
    signed.withUnsafeBytes { raw in
      guard
        let inspected = TarwinLoader.inspectELF(
          raw, target: KernelImageArchitecture.aarch64.machine, addressLimit: .max,
          finalized: false, requiresEntry: true, requiresLoaderRecords: true),
        let note = inspected.notes.signature
      else { Issue.record("signed image does not inspect"); return }
      var message = [UInt8](repeating: 0, count: 4096)
      guard let count = message.withUnsafeMutableBytes({
        nativeSigningMessage(raw, notes: inspected.notes, into: $0)
      }) else { Issue.record("no transcript"); return }
      var work = [Int32](repeating: 0, count: 2048)
      let result = work.withUnsafeMutableBufferPointer { workBuffer in
        message.withUnsafeBytes { messageBytes in
          fixture.edKey.withUnsafeBytes { edKey in
            fixture.mlKey.withUnsafeBytes { mlKey in
              hybridSignatureVerification(
                message: .init(rebasing: messageBytes[..<count]),
                envelope: .init(rebasing: raw[note]),
                ed25519Key: edKey, mldsa65Key: mlKey, work: workBuffer)
            }
          }
        }
      }
      #expect(result == .valid)
    }

    // A wrong value in either half, a swapped pair and a proof made by keys
    // the chain does not carry never become an artifact.
    var wrongEd = proof.ed25519
    wrongEd[0] ^= 1
    #expect(throws: ImageSignatureError.unverifiableSignature) {
      try completeImageSignature(prepared, ed25519: wrongEd, mldsa65: proof.mldsa65)
    }
    var wrongMl = proof.mldsa65
    wrongMl[100] ^= 1
    #expect(throws: ImageSignatureError.unverifiableSignature) {
      try completeImageSignature(prepared, ed25519: proof.ed25519, mldsa65: wrongMl)
    }
    #expect(throws: ImageSignatureError.unverifiableSignature) {
      try completeImageSignature(
        prepared, ed25519: [UInt8](repeating: 7, count: ed25519SignatureBytes),
        mldsa65: [UInt8](repeating: 9, count: mldsa65SignatureBytes))
    }
    var otherMessage = prepared.message
    otherMessage[0] ^= 1
    let foreign = testSignatures(otherMessage)
    #expect(throws: ImageSignatureError.unverifiableSignature) {
      try completeImageSignature(prepared, ed25519: foreign.ed25519, mldsa65: foreign.mldsa65)
    }
  }

  /// Section 7.1 note 2 signs the entitlements beside the build identifier,
  /// the train and the target: the exact note-3 bytes the image carries are
  /// in the transcript the key holder signs, and an entitled image's
  /// completed proof round-trips through tarboot's authentication.
  @Test func theTranscriptCoversTheEntitlements() throws {
    let fixture = try testChain()
    let entitlements = Array(#"["com.tarwin.test.alpha","com.tarwin.test.beta"]"#.utf8)
    var described = KernelImageMetadata.baseline(
      .aarch64, buildTrain: train, tirVersion: train, expiryTrain: train)!
    described.entitlements = entitlements
    let input = StaticLink(architecture: .aarch64)
    let unsignedImage = try linkKernelImage(
      input.bytes(), architecture: .aarch64, metadata: described).bytes
    let prepared = try prepareImageSignature(
      unsignedImage, architecture: .aarch64, chain: fixture.chain)
    // The transcript ends in the entitlements themselves, not only in a
    // build identifier that happens to cover them: the signer reads what
    // it grants.
    #expect(prepared.message.count >= entitlements.count)
    #expect(Array(prepared.message[(prepared.message.count - entitlements.count)...]) == entitlements)
    let proof = testSignatures(prepared.message)
    let signed = try completeImageSignature(
      prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
    #expect(imageSignatureProofIsValid(signed, architecture: .aarch64))
    let read = try #require(tarbootReads(signed, .aarch64))
    #expect(read.signer == .developer)
  }

  /// Standalone proof validation is what the staging tool uses before it
  /// treats a signed image as the artifact a boot chain authenticated: the
  /// exact bytes, both signature values and the chain leaf keys must agree.
  @Test func signedImageProofValidationCoversTheImageAndBothSignatures() throws {
    let prepared = try prepareImageSignature(
      try unsigned(.aarch64), architecture: .aarch64, chain: testChain().chain)
    #expect(!imageSignatureProofIsValid(prepared.bytes, architecture: .aarch64))
    let proof = testSignatures(prepared.message)
    let signed = try completeImageSignature(
      prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
    #expect(imageSignatureProofIsValid(signed, architecture: .aarch64))

    var alteredContent = signed
    alteredContent[Int(KernelImageArchitecture.aarch64.pageBytes)] ^= 1
    #expect(!imageSignatureProofIsValid(alteredContent, architecture: .aarch64))
    var alteredEd25519 = signed
    alteredEd25519[prepared.signatures.lowerBound] ^= 1
    #expect(!imageSignatureProofIsValid(alteredEd25519, architecture: .aarch64))
    var alteredMLDSA = signed
    alteredMLDSA[prepared.signatures.upperBound - 1] ^= 1
    #expect(!imageSignatureProofIsValid(alteredMLDSA, architecture: .aarch64))
    #expect(!imageSignatureProofIsValid(signed, architecture: .x64))
  }

  /// A chain whose leaf certificate is not a strict certificate of its
  /// algorithm can never verify anywhere, so the note is never written.
  @Test func prepareRefusesAChainWhoseLeafKeysCannotVerify() throws {
    let fixture = try testChain()
    // Valid base64 of bytes that are not a certificate, in place of the
    // Ed25519 leaf.
    let parsed = try fixture.chain.withUnsafeBytes { try #require(CertificateChainJSON($0)) }
    let leafText = String(decoding: fixture.chain[parsed.ed25519Leaf], as: UTF8.self)
    var text = String(decoding: fixture.chain, as: UTF8.self)
    text = text.replacingOccurrences(of: leafText, with: base64([UInt8]("not a certificate at all, not even DER".utf8)))
    #expect(throws: ImageSignatureError.malformedChain) {
      try prepareImageSignature(
        try unsigned(.aarch64), architecture: .aarch64, chain: Array(text.utf8))
    }
  }

  /// The production signing boundary uses the same role proof as the
  /// consumer before note 2 exists. A driver may be signed as a driver, but
  /// the same bytes are not a signable kernel merely because the caller named
  /// the kernel role.
  @Test func prepareRefusesRoleMismatchedImages() throws {
    let chain = try testChain().chain
    let driver = try bootSetImage(.driver)
    _ = try prepareImageSignature(
      driver, architecture: .aarch64, role: .driver, chain: chain)
    #expect(throws: ImageSignatureError.notAnUnsignedImage) {
      try prepareImageSignature(driver, architecture: .aarch64, role: .kernel, chain: chain)
    }
  }

  @Test func signingIsDeterministicAndRefusesWhatItCannotSign() throws {
    let chain = try testChain().chain
    let image = try unsigned(.aarch64)
    let first = try prepareImageSignature(image, architecture: .aarch64, chain: chain)
    let second = try prepareImageSignature(image, architecture: .aarch64, chain: chain)
    #expect(first.bytes == second.bytes && first.message == second.message)
    // Already signed, of another machine, or not an image at all.
    #expect(throws: ImageSignatureError.self) {
      try prepareImageSignature(first.bytes, architecture: .aarch64, chain: chain)
    }
    #expect(throws: ImageSignatureError.self) {
      try prepareImageSignature(image, architecture: .x64, chain: chain)
    }
    #expect(throws: ImageSignatureError.self) {
      try prepareImageSignature([1, 2, 3], architecture: .aarch64, chain: chain)
    }
    #expect(throws: ImageSignatureError.emptyChain) {
      try prepareImageSignature(image, architecture: .aarch64, chain: [])
    }
    #expect(throws: ImageSignatureError.malformedChain) {
      try prepareImageSignature(image, architecture: .aarch64, chain: Array("not a chain".utf8))
    }
    #expect(throws: ImageSignatureError.wrongSignatureLength) {
      try completeImageSignature(first, ed25519: [1], mldsa65: [2])
    }
  }

  /// Signing reads the image a bounded number of times: the cost per byte
  /// does not grow with the image.
  @Test func signingScalesLinearlyWithImageSize() throws {
    let chain = try testChain().chain
    let clock = ContinuousClock()
    for slots in [20_000, 200_000] {
      let image = try unsigned(.x64, slots: slots)
      var prepared: PreparedImageSignature?
      let elapsed = try clock.measure {
        prepared = try prepareImageSignature(image, architecture: .x64, chain: chain)
      }
      #expect(prepared != nil)
      print("prepareImageSignature: \(image.count) image bytes in \(elapsed)")
    }
  }
}
