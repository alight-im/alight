import Foundation
import TarwinPackaging
import TarwinUpdate

func stop(_ status: Int32, _ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-package-pack: \(message)\n".utf8))
  exit(status)
}

let usageText = """
  usage: tarwin-package-pack pack --publication <directory> --output <archive>
         tarwin-package-pack verify --package <archive>
         tarwin-package-pack contents --package <archive>
         tarwin-package-pack extract --package <archive> --directory <directory>
         tarwin-package-pack metadata --package <archive> --output <metadata>
         tarwin-package-pack metacheck --package <archive> --metadata <metadata>
  """

func usage() -> Never {
  stop(2, usageText)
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

func printContents(_ contents: TrainPackageContents) {
  print("train \(contents.train.year).\(contents.train.month).\(contents.train.week)")
  print("system root \(hex(contents.systemRoot))")
  print("security version \(contents.securityVersion)")
  print("package digest \(hex(contents.packageDigest))")
  print("package bytes \(contents.packageBytes)")
  print("objects \(contents.entries.count)")
}

func printMetadata(_ metadata: TrainReleaseMetadata) {
  print("train \(metadata.train.year).\(metadata.train.month).\(metadata.train.week)")
  print("system root \(hex(metadata.systemRoot))")
  print("security version \(metadata.securityVersion)")
  print("kernel digest \(hex(metadata.kernelDigest))")
  print("system call table \(hex(metadata.systemCallTable))")
  print("package digest \(hex(metadata.packageDigest))")
  print("package bytes \(metadata.packageBytes)")
  print("editions \(metadata.editions.count)")
  for edition in metadata.editions {
    print("\(hex(edition.baseRoot))\t\(edition.imageSize)\t\(hex(edition.imageDigest))")
  }
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let mode = arguments.first,
  ["pack", "verify", "contents", "extract", "metadata", "metacheck"].contains(mode)
else { usage() }
arguments.removeFirst()

var publication: String?
var output: String?
var package: String?
var directory: String?
var metadataPath: String?
while !arguments.isEmpty {
  let name = arguments.removeFirst()
  guard !arguments.isEmpty else { stop(2, "\(name) needs a value") }
  let value = arguments.removeFirst()
  switch name {
  case "--publication": publication = value
  case "--output": output = value
  case "--package": package = value
  case "--directory": directory = value
  case "--metadata": metadataPath = value
  default: stop(2, "unknown option \(name)")
  }
}

do {
  switch mode {
  case "pack":
    guard let publication, let output else { usage() }
    printContents(try packTrainPublication(directory: publication, output: output))
  case "verify":
    guard let package else { usage() }
    printContents(try verifyTrainPackage(path: package))
  case "contents":
    guard let package else { usage() }
    let contents = try verifyTrainPackage(path: package)
    printContents(contents)
    for entry in contents.entries {
      print("\(entry.size)\t\(hex(entry.digest))\t\(entry.path)")
    }
  case "extract":
    guard let package, let directory else { usage() }
    printContents(try extractTrainPackage(path: package, directory: directory))
  case "metadata":
    guard let package, let output else { usage() }
    printMetadata(try emitTrainReleaseMetadata(package: package, output: output))
  case "metacheck":
    guard let package, let metadataPath else { usage() }
    printMetadata(try checkTrainReleaseMetadata(metadata: metadataPath, package: package))
  default: usage()
  }
} catch let error as TrainPackageArchiveError {
  stop(1, error.description)
} catch let error as TrainReleaseMetadataError {
  stop(1, error.description)
} catch {
  stop(1, "\(error)")
}
