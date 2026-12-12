import Foundation
import XCTest

import TarwinNetFS
import TarwinReadOnlyFS

/// Wire-interoperability evidence: the Swift 9P client and network volume
/// speaking real frames to tools/ninep_ref.py, a dependency-free second
/// implementation of the 9P server side that shares no code with the Swift
/// implementation. This is implementation diversity inside the repository,
/// not a third-party protocol authority.
///
/// The transport is the subprocess's exact byte stream: frames written to
/// its stdin, reply frames read from its stdout. Nothing in the volume,
/// client or server is stubbed, and no file descriptor number, host path or
/// host credential crosses the protocol boundary.
private struct NinePInteropError: Error {}

final class NinePProcessTransport: NinePByteTransport {
  let process: Process
  let input: FileHandle
  let output: FileHandle
  let exact: NinePFileDescriptorTransport

  init(python: String, script: String, arguments: [String] = []) throws {
    process = Process()
    process.executableURL = URL(fileURLWithPath: python)
    process.arguments = [script] + arguments
    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    input = stdinPipe.fileHandleForWriting
    output = stdoutPipe.fileHandleForReading
    guard let exact = NinePFileDescriptorTransport(
      readDescriptor: output.fileDescriptor, writeDescriptor: input.fileDescriptor,
      closeOnInvalidate: false)
    else { throw NinePInteropError() }
    self.exact = exact
    try process.run()
  }

  deinit {
    exact.invalidate()
    try? input.close()
    process.terminate()
    process.waitUntilExit()
  }

  func writeAll(_ bytes: [UInt8]) -> Bool { exact.writeAll(bytes) }

  func readAll(_ count: Int) -> [UInt8]? { exact.readAll(count) }
}

final class NinePInteropTests: XCTestCase {
  let script = packageRoot.appendingPathComponent("tools/ninep_ref.py").path

  private func python() throws -> String { try pythonForWireReference() }

  private func volume() throws -> NinePVolume {
    let transport = try NinePProcessTransport(python: python(), script: script)
    let client = NinePClient(transport: transport)
    return try NinePVolume(client: client, user: Array("tarwin".utf8))
  }

