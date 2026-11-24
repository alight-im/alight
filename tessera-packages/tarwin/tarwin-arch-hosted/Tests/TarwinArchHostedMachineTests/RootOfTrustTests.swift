import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

#if os(Linux)
  import Glibc
#else
  import Darwin
#endif

// TPM 2.0 commands as a kernel's transport sends them (library
// specification, part 3), and the PC Client FIFO sequence a kernel's
// transport runs (tarwin-boot's `TPMFIFO`), restated so the port is tested
// against what its users ask of the hardware without importing them.

private func big(_ value: UInt64, _ width: Int) -> [UInt8] {
  (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64(width - 1 - $0))) }
}

private func sized(_ bytes: [UInt8]) -> [UInt8] { big(UInt64(bytes.count), 2) + bytes }

private func number(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  bytes[at..<at + width].reduce(0) { $0 << 8 | UInt64($1) }
}

private let platform: UInt32 = 0x4000_000c
private let null: UInt32 = 0x4000_0007

private func command(
  _ code: UInt32, handles: [UInt32] = [], passwords: [[UInt8]]? = nil, _ parameters: [UInt8] = []
) -> [UInt8] {
  var body = handles.flatMap { big(UInt64($0), 4) }
  if let passwords {
    let area = passwords.flatMap { big(0x4000_0009, 4) + [0, 0, 0] + sized($0) }
    body += big(UInt64(area.count), 4) + area
  }
  body += parameters
  return big(passwords == nil ? 0x8001 : 0x8002, 2) + big(UInt64(10 + body.count), 4)
    + big(UInt64(code), 4) + body
}

private func define(
  _ index: UInt32, attributes: UInt32, bytes: Int, authorization: [UInt8] = [],
  by authority: UInt32 = platform, password: [UInt8] = []
) -> [UInt8] {
  let area = big(UInt64(index), 4) + big(0x000b, 2) + big(UInt64(attributes), 4) + sized([])
    + big(UInt64(bytes), 2)
  return command(
    0x12a, handles: [authority], passwords: [password], sized(authorization) + sized(area))
}
private func readPublic(_ index: UInt32) -> [UInt8] { command(0x169, handles: [index]) }
private func read(
  _ index: UInt32, bytes: Int, at offset: Int = 0, by authority: UInt32? = nil,
  password: [UInt8] = []
) -> [UInt8] {
  command(
    0x14e, handles: [authority ?? index, index], passwords: [password],
    big(UInt64(bytes), 2) + big(UInt64(offset), 2))
}
private func write(
  _ index: UInt32, _ data: [UInt8], at offset: Int = 0, password: [UInt8] = []
) -> [UInt8] {
  command(
    0x137, handles: [index, index], passwords: [password], sized(data) + big(UInt64(offset), 2))
}
private func increment(_ index: UInt32, by authority: UInt32, password: [UInt8] = []) -> [UInt8] {
  command(0x134, handles: [authority, index], passwords: [password])
}
private func writeLock(_ index: UInt32) -> [UInt8] {
  command(0x138, handles: [index, index], passwords: [[]])
}
private func extend(_ pcr: UInt32, _ digest: [UInt8]) -> [UInt8] {
  command(0x182, handles: [pcr], passwords: [[]], big(1, 4) + big(0x000b, 2) + digest)
}
private func readPCRs(_ pcrs: [Int]) -> [UInt8] {
  var select = [UInt8](repeating: 0, count: 3)
  for pcr in pcrs { select[pcr / 8] |= 1 << UInt8(pcr % 8) }
  return command(0x17e, [], passwords: nil, big(1, 4) + big(0x000b, 2) + [3] + select)
}
private func command(
  _ code: UInt32, _ handles: [UInt32], passwords: [[UInt8]]?, _ parameters: [UInt8]
) -> [UInt8] {
  command(code, handles: handles, passwords: passwords, parameters)
}
private func startSequence(_ algorithm: UInt16, authorization: [UInt8] = []) -> [UInt8] {
  command(0x186, sized(authorization) + big(UInt64(algorithm), 2))
}
private func update(_ sequence: UInt32, _ data: [UInt8], password: [UInt8] = []) -> [UInt8] {
  command(0x15c, handles: [sequence], passwords: [password], sized(data))
}
private func complete(_ sequence: UInt32, _ data: [UInt8], hierarchy: UInt32 = null) -> [UInt8] {
  command(
    0x13e, handles: [sequence], passwords: [[]], sized(data) + big(UInt64(hierarchy), 4))
}
private func completeEvent(_ sequence: UInt32, into pcr: UInt32, _ data: [UInt8]) -> [UInt8] {
  command(0x185, handles: [pcr, sequence], passwords: [[], []], sized(data))
}
private func changePlatformAuthorization(from old: [UInt8], to new: [UInt8]) -> [UInt8] {
  command(0x129, handles: [platform], passwords: [old], sized(new))
}

private func code(_ reply: [UInt8]?) -> UInt32? {
  guard let reply, reply.count >= 10, number(reply, 2, 4) == UInt64(reply.count) else { return nil }
  return UInt32(number(reply, 6, 4))
}

/// The register window, as a bus or a device mapping reaches it.
private struct Window: Sendable {
  let load: @Sendable (UInt64, Int) -> UInt64
  let store: @Sendable (UInt64, Int, UInt64) -> Void

  init(_ tpm: HostedTPM) {
    load = { tpm.load(offset: $0, width: $1) }
    store = { tpm.store(offset: $0, width: $1, value: $2) }
  }

  init(_ machine: HostedMachine, _ mapping: HostedDeviceMapping) {
    load = { machine.mmioLoad(mapping.base + $0, width: $1) ?? .max }
    store = { _ = machine.mmioStore($2, to: mapping.base + $0, width: $1) }
  }

  var status: UInt32 { UInt32(truncatingIfNeeded: load(0x18, 4)) }

  /// One command and its response. Nil when the device does not follow
  /// the interface at some step.
  func submit(_ command: [UInt8]) -> [UInt8]? {
    var access = UInt8(truncatingIfNeeded: load(0, 1))
    guard access != 0xff, access & 0x80 != 0 else { return nil }
    if access & 0x20 == 0 {
      store(0, 1, 0x02)
      access = UInt8(truncatingIfNeeded: load(0, 1))
      guard access & 0xa0 == 0xa0 else { return nil }
    }
    defer { store(0, 1, 0x20) }
    store(0x18, 1, 0x40)
    guard status & 0x40 != 0 else { return nil }
    for (at, byte) in command.enumerated() {
      let now = status
      guard now != .max, now >> 8 & 0xffff != 0 else { return nil }
      // More is expected until the last byte is in.
      if at > 0 { guard now & 0x88 == 0x88 else { return nil } }
      store(0x24, 1, UInt64(byte))
    }
    guard status & 0x88 == 0x80 else { return nil }
    store(0x18, 1, 0x20)
    var reply: [UInt8] = []
    var expected = 10
    while reply.count < expected {
      let now = status
      guard now & 0x90 == 0x90, now >> 8 & 0xffff != 0 else { return nil }
      reply.append(UInt8(truncatingIfNeeded: load(0x24, 1)))
      if reply.count == 10 {
        expected = Int(number(reply, 2, 4))
        guard expected >= 10, expected <= HostedTPM.bufferBytes else { return nil }
      }
    }
    guard status & 0x90 == 0x80 else { return nil }
    store(0x18, 1, 0x40)
    return reply
  }
}

/// The members of tarwin-boot's `TPMFIFORegisters`, which
/// `HostedTPMWindow` matches without importing it.
protocol TPMFIFORegistersShape {
  mutating func access() -> UInt8
  mutating func setAccess(_ value: UInt8)
  mutating func status() -> UInt32
  mutating func setStatus(_ value: UInt8)
  mutating func receive() -> UInt8
  mutating func send(_ value: UInt8)
}
extension HostedTPMWindow: TPMFIFORegistersShape {}

