// Client-side error values and POSIX error wrapping shared by the public
// client framework. These lived in LocalStore while every client API was one
// module; the architectural split keeps them with the wire client because
// ClientConfig and ClientApi expose them.

import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// A client-side failure. Rust's `anyhow::Error`: a message, optionally with
/// the error it adds context to (`with_context`).
public struct ClientError: Error, Sendable, CustomStringConvertible {
  /// What went wrong, or what was being attempted.
  public var message: String
  /// The error this one wraps, as text — `anyhow`'s `{source}`.
  public var underlying: String?
  /// The server's HTTP status, when the server refused a request.
  public var httpStatus: Int?

  public init(_ message: String, httpStatus: Int? = nil) {
    self.message = message
    self.underlying = nil
    self.httpStatus = httpStatus
  }

  /// Whether the server answered 404: the thing asked for is not there.
  public var isNotFound: Bool { httpStatus == 404 }

  /// `format!("{context}")` over `error` — Rust `.with_context(...)`.
  public init(_ message: String, underlying error: any Error) {
    self.message = message
    self.underlying = String(describing: error)
  }

  public var description: String {
    guard let underlying else { return message }
    return "\(message): \(underlying)"
  }
}

/// The result of `errno` after a failed POSIX call, as an error.
public func posixFailure(_ message: String, path: URL) -> ClientError {
  let detail = String(cString: strerror(errno))
  return ClientError("\(message) \(path.path(percentEncoded: false))", underlying: ClientError(detail))
}

/// The same failure for a path already held as a string, avoiding a fresh
/// file URL (whose construction can itself stat the path).
public func posixFailure(_ message: String, path: String) -> ClientError {
  let detail = String(cString: strerror(errno))
  return ClientError("\(message) \(path)", underlying: ClientError(detail))
}
