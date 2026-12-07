import Foundation
import Tarboot
import TarwinImageLink

// tarwin-image-bootconfig <a|b|recovery> --security-version <decimal>
//   (--signer <release|user-platform|device|developer> | --unsigned) [--debug]
//   [--option <name>...] <output>
//
// Produces the canonical boot-configuration member consumed as boot.json in
// a TIRA boot set (Tarwin §6.3). The tool holds no key and does not choose
// policy: the signer class names the detached archive signature the release
// pipeline will attach, while --unsigned is the explicit zero-allowance
// bring-up case. TarwinImageLink's producer reparses the exact emitted bytes
// under tarboot's consumer rules before they are written.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-bootconfig: \(message)\n".utf8))
  exit(1)
}

func usage() -> Never {
  fail(
    "usage: tarwin-image-bootconfig <a|b|recovery> --security-version <decimal>"
      + " (--signer <release|user-platform|device|developer> | --unsigned) [--debug]"
      + " [--option <suppress-boot-splash|suppress-early-console|keep-early-console|verbose-bootstrap-log|extended-startup-checks>...]"
      + " <output>")
}

func slot(_ text: String) -> BootConfigurationSlot? {
  switch text {
  case "a": return .a
  case "b": return .b
  case "recovery": return .recovery
  default: return nil
  }
}

func signer(_ text: String) -> BootSignerClass? {
  switch text {
  case "release": return .tesseraRelease
  case "user-platform": return .userPlatform
  case "device": return .device
  case "developer": return .developer
  default: return nil
  }
}

func option(_ text: String) -> BootCommandOptionBit? {
  switch text {
  case "suppress-boot-splash": return .suppressBootSplash
  case "suppress-early-console": return .suppressEarlyConsole
  case "keep-early-console": return .keepEarlyConsole
  case "verbose-bootstrap-log": return .verboseBootstrapLog
  case "extended-startup-checks": return .extendedStartupChecks
  default: return nil
  }
}

func decimal(_ text: String) -> UInt64? {
  let bytes = Array(text.utf8)
  guard !bytes.isEmpty, bytes.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
  return UInt64(text)
}

func rejectionText(_ rejection: BootConfigurationProductionRejection) -> String {
  switch rejection {
  case .malformedFlag(let flag):
    return "flag \(flag) is outside the closed canonical spelling"
  case .duplicateFlag(let flag):
    return "flag \(flag) was requested more than once"
  case .flagBitCollision(let flag, let bit):
    return "flag \(flag) collides on policy bit \(bit)"
  case .unauthorizedFlag(let flag):
    return "the selected signer does not authorize flag \(flag)"
  case .unassignedKernelOptions(let mask):
    return "command-option bits 0x\(String(mask, radix: 16)) are not assigned by this train"
  case .kernelOptionsOutsideSignerAllowance(let requested, let allowance):
    return "command options 0x\(String(requested, radix: 16)) exceed signer allowance 0x\(String(allowance, radix: 16))"
  case .debugOptionsWithoutDebugImage:
    return "keep-early-console and verbose-bootstrap-log need --debug"
  case .securityVersionNotCanonicalJSONInteger(let version):
    return "security version \(version) is outside the canonical integer range"
  case .canonicalFormTooLarge:
    return "the canonical configuration exceeds the consumer's member bound"
  case .producedConfigurationRejected:
    return "the produced configuration did not reparse under its consumer policy"
  }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let first = arguments.first, let bootSlot = slot(first) else { usage() }

var securityVersion: UInt64?
var bootSigner: BootSignerClass?
var unsigned = false
var debug = false
var optionMask: UInt64 = 0
var outputPath: String?
var index = 1
while index < arguments.count {
  switch arguments[index] {
  case "--security-version":
    index += 1
    guard index < arguments.count, securityVersion == nil,
      let parsed = decimal(arguments[index])
    else { fail("--security-version needs one decimal version") }
    securityVersion = parsed
  case "--signer":
    index += 1
    guard index < arguments.count, bootSigner == nil, !unsigned,
      let parsed = signer(arguments[index])
    else {
      fail("--signer needs release, user-platform, device or developer and conflicts with --unsigned")
    }
    bootSigner = parsed
  case "--unsigned":
    guard !unsigned, bootSigner == nil else { fail("--unsigned conflicts with --signer") }
    unsigned = true
  case "--debug":
    guard !debug else { fail("--debug given twice") }
    debug = true
  case "--option":
    index += 1
    guard index < arguments.count, let parsed = option(arguments[index]) else {
      fail("unknown boot option \(index < arguments.count ? arguments[index] : "")")
    }
    let bit = UInt64(1) << parsed.rawValue
    guard optionMask & bit == 0 else { fail("--option \(arguments[index]) given twice") }
    optionMask |= bit
  case let argument where argument.hasPrefix("--"):
    fail("unknown argument \(argument)")
  case let output:
    guard outputPath == nil else { fail("more than one output path") }
    outputPath = output
  }
  index += 1
}

guard let securityVersion, let outputPath, unsigned || bootSigner != nil else { usage() }
var flags: [String] = []
if debug { flags.append("debug") }

let produced: ProducedBootConfiguration
do {
  produced = try produceBootConfiguration(
    slot: bootSlot, flags: flags, kernelOptions: optionMask,
    securityVersion: securityVersion, signer: bootSigner)
} catch let rejection {
  fail(rejectionText(rejection))
}

do {
  try Data(produced.bytes).write(to: URL(fileURLWithPath: outputPath), options: .atomic)
} catch {
  fail("cannot write \(outputPath)")
}
