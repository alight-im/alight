import Foundation
import TRFS
import TRFSBlock
import TarwinBlock
import TarwinBlockWire
import XCTest

/// Section 20.2 at the kernel's own block client: commands of several
/// threads are outstanding together, each at the class of the thread that
/// issued it, and the device sees them in the order the rules give.
final class SubmitterTests: XCTestCase {
  private func read(_ sector: UInt64, _ qos: IoQos) -> BlockCommand {
    BlockCommand(op: .read, lba: sector * 8, blocks: 8, qos: qos, queue: 0)
  }
  private func write(_ sector: UInt64, _ qos: IoQos) -> BlockCommand {
    BlockCommand(op: .write, lba: sector * 8, blocks: 8, qos: qos, queue: 0)
  }
  private func token(_ begun: TrfsBlockBegin) throws -> Int {
    guard case .started(let token) = begun else {
      XCTFail("not started: \(begun)")
      throw CancellationError()
    }
    return token
  }
  /// Turns of the channel, as the threads sleeping in it would take them,
  /// until `done`.
  private func turn(_ kernel: Kernel, until done: () -> Bool) {
    var turns = 0
    while !done(), turns < 10_000 {
      kernel.channel.pointee.pump(queue: 0)
      if done() { break }
      kernel.channel.pointee.absorb(kernel.drive.wait(queue: 0))
      turns += 1
    }
    XCTAssertTrue(done())
  }

  func testAnInteractiveReadWaitsBehindAtMostOneLowerRequest() throws {
    let ram = Ram()
    let drive = Drive(limits: Kernel.limits(), ram: ram)
    let kernel = Kernel(drive, depth: 1, pending: 16)
    var low = [(token: Int, pin: SectorPin, sector: UInt64)]()
    for sector in UInt64(0)..<10 {
      let pin = ram.pin(4096)
      let qos: IoQos = sector % 2 == 0 ? .background : .utility
      low.append(
        (
          try token(
            kernel.channel.pointee.begin(read(sector, qos), data: pin.physical, bytes: 4096)),
          pin, sector
        ))
    }
    // One lower-class request reaches the device before the interactive
    // thread arrives.
    kernel.channel.pointee.pump(queue: 0)
    let page = ram.pin(4096)
    let urgent = try token(
      kernel.channel.pointee.begin(read(20, .interactive), data: page.physical, bytes: 4096))
    turn(kernel) { kernel.channel.pointee.status(urgent) != nil }

    let order = drive.served.map(\.lba)
    let place = try XCTUnwrap(order.firstIndex(of: 20 * 8))
    XCTAssertLessThanOrEqual(place, 1, "served \(order)")
    XCTAssertEqual(kernel.channel.pointee.end(urgent), .ok)
    XCTAssertEqual(
      Data(page.bytes), (160..<168).reduce(into: Data()) { $0.append(drive.stable[$1]) })

    // The lower classes are not lost: every one finishes with its own data.
    turn(kernel) { low.allSatisfy { kernel.channel.pointee.status($0.token) != nil } }
    for entry in low {
      XCTAssertEqual(kernel.channel.pointee.end(entry.token), .ok)
      let first = Int(entry.sector) * 8
      XCTAssertEqual(
        Data(entry.pin.bytes), (first..<first + 8).reduce(into: Data()) { $0.append(drive.stable[$1]) })
    }
    XCTAssertEqual(kernel.channel.pointee.outstanding, 0)
    XCTAssertTrue(drive.grants.isEmpty)
    XCTAssertEqual(drive.violations, 0)
  }

