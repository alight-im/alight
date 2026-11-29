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
  var commands: [UInt32] = []

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  mutating func submit(_ size: UInt64) -> UInt64 {
    guard size >= 10, size <= bytes.count else {
      Issue.record("Software TPM command length is invalid")
      return 0
    }
    commands.append(bytes[6..<10].reduce(0) { ($0 << 8) | UInt32($1) })
    let descriptor = socket.fileDescriptor
    var sent = 0
    while sent < Int(size) {
      let n = bytes.withUnsafeBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return -1 }
        #if os(Linux)
          return Glibc.send(descriptor, base.advanced(by: sent), Int(size) - sent, Int32(MSG_NOSIGNAL))
        #else
          return Darwin.send(descriptor, base.advanced(by: sent), Int(size) - sent, 0)
        #endif
      }
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else {
        Issue.record("Software TPM write failed: errno \(errno)")
        return 0
      }
      sent += n
    }
    var reply = [UInt8](repeating: 0, count: bytes.count)
    func receive(_ start: Int, _ end: Int) -> Bool {
      var offset = start
      while offset < end {
        var fd = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let ready = poll(&fd, 1, 5000)
        if ready < 0 && errno == EINTR { continue }
        guard ready == 1 else {
          Issue.record("Software TPM response timed out or poll failed: errno \(errno)")
          return false
        }
        let n = reply.withUnsafeMutableBytes { buffer -> Int in
          guard let base = buffer.baseAddress else { return -1 }
          #if os(Linux)
            return Glibc.read(descriptor, base.advanced(by: offset), end - offset)
          #else
            return Darwin.read(descriptor, base.advanced(by: offset), end - offset)
          #endif
        }
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else {
          Issue.record("Software TPM read failed or closed: errno \(errno)")
          return false
        }
        offset += n
      }
      return true
    }
    guard receive(0, 10) else { return 0 }
    let length = reply[2..<6].reduce(0) { ($0 << 8) | Int($1) }
    guard (10...bytes.count).contains(length), receive(10, length) else {
      Issue.record("Software TPM response length is invalid or incomplete")
      return 0
    }
    bytes.replaceSubrange(0..<length, with: reply[0..<length])
    return UInt64(length)
  }
}

@available(macOS 26, *)
@Test(.enabled(if: ProcessInfo.processInfo.environment["SWTPM_REPLAY"] == "1"),
  arguments: [false, true])
