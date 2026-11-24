#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Synchronization
import Testing

@testable import TVMM
@testable import TVMMLinux

private let kvmAvailable: Bool = KvmCallGate() != nil

/// A guest's console, with a thread that plays the host's part beside the
/// machine.
private final class Session: @unchecked Sendable {
  let toGuest: [Int32]
  let fromGuest: [Int32]
  private let seen = Mutex("")
  private var reader: HostThread?
  private var host: HostThread?

  init() throws {
    var to: [Int32] = [0, 0]
    var from: [Int32] = [0, 0]
    guard pipe(&to) == 0, pipe(&from) == 0 else { throw LinuxGuestError.host }
    toGuest = to
    fromGuest = from
    let output = from[0]
    let thread = HostThread { [self] in
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        let text = String(decoding: buffer[..<count], as: UTF8.self)
        seen.withLock { $0 += text }
      }
    }
    guard let thread else { throw LinuxGuestError.host }
    reader = thread
  }

  var text: String { seen.withLock { $0 } }

  func type(_ line: String) {
    let bytes = Array((line + "\n").utf8)
    _ = write(toGuest[1], bytes, bytes.count)
  }

  /// The rest of the guest's first line that starts with `marker`, up to
  /// its closing colon, once it is there: a minute and a half at most.
  func line(_ marker: String) -> String? {
    for _ in 0..<900 {
      for line in text.split(whereSeparator: \.isNewline)
      where line.hasPrefix(marker) && line.hasSuffix(":") {
        return String(line.dropFirst(marker.count).dropLast())
      }
      usleep(100_000)
    }
    return nil
  }

  func play(_ part: @escaping @Sendable () -> Void) throws {
    guard let thread = HostThread(part) else { throw LinuxGuestError.host }
    host = thread
  }

  func finish() {
    host?.join()
    close(fromGuest[1])
    reader?.join()
    for descriptor in [fromGuest[0], toGuest[0], toGuest[1]] { close(descriptor) }
  }
}

private final class Problems: Sendable {
  private let held = Mutex<[String]>([])
  func fail(_ what: String) { held.withLock { $0.append(what) } }
  var all: [String] { held.withLock { $0 } }
}

private func unixAddress(_ path: String) -> sockaddr_un {
  var name = sockaddr_un()
  name.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutableBytes(of: &name.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
  return name
}

private func readToEnd(_ descriptor: Int32) -> [UInt8] {
  var whole: [UInt8] = []
  var buffer = [UInt8](repeating: 0, count: 65536)
  while true {
    let count = recv(descriptor, &buffer, buffer.count, 0)
    if count < 0, errno == EINTR { continue }
    guard count > 0 else { return whole }
    whole += buffer[..<count]
  }
}

private func writeAll(_ descriptor: Int32, _ bytes: [UInt8]) -> Bool {
  var offset = 0
  while offset < bytes.count {
    let count = bytes[offset...].withUnsafeBytes {
      send(descriptor, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL))
    }
    if count < 0, errno == EINTR { continue }
    guard count > 0 else { return false }
    offset += count
  }
  return true
}

/// A host program listening on one of the guest's host ports: each
/// connection is given to `serve` on the listener's thread.
private final class HostPort: @unchecked Sendable {
  private let listener: Int32
  private var thread: HostThread?
  let connections = Mutex(0)

  init(
    path: String, messages: Bool = false, serve: @escaping @Sendable (Int32) -> Void
  ) throws {
    listener = socket(AF_UNIX, Int32((messages ? SOCK_SEQPACKET : SOCK_STREAM).rawValue), 0)
    var name = unixAddress(path)
    let bound = withUnsafePointer(to: &name) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
      }
    }
    guard bound, listen(listener, 8) == 0 else { throw LinuxGuestError.host }
    thread = HostThread { [self] in
      while true {
        let peer = accept(listener, nil, nil)
        if peer < 0, errno == EINTR { continue }
        guard peer >= 0 else { return }
        connections.withLock { $0 += 1 }
        serve(peer)
      }
    }
  }

  func stop() {
    shutdown(listener, Int32(SHUT_RDWR))
    thread?.join()
    close(listener)
  }
}

/// What the guest's tool sends: `vsock.c`'s pattern.
private func guestPattern(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ ($0 >> 9)) }
}

/// A host program's connection to a guest port through the machine's
/// listener: the socket once the guest accepted, nil where it refused.
private func reachGuest(directory: String, port: UInt32) -> Int32? {
  let descriptor = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
  var name = unixAddress(directory + "/guest")
  let connected = withUnsafePointer(to: &name) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
    }
  }
  guard connected, writeAll(descriptor, Array("CONNECT \(port)\n".utf8)) else {
    close(descriptor)
    return nil
  }
  var line: [UInt8] = []
  while line.last != UInt8(ascii: "\n") {
    var byte: UInt8 = 0
    guard recv(descriptor, &byte, 1, 0) == 1 else {
      close(descriptor)
      return nil
    }
    line.append(byte)
  }
  let words = String(decoding: line.dropLast(), as: UTF8.self).split(separator: " ")
  guard words.count == 2, words[0] == "OK", UInt32(words[1]) != nil else {
    close(descriptor)
    return nil
  }
  return descriptor
}