  func testAVolumesCommandsCarryTheClassOfTheIssuingThread() throws {
    let ram = Ram()
    let drive = Drive(limits: Kernel.limits(), ram: ram)
    let kernel = Kernel(drive)
    let io = try XCTUnwrap(kernel.io(.standard))
    let pin = ram.pin(4096)

    // A background thread under no ceiling, then an interactive thread in a
    // job whose I/O ceiling is Utility, then the boot path with no thread.
    drive.issuerClass = IoQos(threadQos: 0, ioCeiling: 5)
    XCTAssertEqual(io.transfer(3, physical: pin.physical, count: 4096, read: true), 4096)
    let background = try XCTUnwrap(drive.served.last?.qos)
    drive.issuerClass = IoQos(threadQos: 4, ioCeiling: 1)
    XCTAssertEqual(io.transfer(3, physical: pin.physical, count: 4096, read: true), 4096)
    XCTAssertTrue(io.flush())
    let capped = try XCTUnwrap(drive.served.last?.qos)
    drive.issuerClass = nil
    XCTAssertEqual(io.transfer(3, physical: pin.physical, count: 4096, read: true), 4096)
    let boot = try XCTUnwrap(drive.served.last?.qos)

    XCTAssertEqual(background, .background)
    XCTAssertEqual(capped, .utility)
    XCTAssertEqual(drive.served[drive.served.count - 3].qos, .utility)
    XCTAssertEqual(boot, io.qos)
  }