func softwareTPMMeasuresEarlyProcess(includeSHA1: Bool) throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  let setup = Process()
  setup.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  setup.arguments = [
    "swtpm_setup", "--tpm2", "--tpmstate", directory.path, "--pcr-banks",
    includeSHA1 ? "sha1,sha256" : "sha256",
  ]
  try setup.run()
  setup.waitUntilExit()
  try #require(setup.terminationStatus == 0)
  var sockets: [Int32] = [-1, -1]
  #if os(Linux)
    let socketType = Int32(SOCK_STREAM.rawValue)
  #else
    let socketType = SOCK_STREAM
  #endif
  guard socketpair(AF_UNIX, socketType, 0, &sockets) == 0 else { throw CounterWireError() }
  let client = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: false)
  let child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = [
    "sh", "-c", "exec 3<&0; exec \"$@\"", "swtpm-process-test",
    "swtpm", "socket", "--tpm2", "--tpmstate", "dir=" + directory.path,
    "--fd", "3", "--terminate", "--flags", "not-need-init,startup-clear",
  ]
  process.standardInput = child
  var clientOpen = true
  var started = false
  defer {
    if clientOpen && close(sockets[0]) != 0 {
      Issue.record("Software TPM socket cleanup failed: errno \(errno)")
    }
    if started {
      if process.isRunning { process.terminate() }
      process.waitUntilExit()
    }
  }
  #if !os(Linux)
    var noSigPipe: Int32 = 1
    guard setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe,
      socklen_t(MemoryLayout<Int32>.size)) == 0 else { throw CounterWireError() }
  #endif
  try process.run()
  started = true
  try child.close()
  var port = SoftwareCounterPort(socket: client)
  let algorithms: [UInt8] = includeSHA1
    ? [2,0,0,0,4,0,20,0,11,0,32,0,0] : [1,0,0,0,11,0,32,0,0]
  let spec = Array("Spec ID Event03".utf8) + [0] + [0,0,0,0,0,2,0,2] + algorithms
  var log = [UInt8](repeating: 0, count: 32)
  log[4] = 3
  log[28] = UInt8(spec.count)
  log += spec
  var state = MeasurementLog(used: UInt64(log.count), stopped: false)
  log += [UInt8](repeating: 0, count: 256)
  let initial = InlineArray<32, UInt8>(repeating: 0)
  let image = [UInt8](repeating: 0x61, count: 3073)
  let expected = try #require(image.withUnsafeBytes { bytes in
    log.withUnsafeBytes {
      processMeasurementExpectation(
        image: bytes, log: .init(rebasing: $0[..<Int(state.used)]), initialPCR: initial)
    }
  })
  let measured = image.withUnsafeBytes { bytes in
    log.withUnsafeMutableBytes {
      measureEarlyProcess(bytes, expected: expected, port: &port, state: &state, log: $0, label: "init")
    }
  }
  if !measured {
    Issue.record("PCR 10 measurement failed; commands \(port.commands), response \(Array(port.bytes.prefix(64)))")
  }
  try #require(measured)
  #expect(!state.stopped)
  #expect(port.commands == [0x17e, 0x186, 0x15c, 0x15c, 0x15c, 0x185, 0x17e])
  let expectedDigest: [UInt8] = [
    0x44,0x51,0xd6,0xdf,0x3d,0x71,0x98,0x30,0x4e,0x40,0x26,0x88,0x41,0x40,0x9f,0xa4,
    0x1a,0xc1,0x58,0x22,0x21,0x39,0x9b,0xc9,0x27,0x5b,0x55,0x41,0xf0,0x99,0x1f,0x1e,
  ]
  try log.withUnsafeBytes { bytes in
    let prefix = UnsafeRawBufferPointer(rebasing: bytes[..<Int(state.used)])
    let format = try #require(EventLogFormat(prefix))
    let event = try #require(format.event(prefix, at: format.firstEvent))
    #expect(event.pcr == 10 && event.type == 13)
    if includeSHA1 {
      let sha1: [UInt8] = [
        0x30,0xc5,0x31,0x07,0x96,0x52,0x03,0x67,0xc0,0xa1,0x42,0x15,0xaa,0xc3,0x5a,0xa9,
        0x23,0xd6,0x1b,0xee,
      ]
      #expect(Array(prefix[format.firstEvent + 12..<format.firstEvent + 14]) == [4, 0])
      #expect(Array(prefix[format.firstEvent + 14..<format.firstEvent + 34]) == sha1)
    }
    #expect(Array(prefix[event.sha256..<event.sha256 + 32]) == expectedDigest)
    #expect(Array(prefix[event.payload]) == Array("init".utf8))
    let replay = try #require(replayMeasuredPCR(prefix, index: 10, initial: initial))
    #expect(matchesBootPCR(&port, index: 10, expected: replay))
  }
  if includeSHA1 {
    let command: [UInt8] = [128, 1, 0, 0, 0, 20, 0, 0, 1, 126, 0, 0, 0, 1, 0, 4, 3, 0, 4, 0]
    for i in command.indices { port.putByte(UInt64(i), value: command[i]) }
    try #require(port.submit(UInt64(command.count)) == 50)
    let selection: [UInt8] = [0,0,0,1,0,4,3,0,4,0,0,0,0,1,0,20]
    let pcr: [UInt8] = [
      0x49,0x3a,0xf0,0xbf,0x29,0xdd,0x02,0x69,0xb6,0x1f,0xd8,0x09,0x5d,0xd6,0x63,0xa7,
      0x9c,0x1b,0xd7,0x44,
    ]
    #expect(Array(port.bytes[14..<30]) == selection)
    #expect(Array(port.bytes[30..<50]) == pcr)
  }
  try client.close()
  clientOpen = false
  if process.isRunning { process.terminate() }
  process.waitUntilExit()
  started = false
  try FileManager.default.removeItem(at: directory)
}

