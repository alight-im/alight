import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// One process of the host with its buffer account, over the channel calls.
private struct Party {
  var kernel: Kernel
  let process: UnsafeMutablePointer<ProcessCallState>
  let account: UInt64

  init(_ host: Host, slot: Int) {
    process = host.process(handles: 32)
    account = host.channels.pointee.accounts!.open(slot)!
    kernel = Kernel(host, process, buffers: account)
  }

  var charged: UInt64 { kernel.host.channels.pointee.accounts!.bytes(account) }

  /// Give `other` a handle to the object this process names `name`, the way
  /// the kernel installs one, and return its name there.
  mutating func share(_ name: UInt64, with other: Party) -> UInt64 {
    let host = kernel.host
    var calls = kernel.channels.calls
    let machine = calls.machine
    guard
      case .value(let installed) = calls.withObject(
        named: name, need: 0,
        { header in
          other.process.pointee.withTable(space: UnsafePointer(host.space), machine: machine) {
            table, _ -> UInt64 in
            guard
              case .installed(let name) = table.install(
                header, rights: header.pointee.maximumRights)
            else { return 0 }
            return name
          }
        })
    else { return 0 }
    return installed
  }
}

/// Tarwin §13.13 and §14.5: the bytes a process has queued in the kernel's
/// message buffers are kernel memory charged to that process.
final class ChannelBufferTests: XCTestCase {
  func testQueuedBytesAreChargedToTheirWriterUntilTheyAreRead() {
    let host = Host(channels: 4, messages: 8)
    var writer = Party(host, slot: 0)
    var reader = Party(host, slot: 1)
    let (a, b) = writer.kernel.createPair()
    let far = writer.share(b, with: reader)
    XCTAssertNotEqual(far, 0)

    XCTAssertEqual(writer.kernel.send(a, [UInt8](repeating: 7, count: 40)).status, 0)
    XCTAssertEqual(writer.kernel.send(a, [1, 2, 3]).status, 0)
    XCTAssertEqual(writer.charged, 43)
    XCTAssertEqual(reader.charged, 0)

    // What the reader answers is the reader's.
    XCTAssertEqual(reader.kernel.send(far, [9, 9]).status, 0)
    XCTAssertEqual(reader.charged, 2)
    XCTAssertEqual(writer.charged, 43)

    XCTAssertEqual(reader.kernel.take(far).bytes.count, 40)
    XCTAssertEqual(writer.charged, 3)
    XCTAssertEqual(reader.kernel.take(far).bytes, [1, 2, 3])
    XCTAssertEqual(writer.charged, 0)
    XCTAssertEqual(writer.kernel.take(a).bytes, [9, 9])
    XCTAssertEqual(reader.charged, 0)
  }

  func testAWriteThatIsRefusedChargesNothing() {
    let host = Host(channels: 4, messages: 2, queueBytes: 64)
    var writer = Party(host, slot: 0)
    let (a, _) = writer.kernel.createPair()
    XCTAssertEqual(writer.kernel.send(a, [1]).status, 0)
    XCTAssertEqual(writer.kernel.send(a, [2]).status, 0)
    XCTAssertNotEqual(writer.kernel.send(a, [3]).status, 0)
    XCTAssertEqual(writer.charged, 2)
  }

  func testClosingTheReceivingEndReleasesWhatWasNeverRead() {
    let host = Host(channels: 4, messages: 8)
    var writer = Party(host, slot: 0)
    var reader = Party(host, slot: 1)
    let (a, b) = writer.kernel.createPair()
    let far = writer.share(b, with: reader)
    XCTAssertEqual(writer.kernel.send(a, [1, 2, 3, 4]).status, 0)
    XCTAssertEqual(writer.kernel.send(a, [5, 6]).status, 0)
    XCTAssertEqual(writer.charged, 6)
    // The end stays open while either process names it.
    writer.kernel.close(b)
    XCTAssertEqual(writer.charged, 6)
    reader.kernel.close(far)
    XCTAssertEqual(writer.charged, 0)
  }

  func testWhatAnExitedProcessLeftQueuedIsNotTakenFromItsSuccessor() {
    let host = Host(channels: 4, messages: 8)
    let accounts = host.channels.pointee.accounts!
    var writer = Party(host, slot: 0)
    var reader = Party(host, slot: 1)
    let (a, b) = writer.kernel.createPair()
    let far = writer.share(b, with: reader)
    XCTAssertEqual(writer.kernel.send(a, [UInt8](repeating: 1, count: 30)).status, 0)

    // The writer exits; another process takes its slot and queues bytes.
    accounts.close(writer.account)
    XCTAssertEqual(accounts.bytes(writer.account), 0)
    var successor = Party(host, slot: 0)
    XCTAssertNotEqual(successor.account, writer.account)
    let (c, _) = successor.kernel.createPair()
    XCTAssertEqual(successor.kernel.send(c, [UInt8](repeating: 2, count: 10)).status, 0)
    XCTAssertEqual(successor.charged, 10)

    // The old message leaves the queue: nobody is charged less.
    XCTAssertEqual(reader.kernel.take(far).bytes.count, 30)
    XCTAssertEqual(successor.charged, 10)
    XCTAssertEqual(accounts.bytes(writer.account), 0)
  }

  func testAContextWithoutAnAccountChargesNobody() {
    let host = Host(channels: 4)
    let party = Party(host, slot: 0)
    var plain = Kernel(host, party.process)
    let (a, b) = plain.createPair()
    XCTAssertEqual(plain.send(a, [1, 2, 3]).status, 0)
    XCTAssertEqual(party.charged, 0)
    XCTAssertEqual(plain.take(b).bytes, [1, 2, 3])
    XCTAssertEqual(party.charged, 0)
  }
}

/// A charged write and its read touch the writer's account only: they cost
/// the same however many other channels hold charged messages.
final class ChannelBufferBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(population: Int) -> Double {
    let host = Host(channels: population + 4, messages: 2, queueBytes: 64)
    let account = host.channels.pointee.accounts!.open(0)!
    let other = host.channels.pointee.accounts!.open(1)!
    let process = host.process(handles: population * 2 + 16)
    var kernel = Kernel(host, process, buffers: account)
    var neighbour = Kernel(host, process, buffers: other)
    for index in 0..<population {
      if index & 1 == 0 {
        let (a, _) = kernel.createPair()
        XCTAssertEqual(kernel.send(a, [1, 2]).status, 0)
      } else {
        let (a, _) = neighbour.createPair()
        XCTAssertEqual(neighbour.send(a, [1, 2]).status, 0)
      }
    }
    let (a, b) = kernel.createPair()
    let held = host.channels.pointee.accounts!.bytes(account)
    let rounds = 2_000
    var best = UInt64.max
    for _ in 0..<20 {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        let mark = UInt8(truncatingIfNeeded: round)
        guard kernel.send(a, [mark, mark]).status == 0, kernel.take(b).bytes == [mark, mark] else {
          XCTFail("the message was lost")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(host.channels.pointee.accounts!.bytes(account), held)
    return Double(best) / Double(rounds)
  }

  func testAChargedMessageCostsTheSameHoweverManyChargedChannelsAreOpen() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print("KernelChannelSpace charged write+read: \(small) ns at 16 open, \(large) ns at 16384")
    XCTAssertLessThan(large, small * 4)
  }
}
