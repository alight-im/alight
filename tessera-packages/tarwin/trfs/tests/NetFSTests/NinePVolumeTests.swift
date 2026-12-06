import TarwinFsWire
import TarwinNetFS
import TarwinReadOnlyFS
import XCTest

final class NinePWireTests: XCTestCase {
  func testFrameAndStatRoundTrip() throws {
    let payload = [UInt8](1...9)
    let frame = try NinePWire.frame(.tRead, tag: 0x2341, payload: payload)
    XCTAssertEqual(Array(frame[0..<4]), [16, 0, 0, 0])
    XCTAssertEqual(frame[4], NinePMessageType.tRead.rawValue)
    XCTAssertEqual(Array(frame[5..<7]), [0x41, 0x23])
    let (type, tag, decodedPayload) = try NinePWire.frameTypeTagPayload(frame)
    XCTAssertEqual(type, .tRead)
    XCTAssertEqual(tag, 0x2341)
    XCTAssertEqual(decodedPayload, payload)

    let stat = NinePStat(
      type: 7, device: 8, qid: NinePQid(type: 0x80, version: 9, path: 0x1122_3344_5566_7788),
      mode: NineP.dmDir | 0o750, atime: 10, mtime: 11, length: 12,
      name: Array("name".utf8), uid: Array("user".utf8), gid: Array("group".utf8),
      muid: Array("mtime-user".utf8))
    let encoded = try NinePWire.stat(stat)
    let (decoded, used) = try NinePWire.statFromDirectory(encoded + [99, 98])
    XCTAssertEqual(decoded, stat)
    XCTAssertEqual(used, encoded.count)

    // Outside directory data 9P wraps stat as a variable-length datum and
    // therefore repeats the size. This is the interoperability shape whose
    // outer count is the whole directory-style record length.
    let statPayload = try NinePWire.statPayload(stat)
    XCTAssertEqual(Int(NinePWire.readU16(statPayload, 0)), encoded.count)
    XCTAssertEqual(Int(NinePWire.readU16(statPayload, 2)), encoded.count - 2)
    let (payloadStat, payloadUsed) = try NinePWire.statPayloadFrom(statPayload)
    XCTAssertEqual(payloadStat, stat)
    XCTAssertEqual(payloadUsed, statPayload.count)
  }

  func testRejectsMalformedFrameAndStat() throws {
    XCTAssertThrowsError(try NinePWire.frameTypeTagPayload([1, 2, 3]))
    XCTAssertThrowsError(try NinePWire.statFromDirectory([1, 0, 1, 2, 3]))
  }
}

final class NinePVolumeTests: XCTestCase {
  private func volume(maximumMessageBytes: Int = 64 * 1024, linux: Bool = false) throws
    -> (NinePVolume, FakeNinePServerTransport)
  {
    let transport = FakeNinePServerTransport()
    transport.linux = linux
    let client = NinePClient(transport: transport)
    let mounted = try NinePVolume(
      client: client, user: Array("tarwin".utf8), maximumMessageBytes: maximumMessageBytes)
    return (mounted, transport)
  }

