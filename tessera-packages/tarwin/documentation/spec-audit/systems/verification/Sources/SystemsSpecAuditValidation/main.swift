import Foundation
import SystemsSpecAuditVerificationCore

func printUsage() {
  print("usage: validate-systems-spec-audit [--repo <repository-root>] [--scratch <scratch-directory>] [--benchmark]")
  print("Runs the systems specification-audit conversion, fidelity, parse, typecheck, strict extraction and compact-wire gates.")
}

var repositoryOverride: String?
var scratchOverride: String?
var benchmark = false
var index = 1
let arguments = CommandLine.arguments
while index < arguments.count {
  let argument = arguments[index]
  switch argument {
  case "--help", "-h":
    printUsage()
    exit(0)
  case "--repo":
    guard index + 1 < arguments.count else {
      FileHandle.standardError.write(Data("error: --repo requires a path\n".utf8))
      printUsage()
      exit(2)
    }
    repositoryOverride = arguments[index + 1]
    index += 2
  case "--scratch":
    guard index + 1 < arguments.count else {
      FileHandle.standardError.write(Data("error: --scratch requires a path\n".utf8))
      printUsage()
      exit(2)
    }
    scratchOverride = arguments[index + 1]
    index += 2
  case "--benchmark":
    benchmark = true
    index += 1
  default:
    if argument.hasPrefix("--repo=") {
      repositoryOverride = String(argument.dropFirst("--repo=".count))
      index += 1
    } else if argument.hasPrefix("--scratch=") {
      scratchOverride = String(argument.dropFirst("--scratch=".count))
      index += 1
    } else {
      FileHandle.standardError.write(Data("error: unknown argument \(argument)\n".utf8))
      printUsage()
      exit(2)
    }
  }
}

let driver = SystemsSpecAuditValidationDriver()
let report = driver.validate(
  repositoryOverride: repositoryOverride,
  scratchOverride: scratchOverride,
  benchmark: benchmark
)

for failure in report.failures {
  print("FAIL [\(failure.step)] \(failure.message)")
  if !failure.processOutput.isEmpty {
    print(failure.processOutput)
  }
}

if let measurement = report.measurement {
  print(
    "validation-benchmark elapsed-ms=\(measurement.elapsedMilliseconds) "
      + "pages=\(measurement.pageCount) markdown-bytes=\(measurement.markdownByteCount)"
  )
}

if report.succeeded {
  print("systems audit validation passes: \(report.attemptedSteps.count) steps")
  exit(0)
} else {
  print("\n\(report.failures.count) validation failure(s)")
  exit(1)
}
