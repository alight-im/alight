import Foundation
import Tarboot
import TarwinBoot
import TarwinUpdate

// End-to-end archive authentication. `verifyTrainPackage` proves an
// archive's bytes are the bytes its index and trailer name, and
// `validateTrainPublication` proves a publication directory authenticates
// under installation trust. Neither alone is the release gate automation
// needs: a mirror serves the archive, and the question that gate answers is
// whether the artifact itself, unpacked, is a train a device may install.
// `validateTrainPackage` closes that loop: it verifies the archive
// cryptographically, extracts it once into a private temporary directory,
// validates the extraction exactly as a served publication is validated,
// and cross-checks the archive's self-describing header against what the
// signed manifests inside it actually claim. The extraction is digest-bound
// to the verified index, so validation cannot read bytes the archive did
// not carry; the temporary directory is removed whether validation passes
// or fails.

/// The first way a train package fails end-to-end authentication past the
/// archive and publication contracts themselves.
public enum TrainPackageValidationError: Error, Equatable, CustomStringConvertible {
  /// The archive's self-describing header is not what the authenticated
  /// publication inside it claims: the artifact misdescribes its train.
  case archiveHeaderMismatch(String)

  public var description: String {
    switch self {
    case .archiveHeaderMismatch(let detail):
      return "archive header disagrees with its authenticated publication: \(detail)"
    }
  }
}

func checkArchiveHeader(
  contents: TrainPackageContents, report: TrainPublicationReport
) throws {
  guard contents.train == report.train else {
    throw TrainPackageValidationError.archiveHeaderMismatch("train")
  }
  guard contents.securityVersion == report.securityVersion else {
    throw TrainPackageValidationError.archiveHeaderMismatch("security version")
  }
  guard contents.systemRoot == report.systemRoot else {
    throw TrainPackageValidationError.archiveHeaderMismatch("system root")
  }
}

/// Validate one verified archive by extracting it into a private temporary
/// directory and authenticating the extraction. The directory is removed on
/// every path, and the archive header is cross-checked against the report
/// the signed manifests produce. The authenticated extraction stays alive
/// for `body`, so operations over the artifact consume exactly the bytes the
/// archive carried rather than trusting a second copy.
func withValidatedExtractedArchive<R>(
  path: String,
  validate: (URL) throws -> TrainPublicationReport,
  body: (URL, TrainPublicationReport, TrainPackageContents) throws -> R
) throws -> R {
  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: extraction) }
  // Extraction verifies the archive end to end before writing one object,
  // so everything validation later reads is digest-bound to the verified
  // index in this one pass over the archive.
  let contents = try extractTrainPackage(path: path, directory: extraction.path, durable: false)
  var report = try validate(extraction)
  try checkArchiveHeader(contents: contents, report: report)
  // The package object binding is established by the same verified extraction
  // pass, not by reopening the mutable archive path after authentication.
  report.package = TrainValidationSubjectEvidence(
    bytes: contents.packageBytes, digest: contents.wholePackageDigest)
  return try body(extraction, report, contents)
}

/// Authenticate one already extracted train under explicit installation
/// trust. This is the publication half of end-to-end archive validation;
/// callers that extracted a verified archive cross-check its header after
/// this report rather than reimplementing authority composition.
func validateTrainExtraction(
  extraction: URL, options: TrainPublicationValidationOptions
) throws -> TrainPublicationReport {
  guard let train = preliminaryTrain(extraction) else {
    throw TrainPublicationValidationError.malformedManifest("TRAIN-A.MAN")
  }
  return try withPlatformAuthority(
    options: options, train: train, signatureBytes: maximumSignatureBytes(extraction)
  ) { authority in
    try validateTrainPublication(
      directory: extraction, authority: authority, securityFloor: options.securityFloor,
      artifactDrivers: options.bootDrivers)
  }
}