  func testCreateWriteReadEnumerateRenameResizeRemove() throws {
    let (volume, _) = try volume()
    let directory = try volume.create(parent: volume.root, name: Array("dir".utf8), directory: true)
    let file = try volume.create(parent: directory, name: Array("file".utf8), directory: false)

    XCTAssertEqual(try volume.write(file, offset: 0, bytes: Array("hello".utf8)), 5)
    XCTAssertEqual(try volume.write(file, offset: .max, bytes: Array(" world".utf8)), 6)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 64), Array("hello world".utf8))
    XCTAssertEqual(try volume.attributes(file).size, 11)

    let first = try XCTUnwrap(try volume.entry(parent: directory, index: 0))
    XCTAssertEqual(first.name, Array("file".utf8))
    XCTAssertEqual(first.id, file)
    XCTAssertNil(try volume.entry(parent: directory, index: 1))

    try volume.rename(
      parent: directory, name: Array("file".utf8), to: directory, newName: Array("renamed".utf8),
      mode: .noReplace)
    XCTAssertThrowsError(try volume.lookup(parent: directory, name: Array("file".utf8)))
    XCTAssertEqual(try volume.lookup(parent: directory, name: Array("renamed".utf8)), file)

    try volume.resize(file, to: 5)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 64), Array("hello".utf8))
    try volume.resize(file, to: 8)
    XCTAssertEqual(try volume.read(file, offset: 5, count: 3), [0, 0, 0])

    try volume.remove(parent: directory, name: Array("renamed".utf8))
    XCTAssertThrowsError(try volume.attributes(file))
  }

  func testRejectsDuplicateAndCrossDirectoryRename() throws {
    let (volume, _) = try volume()
    let a = try volume.create(parent: volume.root, name: Array("a".utf8), directory: true)
    let b = try volume.create(parent: volume.root, name: Array("b".utf8), directory: true)
    _ = try volume.create(parent: a, name: Array("same".utf8), directory: false)
    XCTAssertThrowsError(try volume.create(parent: a, name: Array("same".utf8), directory: false)) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .exists)
    }
    XCTAssertThrowsError(
      try volume.rename(
        parent: a, name: Array("same".utf8), to: b, newName: Array("moved".utf8), mode: .replace)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
  }

  /// A small negotiated message size forces the volume to respect both the
  /// frame overhead and the server iounit. Data beyond one message still has
  /// correct positional semantics because callers can issue successive A.5
  /// writes; append, which may not be split, refuses beyond one transaction.
  func testSmallMessageBoundAndScaleDirectory() throws {
    let (volume, transport) = try volume(maximumMessageBytes: 128)
    let directory = try volume.create(parent: volume.root, name: Array("many".utf8), directory: true)
    for index in 0..<120 {
      let name = Array(String(format: "f%03d", index).utf8)
      let file = try volume.create(parent: directory, name: name, directory: false)
      XCTAssertEqual(try volume.write(file, offset: 0, bytes: [UInt8(index)]), 1)
    }
    var seen = 0
    while try volume.entry(parent: directory, index: UInt64(seen)) != nil { seen += 1 }
    XCTAssertEqual(seen, 120)
    XCTAssertGreaterThan(transport.framesSeen, 200)

    let file = try volume.create(parent: directory, name: Array("data".utf8), directory: false)
    let input = [UInt8](repeating: 0xa5, count: 300)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: input), input.count)
    XCTAssertEqual(try volume.read(file, offset: 0, count: input.count), input)
    // Append has stronger semantics: because base 9P cannot atomically write
    // more than one maximum message in one transaction, too-large append is
    // refused before any prefix is published.
    XCTAssertThrowsError(try volume.write(file, offset: .max, bytes: input)) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .noSpace)
    }
    XCTAssertEqual(try volume.attributes(file).size, UInt64(input.count))
  }

  /// Exercises the negotiated 9P2000.L dialect end to end through wire-level
  /// frames: getattr supplies size/type, readdir supplies enumeration,
  /// lcreate/lopen write data, setattr resizes, renameat crosses directories,
  /// statfs answers capacity and fsync completes the A.5 sync request.
  func testLinuxDialectOperationsAndStatistics() throws {
    let (volume, _) = try volume(linux: true)
    let source = try volume.create(parent: volume.root, name: Array("source".utf8), directory: true)
    let destination = try volume.create(parent: volume.root, name: Array("destination".utf8), directory: true)
    let file = try volume.create(parent: source, name: Array("file".utf8), directory: false)

    XCTAssertEqual(try volume.write(file, offset: 0, bytes: Array("linux".utf8)), 5)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 20), Array("linux".utf8))
    XCTAssertEqual(try volume.attributes(file).size, 5)
    XCTAssertEqual(try volume.entry(parent: source, index: 0)?.id, file)

    try volume.resize(file, to: 3)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 20), Array("lin".utf8))
    try volume.rename(
      parent: source, name: Array("file".utf8), to: destination, newName: Array("moved".utf8),
      mode: .replace)
    XCTAssertEqual(try volume.lookup(parent: destination, name: Array("moved".utf8)), file)

    let statistics = try volume.statistics()
    XCTAssertEqual(statistics.blockBytes, 4096)
    XCTAssertEqual(statistics.totalBlocks, 1024)
    XCTAssertEqual(statistics.maxNameBytes, 255)
    XCTAssertNoThrow(try volume.sync())
  }

  func testLinuxErrorsAndDirectoryScale() throws {
    let (volume, _) = try volume(maximumMessageBytes: 256, linux: true)
    XCTAssertThrowsError(try volume.lookup(parent: volume.root, name: Array("missing".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .notFound)
    }
    let directory = try volume.create(parent: volume.root, name: Array("many".utf8), directory: true)
    for index in 0..<100 {
      _ = try volume.create(
        parent: directory, name: Array(String(format: "n%03d", index).utf8), directory: false)
    }
    var count = 0
    while try volume.entry(parent: directory, index: UInt64(count)) != nil { count += 1 }
    XCTAssertEqual(count, 100)
  }

  func testTransportFailureIsTerminal() throws {
    let (volume, transport) = try volume()
    let file = try volume.create(parent: volume.root, name: Array("loss".utf8), directory: false)
    transport.failTransport = true
    XCTAssertThrowsError(try volume.read(file, offset: 0, count: 1))
    XCTAssertTrue(volume.broken)
  }

  func testUnsupportedOperationsRemainTruthful() throws {
    let (volume, _) = try volume()
    // Base 9P has no volume-wide durability or capacity transaction.
    XCTAssertThrowsError(try volume.sync()) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(try volume.statistics()) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
  }
}