/// §24.3 virtio-vsock in the running machine (VM-054), on a Linux guest:
/// the guest connects to a host port and bytes pass whole both ways, each
/// side ending its direction in turn; it is refused at a port nothing
/// listens on; a host program reaches a guest port through the machine's
/// listener and is refused where the guest does not listen; and a
/// connection open when a snapshot is taken is ended in the machine
/// restored from it, whose guest then connects anew. Needs the kernel
/// image and initramfs of `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestAndHostReachEachOtherThroughSockets() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  // Unix socket paths are short: the directory is in the system's own.
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-s-\(UInt32.random(in: 0...UInt32.max))")
  let sockets = scratch.appendingPathComponent("s").path
  let snapshots = scratch.appendingPathComponent("snapshots").path
  for path in [sockets, snapshots] {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }
  defer { try? FileManager.default.removeItem(at: scratch) }
  let volume = try #require(LinuxSnapshotDirectory(path: snapshots))
  final class Held: @unchecked Sendable {
    let volume: LinuxSnapshotDirectory
    init(_ volume: LinuxSnapshotDirectory) { self.volume = volume }
  }
  let held = Held(volume)
  let problems = Problems()

  // Port 5000 gives back what it is sent, once the guest has said there
  // is no more; port 5002 keeps its connections open.
  let echo = try HostPort(path: sockets + "/5000") { peer in
    let whole = readToEnd(peer)
    _ = writeAll(peer, whole)
    close(peer)
  }
  let kept = Mutex<[Int32]>([])
  let keeper = try HostPort(path: sockets + "/5002") { peer in kept.withLock { $0.append(peer) } }
  defer {
    echo.stop()
    keeper.stop()
    for peer in kept.withLock({ $0 }) { close(peer) }
  }

  let control = HostMachineControl()
  let first = try Session()
  try first.play {
    guard first.line("tvmm-guest-serving:") == "listening" else {
      return problems.fail("the guest did not listen")
    }
    // A guest port nothing listens on, then the one that is served.
    if let wrong = reachGuest(directory: sockets, port: 6001) {
      close(wrong)
      problems.fail("a guest port nothing listens on was reached")
    }
    guard let peer = reachGuest(directory: sockets, port: 6000) else {
      return problems.fail("the guest's port was not reached")
    }
    let body = (0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ ($0 >> 11)) }
    if !writeAll(peer, body) { problems.fail("the guest stopped taking bytes") }
    shutdown(peer, Int32(SHUT_WR))
    if readToEnd(peer) != body { problems.fail("the guest's answer is not what it was sent") }
    close(peer)

    // The machine as it stands with a connection open, for a second one.
    guard first.line("tvmm-guest-hold:") == "connected" else {
      return problems.fail("the guest did not connect to the port that holds")
    }
    if case .failure(let error) = control.snapshot(identifier: 1, to: held.volume) {
      problems.fail("snapshot: \(error)")
    }
    // Here the host ends it, which the guest sees as an orderly end.
    for peer in kept.withLock({ $0 }) { shutdown(peer, Int32(SHUT_RDWR)) }
    if first.line("tvmm-guest-again:") == nil { problems.fail("the guest did not go on") }
    first.type("end")
  }

  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 256 << 20)
  configuration.cpus = 2
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.sockets"
  configuration.sockets = HostMachineSockets(directory: sockets)
  configuration.consoleOutput = first.fromGuest[1]
  configuration.consoleInput = first.toGuest[0]
  configuration.control = control
  let firstEnd = LinuxGuest.run(configuration)
  first.finish()
  #expect(firstEnd == .success(.shutdown))
  #expect(problems.all.isEmpty, "\(problems.all)")
  #expect(first.text.contains("tvmm-guest-sent:3000000:3000000:0:"))
  #expect(first.text.contains("tvmm-guest-nobody:refused:"))
  #expect(first.text.contains("tvmm-guest-served:"))
  #expect(first.text.contains("tvmm-guest-hold:0:"))
  #expect(first.text.contains("tvmm-guest-again:70000:70000:0:"))
  // The machine's listener went with it.
  #expect(!FileManager.default.fileExists(atPath: sockets + "/guest"))

  // The machine started from the snapshot: its guest is told the
  // connection it held is gone, and makes another.
  let second = try Session()
  let before = echo.connections.withLock { $0 }
  try second.play {
    if second.line("tvmm-guest-again:") == nil { problems.fail("the restored guest did not go on") }
    second.type("end")
  }
  configuration.consoleOutput = second.fromGuest[1]
  configuration.consoleInput = second.toGuest[0]
  configuration.control = HostMachineControl()
  configuration.restore = HostMachineRestore(volume: volume, identifier: 1)
  let secondEnd = LinuxGuest.run(configuration)
  second.finish()
  #expect(secondEnd == .success(.shutdown))
  #expect(problems.all.isEmpty, "\(problems.all)")
  let ended = second.text.split(whereSeparator: \.isNewline).first {
    $0.hasPrefix("tvmm-guest-hold:")
  }
  // Not the orderly end the first machine's guest saw.
  #expect(ended != nil && ended != "tvmm-guest-hold:0:", "\(second.text)")
  #expect(second.text.contains("tvmm-guest-again:70000:70000:0:"))
  #expect(echo.connections.withLock { $0 } == before + 1)
  // It did not boot.
  #expect(!second.text.contains("tvmm-guest-sent"))
}

