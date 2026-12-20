import Foundation
import KwiftLog
import MeshScaleCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Ownership of the daemon's control socket path.
///
/// A unix socket's file outlives the process that bound it: a daemon killed,
/// crashed or stopped before it removed the file leaves it behind, and every
/// later `bind` on the path fails with "address in use". The path is
/// therefore claimed, not assumed: a file nothing answers on is a leftover
/// and is removed; a socket a live daemon still serves is never taken over.
enum IPCSocketPath {
  /// What ``claim(_:)`` found at the path.
  enum Claim: Equatable {
    /// Nothing was there.
    case free
    /// A socket nothing answered on was there; it is gone now.
    case reclaimedStale
  }

  /// Makes `path` ready to bind: removes a stale socket file, and refuses
  /// when the path is not a socket or a live daemon still answers on it.
  static func claim(_ path: String) throws -> Claim {
    let manager = FileManager.default
    let type: FileAttributeType
    do {
      guard let found = try manager.attributesOfItem(atPath: path)[.type] as? FileAttributeType else {
        throw MeshScaleError.unavailable("cannot read the type of \(path)")
      }
      type = found
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return .free
    }
    guard type == .typeSocket else {
      throw MeshScaleError.conflict("\(path) exists and is not a socket")
    }
    if try answers(path) {
      throw MeshScaleError.conflict("another daemon already serves \(path)")
    }
    do {
      try manager.removeItem(atPath: path)
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
      // Gone between the probe and the removal: the path is free either way.
    }
    #log(.notice, "removed a stale ipc socket left by an earlier run", in: "meshscale.agent") {
      "path" => path
    }
    return .reclaimedStale
  }

  /// Removes the socket file this process bound, when it stops serving.
  static func release(_ path: String) {
    do {
      try FileManager.default.removeItem(atPath: path)
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
      // Already gone.
    } catch {
      #log(.warning, "cannot remove the ipc socket", in: "meshscale.agent") {
        "path" => path
        "error" => "\(error)"
      }
    }
  }

  /// Whether a process accepts connections on the unix socket at `path`.
  /// Refused (or vanished) means stale; any other failure is an error, so
  /// a socket that cannot be judged is never removed.
  static func answers(_ path: String) throws -> Bool {
    #if os(Windows)
    return false
    #else
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard bytes.count < capacity else {
      throw MeshScaleError.malformed("socket path \(path) is longer than \(capacity - 1) bytes")
    }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      raw.copyBytes(from: bytes)
      raw[bytes.count] = 0
    }
    #if canImport(Glibc)
    let descriptor = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #else
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    #endif
    guard descriptor >= 0 else {
      throw MeshScaleError.unavailable("cannot open a socket to probe \(path): errno \(errno)")
    }
    defer { close(descriptor) }
    let result = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    if result == 0 { return true }
    let failure = errno
    if failure == ECONNREFUSED || failure == ENOENT { return false }
    throw MeshScaleError.unavailable("cannot probe \(path): errno \(failure)")
    #endif
  }
}
