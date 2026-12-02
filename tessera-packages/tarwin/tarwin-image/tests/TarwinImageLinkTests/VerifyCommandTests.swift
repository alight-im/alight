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

private struct CLIProcessResult: Equatable {
  var exitStatus: Int32
  var stdout: String
  var stderr: String
}

private struct CLIProcessFailure: Error, Equatable {
  var detail: String
}

/// Locate a command-line product in the build directory holding the test
/// products. The resource bundle is the reliable anchor because macOS test
/// runners need not be the bundle containing these tests; SwiftPM nests macOS
/// bundles below that directory and uses the directory directly on Linux and
/// Windows, so a fixed number of ascents would be host-layout-dependent.
private func cliExecutableURL(_ tool: String) throws -> URL {
  #if os(Windows)
    let fileName = tool + ".exe"
  #else
    let fileName = tool
  #endif
  var starts: [URL] = [Bundle.module.bundleURL]
  if let resourceDirectory = Bundle.module.resourceURL {
    starts.append(resourceDirectory)
  }
  if let testProcess = CommandLine.arguments.first {
    starts.append(URL(fileURLWithPath: testProcess))
  }
  if let bundleExecutable = Bundle.main.executableURL {
    starts.append(bundleExecutable)
  }
  starts.append(Bundle.main.bundleURL)
  for start in starts {
    var directory = start.deletingLastPathComponent()
    for _ in 0..<16 {
      let candidate = directory.appendingPathComponent(fileName)
      if FileManager.default.fileExists(atPath: candidate.path) {
        return candidate
      }
      let parent = directory.deletingLastPathComponent()
      if parent == directory { break }
      directory = parent
    }
  }
  throw CLIProcessFailure(detail: "\(fileName) is not beside the test build products")
}

/// Run one image command exactly as release automation runs it. These tools'
/// reports are much smaller than a pipe buffer, so reading after process exit
/// cannot deadlock; the timeout still terminates a regression that never
/// exits rather than hanging the suite.
private func runImageToolProcess(
  _ tool: String, arguments: [String]
) throws -> CLIProcessResult {
  let process = Process()
  process.executableURL = try cliExecutableURL(tool)
  process.arguments = arguments
  let stdoutPipe = Pipe()
  let stderrPipe = Pipe()
  process.standardOutput = stdoutPipe
  process.standardError = stderrPipe
  try process.run()
  let deadline = Date(timeIntervalSinceNow: 20)
  while process.isRunning {
    if Date() >= deadline {
      process.terminate()
      process.waitUntilExit()
      throw CLIProcessFailure(detail: "\(tool) timed out")
    }
    Thread.sleep(forTimeInterval: 0.005)
  }
  process.waitUntilExit()
  let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
  let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
  return CLIProcessResult(
    exitStatus: process.terminationStatus,
    stdout: String(decoding: stdoutData, as: UTF8.self),
    stderr: String(decoding: stderrData, as: UTF8.self))
}

private func runImageToolSuccessfully(
  _ tool: String, arguments: [String]
) throws -> CLIProcessResult {
  let result = try runImageToolProcess(tool, arguments: arguments)
  guard result.exitStatus == 0 else {
    throw CLIProcessFailure(
      detail: "\(tool) exited \(result.exitStatus): \(result.stderr)\(result.stdout)")
  }
  return result
}

