#if os(Linux)
  import Glibc
#else
  import Darwin
#endif
import Foundation
import TarwinBoot
import Testing

private struct CounterWireError: Error {}

private struct SoftwareCounterPort: TpmPort {
  let socket: FileHandle
  var bytes = [UInt8](repeating: 0, count: 4096)

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  mutating func submit(_ size: UInt64) -> UInt64 {
    func read(_ count: Int) throws -> Data {
      var result = Data()
      while result.count < count {
        var fd = pollfd(fd: socket.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&fd, 1, 5000) == 1,
          let next = try socket.read(upToCount: count - result.count), !next.isEmpty
        else { throw CounterWireError() }
        result.append(next)
      }
      return result
    }
    do {
      try socket.write(contentsOf: Data(bytes.prefix(Int(size))))
      let header = try read(10)
      let length = header[2..<6].reduce(0) { ($0 << 8) | Int($1) }
      guard (10...bytes.count).contains(length) else { throw CounterWireError() }
      let reply = try header + read(length - 10)
      bytes.replaceSubrange(0..<length, with: reply)
      return UInt64(length)
    } catch {
      Issue.record("Software TPM transport failed: \(error)")
      return 0
    }
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SWTPM_REPLAY"] == "1"))
func softwareTPMConfirmedCounterAdvancement() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer {
    do { try FileManager.default.removeItem(at: directory) }
    catch { Issue.record("Software TPM temporary state cleanup failed: \(error)") }
  }
  var sockets: [Int32] = [-1, -1]
  #if os(Linux)
    let socketType = Int32(SOCK_STREAM.rawValue)
  #else
    let socketType = SOCK_STREAM
  #endif
  guard socketpair(AF_UNIX, socketType, 0, &sockets) == 0 else { throw CounterWireError() }
  let client = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
  let child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = [
    "sh", "-c", "exec 3<&0; exec \"$@\"", "swtpm-counter-test",
    "swtpm", "socket", "--tpm2", "--tpmstate", "dir=" + directory.path,
    "--fd", "3", "--terminate", "--flags", "not-need-init,startup-clear",
  ]
  process.standardInput = child
  try process.run()
  defer {
    do { try client.close() }
    catch { Issue.record("Software TPM socket cleanup failed: \(error)") }
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
  }
  try child.close()

  var port = SoftwareCounterPort(socket: client)
  func be(_ value: UInt32) -> [UInt8] {
    [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
  }
  func command(_ sessions: Bool, _ code: UInt32, _ arguments: [UInt8]) throws -> [UInt8] {
    let message = [128, sessions ? UInt8(2) : UInt8(1)] + be(UInt32(10 + arguments.count))
      + be(code) + arguments
    for i in message.indices { port.bytes[i] = message[i] }
    let count = Int(port.submit(UInt64(message.count)))
    try #require(count >= 10 && port.bytes[6..<10].allSatisfy { $0 == 0 })
    return Array(port.bytes[..<count])
  }
  let platform = be(0x4000_000c), index = be(0x0180_f001)
  let passwordSession = be(9) + be(0x4000_0009) + [0, 0, 0, 0, 0]
  let publicArea = index + [0, 11] + be(0x4204_0011) + [0, 0, 0, 8]
  _ = try command(true, 0x12a, platform + passwordSession + [0, 0, 0, 14] + publicArea)
  _ = try command(true, 0x134, platform + index + passwordSession)
  let published = try command(false, 0x169, index)
  try #require(published.count == 62)
  let pinnedName = Array(published[30..<62])
  let emptyPassword: [UInt8] = []
  let advanced = pinnedName.withUnsafeBytes { name in
    emptyPassword.withUnsafeBytes { password in
      advanceTPMSecurityFloor(
        &port, index: 0x0180_f001, name: name, platformAuthorization: password,
        confirmedVersion: 3, incrementBudget: 2)
    }
  }
  #expect(advanced)
  #expect(port.bytes.allSatisfy { $0 == 0 })
  #expect(pinnedName.withUnsafeBytes {
    readTPMSecurityFloor(&port, index: 0x0180_f001, name: $0)
  } == 3)
  let wrongPassword: [UInt8] = [1]
  #expect(!pinnedName.withUnsafeBytes { name in
    wrongPassword.withUnsafeBytes { password in
      advanceTPMSecurityFloor(
        &port, index: 0x0180_f001, name: name, platformAuthorization: password,
        confirmedVersion: 4, incrementBudget: 1)
    }
  })
  #expect(port.bytes.allSatisfy { $0 == 0 })
  #expect(pinnedName.withUnsafeBytes {
    readTPMSecurityFloor(&port, index: 0x0180_f001, name: $0)
  } == 3)
}