@Test func socketListenerTakesOnlyARequestForAPort() {
  #expect(SocketPorts.port(inRequest: Array("CONNECT 6000".utf8)) == 6000)
  #expect(SocketPorts.port(inRequest: Array("CONNECT 0".utf8)) == 0)
  for line in ["CONNECT", "CONNECT ", "connect 1", "CONNECT 1 ", "CONNECT -1", "CONNECT 99999999999"] {
    #expect(SocketPorts.port(inRequest: Array(line.utf8)) == nil)
  }
}

/// One message of a socket of messages; nil at its end.
private func readMessage(_ descriptor: Int32) -> [UInt8]? {
  var buffer = [UInt8](repeating: 0, count: 1 << 18)
  while true {
    let count = recv(descriptor, &buffer, buffer.count, 0)
    if count < 0, errno == EINTR { continue }
    return count > 0 ? Array(buffer[..<count]) : nil
  }
}

private func writeMessage(_ descriptor: Int32, _ bytes: [UInt8]) -> Bool {
  while true {
    let count = send(descriptor, bytes, bytes.count, Int32(MSG_NOSIGNAL))
    if count < 0, errno == EINTR { continue }
    return count == bytes.count
  }
}

/// §24.3 virtio-vsock "Stream and seqpacket" (VM-056), on a Linux guest:
/// messages the guest sends to a host port come back as it sent them, each
/// whole, short and long (longer than one packet holds); a socket of one
/// kind is refused at a port of the other; and a host program exchanges
/// messages with a guest port through the machine's listener. Needs the
/// kernel image and initramfs of `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestAndHostExchangeMessagesThroughSockets() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-m-\(UInt32.random(in: 0...UInt32.max))")
  let sockets = scratch.appendingPathComponent("s").path
  try FileManager.default.createDirectory(atPath: sockets, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let problems = Problems()

  // Port 5100 answers each message with the same message; port 5000 is a
  // stream's.
  let echo = try HostPort(path: sockets + "/5100", messages: true) { peer in
    while let message = readMessage(peer) {
      guard writeMessage(peer, message) else { break }
    }
    close(peer)
  }
  let stream = try HostPort(path: sockets + "/5000") { peer in close(peer) }
  defer {
    echo.stop()
    stream.stop()
  }

  let session = try Session()
  try session.play {
    guard session.line("tvmm-guest-serving:") == "listening" else {
      return problems.fail("the guest did not listen")
    }
    let peer = socket(AF_UNIX, Int32(SOCK_SEQPACKET.rawValue), 0)
    defer { close(peer) }
    var name = unixAddress(sockets + "/guest-messages")
    let connected = withUnsafePointer(to: &name) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(peer, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
      }
    }
    guard connected, writeMessage(peer, Array("CONNECT 6100".utf8)),
      let answer = readMessage(peer), answer.starts(with: Array("OK ".utf8))
    else { return problems.fail("the guest's message port was not reached") }
    for index in 0..<40 {
      let message = (0..<(index * 4999 % 90_000 + 1)).map {
        UInt8(truncatingIfNeeded: $0 &* 13 &+ index)
      }
      guard writeMessage(peer, message) else {
        return problems.fail("the guest stopped taking messages")
      }
      if readMessage(peer) != message {
        return problems.fail("message \(index) did not come back as it was sent")
      }
    }
    shutdown(peer, Int32(SHUT_RDWR))
    if session.line("tvmm-guest-serving:4") == nil {
      problems.fail("the guest did not see the end of the host's messages")
    }
    session.type("end")
  }

  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 256 << 20)
  configuration.cpus = 2
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.messages"
  configuration.sockets = HostMachineSockets(directory: sockets)
  configuration.consoleOutput = session.fromGuest[1]
  configuration.consoleInput = session.toGuest[0]
  let end = LinuxGuest.run(configuration)
  session.finish()
  #expect(end == .success(.shutdown))
  #expect(problems.all.isEmpty, "\(problems.all)")
  #expect(session.text.contains("tvmm-guest-exchanged:60:60:0:"))
  #expect(session.text.contains("tvmm-guest-stream:refused:"))
  #expect(session.text.contains("tvmm-guest-other:refused:"))
  #expect(session.text.contains("tvmm-guest-serving:40:"))
  #expect(!FileManager.default.fileExists(atPath: sockets + "/guest-messages"))
}
#endif
