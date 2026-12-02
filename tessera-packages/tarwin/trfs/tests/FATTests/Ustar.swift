import Foundation
import TRFS
import TarwinArchive
import TarwinFsWire
import TarwinReadOnlyFS
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func archiveMonotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

let endOfArchive = [UInt8](repeating: 0, count: 1024)
func archiveRecord(
  _ name: String, type: UInt8 = 48, data: [UInt8] = [],
  adjust: (inout [UInt8]) -> Void = { _ in }
) -> [UInt8] {
  var b = [UInt8](repeating: 0, count: 512)
  b.replaceSubrange(0..<name.utf8.count, with: name.utf8)
  b.replaceSubrange(124..<135, with: String(format: "%011llo", UInt64(data.count)).utf8)
  b.replaceSubrange(148..<156, with: repeatElement(32, count: 8))
  b[156] = type
  b.replaceSubrange(257..<265, with: [117, 115, 116, 97, 114, 0, 48, 48])
  adjust(&b)
  let sum = b.reduce(0) { $0 + Int($1) }
  b.replaceSubrange(148..<154, with: String(format: "%06o", sum).utf8)
  b[154] = 0
  return b + data + [UInt8](repeating: 0, count: (512 - data.count % 512) % 512)
}

func symlinkRecord(_ name: String, target: [UInt8]) -> [UInt8] {
  precondition((1...100).contains(target.count))
  return archiveRecord(name, type: 50) { header in
    header.replaceSubrange(157..<(157 + target.count), with: target)
  }
}

func hardlinkRecord(_ name: String, target: [UInt8]) -> [UInt8] {
  precondition((1...100).contains(target.count))
  return archiveRecord(name, type: 49) { header in
    header.replaceSubrange(157..<(157 + target.count), with: target)
  }
}

private struct ArchiveShares: ReadOnlyShares {
  var request: UInt64 = 1, capacity: UInt32 = 0, output: [UInt8] = []
  func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? { nil }
  mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard request == self.request, share == 2, capacity == self.capacity, bytes.count <= capacity
    else { return false }
    output = bytes
    return true
  }
}

private func serverCall<M: VolumeMedia>(
  _ op: FsOp, volume: UstarVolume<M>, node: UInt64, capacity: UInt32, status: FsStatus
) -> [UInt8] {
  var received: [UInt8] = []
  mounted(volume) { kernel, server in
    var shares = ArchiveShares(capacity: capacity)
    let pending = kernel.submit(
      op, node: VolumeNode(volume: 9, node: node), other: VolumeNode(volume: 0, node: 0),
      offset: 0, input: 0, inputBytes: 0, output: capacity == 0 ? 0 : 2, outputBytes: capacity,
      resolveShare: { id in
        FsShare(volume: 9, id: id, backing: 20, offset: 0, length: capacity, writable: true)
      })
    guard case .ring(.transferred) = pending else {
      XCTFail("readLink request rejected")
      return
    }
    XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .replied)
    XCTAssertEqual(
      kernel.poll(signalSpace: {}, revoke: { _ in false }, deliver: { _, _ in XCTFail() }),
      .retiring)
    XCTAssertEqual(
      kernel.poll(
        signalSpace: {}, revoke: { _ in true },
        deliver: { _, done in XCTAssertEqual(done.status, status) }), .completed)
    received = shares.output
  }
  return received
}

private func readLinkThroughServer<M: VolumeMedia>(
  _ volume: UstarVolume<M>, node: UInt64, capacity: UInt32, status: FsStatus
) -> [UInt8] {
  serverCall(.readLink, volume: volume, node: node, capacity: capacity, status: status)
}

private func executableOnPath(_ name: String, fileManager: FileManager) -> String? {
  for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
    let path = URL(fileURLWithPath: String(directory)).appendingPathComponent(name).path
    if fileManager.isExecutableFile(atPath: path) { return path }
  }
  return nil
}

private func chainedHardlinkArchive(_ links: Int) -> [UInt8] {
  var image = archiveRecord("f", data: [42])
  var target = Array("f".utf8)
  for index in 0..<links {
    let name = String(format: "l%04d", index)
    image += hardlinkRecord(name, target: target)
    target = Array(name.utf8)
  }
  return image + endOfArchive
}

