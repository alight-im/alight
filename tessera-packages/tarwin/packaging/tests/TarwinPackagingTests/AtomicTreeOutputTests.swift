import Foundation
import XCTest

@testable import TarwinPackaging

/// Behavioral coverage for the durability primitives every packaging output
/// relies on: tree synchronization order, chain synchronization order,
/// complete-tree publication and the atomic file output finish/abandon
/// boundary. Ordering tests inject recording synchronization closures rather
/// than asserting host fsync behavior; publication tests assert the
/// operator-visible namespace outcome.
final class AtomicTreeOutputTests: XCTestCase {
  private func makeOutputDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func makeTree(at root: URL) throws {
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("TRAIN"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("TRAIN/FROM-AA"), withIntermediateDirectories: true)
    try Data([1]).write(to: root.appendingPathComponent("TRAIN-A.MAN"))
    try Data([2]).write(to: root.appendingPathComponent("TRAIN/IMAGE-A.TDL"))
    try Data([3]).write(to: root.appendingPathComponent("TRAIN/FROM-AA/IMAGE-A.TDL"))
  }

  func testTreeSynchronizationVisitsChildrenBeforeParents() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let tree = root.appendingPathComponent("tree")
    try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
    try makeTree(at: tree)

    var order: [(path: String, directory: Bool)] = []
    XCTAssertTrue(
      synchronizeAtomicTree(at: tree) { url, directory in
        order.append((url.standardizedFileURL.path, directory))
        return true
      })

