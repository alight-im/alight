extension Measurement256: Comparable {
  /// Measurements are opaque hashes. Lexicographic word order is not a
  /// semantic ordering; it is the canonical index order that lets the verifier
  /// look up one measurement without scanning the train's whole known set.
  public static func < (left: Measurement256, right: Measurement256) -> Bool {
    if left.w0 != right.w0 { return left.w0 < right.w0 }
    if left.w1 != right.w1 { return left.w1 < right.w1 }
    if left.w2 != right.w2 { return left.w2 < right.w2 }
    return left.w3 < right.w3
  }
}

/// The verifier's known-measurement index. Construction canonicalizes the
/// train input once; lookup is binary search, so verifying an attestation does
/// not become slower to answer as train history accumulates measurements.
public struct AttestationMeasurementCatalog {
  private let sortedMeasurements: [Measurement256]

  public init?(_ measurements: [Measurement256]) {
    let sorted = measurements.sorted()
    if sorted.count > 1 {
      for index in 1..<sorted.count where sorted[index - 1] == sorted[index] {
        return nil
      }
    }
    sortedMeasurements = sorted
  }

  public func contains(_ measurement: Measurement256) -> Bool {
    var low = 0
    var high = sortedMeasurements.count
    while low < high {
      let middle = low + (high - low) / 2
      let candidate = sortedMeasurements[middle]
      if candidate == measurement { return true }
      if candidate < measurement {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return false
  }
}

public enum InstallationKind: Equatable {
  case certified
  case standard
}

public struct InstallationMode: Equatable {
  public let kind: InstallationKind
  public let developerMode: Bool
  public let debugImage: Bool

  public init(kind: InstallationKind, developerMode: Bool, debugImage: Bool) {
    self.kind = kind
    self.developerMode = developerMode
    self.debugImage = debugImage
  }
}

/// An attestation statement whose variable-length fields have already been
/// bounded by the security service. The callbacks authenticate the TPM/DICE
/// quote and device identity chain cryptographically; this verifier owns the
/// nonce, measurement, installation-kind and mode binding checks.
public struct AttestationStatement {
  public let bootMeasurement: Measurement256
  public let nonce: [UInt8]
  public let identityCertificate: [UInt8]
  public let quote: [UInt8]
  public let mode: InstallationMode

  public init(
    bootMeasurement: Measurement256, nonce: [UInt8], identityCertificate: [UInt8],
    quote: [UInt8], mode: InstallationMode
  ) {
    self.bootMeasurement = bootMeasurement
    self.nonce = nonce
    self.identityCertificate = identityCertificate
    self.quote = quote
    self.mode = mode
  }
}

public func validAttestation(
  _ statement: AttestationStatement,
  expectedNonce: [UInt8],
  trustedMeasurements: AttestationMeasurementCatalog,
  certifiedReleaseRoot: Bool,
  enrolledUserRoot: Bool,
  measuredDeveloperMode: Bool,
  measuredDebugImage: Bool,
  quoteValid: (AttestationStatement) -> Bool,
  identityChainValid: ([UInt8]) -> Bool
) -> Bool {
  guard !statement.nonce.isEmpty, statement.nonce == expectedNonce,
    trustedMeasurements.contains(statement.bootMeasurement),
    !statement.identityCertificate.isEmpty, !statement.quote.isEmpty,
    statement.mode.developerMode == measuredDeveloperMode,
    statement.mode.debugImage == measuredDebugImage
  else { return false }
  switch statement.mode.kind {
  case .certified:
    guard certifiedReleaseRoot else { return false }
  case .standard:
    guard enrolledUserRoot else { return false }
  }
  return identityChainValid(statement.identityCertificate) && quoteValid(statement)
}
