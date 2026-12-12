import TarwinFsWire
import TarwinNetFS
import TarwinReadOnlyFS
import XCTest

/// A byte-exact scripted peer for client framing tests. Unlike the fake
/// server it does not implement operations; it only returns wire bytes the
/// test deliberately controls, including malformed replies.
private final class ScriptedNinePTransport: NinePByteTransport {
  var incoming: [UInt8] = []
  var written: [[UInt8]] = []

  func writeAll(_ bytes: [UInt8]) -> Bool {
    written.append(bytes)
    return true
  }

  func readAll(_ count: Int) -> [UInt8]? {
    guard incoming.count >= count else { return nil }
    let result = Array(incoming.prefix(count))
    incoming.removeFirst(count)
    return result
  }
}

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

  /// Rerror is exactly one string. A trailing byte is wire damage, not an
  /// extension the client may ignore, while the exact shape remains a
  /// remote error carrying its message bytes.
  func testErrorStringMustBeExact() throws {
    let message = Array("bad".utf8)
    let malformed = ScriptedNinePTransport()
    malformed.incoming = try NinePWire.frame(
      .rError, tag: NineP.noTag, payload: (try NinePWire.string(message)) + [0])
    XCTAssertThrowsError(try NinePClient(transport: malformed).version(maximumBytes: 8192)) {
      XCTAssertEqual($0 as? NinePClientError, .malformed)
    }

    let exact = ScriptedNinePTransport()
    exact.incoming = try NinePWire.frame(
      .rError, tag: NineP.noTag, payload: try NinePWire.string(message))
    XCTAssertThrowsError(try NinePClient(transport: exact).version(maximumBytes: 8192)) {
      guard case .remote(let bytes)? = $0 as? NinePClientError else {
        return XCTFail("expected remote error")
      }
      XCTAssertEqual(bytes, message)
    }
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
    let (volume, transport) = try volume()
    let directory = try volume.create(parent: volume.root, name: Array("dir".utf8), directory: true)
    let file = try volume.create(parent: directory, name: Array("file".utf8), directory: false)

    XCTAssertEqual(try volume.write(file, offset: 0, bytes: Array("hello".utf8)), 5)
    // Two bytes at UInt64.max - 1 would need the unrepresentable length
    // 2^64. The failure is local, before even the lookup/open prologue can
    // publish a prefix to the peer.
    let framesBeforeOverflow = transport.framesSeen
    XCTAssertThrowsError(try volume.write(file, offset: UInt64.max - 1, bytes: [1, 2])) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .invalid)
    }
    XCTAssertEqual(transport.framesSeen, framesBeforeOverflow)
    // Base 9P has no append-open or append-write transaction. A length read
    // followed by a positioned write would race another writer, so the
    // volume tells the truth instead of emulating A.5's atomic append.
    XCTAssertThrowsError(try volume.write(file, offset: .max, bytes: Array(" world".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertEqual(try volume.read(file, offset: 0, count: 64), Array("hello".utf8))
    XCTAssertEqual(try volume.attributes(file).size, 5)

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
    // Removing a name does not invalidate a node the volume already gave
    // out: the surviving fid is the open-object evidence, exactly as an
    // open File survives unlink in the A.5 namespace contract.
    XCTAssertEqual(try volume.attributes(file).size, 8)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 8), Array("hello".utf8) + [0, 0, 0])
    XCTAssertThrowsError(try volume.lookup(parent: directory, name: Array("renamed".utf8)))
  }

  /// Base `Tremove` is both removal and clunk, even when the server refuses
  /// removal. The volume must not send a second clunk for the exact path fid;
  /// only the duplicate fid produced by its initial lookup is clunked, while
  /// the canonical object fid survives the failed operation.
  func testBaseFailedRemoveConsumesExactPathFidWithoutExtraClunk() throws {
    let transport = FakeNinePServerTransport()
    let directoryNode = FakeNinePServerTransport.Node(
      path: 42, name: Array("full".utf8), directory: true, parent: transport.rootNode)
    let childNode = FakeNinePServerTransport.Node(
      path: 43, name: Array("child".utf8), directory: false, parent: directoryNode)
    directoryNode.children[childNode.name] = childNode
    directoryNode.order.append(childNode.name)
    transport.rootNode.children[directoryNode.name] = directoryNode
    transport.rootNode.order.append(directoryNode.name)
    let volume = try NinePVolume(
      client: NinePClient(transport: transport), user: Array("tarwin".utf8))

    let directory = try volume.lookup(parent: volume.root, name: Array("full".utf8))
    XCTAssertEqual(transport.fidCount, 2)
    XCTAssertThrowsError(try volume.remove(parent: volume.root, name: Array("full".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .notEmpty)
    }
    XCTAssertEqual(transport.clunksSeen, 1)
    XCTAssertEqual(transport.fidCount, 2)
    XCTAssertEqual(try volume.attributes(directory).type, .directory)
    let child = try volume.lookup(parent: directory, name: Array("child".utf8))
    XCTAssertNotEqual(child, directory)
    XCTAssertEqual(try volume.attributes(child).type, .file)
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

  /// Absence of the destination is the only answer that admits rename.
  /// An I/O-shaped lookup failure cannot prove that no destination object
  /// will be displaced, so the operation must stop before its mutating wstat
  /// while leaving the well-formed session usable.
  func testBaseRenameLookupFailureIsNotAbsence() throws {
    let transport = FakeNinePServerTransport()
    let volume = try NinePVolume(
      client: NinePClient(transport: transport), user: Array("tarwin".utf8))
    let file = try volume.create(parent: volume.root, name: Array("file".utf8), directory: false)
    transport.failingWalkNames.insert(Array("renamed".utf8))

    XCTAssertThrowsError(
      try volume.rename(
        parent: volume.root, name: Array("file".utf8), to: volume.root,
        newName: Array("renamed".utf8), mode: .noReplace)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .io)
    }
    XCTAssertEqual(transport.wstatSeen, 0)
    XCTAssertEqual(try volume.lookup(parent: volume.root, name: Array("file".utf8)), file)
    XCTAssertFalse(volume.broken)
  }

  /// A small negotiated message size forces the volume to respect both the
  /// frame overhead and the server iounit. Data beyond one message still has
  /// correct positional semantics because callers can issue successive A.5
  /// writes; base 9P append has no truthful wire operation at any size.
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
    // Base 9P cannot append atomically even when the bytes fit one frame:
    // the client cannot atomically learn the end and write there.
    XCTAssertThrowsError(try volume.write(file, offset: .max, bytes: input)) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertEqual(try volume.attributes(file).size, UInt64(input.count))
  }

  /// 9P2000.L append uses the server-side open mode, not a client-read EOF:
  /// the wire peer itself sees the append authority and applies the write at
  /// the live end. Input too large for one 9P transaction is refused before
  /// a prefix because several positioned transactions would not be one
  /// server-atomic A.5 append.
  func testLinuxAppendUsesOpenAppendAndRefusesSplitInput() throws {
    let (volume, transport) = try volume(maximumMessageBytes: 160, linux: true)
    let file = try volume.create(parent: volume.root, name: Array("log".utf8), directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: Array("start".utf8)), 5)
    XCTAssertEqual(try volume.write(file, offset: .max, bytes: Array("+end".utf8)), 4)
    XCTAssertTrue(transport.appendOpenSeen)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 32), Array("start+end".utf8))

    let input = [UInt8](repeating: 0x5a, count: 300)
    XCTAssertThrowsError(try volume.write(file, offset: .max, bytes: input)) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .noSpace)
    }
    XCTAssertEqual(try volume.read(file, offset: 0, count: 320), Array("start+end".utf8))
  }

  /// A short answer to the one O_APPEND write is not a clean partial result:
  /// the server already mutated the live end, and a second append transaction
  /// could interleave another writer. The volume fails closed rather than
  /// presenting either unchanged media or a composed append.
  func testLinuxShortAppendAnswerIsTerminalMutationDamage() throws {
    let (volume, transport) = try volume(maximumMessageBytes: 160, linux: true)
    let file = try volume.create(parent: volume.root, name: Array("log".utf8), directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: Array("start".utf8)), 5)
    transport.shortAppendWrite = true

    XCTAssertThrowsError(try volume.write(file, offset: .max, bytes: Array("+end".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .io)
    }
    XCTAssertTrue(volume.broken)
    XCTAssertThrowsError(try volume.read(file, offset: 0, count: 32)) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .io)
    }
  }

  /// Exercises the negotiated 9P2000.L dialect end to end through wire-level
  /// frames: getattr supplies size/type, readdir supplies enumeration,
  /// lcreate/lopen write data, setattr resizes, renameat crosses directories,
  /// statfs answers capacity and fsync completes the A.5 sync request.
  func testLinuxDialectOperationsAndStatistics() throws {
    let (volume, transport) = try volume(linux: true)
    let source = try volume.create(parent: volume.root, name: Array("source".utf8), directory: true)
    let destination = try volume.create(parent: volume.root, name: Array("destination".utf8), directory: true)
    let file = try volume.create(parent: source, name: Array("file".utf8), directory: false)

    XCTAssertEqual(
      transport.lcreateFlags.last,
      UInt32(NineP.oReadWrite) | NinePL.openCreate | NinePL.openExclusive)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: Array("linux".utf8)), 5)
    XCTAssertEqual(try volume.write(file, offset: .max, bytes: Array("!".utf8)), 1)
    XCTAssertTrue(transport.appendOpenSeen)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 20), Array("linux!".utf8))
    XCTAssertEqual(try volume.attributes(file).size, 6)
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

  /// 9P2000.L symlink creation and reading are real wire transactions. The
  /// target bytes are opaque: they are never resolved, opened or validated
  /// as a path by the volume, exactly the A.5 confined-resolution rule.
  func testLinuxSymlinkCreateReadAndEnumeration() throws {
    let (volume, _) = try volume(linux: true)
    let directory = try volume.create(parent: volume.root, name: Array("dir".utf8), directory: true)
    let target = Array("../somewhere/else".utf8)
    let link = try volume.symbolicLink(parent: directory, name: Array("link".utf8), target: target)

    XCTAssertEqual(try volume.readLink(link), target)
    XCTAssertEqual(try volume.attributes(link).type, .symlink)
    let entry = try XCTUnwrap(try volume.entry(parent: directory, index: 0))
    XCTAssertEqual(entry.type, .symlink)
    XCTAssertEqual(entry.id, link)
    // A lookup through the directory resolves to the same node identity and
    // the same readable target; the link object is what is acted on.
    XCTAssertEqual(try volume.lookup(parent: directory, name: Array("link".utf8)), link)

    // Link contents are metadata for readLink, not file bytes open to the
    // positional I/O or resize surface.
    XCTAssertThrowsError(try volume.read(link, offset: 0, count: 8)) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .invalid)
    }
    XCTAssertThrowsError(try volume.write(link, offset: 0, bytes: [1])) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .invalid)
    }
    XCTAssertThrowsError(try volume.resize(link, to: 1)) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .invalid)
    }

    XCTAssertThrowsError(try volume.symbolicLink(parent: directory, name: Array("bad".utf8), target: [])) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .invalid)
    }
    XCTAssertThrowsError(
      try volume.symbolicLink(parent: directory, name: Array("link".utf8), target: target)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .exists)
    }
    // Renaming and removal act on the link, never its target. Replace mode
    // with an absent destination is the 9P2000.L atomic rename; the Linux
    // dialect truthfully refuses no-replace because renameat has no flag.
    try volume.rename(
      parent: directory, name: Array("link".utf8), to: directory, newName: Array("renamed".utf8),
      mode: .replace)
    XCTAssertEqual(try volume.readLink(link), target)
    try volume.remove(parent: directory, name: Array("renamed".utf8))
    // The name is gone, but the already known symlink node remains a valid
    // open object until the mount drops it.
    XCTAssertEqual(try volume.readLink(link), target)
    XCTAssertThrowsError(try volume.lookup(parent: directory, name: Array("renamed".utf8)))
  }

  /// A 9P2000.L hard link is one server metadata transaction. Because qid
  /// paths are stable object identities, the new name resolves to the same
  /// A.5 node: writes through either name are one file.
  func testLinuxHardLinkSharesNodeIdentity() throws {
    let (volume, _) = try volume(linux: true)
    let a = try volume.create(parent: volume.root, name: Array("a".utf8), directory: true)
    let b = try volume.create(parent: volume.root, name: Array("b".utf8), directory: true)
    let file = try volume.create(parent: a, name: Array("original".utf8), directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: Array("shared".utf8)), 6)

    try volume.link(file, into: b, name: Array("second".utf8))
    let aliased = try volume.lookup(parent: b, name: Array("second".utf8))
    XCTAssertEqual(aliased, file)
    XCTAssertEqual(try volume.read(aliased, offset: 0, count: 16), Array("shared".utf8))
    XCTAssertEqual(try volume.write(file, offset: 6, bytes: Array("!".utf8)), 1)
    XCTAssertEqual(try volume.read(aliased, offset: 0, count: 16), Array("shared!".utf8))

    XCTAssertThrowsError(try volume.link(file, into: b, name: Array("second".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .exists)
    }
    XCTAssertThrowsError(try volume.link(a, into: b, name: Array("dirlink".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .invalid)
    }
  }

  /// 9P2000.L's unlinkat flags are the Linux wire constant, not a Boolean.
  /// Files and links carry zero; directory removal carries exactly
  /// AT_REMOVEDIR (0x200), the value QEMU and the Linux client exchange.
  func testLinuxUnlinkatUsesExactRemoveDirWireFlag() throws {
    let (volume, transport) = try volume(linux: true)
    let directory = try volume.create(parent: volume.root, name: Array("empty".utf8), directory: true)
    let file = try volume.create(parent: volume.root, name: Array("file".utf8), directory: false)

    try volume.remove(parent: volume.root, name: Array("file".utf8))
    try volume.remove(parent: volume.root, name: Array("empty".utf8))

    XCTAssertEqual(transport.unlinkatFlags, [0, NinePL.unlinkAtDirectory])
    XCTAssertEqual(NinePL.unlinkAtDirectory, 0x200)
    XCTAssertThrowsError(try volume.lookup(parent: volume.root, name: Array("file".utf8)))
    XCTAssertThrowsError(try volume.lookup(parent: volume.root, name: Array("empty".utf8)))
    XCTAssertEqual(try volume.attributes(directory).type, .directory)
  }

  /// Hard links share one object but remain distinct directory entries.
  /// Removal and rename must name the exact link requested. Using the fid
  /// through which the object was first discovered would rename or unlink
  /// another name of the same file, a catastrophic namespace confusion.
  func testLinuxHardLinkMutationsActOnExactDirectoryEntry() throws {
    let (volume, _) = try volume(linux: true)
    let a = try volume.create(parent: volume.root, name: Array("a".utf8), directory: true)
    let b = try volume.create(parent: volume.root, name: Array("b".utf8), directory: true)
    let file = try volume.create(parent: a, name: Array("original".utf8), directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: Array("payload".utf8)), 7)
    try volume.link(file, into: b, name: Array("second".utf8))
    XCTAssertEqual(try volume.lookup(parent: b, name: Array("second".utf8)), file)

    // Unlink the second name: the first name and the already known object
    // both survive byte-for-byte.
    try volume.remove(parent: b, name: Array("second".utf8))
    XCTAssertThrowsError(try volume.lookup(parent: b, name: Array("second".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .notFound)
    }
    XCTAssertEqual(try volume.lookup(parent: a, name: Array("original".utf8)), file)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 16), Array("payload".utf8))

    // Rename the second name: the original hard-link name must not move.
    try volume.link(file, into: b, name: Array("second".utf8))
    try volume.rename(
      parent: b, name: Array("second".utf8), to: b, newName: Array("renamed".utf8),
      mode: .replace)
    XCTAssertThrowsError(try volume.lookup(parent: b, name: Array("second".utf8)))
    XCTAssertEqual(try volume.lookup(parent: b, name: Array("renamed".utf8)), file)
    XCTAssertEqual(try volume.lookup(parent: a, name: Array("original".utf8)), file)

    // Once every name is removed the object id already handed out remains
    // usable. This is the server-volume form of unlink removing a name, not
    // an already open inode.
    try volume.remove(parent: a, name: Array("original".utf8))
    try volume.remove(parent: b, name: Array("renamed".utf8))
    XCTAssertEqual(try volume.read(file, offset: 0, count: 16), Array("payload".utf8))
    XCTAssertEqual(try volume.write(file, offset: 7, bytes: Array("!".utf8)), 1)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 16), Array("payload!".utf8))
  }

  /// Rename modes are defined over directory entries, not object identity
  /// alone. Replacing a hard link with another name of the same file unlinks
  /// only the source entry; the destination entry and object remain. This is
  /// observable only in the Linux dialect because base 9P cannot replace an
  /// occupied final name in one transaction.
  func testLinuxRenameOntoSameObjectRemovesOnlySourceLink() throws {
    let (volume, _) = try volume(linux: true)
    let file = try volume.create(parent: volume.root, name: Array("first".utf8), directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: Array("same".utf8)), 4)
    try volume.link(file, into: volume.root, name: Array("second".utf8))
    XCTAssertEqual(try volume.lookup(parent: volume.root, name: Array("second".utf8)), file)

    try volume.rename(
      parent: volume.root, name: Array("first".utf8), to: volume.root,
      newName: Array("second".utf8), mode: .replace)

    XCTAssertThrowsError(try volume.lookup(parent: volume.root, name: Array("first".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .notFound)
    }
    XCTAssertEqual(try volume.lookup(parent: volume.root, name: Array("second".utf8)), file)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 8), Array("same".utf8))
  }

  /// A.5 directory rename rules are part of the volume operation, not a
  /// behavior optional to whichever POSIX-like server is behind 9P2000.L:
  /// replace never displaces a directory and a directory never moves into
  /// itself or a descendant. The failures must occur before renameat because
  /// the wire mutation would otherwise be irreversible.
  func testLinuxDirectoryRenameRulesAreEnforcedBeforeWireMutation() throws {
    let (volume, transport) = try volume(linux: true)
    let outer = try volume.create(parent: volume.root, name: Array("outer".utf8), directory: true)
    let inner = try volume.create(parent: outer, name: Array("inner".utf8), directory: true)
    let file = try volume.create(parent: volume.root, name: Array("file".utf8), directory: false)
    let empty = try volume.create(parent: volume.root, name: Array("empty".utf8), directory: true)
    let initialRenameat = transport.renameatSeen

    XCTAssertThrowsError(
      try volume.rename(
        parent: volume.root, name: Array("file".utf8), to: volume.root,
        newName: Array("empty".utf8), mode: .replace)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(
      try volume.rename(
        parent: volume.root, name: Array("outer".utf8), to: volume.root,
        newName: Array("empty".utf8), mode: .replace)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(
      try volume.rename(
        parent: volume.root, name: Array("outer".utf8), to: outer,
        newName: Array("cycle".utf8), mode: .replace)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(
      try volume.rename(
        parent: volume.root, name: Array("outer".utf8), to: inner,
        newName: Array("descendant".utf8), mode: .replace)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertEqual(transport.renameatSeen, initialRenameat)
    XCTAssertEqual(try volume.lookup(parent: volume.root, name: Array("outer".utf8)), outer)
    XCTAssertEqual(try volume.lookup(parent: outer, name: Array("inner".utf8)), inner)
    XCTAssertEqual(try volume.lookup(parent: volume.root, name: Array("file".utf8)), file)

    // Moving upward out of the descendant is outside the prohibited cycle
    // and remains the server's atomic renameat transaction.
    try volume.rename(
      parent: outer, name: Array("inner".utf8), to: volume.root,
      newName: Array("escaped".utf8), mode: .replace)
    XCTAssertEqual(transport.renameatSeen, initialRenameat + 1)
    XCTAssertEqual(try volume.lookup(parent: volume.root, name: Array("escaped".utf8)), inner)
    XCTAssertThrowsError(try volume.lookup(parent: outer, name: Array("inner".utf8)))
  }

  /// The exact same directory entry is already in its final state for
  /// replace and exchange, while no-replace still fails because its
  /// destination exists. The answer comes after proving the source exists,
  /// never before it. Exchange support of the dialect is irrelevant because
  /// no entry has to change.
  func testBaseRenameExactSameLink() throws {
    let (volume, _) = try volume()
    let file = try volume.create(parent: volume.root, name: Array("file".utf8), directory: false)

    try volume.rename(
      parent: volume.root, name: Array("file".utf8), to: volume.root,
      newName: Array("file".utf8), mode: .replace)
    try volume.rename(
      parent: volume.root, name: Array("file".utf8), to: volume.root,
      newName: Array("file".utf8), mode: .exchange)
    XCTAssertEqual(try volume.lookup(parent: volume.root, name: Array("file".utf8)), file)
    XCTAssertThrowsError(
      try volume.rename(
        parent: volume.root, name: Array("file".utf8), to: volume.root,
        newName: Array("file".utf8), mode: .noReplace)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .exists)
    }
    XCTAssertThrowsError(
      try volume.rename(
        parent: volume.root, name: Array("missing".utf8), to: volume.root,
        newName: Array("missing".utf8), mode: .replace)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .notFound)
    }
  }

  /// 9P2000.L has neither exchange nor atomic no-replace, but an exact
  /// same-link rename needs neither operation: replace and exchange are
  /// already complete, no-replace is occupied, and no renameat frame is sent.
  func testLinuxRenameExactSameLinkDoesNotRequireUnsupportedModes() throws {
    let (volume, transport) = try volume(linux: true)
    let file = try volume.create(parent: volume.root, name: Array("file".utf8), directory: false)
    let renameat = transport.renameatSeen

    try volume.rename(
      parent: volume.root, name: Array("file".utf8), to: volume.root,
      newName: Array("file".utf8), mode: .replace)
    try volume.rename(
      parent: volume.root, name: Array("file".utf8), to: volume.root,
      newName: Array("file".utf8), mode: .exchange)
    XCTAssertThrowsError(
      try volume.rename(
        parent: volume.root, name: Array("file".utf8), to: volume.root,
        newName: Array("file".utf8), mode: .noReplace)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .exists)
    }
    XCTAssertEqual(transport.renameatSeen, renameat)
    XCTAssertEqual(try volume.lookup(parent: volume.root, name: Array("file".utf8)), file)

    XCTAssertThrowsError(
      try volume.rename(
        parent: volume.root, name: Array("file".utf8), to: volume.root,
        newName: Array("other".utf8), mode: .noReplace)
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertEqual(transport.renameatSeen, renameat)
  }

  /// A base-9P directory record contains a qid but no fid. Enumeration must
  /// acquire the child representation before publishing its A.5 id; otherwise
  /// the id is dangling and works only if an earlier lookup happened to cache
  /// the same object.
  func testBaseEnumeratedEntriesAreUsableNodes() throws {
    let transport = FakeNinePServerTransport()
    let child = FakeNinePServerTransport.Node(
      path: 42, name: Array("preexisting".utf8), directory: false,
      parent: transport.rootNode)
    child.data = Array("inside".utf8)
    transport.rootNode.children[child.name] = child
    transport.rootNode.order.append(child.name)
    let volume = try NinePVolume(
      client: NinePClient(transport: transport), user: Array("tarwin".utf8))

    let entry = try XCTUnwrap(try volume.entry(parent: volume.root, index: 0))
    XCTAssertEqual(entry.name, Array("preexisting".utf8))
    XCTAssertEqual(try volume.attributes(entry.id).size, 6)
    XCTAssertEqual(try volume.read(entry.id, offset: 0, count: 16), Array("inside".utf8))
  }

  /// Qid paths are opaque server identity keys, not A.5 node numbers. Zero
  /// is a valid qid path and high-bit server values must not collide with
  /// any synthetic local numbering scheme. The volume allocates its own
  /// small node ids and deduplicates through the qid-keyed map only.
  func testOpaqueQidPathsNeverCollideWithVolumeNodeIds() throws {
    let transport = FakeNinePServerTransport()
    let zero = FakeNinePServerTransport.Node(
      path: 0, name: Array("zero".utf8), directory: false, parent: transport.rootNode)
    zero.data = Array("z".utf8)
    let high = FakeNinePServerTransport.Node(
      path: 0x8000_0000_0000_0000, name: Array("high".utf8), directory: false,
      parent: transport.rootNode)
    high.data = Array("h".utf8)
    for child in [zero, high] {
      transport.rootNode.children[child.name] = child
      transport.rootNode.order.append(child.name)
    }
    let volume = try NinePVolume(
      client: NinePClient(transport: transport), user: Array("tarwin".utf8))

    let first = try XCTUnwrap(try volume.entry(parent: volume.root, index: 0))
    let second = try XCTUnwrap(try volume.entry(parent: volume.root, index: 1))
    XCTAssertNotEqual(first.id, second.id)
    XCTAssertEqual(try volume.read(first.id, offset: 0, count: 1), Array("z".utf8))
    XCTAssertEqual(try volume.read(second.id, offset: 0, count: 1), Array("h".utf8))
    XCTAssertEqual(try volume.lookup(parent: volume.root, name: Array("zero".utf8)), first.id)
    XCTAssertEqual(try volume.lookup(parent: volume.root, name: Array("high".utf8)), second.id)
  }

  /// Extended attributes cross the wire as xattrwalk reads and staged
  /// xattrcreate write streams. Replacement is exact, a missing attribute is
  /// notFound rather than an empty value, zero-length xattrcreate removal is
  /// implemented, and an unrepresentable empty value is honestly unsupported.
  func testLinuxXattrsRoundTripExactly() throws {
    let (volume, transport) = try volume(maximumMessageBytes: 192, linux: true)
    let file = try volume.create(parent: volume.root, name: Array("file".utf8), directory: false)

    XCTAssertEqual(try volume.listXattr(file), [])
    XCTAssertThrowsError(try volume.getXattr(file, name: Array("user.missing".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .notFound)
    }

    // A small negotiated message size forces multi-fragment staged writes,
    // proving the exact-count clunk commit rather than a single-shot store.
    let value = [UInt8](repeating: 0x5a, count: 200)
    try volume.setXattr(file, name: Array("user.alpha".utf8), value: value)
    try volume.setXattr(file, name: Array("user.beta".utf8), value: Array("short".utf8))
    XCTAssertEqual(try volume.getXattr(file, name: Array("user.alpha".utf8)), value)
    XCTAssertEqual(try volume.getXattr(file, name: Array("user.beta".utf8)), Array("short".utf8))

    let names = try volume.listXattr(file)
    XCTAssertEqual(names.count, 2)
    XCTAssertTrue(names.contains(Array("user.alpha".utf8)))
    XCTAssertTrue(names.contains(Array("user.beta".utf8)))
    XCTAssertEqual(
      transport.xattrListPayloads.last,
      Array("user.alpha".utf8) + [0] + Array("user.beta".utf8) + [0])

    // Replacement is exact, not a merge or append.
    try volume.setXattr(file, name: Array("user.beta".utf8), value: Array("x".utf8))
    XCTAssertEqual(try volume.getXattr(file, name: Array("user.beta".utf8)), Array("x".utf8))

    // 9P2000.L's zero-length xattrcreate is removal. The volume can remove
    // attributes exactly, but it cannot create an empty value because the
    // wire has no bit distinguishing that from removal.
    try volume.removeXattr(file, name: Array("user.alpha".utf8))
    XCTAssertThrowsError(try volume.getXattr(file, name: Array("user.alpha".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .notFound)
    }
    XCTAssertEqual(try volume.listXattr(file), [Array("user.beta".utf8)])
    XCTAssertThrowsError(try volume.removeXattr(file, name: Array("user.alpha".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .notFound)
    }
    XCTAssertThrowsError(try volume.setXattr(file, name: Array("user.empty".utf8), value: [])) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertFalse(try volume.listXattr(file).contains(Array("user.empty".utf8)))
  }

  /// A listxattr pseudo-value is malformed unless every name ends at its
  /// NUL terminator. Treating an unterminated final name as a shorter truthful
  /// list would turn wire damage into namespace metadata, so the mount is
  /// fenced instead.
  func testLinuxUnterminatedXattrListFencesMount() throws {
    let (volume, transport) = try volume(linux: true)
    let file = try volume.create(parent: volume.root, name: Array("file".utf8), directory: false)
    try volume.setXattr(file, name: Array("user.alpha".utf8), value: [1])
    transport.corruptXattrListTerminator = true

    XCTAssertThrowsError(try volume.listXattr(file)) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .io)
    }
    XCTAssertTrue(volume.broken)
  }

  /// Base 9P2000 has no link, symlink, readlink or xattr transaction at
  /// all. The volume answers unsupported rather than emulating any of them.
  func testBaseDialectLinksAndXattrsUnsupported() throws {
    let (volume, _) = try volume()
    let file = try volume.create(parent: volume.root, name: Array("file".utf8), directory: false)
    XCTAssertThrowsError(try volume.link(file, into: volume.root, name: Array("hard".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(
      try volume.symbolicLink(parent: volume.root, name: Array("sym".utf8), target: Array("t".utf8))
    ) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(try volume.readLink(file)) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(try volume.getXattr(file, name: Array("user.x".utf8))) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(try volume.setXattr(file, name: Array("user.x".utf8), value: [1])) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(try volume.listXattr(file)) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }
  }

  /// Rgetattr is a fixed 160-wire-byte reply, so a 9P2000.L connection
  /// negotiated below that size could never answer a mandatory attribute
  /// request. Negotiation refuses the floor rather than producing a volume
  /// whose every operation fails after the fact. Base 9P has no such fixed
  /// floor and still negotiates.
  func testLinuxNegotiationEnforcesGetattrFloor() throws {
    let transport = FakeNinePServerTransport()
    transport.linux = true
    let client = NinePClient(transport: transport)
    XCTAssertThrowsError(
      try NinePVolume(client: client, user: Array("tarwin".utf8), maximumMessageBytes: 128)
    )
    let baseTransport = FakeNinePServerTransport()
    let baseClient = NinePClient(transport: baseTransport)
    XCTAssertNoThrow(
      try NinePVolume(client: baseClient, user: Array("tarwin".utf8), maximumMessageBytes: 128)
    )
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

  private func unword(_ bytes: [UInt8]) -> UInt64 {
    var id: UInt64 = 0
    for index in 0..<8 { id |= UInt64(bytes[index]) << (UInt64(index) * 8) }
    return id
  }

  /// Drives link, symlink, readlink and xattr operations through the generic
  /// writable A.5 handler over exact input/output shares on a 9P2000.L
  /// volume: the wire contract the kernel's server ring enforces, not the
  /// volume's convenience methods.
  func testWritableRingLinksAndXattrs() throws {
    let transport = FakeNinePServerTransport()
    transport.linux = true
    let client = NinePClient(transport: transport)
    let mounted = try NinePVolume(client: client, user: Array("tarwin".utf8))
    var handler = NinePRequestHandler(mounted)
    var shares = MemoryShares()
    var request: UInt64 = 0

    func serve(_ record: FsRecord) -> (FsStatus, UInt32) {
      handler.handle(record, shares: &shares)
    }
    func makeFile(_ name: [UInt8], in parent: UInt64) -> UInt64 {
      request += 1
      shares.input[1] = name
      let created = serve(
        FsRecord(
          op: .create, id: request, node: parent, other: 0, offset: 1, input: 1, output: 2,
          inputBytes: UInt32(name.count), outputBytes: 8))
      XCTAssertEqual(created.0, .ok)
      return unword(shares.output[2]!)
    }

    let file = makeFile(Array("ring-file".utf8), in: mounted.root)

    // symbolicLink: input `name 0x00 target`, output the new node id.
    let target = Array("ring-file".utf8)
    let linkInput = Array("sym".utf8) + [0] + target
    request += 1
    shares.input[1] = linkInput
    let linked = serve(
      FsRecord(
        op: .symbolicLink, id: request, node: mounted.root, other: 0, offset: 0, input: 1,
        output: 2, inputBytes: UInt32(linkInput.count), outputBytes: 8))
    XCTAssertEqual(linked.0, .ok)
    let link = unword(shares.output[2]!)
    XCTAssertNotEqual(link, file)

    // readLink: exact target bytes in the output share.
    request += 1
    let readTarget = serve(
      FsRecord(
        op: .readLink, id: request, node: link, other: 0, offset: 0, input: 0, output: 3,
        inputBytes: 0, outputBytes: 4096))
    XCTAssertEqual(readTarget.0, .ok)
    XCTAssertEqual(shares.output[3], target)

    // link: the new name as input, the destination directory in `other`.
    let hardName = Array("hard".utf8)
    request += 1
    shares.input[1] = hardName
    let hardlinked = serve(
      FsRecord(
        op: .link, id: request, node: file, other: mounted.root, offset: 0, input: 1, output: 0,
        inputBytes: UInt32(hardName.count), outputBytes: 0))
    XCTAssertEqual(hardlinked.0, .ok)
    // The hard-linked name resolves to the same node identity.
    request += 1
    shares.input[1] = hardName
    let lookedUp = serve(
      FsRecord(
        op: .lookup, id: request, node: mounted.root, other: 0, offset: 0, input: 1, output: 2,
        inputBytes: UInt32(hardName.count), outputBytes: 8))
    XCTAssertEqual(lookedUp.0, .ok)
    XCTAssertEqual(unword(shares.output[2]!), file)

    // setXattr as `name 0x00 value`, then getXattr and listXattr exactness.
    let xattrInput = Array("user.ring".utf8) + [0] + [1, 0, 2]
    request += 1
    shares.input[1] = xattrInput
    let set = serve(
      FsRecord(
        op: .setXattr, id: request, node: file, other: 0, offset: 0, input: 1, output: 0,
        inputBytes: UInt32(xattrInput.count), outputBytes: 0))
    XCTAssertEqual(set.0, .ok)
    request += 1
    shares.input[1] = Array("user.ring".utf8)
    let got = serve(
      FsRecord(
        op: .getXattr, id: request, node: file, other: 0, offset: 0, input: 1, output: 3,
        inputBytes: UInt32(Array("user.ring".utf8).count), outputBytes: 256))
    XCTAssertEqual(got.0, .ok)
    XCTAssertEqual(shares.output[3], [1, 0, 2])
    request += 1
    let listed = serve(
      FsRecord(
        op: .listXattr, id: request, node: file, other: 0, offset: 0, input: 0, output: 3,
        inputBytes: 0, outputBytes: 256))
    XCTAssertEqual(listed.0, .ok)
    XCTAssertEqual(shares.output[3], Array("user.ring".utf8) + [0])

    // Linux removal is the zero-length xattrcreate transaction, so the ring
    // answer is a real success and a later read is honestly absent.
    request += 1
    shares.input[1] = Array("user.ring".utf8)
    let removed = serve(
      FsRecord(
        op: .removeXattr, id: request, node: file, other: 0, offset: 0, input: 1, output: 0,
        inputBytes: UInt32(Array("user.ring".utf8).count), outputBytes: 0))
    XCTAssertEqual(removed.0, .ok)
    request += 1
    let missing = serve(
      FsRecord(
        op: .getXattr, id: request, node: file, other: 0, offset: 0, input: 1, output: 3,
        inputBytes: UInt32(Array("user.ring".utf8).count), outputBytes: 256))
    XCTAssertEqual(missing.0, .notFound)
  }
}
