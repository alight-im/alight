import TRFS
import TarwinArchive
import TarwinDevice
import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func nanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// A volume kept as a table, so a test can state any shape, link targets a
/// well-formed archive cannot hold included.
private struct TreeNode: ReadOnlyNode {
  var id: UInt64
  var name: String
  var size: Int
  var directory: Bool
  var symlink: Bool
  var parent: UInt64
  var target: [UInt8] = []
}
private struct Tree: ReadOnlyVolume {
  static var maxNameBytes: UInt32 { 255 }
  var nodes: [UInt64: TreeNode] = [1: TreeNode(id: 1, name: "", size: 0, directory: true, symlink: false, parent: 0)]
  var names: [UInt64: [[UInt8]: UInt64]] = [:]
  var root: UInt64 { 1 }
  var geometry: ReadOnlyVolumeGeometry {
    ReadOnlyVolumeGeometry(blockBytes: 512, totalBlocks: 8, freeBlocks: 0, totalNodes: UInt64(nodes.count))!
  }
  @discardableResult mutating func add(
    _ parent: UInt64, _ name: String, directory: Bool = false, link: String? = nil, size: Int = 0
  ) -> UInt64 {
    let id = UInt64(nodes.count + 1)
    nodes[id] = TreeNode(
      id: id, name: name, size: link?.utf8.count ?? size, directory: directory,
      symlink: link != nil, parent: parent, target: Array((link ?? "").utf8))
    names[parent, default: [:]][Array(name.utf8)] = id
    return id
  }
  func node(_ id: UInt64) throws -> TreeNode {
    guard let node = nodes[id] else { throw VolumeError.notFound }
    return node
  }
  func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64 {
    guard try node(parent).directory else { throw VolumeError.notDirectory }
    guard let id = names[parent]?[name] else { throw VolumeError.notFound }
    return id
  }
  func entry(parent: UInt64, index: UInt64) throws -> TreeNode? { nil }
  func bytes(node: UInt64, offset: UInt64, count: Int) throws -> [UInt8] { [] }
  func linkTarget(node: UInt64) throws -> [UInt8]? {
    let found = try self.node(node)
    return found.symlink ? found.target : nil
  }
  /// The same names by the rule alone, with no server between.
  func direct(_ start: UInt64, _ path: String, follow: Bool, storage: TrfsWalkStorage) -> Walk {
    scopedLookup(start, Array(path.utf8), follow, storage: storage) { parent, name, target in
      guard let id = names[parent]?[Array(name)], let node = nodes[id] else { return .missing }
      if node.directory { return .directory(id) }
      guard node.symlink else { return .file(id) }
      for (index, byte) in node.target.enumerated() where index < target.count {
        target[index] = byte
      }
      return .symlink(id, node.target.count)
    }
  }
}

/// The server's side of the two stages: it reaches a stage only while the
/// request that names it is outstanding.
private struct StageShares: ReadOnlyShares {
  let input: UnsafeMutableRawBufferPointer, output: UnsafeMutableRawBufferPointer
  var outstanding: FsRecord?
  var refused = 0
  mutating func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? {
    guard let r = outstanding, r.id == request, r.input == share, r.inputBytes == length else {
      refused += 1
      return nil
    }
    return Array(UnsafeRawBufferPointer(rebasing: input[0..<Int(length)]))
  }
  mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard let r = outstanding, r.id == request, r.output == share, r.outputBytes == capacity,
      bytes.count <= capacity
    else {
      refused += 1
      return false
    }
    for (index, byte) in bytes.enumerated() { output[index] = byte }
    return true
  }
}