  /// The independent server negotiates 9P2000.L when offered it, and the
  /// volume's create/write/read/rename/symlink/hard-link/xattr surface
  /// works against an implementation that shares no code with the client.
  func testLinuxDialectAgainstIndependentServer() throws {
    let mounted = try volume()
    XCTAssertEqual(try mounted.statistics().blockBytes, 4096)

    let directory = try mounted.create(parent: mounted.root, name: Array("dir".utf8), directory: true)
    let file = try mounted.create(parent: directory, name: Array("file".utf8), directory: false)
    XCTAssertEqual(try mounted.write(file, offset: 0, bytes: Array("interop".utf8)), 7)
    XCTAssertEqual(try mounted.write(file, offset: .max, bytes: Array("!".utf8)), 1)
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 32), Array("interop!".utf8))
    XCTAssertEqual(try mounted.attributes(file).size, 8)

    let target = Array("dir/file".utf8)
    let link = try mounted.symbolicLink(parent: mounted.root, name: Array("sym".utf8), target: target)
    XCTAssertEqual(try mounted.readLink(link), target)
    XCTAssertEqual(try mounted.attributes(link).type, .symlink)

    try mounted.link(file, into: mounted.root, name: Array("hard".utf8))
    XCTAssertEqual(try mounted.lookup(parent: mounted.root, name: Array("hard".utf8)), file)
    try mounted.remove(parent: mounted.root, name: Array("hard".utf8))
    XCTAssertThrowsError(try mounted.lookup(parent: mounted.root, name: Array("hard".utf8)))
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 32), Array("interop!".utf8))
    try mounted.link(file, into: mounted.root, name: Array("hard".utf8))
    try mounted.rename(
      parent: mounted.root, name: Array("hard".utf8), to: mounted.root,
      newName: Array("hard-renamed".utf8), mode: .replace)
    XCTAssertThrowsError(try mounted.lookup(parent: mounted.root, name: Array("hard".utf8)))
    XCTAssertEqual(try mounted.lookup(parent: mounted.root, name: Array("hard-renamed".utf8)), file)

    try mounted.setXattr(file, name: Array("user.interop".utf8), value: [9, 0, 7])
    try mounted.setXattr(file, name: Array("user.second".utf8), value: [4])
    XCTAssertEqual(try mounted.getXattr(file, name: Array("user.interop".utf8)), [9, 0, 7])
    XCTAssertEqual(
      try mounted.listXattr(file), [Array("user.interop".utf8), Array("user.second".utf8)])
    try mounted.removeXattr(file, name: Array("user.second".utf8))
    XCTAssertEqual(try mounted.listXattr(file), [Array("user.interop".utf8)])
    XCTAssertThrowsError(try mounted.setXattr(file, name: Array("user.empty".utf8), value: [])) {
      XCTAssertEqual(($0 as? TarwinReadOnlyFS.FsFailure)?.status, .unsupported)
    }

    try mounted.resize(file, to: 4)
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 32), Array("inte".utf8))
    try mounted.rename(
      parent: directory, name: Array("file".utf8), to: mounted.root, newName: Array("moved".utf8),
      mode: .replace)
    XCTAssertEqual(try mounted.lookup(parent: mounted.root, name: Array("moved".utf8)), file)
    XCTAssertNoThrow(try mounted.sync())

    var names: [[UInt8]] = []
    var index: UInt64 = 0
    while let entry = try mounted.entry(parent: mounted.root, index: index) {
      names.append(entry.name)
      index += 1
    }
    XCTAssertTrue(names.contains(Array("dir".utf8)))
    XCTAssertTrue(names.contains(Array("sym".utf8)))
    XCTAssertTrue(names.contains(Array("hard-renamed".utf8)))
    XCTAssertTrue(names.contains(Array("moved".utf8)))

    try mounted.remove(parent: mounted.root, name: Array("hard-renamed".utf8))
    try mounted.remove(parent: mounted.root, name: Array("moved".utf8))
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 16), Array("inte".utf8))
    XCTAssertEqual(try mounted.write(file, offset: 4, bytes: Array("!".utf8)), 1)
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 16), Array("inte!".utf8))

    // Removing the now-empty directory crosses Tunlinkat with Linux's exact
    // AT_REMOVEDIR wire value. The independent server validates that word
    // rather than treating any nonzero value as a Boolean.
    try mounted.remove(parent: mounted.root, name: Array("dir".utf8))
    XCTAssertThrowsError(try mounted.lookup(parent: mounted.root, name: Array("dir".utf8)))
  }

  /// The independent server also carries Linux's open-or-create lcreate
  /// semantics rather than treating the operation as unconditional exclusive
  /// creation. This direct client exchange covers O_TRUNC on a preexisting
  /// object, O_EXCL failure fid reuse, EISDIR and O_DIRECTORY without relying
  /// on any server code shared with the Swift implementation.
  func testLinuxOpenCreateFlagsAgainstIndependentServer() throws {
    let transport = try NinePProcessTransport(python: python(), script: script)
    let client = NinePClient(transport: transport)
    try client.version(maximumBytes: 8192, preferLinux: true)
    _ = try client.attach(fid: 1, user: Array("tarwin".utf8), tree: [])

    _ = try client.walk(fid: 1, newfid: 2, components: [])
    _ = try client.lcreate(fid: 2, name: Array("created".utf8), flags: 2, mode: 0)
    XCTAssertEqual(try client.write(fid: 2, offset: 0, bytes: [1, 2, 3]), 3)
    try client.clunk(2)

    // Without O_EXCL a second lcreate of the same regular file opens it;
    // the independent server must not answer EEXIST or replace its bytes.
    _ = try client.walk(fid: 1, newfid: 3, components: [])
    _ = try client.lcreate(fid: 3, name: Array("created".utf8), flags: 0, mode: 0)
    XCTAssertEqual(try client.read(fid: 3, offset: 0, count: 3), [1, 2, 3])
    try client.clunk(3)

    // O_TRUNC applies to that preexisting object, not to a newly created
    // empty object (where it is already meaningless).
    _ = try client.walk(fid: 1, newfid: 4, components: [])
    _ = try client.lcreate(
      fid: 4, name: Array("created".utf8), flags: 2 | NinePL.openTruncate, mode: 0)
    XCTAssertEqual(try client.read(fid: 4, offset: 0, count: 3), [])
    try client.clunk(4)

    // EEXIST from O_EXCL leaves the parent fid reusable, matching the host
    // open failure beneath QEMU rather than consuming the fid.
    _ = try client.walk(fid: 1, newfid: 5, components: [])
    XCTAssertThrowsError(
      try client.lcreate(fid: 5, name: Array("created".utf8), flags: NinePL.openExclusive, mode: 0)
    ) { XCTAssertEqual($0 as? NinePClientError, .remoteError(NinePL.eexist)) }
    _ = try client.lcreate(fid: 5, name: Array("created".utf8), flags: 0, mode: 0)
    try client.clunk(5)

    _ = try client.walk(fid: 1, newfid: 6, components: [])
    _ = try client.mkdir(fid: 6, name: Array("directory".utf8), mode: 0)
    try client.clunk(6)
    _ = try client.walk(fid: 1, newfid: 7, components: [])
    XCTAssertThrowsError(try client.lcreate(fid: 7, name: Array("directory".utf8), flags: 0, mode: 0)) {
      XCTAssertEqual($0 as? NinePClientError, .remoteError(NinePL.eisdir))
    }

    // The host syscall creates a missing regular file before O_DIRECTORY
    // makes its open fail ENOTDIR; the same parent fid can then open that
    // object by retrying without the directory-only bit.
    _ = try client.walk(fid: 1, newfid: 8, components: [])
    XCTAssertThrowsError(
      try client.lcreate(
        fid: 8, name: Array("ghost".utf8), flags: 2 | NinePL.openDirectory, mode: 0)
    ) { XCTAssertEqual($0 as? NinePClientError, .remoteError(NinePL.enotdir)) }
    _ = try client.lcreate(fid: 8, name: Array("ghost".utf8), flags: 2, mode: 0)
    try client.clunk(8)

    // Tmknod is independent of lcreate: the parent fid remains usable, a
    // regular file is representable exactly, and a FIFO must not silently
    // degrade into one.
    _ = try client.walk(fid: 1, newfid: 9, components: [])
    _ = try client.mknod(fid: 9, name: Array("node".utf8), mode: NinePL.typeRegular)
    XCTAssertThrowsError(
      try client.mknod(fid: 9, name: Array("node".utf8), mode: NinePL.typeRegular)
    ) { XCTAssertEqual($0 as? NinePClientError, .remoteError(NinePL.eexist)) }
    XCTAssertThrowsError(
      try client.mknod(fid: 9, name: Array("pipe".utf8), mode: NinePL.typeFIFO)
    ) { XCTAssertEqual($0 as? NinePClientError, .remoteError(NinePL.enotsup)) }
    try client.clunk(9)

    // Byte-range locks are server-boundary success because the client VFS is
    // the lock authority, but they still require an opened fid. The GETLOCK
    // answer is UNLCK with exact range and client bytes.
    _ = try client.walk(fid: 1, newfid: 10, components: [Array("created".utf8)])
    _ = try client.lopen(10, flags: 2)
    let claim = NinePLock(
      type: NinePL.lockTypeWrite, start: 7, length: 19, processID: 1234,
      clientID: Array("client-a".utf8))
    XCTAssertEqual(try client.lock(fid: 10, claim: claim, flags: 0), NinePL.lockSuccess)
    XCTAssertEqual(
      try client.getlock(fid: 10, claim: claim),
      NinePLock(
        type: NinePL.lockTypeUnlocked, start: 7, length: 19, processID: 1234,
        clientID: Array("client-a".utf8)))
    try client.clunk(10)
    _ = try client.walk(fid: 1, newfid: 11, components: [Array("created".utf8)])
    XCTAssertThrowsError(try client.lock(fid: 11, claim: claim, flags: 0)) {
      XCTAssertEqual($0 as? NinePClientError, .remoteError(NinePL.ebadf))
    }

    // Flush is a success-only cancellation boundary in this synchronous
    // independent server, including an old tag that was never active.
    XCTAssertNoThrow(try client.flush(tag: 77))
  }

  /// With the independent server answering `unknown` to 9P2000.L, the
  /// client falls back to base 9P2000 exactly once and the volume keeps its
  /// smaller truthful surface: create, positional I/O, stat-record
  /// enumeration and same-directory wstat rename/resize are real, while
  /// atomic append, statfs, sync, links and xattrs are unsupported rather
  /// than emulated.
  func testBaseDialectAgainstIndependentServer() throws {
    let transport = try NinePProcessTransport(python: python(), script: script, arguments: ["--base-only"])
    let client = NinePClient(transport: transport)
    let mounted = try NinePVolume(client: client, user: Array("tarwin".utf8))
    XCTAssertEqual(client.dialect, .base)

    let blocked = try mounted.create(parent: mounted.root, name: Array("blocked".utf8), directory: true)
    _ = try mounted.create(parent: blocked, name: Array("child".utf8), directory: false)
    XCTAssertThrowsError(try mounted.remove(parent: mounted.root, name: Array("blocked".utf8))) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .notEmpty)
    }
    XCTAssertEqual(try mounted.attributes(blocked).type, .directory)

    let directory = try mounted.create(parent: mounted.root, name: Array("dir".utf8), directory: true)
    let file = try mounted.create(parent: directory, name: Array("file".utf8), directory: false)
    XCTAssertEqual(try mounted.write(file, offset: 0, bytes: Array("base".utf8)), 4)
    XCTAssertThrowsError(try mounted.write(file, offset: .max, bytes: Array("!".utf8))) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported)
    }
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 16), Array("base".utf8))

    try mounted.resize(file, to: 2)
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 16), Array("ba".utf8))
    try mounted.rename(
      parent: directory, name: Array("file".utf8), to: directory, newName: Array("renamed".utf8),
      mode: .noReplace)
    XCTAssertEqual(try mounted.lookup(parent: directory, name: Array("renamed".utf8)), file)
    XCTAssertEqual(try mounted.entry(parent: directory, index: 0)?.name, Array("renamed".utf8))

    XCTAssertThrowsError(try mounted.statistics()) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(try mounted.sync()) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(try mounted.link(file, into: mounted.root, name: Array("hard".utf8))) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported)
    }
    XCTAssertThrowsError(try mounted.setXattr(file, name: Array("user.x".utf8), value: [1])) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported)
    }
  }
}
