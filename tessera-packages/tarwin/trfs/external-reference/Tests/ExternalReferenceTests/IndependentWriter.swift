import Foundation
import XCTest

@testable import TRFS

/// Mounts the images written by tools/trfs_write.py, the dependency-free
/// second TRFS writer, and checks their observable namespace and file bytes.
final class IndependentWriterTests: XCTestCase {
  var tmp: URL!

  override func setUpWithError() throws {
    tmp = FileManager.default.temporaryDirectory.appendingPathComponent("trfs-write-\(UUID())")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

  struct Image {
    let name, root: String
    let generation, tail, records, indexLevel, pinnedCount: Int
  }

  func corpus(_ directory: URL) throws -> [String: Image] {
    let reference = try Reference()
    let output = try reference.run(["write-corpus", "--output", directory.path])
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
    let images = try XCTUnwrap(object["images"] as? [[String: Any]])
    var result = [String: Image]()
    for row in images {
      let name = try XCTUnwrap(row["name"] as? String)
      result[name] = Image(
        name: name,
        root: try XCTUnwrap(row["root"] as? String),
        generation: try XCTUnwrap(row["generation"] as? Int),
        tail: try XCTUnwrap(row["tail"] as? Int),
        records: try XCTUnwrap(row["records"] as? Int),
        indexLevel: try XCTUnwrap(row["index_level"] as? Int),
        pinnedCount: try XCTUnwrap(row["pinned"] as? [Any]).count)
    }
    return result
  }

  func digest(_ hexadecimal: String) throws -> TrfsDigest {
    let raw = bytes(hex: hexadecimal)
    return try raw.withUnsafeBytes { bytes in try XCTUnwrap(TrfsDigest(bytes)) }
  }

  func disk(_ image: Data) throws -> PlainDisk {
    let disk = PlainDisk(blocks: image.count / 4096)
    for sector in 0..<image.count / 4096 {
      image[sector * 4096..<(sector + 1) * 4096].withUnsafeBytes { input in
        XCTAssertTrue(disk.write(UInt64(sector), from: input))
      }
    }
    return disk
  }

  func withMountedVolume<R>(
    _ image: Data, root: String,
    _ body: (borrowing TrfsVolume<PlainDisk>, TrfsSnapshot) throws -> R
  ) throws -> R {
    let disk = try disk(image)
    let pages = Pages()
    var volume = TrfsVolume(media: disk, scratch: pages.p[2])!
    let expected = try digest(root)
    XCTAssertTrue(volume.mount(expected: expected), "the independently written image mounts at its pinned root")
    let snapshot = try XCTUnwrap(volume.snapshot)
    let result = try body(volume, snapshot)
    withExtendedLifetime(pages) {}
    return result
  }

  func lookup(_ volume: borrowing TrfsVolume<PlainDisk>, _ parent: UInt64, _ name: String, _ root: TrfsSnapshot)
    -> TrfsLookup
  {
    volume.lookup(parent, name: Array(name.utf8), in: root)
  }

  func readPage(_ volume: borrowing TrfsVolume<PlainDisk>, _ file: UInt64, _ index: UInt64, _ root: TrfsSnapshot)
    throws -> [UInt8]
  {
    let pages = Pages()
    let count = try XCTUnwrap(volume.readPage(file, index: index, in: root, into: pages.p[0]))
    return Array(pages.p[0].prefix(count))
  }

  func namespacePage() -> [UInt8] {
    (0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
  }

  func namespaceTail() -> [UInt8] {
    (0..<1000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) }
  }

  func widePage(seed: Int) -> [UInt8] {
    (0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ seed &* 17 &+ $0 / 23) }
  }

  func renamePage(multiply: Int, add: Int) -> [UInt8] {
    (0..<4096).map { UInt8(truncatingIfNeeded: $0 &* multiply &+ add) }
  }

