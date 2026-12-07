import Foundation
import TarbootSet
import TarwinImage
import TarwinImageLink
import TarwinImageVerify
import TarwinLoader
import Testing

private func cliEmptyRevocations() -> [UInt8] {
  // Canonical TRV1 wire header: train 26.11.1, no build or serial entries.
  var bytes = [UInt8](repeating: 0, count: 20)
  bytes.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  return bytes
}

private func cliFinalizationEvidence() -> LoaderFinalizationEvidence {
  func cv(_ base: UInt32) -> BlakeCv {
    BlakeCv(
      w0: base, w1: base &+ 3, w2: base &+ 5, w3: base &+ 7,
      w4: base &+ 11, w5: base &+ 13, w6: base &+ 17, w7: base &+ 19)
  }
  return LoaderFinalizationEvidence(tvisaInput: cv(0x7100_0001), libtirrtBuild: cv(0x7200_0001))
}

private func cliHexDigest(_ value: BlakeCv) -> String {
  [value.w0, value.w1, value.w2, value.w3, value.w4, value.w5, value.w6, value.w7]
    .flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }
    .map { String(format: "%02x", $0) }
    .joined()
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

private func cliBaselineFeatures() throws -> [UInt8] {
  var features = [UInt8](
    repeating: 0, count: baselineCPUFeatureSetByteCount(KernelImageArchitecture.aarch64.machine))
  let written = features.withUnsafeMutableBytes {
    writeBaselineCPUFeatureSet(KernelImageArchitecture.aarch64.machine, into: $0)
  }
  try #require(written == features.count)
  return features
}

private func cliExecutionArguments(
  image: String, root: String, revocations: String, features: String, entitlements: String,
  vscale: String = "1"
) -> [String] {
  [
    "aarch64", "--execute",
    "--enrolled-root", "release=\(root)",
    "--revocations", revocations,
    "--at", String(testChainValidAt),
    "--current-train", "26.11.1",
    "--architecture-baseline", "yes",
    "--trusted-features", features,
    "--process-vscale", vscale,
    "--entitlement-policy", entitlements,
    "--installation", "certified",
    "--device-key", "this-device",
    "--developer-mode", "no",
    image,
  ]
}

private func cliSharedExecutionArguments(
  image: String, root: String, revocations: String, features: String, entitlements: String
) -> [String] {
  var arguments = cliExecutionArguments(
    image: image, root: root, revocations: revocations,
    features: features, entitlements: entitlements)
  arguments[1] = "--execute-shared"
  guard let scaleIndex = arguments.firstIndex(of: "--process-vscale") else {
    Issue.record("execution fixture lost --process-vscale")
    return arguments
  }
  arguments.remove(at: scaleIndex + 1)
  arguments.remove(at: scaleIndex)
  return arguments
}

private struct CLIExecutionFixture {
  var directory: URL
  var image: String
  var root: String
  var revocations: String
  var features: String
  var entitlements: String

  func remove() { try? FileManager.default.removeItem(at: directory) }
}

