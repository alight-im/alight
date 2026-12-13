import TarwinFsWire
import TarwinReadOnlyFS
import XCTest

/// A backing volume that records directory-entry names reaching it and
/// returns the extended-attribute list a test installs. Operations outside
/// a test's question answer unsupported after that recording.
private final class WireVolume: WritableVolume {
  var broken = false
  var wrote = false
  var names: [[UInt8]] = []
  var entryNames: [[UInt8]] = []

  func fail() { broken = true }
  func trim() {}
  func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64 {
    entryNames.append(name)
    throw FsFailure(.unsupported)
  }
  func attributes(_ id: UInt64) throws -> FsEntry { throw FsFailure(.unsupported) }
  func entry(parent: UInt64, index: UInt64) throws -> FsEntry? { throw FsFailure(.unsupported) }
  func read(_ id: UInt64, offset: UInt64, count: Int) throws -> [UInt8] {
    throw FsFailure(.unsupported)
  }
  func write(_ id: UInt64, offset: UInt64, bytes: [UInt8]) throws -> Int {
    throw FsFailure(.unsupported)
  }
  func resize(_ id: UInt64, to size: UInt64) throws { throw FsFailure(.unsupported) }
  func create(parent: UInt64, name: [UInt8], directory: Bool) throws -> UInt64 {
    entryNames.append(name)
    throw FsFailure(.unsupported)
  }
  func remove(parent: UInt64, name: [UInt8]) throws {
    entryNames.append(name)
    throw FsFailure(.unsupported)
  }
  func rename(
    parent: UInt64, name: [UInt8], to destination: UInt64, newName: [UInt8], mode: FsRenameMode
  ) throws {
    entryNames.append(name)
    entryNames.append(newName)
    throw FsFailure(.unsupported)
  }
  func link(_ id: UInt64, into directory: UInt64, name: [UInt8]) throws {
    entryNames.append(name)
    throw FsFailure(.unsupported)
  }
  func symbolicLink(parent: UInt64, name: [UInt8], target: [UInt8]) throws -> UInt64 {
    entryNames.append(name)
    throw FsFailure(.unsupported)
  }
  func sync() throws { throw FsFailure(.unsupported) }
  func statistics() throws -> FsVolumeStatistics { throw FsFailure(.unsupported) }
  func listXattr(_ id: UInt64) throws -> [[UInt8]] { names }
}

private struct XattrShares: ReadOnlyShares {
  var inputBytes: [UInt8] = []
  var stored: [UInt8]?

  mutating func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? {
    Int(length) == inputBytes.count ? inputBytes : nil
  }
  mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard bytes.count <= Int(capacity) else { return false }
    stored = bytes
    return true
  }
}

final class WritableHandlerXattrTests: XCTestCase {
  private func serveList(_ names: [[UInt8]]) throws -> (FsStatus, UInt32, [UInt8]?) {
    let volume = WireVolume()
    volume.names = names
    var handler = WritableRequestHandler(volume)
    var shares = XattrShares()
    let record = FsRecord(
      op: .listXattr, id: 7, node: 1, other: 0, offset: 0,
      input: 0, output: 3, inputBytes: 0, outputBytes: 128)
    let (status, produced) = handler.handle(record, shares: &shares)
    return (status, produced, shares.stored)
  }

  private func serveInput(_ op: FsOp, _ bytes: [UInt8]) -> FsStatus {
    let volume = WireVolume()
    var handler = WritableRequestHandler(volume)
    var shares = XattrShares()
    shares.inputBytes = bytes
    let output = op == .getXattr
    let record = FsRecord(
      op: op, id: 8, node: 1, other: 0, offset: 0,
      input: 2, output: output ? 3 : 0, inputBytes: UInt32(bytes.count),
      outputBytes: output ? 8 : 0)
    return handler.handle(record, shares: &shares).0
  }

