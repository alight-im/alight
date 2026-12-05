import TarwinABI
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import XCTest

/// Transparent driver restart over the kernel's device space (Tarwin §19.6,
/// decision TW-020): the board's data paths record what they were asked, in
/// the same list as the group teardown, so the order across both is visible.
final class RestartTests: XCTestCase {
  private let budget: UInt64 = 100

  private func machine(_ inventory: [HardwareDevice] = [function(1, group: 7)]) -> Host {
    let host = Host(slots: 8)
    host.restartBudget = .other(budget)
    XCTAssertTrue(host.plug(inventory))
    return host
  }

  private func steps(_ host: Host, of group: UInt64 = 7) -> [String] {
    host.board.note { $0.teardown.filter { $0.hasSuffix("-\(group)") } }
  }

  func testAFailedDriversRequestsAreKeptBeforeTheDeviceIsFencedAndReplayedToItsReplacement() {
    let host = machine()
    var manager = DeviceKernel(host, host.process(handles: 16))
    let driverProcess = host.process(handles: 16)
    var driver = DeviceKernel(host, driverProcess)
    let node = host.node(1)
    _ = driver.slot(node)
    XCTAssertEqual(host.board.admissions, [.tracked])
    host.board.clock = 1_000
    XCTAssertTrue(
      host.tasks.pointee.terminate(
        driverProcess, cause: TaskExit(.crashed, code: 1), machine: driver.devices.calls.machine))
    host.settleAll()
    // Step 2 before step 1: nothing of the device is revoked until the data
    // paths hold their requests; then the mandatory order.
    XCTAssertEqual(steps(host), ["keep-7", "mask-7", "maps-7", "dma-7", "reset-7"])
    XCTAssertEqual(host.restarts.pointee.phase(of: 7), .awaitingReplacement)
    let first = host.board.isolated[0].epoch
    XCTAssertEqual(
      host.board.diagnostics,
      [DeviceDiagnostic(code: .driverRestart, group: 7, epoch: first, node: node, failure: .terminated)])
    // The replacement's lease moves the data paths again.
    host.board.clock = 1_000 + budget
    _ = manager.slot(node)
    XCTAssertEqual(
      steps(host).suffix(3), ["replay-7", "net-7", "gap-7"])
    XCTAssertEqual(host.restarts.pointee.phase(of: 7), .running)
    let reports = host.board.restartReports
    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports[0].group, 7)
    XCTAssertGreaterThan(reports[0].epoch, first)
    XCTAssertEqual(reports[0].report.failure, .terminated)
    XCTAssertEqual(reports[0].report.elapsedMilliseconds, budget)
    XCTAssertFalse(reports[0].report.missedBudget)
    XCTAssertEqual(host.board.admissions.last, .resumed(reports[0].report))
    // Nothing completed with an error on the way.
    XCTAssertFalse(steps(host).contains("removed-7"))
    XCTAssertFalse(steps(host).contains("abandon-7"))
  }

  func testARestartLongerThanItsBudgetIsReportedAsMissed() {
    let host = machine()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let slot = driver.slot(node)
    host.board.clock = 50
    driver.close(slot)
    host.settleAll()
    host.board.clock = 50 + budget + 1
    _ = driver.slot(node)
    XCTAssertEqual(host.board.restartReports.map(\.report.missedBudget), [true])
  }

  func testAnUnfinishedTeardownKeepsTheRequestsOnceAndResumesWhereItStopped() {
    let host = machine()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let slot = driver.slot(node)
    host.board.stuck = ["dma-7"]
    driver.close(slot)
    host.settleAll()
    host.settleAll()
    XCTAssertEqual(host.restarts.pointee.phase(of: 7), .stopping(.dma))
    XCTAssertEqual(host.board.diagnostics.count, 1)
    host.board.stuck = []
    host.settleAll()
    XCTAssertEqual(host.restarts.pointee.phase(of: 7), .awaitingReplacement)
    let done = steps(host)
    XCTAssertEqual(done.filter { $0 == "keep-7" }.count, 1)
    XCTAssertEqual(done.filter { $0 == "mask-7" }.count, 1)
    XCTAssertEqual(done.filter { $0 == "maps-7" }.count, 1)
    XCTAssertEqual(done.last, "reset-7")
    XCTAssertEqual(host.board.diagnostics.count, 1)
  }

  func testAReplacementWhoseDataPathIsNotReadyIsResumedLaterWithoutRepeatingAStep() {
    let host = machine()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let slot = driver.slot(node)
    driver.close(slot)
    host.settleAll()
    // The network queues cannot run until the new driver attached its ring.
    host.board.stuck = ["net-7"]
    host.board.clock = 10
    _ = driver.slot(node)
    XCTAssertEqual(host.board.admissions.last, .resuming)
    XCTAssertEqual(host.restarts.pointee.waitingCount, 1)
    host.pollRestarts()
    XCTAssertTrue(host.board.restartReports.isEmpty)
    XCTAssertEqual(host.restarts.pointee.waitingCount, 1)
    host.board.stuck = []
    host.board.clock = 30
    host.pollRestarts()
    XCTAssertEqual(host.restarts.pointee.waitingCount, 0)
    XCTAssertEqual(host.board.restartReports.map(\.report.elapsedMilliseconds), [30])
    let done = steps(host)
    XCTAssertEqual(done.filter { $0 == "replay-7" }.count, 1)
    XCTAssertEqual(done.filter { $0 == "gap-7" }.count, 1)
    XCTAssertEqual(done.last, "gap-7")
  }

  func testAReplacementThatFailsBeforeResumingIsRestartedFromTheFirstFailure() {
    let host = machine()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    host.board.clock = 5
    driver.close(driver.slot(node))
    host.settleAll()
    host.board.stuck = ["replay-7"]
    let second = driver.slot(node)
    XCTAssertEqual(host.board.admissions.last, .resuming)
    host.board.clock = 20
    driver.close(second)
    host.settleAll()
    XCTAssertEqual(host.restarts.pointee.phase(of: 7), .awaitingReplacement)
    XCTAssertEqual(steps(host).filter { $0 == "keep-7" }.count, 2)
    XCTAssertEqual(host.board.diagnostics.count, 2)
    host.board.stuck = []
    host.board.clock = 45
    _ = driver.slot(node)
    host.pollRestarts()
    XCTAssertEqual(host.restarts.pointee.waitingCount, 0)
    XCTAssertEqual(host.board.restartReports.count, 1)
    XCTAssertEqual(host.board.restartReports[0].report.startedAt, 5)
    XCTAssertEqual(host.board.restartReports[0].report.elapsedMilliseconds, 40)
  }

  func testAHungDriverIsReportedAsHung() {
    let host = machine()
    let driverProcess = host.process(handles: 16)
    var driver = DeviceKernel(host, driverProcess)
    _ = driver.slot(host.node(1))
    // DeviceKit's watchdog: declare, then end the process.
    XCTAssertNotEqual(host.restarts.pointee.fail(group: 7, failure: .hung), 0)
    XCTAssertTrue(
      host.tasks.pointee.terminate(
        driverProcess, cause: TaskExit(.crashed, code: 1), machine: driver.devices.calls.machine))
    host.settleAll()
    XCTAssertEqual(host.board.diagnostics.map(\.code), [.driverRestart])
    XCTAssertEqual(host.board.diagnostics.map(\.failure), [.hung])
  }

  func testADmaFaultTakesTheDeviceFromALiveDriverAndRestartsIt() {
    let host = machine([function(1, group: 7), function(2, group: 8)])
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let slot = driver.slot(node)
    let other = driver.slot(host.node(2))
    // The translation unit reported DMA outside the group's domain.
    let koid = host.restarts.pointee.fail(group: 7, failure: .dmaFault)
    XCTAssertNotEqual(koid, 0)
    // A watchdog report arriving after it does not hide the fault.
    _ = host.restarts.pointee.fail(group: 7, failure: .hung)
    host.devices.pointee.withdraw(koid: koid)
    host.settleAll()
    XCTAssertEqual(steps(host), ["keep-7", "mask-7", "maps-7", "dma-7", "reset-7"])
    XCTAssertEqual(host.board.diagnostics.map(\.code), [.dmaFault])
    XCTAssertEqual(host.board.diagnostics.map(\.failure), [.dmaFault])
    // The driver still holds its name; the device behind it is gone from it.
    XCTAssertNotEqual(driver.read(slot, 0).status, 0)
    XCTAssertEqual(driver.read(other, 0).status, 0)
    XCTAssertTrue(steps(host, of: 8).isEmpty)
    // The next instance gets the device and the kept requests.
    let again = driver.slot(node)
    XCTAssertEqual(driver.read(again, 0).status, 0)
    XCTAssertEqual(host.board.restartReports.map(\.report.failure), [.dmaFault])
    // A later, ordinary end of the replacement is not blamed on the fault.
    driver.close(again)
    host.settleAll()
    XCTAssertEqual(host.board.diagnostics.last?.failure, .terminated)
  }

  func testADeviceThatLeftCompletesItsPendingOperationsAsRemoved() {
    let host = machine([function(1, group: 7), function(2, group: 8)])
    var driver = DeviceKernel(host, host.process(handles: 16))
    _ = driver.slot(host.node(1))
    let kept = driver.slot(host.node(2))
    XCTAssertEqual(host.restarts.pointee.trackedCount, 2)
    XCTAssertTrue(host.replug([function(2, group: 8)], reason: .surprise))
    let done = steps(host)
    XCTAssertEqual(done.last, "removed-7")
    XCTAssertFalse(done.contains("replay-7"))
    XCTAssertFalse(done.contains("reset-7"))
    XCTAssertLessThan(done.firstIndex(of: "keep-7")!, done.firstIndex(of: "mask-7")!)
    XCTAssertNil(host.restarts.pointee.phase(of: 7))
    XCTAssertEqual(host.restarts.pointee.trackedCount, 1)
    XCTAssertEqual(host.restarts.pointee.waitingCount, 0)
    // Its neighbour never noticed.
    XCTAssertTrue(steps(host, of: 8).isEmpty)
    XCTAssertEqual(driver.read(kept, 0).status, 0)
    XCTAssertEqual(host.restarts.pointee.phase(of: 8), .running)
  }

  func testADeviceThatLeavesWhileItWaitsForAReplacementCompletesAsRemoved() {
    let host = machine()
    var driver = DeviceKernel(host, host.process(handles: 16))
    driver.close(driver.slot(host.node(1)))
    host.settleAll()
    XCTAssertEqual(host.restarts.pointee.phase(of: 7), .awaitingReplacement)
    XCTAssertTrue(host.replug([], reason: .surprise))
    XCTAssertEqual(steps(host).last, "removed-7")
    XCTAssertEqual(steps(host).filter { $0 == "mask-7" }.count, 1)
    XCTAssertEqual(host.restarts.pointee.trackedCount, 0)
    // The same device plugged in again starts afresh: nothing is replayed.
    XCTAssertTrue(host.replug([function(1, group: 7)]))
    _ = driver.slot(host.node(1))
    XCTAssertEqual(host.board.admissions.last, .tracked)
    XCTAssertFalse(steps(host).contains("replay-7"))
  }

  func testADeviceWhoseGroupChangedIsANewDeviceAndItsOldRequestsCompleteAsRemoved() {
    let host = machine()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let old = driver.slot(node)
    // A second function joins the group. The registry retires every node of
    // a changed group and reports the function as a new one, so the old
    // node's requests are not replayed to whatever drives the new node.
    XCTAssertTrue(host.replug([function(1, group: 7), function(3, group: 7)]))
    XCTAssertNotEqual(host.node(1), node)
    XCTAssertEqual(steps(host), ["keep-7", "mask-7", "maps-7", "dma-7", "reset-7", "removed-7"])
    XCTAssertNil(host.restarts.pointee.phase(of: 7))
    XCTAssertEqual(host.restarts.pointee.waitingCount, 0)
    // A removal is not a driver restart.
    XCTAssertTrue(host.board.diagnostics.isEmpty)
    XCTAssertNotEqual(driver.read(old, 0).status, 0)
    _ = driver.slot(host.node(1))
    XCTAssertEqual(host.board.admissions.last, .tracked)
    XCTAssertFalse(steps(host).contains("replay-7"))
    // The stale name's close tears nothing down a second time.
    driver.close(old)
    host.settleAll()
    XCTAssertEqual(steps(host).filter { $0 == "keep-7" }.count, 1)
    XCTAssertEqual(host.restarts.pointee.phase(of: 7), .running)
  }

  func testAGroupTheManagerGivesUpCompletesItsRequestsAndStartsAfresh() {
    let host = machine()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let slot = driver.slot(node)
    var hardware = BoardRestart(board: host.board)
    // Only a group waiting for a replacement can be given up.
    XCTAssertFalse(host.restarts.pointee.abandon(group: 7, hardware: &hardware))
    driver.close(slot)
    host.settleAll()
    XCTAssertTrue(host.restarts.pointee.abandon(group: 7, hardware: &hardware))
    XCTAssertEqual(steps(host).last, "abandon-7")
    XCTAssertEqual(host.restarts.pointee.trackedCount, 0)
    _ = driver.slot(node)
    XCTAssertEqual(host.board.admissions.last, .tracked)
    XCTAssertFalse(steps(host).contains("replay-7"))
  }

  func testAnInstanceStoppedOnPurposeIsTornDownWithoutARestart() {
    let host = machine()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let slot = driver.slot(host.node(1))
    XCTAssertTrue(host.restarts.pointee.release(group: 7))
    driver.close(slot)
    host.settleAll()
    XCTAssertEqual(steps(host), ["mask-7", "maps-7", "dma-7", "reset-7"])
    XCTAssertTrue(host.board.diagnostics.isEmpty)
  }

  func testAFullTableLeavesTheLeaseUntrackedAndAFreedRecordIsReused() {
    let records = UnsafeMutableBufferPointer<DeviceRestartRecord>.allocate(capacity: 1)
    let groups = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2)
    let nodes = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2)
    defer {
      records.deallocate()
      groups.deallocate()
      nodes.deallocate()
    }
    let table = KernelDeviceRestarts(records: records, groupIndex: groups, nodeIndex: nodes)!
    let board = Board()
    var hardware = BoardRestart(board: board)
    func lease(_ group: UInt64, _ epoch: UInt64) -> GroupLease {
      GroupLease(node: group + 100, group: group, process: 1, epoch: epoch)
    }
    XCTAssertEqual(
      table.admit(lease(1, 1), koid: 11, budget: .storage, hardware: &hardware), .tracked)
    XCTAssertEqual(
      table.admit(lease(2, 2), koid: 12, budget: .storage, hardware: &hardware), .exhausted)
    // A live instance is not displaced by a lease that is not newer.
    XCTAssertEqual(
      table.admit(lease(1, 1), koid: 13, budget: .storage, hardware: &hardware), .refused)
    XCTAssertTrue(table.release(group: 1))
    XCTAssertEqual(
      table.admit(lease(2, 2), koid: 12, budget: .storage, hardware: &hardware), .tracked)
    XCTAssertNil(table.phase(of: 1))
    XCTAssertEqual(table.fail(group: 2, failure: .hung), 12)
    XCTAssertEqual(table.fail(group: 1, failure: .hung), 0)
  }

  func testALeaseNewerThanAnUnseenTeardownStillKeepsAndReplaysTheRequests() {
    let records = UnsafeMutableBufferPointer<DeviceRestartRecord>.allocate(capacity: 2)
    let groups = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2)
    let nodes = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2)
    defer {
      records.deallocate()
      groups.deallocate()
      nodes.deallocate()
    }
    let table = KernelDeviceRestarts(records: records, groupIndex: groups, nodeIndex: nodes)!
    let board = Board()
    var hardware = BoardRestart(board: board)
    XCTAssertEqual(
      table.admit(
        GroupLease(node: 3, group: 7, process: 1, epoch: 4), koid: 11, budget: .storage,
        hardware: &hardware), .tracked)
    // The instance of epoch 4 was torn down without this table being asked.
    guard
      case .resumed = table.admit(
        GroupLease(node: 3, group: 7, process: 2, epoch: 5), koid: 12, budget: .storage,
        hardware: &hardware)
    else { return XCTFail("the newer lease was not resumed") }
    XCTAssertEqual(board.teardown, ["keep-7", "replay-7", "net-7", "gap-7"])
    XCTAssertEqual(board.diagnostics.map(\.epoch), [4])
    XCTAssertEqual(table.phase(of: 7), .running)
  }
}