/// One command as tarwin-boot's `TPMFIFO.submit` runs it: the locality
/// requested and given up, bytes sent a burst at a time with the last one
/// held back until the device still expects it, one GO, the response read
/// a burst at a time, every wait bounded by a number of polls.
private func transact<R: TPMFIFORegistersShape>(
  _ io: inout R, _ command: [UInt8], polls: Int = 64
) -> [UInt8]? {
  var left = polls
  func wait(_ io: inout R, _ mask: UInt32, _ wanted: UInt32, burst: Bool = false) -> UInt32? {
    while left > 0 {
      left -= 1
      let now = io.status()
      if now == .max { return nil }
      if now & mask == wanted && (!burst || now & 0x00ff_ff00 != 0) { return now }
    }
    return nil
  }
  var access = io.access()
  guard access != 0xff, access & 0x80 != 0 else { return nil }
  if access & 0x20 == 0 {
    io.setAccess(2)
    repeat {
      guard left > 0 else { return nil }
      left -= 1
      access = io.access()
      guard access != 0xff else { return nil }
    } while access & 0xa0 != 0xa0
  }
  defer { io.setAccess(0x20) }
  io.setStatus(0x40)
  guard wait(&io, 0x40, 0x40) != nil else { return nil }
  var at = 0
  while at < command.count - 1 {
    guard let now = wait(&io, 0, 0, burst: true) else { return nil }
    let end = min(command.count - 1, at + Int(now >> 8 & 0xffff))
    while at < end {
      io.send(command[at])
      at += 1
    }
    guard let after = wait(&io, 0x80, 0x80), after & 8 != 0 else { return nil }
  }
  guard wait(&io, 0x88, 0x88, burst: true) != nil else { return nil }
  io.send(command[at])
  guard let complete = wait(&io, 0x80, 0x80), complete & 8 == 0 else { return nil }
  io.setStatus(0x20)
  var reply: [UInt8] = []
  var expected = 10
  while reply.count < expected {
    guard let now = wait(&io, 0x90, 0x90, burst: true) else { return nil }
    let end = min(expected, reply.count + Int(now >> 8 & 0xffff))
    while reply.count < end { reply.append(io.receive()) }
    if reply.count == 10 {
      expected = Int(number(reply, 2, 4))
      guard expected >= 10, expected <= HostedTPM.bufferBytes else { return nil }
    }
  }
  guard let last = wait(&io, 0x80, 0x80), last & 0x10 == 0 else { return nil }
  io.setStatus(0x40)
  return reply
}

private enum Parity { case bytes, code, refusal, pcrs }

/// The reference: `swtpm`, when the host has it.
private final class SoftwareTPM {
  let process = Process()
  let directory: URL
  var descriptor: Int32 = -1

  init?() throws {
    let found = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
      .map { URL(fileURLWithPath: String($0)).appendingPathComponent("swtpm") }
      .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    guard let found else { return nil }
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tpm-" + UUID().uuidString.prefix(8))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let path = directory.appendingPathComponent("s").path
    process.executableURL = found
    process.arguments = [
      "socket", "--tpm2", "--tpmstate", "dir=" + directory.path, "--server",
      "type=unixio,path=" + path, "--flags", "not-need-init,startup-clear",
    ]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard path.utf8.count < capacity else { throw CocoaError(.fileNoSuchFile) }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
    for _ in 0..<500 {
      #if os(Linux)
        let stream = Int32(SOCK_STREAM.rawValue)
      #else
        let stream = SOCK_STREAM
      #endif
      let socket = socket(AF_UNIX, stream, 0)
      let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      if connected == 0 {
        descriptor = socket
        return
      }
      close(socket)
      usleep(10_000)
    }
    throw CocoaError(.fileReadUnknown)
  }

  deinit {
    if descriptor >= 0 { close(descriptor) }
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
    try? FileManager.default.removeItem(at: directory)
  }

  func submit(_ command: [UInt8]) -> [UInt8]? {
    var sent = 0
    while sent < command.count {
      let n = command.withUnsafeBytes { Foundation.write(descriptor, $0.baseAddress! + sent, command.count - sent) }
      guard n > 0 else { return nil }
      sent += n
    }
    var reply: [UInt8] = []
    var expected = 10
    var buffer = [UInt8](repeating: 0, count: 4096)
    while reply.count < expected {
      var poll = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      guard Foundation.poll(&poll, 1, 5_000) == 1 else { return nil }
      let n = buffer.withUnsafeMutableBytes { Foundation.read(descriptor, $0.baseAddress!, expected - reply.count) }
      guard n > 0 else { return nil }
      reply += buffer[..<n]
      if reply.count >= 6 { expected = max(10, Int(number(reply, 2, 4))) }
    }
    return reply
  }
}

final class RootOfTrustTests: XCTestCase {
  private let counter: UInt32 = 0x0150_0000
  private let lockable: UInt32 = 0x0150_0001
  private let slot: UInt32 = 0x0150_0002
  /// Platform-created, read by the index's password, exempt from the
  /// dictionary-attack lockout: a counter the platform hierarchy writes, a
  /// counter the index writes until it is locked for the boot, and an
  /// ordinary index written whole.
  private let platformCounter: UInt32 = 0x4204_0011
  private let lockableCounter: UInt32 = 0x4204_4014
  private let wholeIndex: UInt32 = 0x4204_1004

  private func makeDomain() throws -> HostedResetDomain {
    try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
  }

  private func pcr(_ window: Window, _ index: Int) throws -> [UInt8] {
    let reply = try XCTUnwrap(window.submit(readPCRs([index])))
    XCTAssertEqual(code(reply), 0)
    XCTAssertEqual(reply.count, 62)
    return Array(reply.suffix(32))
  }

  private func count(_ window: Window, _ index: UInt32) throws -> UInt64? {
    let reply = try XCTUnwrap(window.submit(read(index, bytes: 8)))
    guard code(reply) == 0 else { return nil }
    return number(reply, 16, 8)
  }

  // MARK: The digest, against the standards' worked examples