  func testIndependentNamespaceImageMountsAndReadsInSwift() throws {
    let directory = tmp.appendingPathComponent("corpus")
    let images = try corpus(directory)
    let information = try XCTUnwrap(images["namespace.img"])
    let image = try Data(contentsOf: directory.appendingPathComponent(information.name))

    try withMountedVolume(image, root: information.root) { volume, root in
      guard case .directory(let archive) = lookup(volume, 1, "archive", root),
        case .directory(let docs) = lookup(volume, archive, "documents", root),
        case .file(let paper) = lookup(volume, docs, "paper.bin", root),
        case .file(let copy) = lookup(volume, 1, "copy.bin", root),
        case .file(let victim) = lookup(volume, 1, "victim.bin", root),
        case .file(let left) = lookup(volume, 1, "left.bin", root),
        case .file(let right) = lookup(volume, 1, "right.bin", root),
        case .symlink(let latest) = lookup(volume, 1, "latest", root)
      else {
        XCTFail("the corpus namespace does not have the independently written objects")
        return
      }
      XCTAssertEqual(lookup(volume, 1, "docs", root), .absent)
      XCTAssertEqual(volume.parent(ofDirectory: docs, in: root), archive)
      XCTAssertEqual(lookup(volume, docs, "report.bin", root), .absent)
      XCTAssertEqual(lookup(volume, 1, "obsolete", root), .absent)
      XCTAssertEqual(lookup(volume, 1, "replacement.bin", root), .absent)
      XCTAssertEqual(volume.readLink(latest, in: root), Array("docs/paper.bin".utf8))

      XCTAssertEqual(try readPage(volume, victim, 0, root), renamePage(multiply: 3, add: 7))
      XCTAssertEqual(try readPage(volume, left, 0, root), renamePage(multiply: 11, add: 4))
      XCTAssertEqual(try readPage(volume, right, 0, root), renamePage(multiply: 7, add: 2))

      XCTAssertEqual(volume.length(paper, in: root), 9192)
      XCTAssertEqual(try readPage(volume, paper, 0, root), namespacePage())
      XCTAssertEqual(try readPage(volume, paper, 1, root), [UInt8](repeating: 0, count: 4096))
      XCTAssertEqual(try readPage(volume, paper, 2, root), namespaceTail())

      XCTAssertEqual(volume.length(copy, in: root), 5000)
      XCTAssertEqual(try readPage(volume, copy, 0, root), namespacePage())
      XCTAssertEqual(try readPage(volume, copy, 1, root), [UInt8](repeating: 0, count: 904))
      guard case .extent(let extent) = volume.extent(of: copy, in: root) else {
        XCTFail("the reserved extent is visible to the writable mount")
        return
      }
      XCTAssertEqual(extent.sectors, 2)
    }

    var wrong = bytes(hex: information.root)
    wrong[0] ^= 1
    let wrongDigest = try wrong.withUnsafeBytes { bytes in try XCTUnwrap(TrfsDigest(bytes)) }
    let disk = try disk(image)
    let pages = Pages()
    var pinned = TrfsVolume(media: disk, scratch: pages.p[2])!
    XCTAssertFalse(pinned.mount(expected: wrongDigest), "another root digest cannot authorize the image")
  }

  func testIndependentWideImageUsesItsMultiLevelIndex() throws {
    let directory = tmp.appendingPathComponent("corpus")
    let images = try corpus(directory)
    let information = try XCTUnwrap(images["wide.img"])
    XCTAssertGreaterThan(information.indexLevel, 0, "the wide corpus image has an internal index root")
    let image = try Data(contentsOf: directory.appendingPathComponent(information.name))

    try withMountedVolume(image, root: information.root) { volume, root in
      guard case .directory(let data) = lookup(volume, 1, "data", root),
        case .file(let wide) = lookup(volume, data, "wide.bin", root)
      else {
        XCTFail("the wide corpus file is missing")
        return
      }
      XCTAssertEqual(volume.length(wide, in: root), 90 * 4096)
      XCTAssertEqual(try readPage(volume, wide, 0, root), widePage(seed: 1))
      XCTAssertEqual(try readPage(volume, wide, 49, root), widePage(seed: 50))
      XCTAssertEqual(try readPage(volume, wide, 50, root), widePage(seed: 150))
      XCTAssertEqual(try readPage(volume, wide, 89, root), widePage(seed: 189))
    }
  }

