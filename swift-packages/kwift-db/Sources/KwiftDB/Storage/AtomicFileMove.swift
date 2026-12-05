import Foundation

#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Bionic)
import Bionic
#elseif canImport(WASILibc)
import WASILibc
#endif

/// Installs a completely written and synchronized file in one directory with
/// one rename. Replacing through a sequence of copies or unlinked intermediate
/// names can expose a missing or partial destination across a crash; a rename
/// inside one file system is the storage engine's atomic installation point.
internal enum AtomicFileMove {
  /// Moves `source` over `destination`, replacing an existing destination.
  ///
  /// The caller keeps both names in one directory, so the move cannot become a
  /// cross-device copy. The containing directory still has to be synchronized
  /// after this call to make the installation durable.
  static func move(source: URL, to destination: URL) throws {
    #if os(Windows)
    var moved = false
    var invalidPath = false
    var moveError: DWORD = 0
    source.withUnsafeFileSystemRepresentation { sourcePath in
      guard let sourcePath else {
        invalidPath = true
        return
      }
      destination.withUnsafeFileSystemRepresentation { destinationPath in
        guard let destinationPath else {
          invalidPath = true
          return
        }
        let result = String(cString: sourcePath).withCString(encodedAs: UTF16.self) { wideSource in
          String(cString: destinationPath).withCString(encodedAs: UTF16.self) { wideDestination in
            MoveFileExW(wideSource, wideDestination, DWORD(MOVEFILE_REPLACE_EXISTING))
          }
        }
        if result {
          moved = true
        } else {
          moveError = GetLastError()
        }
      }
    }
    guard !invalidPath else {
      throw KwiftDBError.io("could not install \(source.path) at \(destination.path): the path is not representable")
    }
    guard moved else {
      throw KwiftDBError.io("could not install \(source.path) at \(destination.path): error \(moveError)")
    }
    #else
    var moved = false
    var invalidPath = false
    var moveError: Int32 = 0
    source.withUnsafeFileSystemRepresentation { sourcePath in
      guard let sourcePath else {
        invalidPath = true
        return
      }
      destination.withUnsafeFileSystemRepresentation { destinationPath in
        guard let destinationPath else {
          invalidPath = true
          return
        }
        if systemRename(sourcePath, destinationPath) == 0 {
          moved = true
        } else {
          moveError = errno
        }
      }
    }
    guard !invalidPath else {
      throw KwiftDBError.io("could not install \(source.path) at \(destination.path): the path is not representable")
    }
    guard moved else {
      throw KwiftDBError.io(
        "could not install \(source.path) at \(destination.path): \(errorDescription(moveError))")
    }
    #endif
  }

  #if !os(Windows)
  private static func systemRename(_ source: UnsafePointer<CChar>, _ destination: UnsafePointer<CChar>) -> Int32 {
    #if canImport(Darwin)
    Darwin.rename(source, destination)
    #elseif canImport(Glibc)
    Glibc.rename(source, destination)
    #elseif canImport(Musl)
    Musl.rename(source, destination)
    #elseif canImport(Bionic)
    Bionic.rename(source, destination)
    #elseif canImport(WASILibc)
    WASILibc.rename(source, destination)
    #endif
  }

  private static func errorDescription(_ code: Int32) -> String {
    #if canImport(Darwin)
    String(cString: Darwin.strerror(code))
    #elseif canImport(Glibc)
    String(cString: Glibc.strerror(code))
    #elseif canImport(Musl)
    String(cString: Musl.strerror(code))
    #elseif canImport(Bionic)
    String(cString: Bionic.strerror(code))
    #elseif canImport(WASILibc)
    String(cString: WASILibc.strerror(code))
    #endif
  }
  #endif
}
