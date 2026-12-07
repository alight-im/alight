import Foundation
import SystemsSpecAuditVerificationCore

func printUsage() {
  print("usage: convert-systems-spec-audit [--repo <repository-root>] [--check|--write]")
  print("Checks or regenerates the §19–§35 systems specification-audit DocKit pages and shard index.")
  print("The default mode is --check.")
}

var repositoryOverride: String?
var checkMode = false
var writeMode = false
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
  case "--check":
    checkMode = true
    index += 1
  case "--write":
    writeMode = true
    index += 1
  default:
    if argument.hasPrefix("--repo=") {
      repositoryOverride = String(argument.dropFirst("--repo=".count))
      index += 1
    } else {
      FileHandle.standardError.write(Data("error: unknown argument \(argument)\n".utf8))
      printUsage()
      exit(2)
    }
  }
}

if checkMode && writeMode {
  FileHandle.standardError.write(Data("error: --check and --write are mutually exclusive\n".utf8))
  printUsage()
  exit(2)
}

let converter = SystemsSpecAuditConverter()
do {
  let repository = try converter.repositoryRoot(override: repositoryOverride)
  let converted = try converter.convert(repositoryOverride: repository)
  let shardDirectory = (repository as NSString).appendingPathComponent(
    "tessera-packages/tarwin/documentation/spec-audit/systems"
  )

  if writeMode {
    let result = try converter.writeConvertedPages(converted, shardDirectory: shardDirectory)
    print("regenerated systems audit pages: \(result.updated) updated, \(result.unchanged) unchanged")
  } else {
    let differences = converter.conversionDifferences(converted, shardDirectory: shardDirectory)
    if !differences.isEmpty {
      for difference in differences {
        print("FAIL [conversion] \(difference)")
      }
      print("\n\(differences.count) conversion difference(s)")
      exit(1)
    }
    print("all converted pages match canonical generated output: \(converted.count) files")
  }
} catch {
  let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
  FileHandle.standardError.write(Data("error: \(message)\n".utf8))
  exit(1)
}
