import Foundation
import XCTest

import TarwinNetFS
import TarwinReadOnlyFS
import TarwinVirtioFS

private struct FuseInteropError: Error {}

/// Exact FUSE frame transport over the independent server process's byte
/// streams. virtio-fs is message-framed rather than stream-framed, so the
/// adapter uses each reply header's length as the only frame boundary. It
/// never exposes a short read as a reply prefix.
final class FuseProcessTransport: FuseMessageTransport {
  let process: Process
  let input: FileHandle
  let exact: NinePFileDescriptorTransport
  private var open = true

  init(python: String, script: String) throws {
    process = Process()
    process.executableURL = URL(fileURLWithPath: python)
    process.arguments = [script]
    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    input = stdinPipe.fileHandleForWriting
    guard let exact = NinePFileDescriptorTransport(
      readDescriptor: stdoutPipe.fileHandleForReading.fileDescriptor,
      writeDescriptor: stdinPipe.fileHandleForWriting.fileDescriptor,
      closeOnInvalidate: false)
    else { throw FuseInteropError() }
    self.exact = exact
    try process.run()
  }

  deinit {
    exact.invalidate()
    try? input.close()
    process.terminate()
    process.waitUntilExit()
  }

  func invalidate() {
    open = false
    exact.invalidate()
  }

  func exchange(_ frame: [UInt8], highPriority: Bool, replyCapacity: Int) -> [UInt8]? {
    guard open, exact.writeAll(frame) else {
      invalidate()
      return nil
    }
    if highPriority { return [] }
    guard let header = exact.readAll(16), header.count == 16 else {
      invalidate()
      return nil
    }
    let length = Int(FuseWire.readU32(header, 0))
    guard length >= 16, length <= max(replyCapacity, 16), length <= 2 * 1024 * 1024,
      let body = exact.readAll(length - 16), body.count == length - 16
    else {
      invalidate()
      return nil
    }
    return header + body
  }
}

private final class InteropCpuMappings {
  var events: [String] = []
  var nextToken: UInt64 = 1

  var boundary: VirtioFSDaxCpuBoundary {
    VirtioFSDaxCpuBoundary(
      map: { [self] offset, length, writable in
        let token = nextToken
        nextToken += 1
        events.append("map:\(token):\(offset):\(length):\(writable ? "write" : "read")")
        return token
      },
      unmap: { [self] token in
        events.append("unmap:\(token)")
        return true
      })
  }
}

/// Wire-interoperability evidence for the virtio-fs/FUSE client: the Swift
/// volume speaking real FUSE 7.34 frames to `tools/fuse_ref.py`, a
/// dependency-free second implementation of the server side sharing no code
/// with the Swift implementation. This is implementation diversity inside the
/// repository, not a third-party virtiofsd authority.
final class FuseInteropTests: XCTestCase {
  private let script = packageRoot.appendingPathComponent("tools/fuse_ref.py").path

  private func python() throws -> String { try pythonForWireReference() }

  private func volume() throws -> (FuseProcessTransport, FuseVolume) {
    let transport = try FuseProcessTransport(python: python(), script: script)
    return (transport, try FuseVolume(client: FuseClient(transport: transport)))
  }

