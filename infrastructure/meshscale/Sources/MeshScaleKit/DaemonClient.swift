import Foundation
import MeshScaleCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Talks to a running `meshscaled` over its unix-domain socket.
/// POSIX sockets keep this Foundation-only; Windows gets the same
/// protocol over a named pipe when the port lands.
public struct DaemonClient: Sendable {
  public var socketPath: String

  public init(socketPath: String = DaemonProtocol.defaultSocketPath) {
    self.socketPath = socketPath
  }

  /// Sends one request and reads one newline-terminated JSON reply.
  public func send(_ request: DaemonProtocol.DaemonRequest) async throws -> DaemonProtocol.DaemonResponse {
    #if os(Windows)
    throw MeshScaleError.tunnelUnavailable("daemon IPC over named pipes not ported yet")
    #else
    return try await Task.detached {
      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else {
        throw MeshScaleError.tunnelUnavailable("socket: \(String(cString: strerror(errno)))")
      }
      defer { close(fd) }

      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      let path = self.socketPath
      guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
        throw MeshScaleError.malformed("socket path too long: \(path)")
      }
      _ = withUnsafeMutablePointer(to: &address.sun_path) { sunPath in
        path.withCString { cString in
          strcpy(UnsafeMutableRawPointer(sunPath).assumingMemoryBound(to: CChar.self), cString)
        }
      }
      let length = socklen_t(MemoryLayout<sockaddr_un>.size)
      let result = withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
          connect(fd, sockaddrPtr, length)
        }
      }
      guard result == 0 else {
        throw MeshScaleError.tunnelUnavailable(
          "meshscaled is not running (\(String(cString: strerror(errno))))")
      }

      var out = try JSONEncoder().encode(request)
      out.append(0x0A)
      let written = out.withUnsafeBytes { ptr in
        write(fd, ptr.baseAddress, ptr.count)
      }
      guard written == out.count else {
        throw MeshScaleError.tunnelUnavailable("short write to daemon socket")
      }

      var reply = Data()
      var chunk = [UInt8](repeating: 0, count: 65536)
      while !reply.contains(0x0A) {
        let count = chunk.withUnsafeMutableBytes { ptr in
          read(fd, ptr.baseAddress, ptr.count)
        }
        guard count > 0 else {
          throw MeshScaleError.tunnelUnavailable("daemon closed the socket")
        }
        reply.append(contentsOf: chunk[0..<count])
      }
      let line = reply.split(separator: 0x0A).first.map(Data.init) ?? reply
      do {
        return try JSONDecoder().decode(DaemonProtocol.DaemonResponse.self, from: line)
      } catch {
        throw MeshScaleError.malformed("bad daemon reply: \(error)")
      }
    }.value
    #endif
  }
}
