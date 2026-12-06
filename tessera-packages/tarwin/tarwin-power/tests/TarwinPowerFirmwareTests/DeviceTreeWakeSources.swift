import TarwinPowerFirmware
import XCTest

private struct DecodedWakeSources {
  var count: Int
  var rows: [DeviceTreeWakeSource]
}

private func decodeWakeSources(
  _ root: TreeNode, rowCapacity: Int = 256, scratchCapacity: Int = 16
) -> Result<DecodedWakeSources, DeviceTreeWakeSourceFailure> {
  let blob = flatten(root)
  let rows = UnsafeMutableBufferPointer<DeviceTreeWakeSource>.allocate(capacity: rowCapacity)
  let scratch = UnsafeMutableBufferPointer<DeviceTreeWakeSourceScanFrame>.allocate(
    capacity: scratchCapacity)
  scratch.initialize(repeating: DeviceTreeWakeSourceScanFrame())
  defer {
    rows.deallocate()
    scratch.deallocate()
  }
  return deviceTreeWakeSources(blob, into: rows, scratchNodes: scratch).map {
    DecodedWakeSources(count: $0, rows: Array(rows[0..<$0]))
  }
}

final class DeviceTreeWakeSourceTests: XCTestCase {
  func testWakeCapableNodesDecodeInTreeOrderWithExactIdentityAndStatus() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "soc", [],
          [
            TreeNode(
              "keyboard@0",
              [("phandle", .cells([31])), ("wakeup-source", .empty)]),
            TreeNode(
              "bus@0", [],
              [
                TreeNode(
                  "net@0",
                  [("phandle", .cells([32])), ("wakeup-source", .empty)]),
              ]),
          ]),
        TreeNode(
          "rtc@0",
          [("wakeup-source", .empty), ("status", .text("disabled"))]),
      ])
    let decoded = try decodeWakeSources(tree).get()
    let blob = flatten(tree)

    XCTAssertEqual(decoded.count, 3)
    XCTAssertTrue(decoded.rows[0].nodeIsNamed("keyboard@0", in: blob))
    XCTAssertEqual(decoded.rows[0].handle, 31)
    XCTAssertTrue(decoded.rows[0].enabled)
    XCTAssertTrue(decoded.rows[1].nodeIsNamed("net@0", in: blob))
    XCTAssertEqual(decoded.rows[1].handle, 32)
    XCTAssertTrue(decoded.rows[2].nodeIsNamed("rtc@0", in: blob))
    XCTAssertEqual(decoded.rows[2].handle, 0)
    XCTAssertFalse(decoded.rows[2].enabled)
  }

  func testNodesWithoutThePropertyProduceNoRows() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode("plain@0", [("phandle", .cells([7]))]),
        TreeNode("nested", [], [TreeNode("child@0", [])]),
      ])
    let decoded = try decodeWakeSources(tree).get()
    XCTAssertEqual(decoded.count, 0)
    XCTAssertTrue(decoded.rows.isEmpty)
  }

  func testDuplicateOrValuedWakeSourcePropertyIsMalformed() throws {
    let valued = TreeNode(
      "", [], [TreeNode("device@0", [("wakeup-source", .cells([1]))])])
    XCTAssertEqual(decodeWakeSources(valued).failure, .malformedWakeSource)

    let duplicate = TreeNode(
      "", [],
      [
        TreeNode(
          "device@0",
          [("wakeup-source", .empty), ("wakeup-source", .empty)]),
      ])
    XCTAssertEqual(decodeWakeSources(duplicate).failure, .malformedWakeSource)
  }

  func testDuplicateStatusOrMalformedPhandleIsMalformedTreeInput() throws {
    let duplicateStatus = TreeNode(
      "", [],
      [
        TreeNode(
          "device@0",
          [("status", .text("okay")), ("status", .text("disabled")), ("wakeup-source", .empty)]),
      ])
    XCTAssertEqual(decodeWakeSources(duplicateStatus).failure, .malformedTree)

    let unknownStatus = TreeNode(
      "", [],
      [
        TreeNode(
          "device@0",
          [("status", .text("sometimes")), ("wakeup-source", .empty)]),
      ])
    XCTAssertEqual(decodeWakeSources(unknownStatus).failure, .malformedTree)

    let badHandle = TreeNode(
      "", [],
      [
        TreeNode(
          "device@0",
          [("phandle", .bytes([0, 1])), ("wakeup-source", .empty)]),
      ])
    XCTAssertEqual(decodeWakeSources(badHandle).failure, .malformedTree)

    let zeroHandle = TreeNode(
      "", [],
      [
        TreeNode(
          "device@0",
          [("phandle", .cells([0])), ("wakeup-source", .empty)]),
      ])
    XCTAssertEqual(decodeWakeSources(zeroHandle).failure, .malformedTree)
  }

  func testShortOutputAndNodeDepthScratchAreCapacityFailures() throws {
    let tree = TreeNode(
      "", [],
      [TreeNode("soc", [], [TreeNode("device@0", [("wakeup-source", .empty)])])])
    XCTAssertEqual(decodeWakeSources(tree, rowCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeWakeSources(tree, scratchCapacity: 2).failure, .capacity)
  }

  func testFailureBeforeOutputPublicationLeavesCallerStorageUntouched() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode("good@0", [("wakeup-source", .empty)]),
        TreeNode("bad@0", [("wakeup-source", .cells([1]))]),
      ])
    let blob = flatten(tree)
    let rows = UnsafeMutableBufferPointer<DeviceTreeWakeSource>.allocate(capacity: 2)
    let scratch = UnsafeMutableBufferPointer<DeviceTreeWakeSourceScanFrame>.allocate(capacity: 4)
    scratch.initialize(repeating: DeviceTreeWakeSourceScanFrame())
    defer {
      rows.deallocate()
      scratch.deallocate()
    }
    rows.initializeElement(
      at: 0,
      to: DeviceTreeWakeSource(nodeNameOffset: 1, nodeNameLength: 2, handle: 77, enabled: false))
    XCTAssertEqual(
      deviceTreeWakeSources(blob, into: rows, scratchNodes: scratch).failure,
      .malformedWakeSource)
    XCTAssertEqual(rows[0].handle, 77)
    XCTAssertFalse(rows[0].enabled)
  }

  /// The two decoder passes are linear in tree bytes and properties. This
  /// benchmark keeps the 4,096-node shape proportional to the 64-node shape
  /// rather than letting node walking or output publication become quadratic.
  func testDecodeScalesWithTreeNodesNotWithRowsSquared() throws {
    func tree(_ rows: Int) -> TreeNode {
      TreeNode(
        "", [],
        (0..<rows).map {
          TreeNode(
            "wake\($0)@0",
            [("phandle", .cells([UInt32($0) + 1])), ("wakeup-source", .empty)])
        })
    }
    func nanosecondsPerRow(_ rowsCount: Int) throws -> Double {
      let blob = flatten(tree(rowsCount))
      let rows = UnsafeMutableBufferPointer<DeviceTreeWakeSource>.allocate(capacity: rowsCount)
      let scratch = UnsafeMutableBufferPointer<DeviceTreeWakeSourceScanFrame>.allocate(capacity: 4)
      scratch.initialize(repeating: DeviceTreeWakeSourceScanFrame())
      defer {
        rows.deallocate()
        scratch.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let decoded = try deviceTreeWakeSources(blob, into: rows, scratchNodes: scratch).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(decoded, rowsCount)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(rowsCount))
      }
      return best
    }
    let small = try nanosecondsPerRow(64)
    let large = try nanosecondsPerRow(4_096)
    print("devicetree wake sources: \(small) ns/row at 64, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
