import Foundation
import Tarboot
import TarwinImage
import TarwinPackaging
import TarwinUpdate
import TarwinUpdateAuthority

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
         tarwin-package-pack catalog --output <catalog>
           --release-prefix <path> --metadata <trm>
           [--release-prefix <path> --metadata <trm>]...
         tarwin-package-pack catalogcheck --catalog <catalog>
           --release-prefix <path> --metadata <trm>
           [--release-prefix <path> --metadata <trm>]...
         tarwin-package-pack validate --package <archive> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack media --package <archive> --output <media-root>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mediacheck --package <archive> --media <media-root> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack bootmedia --package <archive> --output <media-root>
           --recovery-boot-set <archive> --recovery-signature <signature>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack bootmediacheck --package <archive> --media <media-root> [--evidence <tvv>]
           --recovery-boot-set <archive> --recovery-signature <signature>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack bootimage --package <archive> --output <volume-image>
           --recovery-boot-set <archive> --recovery-signature <signature>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack bootimagecheck --package <archive> --image <volume-image> [--evidence <tvv>]
           --recovery-boot-set <archive> --recovery-signature <signature>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack bootdisk --package <archive> --output <disk-image>
           --recovery-boot-set <archive> --recovery-signature <signature>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack bootdiskcheck --package <archive> --image <disk-image> [--evidence <tvv>]
           --recovery-boot-set <archive> --recovery-signature <signature>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack release --package <archive> --output <release-directory>
           --recovery-boot-set <archive> --recovery-signature <signature>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack releasecheck --release <release-directory> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack macosarchive --release <release-directory> --output <zip>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack macosarchivecheck --release-archive <zip> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack macosarchivematerialize --release-archive <zip> --output <release-directory>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack macosimage --release <release-directory> --output <release.dmg>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack macosimagecheck --release-disk-image <release.dmg> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack macosimagematerialize --release-disk-image <release.dmg> --output <release-directory>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack releasebundle --package <archive> --output <bundle>
           --recovery-boot-set <archive> --recovery-signature <signature>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack releasebundlecheck --release-bundle <bundle> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack evidencecheck --evidence <tvv>
           (--publication <publication-directory> | --package <archive> | --release <release-directory> |
            --release-archive <zip> | --release-disk-image <release.dmg> |
            --release-bundle <bundle> |
            --image <recovery-image> --package <archive>
            --recovery-boot-set <archive> --recovery-signature <signature> |
            --package <archive> --mirror <mirror-root> |
            --mirror <mirror-root> --release-prefix <path> --package <archive>
            [--release-prefix <path> --package <archive>]... |
            --package <archive> --media <media-root> |
            --package <archive> --media <media-root>
            --recovery-boot-set <archive> --recovery-signature <signature> |
            --package <archive> --host <host> [--port <port>] --prefix <path> |
            --package <archive> --host <host> [--port <port>] [--root <path>]
            --discovery-prefix <path> |
            --package <archive> --host <host> [--port <port>] [--root <path>] |
            --host <host> [--port <port>] [--root <path>]
            --release-prefix <path> --package <archive>
            [--release-prefix <path> --package <archive>]...)
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack evidenceset --output <evidence.tve>
           --evidence-input <tvv> [--evidence-input <tvv>]...
         tarwin-package-pack evidencesetverify --evidence-set <evidence.tve>
         tarwin-package-pack evidencesetcheck --evidence-set <evidence.tve>
           --evidence-input <tvv> [--evidence-input <tvv>]...
         tarwin-package-pack evidencesetgate --evidence-set <evidence.tve>
           --require <operation> [--require <operation>]...
         tarwin-package-pack evidencesetmirrorgate --evidence-set <evidence.tve>
         tarwin-package-pack mirrorstage --package <archive> --output <mirror-root>
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mirrorlayoutcheck --package <archive> --mirror <mirror-root> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mirrorrelease --output <mirror-root>
           --release-prefix <path> --package <archive>
           [--release-prefix <path> --package <archive>]...
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mirrorreleasecheck --mirror <mirror-root> [--evidence <tvv>]
           --release-prefix <path> --package <archive>
           [--release-prefix <path> --package <archive>]...
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mirrorcheck --package <archive>
           --host <host> [--port <port>] --prefix <path> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mirrorfetch
           --host <host> [--port <port>] [--root <path>] --release-prefix <path> --output <archive> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mirrorfetchcheck --package <archive>
           --host <host> [--port <port>] [--root <path>] --release-prefix <path> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mirrorselect
           --host <host> [--port <port>] [--root <path>] --architecture <aarch64|x64|rv64>
           [--security-floor <version>]
         tarwin-package-pack mirrorfetchselected
           --host <host> [--port <port>] [--root <path>] --architecture <aarch64|x64|rv64> --output <archive> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mirrorfetchselectedcheck --package <archive>
           --host <host> [--port <port>] [--root <path>] --architecture <aarch64|x64|rv64> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mirrordiscoverycheck --package <archive>
           --host <host> [--port <port>] [--root <path>] --release-prefix <path> [--evidence <tvv>]
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]
         tarwin-package-pack mirrorsitecheck
           --host <host> [--port <port>] [--root <path>] [--evidence <tvv>]
           --release-prefix <path> --package <archive>
           [--release-prefix <path> --package <archive>]...
           (--release-root <der> | --platform-root <der>)...
           --boot-driver <member>...
           [--trust certified|standard] [--revocations <file>]
           [--now <seconds>] [--security-floor <version>]

  In mirrorrelease, mirrorreleasecheck, mirrorsitecheck and evidencecheck,
  --package-revocations <file> immediately follows a source's --package and
  overrides the shared --revocations member for that train alone. Every TRV1
  member must name the train being validated.

  evidencesetgate operation spellings are train-publication, train-package,
  release-layout, macos-archive, macos-disk-image, release-bundle, recovery-volume-image,
  recovery-disk-image, mirror-layout, carried-recovery-media,
  bootable-recovery-media, mirror-release, served-mirror-payload,
  served-mirror-discovery, served-mirror-site, served-mirror-fetch and
  served-mirror-selected-fetch.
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

func architectureName(_ architecture: KernelImageArchitecture) -> String {
  switch architecture {
  case .aarch64: return "aarch64"
  case .x64: return "x64"
  case .rv64: return "rv64"
  }
}

