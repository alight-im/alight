import Foundation
import TarwinImage
import TarwinImageLink

// tarwin-image-link <aarch64|x64|rv64> <static-pie.elf> <kernel-image>
//     --train Y.M.W [--tir Y.M.W] [--expiry Y.M.W] [--role <role>]
//
// `--role` is `kernel` (the default), `system-executable`, `system-framework`
// or `driver`: the self-contained early images of a boot set are linked the
// same way.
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
  fail("usage: tarwin-image-link <aarch64|x64|rv64> <input.elf> <output> --train Y.M.W [--tir Y.M.W] [--expiry Y.M.W] [--role <role>]")
}
let architecture: KernelImageArchitecture
switch positional[0] {
case "aarch64": architecture = .aarch64
case "x64": architecture = .x64
case "rv64": architecture = .rv64
default: fail("unknown architecture \(positional[0])")
}
for key in options.keys where !["train", "tir", "expiry", "role"].contains(key) {
  fail("unknown option --\(key)")
}
guard let trainText = options["train"], let train = KernelImageVersion(trainText) else {
  fail("--train Y.M.W is required")
}
guard let tir = KernelImageVersion(options["tir"] ?? trainText),
  let expiry = KernelImageVersion(options["expiry"] ?? trainText)
else { fail("--tir and --expiry take Y.M.W") }
guard let role = ImageRole(options["role"] ?? "kernel") else {
  fail("--role takes kernel, system-executable, system-framework or driver")
}
guard
  var metadata = KernelImageMetadata.baseline(
    architecture, buildTrain: train, tirVersion: tir, expiryTrain: expiry)
else { fail("no baseline target for \(positional[0])") }
metadata.role = role
guard let input = FileManager.default.contents(atPath: positional[1]) else {
  fail("cannot read \(positional[1])")
}
do {
  let image = try linkKernelImage(Array(input), architecture: architecture, metadata: metadata)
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
