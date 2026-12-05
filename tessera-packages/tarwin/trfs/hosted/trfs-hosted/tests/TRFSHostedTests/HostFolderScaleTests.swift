#if os(macOS)
import Darwin
#else
import Glibc
#endif
import TarwinFsWire
import XCTest

@testable import TarwinHostFolder

/// Scale behavior of the host-folder server: enumeration must not rescan
/// the host directory at every offset step, and removal or rename of one
/// subtree must not scan every node the volume ever minted. The counters
/// the volume keeps count host directory scans and node table entries
/// visited, the same way the media benchmarks count sector reads.
final class HostFolderScaleTests: XCTestCase {
  var dir = ""
  var v: HostFolderVolume!
  var shares = Shares()
  var nextID: UInt64 = 1

  override func setUp() {
    dir = tempDir()
    v = HostFolderVolume(path: dir)
  }
  override func tearDown() {
    v = nil
    removeTree(dir)
  }

  @discardableResult
  func call(
    _ op: TarwinFsWire.FsOp, _ node: UInt64, other: UInt64 = 0, offset: UInt64 = 0,
    input: [UInt8] = [], out: UInt32 = 0
  ) -> (FsStatus, [UInt8]) {
    shares.input = input
    shares.output = []
    let r = FsRecord(
      op: op, id: nextID, node: node, other: other, offset: offset, input: input.isEmpty ? 0 : 1,
      output: out > 0 ? 2 : 0, inputBytes: UInt32(input.count), outputBytes: out)
    nextID += 1
    let (s, n) = v.handle(r, shares: &shares)
    return (s, Array(shares.output.prefix(Int(n))))
  }
  func id(_ b: [UInt8]) -> UInt64 { b.reversed().reduce(0) { $0 << 8 | UInt64($1) } }
  func lookup(_ parent: UInt64, _ name: String) -> UInt64? {
    let (s, b) = call(.lookup, parent, input: Array(name.utf8), out: 8)
    return s == .ok ? id(b) : nil
  }
  /// The names a full enumeration pass serves, one offset step at a time.
  func enumerate(_ node: UInt64) -> [String] {
    var out: [String] = []
    for offset in UInt64(0)... {
      let (_, bytes) = call(.readDirectory, node, offset: offset, out: 300)
      guard !bytes.isEmpty, let entry = FsEntry(bytes: bytes) else { break }
      out.append(String(decoding: entry.name, as: UTF8.self))
    }
    return out
  }

  #if os(macOS)
  func testEnumerationScansTheHostDirectoryOncePerPass() throws {
    mkdir(dir + "/wide", 0o755)
    let count = 1_500
    for index in 0..<count {
      writeFile(dir + "/wide/f\(index)", "x")
    }
    // The volume is created after the tree exists, and its watcher starts
    // since-now: nothing is reported for what predates the stream, so the
    // pass runs without any outside-change batch at all.
    let wide = try XCTUnwrap(lookup(1, "wide"))
    let before = v.scale.hostDirectoryScans
    let names = enumerate(wide)
    XCTAssertEqual(names.count, count)
    XCTAssertEqual(Set(names).count, count, "a cached pass never repeats or invents a name")
    let scans = v.scale.hostDirectoryScans - before
    XCTAssertLessThanOrEqual(
      scans, 2, "a \(count)-step pass scans the host directory once, not \(count) times")

    // A second pass over an unchanged tree is served without any scan.
    let again = v.scale.hostDirectoryScans
    XCTAssertEqual(enumerate(wide).count, count)
    XCTAssertEqual(v.scale.hostDirectoryScans, again, "an unchanged tree never rescans")
  }

  func testServerOriginatedMutationIsServedByTheVeryNextStep() throws {
    mkdir(dir + "/live", 0o755)
    for index in 0..<50 { writeFile(dir + "/live/f\(index)", "x") }
    let live = try XCTUnwrap(lookup(1, "live"))
    XCTAssertEqual(enumerate(live).count, 50)
    let scans = v.scale.hostDirectoryScans

    // A creation through the server itself appears at the next step, even
    // though the watcher's batch has not arrived yet.
    XCTAssertEqual(call(.create, live, offset: 1, input: Array("made".utf8), out: 8).0, .ok)
    XCTAssertTrue(enumerate(live).contains("made"))
    XCTAssertGreaterThan(
      v.scale.hostDirectoryScans, scans, "the mutation invalidated the cached listing")
  }

  func testOutsideChangeInvalidatesTheCachedListing() throws {
    mkdir(dir + "/out", 0o755)
    for index in 0..<10 { writeFile(dir + "/out/f\(index)", "x") }
    let out = try XCTUnwrap(lookup(1, "out"))
    XCTAssertEqual(enumerate(out).count, 10)

    // A change the server did not make arrives through the watcher's batch
    // count: once the host reports it, the cached listing no longer answers.
    writeFile(dir + "/out/outside", "x")
    var seen = false
    for _ in 0..<200 where !seen {
      if enumerate(out).contains("outside") { seen = true }
      if !seen { usleep(50_000) }
    }
    XCTAssertTrue(seen, "an outside change never reached enumeration")
  }
  #endif