func printMetadata(_ metadata: TrainReleaseMetadata) {
  let architecture = architectureName(metadata.kernelArchitecture)
  print("train \(metadata.train.year).\(metadata.train.month).\(metadata.train.week)")
  print("system root \(hex(metadata.systemRoot))")
  print("security version \(metadata.securityVersion)")
  print("kernel architecture \(architecture)")
  print("kernel digest \(hex(metadata.kernelDigest))")
  print("system call table \(hex(metadata.systemCallTable))")
  print("package digest \(hex(metadata.packageDigest))")
  print("package bytes \(metadata.packageBytes)")
  print("kernel or system-call table changed: \(metadata.kernelChanged ? "yes" : "no")")
  print("firmware changed: \(metadata.firmwareChanged ? "yes" : "no")")
  print("tarboot changed: \(metadata.tarbootChanged ? "yes" : "no")")
  print("signed train window \(metadata.trainWindow.count)")
  for index in 0..<metadata.trainWindow.count {
    let windowTrain = metadata.trainWindow[index]
    print("window train \(windowTrain.year).\(windowTrain.month).\(windowTrain.week)")
  }
  print("editions \(metadata.editions.count)")
  for edition in metadata.editions {
    print("\(hex(edition.baseRoot))\t\(edition.imageSize)\t\(hex(edition.imageDigest))")
  }
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let mode = arguments.first,
  [
    "pack", "verify", "contents", "extract", "metadata", "metacheck", "validate", "media",
    "mediacheck", "bootmedia", "bootmediacheck", "bootimage", "bootimagecheck",
    "bootdisk", "bootdiskcheck", "release", "releasecheck", "macosarchive",
    "macosarchivecheck", "macosarchivematerialize", "macosimage", "macosimagecheck",
    "macosimagematerialize", "releasebundle",
    "releasebundlecheck", "mirrorstage",
    "mirrorlayoutcheck", "mirrorrelease",
    "mirrorreleasecheck", "mirrorcheck", "mirrordiscoverycheck", "mirrorsitecheck",
    "mirrorfetch", "mirrorfetchcheck", "mirrorselect", "mirrorfetchselected", "mirrorfetchselectedcheck",
    "catalog", "catalogcheck", "evidencecheck",
    "evidenceset", "evidencesetverify", "evidencesetcheck", "evidencesetgate",
    "evidencesetmirrorgate",
  ].contains(mode)
else { usage() }
arguments.removeFirst()

var publication: String?
var output: String?
var package: String?
var directory: String?
var metadataPath: String?
var catalogPath: String?
var catalogSourcesInput: [(prefix: String, metadataPath: String)] = []
var pendingCatalogPrefix: String?
var mirrorReleaseSourcesInput: [(prefix: String, packagePath: String, revocations: [UInt8]?)] = []
var pendingMirrorReleasePrefix: String?
var mediaPath: String?
var imagePath: String?
var releasePath: String?
var releaseArchivePath: String?
var releaseDiskImagePath: String?
var releaseBundlePath: String?
var evidencePath: String?
var evidenceSetPath: String?
var evidenceInputs: [String] = []
var requiredOperations: [TrainValidationEvidenceOperation] = []
var mirrorLayoutPath: String?
var mirrorHost: String?
var mirrorPort: UInt16 = 80
var mirrorPrefix: String?
var mirrorRoot = "/"
var discoveryPrefix: String?
var mirrorArchitecture: KernelImageArchitecture?
var recoveryBootSetPath: String?
var recoverySignaturePath: String?
var drivers: [String] = []
var roots: [TrustedSigningRoot] = []
var revocations: [UInt8]?
var trustText = "certified"
var now = Int64(Date().timeIntervalSince1970)
var nowSupplied = false
var securityFloor: UInt64 = 0
var securityFloorSupplied = false
// Source-specific revocations bind only to the source package argument they
// textually follow. The window is therefore one argument wide: beginning
// another option, source prefix or unrelated assignment closes it before the
// switch below can accidentally reattach the member to an earlier train.
var packageRevocationsAttachmentOpen = false
while !arguments.isEmpty {
  let packageRevocationsAttachmentWasOpen = packageRevocationsAttachmentOpen
  packageRevocationsAttachmentOpen = false
  let name = arguments.removeFirst()
  guard !arguments.isEmpty else { stop(2, "\(name) needs a value") }
  let value = arguments.removeFirst()
  switch name {
  case "--publication": publication = value
  case "--output": output = value
  case "--package":
    if mode == "mirrorrelease" || mode == "mirrorreleasecheck" || mode == "mirrorsitecheck"
      || (mode == "evidencecheck" && pendingMirrorReleasePrefix != nil)
    {
      guard let prefix = pendingMirrorReleasePrefix else {
        stop(2, "--package needs a preceding --release-prefix")
      }
      mirrorReleaseSourcesInput.append((prefix: prefix, packagePath: value, revocations: nil))
      pendingMirrorReleasePrefix = nil
      packageRevocationsAttachmentOpen = true
    } else {
      package = value
    }
  case "--directory": directory = value
  case "--metadata":
    if mode == "catalog" || mode == "catalogcheck" {
      guard let prefix = pendingCatalogPrefix else {
        stop(2, "--metadata needs a preceding --release-prefix")
      }
      catalogSourcesInput.append((prefix: prefix, metadataPath: value))
      pendingCatalogPrefix = nil
    } else {
      metadataPath = value
    }
  case "--catalog": catalogPath = value
  case "--release-prefix":
    guard mode == "catalog" || mode == "catalogcheck" || mode == "mirrorrelease"
      || mode == "mirrorreleasecheck" || mode == "mirrordiscoverycheck"
      || mode == "mirrorsitecheck" || mode == "mirrorfetch" || mode == "mirrorfetchcheck"
      || mode == "evidencecheck"
    else { stop(2, "unknown option \(name)") }
    if mode == "mirrordiscoverycheck" || mode == "mirrorfetch" || mode == "mirrorfetchcheck" {
      guard discoveryPrefix == nil else { stop(2, "one --release-prefix only") }
      discoveryPrefix = value
      continue
    }
    if mode == "catalog" || mode == "catalogcheck" {
      guard pendingCatalogPrefix == nil else {
        stop(2, "--release-prefix needs its --metadata before another prefix")
      }
      pendingCatalogPrefix = value
    } else {
      guard pendingMirrorReleasePrefix == nil else {
        stop(2, "--release-prefix needs its --package before another prefix")
      }
      pendingMirrorReleasePrefix = value
    }
  case "--media": mediaPath = value
  case "--image": imagePath = value
  case "--release": releasePath = value
  case "--release-archive": releaseArchivePath = value
  case "--release-disk-image": releaseDiskImagePath = value
  case "--release-bundle": releaseBundlePath = value
  case "--evidence": evidencePath = value
  case "--evidence-set":
    guard mode == "evidencesetverify" || mode == "evidencesetcheck" || mode == "evidencesetgate"
      || mode == "evidencesetmirrorgate"
    else {
      stop(2, "unknown option \(name)")
    }
    evidenceSetPath = value
  case "--evidence-input":
    guard mode == "evidenceset" || mode == "evidencesetcheck" else {
      stop(2, "unknown option \(name)")
    }
    evidenceInputs.append(value)
  case "--require":
    guard mode == "evidencesetgate" else { stop(2, "unknown option \(name)") }
    guard let operation = parseTrainValidationEvidenceOperation(token: value)
    else { stop(2, "--require needs a validation operation spelling") }
    requiredOperations.append(operation)
  case "--mirror": mirrorLayoutPath = value
  case "--host": mirrorHost = value
  case "--prefix": mirrorPrefix = value
  case "--root": mirrorRoot = value
  case "--discovery-prefix":
    guard mode == "evidencecheck" else { stop(2, "unknown option \(name)") }
    guard discoveryPrefix == nil else { stop(2, "one --discovery-prefix only") }
    discoveryPrefix = value
  case "--architecture":
    switch value {
    case "aarch64": mirrorArchitecture = .aarch64
    case "x64": mirrorArchitecture = .x64
    case "rv64": mirrorArchitecture = .rv64
    default: stop(2, "--architecture is aarch64, x64 or rv64")
    }
  case "--port":
    guard let port = UInt16(value) else { stop(2, "--port is not a port number") }
    mirrorPort = port
  case "--recovery-boot-set": recoveryBootSetPath = value
  case "--recovery-signature": recoverySignaturePath = value
  case "--boot-driver": drivers.append(value)
  case "--release-root":
    roots.append(TrustedSigningRoot(der: objectBytes(value), signerClass: .tesseraRelease))
  case "--platform-root":
    roots.append(TrustedSigningRoot(der: objectBytes(value), signerClass: .userPlatform))
  case "--package-revocations":
    guard mode == "mirrorrelease" || mode == "mirrorreleasecheck" || mode == "mirrorsitecheck"
      || mode == "evidencecheck"
    else { stop(2, "unknown option \(name)") }
    guard packageRevocationsAttachmentWasOpen,
      let last = mirrorReleaseSourcesInput.indices.last,
      mirrorReleaseSourcesInput[last].revocations == nil
    else { stop(2, "--package-revocations immediately follows its source's --package once") }
    mirrorReleaseSourcesInput[last].revocations = objectBytes(value)
  case "--revocations": revocations = objectBytes(value)
  case "--trust": trustText = value
  case "--now":
    guard let instant = Int64(value) else { stop(2, "--now is not an integer") }
    now = instant
    nowSupplied = true
  case "--security-floor":
    guard let floor = Int64(value), floor >= 0 else { stop(2, "--security-floor is not a version") }
    securityFloor = UInt64(floor)
    securityFloorSupplied = true
  default: stop(2, "unknown option \(name)")
  }
}
if pendingCatalogPrefix != nil {
  stop(2, "--release-prefix needs its --metadata")
}
if pendingMirrorReleasePrefix != nil {
  stop(2, "--release-prefix needs its --package")
}
if evidencePath != nil,
  ![
    "validate", "releasecheck", "macosarchivecheck", "macosimagecheck",
    "releasebundlecheck", "bootimagecheck", "bootdiskcheck", "mirrorlayoutcheck",
    "mirrorreleasecheck", "mediacheck", "bootmediacheck", "mirrorcheck",
    "mirrordiscoverycheck", "mirrorsitecheck", "mirrorfetch", "mirrorfetchcheck", "mirrorfetchselected",
    "mirrorfetchselectedcheck", "evidencecheck",
  ].contains(mode)
{
  stop(2, "--evidence is valid only for validation and evidence reproduction commands")
}
if mode == "evidencecheck" {
  let packageSubject = package != nil || !mirrorReleaseSourcesInput.isEmpty
  let subjects = imagePath == nil
    ? [
      publication != nil, packageSubject, releasePath != nil, releaseArchivePath != nil,
      releaseDiskImagePath != nil, releaseBundlePath != nil,
    ]
    : [
      releasePath != nil, releaseArchivePath != nil,
      releaseDiskImagePath != nil, releaseBundlePath != nil,
    ]
  guard subjects.filter({ $0 }).count == (imagePath == nil ? 1 : 0) else {
    stop(2, "evidencecheck needs exactly one validation subject")
  }
  if imagePath != nil,
    package == nil || recoveryBootSetPath == nil || recoverySignaturePath == nil
  {
    stop(2, "recovery image evidencecheck needs its package and recovery boot-set inputs")
  }
}

func catalogSourceArguments(
  _ input: [(prefix: String, metadataPath: String)]
) -> [TrainReleaseCatalogSource] {
  guard !input.isEmpty else {
    stop(2, "at least one --release-prefix/--metadata pair is required")
  }
  return input.map {
    TrainReleaseCatalogSource(releasePrefix: $0.prefix, metadataPath: $0.metadataPath)
  }
}

func mirrorReleaseSourceArguments(
  _ input: [(prefix: String, packagePath: String, revocations: [UInt8]?)]
) -> [TrainMirrorReleaseSource] {
  guard !input.isEmpty else {
    stop(2, "at least one --release-prefix/--package pair is required")
  }
  return input.map {
    TrainMirrorReleaseSource(
      releasePrefix: $0.prefix, packagePath: $0.packagePath, revocations: $0.revocations)
  }
}

func mirrorReleaseSourceRevocations(
  _ input: [(prefix: String, packagePath: String, revocations: [UInt8]?)]
) -> [String: [UInt8]] {
  var result: [String: [UInt8]] = [:]
  for source in input {
    if let revocations = source.revocations { result[source.prefix] = revocations }
  }
  return result
}

func evidenceInputArguments() throws -> [TrainValidationEvidence] {
  guard !evidenceInputs.isEmpty else {
    stop(2, "at least one --evidence-input is required")
  }
  return try evidenceInputs.map { try verifyTrainValidationEvidence(path: $0) }
}

func objectBytes(_ path: String) -> [UInt8] {
  guard let data = FileManager.default.contents(atPath: path) else {
    stop(1, "cannot read \(path)")
  }
  return [UInt8](data)
}

@MainActor func validationOptions() -> TrainPublicationValidationOptions {
  guard !roots.isEmpty else { stop(2, "at least one --release-root or --platform-root is required") }
  guard !drivers.isEmpty else { stop(2, "at least one --boot-driver is required") }
  let trust: InstallationTrust
  switch trustText {
  case "certified": trust = .certified
  case "standard": trust = .standard
  default: stop(2, "--trust is certified or standard")
  }
  return TrainPublicationValidationOptions(
    trustedRoots: roots, trust: trust, bootDrivers: drivers, revocations: revocations,
    now: now, securityFloor: securityFloor)
}

func operationName(_ operation: TrainValidationEvidenceOperation) -> String {
  switch operation {
  case .trainPublication: return "train publication"
  case .trainPackage: return "train package"
  case .releaseLayout: return "release layout"
  case .macOSArchive: return "macOS ZIP64 transport"
  case .macOSDiskImage: return "macOS UDIF transport"
  case .releaseBundle: return "release bundle"
  case .recoveryVolumeImage: return "recovery volume image"
  case .recoveryDiskImage: return "recovery disk image"
  case .mirrorLayout: return "mirror layout"
  case .mirrorRelease: return "mirror release"
  case .servedMirrorPayload: return "served mirror payload"
  case .servedMirrorDiscovery: return "served mirror discovery"
  case .servedMirrorSite: return "served mirror site"
  case .servedMirrorFetch: return "served mirror fetch"
  case .servedMirrorSelectedFetch: return "catalog-selected served mirror fetch"
  case .carriedRecoveryMedia: return "carried recovery media"
  case .bootableRecoveryMedia: return "bootable recovery media"
  }
}

func printValidationEvidenceSet(_ set: TrainValidationEvidenceSet) {
  print("validation evidence records \(set.evidence.count)")
  for evidence in set.evidence {
    print(
      "\(operationName(evidence.operation))\t\(evidence.train.year).\(evidence.train.month).\(evidence.train.week)\t"
        + "\(architectureName(evidence.kernelArchitecture))\tsubject \(hex(evidence.subject.digest))")
  }
}

func printValidationEvidenceGateReport(_ report: TrainValidationEvidenceGateReport) {
  print("validation evidence gate operations \(report.operations.count)")
  for operation in report.operations {
    print("operation \(trainValidationEvidenceOperationToken(operation))")
  }
  print("train \(report.train.year).\(report.train.month).\(report.train.week)")
  print("kernel architecture \(architectureName(report.kernelArchitecture))")
  print("system root \(hex(report.systemRoot))")
  print("kernel digest \(hex(report.kernelDigest))")
  print("security version \(report.securityVersion)")
  print("validation instant \(report.now)")
  print("security floor \(report.securityFloor)")
  print("train publication lineage digest \(hex(report.trainPublicationLineageDigest))")
  if let recovery = report.recoveryBootSetLineageDigest {
    print("recovery boot-set lineage digest \(hex(recovery))")
  }
  if let package = report.trainPackageObject {
    print("train package object bytes \(package.bytes)")
    print("train package object digest \(hex(package.digest))")
  }
  print("policy digest \(hex(report.policyDigest))")
}

func printMirrorValidationEvidenceGateReport(_ report: TrainMirrorValidationEvidenceGateReport) {
  print("mirror validation evidence gate operations 2")
  print("operation \(trainValidationEvidenceOperationToken(.mirrorRelease))")
  print("operation \(trainValidationEvidenceOperationToken(.servedMirrorSite))")
  print("train population \(report.trainPopulation.count)")
  print("train population digest \(hex(report.trainPopulation.digest))")
  print("first train \(report.firstTrain.year).\(report.firstTrain.month).\(report.firstTrain.week)")
  print("kernel architecture \(architectureName(report.kernelArchitecture))")
  print("system root \(hex(report.systemRoot))")
  print("kernel digest \(hex(report.kernelDigest))")
  print("security version \(report.securityVersion)")
  print("validation instant \(report.now)")
  print("security floor \(report.securityFloor)")
  print("train publication lineage digest \(hex(report.trainPublicationLineageDigest))")
  print("document tree bytes \(report.documentTree.bytes)")
  print("document tree digest \(hex(report.documentTree.digest))")
  print("policy digest \(hex(report.policyDigest))")
}

func printValidationEvidence(_ evidence: TrainValidationEvidence) {
  print("validation evidence \(operationName(evidence.operation))")
  print("train \(evidence.train.year).\(evidence.train.month).\(evidence.train.week)")
  print("kernel architecture \(architectureName(evidence.kernelArchitecture))")
  print("system root \(hex(evidence.systemRoot))")
  print("security version \(evidence.securityVersion)")
  print("validation instant \(evidence.now)")
  print("security floor \(evidence.securityFloor)")
  print("subject bytes \(evidence.subject.bytes)")
  print("subject digest \(hex(evidence.subject.digest))")
  if let population = evidence.trainPopulation {
    print("train population \(population.count)")
    print("train population digest \(hex(population.digest))")
  }
  if let publication = evidence.trainPublicationLineageDigest {
    print("train publication lineage digest \(hex(publication))")
  }
  if let recovery = evidence.recoveryBootSetLineageDigest {
    print("recovery boot-set lineage digest \(hex(recovery))")
  }
  if let package = evidence.trainPackageObject {
    print("train package object bytes \(package.bytes)")
    print("train package object digest \(hex(package.digest))")
  }
  print("outcome digest \(hex(evidence.outcomeDigest))")
  print("policy digest \(hex(evidence.policyDigest))")
}

@MainActor func emitRequestedEvidence(_ evidence: TrainValidationEvidence) throws {
  guard let evidencePath else { return }
  try emitTrainValidationEvidence(evidence, output: evidencePath)
  printValidationEvidence(evidence)
}

func printReport(_ report: TrainPublicationReport) {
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
}

func printBootableReport(_ report: BootableRecoveryMediaReport) {
  printReport(report.train)
  print("recovery security version \(report.bootSet.securityVersion)")
  print("recovery system root \(hex(report.bootSet.systemRoot))")
  print("recovery kernel digest \(hex(report.bootSet.kernelDigest))")
  print("recovery kernel options \(report.bootSet.kernelOptions)")
  print("recovery debug image \(report.bootSet.debugImage)")
}

func printMirrorReport(_ report: TrainMirrorReport) {
  printReport(report.train)
  print("mirror objects \(report.objects)")
  print("mirror bytes \(report.bytes)")
  print("mirror tree digest \(hex(report.treeDigest))")
}

func printMirrorFetchReport(_ report: TrainMirrorFetchReport) {
  printReport(report.train)
  print("mirror objects \(report.objects)")
  print("mirror bytes \(report.bytes)")
  print("package digest \(hex(report.packageDigest))")
  print("package bytes \(report.packageBytes)")
  print("package format version \(report.formatVersion)")
}

func printMirrorSelectionReport(_ report: TrainMirrorSelectionReport) {
  print("catalog entries \(report.catalogEntries)")
  print("discovery catalog bytes \(report.catalogBytes)")
  print("discovery metadata bytes \(report.metadataBytes)")
  print(
    "\(report.entry.releasePrefix)\t\(architectureName(report.entry.kernelArchitecture))\t"
      + "\(report.entry.train.year).\(report.entry.train.month).\(report.entry.train.week)\t"
      + "security \(report.entry.securityVersion)\tpackage \(hex(report.entry.packageDigest))")
}

func printMirrorDiscoveryReport(_ report: TrainMirrorDiscoveryReport) {
  printReport(report.train)
  print("catalog entries \(report.catalogEntries)")
  print("discovery metadata bytes \(report.metadataBytes)")
  print("discovery catalog bytes \(report.catalogBytes)")
  print("discovery document digest \(hex(report.documentDigest))")
  print(
    "\(report.catalogEntry.releasePrefix)\t\(architectureName(report.catalogEntry.kernelArchitecture))\t"
      + "\(report.catalogEntry.train.year).\(report.catalogEntry.train.month).\(report.catalogEntry.train.week)\t"
      + "package \(hex(report.catalogEntry.packageDigest))")
}

func printMirrorLayoutReport(_ report: TrainMirrorLayoutReport) {
  printReport(report.train)
  print("mirror objects \(report.objects)")
  print("mirror bytes \(report.bytes)")
  print("mirror tree digest \(hex(report.treeDigest))")
}

func printMirrorReleaseReport(_ report: TrainMirrorReleaseReport) {
  print("catalog entries \(report.catalog.entries.count)")
  print("mirror release objects \(report.publicationObjects)")
  print("mirror release bytes \(report.publicationBytes)")
  print("mirror release metadata bytes \(report.metadataBytes)")
  print("mirror release catalog bytes \(report.catalogBytes)")
  print("mirror release tree bytes \(report.treeBytes)")
  print("mirror release tree digest \(hex(report.treeDigest))")
  for entry in report.catalog.entries {
    print(
      "\(entry.releasePrefix)\t\(architectureName(entry.kernelArchitecture))\t"
        + "\(entry.train.year).\(entry.train.month).\(entry.train.week)\t"
        + "package \(hex(entry.packageDigest))")
  }
}

func printMirrorSiteReport(_ report: TrainMirrorSiteReport) {
  print("catalog entries \(report.catalogEntries)")
  print("mirror site objects \(report.objects)")
  print("mirror site bytes \(report.objectBytes)")
  print("mirror site metadata bytes \(report.metadataBytes)")
  print("mirror site catalog bytes \(report.catalogBytes)")
  print("mirror site tree bytes \(report.treeBytes)")
  print("mirror site tree digest \(hex(report.treeDigest))")
  for release in report.releases {
    print(
      "\(release.releasePrefix)\t\(architectureName(release.metadata.kernelArchitecture))\t"
        + "\(release.metadata.train.year).\(release.metadata.train.month).\(release.metadata.train.week)\t"
        + "objects \(release.objects)\tbytes \(release.bytes)")
  }
}

func printReleaseReport(_ report: TrainReleaseLayoutReport) {
  printReport(report.train)
  print("recovery security version \(report.bootSet.securityVersion)")
  print("recovery system root \(hex(report.bootSet.systemRoot))")
  print("recovery kernel digest \(hex(report.bootSet.kernelDigest))")
  for (name, object) in zip(trainReleaseLayoutObjectNames, report.inventory.objectsInCanonicalOrder) {
    print("\(name)\t\(object.size)\t\(hex(object.digest))")
  }
  print(trainReleaseInventoryObjectName)
}

func printMacOSArchiveReport(_ report: MacOSReleaseArchiveReport) {
  printReleaseReport(report.release)
  print("macos archive \(report.archiveBytes) bytes")
}

func printMacOSDiskImageReport(_ report: MacOSReleaseDiskImageReport) {
  printReleaseReport(report.release)
  print("macos disk image \(report.imageBytes) bytes")
}

func printMacOSDiskImageReport(_ report: MacOSReleaseDiskImageValidationReport) {
  printReleaseReport(report.release)
  print("macos disk image \(report.imageBytes) bytes")
  print("macos disk image digest \(hex(report.imageDigest))")
}

func printReleaseBundleReport(_ report: TrainReleaseBundleReport) {
  printReleaseReport(report.release)
  print("macos archive \(report.archiveBytes) bytes")
  print("macos disk image \(report.diskImageBytes) bytes")
}

func printCatalog(_ catalog: TrainReleaseCatalog) {
  print("catalog entries \(catalog.entries.count)")
  for entry in catalog.entries {
    print(
      "\(entry.releasePrefix)\t\(architectureName(entry.kernelArchitecture))\t"
        + "\(entry.train.year).\(entry.train.month).\(entry.train.week)\t"
        + "security \(entry.securityVersion)\tpackage \(hex(entry.packageDigest))")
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
  case "catalog":
    guard let output else { usage() }
    printCatalog(
      try emitTrainReleaseCatalog(
        sources: catalogSourceArguments(catalogSourcesInput), output: output))
  case "catalogcheck":
    guard let catalogPath else { usage() }
    printCatalog(
      try checkTrainReleaseCatalog(
        catalog: catalogPath, sources: catalogSourceArguments(catalogSourcesInput)))
  case "validate":
    guard let package else { usage() }
    let options = validationOptions()
    if evidencePath != nil {
      let report = try validateTrainPackageArtifact(path: package, options: options)
      printReport(report.train)
      try emitRequestedEvidence(
        makeTrainPackageValidationEvidence(report: report, options: options))
    } else {
      printReport(try validateTrainPackage(path: package, options: options))
    }
  case "media":
    guard let package, let output else { usage() }
    printReport(
      try stageTrainRecoveryMedia(package: package, output: output, options: validationOptions()))
  case "mediacheck":
    guard let package, let mediaPath else { usage() }
    let options = validationOptions()
    if evidencePath != nil {
      let report = try validateTrainRecoveryMediaArtifact(
        package: package, media: mediaPath, options: options)
      printReport(report.train)
      try emitRequestedEvidence(
        makeTrainRecoveryMediaValidationEvidence(report: report, options: options))
    } else {
      printReport(
        try validateTrainRecoveryMedia(package: package, media: mediaPath, options: options))
    }
  case "bootmedia":
    guard let package, let output, let recoveryBootSetPath, let recoverySignaturePath
    else { usage() }
    printBootableReport(
      try stageBootableRecoveryMedia(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, output: output,
        options: validationOptions()))
  case "bootmediacheck":
    guard let package, let mediaPath, let recoveryBootSetPath, let recoverySignaturePath
    else { usage() }
    let options = validationOptions()
    if evidencePath != nil {
      let report = try validateBootableRecoveryMediaArtifact(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, media: mediaPath,
        options: options)
      printBootableReport(report.media)
      try emitRequestedEvidence(
        makeBootableRecoveryMediaValidationEvidence(report: report, options: options))
    } else {
      printBootableReport(
        try validateBootableRecoveryMedia(
          package: package, recoveryBootSet: recoveryBootSetPath,
          recoverySignature: recoverySignaturePath, media: mediaPath,
          options: options))
    }
  case "bootimage":
    guard let package, let output, let recoveryBootSetPath, let recoverySignaturePath
    else { usage() }
    printBootableReport(
      try stageBootableRecoveryVolumeImage(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, output: output,
        options: validationOptions()))
  case "bootimagecheck":
    guard let package, let imagePath, let recoveryBootSetPath, let recoverySignaturePath
    else { usage() }
    let options = validationOptions()
    if evidencePath != nil {
      let report = try validateBootableRecoveryVolumeImageArtifact(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, image: imagePath,
        options: options)
      printBootableReport(report.media)
      try emitRequestedEvidence(
        makeBootableRecoveryVolumeImageValidationEvidence(report: report, options: options))
    } else {
      printBootableReport(
        try validateBootableRecoveryVolumeImage(
          package: package, recoveryBootSet: recoveryBootSetPath,
          recoverySignature: recoverySignaturePath, image: imagePath,
          options: options))
    }
  case "bootdisk":
    guard let package, let output, let recoveryBootSetPath, let recoverySignaturePath
    else { usage() }
    printBootableReport(
      try stageBootableRecoveryDiskImage(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, output: output,
        options: validationOptions()))
  case "bootdiskcheck":
    guard let package, let imagePath, let recoveryBootSetPath, let recoverySignaturePath
    else { usage() }
    let options = validationOptions()
    if evidencePath != nil {
      let report = try validateBootableRecoveryDiskImageArtifact(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, image: imagePath,
        options: options)
      printBootableReport(report.media)
      try emitRequestedEvidence(
        makeBootableRecoveryDiskImageValidationEvidence(report: report, options: options))
    } else {
      printBootableReport(
        try validateBootableRecoveryDiskImage(
          package: package, recoveryBootSet: recoveryBootSetPath,
          recoverySignature: recoverySignaturePath, image: imagePath,
          options: options))
    }
  case "release":
    guard let package, let output, let recoveryBootSetPath, let recoverySignaturePath
    else { usage() }
    printReleaseReport(
      try stageTrainReleaseLayout(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, output: output,
        options: validationOptions()))
  case "releasecheck":
    guard let releasePath else { usage() }
    let options = validationOptions()
    let report = try validateTrainReleaseLayout(release: releasePath, options: options)
    printReleaseReport(report)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainReleaseLayoutValidationEvidence(report: report, options: options))
    }
  case "macosarchive":
    guard let releasePath, let output else { usage() }
    printMacOSArchiveReport(
      try stageMacOSTrainReleaseArchive(
        release: releasePath, output: output, options: validationOptions()))
  case "macosarchivecheck":
    guard let releaseArchivePath else { usage() }
    let options = validationOptions()
    let report = try validateMacOSTrainReleaseArchive(path: releaseArchivePath, options: options)
    printReleaseReport(report.release)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeMacOSArchiveValidationEvidence(report: report, options: options))
    }
  case "macosarchivematerialize":
    guard let releaseArchivePath, let output else { usage() }
    printReleaseReport(
      try materializeMacOSTrainReleaseArchive(
        path: releaseArchivePath, output: output, options: validationOptions()))
  case "macosimage":
    guard let releasePath, let output else { usage() }
    printMacOSDiskImageReport(
      try stageMacOSTrainReleaseDiskImage(
        release: releasePath, output: output, options: validationOptions()))
  case "macosimagecheck":
    guard let releaseDiskImagePath else { usage() }
    let options = validationOptions()
    let report = try validateMacOSTrainReleaseDiskImage(
      path: releaseDiskImagePath, options: options)
    printMacOSDiskImageReport(report)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeMacOSDiskImageValidationEvidence(report: report, options: options))
    }
  case "macosimagematerialize":
    guard let releaseDiskImagePath, let output else { usage() }
    printReleaseReport(
      try materializeMacOSTrainReleaseDiskImage(
        path: releaseDiskImagePath, output: output, options: validationOptions()))
  case "releasebundle":
    guard let package, let output, let recoveryBootSetPath, let recoverySignaturePath
    else { usage() }
    printReleaseBundleReport(
      try stageTrainReleaseBundle(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, output: output,
        options: validationOptions()))
  case "releasebundlecheck":
    guard let releaseBundlePath else { usage() }
    let options = validationOptions()
    let report = try validateTrainReleaseBundle(bundle: releaseBundlePath, options: options)
    printReleaseBundleReport(report)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainReleaseBundleValidationEvidence(report: report, options: options))
    }
  case "evidencecheck":
    guard let evidencePath else { usage() }
    let retained = try verifyTrainValidationEvidence(path: evidencePath)
    if !nowSupplied { now = retained.now }
    if !securityFloorSupplied { securityFloor = retained.securityFloor }
    let options = validationOptions()
    var expected: TrainValidationEvidence
    // TVV versions 1 and 2 predate exact lineage binding. Mirror-fetch
    // records of those versions also used TRM1's pre-trailer metadata identity
    // as their subject because reconstruction did not yet carry a separate
    // whole-object digest. The complete modern validation still runs first;
    // only the reconstructed audit-record spelling is historical.
    let retainedPredatesLineage = retained.trainPublicationLineageDigest == nil
      && retained.recoveryBootSetLineageDigest == nil
    switch retained.operation {
    case .trainPublication:
      guard imagePath == nil, package == nil, let publication else { usage() }
      let report = try validateTrainPublication(directory: publication, options: options)
      expected = try makeTrainPublicationValidationEvidence(report: report, options: options)
    case .trainPackage:
      guard imagePath == nil, let package else { usage() }
      let report = try validateTrainPackageArtifact(path: package, options: options)
      expected = try makeTrainPackageValidationEvidence(report: report, options: options)
    case .releaseLayout:
      guard let releasePath else { usage() }
      let report = try validateTrainReleaseLayout(release: releasePath, options: options)
      expected = try makeTrainReleaseLayoutValidationEvidence(report: report, options: options)
    case .macOSArchive:
      guard let releaseArchivePath else { usage() }
      let report = try validateMacOSTrainReleaseArchive(path: releaseArchivePath, options: options)
      expected = try makeMacOSArchiveValidationEvidence(report: report, options: options)
    case .macOSDiskImage:
      guard let releaseDiskImagePath else { usage() }
      let report = try validateMacOSTrainReleaseDiskImage(path: releaseDiskImagePath, options: options)
      expected = try makeMacOSDiskImageValidationEvidence(report: report, options: options)
    case .releaseBundle:
      guard let releaseBundlePath else { usage() }
      let report = try validateTrainReleaseBundle(bundle: releaseBundlePath, options: options)
      expected = try makeTrainReleaseBundleValidationEvidence(report: report, options: options)
    case .recoveryVolumeImage:
      guard let imagePath, let package, let recoveryBootSetPath, let recoverySignaturePath
      else { usage() }
      let report = try validateBootableRecoveryVolumeImageArtifact(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, image: imagePath, options: options)
      expected = try makeBootableRecoveryVolumeImageValidationEvidence(
        report: report, options: options)
    case .recoveryDiskImage:
      guard let imagePath, let package, let recoveryBootSetPath, let recoverySignaturePath
      else { usage() }
      let report = try validateBootableRecoveryDiskImageArtifact(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, image: imagePath, options: options)
      expected = try makeBootableRecoveryDiskImageValidationEvidence(
        report: report, options: options)
    case .mirrorLayout:
      guard imagePath == nil, let package, let mirrorLayoutPath else { usage() }
      let report = try validateTrainMirrorLayout(
        package: package, mirror: mirrorLayoutPath, options: options)
      expected = try makeTrainMirrorLayoutValidationEvidence(report: report, options: options)
    case .mirrorRelease:
      guard imagePath == nil, package == nil, let mirrorLayoutPath,
        !mirrorReleaseSourcesInput.isEmpty
      else { usage() }
      let report = try validateTrainMirrorRelease(
        sources: mirrorReleaseSourceArguments(mirrorReleaseSourcesInput),
        mirror: mirrorLayoutPath, options: options)
      expected = try makeTrainMirrorReleaseValidationEvidence(
        report: report, options: options,
        sourceRevocations: mirrorReleaseSourceRevocations(mirrorReleaseSourcesInput))
    case .servedMirrorPayload:
      guard imagePath == nil, let package, let mirrorHost, let mirrorPrefix else { usage() }
      let report = try validateTrainMirror(
        package: package, host: mirrorHost, port: mirrorPort, prefix: mirrorPrefix,
        options: options)
      expected = try makeTrainMirrorValidationEvidence(report: report, options: options)
    case .servedMirrorDiscovery:
      guard imagePath == nil, let package, let mirrorHost, let discoveryPrefix else { usage() }
      let report = try validateTrainMirrorDiscovery(
        package: package, host: mirrorHost, port: mirrorPort, root: mirrorRoot,
        releasePrefix: discoveryPrefix, options: options)
      expected = try makeTrainMirrorDiscoveryValidationEvidence(report: report, options: options)
    case .servedMirrorSite:
      guard imagePath == nil, package == nil, let mirrorHost,
        !mirrorReleaseSourcesInput.isEmpty
      else { usage() }
      let report = try validateTrainMirrorSite(
        sources: mirrorReleaseSourceArguments(mirrorReleaseSourcesInput),
        host: mirrorHost, port: mirrorPort, root: mirrorRoot,
        options: options)
      expected = try makeTrainMirrorSiteValidationEvidence(
        report: report, options: options,
        sourceRevocations: mirrorReleaseSourceRevocations(mirrorReleaseSourcesInput))
    case .servedMirrorFetch:
      guard imagePath == nil, let package, let mirrorHost, let discoveryPrefix else { usage() }
      let report = try validateTrainMirrorPackageFetch(
        host: mirrorHost, port: mirrorPort, root: mirrorRoot,
        releasePrefix: discoveryPrefix, package: package, options: options)
      expected = retainedPredatesLineage
        ? try makeLegacyTrainMirrorFetchValidationEvidence(report: report, options: options)
        : try makeTrainMirrorFetchValidationEvidence(report: report, options: options)
    case .servedMirrorSelectedFetch:
      guard imagePath == nil, let package, let mirrorHost, discoveryPrefix == nil
      else { usage() }
      let report = try validateSelectedTrainMirrorPackageFetch(
        host: mirrorHost, port: mirrorPort, root: mirrorRoot,
        kernelArchitecture: retained.kernelArchitecture, package: package, options: options)
      expected = retainedPredatesLineage
        ? try makeLegacyTrainMirrorSelectedFetchValidationEvidence(
          report: report, options: options)
        : try makeTrainMirrorSelectedFetchValidationEvidence(
          report: report, options: options)
    case .carriedRecoveryMedia:
      guard imagePath == nil, let package, let mediaPath else { usage() }
      let report = try validateTrainRecoveryMediaArtifact(
        package: package, media: mediaPath, options: options)
      expected = try makeTrainRecoveryMediaValidationEvidence(report: report, options: options)
    case .bootableRecoveryMedia:
      guard imagePath == nil, let package, let mediaPath,
        let recoveryBootSetPath, let recoverySignaturePath
      else { usage() }
      let report = try validateBootableRecoveryMediaArtifact(
        package: package, recoveryBootSet: recoveryBootSetPath,
        recoverySignature: recoverySignaturePath, media: mediaPath, options: options)
      expected = try makeBootableRecoveryMediaValidationEvidence(report: report, options: options)
    }
    // Legacy TVV versions predate lineage binding. Reproduce them in their
    // own format after the same complete validation; newly emitted records
    // remain format version 3 and are compared with their lineage intact.
    if retainedPredatesLineage {
      expected.trainPublicationLineageDigest = nil
      expected.recoveryBootSetLineageDigest = nil
      expected.trainPackageObject = nil
    }
    printValidationEvidence(try checkTrainValidationEvidence(path: evidencePath, expected: expected))
  case "evidenceset":
    guard let output else { usage() }
    let set = try makeTrainValidationEvidenceSet(evidence: evidenceInputArguments())
    try emitTrainValidationEvidenceSet(set, output: output)
    printValidationEvidenceSet(set)
  case "evidencesetverify":
    guard let evidenceSetPath else { usage() }
    printValidationEvidenceSet(try verifyTrainValidationEvidenceSet(path: evidenceSetPath))
  case "evidencesetcheck":
    guard let evidenceSetPath else { usage() }
    printValidationEvidenceSet(
      try checkTrainValidationEvidenceSet(
        path: evidenceSetPath, evidence: evidenceInputArguments()))
  case "evidencesetgate":
    guard let evidenceSetPath, !requiredOperations.isEmpty else { usage() }
    printValidationEvidenceGateReport(
      try validateTrainValidationEvidenceGate(
        path: evidenceSetPath, requiredOperations: requiredOperations))
  case "evidencesetmirrorgate":
    guard let evidenceSetPath, requiredOperations.isEmpty else { usage() }
    printMirrorValidationEvidenceGateReport(
      try validateTrainMirrorValidationEvidenceGate(path: evidenceSetPath))
  case "mirrorstage":
    guard let package, let output else { usage() }
    printMirrorLayoutReport(
      try stageTrainMirrorLayout(
        package: package, output: output, options: validationOptions()))
  case "mirrorlayoutcheck":
    guard let package, let mirrorLayoutPath else { usage() }
    let options = validationOptions()
    let report = try validateTrainMirrorLayout(
      package: package, mirror: mirrorLayoutPath, options: options)
    printMirrorLayoutReport(report)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainMirrorLayoutValidationEvidence(report: report, options: options))
    }
  case "mirrorrelease":
    guard let output else { usage() }
    printMirrorReleaseReport(
      try stageTrainMirrorRelease(
        sources: mirrorReleaseSourceArguments(mirrorReleaseSourcesInput), output: output,
        options: validationOptions()))
  case "mirrorreleasecheck":
    guard let mirrorLayoutPath else { usage() }
    let options = validationOptions()
    let report = try validateTrainMirrorRelease(
      sources: mirrorReleaseSourceArguments(mirrorReleaseSourcesInput),
      mirror: mirrorLayoutPath, options: options)
    printMirrorReleaseReport(report)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainMirrorReleaseValidationEvidence(
          report: report, options: options,
          sourceRevocations: mirrorReleaseSourceRevocations(mirrorReleaseSourcesInput)))
    }
  case "mirrorcheck":
    guard let package, let mirrorHost, let mirrorPrefix else { usage() }
    let options = validationOptions()
    let report = try validateTrainMirror(
      package: package, host: mirrorHost, port: mirrorPort, prefix: mirrorPrefix,
      options: options)
    printMirrorReport(report)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainMirrorValidationEvidence(report: report, options: options))
    }
  case "mirrorfetch":
    guard let mirrorHost, let discoveryPrefix, let output else { usage() }
    let options = validationOptions()
    let report = try fetchTrainMirrorPackage(
      host: mirrorHost, port: mirrorPort, root: mirrorRoot,
      releasePrefix: discoveryPrefix, output: output, options: options)
    printMirrorFetchReport(report)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainMirrorFetchValidationEvidence(report: report, options: options))
    }
  case "mirrorfetchcheck":
    guard let package, let mirrorHost, let discoveryPrefix else { usage() }
    let options = validationOptions()
    let report = try validateTrainMirrorPackageFetch(
      host: mirrorHost, port: mirrorPort, root: mirrorRoot,
      releasePrefix: discoveryPrefix, package: package, options: options)
    printMirrorFetchReport(report)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainMirrorFetchValidationEvidence(report: report, options: options))
    }
  case "mirrorselect":
    guard let mirrorHost, let mirrorArchitecture else { usage() }
    printMirrorSelectionReport(
      try resolveTrainMirrorRelease(
        host: mirrorHost, port: mirrorPort, root: mirrorRoot,
        kernelArchitecture: mirrorArchitecture, securityFloor: securityFloor))
  case "mirrorfetchselected":
    guard let mirrorHost, let mirrorArchitecture, let output else { usage() }
    let options = validationOptions()
    let report = try fetchSelectedTrainMirrorPackage(
      host: mirrorHost, port: mirrorPort, root: mirrorRoot,
      kernelArchitecture: mirrorArchitecture,
      output: output, options: options)
    printMirrorSelectionReport(report.selection)
    printMirrorFetchReport(report.package)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainMirrorSelectedFetchValidationEvidence(report: report, options: options))
    }
  case "mirrorfetchselectedcheck":
    guard let package, let mirrorHost, let mirrorArchitecture else { usage() }
    let options = validationOptions()
    let report = try validateSelectedTrainMirrorPackageFetch(
      host: mirrorHost, port: mirrorPort, root: mirrorRoot,
      kernelArchitecture: mirrorArchitecture, package: package, options: options)
    printMirrorSelectionReport(report.selection)
    printMirrorFetchReport(report.package)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainMirrorSelectedFetchValidationEvidence(report: report, options: options))
    }
  case "mirrordiscoverycheck":
    guard let package, let mirrorHost, let discoveryPrefix else { usage() }
    let options = validationOptions()
    let report = try validateTrainMirrorDiscovery(
      package: package, host: mirrorHost, port: mirrorPort, root: mirrorRoot,
      releasePrefix: discoveryPrefix, options: options)
    printMirrorDiscoveryReport(report)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainMirrorDiscoveryValidationEvidence(report: report, options: options))
    }
  case "mirrorsitecheck":
    guard let mirrorHost else { usage() }
    let options = validationOptions()
    let report = try validateTrainMirrorSite(
      sources: mirrorReleaseSourceArguments(mirrorReleaseSourcesInput),
      host: mirrorHost, port: mirrorPort, root: mirrorRoot,
      options: options)
    printMirrorSiteReport(report)
    if evidencePath != nil {
      try emitRequestedEvidence(
        makeTrainMirrorSiteValidationEvidence(
          report: report, options: options,
          sourceRevocations: mirrorReleaseSourceRevocations(mirrorReleaseSourcesInput)))
    }
  default: usage()
  }
} catch let error as TrainPackageArchiveError {
  stop(1, error.description)
} catch let error as TrainReleaseMetadataError {
  stop(1, error.description)
} catch let error as TrainReleaseCatalogError {
  stop(1, error.description)
} catch let error as TrainPublicationValidationError {
  stop(1, error.description)
} catch let error as TrainPackageValidationError {
  stop(1, error.description)
} catch let error as TrainRecoveryMediaError {
  stop(1, error.description)
} catch let error as TrainReleaseLayoutError {
  stop(1, error.description)
} catch let error as TrainMirrorValidationError {
  stop(1, error.description)
} catch let error as TrainMirrorLayoutError {
  stop(1, error.description)
} catch let error as TrainMirrorReleaseError {
  stop(1, error.description)
} catch let error as TrainMirrorDiscoveryError {
  stop(1, error.description)
} catch let error as TrainMirrorFetchError {
  stop(1, error.description)
} catch let error as TrainMirrorSelectionError {
  stop(1, error.description)
} catch let error as TrainMirrorSiteError {
  stop(1, error.description)
} catch let error as MacOSReleaseArchiveError {
  stop(1, error.description)
} catch let error as MacOSReleaseDiskImageError {
  stop(1, error.description)
} catch let error as TrainReleaseBundleError {
  stop(1, error.description)
} catch let error as TrainValidationEvidenceError {
  stop(1, error.description)
} catch let error as TrainValidationEvidenceSetError {
  stop(1, error.description)
} catch let error as TrainValidationEvidenceGateError {
  stop(1, error.description)
} catch {
  stop(1, "\(error)")
}
