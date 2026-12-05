import Foundation
import TarwinImage
import TarwinImageLink

// tarwin-image-verify <aarch64|x64|rv64> [--role <kernel|system-executable|system-framework|driver>] <image>
//
// Verifies one image artifact against the loader's own consumer inspections
// (Tarwin §7.1, §7.5) and reports what verification established as stable
// key=value lines. An unsigned image must pass the unsigned-artifact
// inspection; a signed image must additionally have its recomputed build
// identifier, transcript and hybrid proof verify against the leaf keys of
// the chain it carries. Chain enrollment, signer policy, train admission and
// CPU admission remain the consumer's platform decisions; this tool is the
// exact format and integrity evidence a release reproduction pipeline needs
// before those decisions apply.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-verify: \(message)\n".utf8))
  exit(1)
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
      + " [--role <kernel|system-executable|system-framework|driver>] <image>")
}
var role = ImageRole.kernel
var positional: [String] = []
var index = 1
while index < arguments.count {
  if arguments[index] == "--role" {
    index += 1
    guard index < arguments.count, let parsed = ImageRole(arguments[index]) else {
      fail("--role needs kernel, system-executable, system-framework or driver")
    }
    role = parsed
  } else {
    positional.append(arguments[index])
  }
  index += 1
}
guard positional.count == 1 else { fail("exactly one image file") }
guard let contents = FileManager.default.contents(atPath: positional[0]), !contents.isEmpty else {
  fail("cannot read \(positional[0])")
}

let verification: ImageVerification
do {
  verification = try verifyImageArtifact([UInt8](contents), architecture: architecture, role: role)
} catch ImageVerificationRejection.notAnImage {
  fail("not an image of architecture \(arguments[0]) and this role")
} catch ImageVerificationRejection.signatureProofInvalid {
  fail("signed structure, but the build identifier or hybrid proof does not verify")
} catch ImageVerificationRejection.roleMismatch(let profile, let kind) {
  fail("note 7 is profile \(profile) kind \(kind), not the required role")
} catch {
  fail("unreachable verification error")
}

func version(_ v: KernelImageVersion) -> String { "\(v.year).\(v.month).\(v.week)" }
var lines: [String] = []
lines.append("architecture=\(arguments[0])")
lines.append("signed=\(verification.signed ? "yes" : "no")")
lines.append("verification=\(verification.signed ? "signature-proof-verified" : "unsigned-artifact-valid")")
lines.append("build-id=\(verification.buildID.map { String(format: "%02x", $0) }.joined())")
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