/// Validate a train package end to end with an already composed train
/// authority, then hand its authenticated extraction to `body`. This is the
/// artifact contract independent of how the cryptographic authority is
/// constructed.
func withValidatedTrainPackage<R>(
  path: String, authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  body: (URL, TrainPublicationReport) throws -> R
) throws -> R {
  try withValidatedExtractedArchive(
    path: path,
    validate: { extraction in
      try validateTrainPublication(
        directory: extraction, authority: authority, securityFloor: securityFloor)
    },
    body: { extraction, report, _ in try body(extraction, report) })
}

/// Validate a train package end to end with an already composed train
/// authority. This is the artifact contract independent of how the
/// cryptographic authority is constructed.
func validateTrainPackage(
  path: String, authority: TrainPackageAuthority, securityFloor: UInt64 = 0
) throws -> TrainPublicationReport {
  try withValidatedTrainPackage(
    path: path, authority: authority, securityFloor: securityFloor
  ) { _, report in report }
}

/// Validate a train package archive end to end under explicit installation
/// trust, then hand its authenticated extraction to `body`.
func withValidatedTrainPackage<R>(
  path: String, options: TrainPublicationValidationOptions,
  body: (URL, TrainPublicationReport) throws -> R
) throws -> R {
  try validatedOptions(options)
  return try withValidatedExtractedArchive(
    path: path,
    validate: { extraction in
      try validateTrainExtraction(extraction: extraction, options: options)
    },
    body: { extraction, report, _ in try body(extraction, report) })
}

/// Validate a train package archive end to end under explicit installation
/// trust, then hand its authenticated extraction, report and verified archive
/// contents to `body`. The contents carry the package size and whole-object
/// digest established by the same verified pass that extraction consumed, so
/// evidence construction does not reopen the mutable input path.
func withValidatedTrainPackageArtifact<R>(
  path: String, options: TrainPublicationValidationOptions,
  body: (URL, TrainPublicationReport, TrainPackageContents) throws -> R
) throws -> R {
  try validatedOptions(options)
  return try withValidatedExtractedArchive(
    path: path,
    validate: { extraction in
      try validateTrainExtraction(extraction: extraction, options: options)
    },
    body: body)
}

/// What end-to-end package validation established about the artifact itself
/// in addition to the train it carries. `packageDigest` is the archive's
/// metadata identity over the bytes before its trailer; `wholePackageDigest`
/// is the conventional whole-object SHA-256 including that trailer. Both are
/// computed in validation's pass over the package.
public struct TrainPackageArtifactValidationReport: Equatable {
  public var train: TrainPublicationReport
  public var packageBytes: UInt64
  public var packageDigest: Digest256
  public var wholePackageDigest: Digest256

  public init(
    train: TrainPublicationReport, packageBytes: UInt64, packageDigest: Digest256,
    wholePackageDigest: Digest256
  ) {
    self.train = train
    self.packageBytes = packageBytes
    self.packageDigest = packageDigest
    self.wholePackageDigest = wholePackageDigest
  }
}

/// Validate a train package end to end and return both its authenticated
/// train report and the artifact binding validation itself verified. This is
/// the input validation evidence needs: unlike a later second open of the
/// mutable path, these facts are the bytes whose digests extraction proved.
public func validateTrainPackageArtifact(
  path: String, options: TrainPublicationValidationOptions
) throws -> TrainPackageArtifactValidationReport {
  try withValidatedTrainPackageArtifact(path: path, options: options) { _, report, contents in
    TrainPackageArtifactValidationReport(
      train: report, packageBytes: contents.packageBytes,
      packageDigest: contents.packageDigest,
      wholePackageDigest: contents.wholePackageDigest)
  }
}

/// Validate a train package archive end to end under explicit installation
/// trust: the archive's digests verify, and the publication it carries
/// authenticates exactly as `validateTrainPublication` authenticates a
/// served directory. Release automation runs this on the artifact itself
/// before distribution, after `tarwin-package-check` has passed the
/// publication it was packed from.
public func validateTrainPackage(
  path: String, options: TrainPublicationValidationOptions
) throws -> TrainPublicationReport {
  try withValidatedTrainPackage(path: path, options: options) { _, report in report }
}