private struct MemoryShares: ReadOnlyShares {
  var input: [UInt64: [UInt8]] = [:]
  var output: [UInt64: [UInt8]] = [:]
  mutating func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? {
    guard let bytes = input[share], bytes.count == Int(length) else { return nil }
    return bytes
  }
  mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard bytes.count <= Int(capacity) else { return false }
    output[share] = bytes
    return true
  }
}

final class NinePRingIntegrationTests: XCTestCase {
  /// Drives the real generic writable A.5 handler, not convenience volume
  /// methods: exact input/output shares cross the same boundary the kernel
  /// ring server uses.
  func testWritableRingHandlerCreateAndAttributes() throws {
    let transport = FakeNinePServerTransport()
    let client = NinePClient(transport: transport)
    let mounted = try NinePVolume(client: client, user: Array("tarwin".utf8))
    var handler = NinePRequestHandler(mounted)
    var shares = MemoryShares()
    let name = Array("ring-dir".utf8)
    shares.input[1] = name

    let create = FsRecord(
      op: .create, id: 1, node: mounted.root, other: 0, offset: 2, input: 1, output: 2,
      inputBytes: UInt32(name.count), outputBytes: 8)
    let created = handler.handle(create, shares: &shares)
    XCTAssertEqual(created.0, .ok)
    XCTAssertEqual(created.1, 8)
    let idBytes = try XCTUnwrap(shares.output[2])
    var id: UInt64 = 0
    for index in 0..<8 { id |= UInt64(idBytes[index]) << (UInt64(index) * 8) }
    XCTAssertNotEqual(id, 0)

    let attributes = FsRecord(
      op: .getAttributes, id: 2, node: id, other: 0, offset: 0, input: 0, output: 3,
      inputBytes: 0, outputBytes: 280)
    let answered = handler.handle(attributes, shares: &shares)
    XCTAssertEqual(answered.0, .ok)
    let entry = try XCTUnwrap(FsEntry(bytes: try XCTUnwrap(shares.output[3])))
    XCTAssertEqual(entry.id, id)
    XCTAssertEqual(entry.type, .directory)
    XCTAssertEqual(entry.name, name)
  }
}
