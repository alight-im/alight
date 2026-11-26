#if os(macOS)
import Darwin
#else
import Glibc
#endif
import Foundation
import TRFS
import TarwinBoot
import XCTest

@testable import TRFSHosted

private enum SoftwareTPMError: Error {
  case toolMissing, setupFailed, connectFailed
}

private func executableOnPath(_ name: String) -> String? {
  for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
    let path = directory + "/" + name
    if FileManager.default.isExecutableFile(atPath: path) { return path }
  }
  return nil
}

private func runToCompletion(_ executable: String, _ arguments: [String]) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  try process.run()
  process.waitUntilExit()
  guard process.terminationReason == .exit, process.terminationStatus == 0 else {
    throw SoftwareTPMError.setupFailed
  }
}

private func connectUnixSocket(path: String) -> Int32? {
  #if os(Linux)
  let streamType = Int32(SOCK_STREAM.rawValue)
  #else
  let streamType = SOCK_STREAM
  #endif
  for _ in 0..<200 {
    let descriptor = socket(AF_UNIX, streamType, 0)
    guard descriptor >= 0 else { return nil }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    #if os(macOS)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    #endif
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard bytes.count < capacity else {
      close(descriptor)
      return nil
    }
    withUnsafeMutableBytes(of: &address.sun_path) { sunPath in
      for index in bytes.indices { sunPath[index] = bytes[index] }
      sunPath[bytes.count] = 0
    }
    let connected = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    if connected == 0 { return descriptor }
    close(descriptor)
    usleep(10_000)
  }
  return nil
}

private struct SoftwareTPMPort: TpmPort {
  let descriptor: Int32
  var bytes = [UInt8](repeating: 0, count: 4096)

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  mutating func submit(_ size: UInt64) -> UInt64 {
    guard size >= 10, size <= bytes.count else { return 0 }
    var sent = 0
    while sent < Int(size) {
      let written = bytes.withUnsafeBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return -1 }
        #if os(Linux)
        return Glibc.send(descriptor, base.advanced(by: sent), Int(size) - sent, Int32(MSG_NOSIGNAL))
        #else
        return Darwin.send(descriptor, base.advanced(by: sent), Int(size) - sent, 0)
        #endif
      }
      if written < 0 && errno == EINTR { continue }
      guard written > 0 else { return 0 }
      sent += written
    }

    var received = [UInt8](repeating: 0, count: bytes.count)
    func receive(_ start: Int, _ end: Int) -> Bool {
      var offset = start
      while offset < end {
        var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pollDescriptor, 1, 5000)
        if ready < 0 && errno == EINTR { continue }
        guard ready == 1 else { return false }
        let count = received.withUnsafeMutableBytes { buffer -> Int in
          guard let base = buffer.baseAddress else { return -1 }
          #if os(Linux)
          return Glibc.read(descriptor, base.advanced(by: offset), end - offset)
          #else
          return Darwin.read(descriptor, base.advanced(by: offset), end - offset)
          #endif
        }
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { return false }
        offset += count
      }
      return true
    }
    guard receive(0, 10) else { return 0 }
    let length = received[2..<6].reduce(0) { ($0 << 8) | Int($1) }
    guard (10...bytes.count).contains(length), receive(10, length) else { return 0 }
    bytes.replaceSubrange(0..<length, with: received[0..<length])
    return UInt64(length)
  }
}

private final class SoftwareTPMMeasurement {
  let directory: String
  let process: Process
  let descriptor: Int32
  var port: SoftwareTPMPort
  var state: MeasurementLog
  var log: [UInt8]
  var measured = 0
  private let expectedRoot: [UInt8]

  private init(
    directory: String, process: Process, descriptor: Int32, expectedRoot: [UInt8]
  ) {
    self.directory = directory
    self.process = process
    self.descriptor = descriptor
    self.port = SoftwareTPMPort(descriptor: descriptor)
    self.expectedRoot = expectedRoot
    var initial = [UInt8](repeating: 0, count: 32)
    initial[4] = 3
    // The first TCG record is the legacy Spec ID Event03 record. Its digest
    // list advertises exactly one SHA-256 bank, as the q35 profile requires.
    let specification = Array("Spec ID Event03".utf8) + [0]
      + [0, 0, 0, 0, 0, 2, 0, 2]
      + [1, 0, 0, 0, 11, 0, 32, 0, 0]
    initial[28] = UInt8(specification.count)
    initial += specification
    self.state = MeasurementLog(used: UInt64(initial.count), stopped: false)
    self.log = initial + [UInt8](repeating: 0, count: 512)
  }

