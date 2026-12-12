import FuzzCore
import TarwinBoot
import TarwinImage
import TarwinPackaging
import TarwinUpdate

func fuzzDigest(_ marker: UInt64) -> Digest256 {
  Digest256(w0: marker &+ 1, w1: marker &+ 2, w2: marker &+ 3, w3: marker &+ 4)
}

func fuzzSha256(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

func fuzzRepairTrailer(_ bytes: inout [UInt8], trailerBytes: Int) {
  guard bytes.count >= trailerBytes else { return }
  let digest = Array(bytes[..<(bytes.count - trailerBytes)]).withUnsafeBytes { SHA256.hash($0) }
  for index in 0..<trailerBytes {
    bytes[bytes.count - trailerBytes + index] = digest.byte(index)
  }
}

func fuzzTrain(week: UInt8 = 1) -> TarwinTrainVersion {
  TarwinTrainVersion(year: 26, month: 11, week: week)!
}

func fuzzMetadata(
  train: TarwinTrainVersion = fuzzTrain(),
  architecture: KernelImageArchitecture = .aarch64,
  securityVersion: UInt64 = 9,
  packageBytes: UInt64 = 4096,
  editionCount: Int = 2,
  kernelChanged: Bool = true
) -> TrainReleaseMetadata {
  var editions = [
    TrainReleaseEdition(baseRoot: .zero, imageSize: 4096, imageDigest: fuzzDigest(20))
  ]
  if editionCount > 1 {
    for index in 1..<editionCount {
      editions.append(
        TrainReleaseEdition(
          baseRoot: fuzzDigest(UInt64(index) << 56), imageSize: UInt64(128 + index),
          imageDigest: fuzzDigest(UInt64(30 + index))))
    }
  }
  return TrainReleaseMetadata(
    train: train, securityVersion: securityVersion, kernelArchitecture: architecture,
    systemRoot: fuzzDigest(10), kernelDigest: fuzzDigest(11), systemCallTable: fuzzDigest(12),
    packageDigest: fuzzDigest(13), packageBytes: packageBytes,
    kernelChanged: kernelChanged, firmwareChanged: false, tarbootChanged: true,
    trainWindow: TrainWindow(first: train), editions: editions)
}

func fuzzEncodedMetadata(
  train: TarwinTrainVersion = fuzzTrain(),
  architecture: KernelImageArchitecture = .aarch64,
  securityVersion: UInt64 = 9,
  packageBytes: UInt64 = 4096,
  editionCount: Int = 2,
  kernelChanged: Bool = true
) -> [UInt8] {
  encodeTrainReleaseMetadata(
    fuzzMetadata(
      train: train, architecture: architecture, securityVersion: securityVersion,
      packageBytes: packageBytes, editionCount: editionCount, kernelChanged: kernelChanged))
}

func fuzzCatalogEntries() -> [TrainReleaseCatalogEntry] {
  [
    TrainReleaseCatalogEntry(
      releasePrefix: "/aarch64-new/", train: fuzzTrain(week: 2), securityVersion: 9,
      kernelArchitecture: .aarch64, systemRoot: fuzzDigest(40), packageDigest: fuzzDigest(41),
      packageBytes: 5000, metadataBytes: 500, metadataDigest: fuzzDigest(42)),
    TrainReleaseCatalogEntry(
      releasePrefix: "/aarch64-old/", train: fuzzTrain(week: 1), securityVersion: 8,
      kernelArchitecture: .aarch64, systemRoot: fuzzDigest(43), packageDigest: fuzzDigest(44),
      packageBytes: 4000, metadataBytes: 500, metadataDigest: fuzzDigest(45)),
    TrainReleaseCatalogEntry(
      releasePrefix: "/x64-new/", train: fuzzTrain(week: 2), securityVersion: 9,
      kernelArchitecture: .x64, systemRoot: fuzzDigest(46), packageDigest: fuzzDigest(47),
      packageBytes: 5100, metadataBytes: 500, metadataDigest: fuzzDigest(48)),
  ]
}

func fuzzEncodedCatalog() -> [UInt8] {
  encodeTrainReleaseCatalog(TrainReleaseCatalog(entries: fuzzCatalogEntries()))
}

func fuzzCatalogMetadataInputs() -> [TrainReleaseCatalogInput] {
  [
    TrainReleaseCatalogInput(
      releasePrefix: "/x64-new/",
      encodedMetadata: fuzzEncodedMetadata(
        train: fuzzTrain(week: 2), architecture: .x64, securityVersion: 9, packageBytes: 5100)),
    TrainReleaseCatalogInput(
      releasePrefix: "/aarch64-old/",
      encodedMetadata: fuzzEncodedMetadata(
        train: fuzzTrain(week: 1), architecture: .aarch64, securityVersion: 8, packageBytes: 4000)),
    TrainReleaseCatalogInput(
      releasePrefix: "/aarch64-new/",
      encodedMetadata: fuzzEncodedMetadata(
        train: fuzzTrain(week: 2), architecture: .aarch64, securityVersion: 9, packageBytes: 5000)),
  ]
}