  func branchPage(seed: Int, count: Int = 4096) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 * seed + $0 / 19 + seed * 31) }
  }

  func testIndependentBranchImageMountsTheRolledBackHistoryInSwift() throws {
    let directory = tmp.appendingPathComponent("corpus")
    let images = try corpus(directory)
    let information = try XCTUnwrap(images["branch.img"])
    XCTAssertEqual(information.pinnedCount, 4, "the branch corpus validates every retained branch head")
    let image = try Data(contentsOf: directory.appendingPathComponent(information.name))

    try withMountedVolume(image, root: information.root) { volume, root in
      guard case .directory(let branch) = lookup(volume, 1, "branch", root),
        case .file(let base) = lookup(volume, branch, "base.bin", root),
        case .file(let forked) = lookup(volume, branch, "fork.bin", root)
      else {
        XCTFail("the branch corpus namespace does not have the rolled-back objects")
        return
      }
      XCTAssertEqual(lookup(volume, branch, "abandoned.bin", root), .absent)
      XCTAssertEqual(volume.length(base, in: root), 8192)
      XCTAssertEqual(try readPage(volume, base, 0, root), branchPage(seed: 3))
      XCTAssertEqual(try readPage(volume, base, 1, root), branchPage(seed: 13))
      XCTAssertEqual(volume.length(forked, in: root), 4096)
      XCTAssertEqual(try readPage(volume, forked, 0, root), branchPage(seed: 11))
      guard case .extent(let extent) = volume.extent(of: base, in: root) else {
        XCTFail("the forked branch's independent reserved extent is visible")
        return
      }
      XCTAssertEqual(extent.sectors, 1)
    }
  }

  func testIndependentChainImageMountsAndReadsWithoutAnIndexInSwift() throws {
    let directory = tmp.appendingPathComponent("corpus")
    let images = try corpus(directory)
    let information = try XCTUnwrap(images["chain.img"])
    XCTAssertEqual(information.indexLevel, -1, "the chain corpus carries no index root")
    let image = try Data(contentsOf: directory.appendingPathComponent(information.name))

    try withMountedVolume(image, root: information.root) { volume, root in
      guard case .directory(let chain) = lookup(volume, 1, "chain", root),
        case .file(let original) = lookup(volume, chain, "original.bin", root),
        case .file(let truncated) = lookup(volume, chain, "truncated.bin", root),
        case .symlink(let link) = lookup(volume, chain, "link", root)
      else {
        XCTFail("the chain corpus namespace does not have the independently written objects")
        return
      }
      XCTAssertEqual(lookup(volume, chain, "copy.bin", root), .absent)
      XCTAssertEqual(volume.length(original, in: root), 9092)
      XCTAssertEqual(try readPage(volume, original, 0, root), branchPage(seed: 17))
      XCTAssertEqual(try readPage(volume, original, 1, root), [UInt8](repeating: 0, count: 4096))
      XCTAssertEqual(try readPage(volume, original, 2, root), branchPage(seed: 19, count: 900))
      XCTAssertEqual(volume.length(truncated, in: root), 4200)
      XCTAssertEqual(try readPage(volume, truncated, 0, root), branchPage(seed: 17))
      XCTAssertEqual(try readPage(volume, truncated, 1, root), [UInt8](repeating: 0, count: 104))
      XCTAssertEqual(volume.readLink(link, in: root), Array("original.bin".utf8))
      guard case .extent(let extent) = volume.extent(of: original, in: root) else {
        XCTFail("the chain volume's reserved extent is visible")
        return
      }
      XCTAssertEqual(extent.sectors, 1)
    }
  }

  func allocatePage(seed: Int, count: Int = 4096) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 * seed + $0 / 13 + seed * 7) }
  }

  func testIndependentAllocateImageMountsPreallocationAndZeroRangeInSwift() throws {
    let directory = tmp.appendingPathComponent("corpus")
    let images = try corpus(directory)
    let information = try XCTUnwrap(images["allocate.img"])
    let image = try Data(contentsOf: directory.appendingPathComponent(information.name))

    try withMountedVolume(image, root: information.root) { volume, root in
      guard case .directory(let backing) = lookup(volume, 1, "backing", root),
        case .file(let file) = lookup(volume, backing, "backing.bin", root),
        case .file(let sparse) = lookup(volume, backing, "sparse.bin", root)
      else {
        XCTFail("the allocate corpus namespace does not have the independently written objects")
        return
      }
      // Preallocation and zero-range never move the byte length: backing
      // published beyond EOF stays invisible.
      XCTAssertEqual(volume.length(file, in: root), 2 * 4096 + 700)
      XCTAssertEqual(volume.length(sparse, in: root), 4 * 4096)

      // Holes of the preallocated range are backed; the sparse file's
      // never-allocated holes are not.  Reads of either answer canonical
      // zeros, so the mapping itself is the distinguishing evidence.
      XCTAssertEqual(volume.pageIsMapped(file, index: 1, in: root), true)
      XCTAssertEqual(volume.pageIsMapped(file, index: 3, in: root), true)
      XCTAssertEqual(volume.pageIsMapped(file, index: 4, in: root), true)
      XCTAssertEqual(volume.pageIsMapped(file, index: 5, in: root), true)
      XCTAssertEqual(volume.pageIsMapped(sparse, index: 0, in: root), true)
      XCTAssertEqual(volume.pageIsMapped(sparse, index: 1, in: root), false)
      XCTAssertEqual(volume.pageIsMapped(sparse, index: 2, in: root), false)
      XCTAssertEqual(volume.pageIsMapped(sparse, index: 3, in: root), true)

      // The zero range [100, 8400) zeroed page 0 from byte 100, all of page 1
      // and page 2 up to byte 208, keeping the committed bytes outside it.
      let leading = allocatePage(seed: 3)
      var page0 = leading
      for byte in 100..<4096 { page0[byte] = 0 }
      XCTAssertEqual(try readPage(volume, file, 0, root), page0)
      XCTAssertEqual(try readPage(volume, file, 1, root), [UInt8](repeating: 0, count: 4096))
      let tail = allocatePage(seed: 5, count: 700)
      var page2 = [UInt8](repeating: 0, count: 700)
      for byte in 208..<700 { page2[byte] = tail[byte] }
      XCTAssertEqual(try readPage(volume, file, 2, root), page2)

      // Beyond-EOF preallocated backing is invisible to byte reads: the page
      // is mapped, yet reading it answers no bytes because the length does
      // not cover it.  An in-file sparse hole answers canonical zeros.
      XCTAssertEqual(try readPage(volume, file, 3, root), [])
      XCTAssertEqual(try readPage(volume, sparse, 1, root), [UInt8](repeating: 0, count: 4096))
      XCTAssertEqual(try readPage(volume, sparse, 3, root), allocatePage(seed: 13))
    }
  }

  func boundaryPage(seed: Int, count: Int = 4096) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 * seed + $0 / 7 + seed * 19) }
  }

  func testIndependentBoundaryImageMountsSparseResizeGrowthInSwift() throws {
    let directory = tmp.appendingPathComponent("corpus")
    let images = try corpus(directory)
    let information = try XCTUnwrap(images["boundary.img"])
    let image = try Data(contentsOf: directory.appendingPathComponent(information.name))

    try withMountedVolume(image, root: information.root) { volume, root in
      guard case .directory(let boundary) = lookup(volume, 1, "boundary", root),
        case .file(let hole) = lookup(volume, boundary, "hole.bin", root),
        case .file(let edge) = lookup(volume, boundary, "edge.bin", root),
        case .file(let backing) = lookup(volume, boundary, "backing.bin", root)
      else {
        XCTFail("the boundary corpus namespace does not have the independently written objects")
        return
      }
      let lastPage = UInt64.max / 4096

      XCTAssertEqual(volume.length(hole, in: root), UInt64.max)
      XCTAssertEqual(volume.pageIsMapped(hole, index: lastPage, in: root), false)
      XCTAssertEqual(
        try readPage(volume, hole, lastPage, root), [UInt8](repeating: 0, count: 4095),
        "a sparse file grown to the greatest length reads its partial boundary hole as zeros")

      XCTAssertEqual(volume.length(edge, in: root), UInt64.max)
      XCTAssertEqual(try readPage(volume, edge, 0, root), boundaryPage(seed: 3))
      XCTAssertEqual(volume.pageIsMapped(edge, index: lastPage, in: root), true)
      XCTAssertEqual(try readPage(volume, edge, lastPage, root), boundaryPage(seed: 5, count: 4095))

      XCTAssertEqual(volume.length(backing, in: root), 3 * 4096)
      XCTAssertEqual(try readPage(volume, backing, 0, root), boundaryPage(seed: 7))
      XCTAssertEqual(try readPage(volume, backing, 1, root), [UInt8](repeating: 0, count: 4096))
      XCTAssertEqual(try readPage(volume, backing, 2, root), [UInt8](repeating: 0, count: 4096))
      XCTAssertEqual(volume.pageIsMapped(backing, index: 3, in: root), true)
      XCTAssertEqual(
        try readPage(volume, backing, 3, root), [],
        "preallocated backing beyond the resized end remains mapped but invisible")
    }
  }

  func testIndependentCorpusIsDeterministic() throws {
    let firstDirectory = tmp.appendingPathComponent("first")
    let secondDirectory = tmp.appendingPathComponent("second")
    let first = try corpus(firstDirectory)
    let second = try corpus(secondDirectory)
    XCTAssertEqual(first.count, second.count)
    for (name, information) in first {
      XCTAssertEqual(second[name]?.root, information.root)
      XCTAssertEqual(second[name]?.generation, information.generation)
      XCTAssertEqual(second[name]?.tail, information.tail)
      XCTAssertEqual(second[name]?.records, information.records)
      XCTAssertEqual(second[name]?.pinnedCount, information.pinnedCount)
      let a = try Data(contentsOf: firstDirectory.appendingPathComponent(name))
      let b = try Data(contentsOf: secondDirectory.appendingPathComponent(name))
      XCTAssertEqual(a, b, "the independent writer emits byte-identical corpus images")
    }
  }
}