private final class Stages {
  let walk = UnsafeMutableRawBufferPointer.allocate(
    byteCount: TrfsWalkStorage.byteCount, alignment: 8)
  let input = UnsafeMutableRawBufferPointer.allocate(byteCount: 255, alignment: 8)
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  deinit {
    walk.deallocate()
    input.deallocate()
    output.deallocate()
  }
  var storage: TrfsWalkStorage { TrfsWalkStorage(bytes: walk)! }
  func lookup(_ root: UInt64, _ path: String, follow: Bool) -> MountedLookup {
    Array(path.utf8).withUnsafeBytes { bytes in
      MountedLookup(
        volume: 9, epoch: 17, root: root, relative: bytes, followLinks: follow,
        storage: storage,
        input: FsStage(id: 1, backing: 40, offset: 0, bytes: input)!,
        output: FsStage(id: 2, backing: 41, offset: 0, bytes: output)!)!
    }
  }
}

/// Run one walk to its end against `server`.
private func walkThrough<V: ReadOnlyVolume>(
  _ lookup: inout MountedLookup, _ kernel: inout FsRingSession,
  _ server: inout ReadOnlyServer<V>, _ stages: Stages
) -> MountedLookupResult? {
  var shares = StageShares(input: stages.input, output: stages.output)
  var rounds = 0
  while lookup.result == nil, rounds < 100_000 {
    rounds += 1
    guard
      case .ring(.transferred) = lookup.publish(
        to: &kernel,
        events: { event in
          if case .request(_, _, let record) = event { shares.outstanding = record }
        })
    else { continue }
    guard server.step(shares: &shares, signalSpace: {}, signalReply: {}) == .replied else {
      return nil
    }
    shares.outstanding = nil
    var accepted = false
    guard
      kernel.pollRetired(
        signalSpace: {}, revoke: { _ in true }, deliver: { accepted = lookup.accept($0) })
        == .completed, accepted
    else { return nil }
  }
  XCTAssertEqual(shares.refused, 0)
  return lookup.result
}

private func resolve(_ tree: Tree, _ path: String, from root: UInt64 = 1, follow: Bool = true)
  -> MountedLookupResult?
{
  let stages = Stages()
  var result: MountedLookupResult?
  mounted(tree) { kernel, server in
    var lookup = stages.lookup(root, path, follow: follow)
    result = walkThrough(&lookup, &kernel, &server, stages)
  }
  return result
}

private func found(_ result: MountedLookupResult?) -> UInt64? {
  if case .found(let node) = result { return node.node }
  return nil
}

final class MountedLookupTests: XCTestCase {
  private func sample() -> (tree: Tree, ids: [String: UInt64]) {
    var tree = Tree()
    var ids: [String: UInt64] = [:]
    ids["docs"] = tree.add(1, "docs", directory: true)
    ids["docs/a"] = tree.add(ids["docs"]!, "a", directory: true)
    ids["docs/a/note"] = tree.add(ids["docs/a"]!, "note", size: 7)
    ids["docs/top"] = tree.add(ids["docs"]!, "top", size: 3)
    ids["secret"] = tree.add(1, "secret", size: 9)
    ids["docs/in"] = tree.add(ids["docs"]!, "in", link: "a/note")
    ids["docs/up"] = tree.add(ids["docs"]!, "up", link: "../secret")
    ids["docs/abs"] = tree.add(ids["docs"]!, "abs", link: "/secret")
    ids["docs/a/back"] = tree.add(ids["docs/a"]!, "back", link: "../top")
    ids["docs/a/here"] = tree.add(ids["docs/a"]!, "here", link: "..")
    ids["docs/self"] = tree.add(ids["docs"]!, "self", link: "self")
    ids["docs/dir"] = tree.add(ids["docs"]!, "dir", link: "a")
    return (tree, ids)
  }

  func testNamesResolveUnderTheNodeAndReportWhatTheyName() {
    let (tree, ids) = sample()
    XCTAssertEqual(
      resolve(tree, "docs/a/note"),
      .found(MountedNode(volume: 9, epoch: 17, node: ids["docs/a/note"]!, type: .file, size: 7)))
    XCTAssertEqual(
      resolve(tree, "a", from: ids["docs"]!),
      .found(MountedNode(volume: 9, epoch: 17, node: ids["docs/a"]!, type: .directory, size: 0)))
    // The empty path names the node itself.
    XCTAssertEqual(
      resolve(tree, "", from: ids["docs"]!),
      .found(MountedNode(volume: 9, epoch: 17, node: ids["docs"]!, type: .directory, size: 0)))
    XCTAssertEqual(resolve(tree, "docs/none"), .notFound)
    XCTAssertEqual(resolve(tree, "docs/top/x"), .notDirectory)
  }