  /// The independent server negotiates FUSE 7.34 and the volume's namespace,
  /// positional I/O, append handle, exact-entry rename modes, links, xattrs
  /// and sync surface cross the wire against an implementation that shares
  /// no code with the client.
  func testWritableVolumeAgainstIndependentFuseServer() throws {
    let (_, mounted) = try volume()

    let directory = try mounted.create(parent: mounted.root, name: Array("dir".utf8), directory: true)
    let file = try mounted.create(parent: directory, name: Array("file".utf8), directory: false)
    XCTAssertEqual(try mounted.write(file, offset: 0, bytes: Array("interop".utf8)), 7)
    XCTAssertEqual(try mounted.write(file, offset: UInt64.max, bytes: Array("!".utf8)), 1)
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 32), Array("interop!".utf8))
    XCTAssertEqual(try mounted.attributes(file).size, 8)

    try mounted.resize(file, to: 4)
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 32), Array("inte".utf8))
    XCTAssertEqual(try mounted.write(file, offset: 4, bytes: Array("op".utf8)), 2)
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 16), Array("inteop".utf8))

    let target = Array("dir/file".utf8)
    let symlink = try mounted.symbolicLink(parent: mounted.root, name: Array("sym".utf8), target: target)
    XCTAssertEqual(try mounted.readLink(symlink), target)
    XCTAssertEqual(try mounted.attributes(symlink).type, .symlink)

    try mounted.link(file, into: mounted.root, name: Array("hard".utf8))
    XCTAssertEqual(try mounted.lookup(parent: mounted.root, name: Array("hard".utf8)), file)
    try mounted.remove(parent: directory, name: Array("file".utf8))
    XCTAssertEqual(try mounted.lookup(parent: mounted.root, name: Array("hard".utf8)), file)
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 16), Array("inteop".utf8))

    try mounted.setXattr(file, name: Array("user.binary".utf8), value: [0, 1, 0, 255])
    XCTAssertEqual(try mounted.getXattr(file, name: Array("user.binary".utf8)), [0, 1, 0, 255])
    XCTAssertEqual(try mounted.listXattr(file), [Array("user.binary".utf8)])
    try mounted.removeXattr(file, name: Array("user.binary".utf8))
    XCTAssertTrue(try mounted.listXattr(file).isEmpty)

    let highXattr: [UInt8] = [117, 115, 101, 114, 46, 255]
    let lowXattr: [UInt8] = [117, 115, 101, 114, 46, 128]
    try mounted.setXattr(file, name: highXattr, value: [2])
    try mounted.setXattr(file, name: lowXattr, value: [1])
    XCTAssertEqual(try mounted.getXattr(file, name: highXattr), [2])
    XCTAssertEqual(try mounted.listXattr(file), [lowXattr, highXattr])
    XCTAssertThrowsError(try mounted.link(symlink, into: mounted.root, name: Array("badlink".utf8))) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .invalid)
    }
    XCTAssertThrowsError(try mounted.lookup(parent: mounted.root, name: Array("badlink".utf8)))

    // FALLOCATE's backing-reservation mode is invisible in memory, but
    // hole punching and zero range have exact visible byte behavior while
    // KEEP_SIZE forbids EOF movement. The independent server must implement
    // those semantics rather than merely acknowledging the opcode.
    let allocated = try mounted.create(parent: mounted.root, name: Array("allocated".utf8), directory: false)
    XCTAssertEqual(try mounted.write(allocated, offset: 0, bytes: Array("abcdef".utf8)), 6)
    try mounted.allocate(allocated, at: 1, length: 3, options: 1)
    XCTAssertEqual(try mounted.read(allocated, offset: 0, count: 6), [97, 0, 0, 0, 101, 102])
    try mounted.allocate(allocated, at: 4, length: 2, options: 2)
    XCTAssertEqual(try mounted.read(allocated, offset: 0, count: 6), [97, 0, 0, 0, 0, 0])
    try mounted.allocate(allocated, at: 0, length: 128 * 1024, options: 0)
    XCTAssertEqual(try mounted.attributes(allocated).size, 6)

    let other = try mounted.create(parent: mounted.root, name: Array("other".utf8), directory: false)
    XCTAssertEqual(try mounted.write(other, offset: 0, bytes: [2]), 1)
    try mounted.rename(
      parent: mounted.root, name: Array("hard".utf8), to: mounted.root,
      newName: Array("other".utf8), mode: .exchange)
    XCTAssertEqual(try mounted.lookup(parent: mounted.root, name: Array("hard".utf8)), other)
    XCTAssertEqual(try mounted.lookup(parent: mounted.root, name: Array("other".utf8)), file)
    XCTAssertEqual(try mounted.read(other, offset: 0, count: 1), [2])
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 1), [105])

    var names: [[UInt8]] = []
    var index: UInt64 = 0
    while let entry = try mounted.entry(parent: mounted.root, index: index) {
      names.append(entry.name)
      index += 1
    }
    XCTAssertTrue(names.contains(Array("dir".utf8)))
    XCTAssertTrue(names.contains(Array("sym".utf8)))
    XCTAssertTrue(names.contains(Array("hard".utf8)))
    XCTAssertTrue(names.contains(Array("other".utf8)))

    XCTAssertGreaterThan(try mounted.statistics().freeBlocks, 0)
    XCTAssertNoThrow(try mounted.sync())

    try mounted.remove(parent: mounted.root, name: Array("hard".utf8))
    try mounted.remove(parent: mounted.root, name: Array("other".utf8))
    XCTAssertThrowsError(try mounted.lookup(parent: mounted.root, name: Array("other".utf8)))
    XCTAssertEqual(try mounted.read(file, offset: 0, count: 6), Array("inteop".utf8))
  }

  /// Repeating one lookup sends exact duplicate FORGET traffic through the
  /// high-priority one-way path even in process-stream interop. The first
  /// reference remains pinned until session teardown.
  func testDuplicateLookupReferencesCrossIndependentOneWayWire() throws {
    let (_, mounted) = try volume()
    let file = try mounted.create(parent: mounted.root, name: Array("file".utf8), directory: false)
    for _ in 0..<32 {
      XCTAssertEqual(try mounted.lookup(parent: mounted.root, name: Array("file".utf8)), file)
    }
    XCTAssertTrue(try mounted.read(file, offset: 0, count: 1).isEmpty)
  }

  /// DAX setup/removal crosses the same independent wire implementation:
  /// INIT negotiates MAP_ALIGNMENT, SETUPMAPPING carries the exact aligned
  /// file/window range and authorizing handle, CPU unmapping precedes
  /// REMOVEMAPPING, and successful removal releases exactly that handle.
  func testDaxMappingLifecycleAgainstIndependentServer() throws {
    let transport = try FuseProcessTransport(python: python(), script: script)
    let client = FuseClient(transport: transport)
    let mounted = try FuseVolume(client: client, wantedFuseFlags: FuseWire.mapAlignmentFlag)
    let session = try XCTUnwrap(client.session)
    XCTAssertEqual(session.mapAlignment, 12)

    let recorder = InteropCpuMappings()
    let window = try XCTUnwrap(VirtioFSDaxWindow(length: 2 * 4096, session: session, cpu: recorder.boundary))
    let file = try mounted.create(parent: mounted.root, name: Array("dax".utf8), directory: false)
    XCTAssertEqual(try mounted.write(file, offset: 0, bytes: [UInt8](repeating: 90, count: 8192)), 8192)

    let mapping = try mounted.setupDaxMapping(
      file, window: window, fileOffset: 0, length: 4096, access: .readWrite)
    XCTAssertEqual(mapping.length, 4096)
    XCTAssertEqual(recorder.events.count, 1)
    XCTAssertTrue(recorder.events[0].hasSuffix(":write"))

    try window.remove(mapping, client: client)
    XCTAssertEqual(recorder.events.count, 2)
    XCTAssertTrue(recorder.events[1].hasPrefix("unmap:"))

    // The removed window extent is reusable. The independent server treats
    // SETUPMAPPING overlap as atomic replacement and REMOVEMAPPING as a
    // window-range edit, so successful reuse crosses the real operation
    // shape rather than a client-only allocator fiction.
    let again = try mounted.setupDaxMapping(
      file, window: window, fileOffset: 4096, length: 4096, access: .read)
    XCTAssertEqual(again.windowOffset, mapping.windowOffset)
    try window.remove(again, client: client)
  }
}