private func readCLIFile(_ path: String) throws -> [UInt8] {
  [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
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

  /// The command report exposes the artifact's complete program-header
  /// census as stable key=value lines, so release reproduction evidence does
  /// not reduce the verified layout to one load count.
  @Test func reportCarriesTheCompleteSegmentCensus() throws {
    let fixture = try makeCLIAuthenticationFixture()
    defer { fixture.remove() }
    let report = try runTarwinImageVerify(arguments: ["aarch64", fixture.image])
    #expect(
      report.contains("segment-census-program-headers=")
        && report.contains("segment-census-loads=")
        && report.contains("segment-census-read-execute=")
        && report.contains("segment-census-read-only=")
        && report.contains("segment-census-read-write=")
        && report.contains("segment-census-other-protection=")
        && report.contains("segment-census-tls=")
        && report.contains("segment-census-relro=")
        && report.contains("segment-census-note=")
        && report.contains("segment-census-other="))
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

  /// The release tools themselves, not only their library entries, compose a
  /// signed boot artifact: link every role, prepare and attach its embedded
  /// proof, compose the TIRA archive, prepare and attach the detached proof,
  /// then authenticate both the archive and the kernel member through the
  /// verifier process. Repeating byte-producing steps must produce identical
  /// artifacts; no host name, time or invocation order enters them.
  @Test func commandLinePipelineBuildsReproducibleAuthenticatedBootArtifacts() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    func path(_ name: String) -> String {
      directory.appendingPathComponent(name).path
    }

    var input = StaticLink(architecture: .aarch64)
    input.relocatedSlots = 64
    let inputPath = try writeCLIFile(input.bytes(), named: "input.elf", in: directory)
    let chainPath = try writeCLIFile(testChain().chain, named: "chain.json", in: directory)

    func sign(_ artifact: String, role: String, unsignedPath: String) throws -> String {
      let messagePath = path("\(artifact).message")
      _ = try runImageToolSuccessfully(
        "tarwin-image-sign",
        arguments: ["message", "aarch64", role, unsignedPath, chainPath, messagePath])
      let proof = testSignatures(try readCLIFile(messagePath))
      let edPath = try writeCLIFile(proof.ed25519, named: "\(artifact).ed25519", in: directory)
      let mlPath = try writeCLIFile(proof.mldsa65, named: "\(artifact).mldsa65", in: directory)
      let signedPath = path("\(artifact).signed.timg")
      _ = try runImageToolSuccessfully(
        "tarwin-image-sign",
        arguments: [
          "attach", "aarch64", role, unsignedPath, chainPath, edPath, mlPath, signedPath,
        ])
      return signedPath
    }

    let imageInputs: [(artifact: String, role: String)] = [
      ("kernel", "kernel"),
      ("tessera.init", "system-executable"),
      ("devicekit.manager", "system-executable"),
      ("LibTessera", "system-framework"),
      ("nvme", "driver"),
    ]
    var signedImages: [String: String] = [:]
    for image in imageInputs {
      let unsignedPath = path("\(image.artifact).unsigned.timg")
      _ = try runImageToolSuccessfully(
        "tarwin-image-link",
        arguments: [
          "aarch64", inputPath, unsignedPath,
          "--train", "26.11.1", "--role", image.role,
        ])
      signedImages[image.artifact] = try sign(
        image.artifact, role: image.role, unsignedPath: unsignedPath)
    }
    guard let kernel = signedImages["kernel"], let initImage = signedImages["tessera.init"],
      let deviceKit = signedImages["devicekit.manager"], let libTessera = signedImages["LibTessera"],
      let driver = signedImages["nvme"]
    else { throw CLIProcessFailure(detail: "pipeline did not produce every signed image") }

    let configuration = try writeCLIFile(
      Array(
        "{\"flags\":[\"debug\"],\"kernelOptions\":[0,1,4],\"securityVersion\":3,\"slot\":\"A\"}"
          .utf8),
      named: "boot.json", in: directory)
    let systemRoot = try writeCLIFile(
      [1] + [UInt8](repeating: 0, count: 31), named: "system.root", in: directory)
    func composeArguments(_ output: String) -> [String] {
      [
        "aarch64", output,
        "--kernel", kernel,
        "--init", initImage,
        "--devicekit-manager", deviceKit,
        "--libtessera", libTessera,
        "--system-root", systemRoot,
        "--config", configuration,
        "--driver", "\(bootDriverPath)=\(driver)",
      ]
    }
    let archivePath = path("boot.tira")
    let repeatedArchivePath = path("boot-repeat.tira")
    _ = try runImageToolSuccessfully(
      "tarwin-image-compose", arguments: composeArguments(archivePath))
    _ = try runImageToolSuccessfully(
      "tarwin-image-compose", arguments: composeArguments(repeatedArchivePath))

    let bootMessagePath = path("boot.message")
    _ = try runImageToolSuccessfully(
      "tarwin-image-bootsign",
      arguments: ["message", archivePath, chainPath, bootMessagePath])
    let bootProof = testSignatures(try readCLIFile(bootMessagePath))
    let bootEdPath = try writeCLIFile(bootProof.ed25519, named: "boot.ed25519", in: directory)
    let bootMLPath = try writeCLIFile(bootProof.mldsa65, named: "boot.mldsa65", in: directory)
    let envelopePath = path("boot.tsg1")
    let repeatedEnvelopePath = path("boot-repeat.tsg1")
    _ = try runImageToolSuccessfully(
      "tarwin-image-bootsign",
      arguments: ["attach", archivePath, chainPath, bootEdPath, bootMLPath, envelopePath])
    _ = try runImageToolSuccessfully(
      "tarwin-image-bootsign",
      arguments: ["attach", archivePath, chainPath, bootEdPath, bootMLPath, repeatedEnvelopePath])

    let root = try writeCLIFile(cliSigningRoot(), named: "root.der", in: directory)
    let revocations = try writeCLIFile(
      cliEmptyRevocations(), named: "revocations.trv1", in: directory)
    let bootVerification = try runImageToolSuccessfully(
      "tarwin-image-verify",
      arguments: [
        "aarch64", "--boot-set", "--driver", bootDriverPath,
        "--signature", envelopePath,
        "--enrolled-root", "release=\(root)",
        "--revocations", revocations,
        "--at", String(testChainValidAt), archivePath,
      ])
    let kernelVerification = try runImageToolSuccessfully(
      "tarwin-image-verify",
      arguments: [
        "aarch64", "--authenticate",
        "--enrolled-root", "release=\(root)",
        "--revocations", revocations,
        "--at", String(testChainValidAt), kernel,
      ])

    let archiveBytes = try readCLIFile(archivePath)
    let repeatedArchiveBytes = try readCLIFile(repeatedArchivePath)
    let envelopeBytes = try readCLIFile(envelopePath)
    let repeatedEnvelopeBytes = try readCLIFile(repeatedEnvelopePath)
    #expect(archiveBytes == repeatedArchiveBytes && envelopeBytes == repeatedEnvelopeBytes)
    let bootLines = bootVerification.stdout.split(separator: "\n").map(String.init)
    #expect(
      bootVerification.stderr.isEmpty
        && bootLines.contains("archive-signature=detached-tsg1-authenticated")
        && bootLines.contains("archive-signer=release")
        && bootLines.contains("kernel-signature=native-image-authenticated")
        && bootLines.contains("kernel-signer=release"))
    let kernelLines = kernelVerification.stdout.split(separator: "\n").map(String.init)
    #expect(
      kernelVerification.stderr.isEmpty
        && kernelLines.contains("verification=signature-proof-verified")
        && kernelLines.contains("image-signature=native-image-authenticated")
        && kernelLines.contains("image-signer=release"))
  }

  /// Process plumbing preserves the authentication boundary: a refused
  /// artifact writes no partial report to standard output and carries the
  /// refusal on standard error with a nonzero exit status.
  @Test func commandLineAuthenticationRefusalUsesErrorChannelAndNonzeroExit() throws {
    let fixture = try makeCLIAuthenticationFixture(rootBytes: [1, 2, 3])
    defer { fixture.remove() }
    let result = try runImageToolProcess(
      "tarwin-image-verify",
      arguments: [
        "aarch64", "--authenticate", "--enrolled-root", "release=\(fixture.root)",
        "--revocations", fixture.revocations, "--at", String(testChainValidAt), fixture.image,
      ])
    #expect(
      result.exitStatus != 0
        && result.stdout.isEmpty
        && result.stderr.hasPrefix("tarwin-image-verify: native image signature does not authenticate:")
        && result.stderr.contains("authenticationRefused"))
  }
}