  func testRemoveAndRenameVisitTheSubtreeNotTheTable() throws {
    // 40 directories of 20 files each, every node minted: the table holds
    // more than 800 entries before the measured operations run.
    for d in 0..<40 {
      mkdir(dir + "/d\(d)", 0o755)
      for f in 0..<20 { writeFile(dir + "/d\(d)/f\(f)", "x") }
    }
    var minted = 0
    for d in 0..<40 {
      let dn = try XCTUnwrap(lookup(1, "d\(d)"))
      minted += 1
      for f in 0..<20 {
        XCTAssertNotNil(lookup(dn, "f\(f)"))
        minted += 1
      }
    }
    XCTAssertGreaterThan(minted, 800)

    var visited = v.scale.tableEntriesVisited
    // Renaming one file visits its own node and nothing else.
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 1, input: Array("d0".utf8) + [0] + Array("d0moved".utf8)).0,
      .ok)
    let renameDir = v.scale.tableEntriesVisited - visited

    visited = v.scale.tableEntriesVisited
    let d1 = try XCTUnwrap(lookup(1, "d1"))
    XCTAssertEqual(call(.remove, d1, input: Array("f0".utf8)).0, .ok)
    let removeFile = v.scale.tableEntriesVisited - visited

    // Subtree operations are proportional to the subtree — one node for a
    // file, a handful for one small directory — never to the 800+ entries
    // of the whole table. The bound is generous slack over exact subtree
    // sizes and two orders below the table.
    XCTAssertLessThanOrEqual(renameDir, 30, "rename of one directory visited \(renameDir) entries")
    XCTAssertLessThanOrEqual(removeFile, 4, "remove of one file visited \(removeFile) entries")
  }

  func testNodeIdentitiesSurviveIndexedMovesAndDieAtRemoval() throws {
    mkdir(dir + "/a", 0o755)
    mkdir(dir + "/a/b", 0o755)
    writeFile(dir + "/a/b/c.txt", "deep")
    let a = try XCTUnwrap(lookup(1, "a"))
    let b = try XCTUnwrap(lookup(a, "b"))
    let c = try XCTUnwrap(lookup(b, "c.txt"))

    // Moving the top of a subtree keeps every node beneath it: the same
    // ids answer at the moved paths, and the old paths are gone.
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 1, input: Array("a".utf8) + [0] + Array("x".utf8)).0, .ok)
    let xa = try XCTUnwrap(lookup(1, "x"))
    XCTAssertEqual(xa, a, "the moved directory keeps its node")
    let xb = try XCTUnwrap(lookup(xa, "b"))
    XCTAssertEqual(xb, b, "a child beneath the move keeps its node")
    XCTAssertEqual(try XCTUnwrap(lookup(xb, "c.txt")), c)
    XCTAssertNil(lookup(1, "a"))

    // Removal kills the whole subtree's identities: re-created names are
    // minted fresh, never colliding with the dead nodes.
    XCTAssertEqual(call(.remove, xb, input: Array("c.txt".utf8)).0, .ok)
    XCTAssertEqual(call(.remove, xa, input: Array("b".utf8)).0, .ok)
    XCTAssertEqual(call(.remove, 1, input: Array("x".utf8)).0, .ok)
    mkdir(dir + "/x", 0o755)
    mkdir(dir + "/x/b", 0o755)
    writeFile(dir + "/x/b/c.txt", "deep")
    let na = try XCTUnwrap(lookup(1, "x"))
    let nb = try XCTUnwrap(lookup(na, "b"))
    let nc = try XCTUnwrap(lookup(nb, "c.txt"))
    XCTAssertNotEqual(na, a)
    XCTAssertNotEqual(nb, b)
    XCTAssertNotEqual(nc, c)
  }

  func testCrossDirectoryMoveRelinksTheSubtreeRoot() throws {
    mkdir(dir + "/p", 0o755)
    mkdir(dir + "/q", 0o755)
    writeFile(dir + "/p/f", "moved")
    let p = try XCTUnwrap(lookup(1, "p"))
    let q = try XCTUnwrap(lookup(1, "q"))
    let f = try XCTUnwrap(lookup(p, "f"))

    // The file's node follows it into the other directory.
    XCTAssertEqual(
      call(.rename, p, other: q, offset: 1, input: Array("f".utf8) + [0] + Array("g".utf8)).0, .ok)
    XCTAssertEqual(try XCTUnwrap(lookup(q, "g")), f)
    XCTAssertEqual(call(.read, f, out: 16).1, Array("moved".utf8))

    // Forgetting the old parent's subtree must not take the moved node
    // with it: directory p is removed, and the file still reads through
    // its node.
    XCTAssertEqual(call(.remove, 1, input: Array("p".utf8)).0, .ok)
    XCTAssertEqual(
      call(.read, f, out: 16).1, Array("moved".utf8),
      "a node moved out of a forgotten subtree stays live")

    // Forgetting the new parent's subtree takes it: once q is gone the
    // node answers no more.
    XCTAssertEqual(call(.remove, q, input: Array("g".utf8)).0, .ok)
    XCTAssertEqual(call(.remove, 1, input: Array("q".utf8)).0, .ok)
    XCTAssertEqual(call(.read, f, out: 16).0, .notFound)
  }
}
