import Foundation
import Tarboot
import TarwinPackaging
import TarwinUpdate
import TarwinUpdateAuthority

func stop(_ status: Int32, _ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-package-check: \(message)\n".utf8))
  exit(status)
}

let usageText = """
  usage: tarwin-package-check --publication <directory>
         (--release-root <der> | --platform-root <der>)...
         --boot-driver <member>...
         [--trust certified|standard] [--revocations <file>]
         [--now <seconds>] [--security-floor <version>] [--evidence <tvv>]
  """

func usage() -> Never {
  stop(2, usageText)
}

func bytes(_ path: String) -> [UInt8] {
  guard let data = FileManager.default.contents(atPath: path) else {
    stop(1, "cannot read \(path)")
  }
  return [UInt8](data)
}

func integer(_ name: String, _ value: String) -> Int64 {
  guard let number = Int64(value) else { stop(2, "\(name) is not an integer") }
  return number
}

var publication: String?
var drivers: [String] = []
var roots: [TrustedSigningRoot] = []
var revocations: [UInt8]?
var evidencePath: String?
var trustText = "certified"
var now = Int64(Date().timeIntervalSince1970)
var securityFloor: UInt64 = 0
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
  let name = arguments.removeFirst()
  if name == "--help" {
    print(usageText)
    exit(0)
  }
  guard !arguments.isEmpty else { stop(2, "\(name) needs a value") }
  let value = arguments.removeFirst()
  switch name {
  case "--publication":
    guard publication == nil else { stop(2, "repeated --publication") }
    publication = value
  case "--boot-driver": drivers.append(value)
  case "--release-root": roots.append(TrustedSigningRoot(der: bytes(value), signerClass: .tesseraRelease))
  case "--platform-root": roots.append(TrustedSigningRoot(der: bytes(value), signerClass: .userPlatform))
  case "--revocations": revocations = bytes(value)
  case "--evidence": evidencePath = value
  case "--trust": trustText = value
  case "--now": now = integer(name, value)
  case "--security-floor":
    let number = integer(name, value)
    guard number >= 0 else { stop(2, "--security-floor is negative") }
    securityFloor = UInt64(number)
  default: stop(2, "unknown option \(name)")
  }
}
guard let publication else { usage() }
guard !roots.isEmpty else { stop(2, "at least one --release-root or --platform-root is required") }
guard !drivers.isEmpty else { stop(2, "at least one --boot-driver is required") }
let trust: InstallationTrust
switch trustText {
case "certified": trust = .certified
case "standard": trust = .standard
default: stop(2, "--trust is certified or standard")
}

func hex(_ digest: Digest256) -> String {
  var text = ""
  for index in 0..<32 {
    let byte = digest.byte(index)
    for nibble in [byte >> 4, byte & 15] {
      text.unicodeScalars.append(Unicode.Scalar(nibble < 10 ? 0x30 + nibble : 0x57 + nibble))
    }
  }
  return text
}

do {
  let options = TrainPublicationValidationOptions(
    trustedRoots: roots, trust: trust, bootDrivers: drivers, revocations: revocations,
    now: now, securityFloor: securityFloor)
  let report = try validateTrainPublication(directory: publication, options: options)
  print("train \(report.train.year).\(report.train.month).\(report.train.week)")
  print("system root \(hex(report.systemRoot))")
  print("security version \(report.securityVersion)")
  print("kernel or system-call table changed: \(report.kernelChanged ? "yes" : "no")")
  print("firmware changed: \(report.firmwareChanged ? "yes" : "no")")
  print("tarboot changed: \(report.tarbootChanged ? "yes" : "no")")
  print("signed train window \(report.trainWindow.count)")
  for index in 0..<report.trainWindow.count {
    let windowTrain = report.trainWindow[index]
    print("window train \(windowTrain.year).\(windowTrain.month).\(windowTrain.week)")
  }
  print("whole image \(report.wholeImageBytes) bytes")
  print("delta editions \(report.deltaBases.count)")
  if let evidencePath {
    let evidence = try makeTrainPublicationValidationEvidence(report: report, options: options)
    try emitTrainValidationEvidence(evidence, output: evidencePath)
    print("validation evidence train-publication")
  }
} catch let error as TrainPublicationValidationError {
  stop(1, error.description)
} catch {
  stop(1, "\(error)")
}
