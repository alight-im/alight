import Foundation
import TarwinImage
import TarwinImageLink
import Testing

/// The certificate chain of tarboot's recorded signed boot set, as verifiers
/// read it.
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

// Reproducibility of artifact construction beyond what the link and signing
// suites pin: the order the metadata's feature names are listed in cannot
// change the image (note 5 sorts them), and completing a signature touches
// only the signature bytes, so the build identifier the two-step signing of
// decision IM-010 fixes at preparation cannot shift when the values arrive.

private let train = KernelImageVersion(year: 26, month: 11, week: 1)

private func unsigned(_ architecture: KernelImageArchitecture) throws -> [UInt8] {
  var link = StaticLink(architecture: architecture)
  link.relocatedSlots = 64
  return try linkKernelImage(
    link.bytes(), architecture: architecture,
    metadata: KernelImageMetadata.baseline(
      architecture, buildTrain: train, tirVersion: train, expiryTrain: train)!
  ).bytes
}

@Test func featureOrderingDoesNotChangeTheImage() throws {
  let forward = KernelImageMetadata.baseline(
    .aarch64, buildTrain: train, tirVersion: train, expiryTrain: train)!
  var permuted = forward
  try #require(forward.features.count > 1)
  permuted.features.reverse()
  try #require(permuted.features != forward.features)
  var input = StaticLink(architecture: .aarch64)
  input.relocatedSlots = 64
  let first = try linkKernelImage(input.bytes(), architecture: .aarch64, metadata: forward)
  let second = try linkKernelImage(input.bytes(), architecture: .aarch64, metadata: permuted)
  #expect(first.bytes == second.bytes)
}

@Test func completingASignatureTouchesOnlyTheSignatureBytes() throws {
  let prepared = try prepareImageSignature(
    unsigned(.aarch64), architecture: .aarch64, chain: recordedChain())
  let completed = try completeImageSignature(
    prepared,
    ed25519: [UInt8](repeating: 0x11, count: ed25519SignatureBytes),
    mldsa65: [UInt8](repeating: 0x22, count: mldsa65SignatureBytes))
  let signatures = prepared.signatures
  #expect(
    completed.count == prepared.bytes.count
      && completed[..<signatures.lowerBound] == prepared.bytes[..<signatures.lowerBound]
      && completed[signatures.upperBound...] == prepared.bytes[signatures.upperBound...])
}