  static func start(expectedRoot: [UInt8]) throws -> SoftwareTPMMeasurement {
    guard expectedRoot.count == 32,
      let setup = executableOnPath("swtpm_setup"),
      let swtpm = executableOnPath("swtpm")
    else { throw SoftwareTPMError.toolMissing }
    let directory = tempDir()
    let process = Process()
    do {
      try runToCompletion(setup, [
        "--tpm2", "--tpmstate", directory, "--pcr-banks", "sha256",
      ])
      process.executableURL = URL(fileURLWithPath: swtpm)
      process.arguments = [
        "socket", "--tpm2", "--tpmstate", "dir=" + directory,
        "--server", "type=unixio,path=" + directory + "/socket",
        "--flags", "not-need-init,startup-clear",
      ]
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
    } catch {
      removeTree(directory)
      throw error
    }
    guard let descriptor = connectUnixSocket(path: directory + "/socket") else {
      if process.isRunning { process.terminate() }
      process.waitUntilExit()
      removeTree(directory)
      throw SoftwareTPMError.connectFailed
    }
    return SoftwareTPMMeasurement(
      directory: directory, process: process, descriptor: descriptor, expectedRoot: expectedRoot)
  }

  func shutdown() {
    close(descriptor)
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
    removeTree(directory)
  }

  private static func inlineDigest(_ digest: TrfsDigest) -> InlineArray<32, UInt8>? {
    var encoded = [UInt8](repeating: 0, count: 32)
    guard encoded.withUnsafeMutableBytes({ digest.encode(into: $0) }) else { return nil }
    var result = InlineArray<32, UInt8>(repeating: 0)
    for index in 0..<32 { result[index] = encoded[index] }
    return result
  }

  private static func inlineBytes(_ bytes: [UInt8]) -> InlineArray<32, UInt8>? {
    guard bytes.count == 32 else { return nil }
    var result = InlineArray<32, UInt8>(repeating: 0)
    for index in 0..<32 { result[index] = bytes[index] }
    return result
  }

  func measure(_ digest: TrfsDigest) -> Bool {
    measured += 1
    guard let expected = Self.inlineBytes(expectedRoot),
      let observed = Self.inlineDigest(digest)
    else { return false }
    let initial = InlineArray<32, UInt8>(repeating: 0)
    return log.withUnsafeMutableBytes { bytes in
      measureSystemSnapshotRoot(
        expected: expected, observed: observed, initialPCR: initial, port: &port,
        state: &state, log: bytes, label: "system.trfs.root")
    }
  }

  var publishedLog: [UInt8] { Array(log.prefix(Int(state.used))) }
}

final class MeasuredSystemTests: XCTestCase {
  var directory = ""
  override func setUp() { directory = tempDir() }
  override func tearDown() { removeTree(directory) }

  func testSystemMountExtendsOnlyTheVerifiedRootIntoSoftwareTPMPCR11() throws {
    guard executableOnPath("swtpm") != nil, executableOnPath("swtpm_setup") != nil else {
      throw XCTSkip("software TPM tools are not installed")
    }
    let path = directory + "/system.trfs"
    var head: TrfsDigest?
    do {
      let disk = try HostedTrfsDisk.openData(path: path, blocks: 64)
      let file = try XCTUnwrap(
        disk.withVolume { $0.create(1, name: Array("init".utf8), kind: .file) })
      let payload = Array("measured system image".utf8)
      XCTAssertTrue(disk.withVolume { volume in
        payload.withUnsafeBytes { volume.writePage(file, index: 0, bytes: $0) }
      })
      head = disk.withVolume { $0.snapshot?.digest }
    }
    let root = try XCTUnwrap(head)
    var raw = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(raw.withUnsafeMutableBytes { root.encode(into: $0) })

    let tpm = try SoftwareTPMMeasurement.start(expectedRoot: raw)
    defer { tpm.shutdown() }
    let mounted = try raw.withUnsafeBytes { bytes in
      try HostedTrfsDisk.openSystem(path: path, bootSetRoot: bytes) { tpm.measure($0) }
    }
    XCTAssertNotNil(mounted.withVolume { $0.snapshot })
    XCTAssertEqual(tpm.measured, 1)
    withExtendedLifetime(mounted) {}

    var wrong = raw
    wrong[0] ^= 1
    XCTAssertThrowsError(try wrong.withUnsafeBytes { bytes in
      try HostedTrfsDisk.openSystem(path: path, bootSetRoot: bytes) { tpm.measure($0) }
    })
    XCTAssertEqual(tpm.measured, 1, "a mismatching pin must reach neither the TPM nor the log")

    let published = tpm.publishedLog
    var replayed: InlineArray<32, UInt8>?
    try published.withUnsafeBytes { bytes in
      let format = try XCTUnwrap(EventLogFormat(bytes))
      let event = try XCTUnwrap(format.event(bytes, at: format.firstEvent))
      XCTAssertEqual(event.payload.upperBound, bytes.count)
      XCTAssertEqual(event.pcr, 11)
      XCTAssertEqual(event.type, 13)
      XCTAssertEqual(Array(bytes[event.sha256..<(event.sha256 + 32)]), raw)
      XCTAssertEqual(Array(bytes[event.payload]), Array("system.trfs.root".utf8))
      replayed = try XCTUnwrap(
        replayMeasuredPCR(bytes, index: 11, initial: InlineArray<32, UInt8>(repeating: 0)))
    }
    XCTAssertTrue(matchesBootPCR(&tpm.port, index: 11, expected: try XCTUnwrap(replayed)))
  }
}
