//! A file system call that failed with a known POSIX error: the front ends
//! (FSKit, FUSE) hand `code` to the kernel as it is, rather than
//! recovering it from the message.

import CairnAPIExternalFramework
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// A failed file system operation and the `errno` it failed with.
public struct FileSystemFailure: Error, Sendable, Equatable, CustomStringConvertible {
  /// The POSIX error code the kernel should see.
  public var code: Int32
  /// What was being done, and to which file.
  public var message: String

  public init(_ code: Int32, _ message: String) {
    self.code = code
    self.message = message
  }

  /// The current `errno`, for `what` failing on `path`.
  static func current(_ what: String, path: String) -> FileSystemFailure {
    let code = errno
    return FileSystemFailure(code, "\(what) \(path): \(String(cString: strerror(code)))")
  }

  public var description: String { message }
}
