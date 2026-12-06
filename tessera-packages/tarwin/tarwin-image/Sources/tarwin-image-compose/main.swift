import Foundation
import TarbootSet
import TarwinImage
import TarwinImageHost
import TarwinImageLink

// tarwin-image-compose <aarch64|x64|rv64> <archive-out>
//   --kernel <image> --init <image> --devicekit-manager <image>
//   --libtessera <image> --system-root <file> --config <boot.json>
//   --driver <archive-path>=<image> [--driver <archive-path>=<image>...]
//   [--member <archive-path>=<file>...] [--allow-unsigned]
//
// Compose one complete TIRA boot set from final native-image artifact files.
// Member payloads stream through bounded memory, so the archive's size is not
// the composing machine's resident memory requirement. The output is
// installed only after the streaming TIRA producer's exact archive checks and
// the independent boot-set artifact proof over the written bytes both pass.
// Production composition requires every native image's hybrid signature
// proof; --allow-unsigned is the explicit bring-up exception. The archive's
// detached TSG1 signature and signer enrollment remain separate
// release-policy artifacts.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-compose: \(message)\n".utf8))
  exit(1)
}

func assignment(_ value: String, option: String) -> (archivePath: String, file: String) {
  guard let equals = value.firstIndex(of: "=") else {
    fail("\(option) needs <archive-path>=<file>")
  }
  let archivePath = String(value[..<equals])
  let file = String(value[value.index(after: equals)...])
  guard !archivePath.isEmpty, !file.isEmpty else {
    fail("\(option) needs <archive-path>=<file>")
  }
  return (archivePath, file)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let architecture: KernelImageArchitecture?
if let first = arguments.first {
  switch first {
  case "aarch64": architecture = .aarch64
  case "x64": architecture = .x64
  case "rv64": architecture = .rv64
  default: architecture = nil
  }
} else {
  architecture = nil
}
guard arguments.count >= 2, let architecture else {
  fail(
    "usage: tarwin-image-compose <aarch64|x64|rv64> <archive-out>"
      + " --kernel <image> --init <image> --devicekit-manager <image>"
      + " --libtessera <image> --system-root <file> --config <boot.json>"
      + " --driver <archive-path>=<image> [--driver <archive-path>=<image>...]"
      + " [--member <archive-path>=<file>...] [--allow-unsigned]")
}
let outputPath = arguments[1]
var fixed: [String: String] = [:]
var drivers: [(archivePath: String, file: String)] = []
var extraMembers: [(archivePath: String, file: String)] = []
var allowUnsigned = false

@MainActor func setFixed(_ name: String, _ value: String) {
  guard fixed[name] == nil else { fail("--\(name) given twice") }
  fixed[name] = value
}

var index = 2
while index < arguments.count {
  let argument = arguments[index]
  func value() -> String {
    index += 1
    guard index < arguments.count else { fail("\(argument) needs a value") }
    return arguments[index]
  }
  switch argument {
  case "--kernel", "--init", "--devicekit-manager", "--libtessera", "--system-root", "--config":
    setFixed(String(argument.dropFirst(2)), value())
  case "--driver":
    drivers.append(assignment(value(), option: "--driver"))
  case "--member":
    extraMembers.append(assignment(value(), option: "--member"))
  case "--allow-unsigned":
    allowUnsigned = true
  default:
    fail("unknown argument \(argument)")
  }
  index += 1
}

for required in ["kernel", "init", "devicekit-manager", "libtessera", "system-root", "config"] {
  guard fixed[required] != nil else { fail("--\(required) is required") }
}
guard !drivers.isEmpty else { fail("at least one --driver is required") }
guard Set(drivers.map(\.archivePath)).count == drivers.count else {
  fail("driver archive paths must be distinct")
}

guard let kernelPath = fixed["kernel"], let configurationPath = fixed["config"],
  let initPath = fixed["init"], let deviceKitPath = fixed["devicekit-manager"],
  let libTesseraPath = fixed["libtessera"], let systemRootPath = fixed["system-root"]
else { fail("fixed input missing after validation") }

var members = [
  BootSetFileMember(path: "kernel", file: kernelPath),
  BootSetFileMember(path: "boot.json", file: configurationPath),
  BootSetFileMember(path: "tessera.init", file: initPath),
  BootSetFileMember(path: "devicekit.manager", file: deviceKitPath),
  BootSetFileMember(path: "LibTessera", file: libTesseraPath),
  BootSetFileMember(path: "system.trfs.root", file: systemRootPath),
]
for driver in drivers {
  members.append(BootSetFileMember(path: driver.archivePath, file: driver.file))
}
for member in extraMembers {
  members.append(BootSetFileMember(path: member.archivePath, file: member.file))
}

let verification: BootSetVerification
do {
  verification = try composeBootSetArtifactFiles(
    members, architecture: architecture, driverNames: drivers.map(\.archivePath),
    requiringSignatures: !allowUnsigned, to: outputPath)
} catch let rejection {
  switch rejection {
  case .archive(let error):
    fail("boot-set archive cannot be packed: \(error)")
  case .verification(let verificationRejection):
    fail("packed boot set does not verify: \(verificationRejection)")
  case .unsignedImage(let member):
    fail("native image \(member) is unsigned; use --allow-unsigned only for bring-up")
  case .memberUnreadable(let file, let archivePath):
    fail("member \(file) for \(archivePath) is not a stable readable file")
  case .archiveUnwritable:
    fail("cannot write or install \(outputPath)")
  case .archiveDurabilityUnproven:
    fail("installed \(outputPath), but durability of the replacement is unproven")
  case .archiveUnreadable:
    fail("cannot read back the packed archive for verification")
  }
}

var lines: [String] = []
lines.append("artifact=boot-set")
lines.append("architecture=\(arguments[0])")
lines.append("composition=inventory-and-native-image-proofs-valid")
lines.append("native-image-signatures=\(allowUnsigned ? "not-required" : "required-and-verified")")
lines.append("archive-signature=detached-tsg1-external")
lines.append("archive-bytes=\(verification.archiveBytes)")
lines.append(
  "archive-blake3-256="
    + verification.archiveBLAKE3Digest.map { String(format: "%02x", $0) }.joined())
lines.append("slot=\(verification.slot)")
lines.append("security-version=\(verification.securityVersion)")
lines.append("flags=0x\(String(verification.flags, radix: 16))")
lines.append("kernel-options=0x\(String(verification.kernelOptions, radix: 16))")
lines.append("drivers=\(verification.driverCount)")
lines.append("device-tree-overlays=\(verification.deviceTreeOverlayCount)")
for (index, extent) in verification.deviceTreeOverlayExtents.enumerated() {
  lines.append(
    "device-tree-overlay.\(index)=0x\(String(extent.lowerBound, radix: 16))"
      + ":0x\(String(extent.upperBound, radix: 16))")
}
FileHandle.standardOutput.write(Data((lines.joined(separator: "\n") + "\n").utf8))