  func testNoNameReachesAboveTheNode() {
    let (tree, ids) = sample()
    let docs = ids["docs"]!
    // The path grammar has no parent component at all.
    XCTAssertEqual(resolve(tree, "..", from: docs), .invalid)
    XCTAssertEqual(resolve(tree, "a/../../secret", from: docs), .invalid)
    XCTAssertEqual(resolve(tree, "/secret", from: docs), .invalid)
    // A link that climbs above the node, or names an absolute path, is an
    // escape from the node it was reached through, though the same link is
    // inside a node higher up.
    XCTAssertEqual(resolve(tree, "up", from: docs), .escape)
    XCTAssertEqual(resolve(tree, "abs", from: docs), .escape)
    XCTAssertEqual(found(resolve(tree, "docs/up")), ids["secret"])
    XCTAssertEqual(resolve(tree, "back", from: ids["docs/a"]!), .escape)
    XCTAssertEqual(found(resolve(tree, "a/back", from: docs)), ids["docs/top"])
  }

  func testLinksAreFollowedInsideTheNodeOrNamedThemselves() {
    let (tree, ids) = sample()
    let docs = ids["docs"]!
    XCTAssertEqual(found(resolve(tree, "in", from: docs)), ids["docs/a/note"])
    XCTAssertEqual(found(resolve(tree, "dir/note", from: docs)), ids["docs/a/note"])
    // A link back to a directory already passed ends on that directory.
    XCTAssertEqual(
      resolve(tree, "a/here", from: docs),
      .found(MountedNode(volume: 9, epoch: 17, node: docs, type: .directory, size: 0)))
    XCTAssertEqual(resolve(tree, "self", from: docs), .loop)
    // Without following, a last link is named itself and an inner one is
    // not a directory.
    XCTAssertEqual(
      resolve(tree, "in", from: docs, follow: false),
      .found(MountedNode(volume: 9, epoch: 17, node: ids["docs/in"]!, type: .symlink, size: 6)))
    XCTAssertEqual(resolve(tree, "dir/note", from: docs, follow: false), .notDirectory)
  }

  func testServerVolumesResolveExactlyAsTheRuleDoes() {
    // Random trees and random paths, links included: the walk through the
    // server and the rule run directly agree on every one.
    var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
    func random(_ bound: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((seed >> 33) % UInt64(bound))
    }
    let words = ["a", "b", "c", "d"]
    let stages = Stages()
    let direct = Stages()
    var outcomes = Set<String>()
    for _ in 0..<12 {
      var tree = Tree()
      var directories: [UInt64] = [1]
      for _ in 0..<24 {
        let parent = directories[random(directories.count)]
        let name = words[random(words.count)]
        if tree.names[parent]?[Array(name.utf8)] != nil { continue }
        switch random(4) {
        case 0, 1: directories.append(tree.add(parent, name, directory: true))
        case 2: tree.add(parent, name)
        default:
          let parts = (0...random(3)).map { _ in
            random(4) == 0 ? ".." : words[random(words.count)]
          }
          tree.add(parent, name, link: (random(8) == 0 ? "/" : "") + parts.joined(separator: "/"))
        }
      }
      mounted(tree) { kernel, server in
        for _ in 0..<160 {
          let start = directories[random(directories.count)]
          let path = (0...random(4)).map { _ in words[random(words.count)] }.joined(separator: "/")
          let follow = random(4) != 0
          let expected = tree.direct(start, path, follow: follow, storage: direct.storage)
          var lookup = stages.lookup(start, path, follow: follow)
          let got = walkThrough(&lookup, &kernel, &server, stages)
          switch (expected, got) {
          case (.found(let a), .found(let b)?):
            XCTAssertEqual(a, b.node, path)
            XCTAssertEqual(tree.nodes[a]?.directory, b.type == .directory)
            outcomes.insert("found")
          case (.notFound, .notFound?): outcomes.insert("notFound")
          case (.notDirectory, .notDirectory?): outcomes.insert("notDirectory")
          case (.escape, .escape?): outcomes.insert("escape")
          case (.loop, .loop?): outcomes.insert("loop")
          case (.invalid, .invalid?): outcomes.insert("invalid")
          default: XCTFail("\(path) from \(start): \(expected) against \(String(describing: got))")
          }
        }
      }
    }
    // The comparison met every way a walk ends.
    XCTAssertTrue(outcomes.isSuperset(of: ["found", "notFound", "notDirectory", "escape"]), "\(outcomes)")
  }

