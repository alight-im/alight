import Foundation
import TarwinImage
import TarwinImageLink
import TarwinLoader

// tarwin-image-finalize <aarch64|x64|rv64> [--role <kernel|system-executable|system-framework|driver>]
//     --evidence <tvisa-blake3-256>:<finalizer-build-blake3-256> <input-image> <output-image>
//
// Add finalization note 6 to a verified unsigned native image. The input and
// finalizer-build digests are independent release-pipeline evidence in the
// same byte spelling note 6 carries: each BLAKE3-256 chaining value as eight
// little-endian words, written hexadecimal. The output remains unsigned;
// tarwin-image-sign must run after this transformation.

func failure(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-finalize: \(message)\n".utf8))
  exit(1)
}

func digest(_ text: String) -> BlakeCv? {
  guard text.count == 64 else { return nil }
  var bytes: [UInt8] = []
  var at = text.startIndex
  while at < text.endIndex {
    let end = text.index(at, offsetBy: 2)
    guard let byte = UInt8(text[at..<end], radix: 16) else { return nil }
    bytes.append(byte)
    at = end
  }
  func word(_ index: Int) -> UInt32 {
    UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8 | UInt32(bytes[index + 2]) << 16
      | UInt32(bytes[index + 3]) << 24
  }
  return BlakeCv(
    w0: word(0), w1: word(4), w2: word(8), w3: word(12),
    w4: word(16), w5: word(20), w6: word(24), w7: word(28))
}

func evidence(_ text: String) -> LoaderFinalizationEvidence? {
  guard let colon = text.firstIndex(of: ":") else { return nil }
  guard let input = digest(String(text[..<colon])),
    let build = digest(String(text[text.index(after: colon)...]))
  else { return nil }
  return LoaderFinalizationEvidence(tvisaInput: input, libtirrtBuild: build)
}

func role(named name: String) -> ImageRole? {
  switch name {
  case "kernel": return .kernel
  case "system-executable": return .systemExecutable
  case "system-framework": return .systemFramework
  case "driver": return .driver
  default: return nil
  }
}

let arguments = Array(CommandLine.arguments.dropFirst())
var architecture: KernelImageArchitecture?
var role = ImageRole.kernel
var evidenceText: String?
var positional: [String] = []
var index = 0
while index < arguments.count {
  switch arguments[index] {
  case "aarch64": architecture = .aarch64
  case "x64": architecture = .x64
  case "rv64": architecture = .rv64
  case "--role":
    index += 1
    guard index < arguments.count, let parsed = role(named: arguments[index]) else {
      failure("--role needs kernel, system-executable, system-framework or driver")
    }
    role = parsed
  case "--evidence":
    index += 1
    guard index < arguments.count, evidenceText == nil else {
      failure("--evidence needs <tvisa-blake3-256>:<finalizer-build-blake3-256>")
    }
    evidenceText = arguments[index]
  default:
    positional.append(arguments[index])
  }
  index += 1
}
guard architecture != nil, positional.count == 2, let evidenceText,
  let finalizationEvidence = evidence(evidenceText)
else {
  failure(
    "usage: tarwin-image-finalize <aarch64|x64|rv64>"
      + " [--role <kernel|system-executable|system-framework|driver>]"
      + " --evidence <tvisa-blake3-256>:<finalizer-build-blake3-256>"
      + " <input-image> <output-image>")
}
guard let architecture else { failure("missing architecture") }
guard let input = FileManager.default.contents(atPath: positional[0]), !input.isEmpty else {
  failure("cannot read \(positional[0])")
}
do {
  let finalized = try finalizeNativeImage(
    [UInt8](input), architecture: architecture, role: role, evidence: finalizationEvidence)
  try Data(finalized).write(to: URL(fileURLWithPath: positional[1]), options: [.atomic])
} catch let rejection {
  failure("image is not finalizable as this role: \(rejection)")
}
