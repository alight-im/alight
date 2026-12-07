import Foundation
import TarwinImage
import TarwinImageLink

// tarwin-image-link <aarch64|x64|rv64> <static-pie.elf> <kernel-image>
//     --train Y.M.W [--tir Y.M.W] [--expiry Y.M.W] [--role <role>]
//     [--entitlements <file>] [--landing-pads required [--not-branched <hex>[,<hex>...]]]
//
// `--role` is one of the native-format roles: `kernel` (the default),
// `app-executable`, `app-framework`, `app-plugin`, `system-executable`,
// `system-framework`, `system-plugin` or `driver`. Boot-set members use
// their section 6.3 subset; application and plug-in images use the same
// Tessera format and validation boundary.
//
// `--entitlements` names a file holding the exact canonical entitlement
// array of note 3 (Tarwin §7.1); without it the image carries the empty
// array. The signature of note 2 covers these bytes.
//
// `--landing-pads required` refuses an image in which a relocated pointer
// into the code does not name a landing pad (Tarwin §13.14).
// `--not-branched` lists the image offsets in the code that are stored but
// never the target of an indirect branch (the vector table or trap entry the
// processor enters by exception, the code's boundary), which need none.
//
// Turns the kernel's static position-independent link into the unsigned
// Tessera-profile kernel image of Tarwin §7.5 for the architecture's
// baseline target, and prints its layout.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-link: \(message)\n".utf8))
  exit(1)
}

var positional: [String] = []
var options: [String: String] = [:]
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
  if argument.hasPrefix("--") {
    guard let value = arguments.next() else { fail("\(argument) needs a value") }
    options[String(argument.dropFirst(2))] = value
  } else {
    positional.append(argument)
  }
}
guard positional.count == 3 else {
  fail("usage: tarwin-image-link <aarch64|x64|rv64> <input.elf> <output> --train Y.M.W [--tir Y.M.W] [--expiry Y.M.W] [--role <role>] [--entitlements <file>] [--landing-pads required [--not-branched <hex>[,<hex>...]]]")
}
let architecture: KernelImageArchitecture
switch positional[0] {
case "aarch64": architecture = .aarch64
case "x64": architecture = .x64
case "rv64": architecture = .rv64
default: fail("unknown architecture \(positional[0])")
}
for key in options.keys where !["train", "tir", "expiry", "role", "entitlements", "landing-pads", "not-branched"].contains(key) {
  fail("unknown option --\(key)")
}
guard let trainText = options["train"], let train = KernelImageVersion(trainText) else {
  fail("--train Y.M.W is required")
}
guard let tir = KernelImageVersion(options["tir"] ?? trainText),
  let expiry = KernelImageVersion(options["expiry"] ?? trainText)
else { fail("--tir and --expiry take Y.M.W") }
guard let role = ImageRole(options["role"] ?? "kernel") else {
  fail("--role takes \(ImageRole.commandNames.joined(separator: ", "))")
}
guard
  var metadata = KernelImageMetadata.baseline(
    architecture, buildTrain: train, tirVersion: tir, expiryTrain: expiry)
else { fail("no baseline target for \(positional[0])") }
metadata.role = role
if let entitlementsPath = options["entitlements"] {
  guard let entitlements = FileManager.default.contents(atPath: entitlementsPath) else {
    fail("cannot read \(entitlementsPath)")
  }
  metadata.entitlements = Array(entitlements)
}
let requireLandingPads: Bool
switch options["landing-pads"] {
case nil: requireLandingPads = false
case "required": requireLandingPads = true
default: fail("--landing-pads takes required")
}
var nonBranchTargets: [UInt64] = []
if let text = options["not-branched"] {
  for part in text.split(separator: ",") {
    guard requireLandingPads, let offset = UInt64(part, radix: 16) else {
      fail("--not-branched takes hexadecimal image offsets and goes with --landing-pads required")
    }
    nonBranchTargets.append(offset)
  }
}
guard let input = FileManager.default.contents(atPath: positional[1]) else {
  fail("cannot read \(positional[1])")
}
do {
  let image = try linkKernelImage(Array(input), architecture: architecture, metadata: metadata,
    requireLandingPads: requireLandingPads, nonBranchTargets: nonBranchTargets)
  guard FileManager.default.createFile(atPath: positional[2], contents: Data(image.bytes)) else {
    fail("cannot write \(positional[2])")
  }
  let extents = image.layout.extents
  let id = image.buildID.map { String(format: "%02x", $0) }.joined()
  print("kernel image \(positional[0]): \(image.bytes.count) file bytes, \(extents.imageEnd) image bytes")
  print("  entry \(String(image.layout.entry, radix: 16)) code \(String(extents.codeStart, radix: 16))..<\(String(extents.codeEnd, radix: 16))")
  print("  relative relocations \(image.layout.relativeRelocationCount)")
  print("  build id \(id)")
} catch {
  fail("\(error)")
}
