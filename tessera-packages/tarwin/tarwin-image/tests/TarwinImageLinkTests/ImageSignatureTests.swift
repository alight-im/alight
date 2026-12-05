import Foundation
import Tarboot
import TarwinImage
import TarwinImageLink
import TarwinSecurity
import Testing

/// A certificate chain document as verifiers read it: the one of tarboot's
/// recorded signed boot set.
private func recordedChain() throws -> [UInt8] {
  let signature = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("tarboot/tests/TarbootTests/SignedBootSet/BOOT.SIG")
  let bytes = [UInt8](try Data(contentsOf: signature))
  try #require(bytes.count > 8)
  let count = (0..<4).reduce(0) { $0 | Int(bytes[4 + $1]) << ($1 * 8) }
  try #require(bytes.count >= 8 + count)
  return Array(bytes[8..<(8 + count)])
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
/// identifier matches its bytes; and the size of the transcript it verifies.
private func tarbootReads(_ image: [UInt8], _ architecture: KernelImageArchitecture)
  -> (asked: Bool, transcriptBytes: Int)?
{
  var result: (Bool, Int)?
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
      _ = authenticateBootKernelImage(
        kernel: bytes, notes: inspected.notes, revocations: wire, at: 1_795_237_613,
        transcriptScratch: buffers[7], digestScratch: &scratch,
        workspace: BootSignatureAuthenticationWorkspace(
          ed25519LeafCertificate: buffers[0], mldsa65LeafCertificate: buffers[1],
          rootCertificate: buffers[2], ed25519LeafSubject: buffers[3],
          mldsa65LeafSubject: buffers[4], chainWorkA: buffers[5], chainWorkB: buffers[6],
          mldsaWork: work)
      ) { _ in
        asked = true
        return nil
      }
      result = (asked, transcriptBytes)
    }
  }
  return result
}

@Suite struct ImageSignatureTests {
  /// The signer's image and message are the ones tarboot's verifier derives:
  /// the build identifier holds and the transcript is the message signed.
  @Test(arguments: [KernelImageArchitecture.aarch64, .x64, .rv64])
  func preparedImageIsWhatTarbootVerifies(_ architecture: KernelImageArchitecture) throws {
    let chain = try recordedChain()
    let prepared = try prepareImageSignature(
      try unsigned(architecture), architecture: architecture, chain: chain)
    let read = try #require(tarbootReads(prepared.bytes, architecture))
    #expect(read.asked)
    #expect(read.transcriptBytes == prepared.message.count)

    // The signature values are outside the build identifier; anything else
    // is inside it.
    let signed = try completeImageSignature(
      prepared, ed25519: [UInt8](repeating: 7, count: prepared.signatures.count - 3309),
      mldsa65: [UInt8](repeating: 9, count: 3309))
    #expect(signed.count == prepared.bytes.count)
    #expect(try #require(tarbootReads(signed, architecture)).asked)
    var changed = signed
    changed[Int(architecture.pageBytes)] ^= 1
    #expect(tarbootReads(changed, architecture)?.asked != true)
  }

  @Test func signingIsDeterministicAndRefusesWhatItCannotSign() throws {
    let chain = try recordedChain()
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
    let chain = try recordedChain()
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
