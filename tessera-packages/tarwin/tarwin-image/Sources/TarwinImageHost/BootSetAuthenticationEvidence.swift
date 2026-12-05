import Foundation
import Tarboot
import TarwinImageLink

// Independent trust evidence for detached boot-set authentication, loaded at
// the hosted file boundary. The archive itself is deliberately not part of
// this object: artifact tools stream it through a bounded ByteSource, while
// the envelope, root certificates and revocation member are small policy
// inputs release automation already carries as files.

/// The detached signature and installation trust inputs needed to authenticate
/// one boot-set archive. Root certificates are independent enrollment evidence;
/// bytes carried by the archive or its images never enroll themselves.
public struct BootSetArchiveAuthenticationEvidence: Equatable {
  public var envelope: [UInt8]
  public var revocations: [UInt8]
  public var at: Int64
  public var enrolledRoots: [BootSetEnrolledRoot]

  public init(
    envelope: [UInt8], revocations: [UInt8], at: Int64,
    enrolledRoots: [BootSetEnrolledRoot]
  ) {
    self.envelope = envelope
    self.revocations = revocations
    self.at = at
    self.enrolledRoots = enrolledRoots
  }
}

/// Why independent boot-set authentication evidence cannot be loaded.
public enum BootSetArchiveAuthenticationEvidenceRejection: Error, Equatable, Sendable {
  /// A required evidence file does not exist, cannot be read or is empty.
  case unreadableFile(String)
  /// `--signature` was requested without the canonical TRV1 member.
  case missingRevocations
  /// `--signature` was requested without a representable trusted Unix instant.
  case invalidAuthenticationTime
  /// `--signature` was requested without any independently enrolled root.
  case noEnrolledRoots
  /// An enrolled-root argument is not exactly `<class>=<der-file>`.
  case malformedEnrolledRoot
  /// An enrolled-root argument names a signer class outside the boot trust-store
  /// namespace.
  case unknownEnrolledRootClass(String)
}

private func authenticationEvidenceFile(_ path: String) throws(BootSetArchiveAuthenticationEvidenceRejection)
  -> [UInt8]
{
  guard let contents = FileManager.default.contents(atPath: path), !contents.isEmpty else {
    throw .unreadableFile(path)
  }
  return [UInt8](contents)
}

private func bootSignerClass(named name: String) -> BootSignerClass? {
  switch name {
  case "release": return .tesseraRelease
  case "device": return .device
  case "developer": return .developer
  case "user-platform": return .userPlatform
  default: return nil
  }
}

/// Load the complete independent evidence set a `--signature` authentication
/// boundary needs. All four kinds are required together: omitting revocations,
/// a trusted instant or enrolled roots is never an unsigned or self-enrolling
/// fallback. Enrolled-root arguments use the verifier command's exact
/// `<class>=<der-file>` shape with classes `release`, `device`, `developer`
/// and `user-platform`.
public func loadBootSetArchiveAuthenticationEvidence(
  signaturePath: String, revocationsPath: String?, authenticationTimeText: String?,
  enrolledRootArguments: [String]
) throws(BootSetArchiveAuthenticationEvidenceRejection) -> BootSetArchiveAuthenticationEvidence {
  guard let revocationsPath, !revocationsPath.isEmpty else { throw .missingRevocations }
  guard let authenticationTimeText, let authenticationTime = Int64(authenticationTimeText) else {
    throw .invalidAuthenticationTime
  }
  guard !enrolledRootArguments.isEmpty else { throw .noEnrolledRoots }

  var enrolledRoots: [BootSetEnrolledRoot] = []
  enrolledRoots.reserveCapacity(enrolledRootArguments.count)
  for argument in enrolledRootArguments {
    guard let equals = argument.firstIndex(of: "=") else { throw .malformedEnrolledRoot }
    let className = String(argument[..<equals])
    let path = String(argument[argument.index(after: equals)...])
    guard !className.isEmpty, !path.isEmpty else { throw .malformedEnrolledRoot }
    guard let signerClass = bootSignerClass(named: className) else {
      throw .unknownEnrolledRootClass(className)
    }
    enrolledRoots.append(
      BootSetEnrolledRoot(
        certificate: try authenticationEvidenceFile(path), signerClass: signerClass))
  }

  return BootSetArchiveAuthenticationEvidence(
    envelope: try authenticationEvidenceFile(signaturePath),
    revocations: try authenticationEvidenceFile(revocationsPath),
    at: authenticationTime,
    enrolledRoots: enrolledRoots)
}