private func makeCLIExecutionFixture(features featureBytes: [UInt8]? = nil) throws -> CLIExecutionFixture {
  let directory = try cliFixtureDirectory()
  let signed = try cliSignImage(bootSetImage(.kernel), role: .kernel)
  let image = try writeCLIFile(signed, named: "kernel.signed.timg", in: directory)
  let root = try writeCLIFile(cliSigningRoot(), named: "root.der", in: directory)
  let revocations = try writeCLIFile(cliEmptyRevocations(), named: "revocations.trv1", in: directory)
  let featureWire = try featureBytes ?? cliBaselineFeatures()
  let features = try writeCLIFile(featureWire, named: "features.tvfs", in: directory)
  let entitlements = try writeCLIFile(Array("[]".utf8), named: "policy.json", in: directory)
  return CLIExecutionFixture(
    directory: directory, image: image, root: root, revocations: revocations,
    features: features, entitlements: entitlements)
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

private func cliSignedBootSet(
  driver driverOverride: [UInt8]? = nil
) throws -> (archive: [UInt8], envelope: [UInt8]) {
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
        bytes: cliSignImage(
          bootSetImage(.systemExecutable, trapTable: true), role: .systemExecutable)),
      BootSetMember(
        path: "devicekit.manager",
        bytes: cliSignImage(bootSetImage(.systemExecutable), role: .systemExecutable)),
      BootSetMember(
        path: "LibTessera",
        bytes: cliSignImage(bootSetImage(.systemFramework), role: .systemFramework)),
      BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
      BootSetMember(
        path: bootDriverPath,
        bytes: driverOverride ?? cliSignImage(bootSetImage(.driver), role: .driver)),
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

  /// The command report exposes the artifact's complete program-header
  /// census as stable key=value lines, so release reproduction evidence does
  /// not reduce the verified layout to one load count.
  @Test func reportCarriesTheCompleteSegmentCensus() throws {
    let fixture = try makeCLIAuthenticationFixture()
    defer { fixture.remove() }
    let report = try runTarwinImageVerify(arguments: ["aarch64", fixture.image])
    let imageBytes = Array(try Data(contentsOf: URL(fileURLWithPath: fixture.image)))
    let verification = try verifyImageArtifact(imageBytes, architecture: .aarch64, role: .kernel)
    let linkageWrites = try #require(verification.signedLinkageWriteCount)
    #expect(
      report.contains("linkage-validation=signed-write-set-proven\n")
        && report.contains("linkage-writes=\(linkageWrites)\n")
        && report.contains("image-extent-bytes=\(verification.imageExtentBytes)\n")
        && report.contains("load-alignment=\(verification.strictestLoadAlignment)\n")
        && report.contains("segment-census-program-headers=")
        && report.contains("segment-census-loads=")
        && report.contains("segment-census-read-execute=")
        && report.contains("segment-census-read-only=")
        && report.contains("segment-census-read-write=")
        && report.contains("segment-census-other-protection=")
        && report.contains("segment-census-tls=")
        && report.contains("segment-census-relro=")
        && report.contains("segment-census-note=")
        && report.contains("segment-census-other=")
        && report.contains("trap-entries=\(verification.trapEntryCount)\n")
        && report.contains("exports=\(verification.exportCount)\n"))
  }

  /// The command consumes independent finalization evidence as hexadecimal
  /// BLAKE3-256 digests, reports note 6's hashes and marks that evidence as
  /// verified only after byte equality inside the validated note stream.
  @Test func finalizationEvidenceProducesAStableVerifiedReport() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let evidence = cliFinalizationEvidence()
    let finalized = try finalizeNativeImage(
      bootSetImage(.kernel), architecture: .aarch64, evidence: evidence)
    let image = try writeCLIFile(finalized, named: "kernel-final.timg", in: directory)
    let inputHex = cliHexDigest(evidence.tvisaInput)
    let buildHex = cliHexDigest(evidence.libtirrtBuild)
    let report = try runTarwinImageVerify(arguments: [
      "aarch64", "--finalization-evidence", "\(inputHex):\(buildHex)", image,
    ])
    #expect(
      report.contains("finalized=yes\n")
        && report.contains("finalizer-tvisa-blake3-256=\(inputHex)\n")
        && report.contains("finalizer-build-blake3-256=\(buildHex)\n")
        && report.contains("finalization-evidence=verified\n"))
  }

  /// Finalization evidence is exact admission input. The same finalized
  /// artifact fails closed when either independent hash differs rather than
  /// reporting merely informational note contents.
  @Test func wrongFinalizationEvidenceRefusesTheImage() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let evidence = cliFinalizationEvidence()
    let finalized = try finalizeNativeImage(
      bootSetImage(.kernel), architecture: .aarch64, evidence: evidence)
    let image = try writeCLIFile(finalized, named: "kernel-final.timg", in: directory)
    let wrongBuild = String(repeating: "0", count: 64)
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: [
        "aarch64", "--finalization-evidence",
        "\(cliHexDigest(evidence.tvisaInput)):\(wrongBuild)", image,
      ])
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("note 6 does not match") == true)
  }

  /// The finalizer command is the producer half of the same evidence flow:
  /// it writes bytes the verifier independently admits with the supplied
  /// hashes, and repeating the transformation produces identical bytes.
  @Test func finalizerCommandProducesReproducibleVerifiableImages() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = try writeCLIFile(bootSetImage(.kernel), named: "kernel.timg", in: directory)
    let output = directory.appendingPathComponent("kernel-final.timg").path
    let repeated = directory.appendingPathComponent("kernel-final-again.timg").path
    let evidence = cliFinalizationEvidence()
    let evidenceText = "\(cliHexDigest(evidence.tvisaInput)):\(cliHexDigest(evidence.libtirrtBuild))"
    for path in [output, repeated] {
      _ = try runImageToolSuccessfully(
        "tarwin-image-finalize",
        arguments: ["aarch64", "--evidence", evidenceText, input, path])
    }
    let bytes = try readCLIFile(output)
    let repeatedBytes = try readCLIFile(repeated)
    #expect(bytes == repeatedBytes)
    let report = try runTarwinImageVerify(arguments: [
      "aarch64", "--finalization-evidence", evidenceText, output,
    ])
    #expect(report.contains("finalized=yes\n") && report.contains("finalization-evidence=verified\n"))
  }

  /// `--execute` is the complete command surface over the loader's production
  /// execution admission: all train, CPU, vector-scale, entitlement-policy and
  /// installation facts are explicit independent inputs, and admission reports
  /// the signed entitlement mask rather than merely repeating artifact facts.
  @Test func executionAdmissionCommandReportsAdmittedSignedKernel() throws {
    let fixture = try makeCLIExecutionFixture()
    defer { fixture.remove() }
    let report = try runTarwinImageVerify(
      arguments: cliExecutionArguments(
        image: fixture.image, root: fixture.root, revocations: fixture.revocations,
        features: fixture.features, entitlements: fixture.entitlements))
    #expect(
      report.contains("execution-admission=admitted\n")
        && report.contains("execution-entitlement-mask=0x0\n")
        && report.contains("signed=yes\n"))
  }

  /// Shared execution admission is the verifier's judge-once evidence level:
  /// every machine-independent fact is still explicit, while the process
  /// vector-scale input is deliberately absent and reported as deferred.
  @Test func sharedExecutionAdmissionCommandReportsDeferredProcessScale() throws {
    let fixture = try makeCLIExecutionFixture()
    defer { fixture.remove() }
    let report = try runTarwinImageVerify(
      arguments: cliSharedExecutionArguments(
        image: fixture.image, root: fixture.root, revocations: fixture.revocations,
        features: fixture.features, entitlements: fixture.entitlements))
    #expect(
      report.contains("execution-admission=shared-admitted\n")
        && report.contains("execution-process-scale=deferred\n")
        && report.contains("execution-entitlement-mask=0x0\n")
        && report.contains("signed=yes\n"))
  }

  /// A scale supplied to shared execution is not ignored. It is command
  /// misuse because ignoring it would let an operator believe the per-process
  /// half had been judged when the evidence level explicitly deferred it.
  @Test func sharedExecutionAdmissionRejectsAProcessScaleInput() throws {
    let fixture = try makeCLIExecutionFixture()
    defer { fixture.remove() }
    var arguments = cliSharedExecutionArguments(
      image: fixture.image, root: fixture.root, revocations: fixture.revocations,
      features: fixture.features, entitlements: fixture.entitlements)
    guard let imageIndex = arguments.lastIndex(of: fixture.image) else {
      Issue.record("shared execution fixture lost its image path")
      return
    }
    arguments.insert(contentsOf: ["--process-vscale", "1"], at: imageIndex)
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: arguments)
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("defers the process vector scale") == true)
  }

  /// Shared execution does not relax machine-independent admission. CPU
  /// evidence still comes from the caller and the loader's exact refusal is
  /// preserved before any process scale exists.
  @Test func sharedExecutionAdmissionReportsMissingCPUFeatureAsFailure() throws {
    let fixture = try makeCLIExecutionFixture(features: [0, 0])
    defer { fixture.remove() }
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(
        arguments: cliSharedExecutionArguments(
          image: fixture.image, root: fixture.root, revocations: fixture.revocations,
          features: fixture.features, entitlements: fixture.entitlements))
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("unsupportedCPUFeature") == true)
  }

  /// CPU truth is independent evidence at the command boundary. A canonical
  /// empty feature set is well formed input but cannot satisfy the signed
  /// kernel's baseline target, producing the loader's exact TVISA refusal.
  @Test func executionAdmissionCommandReportsMissingCPUFeatureAsFailure() throws {
    let fixture = try makeCLIExecutionFixture(features: [0, 0])
    defer { fixture.remove() }
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(
        arguments: cliExecutionArguments(
          image: fixture.image, root: fixture.root, revocations: fixture.revocations,
          features: fixture.features, entitlements: fixture.entitlements))
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("unsupportedCPUFeature") == true)
  }

  /// Process vector scale remains exact execution evidence at the command
  /// boundary. The same authenticated image that admits at scale one carries
  /// the loader's TVISA-RT-0002 cause at another scale rather than degrading
  /// to a generic verification failure.
  @Test func executionAdmissionCommandReportsProcessScaleRefusal() throws {
    let fixture = try makeCLIExecutionFixture()
    defer { fixture.remove() }
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(
        arguments: cliExecutionArguments(
          image: fixture.image, root: fixture.root, revocations: fixture.revocations,
          features: fixture.features, entitlements: fixture.entitlements, vscale: "2"))
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("incompatibleProcessVScale") == true)
  }

  /// `--execute` includes authentication rather than being a parallel mode.
  /// Asking for both is command misuse, so the operator cannot believe two
  /// different evidence levels were composed in an undocumented order.
  @Test func executeCannotBeCombinedWithAuthenticate() throws {
    let fixture = try makeCLIExecutionFixture()
    defer { fixture.remove() }
    var arguments = cliExecutionArguments(
      image: fixture.image, root: fixture.root, revocations: fixture.revocations,
      features: fixture.features, entitlements: fixture.entitlements)
    guard let index = arguments.firstIndex(of: "--execute") else {
      Issue.record("fixture lost --execute")
      return
    }
    arguments.insert("--authenticate", at: index + 1)
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: arguments)
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("do not combine") == true)
  }

  /// The execution mode never invents train or platform facts. Omitting even
  /// one explicit fact is command misuse before any artifact authentication.
  @Test func executionAdmissionRequiresEveryIndependentFact() throws {
    let fixture = try makeCLIExecutionFixture()
    defer { fixture.remove() }
    var arguments = cliExecutionArguments(
      image: fixture.image, root: fixture.root, revocations: fixture.revocations,
      features: fixture.features, entitlements: fixture.entitlements)
    guard let index = arguments.firstIndex(of: "--current-train") else {
      Issue.record("fixture lost --current-train")
      return
    }
    arguments.remove(at: index + 1)
    arguments.remove(at: index)
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: arguments)
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("--execute needs --current-train") == true)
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
    let proven = try verifyBootSetArtifact(
      bootSet.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    #expect(
      lines.contains("archive-signature=detached-tsg1-authenticated")
        && lines.contains("archive-signer=release")
        && lines.contains("kernel-signature=native-image-authenticated")
        && lines.contains("kernel-signer=release")
        && lines.contains("member-signatures=all-native-images-authenticated")
        && lines.contains("init-signer=release")
        && lines.contains("devicekit-manager-signer=release")
        && lines.contains("libtessera-signer=release")
        && lines.contains("driver.0-signer=release")
        && lines.contains("kernel-linkage-validation=signed-write-set-proven")
        && lines.contains("init-linkage-validation=signed-write-set-proven")
        && lines.contains("driver.0-linkage-validation=signed-write-set-proven")
        && lines.contains("kernel-trap-entries=\(proven.kernel.trapEntryCount)")
        && lines.contains("init-trap-entries=\(proven.initProcess.trapEntryCount)")
        && lines.contains("kernel-exports=\(proven.kernel.exportCount)")
        && lines.contains("libtessera-exports=\(proven.libTessera.exportCount)")
        && lines.contains(
          "libtessera-system-call-interval=0x\(String(proven.libTessera.singularExecutableInterval!.lowerBound, radix: 16)):0x\(String(proven.libTessera.singularExecutableInterval!.upperBound, radix: 16))")
        && lines.contains("verification=inventory-and-native-image-proofs-valid"))
  }

  /// A detached archive signature authenticates even an unsigned member as
  /// archive bytes, but production boot-set verification still refuses that
  /// member as embedded native-image signature evidence. Bring-up archives
  /// remain available through the same internal verifier without --signature.
  @Test func signedBootSetRejectsAnUnsignedNativeImageMember() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let bootSet = try cliSignedBootSet(driver: bootSetImage(.driver))
    let archive = try writeCLIFile(bootSet.archive, named: "boot.tira", in: directory)
    let envelope = try writeCLIFile(bootSet.envelope, named: "boot.tsg1", in: directory)
    let root = try writeCLIFile(cliSigningRoot(), named: "root.der", in: directory)
    let revocations = try writeCLIFile(
      cliEmptyRevocations(), named: "revocations.trv1", in: directory)
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: [
        "aarch64", "--boot-set", "--driver", bootDriverPath, "--signature", envelope,
        "--enrolled-root", "release=\(root)", "--revocations", revocations,
        "--at", String(testChainValidAt), archive,
      ])
    } catch let error {
      failure = error
    }
    #expect(
      failure?.message.contains("boot-set member \(bootDriverPath) signature") == true
        && failure?.message.contains("unsignedImage") == true)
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
        && bootLines.contains("kernel-signer=release")
        && bootLines.contains("member-signatures=all-native-images-authenticated")
        && bootLines.contains("init-signer=release")
        && bootLines.contains("devicekit-manager-signer=release")
        && bootLines.contains("libtessera-signer=release")
        && bootLines.contains("driver.0-signer=release"))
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

  /// Protected boot admission is explicit command evidence in the same way
  /// machine admission is: the selected slot and monotonic floor are supplied
  /// independently, the archive cannot grant them to itself, and the stable
  /// report records both the admission and the evidence boundary used.
  @Test func bootSetBootAdmissionCommandReportsProtectedEvidence() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let signed = try cliSignedBootSet()
    let archive = try writeCLIFile(signed.archive, named: "boot.tira", in: directory)
    let envelope = try writeCLIFile(signed.envelope, named: "boot.tsg1", in: directory)
    let root = try writeCLIFile(cliSigningRoot(), named: "root.der", in: directory)
    let revocations = try writeCLIFile(
      cliEmptyRevocations(), named: "revocations.trv1", in: directory)
    let report = try runTarwinImageVerify(arguments: [
      "aarch64", "--boot-set", "--driver", bootDriverPath,
      "--signature", envelope,
      "--enrolled-root", "release=\(root)",
      "--revocations", revocations,
      "--at", String(testChainValidAt),
      "--boot-admission", "--selected-slot", "a", "--security-floor", "3",
      archive,
    ])
    let lines = report.split(separator: "\n").map(String.init)
    #expect(
      lines.contains("boot-admission=admitted")
        && lines.contains("boot-selected-slot=a")
        && lines.contains("security-floor=3")
        && lines.contains("archive-signature=detached-tsg1-authenticated"))
  }

  /// A monotonic floor above the boot set's security version is rollback
  /// evidence even when the detached archive proof and every embedded native
  /// image proof authenticate. The command refuses the boot-set admission
  /// rather than reporting cryptographic success as boot authority.
  @Test func bootSetBootAdmissionCommandRefusesARollbackFloor() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let signed = try cliSignedBootSet()
    let archive = try writeCLIFile(signed.archive, named: "boot.tira", in: directory)
    let envelope = try writeCLIFile(signed.envelope, named: "boot.tsg1", in: directory)
    let root = try writeCLIFile(cliSigningRoot(), named: "root.der", in: directory)
    let revocations = try writeCLIFile(
      cliEmptyRevocations(), named: "revocations.trv1", in: directory)
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: [
        "aarch64", "--boot-set", "--driver", bootDriverPath,
        "--signature", envelope,
        "--enrolled-root", "release=\(root)",
        "--revocations", revocations,
        "--at", String(testChainValidAt),
        "--boot-admission", "--selected-slot", "a", "--security-floor", "4",
        archive,
      ])
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("rollback") == true)
  }

  /// Slot evidence is exact: the same archive is not admitted as slot B when
  /// its authenticated configuration names slot A.
  @Test func bootSetBootAdmissionCommandRefusesASlotMismatch() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let archive = try writeCLIFile(
      verificationBootSet().archive, named: "boot.tira", in: directory)
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: [
        "aarch64", "--boot-set", "--driver", bootDriverPath,
        "--boot-admission", "--selected-slot", "b", "--security-floor", "3",
        archive,
      ])
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("slotMismatch") == true)
  }

  /// Boot admission evidence is all-or-nothing command input. A selected
  /// slot without the independent monotonic floor is never treated as a
  /// weaker but successful boot-context proof.
  @Test func bootSetBootAdmissionRequiresTheSecurityFloor() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let archive = try writeCLIFile(
      verificationBootSet().archive, named: "boot.tira", in: directory)
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: [
        "aarch64", "--boot-set", "--driver", bootDriverPath,
        "--boot-admission", "--selected-slot", "a", archive,
      ])
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("--security-floor") == true)
  }

  /// The command can represent a failed protected floor read explicitly.
  /// That input is exact negative evidence rather than an omitted question,
  /// and the failure carries tarboot's security-floor-unavailable outcome.
  @Test func bootSetBootAdmissionReportsAnUnavailableSecurityFloor() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let archive = try writeCLIFile(
      verificationBootSet().archive, named: "boot.tira", in: directory)
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: [
        "aarch64", "--boot-set", "--driver", bootDriverPath,
        "--boot-admission", "--selected-slot", "a", "--security-floor", "unavailable",
        archive,
      ])
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("securityFloorUnavailable") == true)
  }

  /// Boot-set machine admission is explicit command evidence. The verifier
  /// consumes the current train, architecture-baseline answer, trusted
  /// CPU-feature wire set and process vector scale from files and arguments,
  /// never from the host, and its report distinguishes target admission from
  /// archive/signature verification.
  @Test func bootSetMachineAdmissionCommandReportsIndependentTargetEvidence() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let signed = try cliSignedBootSet()
    let archive = try writeCLIFile(signed.archive, named: "boot.tira", in: directory)
    let envelope = try writeCLIFile(signed.envelope, named: "boot.tsg1", in: directory)
    let root = try writeCLIFile(cliSigningRoot(), named: "root.der", in: directory)
    let revocations = try writeCLIFile(
      cliEmptyRevocations(), named: "revocations.trv1", in: directory)
    let features = try writeCLIFile(
      cliBaselineFeatures(), named: "features.tvfs", in: directory)
    let report = try runTarwinImageVerify(arguments: [
      "aarch64", "--boot-set", "--driver", bootDriverPath,
      "--signature", envelope,
      "--enrolled-root", "release=\(root)",
      "--revocations", revocations,
      "--at", String(testChainValidAt),
      "--machine-admission",
      "--current-train", "26.11.1",
      "--architecture-baseline", "yes",
      "--trusted-features", features,
      "--process-vscale", "1",
      archive,
    ])
    let lines = report.split(separator: "\n").map(String.init)
    #expect(
      lines.contains("artifact=boot-set")
        && lines.contains("verification=inventory-and-native-image-proofs-valid")
        && lines.contains("archive-signature=detached-tsg1-authenticated")
        && lines.contains("member-signatures=all-native-images-authenticated")
        && lines.contains("machine-admission=target-admitted"))
  }

  /// The baseline answer is Boolean command evidence, not a truthy string.
  /// Any spelling other than the documented answers is refused before target
  /// admission rather than being silently interpreted as unsupported.
  @Test func bootSetMachineAdmissionRejectsAnAmbiguousBaselineAnswer() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let archive = try writeCLIFile(
      verificationBootSet().archive, named: "boot.tira", in: directory)
    let features = try writeCLIFile(
      cliBaselineFeatures(), named: "features.tvfs", in: directory)
    var failure: TarwinImageVerifyFailure?
    do {
      _ = try runTarwinImageVerify(arguments: [
        "aarch64", "--boot-set", "--driver", bootDriverPath,
        "--machine-admission", "--current-train", "26.11.1",
        "--architecture-baseline", "perhaps", "--trusted-features", features,
        "--process-vscale", "1", archive,
      ])
    } catch let error {
      failure = error
    }
    #expect(failure?.message.contains("needs yes or no") == true)
  }

  /// Without `--machine-admission` the same machine input files are not
  /// silently reinterpreted as one-image execution evidence in boot-set mode;
  /// the command fails before reading them as authority.
  @Test func bootSetRejectsMachineEvidenceWithoutTheExplicitAdmissionMode() throws {
    let directory = try cliFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let archive = try writeCLIFile(
      verificationBootSet().archive, named: "boot.tira", in: directory)
    let features = try writeCLIFile(
      cliBaselineFeatures(), named: "features.tvfs", in: directory)
    var refused = false
    do {
      _ = try runTarwinImageVerify(arguments: [
        "aarch64", "--boot-set", "--driver", bootDriverPath,
        "--current-train", "26.11.1",
        "--architecture-baseline", "yes",
        "--trusted-features", features,
        "--process-vscale", "1",
        archive,
      ])
    } catch {
      refused = true
    }
    #expect(refused)
  }
}