  func testAnArchiveServerIsWalkedThroughItsLinks() throws {
    let image =
      archiveRecord("docs/", type: 53) + archiveRecord("docs/a/", type: 53)
      + archiveRecord("docs/a/note", data: Array("archive".utf8))
      + symlinkRecord("docs/in", target: Array("a/note".utf8))
      + symlinkRecord("docs/out", target: Array("../other".utf8))
      + archiveRecord("other", data: [1]) + endOfArchive
    let volume = try UstarVolume(Media(data: image))
    let docs = try volume.lookup(parent: volume.root, name: Array("docs".utf8))
    let a = try volume.lookup(parent: docs, name: Array("a".utf8))
    let note = try volume.lookup(parent: a, name: Array("note".utf8))
    let stages = Stages()
    mounted(volume) { kernel, server in
      var inside = stages.lookup(docs, "in", follow: true)
      XCTAssertEqual(
        walkThrough(&inside, &kernel, &server, stages),
        .found(MountedNode(volume: 9, epoch: 17, node: note, type: .file, size: 7)))
      var outside = stages.lookup(docs, "out", follow: true)
      XCTAssertEqual(walkThrough(&outside, &kernel, &server, stages), .escape)
      var whole = stages.lookup(volume.root, "docs/out", follow: true)
      XCTAssertNotNil(found(walkThrough(&whole, &kernel, &server, stages)))
    }
  }