@available(macOS 26, *)
@Test(.enabled(if: ProcessInfo.processInfo.environment["SWTPM_REPLAY"] == "1"))
func softwareTPMConfirmedCounterAdvancement() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  var sockets: [Int32] = [-1, -1]
  #if os(Linux)
    let socketType = Int32(SOCK_STREAM.rawValue)
  #else
    let socketType = SOCK_STREAM
  #endif
  guard socketpair(AF_UNIX, socketType, 0, &sockets) == 0 else { throw CounterWireError() }
  let client = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: false)
  let child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = [
    "sh", "-c", "exec 3<&0; exec \"$@\"", "swtpm-counter-test",
    "swtpm", "socket", "--tpm2", "--tpmstate", "dir=" + directory.path,
    "--fd", "3", "--terminate", "--flags", "not-need-init,startup-clear",
  ]
  process.standardInput = child
  var clientOpen = true
  var started = false
  defer {
    if clientOpen && close(sockets[0]) != 0 {
      Issue.record("Software TPM socket cleanup failed: errno \(errno)")
    }
    if started {
      if process.isRunning { process.terminate() }
      process.waitUntilExit()
    }
  }
  #if !os(Linux)
    var noSigPipe: Int32 = 1
    guard setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe,
      socklen_t(MemoryLayout<Int32>.size)) == 0 else { throw CounterWireError() }
  #endif
  try process.run()
  started = true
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
  let spec = Array("Spec ID Event03".utf8) + [0] + [0,0,0,0,0,2,0,2,1,0,0,0,11,0,32,0,0]
  var log = [UInt8](repeating: 0, count: 32)
  log[4] = 3
  log[28] = UInt8(spec.count)
  log += spec
  var state = MeasurementLog(used: UInt64(log.count), stopped: false)
  log += [UInt8](repeating: 0, count: 128)
  let initial = InlineArray<32, UInt8>(repeating: 0)
  let snapshot = InlineArray<32, UInt8>(repeating: 0x11)
  let reboot = Array("abc".utf8)
  let rebootDigest: InlineArray<32, UInt8> = [
    0xba,0x78,0x16,0xbf,0x8f,0x01,0xcf,0xea,0x41,0x41,0x40,0xde,0x5d,0xae,0x22,0x23,
    0xb0,0x03,0x61,0xa3,0x96,0x17,0x7a,0x9c,0xb4,0x10,0xff,0x61,0xf2,0x00,0x15,0xad,
  ]
  #expect(log.withUnsafeMutableBytes {
    measureSystemSnapshotRoot(expected: snapshot, observed: snapshot, initialPCR: initial,
      port: &port, state: &state, log: $0, label: "snapshot")
  })
  #expect(reboot.withUnsafeBytes { archive in
    log.withUnsafeMutableBytes {
      measureSoftRebootBootSet(archive: archive, initialPCR: initial,
        port: &port, state: &state, log: $0, label: "reboot")
    }
  })
  #expect(!state.stopped)
  let expectedPCR = extendSHA256PCR(previous: initial, event: rebootDigest)
  #expect(matchesBootPCR(&port, index: 12, expected: expectedPCR))
  log.withUnsafeBytes { bytes in
    let prefix = UnsafeRawBufferPointer(rebasing: bytes[..<Int(state.used)])
    let replay = replayMeasuredPCR(prefix, index: 12, initial: initial)
    #expect(replay != nil)
    if let replay { #expect(matchesBootPCR(&port, index: 12, expected: replay)) }
  }
  try client.close()
  clientOpen = false
  if process.isRunning { process.terminate() }
  process.waitUntilExit()
  try FileManager.default.removeItem(at: directory)
}
