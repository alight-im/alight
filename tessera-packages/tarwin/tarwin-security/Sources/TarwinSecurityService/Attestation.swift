/// The verifier's known-measurement index. Construction canonicalizes the
/// train input once; lookup is binary search, so verifying an attestation does
/// not become slower to answer as train history accumulates measurements.
import TarwinSecurity

public struct AttestationMeasurementCatalog {
  private let sortedMeasurements: [BootMeasurements]

  public init?(_ measurements: [BootMeasurements]) {
    let sorted = measurements.sorted()
    if sorted.count > 1 {
      for index in 1..<sorted.count where sorted[index - 1] == sorted[index] {
        return nil
      }
    }
    sortedMeasurements = sorted
  }

  public func contains(_ measurement: BootMeasurements) -> Bool {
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
  public let bootMeasurements: BootMeasurements
  public let nonce: [UInt8]
  public let identityCertificate: [UInt8]
  public let quote: [UInt8]
  public let mode: InstallationMode

  public init(
    bootMeasurements: BootMeasurements, nonce: [UInt8], identityCertificate: [UInt8],
    quote: [UInt8], mode: InstallationMode
  ) {
    self.bootMeasurements = bootMeasurements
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
    trustedMeasurements.contains(statement.bootMeasurements),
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
