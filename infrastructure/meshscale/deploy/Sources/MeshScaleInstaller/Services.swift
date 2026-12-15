import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Runs the host service manager directly with separate arguments. Never
/// inherits a caller's search path, pager, authentication or shell settings.
struct Services {
  let invoke: @Sendable (String, [String]) throws -> Bool

  static let system = Services { name, arguments in
    let paths = ["/usr/bin/\(name)", "/bin/\(name)"]
    guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
      throw Failure("Cannot locate \(name).")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.environment = ["PATH": "/usr/bin:/bin", "SYSTEMD_PAGER": ""]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    if arguments.first == "print" { process.standardError = FileHandle.nullDevice }
    try process.run()
    process.waitUntilExit()
    guard process.terminationReason == .exit else { throw Failure("\(name) interrupted.") }
    return process.terminationStatus == 0
  }

  private func require(_ name: String, _ arguments: [String]) throws {
    guard try invoke(name, arguments) else { throw Failure("\(name) \(arguments.joined(separator: " ")) failed.") }
  }

  func startServer() throws {
    try require("systemctl", ["daemon-reload"])
    for service in Service.allCases {
      try require("systemctl", ["enable", service.name])
      try require("systemctl", ["restart", service.name])
      try require("systemctl", ["is-active", "--quiet", service.name])
    }
  }

  func startClient() throws {
    let service = "system/\(Plan.daemonLabel)"
    if try invoke("launchctl", ["print", service]) {
      try require("launchctl", ["bootout", service])
    }
    try require("launchctl", ["bootstrap", "system", "/\(Plan.daemonFile)"])
  }

  #if os(macOS)
  private func acceptingConnections(at path: String) throws -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure("Cannot create the readiness probe.") }
    defer { close(fd) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let encoded = path.utf8CString
    guard encoded.count <= MemoryLayout.size(ofValue: address.sun_path),
          fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure("Invalid socket probe.") }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: encoded.map(UInt8.init(bitPattern:))) }
    return withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
      }
    }
  }

  func checkClient(group: gid_t) throws {
    var info = stat()
    let socket = "/var/run/meshscaled.sock"
    for _ in 0..<50 {
      if lstat(socket, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == 0,
         info.st_gid == group, info.st_mode & 0o777 == 0o660,
         try acceptingConnections(at: socket),
         try invoke("launchctl", ["print", "system/\(Plan.daemonLabel)"]) { return }
      Thread.sleep(forTimeInterval: 0.2)
    }
    throw Failure("The protected daemon socket did not become ready.")
  }
  #endif
}