    let positions = Dictionary(
      order.enumerated().map { ($0.element.path, $0.offset) }, uniquingKeysWith: { a, _ in a })
    func position(_ suffix: String) -> Int? {
      positions.first(where: { $0.key.hasSuffix(suffix) })?.value
    }
    guard let treePosition = position("/tree"),
      let trainPosition = position("/tree/TRAIN"),
      let editionPosition = position("/tree/TRAIN/FROM-AA"),
      let imagePosition = position("/tree/TRAIN/IMAGE-A.TDL"),
      let editionImagePosition = position("/tree/TRAIN/FROM-AA/IMAGE-A.TDL")
    else {
      XCTFail("recorded synchronization misses tree objects")
      return
    }
    // Every child is synchronized before the directory that names it, and the
    // root is the final object of the pass.
    XCTAssertLessThan(imagePosition, trainPosition)
    XCTAssertLessThan(editionImagePosition, editionPosition)
    XCTAssertLessThan(editionPosition, trainPosition)
    XCTAssertLessThan(trainPosition, treePosition)
    XCTAssertEqual(treePosition, order.count - 1)
    // File objects synchronize as files and directories as directories.
    XCTAssertEqual(order.filter { $0.path.hasSuffix("IMAGE-A.TDL") }.allSatisfy { !$0.directory }, true)
    XCTAssertEqual(order.first { $0.path.hasSuffix("/tree") }?.directory, true)
  }

  func testTreeSynchronizationStopsAtFirstBarrierFailure() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let tree = root.appendingPathComponent("tree")
    try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
    try makeTree(at: tree)

    var calls = 0
    XCTAssertFalse(
      synchronizeAtomicTree(at: tree) { _, _ in
        calls += 1
        return calls < 2
      })
    // The failing second object ends the pass: no later object is ever
    // synchronized after a failed barrier, because the ordering proof of the
    // whole tree is void from that point.
    XCTAssertEqual(calls, 2)
  }

  func testTreeSynchronizationRefusesNonRegularEntries() throws {
    #if !os(Windows) && !os(WASI)
      let root = try makeOutputDirectory()
      defer { try? FileManager.default.removeItem(at: root) }
      let tree = root.appendingPathComponent("tree")
      try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
      try makeTree(at: tree)
      try FileManager.default.createSymbolicLink(
        at: tree.appendingPathComponent("TRAIN/LINK.TDL"),
        withDestinationURL: tree.appendingPathComponent("TRAIN/IMAGE-A.TDL"))

      // A symbolic link inside an output tree is not synchronizable output
      // content; the durability pass fails rather than skipping it.
      XCTAssertFalse(synchronizeAtomicTree(at: tree) { _, _ in true })

      // A link whose target is a real directory is the same damage: the
      // target's kind must never classify the tree object.
      try FileManager.default.removeItem(at: tree.appendingPathComponent("TRAIN/LINK.TDL"))
      try FileManager.default.createSymbolicLink(
        at: tree.appendingPathComponent("TRAIN/LINKED-DIR"),
        withDestinationURL: tree.appendingPathComponent("TRAIN/FROM-AA"))
      XCTAssertFalse(synchronizeAtomicTree(at: tree) { _, _ in true })
    #endif
  }

  func testTreeSynchronizationRefusesAbsentAndFileRoots() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertFalse(
      synchronizeAtomicTree(at: root.appendingPathComponent("absent")) { _, _ in true })

    let file = root.appendingPathComponent("file")
    try Data([1]).write(to: file)
    XCTAssertFalse(synchronizeAtomicTree(at: file) { _, _ in true })
  }

  func testDirectoryChainSynchronizesLeafUpwardInOrder() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let leaf = root.appendingPathComponent("a/b/c")
    try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)

    var order: [String] = []
    XCTAssertTrue(
      synchronizeAtomicDirectoryChain(at: leaf) { url in
        order.append(url.standardizedFileURL.path)
        return true
      })
    // The chain runs strictly leaf-upward and terminates at the filesystem
    // root: every entry that names the output or one of its ancestors reaches
    // the barrier in dependency order.
    XCTAssertEqual(order.first, leaf.standardizedFileURL.path)
    XCTAssertEqual(order.last, URL(fileURLWithPath: "/").standardizedFileURL.path)
    for index in 0..<(order.count - 1) {
      XCTAssertEqual(
        URL(fileURLWithPath: order[index]).deletingLastPathComponent().standardizedFileURL.path,
        order[index + 1])
    }
  }

  func testDirectoryChainStopsAtFirstBarrierFailure() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let leaf = root.appendingPathComponent("a")
    try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)

    var calls = 0
    XCTAssertFalse(
      synchronizeAtomicDirectoryChain(at: leaf) { _ in
        calls += 1
        return false
      })
    XCTAssertEqual(calls, 1)
  }

  func testMoveTreePublishesCompleteNestedOutput() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let staging = root.appendingPathComponent("staging")
    let final = root.appendingPathComponent("output")
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    try makeTree(at: staging)

    XCTAssertTrue(moveAtomicTreeIntoPlace(staging: staging, final: final))
    XCTAssertEqual(try Data(contentsOf: final.appendingPathComponent("TRAIN-A.MAN")), Data([1]))
    XCTAssertEqual(
      try Data(contentsOf: final.appendingPathComponent("TRAIN/IMAGE-A.TDL")), Data([2]))
    XCTAssertEqual(
      try Data(contentsOf: final.appendingPathComponent("TRAIN/FROM-AA/IMAGE-A.TDL")), Data([3]))
    XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
  }

  func testMoveTreeNeverReplacesExistingOutputTree() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let staging = root.appendingPathComponent("staging")
    let final = root.appendingPathComponent("output")
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    try makeTree(at: staging)
    try FileManager.default.createDirectory(at: final, withIntermediateDirectories: true)
    try Data([9]).write(to: final.appendingPathComponent("TRAIN-A.MAN"))

    XCTAssertFalse(moveAtomicTreeIntoPlace(staging: staging, final: final))
    XCTAssertEqual(try Data(contentsOf: final.appendingPathComponent("TRAIN-A.MAN")), Data([9]))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: final.appendingPathComponent("TRAIN/IMAGE-A.TDL").path))
    // A refused publication leaves the staged tree intact for operator
    // inspection rather than deleting bytes the operation never owned.
    XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent("TRAIN-A.MAN")), Data([1]))
  }

  func testAtomicFileFinishPublishesExactBytesOnce() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let final = root.appendingPathComponent("train.tpk")

    var output = try openAtomicFileOutput(final.path)
    try output.handle.write(contentsOf: Data([7, 7, 7]))
    let staging = output.stagingURL
    try output.finish()

    XCTAssertEqual(try Data(contentsOf: final), Data([7, 7, 7]))
    XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))

    // Once the output exists the open boundary refuses it as a conflict
    // rather than overwriting authenticated bytes.
    XCTAssertThrowsError(try openAtomicFileOutput(final.path)) { error in
      XCTAssertEqual(error as? AtomicOutputError, .conflict)
    }
  }

  func testAtomicFileAbandonPublishesNothingAndRemovesStaging() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let final = root.appendingPathComponent("train.tpk")

    var output = try openAtomicFileOutput(final.path)
    try output.handle.write(contentsOf: Data([7]))
    let staging = output.stagingURL
    output.abandon()

    XCTAssertFalse(FileManager.default.fileExists(atPath: final.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    // Abandonment is idempotent: a second call after the staging is already
    // gone neither faults nor creates output.
    output.abandon()
    XCTAssertFalse(FileManager.default.fileExists(atPath: final.path))
  }

  func testAtomicFileOpenRefusesExistingOutputAndKeepsItsBytes() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let final = root.appendingPathComponent("train.tpk")
    try Data([1, 2]).write(to: final)

    XCTAssertThrowsError(try openAtomicFileOutput(final.path)) { error in
      XCTAssertEqual(error as? AtomicOutputError, .conflict)
    }
    XCTAssertEqual(try Data(contentsOf: final), Data([1, 2]))
    // No staging sibling remains after a refused open.
    let siblings = try FileManager.default.contentsOfDirectory(atPath: root.path)
    XCTAssertEqual(siblings, ["train.tpk"])
  }

  func testAtomicFileOpenRefusesDanglingLinkOutput() throws {
    #if !os(Windows) && !os(WASI)
      let root = try makeOutputDirectory()
      defer { try? FileManager.default.removeItem(at: root) }
      let final = root.appendingPathComponent("train.tpk")
      try FileManager.default.createSymbolicLink(
        at: final, withDestinationURL: root.appendingPathComponent("absent-target"))

      XCTAssertThrowsError(try openAtomicFileOutput(final.path)) { error in
        XCTAssertEqual(error as? AtomicOutputError, .conflict)
      }
      let attributes = try FileManager.default.attributesOfItem(atPath: final.path)
      XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeSymbolicLink)
    #endif
  }

  func testTreeSynchronizationOrderingBenchmark() throws {
    // The durability pass is bounded by the publication format's object
    // count, so its cost must grow with the objects being published rather
    // than with anything else. Measure the enumeration and ordering pass
    // over a release-scale tree with the barrier itself injected away; real
    // synchronized publication is covered by the end-to-end artifact
    // benchmarks of the operations that compose it.
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let tree = root.appendingPathComponent("tree")
    let editions = 64
    let objectsPerEdition = 8
    try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
    for edition in 0..<editions {
      let directory = tree.appendingPathComponent(String(format: "TRAIN/FROM-%04X", edition))
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      for object in 0..<objectsPerEdition {
        try Data([UInt8](repeating: 0x01, count: 64)).write(
          to: directory.appendingPathComponent(String(format: "OBJECT-%02d.TDL", object)))
      }
    }
    let objectCount = editions * objectsPerEdition + editions + 1

    let start = Date()
    var synchronized = 0
    XCTAssertTrue(
      synchronizeAtomicTree(at: tree) { _, _ in
        synchronized += 1
        return true
      })
    let elapsed = Date().timeIntervalSince(start)
    XCTAssertEqual(synchronized, objectCount + 1)  // objects, their directories and the tree root
    print(
      "atomic tree ordering benchmark: \(objectCount) objects in \(elapsed)s "
        + "(\(Double(objectCount) / max(elapsed, 0.000_001)) objects/s)")
  }

  func testOutputExistenceClassifiesNamespaceObjects() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let absent = root.appendingPathComponent("absent")
    XCTAssertFalse(atomicOutputExists(at: absent))

    let file = root.appendingPathComponent("file")
    try Data([1]).write(to: file)
    XCTAssertTrue(atomicOutputExists(at: file))

    let directory = root.appendingPathComponent("directory")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    XCTAssertTrue(atomicOutputExists(at: directory))

    #if !os(Windows) && !os(WASI)
      let link = root.appendingPathComponent("link")
      try FileManager.default.createSymbolicLink(
        at: link, withDestinationURL: root.appendingPathComponent("absent-target"))
      XCTAssertTrue(atomicOutputExists(at: link))
    #endif
  }
}