private func chainedHardlinkMountCost(links: Int) throws -> UInt64 {
  let image = chainedHardlinkArchive(links)
  var best = UInt64.max
  for _ in 0..<3 {
    let start = archiveMonotonicNanoseconds()
    _ = try UstarVolume(Media(data: image))
    best = min(best, archiveMonotonicNanoseconds() - start)
  }
  return best
}

final class UstarTests: XCTestCase {
  func testIndependentUstarWithSplitPrefixThroughFileRead() throws {
    let fm = FileManager.default
    guard let exe = executableOnPath("tar", fileManager: fm) else {
      throw XCTSkip("tar required for independent archive fixture")
    }
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let source = tmp.appendingPathComponent("src")
    let archive = tmp.appendingPathComponent("archive")
    let first = String(repeating: "long-", count: 13)
    let second = String(repeating: "sub-", count: 11)
    let nested = source.appendingPathComponent(first).appendingPathComponent(second)
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmp) }
    let bytes = (0..<3109).map { UInt8(truncatingIfNeeded: $0 * 31) }
    let file = "Case Sensitive.bin"
    try Data(bytes).write(to: nested.appendingPathComponent(file))
    let tar = Process()
    tar.executableURL = URL(fileURLWithPath: exe)
    tar.arguments = ["--format=ustar", "-cf", archive.path, "-C", source.path, "."]
    tar.environment = ProcessInfo.processInfo.environment.merging(["COPYFILE_DISABLE": "1"]) {
      _, n in n
    }
    try tar.run()
    tar.waitUntilExit()
    XCTAssertEqual(tar.terminationStatus, 0)
    let v = try UstarVolume(Media(data: Array(try Data(contentsOf: archive))))
    let sub = try v.lookup(
      parent: v.lookup(parent: v.root, name: Array(first.utf8)), name: Array(second.utf8))
    let id = try v.lookup(parent: sub, name: Array(file.utf8))
    XCTAssertThrowsError(try v.lookup(parent: sub, name: Array(file.lowercased().utf8)))
    XCTAssertEqual(try v.bytes(node: id, offset: 503, count: 31), Array(bytes[503..<534]))
    throughServer(v, folders: [first, second], file: file, expected: bytes)
    readMountedMedia(v, node: id, expected: bytes)
  }

  func testIndependentUstarHardLinkReadsTheSameBytes() throws {
    let fm = FileManager.default
    guard let exe = executableOnPath("tar", fileManager: fm) else {
      throw XCTSkip("tar required for independent archive fixture")
    }
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let source = tmp.appendingPathComponent("src")
    try fm.createDirectory(at: source, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmp) }
    let bytes = (0..<1733).map { UInt8(truncatingIfNeeded: $0 * 23) }
    let original = source.appendingPathComponent("orig")
    let alias = source.appendingPathComponent("alias")
    try Data(bytes).write(to: original)
    try fm.linkItem(atPath: original.path, toPath: alias.path)
    let archive = tmp.appendingPathComponent("archive")
    let tar = Process()
    tar.executableURL = URL(fileURLWithPath: exe)
    tar.arguments = ["--format=ustar", "-cf", archive.path, "-C", source.path, "orig", "alias"]
    try tar.run()
    tar.waitUntilExit()
    XCTAssertEqual(tar.terminationStatus, 0)
    let volume = try UstarVolume(Media(data: Array(try Data(contentsOf: archive))))
    for name in ["orig", "alias"] {
      let id = try volume.lookup(parent: volume.root, name: Array(name.utf8))
      XCTAssertEqual(try volume.bytes(node: id, offset: 0, count: bytes.count), bytes)
    }
  }

  func testSymlinkTargetsAreByteExactAndServedThroughReadLink() throws {
    let target: [UInt8] = [46, 46, 47, 0xff, 45, 116]
    let image =
      archiveRecord("target", data: [9]) + symlinkRecord("dir/link", target: target) + endOfArchive
    let volume = try UstarVolume(Media(data: image))
    let file = try volume.lookup(parent: volume.root, name: Array("target".utf8))
    let directory = try volume.lookup(parent: volume.root, name: Array("dir".utf8))
    let link = try volume.lookup(parent: directory, name: Array("link".utf8))
    XCTAssertEqual(try volume.linkTarget(node: link), target)
    XCTAssertNil(try volume.linkTarget(node: file))
    XCTAssertNil(try volume.linkTarget(node: directory))
    let attributes = FsEntry(
      bytes: serverCall(.getAttributes, volume: volume, node: link, capacity: 96, status: .ok))
    XCTAssertEqual(attributes?.type, .symlink)
    XCTAssertEqual(attributes?.size, 0)
    XCTAssertEqual(readLinkThroughServer(volume, node: link, capacity: 100, status: .ok), target)
    XCTAssertEqual(readLinkThroughServer(volume, node: link, capacity: 2, status: .noSpace), [])
    XCTAssertEqual(readLinkThroughServer(volume, node: file, capacity: 100, status: .notFound), [])
  }

  func testHardLinksShareTheirTargetBytesAcrossArchiveOrder() throws {
    let bytes = (0..<1409).map { UInt8(truncatingIfNeeded: $0 * 19) }
    let image =
      hardlinkRecord("early", target: Array("dir/original".utf8))
      + archiveRecord("dir/original", data: bytes)
      + hardlinkRecord("chain", target: Array("early".utf8))
      + hardlinkRecord("late", target: Array("chain".utf8))
      + endOfArchive
    let volume = try UstarVolume(Media(data: image))
    let directory = try volume.lookup(parent: volume.root, name: Array("dir".utf8))
    let original = try volume.lookup(parent: directory, name: Array("original".utf8))
    let early = try volume.lookup(parent: volume.root, name: Array("early".utf8))
    let late = try volume.lookup(parent: volume.root, name: Array("late".utf8))
    for id in [original, early, late] {
      XCTAssertEqual(try volume.node(id).size, bytes.count)
      XCTAssertEqual(try volume.bytes(node: id, offset: 501, count: 117), Array(bytes[501..<618]))
      XCTAssertNil(try volume.linkTarget(node: id))
    }
  }

  func testHardLinkResolutionCostDoesNotGrowQuadraticallyWithChainLength() throws {
    let small = try chainedHardlinkMountCost(links: 256)
    let large = try chainedHardlinkMountCost(links: 2048)
    print(
      "ustar hard-link mount: \(Double(small) / 256) ns per alias in a 256-link chain, "
        + "\(Double(large) / 2048) ns in a 2,048-link chain")
    XCTAssertLessThanOrEqual(Double(large) / 2048, Double(small) / 256 * 6)
  }

  func testReadLinkCostDoesNotGrowWithRequestHistory() throws {
    let target = [UInt8](repeating: 97, count: 100)
    let image = symlinkRecord("link", target: target) + endOfArchive
    let volume = try UstarVolume(Media(data: image))
    let link = try volume.lookup(parent: volume.root, name: Array("link".utf8))
    mounted(volume) { kernel, server in
      var shares = ArchiveShares(capacity: 100)
      let iterations = 3_000, batch = 500
      var times: [UInt64] = []
      var failures = 0
      var start = archiveMonotonicNanoseconds()
      for iteration in 0..<iterations {
        let pending = kernel.submit(
          .readLink, node: VolumeNode(volume: 9, node: link),
          other: VolumeNode(volume: 0, node: 0), offset: 0,
          input: 0, inputBytes: 0, output: 2, outputBytes: 100,
          resolveShare: { id in
            FsShare(volume: 9, id: id, backing: 30, offset: 0, length: 100, writable: true)
          })
        guard case .ring(.transferred) = pending else {
          failures += 1
          break
        }
        if server.step(shares: &shares, signalSpace: {}, signalReply: {}) != .replied {
          failures += 1
        }
        if kernel.poll(signalSpace: {}, revoke: { _ in false }, deliver: { _, _ in }) != .retiring {
          failures += 1
        }
        var completed = false
        if kernel.poll(
          signalSpace: {}, revoke: { _ in true },
          deliver: { _, done in completed = done.status == .ok && done.produced == 100 }) != .completed
          || !completed || shares.output != target
        {
          failures += 1
        }
        shares.request += 1
        if (iteration + 1) % batch == 0 {
          let end = archiveMonotonicNanoseconds()
          times.append(end - start)
          start = end
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(times.count, iterations / batch)
      if let first = times.prefix(2).min(), let last = times.suffix(2).min(), let final = times.last {
        print("readLink batch times (ns per \(batch)): \(times)")
        XCTAssertLessThanOrEqual(last, first * 3)
        XCTAssertLessThan(Double(final) / Double(batch), 100_000)
      }
    }
  }

  func testImplicitDirectoriesAndByteExactUtf8Names() throws {
    let marked = "e\u{301}"
    let composed = "\u{e9}"
    let image =
      archiveRecord("a/" + marked, data: [1]) + archiveRecord("a/", type: 53) + archiveRecord("a/" + composed, data: [2])
      + endOfArchive
    let v = try UstarVolume(Media(data: image))
    let dir = try v.lookup(parent: 1, name: [97])
    XCTAssertEqual(try v.entry(parent: dir, index: 0)?.name.utf8.map { $0 }, Array(marked.utf8))
    XCTAssertNil(try v.entry(parent: dir, index: 2))
    let a = try v.lookup(parent: dir, name: Array(marked.utf8))
    let b = try v.lookup(parent: dir, name: Array(composed.utf8))
    XCTAssertNotEqual(a, b)
    XCTAssertEqual(try v.bytes(node: a, offset: 0, count: 2), [1])
    XCTAssertEqual(try v.bytes(node: b, offset: 0, count: 2), [2])
    XCTAssertEqual(try v.bytes(node: b, offset: .max, count: 2), [])
    XCTAssertThrowsError(try v.bytes(node: b, offset: 0, count: 1 << 21))
  }

  func testRejectsUnsafeNamesDuplicateEntriesAndSpecialFileTypes() {
    for name in ["/a", "../b", "a/../b", "a//b", "a/./b", "a/", "", "./", "line\nbreak"] {
      XCTAssertThrowsError(try UstarVolume(Media(data: archiveRecord(name) + endOfArchive)), name)
    }
    for type: UInt8 in [51, 52, 54, 55] {
      XCTAssertThrowsError(try UstarVolume(Media(data: archiveRecord("x", type: type) + endOfArchive)))
    }
    for bytes in [
      hardlinkRecord("x", target: Array("missing".utf8)),
      hardlinkRecord("x", target: Array("../x".utf8)),
      hardlinkRecord("x", target: Array("/x".utf8)),
      archiveRecord("x", type: 49, data: [1], adjust: { $0[157] = 120 }),
      archiveRecord("d", type: 53) + hardlinkRecord("x", target: Array("d".utf8)),
      symlinkRecord("l", target: Array("x".utf8)) + archiveRecord("x", data: [1])
        + hardlinkRecord("h", target: Array("l".utf8)),
      hardlinkRecord("a", target: Array("b".utf8)) + hardlinkRecord("b", target: Array("a".utf8)),
    ] {
      XCTAssertThrowsError(try UstarVolume(Media(data: bytes + endOfArchive)))
    }
    for bytes in [
      archiveRecord("x", type: 50) + endOfArchive,
      archiveRecord("x", type: 50, data: [1]) + endOfArchive,
      archiveRecord(
        "x", type: 50,
        adjust: {
          $0[157] = 97
          $0[159] = 1
        }) + endOfArchive,
    ] {
      XCTAssertThrowsError(try UstarVolume(Media(data: bytes)))
    }
    for records in [
      archiveRecord("a") + archiveRecord("a"), archiveRecord("a") + archiveRecord("a/b"),
      archiveRecord("a/b") + archiveRecord("a"), archiveRecord("a/", type: 53) + archiveRecord("a/", type: 53),
    ] {
      XCTAssertThrowsError(try UstarVolume(Media(data: records + endOfArchive)))
    }
  }

  func testBadSizeChecksumTruncationAndTrailingImagesFailMount() {
    let good = archiveRecord("x", data: [42])
    var corrupt = good
    corrupt[42] ^= 4
    let cases = [
      corrupt + endOfArchive, good + Array(endOfArchive.prefix(512)),
      good + endOfArchive + good, Array(good.prefix(512)) + endOfArchive,
      archiveRecord("d", type: 53, data: [42]) + endOfArchive,
      archiveRecord("x", adjust: { $0[124] = 0xff }) + endOfArchive,
      archiveRecord("x", adjust: { $0[134] = 57 }) + endOfArchive,
      archiveRecord("x", adjust: { $0[157] = 97 }) + endOfArchive,
    ]
    for bytes in cases { XCTAssertThrowsError(try UstarVolume(Media(data: bytes))) }
    XCTAssertNoThrow(try UstarVolume(Media(data: endOfArchive)))
  }

  func testPaxPathOverridesTheHeaderNameForLongPaths() throws {
    let first = String(repeating: "a", count: 120)
    let second = String(repeating: "b", count: 120)
    let long = first + "/" + second
    let bytes = (0..<980).map { UInt8(truncatingIfNeeded: $0 * 17) }
    let image =
      archiveRecord("PaxHeader", type: 120, data: paxEntry("path", long))
      + archiveRecord("truncated", data: bytes) + endOfArchive
    let volume = try UstarVolume(Media(data: image))
    let directory = try volume.lookup(parent: volume.root, name: Array(first.utf8))
    let file = try volume.lookup(parent: directory, name: Array(second.utf8))
    XCTAssertEqual(try volume.node(file).size, bytes.count)
    XCTAssertEqual(try volume.bytes(node: file, offset: 300, count: 100), Array(bytes[300..<400]))
    XCTAssertThrowsError(try volume.lookup(parent: volume.root, name: Array("truncated".utf8)))
  }

  func testPaxSizeOverrideGovernsFileLengthAndPayload() throws {
    let bytes = (0..<700).map { UInt8(truncatingIfNeeded: $0 * 13) }
    let image =
      archiveRecord("PaxHeader", type: 120, data: paxEntry("size", "700"))
      + archiveRecord(
        "f", data: bytes,
        adjust: { header in
          // The header field carries a wrong small length; the override wins.
          header.replaceSubrange(124..<135, with: String(format: "%011llo", 0).utf8)
        }) + endOfArchive
    let volume = try UstarVolume(Media(data: image))
    let file = try volume.lookup(parent: volume.root, name: Array("f".utf8))
    XCTAssertEqual(try volume.node(file).size, 700)
    XCTAssertEqual(try volume.bytes(node: file, offset: 699, count: 2), Array(bytes[699...]))
    XCTAssertEqual(try volume.bytes(node: file, offset: 0, count: 700), bytes)
  }

  func testPaxLinkpathAndGnuLongLinkSupplyExactSymlinkTargets() throws {
    let longTarget = Array((1...9).map { String(repeating: "piece\($0)-", count: 12) }.joined().utf8)
    let paxImage =
      archiveRecord("PaxHeader", type: 120, data: paxEntry("linkpath", String(decoding: longTarget, as: UTF8.self)))
      + symlinkRecord("link", target: Array("short".utf8)) + endOfArchive
    let paxVolume = try UstarVolume(Media(data: paxImage))
    let paxLink = try paxVolume.lookup(parent: paxVolume.root, name: Array("link".utf8))
    XCTAssertEqual(try paxVolume.linkTarget(node: paxLink), longTarget)
    let gnuImage =
      archiveRecord("LongLink", type: 75, data: longTarget + [0])
      + symlinkRecord("link", target: Array("short".utf8)) + endOfArchive
    let gnuVolume = try UstarVolume(Media(data: gnuImage))
    let gnuLink = try gnuVolume.lookup(parent: gnuVolume.root, name: Array("link".utf8))
    XCTAssertEqual(try gnuVolume.linkTarget(node: gnuLink), longTarget)
  }

  func testGnuLongNameSuppliesTheEntryName() throws {
    let long = String(repeating: "long-component-", count: 9)
    let bytes = (0..<513).map { UInt8(truncatingIfNeeded: $0 * 7) }
    let image =
      archiveRecord("LongLink", type: 76, data: Array(long.utf8) + [0])
      + archiveRecord("short", data: bytes) + endOfArchive
    let volume = try UstarVolume(Media(data: image))
    let file = try volume.lookup(parent: volume.root, name: Array(long.utf8))
    XCTAssertEqual(try volume.bytes(node: file, offset: 0, count: 513), bytes)
    XCTAssertThrowsError(try volume.lookup(parent: volume.root, name: Array("short".utf8)))
  }

  func testPaxGlobalHeaderIsConsumedAndIgnored() throws {
    let bytes: [UInt8] = [1, 2, 3]
    let image =
      archiveRecord("Global", type: 103, data: paxEntry("comment", "nothing the volume models"))
      + archiveRecord("f", data: bytes) + endOfArchive
    let volume = try UstarVolume(Media(data: image))
    let file = try volume.lookup(parent: volume.root, name: Array("f".utf8))
    XCTAssertEqual(try volume.bytes(node: file, offset: 0, count: 3), bytes)
  }

  func testBase256SizeFieldCarriesTheFileLength() throws {
    let bytes = (0..<700).map { UInt8(truncatingIfNeeded: $0 * 11) }
    let image =
      archiveRecord(
        "f", data: bytes,
        adjust: { header in
          for index in 124..<136 { header[index] = 0 }
          header[124] = 0x80
          header[134] = 2
          header[135] = 0xbc
        }) + endOfArchive
    let volume = try UstarVolume(Media(data: image))
    let file = try volume.lookup(parent: volume.root, name: Array("f".utf8))
    XCTAssertEqual(try volume.node(file).size, 700)
    XCTAssertEqual(try volume.bytes(node: file, offset: 600, count: 100), Array(bytes[600...]))
  }

  func testMalformedPaxRecordsAndSparseExtensionsFailMount() {
    let valid = paxEntry("path", "f")
    var badLength = valid
    badLength[0] = UInt8(ascii: "8")
    let cases: [[UInt8]] = [
      badLength,
      Array("10 path=f".utf8),
      Array("9 pathf\n".utf8).map { $0 },
      paxEntry("path", "f") + paxEntry("path", "g"),
      paxEntry("size", "12x"),
      paxEntry("size", ""),
      paxEntry("GNU.sparse.major", "1"),
      paxEntry("GNU.sparse.size", "100"),
    ]
    for payload in cases {
      let image = archiveRecord("PaxHeader", type: 120, data: payload)
        + archiveRecord("f", data: [1]) + endOfArchive
      XCTAssertThrowsError(try UstarVolume(Media(data: image)), "payload \(payload)")
    }
    // An empty override value names nothing.
    let emptyPath = archiveRecord("PaxHeader", type: 120, data: paxEntry("path", ""))
      + archiveRecord("f", data: [1]) + endOfArchive
    XCTAssertThrowsError(try UstarVolume(Media(data: emptyPath)))
  }

  func testIndependentDefaultTarArchiveWithLongNamesMounts() throws {
    let fm = FileManager.default
    guard let exe = executableOnPath("tar", fileManager: fm) else {
      throw XCTSkip("tar required for independent archive fixture")
    }
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let source = tmp.appendingPathComponent("src")
    let first = String(repeating: "long-", count: 30)
    let nested = source.appendingPathComponent(first)
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmp) }
    let bytes = (0..<2049).map { UInt8(truncatingIfNeeded: $0 * 29) }
    let file = String(repeating: "deep-", count: 30) + ".bin"
    try Data(bytes).write(to: nested.appendingPathComponent(file))
    let linkTarget = String(repeating: "../up-", count: 30) + file
    try fm.createSymbolicLink(
      atPath: nested.appendingPathComponent("link").path, withDestinationPath: linkTarget)
    let archive = tmp.appendingPathComponent("archive")
    let tar = Process()
    tar.executableURL = URL(fileURLWithPath: exe)
    // No --format: the writer's default, which emits extended entries for
    // what the fixed ustar fields cannot carry.
    tar.arguments = ["-cf", archive.path, "-C", source.path, "."]
    tar.environment = ProcessInfo.processInfo.environment.merging(["COPYFILE_DISABLE": "1"]) {
      _, n in n
    }
    try tar.run()
    tar.waitUntilExit()
    XCTAssertEqual(tar.terminationStatus, 0)
    let volume = try UstarVolume(Media(data: Array(try Data(contentsOf: archive))))
    let directory = try volume.lookup(parent: volume.root, name: Array(first.utf8))
    let id = try volume.lookup(parent: directory, name: Array(file.utf8))
    XCTAssertEqual(try volume.bytes(node: id, offset: 1024, count: 100), Array(bytes[1024..<1124]))
    let link = try volume.lookup(parent: directory, name: Array("link".utf8))
    XCTAssertEqual(try volume.linkTarget(node: link), Array(linkTarget.utf8))
  }
}

/// One `<len> <key>=<value>\n` PAX record, with the length field counting
/// its own digits exactly as the format requires.
func paxEntry(_ key: String, _ value: String) -> [UInt8] {
  let body = Array("\(key)=\(value)\n".utf8)
  var length = body.count + 2
  while String(length).utf8.count + 1 + body.count != length {
    length = String(length).utf8.count + 1 + body.count
  }
  return Array("\(length) ".utf8) + body
}