  /// Answer each request of one walk by hand.
  private func scripted(
    _ path: String, _ answer: (FsRecord) -> (FsStatus, [UInt8])?
  ) -> MountedLookupResult? {
    let stages = Stages()
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let m = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 8)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var kernel = FsRingSession(
      volume: 9, epoch: 17, slots: slots, requests: m.endpoint(completion: false, producer: true)!,
      replies: m.endpoint(completion: true, producer: false)!)!
    var requests = m.endpoint(completion: false, producer: false)!
    var replies = m.endpoint(completion: true, producer: true)!
    var lookup = stages.lookup(1, path, follow: true)
    while lookup.result == nil {
      guard case .ring(.transferred) = lookup.publish(to: &kernel) else { break }
      var wire = RingRecord()
      guard case .transferred = requests.pop(into: &wire), let record = FsRecord(record: wire)
      else { return nil }
      if let (status, bytes) = answer(record) {
        for (index, byte) in bytes.enumerated() { stages.output[index] = byte }
        let reply = FsReply(epoch: 17, id: record.id, status: status, produced: UInt32(bytes.count))!
        guard case .transferred = replies.push(reply.record()) else { return nil }
        guard
          kernel.pollRetired(
            signalSpace: {}, revoke: { _ in true }, deliver: { _ = lookup.accept($0) })
            == .completed
        else { return nil }
      } else {
        // The server is gone: every outstanding request fails.
        XCTAssertTrue(
          kernel.disconnectRetired(revoke: { _ in true }, fail: { _ = lookup.accept($0) }))
      }
    }
    return lookup.result
  }

  func testWhatAServerAnswersIsCheckedBeforeItIsUsed() {
    func number(_ id: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: id >> ($0 * 8)) } }
    func entry(_ id: UInt64, _ type: FsNodeType) -> [UInt8] {
      FsEntry(id: id, size: 0, type: type, name: Array("x".utf8))!.bytes()
    }
    // No node has the number zero, and a lookup's answer is one number.
    XCTAssertEqual(scripted("x") { _ in (.ok, number(0)) }, .damaged)
    XCTAssertEqual(scripted("x") { _ in (.ok, [5, 0, 0, 0]) }, .damaged)
    // Attributes must be a well-formed entry, of the node that was asked.
    XCTAssertEqual(
      scripted("x") { $0.op == .lookup ? (.ok, number(5)) : (.ok, [UInt8](repeating: 9, count: 30)) },
      .damaged)
    XCTAssertEqual(
      scripted("x") { $0.op == .lookup ? (.ok, number(5)) : (.ok, entry(6, .file)) }, .damaged)
    // A link with no target, or a target that is no path, is not followed.
    XCTAssertEqual(
      scripted("x") {
        switch $0.op {
        case .lookup: return (.ok, number(5))
        case .getAttributes: return (.ok, entry(5, .symlink))
        default: return (.ok, [])
        }
      }, .damaged)
    XCTAssertEqual(
      scripted("x") {
        switch $0.op {
        case .lookup: return (.ok, number(5))
        case .getAttributes: return (.ok, entry(5, .symlink))
        default: return (.ok, Array("a//b".utf8))
        }
      }, .invalid)
    // A server that only ever answers with links ends in a loop, not in
    // an endless walk.
    XCTAssertEqual(
      scripted("x") {
        switch $0.op {
        case .lookup: return (.ok, number(5))
        case .getAttributes: return (.ok, entry(5, .symlink))
        default: return (.ok, Array("x".utf8))
        }
      }, .loop)
    // A refusal is reported as the server gave it; a lost server ends the walk.
    XCTAssertEqual(scripted("x") { _ in (.io, []) }, .failed(.io))
    XCTAssertEqual(scripted("x") { _ in nil }, .unmounted)
    // The server sees one name at a time, never the path.
    var seen: [UInt32] = []
    _ = scripted("first/second-name/x") { record in
      if record.op == .lookup { seen.append(record.inputBytes) }
      return record.op == .lookup ? (.ok, number(5)) : (.ok, entry(5, .directory))
    }
    XCTAssertEqual(seen, [5, 11, 1])
  }

  func testAWalkCostsItsComponentsNotTheDirectoryOrTheHistory() {
    // The same four-component path in directories of 4 and of 4,000
    // entries sends the same requests, and the ten-thousandth walk on one
    // session costs what the first did.
    func requests(_ siblings: Int) -> Int {
      var tree = Tree()
      var parent: UInt64 = 1
      for depth in 0..<4 {
        for index in 0..<siblings { tree.add(parent, "n\(depth)-\(index)") }
        parent = tree.add(parent, "d", directory: depth < 3)
      }
      let stages = Stages()
      var sent = 0
      mounted(tree) { kernel, server in
        var lookup = stages.lookup(1, "d/d/d/d", follow: true)
        XCTAssertEqual(found(walkThrough(&lookup, &kernel, &server, stages)), parent)
        sent = lookup.requests
      }
      return sent
    }
    XCTAssertEqual(requests(4), requests(4000))

    let (tree, ids) = sample()
    let stages = Stages()
    mounted(tree) { kernel, server in
      let walks = 10_000, batch = 1_000
      var times: [UInt64] = []
      var wrong = 0
      var start = nanoseconds()
      for index in 0..<walks {
        var lookup = stages.lookup(1, "docs/dir/note", follow: true)
        if found(walkThrough(&lookup, &kernel, &server, stages)) != ids["docs/a/note"] { wrong += 1 }
        if (index + 1) % batch == 0 {
          let end = nanoseconds()
          times.append(end - start)
          start = end
        }
      }
      XCTAssertEqual(wrong, 0)
      print("server lookup, three components and a link (ns per \(batch)): \(times)")
      if let first = times.prefix(2).min(), let last = times.suffix(2).min() {
        XCTAssertLessThanOrEqual(last, first * 3)
      }
    }
  }
}