  private func serveEntry(_ op: FsOp, _ bytes: [UInt8]) -> (FsStatus, Int) {
    let volume = WireVolume()
    var handler = WritableRequestHandler(volume)
    var shares = XattrShares()
    shares.inputBytes = bytes
    let producesNode = op == .lookup || op == .create || op == .symbolicLink
    let record = FsRecord(
      op: op, id: 9, node: 1, other: op == .rename || op == .link ? 1 : 0,
      offset: op == .create ? 1 : op == .rename ? FsRenameMode.replace.rawValue : 0,
      input: 2, output: producesNode ? 3 : 0, inputBytes: UInt32(bytes.count),
      outputBytes: producesNode ? 8 : 0)
    let status = handler.handle(record, shares: &shares).0
    return (status, volume.entryNames.count)
  }

  /// The serving boundary canonicalizes backing enumeration order into the
  /// exact sorted wire stream a client may validate once.
  func testWritableHandlerSortsExactXattrNames() throws {
    let one = Array("user.one".utf8)
    let two = Array("user.two".utf8)
    let (status, produced, stored) = try serveList([two, one])
    XCTAssertEqual(status, .ok)
    XCTAssertEqual(stored, one + [0] + two + [0])
    XCTAssertEqual(produced, UInt32(stored?.count ?? 0))
  }

  /// Empty names, embedded terminators and repetitions cannot represent
  /// extended-attribute keys. They are backing failure, never wire data.
  func testWritableHandlerRefusesMalformedOrRepeatedXattrNames() throws {
    let valid = Array("user.same".utf8)
    let malformed: [[[UInt8]]] = [[[]], [[65, 0]], [valid, valid]]
    for names in malformed {
      let (status, produced, stored) = try serveList(names)
      XCTAssertEqual(status, .io)
      XCTAssertEqual(produced, 0)
      XCTAssertNil(stored)
    }
  }

  /// Directory-entry operations close their names to the same shape an
  /// `FsEntry` can carry before a backing volume is asked anything.
  func testWritableHandlerValidatesEntryNamesBeforeBacking() throws {
    func expect(_ result: (FsStatus, Int), _ status: FsStatus, _ calls: Int) {
      XCTAssertEqual(result.0, status)
      XCTAssertEqual(result.1, calls)
    }
    let tooLong = [UInt8](repeating: 65, count: FsEntry.maximumNameBytes + 1)
    let invalidNames: [[UInt8]] = [[], [46], [46, 46], [47], [65, 0], tooLong]
    for name in invalidNames {
      expect(serveEntry(.create, name), .invalid, 0)
      expect(serveEntry(.lookup, name), .invalid, 0)
      expect(serveEntry(.remove, name), .invalid, 0)
      expect(serveEntry(.link, name), .invalid, 0)
    }

    expect(serveEntry(.create, [65]), .unsupported, 1)
    expect(serveEntry(.rename, [65, 0, 46]), .invalid, 0)
    expect(serveEntry(.rename, [46, 0, 66]), .invalid, 0)
    expect(serveEntry(.rename, [65, 0, 66]), .unsupported, 2)
    expect(serveEntry(.symbolicLink, [46, 0, 116]), .invalid, 0)
    expect(serveEntry(.symbolicLink, [108, 0]), .invalid, 0)
    expect(serveEntry(.symbolicLink, [108, 0, 116, 0]), .invalid, 0)
    expect(
      serveEntry(.symbolicLink, [108, 0] + [UInt8](repeating: 116, count: 4097)), .invalid, 0)
    expect(serveEntry(.symbolicLink, [108, 0, 116]), .unsupported, 1)
  }

  /// The input half of the same shape is closed too: only a nonempty
  /// zero-free name reaches a backing volume. Zero bytes after the set
  /// separator remain value bytes rather than extra delimiters.
  func testWritableHandlerValidatesXattrInputNames() throws {
    XCTAssertEqual(serveInput(.getXattr, [65, 0]), .invalid)
    XCTAssertEqual(serveInput(.setXattr, [0, 1]), .invalid)
    XCTAssertEqual(serveInput(.setXattr, [65]), .invalid)
    XCTAssertEqual(serveInput(.removeXattr, [65, 0]), .invalid)

    XCTAssertEqual(serveInput(.getXattr, [65]), .unsupported)
    XCTAssertEqual(serveInput(.setXattr, [65, 0, 0, 1]), .unsupported)
    XCTAssertEqual(serveInput(.removeXattr, [65]), .unsupported)
  }
}
