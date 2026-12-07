import CairnAPIExternalFramework
import Foundation
import KwiftLog

/// A failure the app shows: what it was doing and what went wrong, in the
/// failing error's own words.
public struct CairnProblem: Error, Sendable, Hashable, CustomStringConvertible {
  /// What the app was doing, such as "load the requests".
  public var operation: String
  /// The error's own text.
  public var detail: String
  /// The server refused the token: the person has to sign in again.
  public var isSignInRefused: Bool
  /// The work was cancelled (a screen closed, a newer load replaced it).
  public var isCancellation: Bool

  public init(operation: String, detail: String, isSignInRefused: Bool = false, isCancellation: Bool = false) {
    self.operation = operation
    self.detail = detail
    self.isSignInRefused = isSignInRefused
    self.isCancellation = isCancellation
  }

  /// The problem `error` made of `operation`, logged with the error as it
  /// is. Every failure the app catches goes through here.
  public init(_ operation: String, _ error: any Error) {
    self.operation = operation
    switch error {
    case is CancellationError:
      detail = "cancelled"
      isSignInRefused = false
      isCancellation = true
      #log(.debug, "cancelled: \(operation)", in: "cairn.mobile")
      return
    case let error as ClientError:
      detail = error.description
      isSignInRefused = error.httpStatus == 401
    case let error as URLError where error.code == .cancelled:
      detail = "cancelled"
      isSignInRefused = false
      isCancellation = true
      #log(.debug, "cancelled: \(operation)", in: "cairn.mobile")
      return
    default:
      detail = String(describing: error)
      isSignInRefused = false
    }
    isCancellation = false
    #log(.error, "could not \(operation)", in: "cairn.mobile") {
      "error" => error
    }
  }

  /// One line for a banner: "Couldn't load the requests: …".
  public var summary: String { "Couldn’t \(operation): \(detail)" }

  public var description: String { summary }
}