  func testADriverRestartReplaysEverySubmittersCommandInOrder() throws {
    let ram = Ram()
    let drive = Drive(limits: Kernel.limits(), ram: ram)
    let kernel = Kernel(drive, depth: 1, pending: 8)
    var begun = [(token: Int, pin: SectorPin, sector: UInt64)]()
    for sector in UInt64(0)..<5 {
      let pin = ram.pin(4096)
      for index in 0..<4096 { pin.bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ Int(sector)) }
      begun.append(
        (
          try token(
            kernel.channel.pointee.begin(write(sector, .standard), data: pin.physical, bytes: 4096)),
          pin, sector
        ))
    }
    drive.crashAtRequest = 3
    turn(kernel) { begun.allSatisfy { kernel.channel.pointee.status($0.token) != nil } }
    XCTAssertEqual(kernel.channel.pointee.scheduler.epoch, 2)
    for entry in begun { XCTAssertEqual(kernel.channel.pointee.end(entry.token), .ok) }
    XCTAssertTrue(drive.grants.isEmpty)
    XCTAssertEqual(drive.violations, 0)
    // The new instance was given what the old one had not finished, in the
    // order the kernel first accepted it.
    XCTAssertEqual(drive.served.map(\.lba), [0, 8, 16, 24, 32])
    XCTAssertTrue(io(kernel).flush())
    for entry in begun {
      let first = Int(entry.sector) * 8
      XCTAssertEqual(
        (first..<first + 8).reduce(into: Data()) { $0.append(drive.stable[$1]) },
        Data(entry.pin.bytes))
    }
  }
  private func io(_ kernel: Kernel) -> Kernel.IO {
    Kernel.IO(
      channel: kernel.channel, partition: Kernel.partition, firstLBA: 0, lbaCount: 512,
      qos: .standard, queue: 0)!
  }

  func testRemovalEndsEverySubmissionAndRetiresItsSpans() throws {
    let ram = Ram()
    let drive = Drive(limits: Kernel.limits(), ram: ram)
    let kernel = Kernel(drive, depth: 2, pending: 8)
    var tokens = [Int]()
    for sector in UInt64(0)..<6 {
      tokens.append(
        try token(
          kernel.channel.pointee.begin(
            read(sector, .utility), data: ram.pin(4096).physical, bytes: 4096)))
    }
    kernel.channel.pointee.pump(queue: 0)
    drive.gone = true
    kernel.channel.pointee.absorb(drive.wait(queue: 0))
    for token in tokens { XCTAssertEqual(kernel.channel.pointee.end(token), .removed) }
    XCTAssertTrue(kernel.channel.pointee.removed)
    XCTAssertTrue(drive.grants.isEmpty)
    XCTAssertEqual(
      kernel.channel.pointee.begin(read(1, .standard), data: ram.pin(4096).physical, bytes: 4096),
      .refused)
  }

  func testAFullChannelIsBusyUntilACommandIsCollected() throws {
    let ram = Ram()
    let drive = Drive(limits: Kernel.limits(), ram: ram)
    let kernel = Kernel(drive, depth: 4, pending: 4)
    var tokens = [Int]()
    for sector in UInt64(0)..<4 {
      tokens.append(
        try token(
          kernel.channel.pointee.begin(
            read(sector, .standard), data: ram.pin(4096).physical, bytes: 4096)))
    }
    let extra = ram.pin(4096)
    let grantsBefore = drive.grants
    XCTAssertEqual(
      kernel.channel.pointee.begin(read(9, .interactive), data: extra.physical, bytes: 4096), .busy)
    XCTAssertEqual(drive.grants, grantsBefore)
    // A command that has not finished cannot be collected.
    XCTAssertNil(kernel.channel.pointee.end(tokens[0]))
    turn(kernel) { kernel.channel.pointee.status(tokens[0]) != nil }
    // Finished but not collected still holds its place and its spans.
    XCTAssertEqual(
      kernel.channel.pointee.begin(read(9, .interactive), data: extra.physical, bytes: 4096), .busy)
    XCTAssertEqual(kernel.channel.pointee.end(tokens[0]), .ok)
    let ninth = try token(
      kernel.channel.pointee.begin(read(9, .interactive), data: extra.physical, bytes: 4096))
    turn(kernel) { kernel.channel.pointee.status(ninth) != nil }
    XCTAssertEqual(kernel.channel.pointee.end(ninth), .ok)
    XCTAssertEqual(Data(extra.bytes), (72..<80).reduce(into: Data()) { $0.append(drive.stable[$1]) })
    for token in tokens.dropFirst() { XCTAssertEqual(kernel.channel.pointee.end(token), .ok) }
    XCTAssertTrue(drive.grants.isEmpty)
  }

  /// Submitting, finishing and collecting a command costs the same with a
  /// thousand other commands outstanding as with none.
  func testCommandCostDoesNotGrowWithOutstandingSubmissions() throws {
    func measure(outstanding: Int) throws -> UInt64 {
      let ram = Ram()
      let limits = BlockLimits(
        capacity: 1 << 20, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
        discard: false, zero: false, readOnly: false)!
      let drive = Drive(
        limits: limits, ram: ram,
        stable: [Data](repeating: Data(repeating: 7, count: 512), count: 1 << 14))
      drive.recording = false
      let kernel = Kernel(drive, depth: 1, pending: outstanding + 2)
      // The crowd: Background reads the throttle holds back while
      // foreground work keeps arriving, so they stay outstanding.
      let crowd = ram.pin(4096 * max(outstanding, 1))
      kernel.channel.pointee.pump(queue: 0)
      for index in 0..<outstanding {
        _ = try token(
          kernel.channel.pointee.begin(
            read(UInt64(index) + 64, .background),
            data: crowd.physical + UInt64(index) * 4096, bytes: 4096))
      }
      let pin = ram.pin(4096)
      let rounds = 3000
      var best = UInt64.max
      for _ in 0..<5 {
        let clock = ContinuousClock()
        let start = clock.now
        for round in 0..<rounds {
          let mine = try token(
            kernel.channel.pointee.begin(
              read(UInt64(round % 32), .interactive), data: pin.physical, bytes: 4096))
          while kernel.channel.pointee.status(mine) == nil {
            kernel.channel.pointee.pump(queue: 0)
            if kernel.channel.pointee.status(mine) != nil { break }
            kernel.channel.pointee.absorb(drive.wait(queue: 0))
          }
          guard kernel.channel.pointee.end(mine) == .ok else {
            XCTFail("command failed")
            throw CancellationError()
          }
        }
        let spent = clock.now - start
        best = min(
          best,
          UInt64(spent.components.seconds) * 1_000_000_000
            + UInt64(spent.components.attoseconds / 1_000_000_000))
      }
      return best / UInt64(rounds)
    }
    let alone = try measure(outstanding: 0)
    let crowded = try measure(outstanding: 1000)
    print("TRFS block command: \(alone) ns alone, \(crowded) ns with 1000 others outstanding")
    XCTAssertLessThanOrEqual(crowded, alone * 4 + 20_000)
  }
}