  func testTheDigestAgreesWithTheStandardsExamples() {
    func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
    // FIPS 180-4's one-block and two-block messages, and a message that
    // takes many blocks in uneven pieces.
    XCTAssertEqual(
      hex(HostedSHA256.digest(Array("abc".utf8))),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    XCTAssertEqual(
      hex(
        HostedSHA256.digest(
          Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
      "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    var pieces = HostedSHA256()
    var left = 1_000_000
    var step = 1
    while left > 0 {
      let take = min(left, step)
      pieces.update(repeatElement(UInt8(ascii: "a"), count: take))
      left -= take
      step = step % 97 + 1
    }
    XCTAssertEqual(
      hex(pieces.digest()), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    // RFC 4231, test cases 2 and 6 (a key longer than a block).
    XCTAssertEqual(
      hex(
        HostedSHA256.authenticationCode(
          key: Array("Jefe".utf8), message: Array("what do ya want for nothing?".utf8))),
      "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
    XCTAssertEqual(
      hex(
        HostedSHA256.authenticationCode(
          key: [UInt8](repeating: 0xaa, count: 131),
          message: Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8))),
      "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
  }

  // MARK: Against the reference TPM

  /// Every command of the model, sent to the model and to `swtpm`: the
  /// two answer byte for byte alike, apart from what a TPM draws at random
  /// and the banks the reference has besides SHA-256.
  func testTheTPMAnswersAsTheReferenceDoes() throws {
    guard let reference = try SoftwareTPM() else {
      throw XCTSkip("no swtpm on PATH to compare against")
    }
    let window = Window(try makeDomain().rootOfTrust)
    var step = 0
    @discardableResult
    func both(
      _ bytes: [UInt8], _ what: String, exact: Parity = .bytes
    ) throws -> ([UInt8], [UInt8]) {
      step += 1
      let ours = try XCTUnwrap(window.submit(bytes), "\(step) \(what): no answer")
      let theirs = try XCTUnwrap(reference.submit(bytes), "\(step) \(what): no reference answer")
      switch exact {
      case .bytes: XCTAssertEqual(ours, theirs, "\(step) \(what)")
      case .code: XCTAssertEqual(code(ours), code(theirs), "\(step) \(what)")
      case .refusal: XCTAssertEqual(code(ours) == 0, code(theirs) == 0, "\(step) \(what)")
      case .pcrs:
        // The update counter counts each bank; the reference has several.
        XCTAssertEqual(ours.count, theirs.count, "\(step) \(what)")
        XCTAssertEqual(Array(ours.prefix(10)), Array(theirs.prefix(10)), "\(step) \(what)")
        XCTAssertEqual(Array(ours.dropFirst(14)), Array(theirs.dropFirst(14)), "\(step) \(what)")
      }
      return (ours, theirs)
    }
    let digest = [UInt8]((0..<32).map { UInt8($0 &* 7 &+ 1) })
    let secret = Array("slot secret".utf8)

    // Framing.
    // The reference refuses a tag it does not know with another code than
    // the library specification's; only the refusal is compared.
    try both([0x80, 0x03] + big(10, 4) + big(0x17e, 4), "an unknown tag", exact: .refusal)
    try both(command(0x17b), "a command cut short")
    try both(command(0x7fff), "an unknown command")
    try both(command(0x144, big(0, 2)), "a second startup")
    try both(command(0x17e, [], passwords: [[]], big(0, 4)), "sessions on a command without any")
    try both(command(0x182, handles: [10], big(0, 4)), "no session where one is needed")

    // Non-volatile indexes.
    try both(readPublic(counter), "the public area of no index")
    try both(define(counter, attributes: platformCounter, bytes: 8), "define a counter")
    try both(define(counter, attributes: platformCounter, bytes: 8), "define it twice")
    try both(define(counter + 9, attributes: platformCounter, bytes: 4), "a four-byte counter")
    try both(
      define(counter + 9, attributes: platformCounter | 1 << 29, bytes: 8),
      "an index defined as written")
    try both(
      define(counter + 9, attributes: platformCounter & ~(1 << 30), bytes: 8),
      "a platform index not marked so")
    try both(readPublic(counter), "an unwritten counter's public area")
    try both(read(counter, bytes: 8), "read an unwritten counter")
    try both(increment(counter, by: counter), "increment by an index that cannot authorize")
    try both(increment(counter, by: platform, password: [1]), "increment by a wrong password")
    try both(increment(counter, by: platform), "increment")
    try both(readPublic(counter), "a written counter's public area")
    try both(read(counter, bytes: 8), "read the counter")
    try both(increment(counter, by: platform), "increment again")
    try both(read(counter, bytes: 8), "read it again")
    try both(read(counter, bytes: 4, at: 6), "read past the end")
    try both(write(counter, [0, 0, 0, 0, 0, 0, 0, 9]), "write a counter")
    try both(writeLock(counter), "lock a counter that has no lock")

    try both(define(lockable, attributes: lockableCounter, bytes: 8), "define a lockable counter")
    try both(increment(lockable, by: lockable), "increment by the index")
    try both(writeLock(lockable), "lock it")
    try both(readPublic(lockable), "a locked counter's public area")
    try both(increment(lockable, by: lockable), "increment a locked counter")
    try both(writeLock(lockable), "lock it twice")
    try both(read(lockable, bytes: 8), "read a locked counter")

    try both(
      define(slot, attributes: wholeIndex, bytes: 16, authorization: secret), "define an index")
    try both(read(slot, bytes: 16, password: secret), "read an unwritten index")
    try both(write(slot, Array(digest[..<8]), password: secret), "write part of a whole index")
    try both(write(slot, Array(digest[..<16])), "write with a wrong password")
    try both(write(slot, Array(digest[..<16]), password: secret), "write")
    try both(readPublic(slot), "a written index's public area")
    try both(read(slot, bytes: 16, password: secret), "read")
    try both(read(slot, bytes: 4, at: 12, password: secret), "read a part")
    try both(read(slot, bytes: 16, password: [9]), "read with a wrong password")
    try both(read(slot, bytes: 16, by: platform), "read by an authority it does not admit")
    try both(increment(slot, by: slot, password: secret), "increment an ordinary index")
    try both(read(slot + 7, bytes: 16), "read no index")

    // PCRs.
    try both(readPCRs([10]), "a PCR never extended", exact: .pcrs)
    try both(extend(10, digest), "extend")
    try both(readPCRs([10]), "the extended PCR", exact: .pcrs)
    try both(extend(9, digest), "extend another")
    try both(readPCRs([8, 9, 10, 11, 12]), "several PCRs", exact: .pcrs)
    try both(readPCRs(Array(0..<24)), "more PCRs than one answer holds", exact: .pcrs)
    try both(readPCRs([]), "no PCR", exact: .pcrs)
    try both(extend(17, digest), "a PCR of another locality")
    try both(extend(24, digest), "no PCR")
    try both(extend(null, digest), "the null handle")
    try both(command(0x182, handles: [10], passwords: [[]], big(0, 4)), "extend by nothing")
    try both(command(0x182, handles: [10], passwords: [[5]], big(0, 4)), "a wrong PCR password")
    try both(readPCRs([10]), "the PCR after all that", exact: .pcrs)

    // Sequences.
    let event = try both(startSequence(0x0010), "start an event sequence")
    let handle = UInt32(number(event.0, 10, 4))
    try both(update(handle, Array("hello".utf8)), "update")
    let done = try both(
      completeEvent(handle, into: 10, Array(" world".utf8)), "complete into a PCR", exact: .code)
    // The reference answers with one digest per algorithm it has.
    var at = 18
    var theirs: [UInt8] = []
    for _ in 0..<Int(number(done.1, 14, 4)) {
      let algorithm = number(done.1, at, 2)
      let length = [0x0004: 20, 0x000b: 32, 0x000c: 48, 0x000d: 64][algorithm] ?? 0
      if algorithm == 0x000b { theirs = Array(done.1[at + 2..<at + 34]) }
      at += 2 + length
    }
    XCTAssertEqual(Array(done.0[20..<52]), theirs)
    try both(readPCRs([10]), "the PCR the event went into", exact: .pcrs)
    try both(update(handle, [1]), "update a completed sequence")

    let hash = try both(startSequence(0x000b, authorization: [7, 7]), "start a hash sequence")
    let second = UInt32(number(hash.0, 10, 4))
    try both(update(second, [UInt8](repeating: 0x5a, count: 1024), password: [7, 7]), "update")
    try both(update(second, [1]), "update with a wrong password")
    try both(completeEvent(second, into: 10, []), "end a hash sequence as an event", exact: .code)
    try both(
      command(0x13e, handles: [second], passwords: [[7, 7]], sized([3]) + big(UInt64(null), 4)),
      "complete")
    let third = try both(startSequence(0x0010), "start another event sequence")
    try both(complete(UInt32(number(third.0, 10, 4)), []), "end an event sequence as a hash")
    try both(command(0x165, big(number(third.0, 10, 4), 4)), "flush it")
    try both(command(0x165, big(number(third.0, 10, 4), 4)), "flush it twice")
    let owned = try both(startSequence(0x000b), "start a hash sequence")
    let ticketed = try both(
      complete(UInt32(number(owned.0, 10, 4)), [1, 2, 3, 4, 5], hierarchy: 0x4000_0001),
      "complete with a ticket", exact: .code)
    // The ticket is keyed by a secret of each TPM, with a digest of each
    // TPM's choosing; the digest and what vouches for it are the same.
    XCTAssertEqual(Array(ticketed.0[14..<54]), Array(ticketed.1[14..<54]))
    XCTAssertGreaterThan(number(ticketed.0, 54, 2), 0)
    try both(
      complete(
        UInt32(number(try both(startSequence(0x000b), "start one more").0, 10, 4)), [1, 2, 3],
        hierarchy: 0x4000_0001),
      "complete a message too short to vouch for")

    // The platform hierarchy's authorization.
    try both(changePlatformAuthorization(from: [], to: [4, 5, 6]), "change the authorization")
    try both(increment(counter, by: platform), "the old authorization")
    try both(increment(counter, by: platform, password: [4, 5, 6]), "the new one")
    try both(read(counter, bytes: 8), "the counter after it")

    let random = try both(command(0x17b, big(16, 2)), "random bytes", exact: .code)
    XCTAssertEqual(random.0.count, random.1.count)
    XCTAssertNotEqual(Array(random.0.suffix(16)), [UInt8](repeating: 0, count: 16))
  }

  func testAnExtendIsSeenInThePCRAndItsUpdateCount() throws {
    let window = Window(try makeDomain().rootOfTrust)
    func updates() throws -> UInt64 {
      number(try XCTUnwrap(window.submit(readPCRs([10]))), 10, 4)
    }
    let before = try updates()
    XCTAssertEqual(code(window.submit(extend(10, [UInt8](repeating: 9, count: 32)))), 0)
    let once = try pcr(window, 10)
    XCTAssertNotEqual(once, [UInt8](repeating: 0, count: 32))
    XCTAssertGreaterThan(try updates(), before)
    // Reading changes nothing; extending by nothing changes nothing.
    let after = try updates()
    XCTAssertEqual(
      code(window.submit(command(0x182, handles: [10], passwords: [[]], big(0, 4)))), 0)
    XCTAssertEqual(try updates(), after)
    XCTAssertEqual(try pcr(window, 10), once)
    // A command of no known tag is refused.
    XCTAssertNotEqual(code(window.submit([0x80, 0x03] + big(10, 4) + big(0x17e, 4))), 0)
  }

  // MARK: The register window

  func testNothingAnswersUntilTheLocalityIsHeldAndACommandRunsOnlyAtGo() throws {
    let tpm = try makeDomain().rootOfTrust
    let window = Window(tpm)
    XCTAssertEqual(window.status, .max)
    XCTAssertEqual(tpm.load(offset: 0x24, width: 1), 0xff)
    tpm.store(offset: 0, width: 1, value: 0x02)
    XCTAssertEqual(tpm.load(offset: 0, width: 1) & 0xa0, 0xa0)
    // Not ready for a command: bytes are not taken.
    tpm.store(offset: 0x24, width: 1, value: 0x80)
    XCTAssertEqual(window.status & 0x48, 0)
    tpm.store(offset: 0x18, width: 1, value: 0x40)
    let bytes = extend(10, [UInt8](repeating: 1, count: 32))
    for byte in bytes.dropLast() { tpm.store(offset: 0x24, width: 1, value: UInt64(byte)) }
    // GO before the last byte runs nothing.
    tpm.store(offset: 0x18, width: 1, value: 0x20)
    XCTAssertEqual(window.status & 0x98, 0x88)
    tpm.store(offset: 0x24, width: 1, value: UInt64(bytes.last!))
    XCTAssertEqual(window.status & 0x98, 0x80)
    // A byte past the command's size is not part of it.
    tpm.store(offset: 0x24, width: 1, value: 0xee)
    tpm.store(offset: 0x18, width: 1, value: 0x20)
    XCTAssertEqual(window.status & 0x90, 0x90)
    var reply: [UInt8] = []
    while window.status & 0x10 != 0 { reply.append(UInt8(tpm.load(offset: 0x24, width: 1))) }
    XCTAssertEqual(code(reply), 0)
    // The response can be asked for again until the next command.
    tpm.store(offset: 0x18, width: 1, value: 0x02)
    var again: [UInt8] = []
    while window.status & 0x10 != 0 { again.append(UInt8(tpm.load(offset: 0x24, width: 1))) }
    XCTAssertEqual(again, reply)
    tpm.store(offset: 0x18, width: 1, value: 0x40)
    XCTAssertEqual(window.status & 0x50, 0x40)
    XCTAssertNotEqual(try pcr(window, 10), [UInt8](repeating: 0, count: 32))
  }

  func testGivingUpTheLocalityAbandonsACommandInFlight() throws {
    let tpm = try makeDomain().rootOfTrust
    let window = Window(tpm)
    tpm.store(offset: 0, width: 1, value: 0x02)
    tpm.store(offset: 0x18, width: 1, value: 0x40)
    for byte in extend(10, [UInt8](repeating: 1, count: 32)) {
      tpm.store(offset: 0x24, width: 1, value: UInt64(byte))
    }
    tpm.store(offset: 0, width: 1, value: 0x20)
    XCTAssertEqual(window.status, .max)
    tpm.store(offset: 0, width: 1, value: 0x02)
    tpm.store(offset: 0x18, width: 1, value: 0x20)
    XCTAssertEqual(window.status & 0x10, 0)
    tpm.store(offset: 0, width: 1, value: 0x20)
    XCTAssertEqual(try pcr(window, 10), [UInt8](repeating: 0, count: 32))
  }

  /// A kernel's FIFO transport, run over `HostedTPMWindow`, gets from the
  /// chip what the register sequence gets, on the bus and through a
  /// device mapping, and takes a mapping that is gone for an absent device.
  func testTheTransportsRegisterWindowReachesTheChipOnTheBusAndThroughAMapping() throws {
    let domain = try makeDomain()
    let reference = try makeDomain()
    let direct = Window(reference.rootOfTrust)
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, resetDomain: domain))
    var bus = HostedTPMWindow(domain.rootOfTrust)
    let mapping = try XCTUnwrap(
      machine.mapDeviceMemory(domain.rootOfTrust, byteCount: HostedTPM.registerBytes))
    var mapped = try XCTUnwrap(HostedTPMWindow(machine: machine, mapping: mapping))
    let short = try XCTUnwrap(machine.mapDeviceMemory(domain.rootOfTrust, byteCount: 0x100))
    XCTAssertNil(HostedTPMWindow(machine: machine, mapping: short), "not the whole window")
    XCTAssertTrue(machine.unmapDeviceMemory(short))

    // The same commands, alternating between the two paths to one chip,
    // answer as the other chip answers them in order.
    var script: [[UInt8]] = [define(counter, attributes: platformCounter, bytes: 8)]
    for step in 0..<6 {
      script.append(extend(10, [UInt8](repeating: UInt8(step + 1), count: 32)))
      script.append(increment(counter, by: platform))
      script.append(readPCRs([10]))
      script.append(read(counter, bytes: 8))
    }
    // A command the chip refuses is answered, not dropped.
    script.append([0x80, 0x01] + big(10, 4) + big(0x7fff_0000, 4))
    for (step, bytes) in script.enumerated() {
      let ours =
        step % 2 == 0 ? transact(&bus, bytes) : machine.run(cpu: step % 4 / 2) { transact(&mapped, bytes) }!
      XCTAssertEqual(ours, try XCTUnwrap(direct.submit(bytes)), "step \(step)")
    }
    XCTAssertEqual(try pcr(Window(domain.rootOfTrust), 10), try pcr(direct, 10))
    XCTAssertEqual(try count(Window(domain.rootOfTrust), counter), 6)

    // The transport gives the locality up, so the other path finds it free;
    // a command abandoned part-way leaves nothing behind for the next one.
    XCTAssertEqual(bus.access() & 0x20, 0)
    bus.setAccess(2)
    bus.setStatus(0x40)
    for byte in readPCRs([10]).prefix(7) { bus.send(byte) }
    bus.setAccess(0x20)
    XCTAssertEqual(bus.status(), .max, "no locality, no status")
    machine.run(cpu: 0) {
      XCTAssertEqual(transact(&mapped, readPCRs([10])), direct.submit(readPCRs([10])))
    }

    // A transport that is not given polls enough stops instead of hanging.
    XCTAssertNil(transact(&bus, readPCRs([10]), polls: 3))
    XCTAssertEqual(transact(&bus, readPCRs([10])), direct.submit(readPCRs([10])))

    // Without the mapping the registers read as an empty bus.
    XCTAssertTrue(machine.unmapDeviceMemory(mapping))
    machine.run(cpu: 0) {
      XCTAssertEqual(mapped.access(), 0xff)
      XCTAssertEqual(mapped.status(), .max)
      XCTAssertNil(transact(&mapped, readPCRs([10])))
    }
    XCTAssertEqual(try pcr(Window(domain.rootOfTrust), 10), try pcr(direct, 10), "the chip is untouched")
  }

  func testAKernelReachesTheTPMThroughDeviceMemoryFromSeveralCPUs() throws {
    let domain = try makeDomain()
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4, resetDomain: domain))
    let mapping = try XCTUnwrap(
      machine.mapDeviceMemory(domain.rootOfTrust, byteCount: HostedTPM.registerBytes))
    let window = Window(machine, mapping)
    let defined = define(counter, attributes: platformCounter, bytes: 8)
    machine.run(cpu: 0) { XCTAssertEqual(code(window.submit(defined)), 0) }
    // The kernel serializes commands; the device is one bus.
    let lock = NSLock()
    let failures = KernelAtomicUInt64(0)
    let done = DispatchSemaphore(value: 0)
    let bytes = increment(counter, by: platform)
    for cpu in 0..<4 {
      Thread.detachNewThread {
        machine.run(cpu: cpu) {
          for _ in 0..<50 {
            lock.lock()
            if code(window.submit(bytes)) != 0 { _ = failures.wrappingAddSeqCst(1) }
            lock.unlock()
          }
        }
        done.signal()
      }
    }
    for _ in 0..<4 { done.wait() }
    XCTAssertEqual(failures.loadSeqCst(), 0)
    let after = read(counter, bytes: 8)
    machine.run(cpu: 1) {
      XCTAssertEqual(window.submit(after).map { number($0, 16, 8) }, 200)
      XCTAssertTrue(machine.unmapDeviceMemory(mapping))
      XCTAssertNil(window.submit(after))
    }
  }

  // MARK: Resets

  func testAResetRestartsTheTPMAndASoftRebootDoesNot() throws {
    let domain = try makeDomain()
    let window = Window(domain.rootOfTrust)
    let digest = [UInt8](repeating: 3, count: 32)
    XCTAssertEqual(code(window.submit(define(counter, attributes: platformCounter, bytes: 8))), 0)
    XCTAssertEqual(code(window.submit(define(lockable, attributes: lockableCounter, bytes: 8))), 0)
    XCTAssertEqual(code(window.submit(changePlatformAuthorization(from: [], to: [8]))), 0)

    var machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertEqual(code(window.submit(extend(10, digest))), 0)
    XCTAssertEqual(code(window.submit(increment(counter, by: platform, password: [8]))), 0)
    XCTAssertEqual(code(window.submit(increment(lockable, by: lockable))), 0)
    XCTAssertEqual(code(window.submit(writeLock(lockable))), 0)
    let measured = try pcr(window, 10)
    let event = try XCTUnwrap(window.submit(startSequence(0x0010)))
    let sequence = UInt32(number(event, 10, 4))

    // Into the next kernel without firmware: the measurements, the lock
    // and the authorization are what they were.
    let refusal = machine.run(cpu: 0) {
      _ = machine.maskInterrupts()
      return machine.enterKernel(blockAddress: 1, quiesceStarted: 0)
    }
    XCTAssertEqual(refusal, .some(nil))
    XCTAssertTrue(machine.powerOff())
    machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertEqual(try pcr(window, 10), measured)
    XCTAssertNotEqual(code(window.submit(increment(lockable, by: lockable))), 0)
    XCTAssertNotEqual(code(window.submit(increment(counter, by: platform))), 0)
    XCTAssertEqual(code(window.submit(update(sequence, [1]))), 0)

    // A command half sent when the machine resets is gone with the reset.
    domain.rootOfTrust.store(offset: 0, width: 1, value: 0x02)
    domain.rootOfTrust.store(offset: 0x18, width: 1, value: 0x40)
    domain.rootOfTrust.store(offset: 0x24, width: 1, value: 0x80)
    for kind in [HostedResetKind.warm, .cold] {
      XCTAssertTrue(machine.reset(kind))
      XCTAssertTrue(machine.powerOff())
      XCTAssertEqual(window.status, .max)
      XCTAssertEqual(try pcr(window, 10), [UInt8](repeating: 0, count: 32))
      XCTAssertEqual(try pcr(window, 17), [UInt8](repeating: 0xff, count: 32))
      // What is non-volatile stayed; the lock for the boot, the changed
      // authorization and the open sequence did not.
      XCTAssertEqual(try count(window, lockable), kind == .warm ? 1 : 2)
      XCTAssertEqual(code(window.submit(increment(lockable, by: lockable))), 0)
      XCTAssertEqual(code(window.submit(increment(counter, by: platform))), 0)
      XCTAssertNotEqual(code(window.submit(update(sequence, [1]))), 0)
      machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
      XCTAssertEqual(code(window.submit(extend(10, digest))), 0)
      XCTAssertEqual(try pcr(window, 10), measured)
      XCTAssertEqual(code(window.submit(writeLock(lockable))), 0)
      XCTAssertEqual(code(window.submit(changePlatformAuthorization(from: [], to: [8]))), 0)
    }
    XCTAssertEqual(try count(window, counter), 3)
  }

  func testNonVolatileMemoryIsFiniteAndARefusedIndexTakesNone() throws {
    let window = Window(try makeDomain().rootOfTrust)
    var defined: UInt32 = 0
    while code(window.submit(define(slot + defined, attributes: 0x4204_0004, bytes: 2048))) == 0 {
      defined += 1
      XCTAssertLessThan(defined, 10_000)
    }
    XCTAssertGreaterThan(defined, 0)
    // Full for a large index, and the refusal left room for a small one.
    XCTAssertNotEqual(
      code(window.submit(define(slot + defined, attributes: 0x4204_0004, bytes: 2048))), 0)
    XCTAssertEqual(code(window.submit(readPublic(slot + defined))), code(window.submit(readPublic(1 << 24))))
    XCTAssertEqual(code(window.submit(write(slot, [UInt8](repeating: 9, count: 1024)))), 0)
    let stored = try XCTUnwrap(window.submit(read(slot, bytes: 1024)))
    XCTAssertEqual(Array(stored[16..<1040]), [UInt8](repeating: 9, count: 1024))
  }
}

// MARK: Sessions, policies and sealed storage

/// A session as its caller holds it: the handle, the TPM's last nonce and
/// the session key.
private struct HeldSession {
  var handle: UInt32
  var nonce: [UInt8]
  var key: [UInt8] = []
}

/// A caller of one TPM, the model or the reference, that keeps what a
/// session needs and writes down every answer in a form two TPMs that
/// behave alike write alike.
private final class Caller {
  let submit: ([UInt8]) -> [UInt8]?
  var transcript: [String] = []
  private var nonces: UInt8 = 0

  init(_ submit: @escaping ([UInt8]) -> [UInt8]?) { self.submit = submit }

  private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

  /// A command without sessions or with passwords; the answer's code and,
  /// when asked, its bytes are written down.
  @discardableResult
  func plain(_ what: String, _ bytes: [UInt8], bytes exact: Bool = true) -> [UInt8] {
    let reply = submit(bytes) ?? []
    let answered = code(reply).map { String($0, radix: 16) } ?? "none"
    transcript.append("\(what): \(answered)" + (exact ? " " + hex(reply) : ""))
    return reply
  }

  func start(
    _ what: String, type: UInt8, bind: UInt32 = null, bindAuthorization: [UInt8] = [],
    nonceBytes: Int = 16, key: UInt32 = null, salt: [UInt8] = [], cipher: [UInt8] = [0, 0x10],
    hash: UInt16 = 0x000b
  ) -> HeldSession? {
    nonces &+= 1
    let nonceCaller = [UInt8](repeating: nonces, count: nonceBytes)
    let reply = submit(
      command(
        0x176, handles: [key, bind],
        sized(nonceCaller) + sized(salt) + [type] + cipher + big(UInt64(hash), 2))) ?? []
    guard code(reply) == 0, reply.count >= 16 else {
      transcript.append("\(what): \(code(reply).map { String($0, radix: 16) } ?? "none")")
      return nil
    }
    let handle = UInt32(number(reply, 10, 4))
    let nonce = Array(reply[16...])
    transcript.append("\(what): 0 handle \(String(handle, radix: 16)) nonce of \(nonce.count)")
    var session = HeldSession(handle: handle, nonce: nonce)
    if bind != null {
      session.key = HostedSHA256.authenticationCode(
        key: bindAuthorization,
        message: big(1, 4) + Array("ATH".utf8) + [0] + nonce + nonceCaller + big(256, 4))
    }
    return session
  }

  /// A policy command on a session.
  @discardableResult
  func policy(_ what: String, _ code: UInt32, _ session: HeldSession, _ parameters: [UInt8] = [])
    -> [UInt8]
  {
    plain(what, command(code, handles: [session.handle], parameters))
  }

  /// A command whose one authorization is `session`. `names` are the
  /// names of the handles; `secret` is the authorization value that goes
  /// into the key, `password` what is sent instead of a code. The answer's
  /// code, its parameters and whether the TPM signed it are written down.
  @discardableResult
  func authorized(
    _ what: String, _ code: UInt32, handles: [UInt32], names: [[UInt8]],
    _ parameters: [UInt8] = [], by session: inout HeldSession, secret: [UInt8]? = nil,
    password: [UInt8]? = nil, attributes: UInt8 = 1, answerSecret: [UInt8]? = nil,
    unsigned: Bool = false
  ) -> [UInt8]? {
    nonces &+= 1
    let nonceCaller = [UInt8](repeating: nonces, count: 16)
    let key = session.key + (secret ?? [])
    let hashed = HostedSHA256.digest(big(UInt64(code), 4) + names.flatMap { $0 } + parameters)
    var proof: [UInt8] = []
    if let password {
      proof = password
    } else if !(key.isEmpty && unsigned) {
      proof = HostedSHA256.authenticationCode(
        key: key, message: hashed + nonceCaller + session.nonce + [attributes])
    }
    let area = big(UInt64(session.handle), 4) + sized(nonceCaller) + [attributes] + sized(proof)
    let body = handles.flatMap { big(UInt64($0), 4) } + big(UInt64(area.count), 4) + area + parameters
    let reply = submit(big(0x8002, 2) + big(UInt64(10 + body.count), 4) + big(UInt64(code), 4) + body)
      ?? []
    guard TarwinArchHostedMachineTests.code(reply) == 0, reply.count >= 14 else {
      let answered = TarwinArchHostedMachineTests.code(reply).map { String($0, radix: 16) } ?? "none"
      transcript.append("\(what): \(answered)")
      return nil
    }
    let count = Int(number(reply, 10, 4))
    let answer = Array(reply[14..<14 + count])
    var at = 14 + count
    let nonce = Array(reply[at + 2..<at + 2 + Int(number(reply, at, 2))])
    at += 2 + nonce.count
    let returned = reply[at]
    let signature = Array(reply[at + 3..<at + 3 + Int(number(reply, at + 1, 2))])
    let answerKey = session.key + (answerSecret ?? secret ?? [])
    let expected: [UInt8] =
      proof.isEmpty || password != nil && answerKey.isEmpty
      ? []
      : HostedSHA256.authenticationCode(
        key: answerKey,
        message: HostedSHA256.digest(big(0, 4) + big(UInt64(code), 4) + answer) + nonce
          + nonceCaller + [returned])
    transcript.append(
      "\(what): 0 \(hex(answer)) attributes \(returned) nonce of \(nonce.count) "
        + (signature == expected ? "signed" : "not signed as expected (\(signature.count) bytes)"))
    session.nonce = nonce
    return answer
  }

  /// The name of an index, as the TPM gives it.
  func name(_ index: UInt32) -> [UInt8] {
    let reply = submit(readPublic(index)) ?? []
    guard code(reply) == 0 else { return [] }
    let area = Int(number(reply, 10, 2))
    return Array(reply[14 + area..<14 + area + Int(number(reply, 12 + area, 2))])
  }

  func digest(_ what: String, _ session: HeldSession) -> [UInt8] {
    let reply = policy(what, 0x189, session)
    return code(reply) == 0 ? Array(reply[12...]) : []
  }
}

private func handleName(_ handle: UInt32) -> [UInt8] { big(UInt64(handle), 4) }

private func selection(_ pcrs: [Int]) -> [UInt8] {
  var select = [UInt8](repeating: 0, count: 3)
  for pcr in pcrs { select[pcr / 8] |= 1 << UInt8(pcr % 8) }
  return big(1, 4) + big(0x000b, 2) + [3] + select
}

private func defineWithPolicy(
  _ index: UInt32, attributes: UInt32, bytes: Int, policy: [UInt8], authorization: [UInt8] = []
) -> [UInt8] {
  let area = big(UInt64(index), 4) + big(0x000b, 2) + big(UInt64(attributes), 4) + sized(policy)
    + big(UInt64(bytes), 2)
  return command(0x12a, handles: [platform], passwords: [[]], sized(authorization) + sized(area))
}

final class RootOfTrustSessionTests: XCTestCase {
  private let sealed: UInt32 = 0x0150_0010
  private let either: UInt32 = 0x0150_0011
  private let guarded: UInt32 = 0x0150_0012
  private let once: UInt32 = 0x0150_0013
  private let counter: UInt32 = 0x0150_0014
  private let latch: UInt32 = 0x0150_0015
  /// Platform-created and exempt from the lockout. Written with the
  /// index's password and read only under its policy, lockable against
  /// reading for the boot; read and written only under its policy; a
  /// counter the platform or the index's password advances.
  private let sealedIndex: UInt32 = 0xc208_0004
  private let policyIndex: UInt32 = 0x4208_0008
  private let platformCounter: UInt32 = 0x4204_0015
  private let nvRead: UInt32 = 0x14e
  private let nvWrite: UInt32 = 0x137
  private let nvIncrement: UInt32 = 0x134
  private let secret = Array("the volume key's wrapping".utf8)

  private func makeDomain() throws -> HostedResetDomain {
    try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
  }

  private func readParameters(_ bytes: Int) -> [UInt8] { big(UInt64(bytes), 2) + big(0, 2) }

  /// Everything the model does with sessions, in an order a TPM that
  /// behaves like the reference answers one way.
  private func exercise(_ tpm: Caller) {
    let measurement = [UInt8](repeating: 0x21, count: 32)
    let later = [UInt8](repeating: 0x22, count: 32)
    tpm.plain("measure", extend(10, measurement))

    // What a policy of PCR 10 as it is now comes to.
    guard let trial = tpm.start("a trial session", type: 3) else { return }
    tpm.policy("assert the PCR on trial", 0x17f, trial, sized([]) + selection([10]))
    let now = tpm.digest("the policy", trial)
    tpm.policy("restart the trial", 0x180, trial)
    _ = tpm.digest("an empty policy", trial)

    // Sealed storage: written by password, read only in this measured state.
    tpm.plain(
      "define the sealed index",
      defineWithPolicy(sealed, attributes: sealedIndex, bytes: secret.count, policy: now))
    tpm.plain("seal", write(sealed, secret))
    tpm.plain("read it by password", read(sealed, bytes: secret.count))
    let sealedName = tpm.name(sealed)
    let names = [sealedName, sealedName]
    guard var session = tpm.start("a policy session", type: 1) else { return }
    tpm.authorized(
      "read before the policy is satisfied", nvRead, handles: [sealed, sealed], names: names,
      readParameters(secret.count), by: &session)
    tpm.policy(
      "assert other values", 0x17f, session,
      sized([UInt8](repeating: 1, count: 32)) + selection([10]))
    tpm.policy("assert the PCR", 0x17f, session, sized([]) + selection([10]))
    _ = tpm.digest("the session's policy", session)
    tpm.authorized(
      "unseal", nvRead, handles: [sealed, sealed], names: names, readParameters(secret.count),
      by: &session)
    tpm.authorized(
      "unseal again on the spent session", nvRead, handles: [sealed, sealed], names: names,
      readParameters(secret.count), by: &session)
    tpm.policy("assert the PCR again", 0x17f, session, sized([]) + selection([10]))
    tpm.authorized(
      "write under a policy the index does not write by", nvWrite, handles: [sealed, sealed],
      names: names, sized([1]) + big(0, 2), by: &session)
    tpm.authorized(
      "unseal without a code", nvRead, handles: [sealed, sealed], names: names,
      readParameters(secret.count), by: &session, unsigned: true)

    // The measured state moves on: the assertion made before is stale,
    // and one made after does not match what the index was sealed to.
    tpm.policy("assert the PCR once more", 0x17f, session, sized([]) + selection([10]))
    tpm.plain("measure more", extend(10, later))
    tpm.authorized(
      "unseal after the PCR changed", nvRead, handles: [sealed, sealed], names: names,
      readParameters(secret.count), by: &session)
    tpm.policy("assert the changed PCR on the stale session", 0x17f, session, sized([]) + selection([10]))
    tpm.policy("restart", 0x180, session)
    tpm.policy("assert the changed PCR", 0x17f, session, sized([]) + selection([10]))
    tpm.authorized(
      "unseal in another measured state", nvRead, handles: [sealed, sealed], names: names,
      readParameters(secret.count), by: &session)

    // Either of two measured states (an update's old and new kernel).
    tpm.policy("assert the new PCR on trial", 0x17f, trial, sized([]) + selection([10]))
    let after = tpm.digest("the new policy", trial)
    tpm.policy("one branch", 0x171, trial, big(1, 4) + sized(now))
    tpm.policy("either on trial", 0x171, trial, big(2, 4) + sized(now) + sized(after))
    let both = tpm.digest("the policy of either", trial)
    tpm.plain(
      "define an index for either state",
      defineWithPolicy(either, attributes: policyIndex, bytes: 8, policy: both))
    let eitherName = tpm.name(either)
    tpm.policy("restart", 0x180, session)
    tpm.policy("either before any assertion", 0x171, session, big(2, 4) + sized(now) + sized(after))
    tpm.policy("assert the PCR", 0x17f, session, sized([]) + selection([10]))
    tpm.policy("either", 0x171, session, big(2, 4) + sized(now) + sized(after))
    tpm.authorized(
      "write under either", nvWrite, handles: [either, either], names: [eitherName, eitherName],
      sized([1, 2, 3, 4, 5, 6, 7, 8]) + big(0, 2), by: &session)
    let writtenName = tpm.name(either)
    tpm.policy("assert the PCR", 0x17f, session, sized([]) + selection([10]))
    tpm.policy("either", 0x171, session, big(2, 4) + sized(now) + sized(after))
    tpm.authorized(
      "read under either", nvRead, handles: [either, either], names: [writtenName, writtenName],
      readParameters(8), by: &session)

    // A policy of one command and the index's authorization.
    let word = Array("index word".utf8)
    tpm.policy("restart the trial", 0x180, trial)
    tpm.policy("a command on trial", 0x16c, trial, big(UInt64(nvRead), 4))
    tpm.policy("another command", 0x16c, trial, big(UInt64(nvWrite), 4))
    tpm.policy("no command", 0x16c, trial, big(0x7fff, 4))
    tpm.policy("the authorization on trial", 0x16b, trial)
    let reading = tpm.digest("the policy of reading with the authorization", trial)
    tpm.plain(
      "define a guarded index",
      defineWithPolicy(
        guarded, attributes: policyIndex | 1 << 2, bytes: 4, policy: reading, authorization: word))
    tpm.plain("write it by password", write(guarded, [9, 8, 7, 6], password: word))
    let guardedName = tpm.name(guarded)
    let guardedNames = [guardedName, guardedName]
    tpm.policy("restart", 0x180, session)
    tpm.policy("the command", 0x16c, session, big(UInt64(nvRead), 4))
    tpm.policy("the authorization", 0x16b, session)
    tpm.authorized(
      "read without the authorization", nvRead, handles: [guarded, guarded], names: guardedNames,
      readParameters(4), by: &session)
    tpm.authorized(
      "read with it", nvRead, handles: [guarded, guarded], names: guardedNames,
      readParameters(4), by: &session, secret: word)
    tpm.policy("the command", 0x16c, session, big(UInt64(nvRead), 4))
    tpm.policy("the password", 0x18c, session)
    tpm.authorized(
      "read with a wrong password", nvRead, handles: [guarded, guarded], names: guardedNames,
      readParameters(4), by: &session, password: [1])
    tpm.authorized(
      "read with the password", nvRead, handles: [guarded, guarded], names: guardedNames,
      readParameters(4), by: &session, password: word)
    tpm.policy("the command", 0x16c, session, big(UInt64(nvRead), 4))
    tpm.policy("the authorization", 0x16b, session)
    tpm.authorized(
      "another command than the policy's", nvWrite, handles: [guarded, guarded],
      names: guardedNames, sized([1]) + big(0, 2), by: &session, secret: word)

    // A policy of an index never written: written once.
    tpm.policy("restart the trial", 0x180, trial)
    tpm.policy("unwritten on trial", 0x18f, trial, [0])
    tpm.policy("written as well", 0x18f, trial, [1])
    tpm.policy("neither", 0x18f, trial, [2])
    let unwritten = tpm.digest("the policy of an unwritten index", trial)
    tpm.plain(
      "define a write-once index",
      defineWithPolicy(once, attributes: policyIndex | 1 << 18, bytes: 2, policy: unwritten))
    var onceName = tpm.name(once)
    tpm.policy("restart", 0x180, session)
    tpm.policy("unwritten", 0x18f, session, [0])
    tpm.authorized(
      "write it once", nvWrite, handles: [once, once], names: [onceName, onceName],
      sized([5, 5]) + big(0, 2), by: &session)
    onceName = tpm.name(once)
    tpm.policy("unwritten", 0x18f, session, [0])
    tpm.authorized(
      "write it twice", nvWrite, handles: [once, once], names: [onceName, onceName],
      sized([6, 6]) + big(0, 2), by: &session)
    tpm.plain("what it holds", read(once, bytes: 2))

    // A policy session on what has no policy; a trial session as one.
    tpm.plain("define a counter", define(counter, attributes: platformCounter, bytes: 8))
    let counterName = tpm.name(counter)
    tpm.authorized(
      "a policy session for the platform", nvIncrement, handles: [platform, counter],
      names: [handleName(platform), counterName], by: &session)
    var onTrial = trial
    tpm.authorized(
      "a trial session authorizing", nvRead, handles: [sealed, sealed], names: names,
      readParameters(secret.count), by: &onTrial)
    tpm.plain("a policy command on no session", command(0x189, handles: [0x0300_0002]))
    tpm.plain("a policy command on a hierarchy", command(0x189, handles: [platform]))

    // Authenticated sessions: the platform's authorization never crosses
    // the bus.
    let first = Array("platform word".utf8)
    let second = Array("another platform word".utf8)
    tpm.plain("set the platform's authorization", changePlatformAuthorization(from: [], to: first))
    guard var signing = tpm.start("an authenticated session", type: 0) else { return }
    tpm.plain("a policy command on it", command(0x189, handles: [signing.handle]))
    tpm.authorized(
      "advance without the authorization", nvIncrement, handles: [platform, counter],
      names: [handleName(platform), counterName], by: &signing)
    tpm.authorized(
      "advance", nvIncrement, handles: [platform, counter],
      names: [handleName(platform), counterName], by: &signing, secret: first)
    let advanced = tpm.name(counter)
    tpm.authorized(
      "advance signing other parameters", nvIncrement, handles: [platform, counter],
      names: [handleName(platform), counterName], by: &signing, secret: first)
    tpm.authorized(
      "advance again", nvIncrement, handles: [platform, counter],
      names: [handleName(platform), advanced], by: &signing, secret: first)
    tpm.authorized(
      "change the authorization", 0x129, handles: [platform], names: [handleName(platform)],
      sized(second), by: &signing, secret: first, answerSecret: second)
    tpm.authorized(
      "advance by the old one", nvIncrement, handles: [platform, counter],
      names: [handleName(platform), advanced], by: &signing, secret: first)
    tpm.authorized(
      "advance by the new one", nvIncrement, handles: [platform, counter],
      names: [handleName(platform), advanced], by: &signing, secret: second)
    tpm.authorized(
      "extend in the session", 0x182, handles: [11], names: [handleName(11)],
      big(1, 4) + big(0x000b, 2) + measurement, by: &signing)
    tpm.authorized(
      "attributes this TPM gives no session", nvIncrement, handles: [platform, counter],
      names: [handleName(platform), advanced], by: &signing, secret: second, attributes: 0x09)
    tpm.authorized(
      "advance and end the session", nvIncrement, handles: [platform, counter],
      names: [handleName(platform), advanced], by: &signing, secret: second, attributes: 0)
    tpm.authorized(
      "advance on the ended session", nvIncrement, handles: [platform, counter],
      names: [handleName(platform), advanced], by: &signing, secret: second)
    tpm.plain("the count", read(counter, bytes: 8))

    // A session bound to the platform does not ask for its authorization
    // again, and asks for another entity's.
    if var bound = tpm.start("a bound session", type: 0, bind: platform, bindAuthorization: second) {
      tpm.authorized(
        "advance in the bound session", nvIncrement, handles: [platform, counter],
        names: [handleName(platform), advanced], by: &bound)
      tpm.authorized(
        "advance by the index without its authorization", nvIncrement,
        handles: [counter, counter], names: [advanced, advanced], by: &bound, secret: [1])
      tpm.authorized(
        "advance by the index", nvIncrement, handles: [counter, counter],
        names: [advanced, advanced], by: &bound, secret: [])
      tpm.plain("end it", command(0x165, big(UInt64(bound.handle), 4)))
      tpm.plain("end it twice", command(0x165, big(UInt64(bound.handle), 4)))
    }

    // Locked against reading for the boot, and deleted.
    tpm.policy("restart", 0x180, session)
    tpm.plain(
      "lock the sealed index against reading",
      command(0x14f, handles: [platform, sealed], passwords: [second]))
    tpm.plain(
      "lock it as its writer", command(0x14f, handles: [sealed, sealed], passwords: [[]]))
    tpm.plain("lock one that cannot be", command(0x14f, handles: [platform, counter], passwords: [second]))
    tpm.plain("delete the index for either", command(0x122, handles: [platform, either], passwords: [second]))
    tpm.plain("its public area", readPublic(either))
    tpm.plain("delete it twice", command(0x122, handles: [platform, either], passwords: [second]))
    tpm.plain(
      "delete with a wrong password", command(0x122, handles: [platform, once], passwords: [[]]))
    tpm.plain(
      "delete a platform index as the owner",
      command(0x122, handles: [0x4000_0001, once], passwords: [[]]))

    // An index of either state, locked against reading once it was read.
    tpm.plain(
      "define a latched index",
      defineWithPolicy(latch, attributes: policyIndex | 1 << 31, bytes: 4, policy: both))
    for step in ["write", "read", "lock", "read locked", "lock twice", "write locked"] {
      let name = tpm.name(latch)
      tpm.policy("assert the PCR", 0x17f, session, sized([]) + selection([10]))
      tpm.policy("either", 0x171, session, big(2, 4) + sized(now) + sized(after))
      switch step {
      case "write", "write locked":
        tpm.authorized(
          "\(step) the latched index", nvWrite, handles: [latch, latch], names: [name, name],
          sized([4, 3, 2, 1]) + big(0, 2), by: &session)
      case "read", "read locked":
        tpm.authorized(
          "\(step) the latched index", nvRead, handles: [latch, latch], names: [name, name],
          readParameters(4), by: &session)
      default:
        tpm.authorized(
          "\(step) the latched index", 0x14f, handles: [latch, latch], names: [name, name],
          by: &session)
      }
      tpm.policy("restart", 0x180, session)
    }
    tpm.plain("its public area", readPublic(latch))

    // Sessions are few, and starting one has rules.
    _ = tpm.start("a nonce too short", type: 1, nonceBytes: 8)
    _ = tpm.start("a kind of session there is none of", type: 2)
    _ = tpm.start("a salt without a key", type: 1, salt: [1, 2, 3])
    _ = tpm.start("a key that is not loaded", type: 1, key: 0x8000_0001, salt: [1])
    _ = tpm.start("bound to no index", type: 0, bind: either)
    var held: [HeldSession] = []
    for number in 0..<3 {
      guard let more = tpm.start("session \(number)", type: 1) else { break }
      held.append(more)
    }
    for more in held { tpm.plain("end one", command(0x165, big(UInt64(more.handle), 4))) }
    tpm.plain("end the policy session", command(0x165, big(UInt64(session.handle), 4)))
    tpm.plain("end the trial session", command(0x165, big(UInt64(trial.handle), 4)))
    tpm.policy("a command on the ended session", 0x180, session)
  }

  /// Sessions, policies and the sealed index answer as `swtpm` answers.
  func testSessionsAndPoliciesAnswerAsTheReferenceDoes() throws {
    guard let reference = try SoftwareTPM() else {
      throw XCTSkip("no swtpm on PATH to compare against")
    }
    let window = Window(try makeDomain().rootOfTrust)
    let ours = Caller { window.submit($0) }
    let theirs = Caller { reference.submit($0) }
    exercise(ours)
    exercise(theirs)
    XCTAssertEqual(ours.transcript.count, theirs.transcript.count)
    for (step, lines) in zip(ours.transcript, theirs.transcript).enumerated() {
      XCTAssertEqual(lines.0, lines.1, "step \(step + 1)")
    }
  }

  private func refused(_ tpm: Caller) -> String? {
    tpm.transcript.last.flatMap { $0.split(separator: " ").last }.map(String.init)
  }

  /// Section 5.2, sealed storage: what was sealed to a measured boot is
  /// read only in a boot measured the same, by a session of that boot,
  /// and a lock against reading holds until the next reset.
  func testASealedIndexIsReadOnlyInTheBootItWasSealedTo() throws {
    let domain = try makeDomain()
    let window = Window(domain.rootOfTrust)
    let tpm = Caller { window.submit($0) }
    let measurement = [UInt8](repeating: 0x31, count: 32)
    let pcr = sized([]) + selection([10])
    var machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertEqual(code(tpm.plain("measure", extend(10, measurement))), 0)
    let trial = try XCTUnwrap(tpm.start("trial", type: 3))
    XCTAssertEqual(code(tpm.policy("assert", 0x17f, trial, pcr)), 0)
    let policy = tpm.digest("policy", trial)
    XCTAssertEqual(
      code(tpm.plain("define", defineWithPolicy(sealed, attributes: sealedIndex, bytes: secret.count, policy: policy))), 0)
    XCTAssertEqual(code(tpm.plain("seal", write(sealed, secret))), 0)
    let name = tpm.name(sealed)
    func unseal(_ session: inout HeldSession) -> [UInt8]? {
      tpm.authorized(
        "unseal", nvRead, handles: [sealed, sealed], names: [name, name],
        readParameters(secret.count), by: &session)
    }
    var session = try XCTUnwrap(tpm.start("session", type: 1))
    XCTAssertEqual(code(tpm.policy("assert", 0x17f, session, pcr)), 0)
    XCTAssertEqual(unseal(&session), sized(secret))

    // Into the next kernel without firmware: the session and what it
    // asserted are still there, and so is the measured state.
    XCTAssertEqual(code(tpm.policy("assert", 0x17f, session, pcr)), 0)
    let refusal = machine.run(cpu: 0) {
      _ = machine.maskInterrupts()
      return machine.enterKernel(blockAddress: 1, quiesceStarted: 0)
    }
    XCTAssertEqual(refusal, .some(nil))
    XCTAssertTrue(machine.powerOff())
    machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertEqual(unseal(&session), sized(secret))

    for kind in [HostedResetKind.warm, .cold] {
      XCTAssertTrue(machine.reset(kind))
      XCTAssertTrue(machine.powerOff())
      machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
      // The sessions of the boot before are gone.
      XCTAssertNotEqual(code(tpm.policy("assert", 0x17f, session, pcr)), 0)
      XCTAssertNotEqual(code(tpm.policy("assert", 0x17f, trial, pcr)), 0)
      session = try XCTUnwrap(tpm.start("session", type: 1))
      // Nothing measured yet: the policy is another one.
      XCTAssertEqual(code(tpm.policy("assert", 0x17f, session, pcr)), 0)
      XCTAssertNil(unseal(&session))
      // An extend after the assertion is noticed even when it is the
      // first of the boot.
      XCTAssertEqual(code(tpm.policy("restart", 0x180, session)), 0)
      XCTAssertEqual(code(tpm.policy("assert", 0x17f, session, pcr)), 0)
      XCTAssertEqual(code(tpm.plain("measure", extend(10, measurement))), 0)
      XCTAssertNil(unseal(&session))
      XCTAssertEqual(refused(tpm), "128")
      // Measured as it was when sealed.
      XCTAssertEqual(code(tpm.policy("restart", 0x180, session)), 0)
      XCTAssertEqual(code(tpm.policy("assert", 0x17f, session, pcr)), 0)
      XCTAssertEqual(unseal(&session), sized(secret))
      // Locked for the rest of the boot.
      XCTAssertEqual(code(tpm.policy("assert", 0x17f, session, pcr)), 0)
      XCTAssertNotNil(
        tpm.authorized("lock", 0x14f, handles: [sealed, sealed], names: [name, name], by: &session))
      XCTAssertEqual(code(tpm.policy("assert", 0x17f, session, pcr)), 0)
      XCTAssertNil(unseal(&session))
      XCTAssertEqual(code(tpm.plain("by password", read(sealed, bytes: secret.count))) == 0, false)
    }
    // A boot measured otherwise never reads it.
    XCTAssertTrue(machine.reset(.cold))
    XCTAssertTrue(machine.powerOff())
    machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertEqual(code(tpm.plain("measure", extend(10, [UInt8](repeating: 0x32, count: 32)))), 0)
    session = try XCTUnwrap(tpm.start("session", type: 1))
    XCTAssertEqual(code(tpm.policy("assert", 0x17f, session, pcr)), 0)
    XCTAssertNil(unseal(&session))
    XCTAssertTrue(machine.reset(.cold))
    XCTAssertTrue(machine.powerOff())
  }
}
