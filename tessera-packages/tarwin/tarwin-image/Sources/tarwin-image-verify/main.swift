import Foundation
import TarwinImage
import TarwinImageLink

// tarwin-image-verify <aarch64|x64|rv64> [--role <kernel|system-executable|system-framework|driver>] <image>
// tarwin-image-verify <aarch64|x64|rv64> --boot-set --driver <path> [--driver <path>...] <archive>
//
// Verifies image artifacts against the loader's own consumer inspections
// (Tarwin §7.1, §7.5) and reports what verification established as stable
// key=value lines. An unsigned image must pass the unsigned-artifact
// inspection; a signed image must additionally have its recomputed build
// identifier, transcript and hybrid proof verify against the leaf keys of
// the chain it carries.
//
// Boot-set verification composes tarboot's complete TIRA inventory scan,
// exact member digests and canonical boot configuration with those image
// proofs for the kernel and every early native image (§6.3). TIRA carries
// no detached platform signature: archive-signature authentication, chain
// enrollment, signer policy, train admission and CPU admission remain the
// consumer's platform decisions and must be verified separately before the
// artifact is boot authority.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-verify: \(message)\n".utf8))
  exit(1)
}

func hex(_ bytes: [UInt8]) -> String {
  bytes.map { String(format: "%02x", $0) }.joined()
}

let arguments = Array(CommandLine.arguments.dropFirst())
let architecture: KernelImageArchitecture?
switch arguments.first {
case "aarch64": architecture = .aarch64
case "x64": architecture = .x64
case "rv64": architecture = .rv64
default: architecture = nil
}
guard arguments.count >= 2, let architecture else {
  fail(
    "usage: tarwin-image-verify <aarch64|x64|rv64>"
      + " [--role <kernel|system-executable|system-framework|driver>] <image>"
      + " or tarwin-image-verify <aarch64|x64|rv64> --boot-set"
      + " --driver <path> [--driver <path>...] <archive>")
}
var role = ImageRole.kernel
var roleGiven = false
var bootSetMode = false
var driverNames: [String] = []
var positional: [String] = []
var index = 1
while index < arguments.count {
  switch arguments[index] {
  case "--role":
    index += 1
    guard index < arguments.count, let parsed = ImageRole(arguments[index]) else {
      fail("--role needs kernel, system-executable, system-framework or driver")
    }
    role = parsed
    roleGiven = true
  case "--boot-set":
    bootSetMode = true
  case "--driver":
    index += 1
    guard index < arguments.count, !arguments[index].isEmpty else {
      fail("--driver needs an archive path")
    }
    driverNames.append(arguments[index])
  default:
    positional.append(arguments[index])
  }
  index += 1
}
guard positional.count == 1 else { fail("exactly one artifact file") }
guard let contents = FileManager.default.contents(atPath: positional[0]), !contents.isEmpty else {
  fail("cannot read \(positional[0])")
}
let artifact = [UInt8](contents)

if bootSetMode {
  guard !roleGiven else { fail("--role is for one image, not --boot-set") }
  guard !driverNames.isEmpty else { fail("--boot-set needs at least one --driver") }
  let verification: BootSetVerification
  do {
    verification = try verifyBootSetArtifact(
      artifact, architecture: architecture, driverNames: driverNames)
  } catch BootSetVerificationRejection.inventory(let refusal) {
    fail("boot-set inventory refused: \(refusal)")
  } catch BootSetVerificationRejection.memberExtentUnreadable(let member) {
    fail("boot-set member extent is unreadable: \(member)")
  } catch BootSetVerificationRejection.image(let member, let rejection) {
    fail("boot-set member \(member) does not verify: \(rejection)")
  }

  var lines: [String] = []
  lines.append("artifact=boot-set")
  lines.append("architecture=\(arguments[0])")
  lines.append("verification=inventory-and-native-image-proofs-valid")
  lines.append("archive-signature=external-policy-required")
  lines.append("archive-bytes=\(verification.archiveBytes)")
  lines.append("slot=\(verification.slot)")
  lines.append("security-version=\(verification.securityVersion)")
  lines.append("flags=0x\(String(verification.flags, radix: 16))")
  lines.append("kernel-options=0x\(String(verification.kernelOptions, radix: 16))")
  lines.append("system-root=\(hex(verification.systemRootHash))")
  lines.append("drivers=\(verification.driverCount)")
  lines.append("device-tree-overlays=\(verification.deviceTreeOverlayCount)")
  func imageLines(_ name: String, _ image: ImageVerification) {
    lines.append("\(name)-signed=\(image.signed ? "yes" : "no")")
    lines.append("\(name)-build-id=\(hex(image.buildID))")
    lines.append("\(name)-target=\(image.target)")
    lines.append("\(name)-features=\(image.featureCount)")
  }
  imageLines("kernel", verification.kernel)
  imageLines("init", verification.initProcess)
  imageLines("devicekit-manager", verification.deviceKitManager)
  imageLines("libtessera", verification.libTessera)
  for (index, driver) in verification.drivers.enumerated() {
    imageLines("driver.\(index)", driver)
  }
  FileHandle.standardOutput.write(Data((lines.joined(separator: "\n") + "\n").utf8))
  exit(0)
}

guard driverNames.isEmpty else { fail("--driver is for --boot-set") }
let verification: ImageVerification
do {
  verification = try verifyImageArtifact(artifact, architecture: architecture, role: role)
} catch ImageVerificationRejection.notAnImage {
  fail("not an image of architecture \(arguments[0]) and this role")
} catch ImageVerificationRejection.signatureProofInvalid {
  fail("signed structure, but the build identifier or hybrid proof does not verify")
} catch ImageVerificationRejection.roleMismatch(let profile, let kind) {
  fail("note 7 is profile \(profile) kind \(kind), not the required role")
}

func version(_ v: KernelImageVersion) -> String { "\(v.year).\(v.month).\(v.week)" }
var lines: [String] = []
lines.append("architecture=\(arguments[0])")
lines.append("signed=\(verification.signed ? "yes" : "no")")
lines.append("verification=\(verification.signed ? "signature-proof-verified" : "unsigned-artifact-valid")")
lines.append("build-id=\(hex(verification.buildID))")
lines.append("entry=0x\(String(verification.entry, radix: 16))")
lines.append("segments=\(verification.loadSegments)")
lines.append("loader-records=\(verification.hasLoaderRecords ? "yes" : "no")")
lines.append("train-build=\(version(verification.buildTrain))")
lines.append("train-tir=\(version(verification.tirVersion))")
lines.append("train-expiry=\(version(verification.expiryTrain))")
lines.append("target=\(verification.target)")
lines.append("features=\(verification.featureCount)")
switch verification.scalableVectors {
case .agnostic: lines.append("svec=agnostic")
case .fixed(let vscale): lines.append("svec=fixed:\(vscale)")
}
lines.append("profile=\(verification.profile)")
lines.append("kind=\(verification.kind)")
lines.append("entitlements=\(verification.entitlementCount)")
lines.append("entitlement-bytes=\(verification.entitlementBytes.count)")
FileHandle.standardOutput.write(Data((lines.joined(separator: "\n") + "\n").utf8))
