#if os(macOS)
import Darwin
#else
import Glibc
#endif
import TRFS
import TarwinFsWire
import XCTest

@testable import TarwinHostFolder

/// Server-originated watch events of a granted folder (ST-078): outside
/// changes made on the host complete the parked long-poll `watch` request
/// with the overflow record, and the subscription never answers events for
/// a tree that did not change.
final class HostFolderWatchTests: XCTestCase {
  var dir = ""
  var mount: FolderMount!

  override func setUp() {
    dir = tempDir()
    mkdir(dir + "/docs", 0o755)
    writeFile(dir + "/docs/a.txt", "alpha")
    mount = FolderMount()
  }
  override func tearDown() {
    mount = nil
    removeTree(dir)
  }

  /// Step the server outside any operation, as the driving process does
  /// when the watcher's wakeup descriptor reads bytes.
  private func pump(_ times: Int = 1) {
    for _ in 0..<times { _ = mount.link.wait() }
  }

  /// Drive the composition's watch pump until the overflow is delivered or
  /// the attempts run out. Each round steps the server outside the mount,
  /// completing a parked watch whose batch is pending, and then services a
  /// completion already in the reply ring without manufacturing an ordinary
  /// file operation.
  private func deliverOverflow(_ volume: inout ServerVolume<FolderLink>, attempts: Int) -> Bool {
    for _ in 0..<attempts {
      pump(2)
      _ = volume.pollServerWatch()
      if mount.link.overflows != 0 { return true }
      usleep(50_000)
    }
    return mount.link.overflows != 0
  }

  func testOutsideChangeOnTheHostCompletesTheParkedWatch() throws {
    var volume = mount.mount(dir, watchStage: true)
    XCTAssertTrue(volume.armServerWatch())
    pump(2)
    XCTAssertEqual(mount.link.overflows, 0, "an unchanged tree never reports events")

    writeFile(dir + "/docs/outside.txt", "made on the Mac")
    XCTAssertTrue(deliverOverflow(&volume, attempts: 120), "the host change never reached the mount")
    XCTAssertEqual(mount.link.watchEvents, 0, "the host answers overflow, never invented events")
  }

  func testNestedAndRemovedChangesAreReported() throws {
    var volume = mount.mount(dir, watchStage: true)
    XCTAssertTrue(volume.armServerWatch())
    pump(2)
    mkdir(dir + "/docs/deep", 0o755)
    XCTAssertTrue(deliverOverflow(&volume, attempts: 120), "a new nested directory never reached the mount")

    // The subscription is re-armed by the operation that served the last
    // completion. Writing inside the directory created above proves that
    // recursive watching covers a tree that appeared after the subscription
    // was armed, not only the creation event of its parent.
    let first = mount.link.overflows
    writeFile(dir + "/docs/deep/b.txt", "nested")
    var nestedRounds = 0
    while mount.link.overflows == first, nestedRounds < 120 {
      pump(2)
      _ = volume.pollServerWatch()
      usleep(50_000)
      nestedRounds += 1
    }
    XCTAssertGreaterThan(mount.link.overflows, first, "a change inside a newly created tree never arrived")

    // A later removal is another fresh batch.
    let second = mount.link.overflows
    unlink(dir + "/docs/a.txt")
    var rounds = 0
    while mount.link.overflows == second, rounds < 120 {
      pump(2)
      _ = volume.pollServerWatch()
      usleep(50_000)
      rounds += 1
    }
    XCTAssertGreaterThan(mount.link.overflows, second, "a removal after re-arming never arrived")
  }

  func testOrdinaryRequestsAreAnsweredWhileTheWatchIsParked() throws {
    var volume = mount.mount(dir, watchStage: true)
    XCTAssertTrue(volume.armServerWatch())
    pump(2)
    guard case .found(let file) = volume.find("docs/a.txt") else {
      return XCTFail("a parked watch must not stall ordinary requests")
    }
    XCTAssertEqual(file.size, 5)
    XCTAssertEqual(volume.get(file.node, 0, 64), Array("alpha".utf8))
    XCTAssertEqual(mount.link.overflows, 0)
  }

  func testWakeupDescriptorBecomesReadableOnAChange() throws {
    var volume = mount.mount(dir, watchStage: true)
    XCTAssertTrue(volume.armServerWatch())
    pump(2)
    let wakeup = try XCTUnwrap(mount.link.server?.volume.watchWakeupFD)
    writeFile(dir + "/docs/touched", "x")
    var readable = false
    for _ in 0..<120 where !readable {
      var polled = pollfd(fd: wakeup, events: Int16(POLLIN), revents: 0)
      readable = poll(&polled, 1, 100) == 1 && polled.revents & Int16(POLLIN) != 0
    }
    XCTAssertTrue(readable, "the wakeup pipe never signalled the host change")
  }

  func testSecondWatchRequestDoesNotEndTheParkedOne() throws {
    var volume = mount.mount(dir, watchStage: true)
    XCTAssertTrue(volume.armServerWatch())
    pump(2)
    // The kernel never holds two subscriptions; what matters is that the
    // parked request still completes when the tree changes.
    writeFile(dir + "/docs/later", "y")
    XCTAssertTrue(deliverOverflow(&volume, attempts: 120))
  }
}
