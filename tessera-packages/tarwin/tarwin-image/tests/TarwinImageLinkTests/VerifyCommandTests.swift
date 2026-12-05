import Foundation
import TarbootSet
import TarwinImageLink
import TarwinImageVerify
import Testing

private func cliEmptyRevocations() -> [UInt8] {
  // Canonical TRV1 wire header: train 26.11.1, no build or serial entries.
  var bytes = [UInt8](repeating: 0, count: 20)
  bytes.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  return bytes
}

private func cliSigningRoot() throws -> [UInt8] {
  let chain = try testChain().chain
  let object = try JSONSerialization.jsonObject(with: Data(chain)) as? [String: Any]
  let certificates = object?["ed25519"] as? [String]
  guard let encoded = certificates?.last, let root = Data(base64Encoded: encoded) else {
    Issue.record("the signing-chain fixture does not carry a decodable root")
    return []
  }
  return [UInt8](root)
}

private func cliFixtureDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-image-verify-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  return directory
}

private func writeCLIFile(
  _ bytes: [UInt8], named name: String, in directory: URL
) throws -> String {
  let url = directory.appendingPathComponent(name)
  try Data(bytes).write(to: url)
  return url.path
}

private struct CLIAuthenticationFixture {
  var directory: URL
  var image: String
  var root: String
  var revocations: String

  func remove() {
    try? FileManager.default.removeItem(at: directory)
  }
}

private func cliSignImage(_ bytes: [UInt8], role: ImageRole) throws -> [UInt8] {
  let prepared = try prepareImageSignature(
    bytes, architecture: .aarch64, role: role, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

private func cliSignedBootSet() throws -> (archive: [UInt8], envelope: [UInt8]) {
  let archive = try packCompleteBootSetArchive(
    [
      BootSetMember(path: "kernel", bytes: cliSignImage(bootSetImage(.kernel), role: .kernel)),
      BootSetMember(
        path: "boot.json",
        bytes: Array(
          "{\"flags\":[\"debug\"],\"kernelOptions\":[0,1,4],\"securityVersion\":3,\"slot\":\"A\"}"
            .utf8)),
      BootSetMember(
        path: "tessera.init",
        bytes: cliSignImage(bootSetImage(.systemExecutable), role: .systemExecutable)),
      BootSetMember(
        path: "devicekit.manager",
        bytes: cliSignImage(bootSetImage(.systemExecutable), role: .systemExecutable)),
      BootSetMember(
        path: "LibTessera",
        bytes: cliSignImage(bootSetImage(.systemFramework), role: .systemFramework)),
      BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
      BootSetMember(
        path: bootDriverPath, bytes: cliSignImage(bootSetImage(.driver), role: .driver)),
    ], driverNames: [bootDriverPath])
  let prepared = try prepareBootSetDetachedSignature(archive: archive, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  let envelope = try completeBootSetDetachedSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
  return (archive, envelope)
}

private func makeCLIAuthenticationFixture(
  rootBytes: [UInt8]? = nil
) throws -> CLIAuthenticationFixture {
  let directory = try cliFixtureDirectory()
  do {
    return CLIAuthenticationFixture(
      directory: directory,
      image: try writeCLIFile(
        cliSignImage(bootSetImage(.kernel), role: .kernel), named: "kernel.timg", in: directory),
      root: try writeCLIFile(rootBytes ?? cliSigningRoot(), named: "root.der", in: directory),
      revocations: try writeCLIFile(
        cliEmptyRevocations(), named: "revocations.trv1", in: directory))
  } catch {
    try? FileManager.default.removeItem(at: directory)
    throw error
  }
}

@Suite struct VerifyCommandTests {
  /// The command consumes the artifact, enrolled-root and revocation files
  /// exactly as a release job supplies them and reports the authenticated
  /// signer only after the embedded native-image proof passes.
  @Test func authenticateArgumentFilesProduceTheEnrolledSignerReport() throws {
    let fixture = try makeCLIAuthenticationFixture()
    defer { fixture.remove() }
    let report = try runTarwinImageVerify(arguments: [
      "aarch64", "--authenticate", "--enrolled-root", "release=\(fixture.root)",
      "--revocations", fixture.revocations, "--at", String(testChainValidAt), fixture.image,
    ])
    let lines = report.split(separator: "\n").map(String.init)
    #expect(
      lines.contains("signed=yes")
        && lines.contains("verification=signature-proof-verified")
        && lines.contains("image-signature=native-image-authenticated")
        && lines.contains("image-signer=release"))
  }

  /// Without --authenticate the same signed artifact remains cryptographic
  /// artifact evidence only: no file enrollment input is invented and no
  /// signer class appears in the report.
  @Test func artifactVerificationDoesNotEnrollTheCarriedChain() throws {
    let fixture = try makeCLIAuthenticationFixture()
    defer { fixture.remove() }
    let report = try runTarwinImageVerify(arguments: ["aarch64", fixture.image])
    #expect(
      report.contains("verification=signature-proof-verified\n")
        && !report.contains("image-signer=")
        && !report.contains("image-signature=native-image-authenticated"))
  }

  /// A root file that is not the independently enrolled issuer of the image's
  /// chains cannot authenticate the artifact through the command, even though
  /// the image carries a structurally valid chain of its own.
  @Test func unenrolledRootFileRefusesCommandAuthentication() throws {
    let fixture = try makeCLIAuthenticationFixture(rootBytes: [1, 2, 3])
    defer { fixture.remove() }
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: [
        "aarch64", "--authenticate", "--enrolled-root", "release=\(fixture.root)",
        "--revocations", fixture.revocations, "--at", String(testChainValidAt), fixture.image,
      ])
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("authenticationRefused") == true)
  }

  /// Signed boot-set fixture files exercise the command's complete release
  /// path: the detached archive envelope, the kernel member's own embedded
  /// proof and their common enrolled signer all authenticate before the
  /// internal archive report is produced.
  @Test func signedBootSetFilesProduceTheAuthenticatedArchiveReport() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let bootSet = try cliSignedBootSet()
    let archive = try writeCLIFile(bootSet.archive, named: "boot.tira", in: directory)
    let envelope = try writeCLIFile(bootSet.envelope, named: "boot.tsg1", in: directory)
    let root = try writeCLIFile(cliSigningRoot(), named: "root.der", in: directory)
    let revocations = try writeCLIFile(
      cliEmptyRevocations(), named: "revocations.trv1", in: directory)
    let report = try runTarwinImageVerify(arguments: [
      "aarch64", "--boot-set", "--driver", bootDriverPath, "--signature", envelope,
      "--enrolled-root", "release=\(root)", "--revocations", revocations,
      "--at", String(testChainValidAt), archive,
    ])
    let lines = report.split(separator: "\n").map(String.init)
    #expect(
      lines.contains("archive-signature=detached-tsg1-authenticated")
        && lines.contains("archive-signer=release")
        && lines.contains("kernel-signature=native-image-authenticated")
        && lines.contains("kernel-signer=release")
        && lines.contains("verification=inventory-and-native-image-proofs-valid"))
  }
}
