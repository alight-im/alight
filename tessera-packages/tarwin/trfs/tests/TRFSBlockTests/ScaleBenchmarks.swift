import TRFS
import TRFSBlock
import TarwinBlock
import TarwinBlockWire
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A sector transfer through scheduler, ring and driver costs the same on a
/// device that has served a hundred thousand commands, restarts included, as
/// on a fresh one: nothing in the channel scans or keeps completed history.
final class BlockVolumeScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  func testSectorTransferCostDoesNotGrowWithCompletedHistoryOrRestarts() throws {
    let drive = Drive(limits: Kernel.limits(), ram: Ram())
    drive.recording = false
    let kernel = Kernel(drive)
    let io = try XCTUnwrap(kernel.io(.interactive))
    let iterations = 120_000
    let batch = 6_000
    var times = [UInt64]()
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let block = UInt64(iteration) % io.blocks
      if iteration % 1_000 == 999 { drive.crashAtRequest = drive.received + 1 }
      if io.transfer(block, physical: kernel.stage.physical, count: 4096, read: iteration & 1 == 0)
        != 4096
      {
        failures += 1
      }
      if iteration % 64 == 63, !io.flush() { failures += 1 }
      if (iteration + 1) % batch == 0 {
        let now = Self.nanoseconds()
        times.append(now - start)
        start = now
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(drive.violations, 0)
    XCTAssertTrue(drive.grants.isEmpty)
    XCTAssertEqual(kernel.channel.pointee.scheduler.count, 0)
    let window = max(1, times.count / 4)
    let first = try XCTUnwrap(times.prefix(window).min())
    let last = try XCTUnwrap(times.suffix(window).min())
    print(
      "TRFS block transfer: \(Double(last) / Double(batch)) ns per sector in the last quarter, "
        + "\(Double(first) / Double(batch)) ns in the first; batches (ns per \(batch)): \(times)")
    // Each side's least-interrupted batch, so one spike on a shared machine
    // does not decide the result while growth with history still does.
    XCTAssertLessThanOrEqual(
      last, first * 3, "transfer cost grew from \(first) to \(last) ns per \(batch) sectors")
  }

  /// A discard is one command with no memory behind it, so telling the
  /// device about an extent costs the same whatever the extent's length; and
  /// on a device with forced unit access a transaction is one device command
  /// shorter, however many transactions came before.
  func testDiscardAndAnchorCommandsDoNotGrowWithLengthOrHistory() throws {
    let drive = Drive(limits: Kernel.limits(fua: true, discard: true), ram: Ram())
    drive.recording = false
    let kernel = Kernel(drive)
    let io = try XCTUnwrap(kernel.io())
    func discards(_ count: UInt64) -> UInt64 {
      let before = drive.received
      let start = Self.nanoseconds()
      var failures = 0
      for _ in 0..<20_000 where !io.discard(2, count: count) { failures += 1 }
      let spent = Self.nanoseconds() - start
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(drive.received - before, 20_000)
      return spent
    }
    _ = discards(1)
    let one = min(discards(1), discards(1))
    let whole = min(discards(io.blocks - 2), discards(io.blocks - 2))
    XCTAssertEqual(drive.grantCalls, 0)
    print("TRFS discard: \(one / 20_000) ns for one sector, \(whole / 20_000) ns for \(io.blocks - 2)")
    XCTAssertLessThanOrEqual(whole, one * 3, "a discard's cost grew with its length")

    /// Device commands that change the device, per transaction.
    func commands(_ limits: BlockLimits) throws -> [Int] {
      let drive = Drive(limits: limits, ram: Ram())
      let kernel = Kernel(drive)
      let media = try XCTUnwrap(kernel.sealed())
      XCTAssertTrue(kernel.provision(media))
      var volume = TrfsVolume(media: media, scratch: kernel.scratch)!
      XCTAssertTrue(volume.formatBlank())
      var counts = [Int]()
      for index in 0..<6 {
        drive.served.removeAll()
        XCTAssertNotNil(volume.create(1, name: Array("n\(index)".utf8), kind: .file))
        counts.append(drive.served.filter { $0.op != .read }.count)
      }
      XCTAssertEqual(drive.violations, 0)
      return counts
    }
    let forced = try commands(Kernel.limits(fua: true))
    let plain = try commands(Kernel.limits())
    print("TRFS transaction: \(forced) device commands with forced unit access, \(plain) without")
    XCTAssertEqual(forced.map { $0 + 1 }, plain)
    XCTAssertLessThanOrEqual(try XCTUnwrap(forced.last), try XCTUnwrap(forced.first) + 1)
  }
}
