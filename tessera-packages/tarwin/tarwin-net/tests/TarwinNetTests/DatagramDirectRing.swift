import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class DatagramDirectRingTests: XCTestCase {
  private final class Writes {
    var bytes: [UInt8] = []
    var fault = false
  }

  private func mailbox() -> UdpMailbox {
    var binding = UdpEndpoint(process: 77, family: .v4, port: 9000, limit: 1)
    binding.local = [192, 0, 2, 2]
    binding.peer = [192, 0, 2, 9]
    binding.peerPort = 4200
    return UdpMailbox(
      koid: 99, binding: binding, interface: 3, epoch: 1, packets: 4, bytes: 64)!
  }

  private func packet(_ payload: [UInt8]) -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: [192, 0, 2, 9], destination: [192, 0, 2, 2],
      sourcePort: 4200, destinationPort: 9000, hops: 64, mtu: 1500)
    guard case .packet(let bytes) = udpOutput(route, payload) else {
      XCTFail("fixture did not encode")
      return []
    }
    return bytes
  }

  private func input(_ mailbox: UdpMailbox, _ payload: [UInt8]) -> DatagramAdmission {
    mailbox.input(packet(payload), interface: 3, epoch: 1, at: 55) { _, _, _ in true }
  }

  func testDirectRingFillsInputWithoutMailboxCopyAndSelectsFirstFittingBuffer() {
    let mailbox = mailbox()
    let small = Writes(), large = Writes()
    XCTAssertTrue(
      mailbox.postDirectReceive(token: 1, capacity: 2) { slice in
        small.bytes.append(contentsOf: slice)
        return !small.fault
      })
    XCTAssertTrue(
      mailbox.postDirectReceive(token: 2, capacity: 8) { slice in
        large.bytes.append(contentsOf: slice)
        return !large.fault
      })

    XCTAssertEqual(input(mailbox, [1, 2, 3, 4, 5, 6]), .queued)
    XCTAssertEqual(small.bytes, [])
    XCTAssertEqual(large.bytes, [1, 2, 3, 4, 5, 6])
    XCTAssertEqual(mailbox.count, 0)
    XCTAssertEqual(mailbox.bytesQueued, 0)
    XCTAssertEqual(mailbox.directReceiveCount, 1)
    XCTAssertEqual(mailbox.directCompletionCount, 1)
    XCTAssertNil(mailbox.takeDirectCompletion(token: 1))
    let completion = mailbox.takeDirectCompletion(token: 2)
    XCTAssertEqual(completion?.bytes, 6)
    XCTAssertEqual(completion?.truncated, false)
    XCTAssertEqual(completion?.fault, false)
    XCTAssertEqual(completion?.source, [192, 0, 2, 9])
    XCTAssertEqual(completion?.sourcePort, 4200)
    XCTAssertEqual(completion?.receivedAt, 55)
    XCTAssertEqual(mailbox.bytesReceived, 6)
    XCTAssertEqual(mailbox.directCompletionCount, 0)

    // With no fitting registration left, the oldest takes the truncation.
    XCTAssertEqual(input(mailbox, [7, 8, 9]), .queued)
    XCTAssertEqual(small.bytes, [7, 8])
    XCTAssertEqual(mailbox.directCompletionCount, 1)
    let truncated = mailbox.takeDirectCompletion(token: 1)
    XCTAssertEqual(truncated?.bytes, 2)
    XCTAssertEqual(truncated?.truncated, true)
    XCTAssertEqual(mailbox.bytesReceived, 8)
    XCTAssertEqual(mailbox.directCompletionCount, 0)
  }

  func testDirectRingWithdrawalAndFaultNeverRetainOrDeliverPayload() {
    let mailbox = mailbox()
    let withdrawn = Writes(), faulted = Writes()
    XCTAssertTrue(
      mailbox.postDirectReceive(token: 1, capacity: 8) { slice in
        withdrawn.bytes.append(contentsOf: slice)
        return true
      })
    XCTAssertTrue(mailbox.withdrawDirectReceive(token: 1))
    XCTAssertEqual(input(mailbox, [1, 2]), .queued)
    XCTAssertEqual(withdrawn.bytes, [])
    XCTAssertEqual(mailbox.count, 1)
    XCTAssertEqual(mailbox.bytesQueued, 2)
    mailbox.dequeue()

    faulted.fault = true
    XCTAssertTrue(
      mailbox.postDirectReceive(token: 2, capacity: 8) { slice in
        faulted.bytes.append(contentsOf: slice)
        return !faulted.fault
      })
    XCTAssertEqual(input(mailbox, [3, 4, 5]), .queued)
    XCTAssertEqual(mailbox.directCompletionCount, 1)
    let completion = mailbox.takeDirectCompletion(token: 2)
    XCTAssertEqual(completion?.fault, true)
    XCTAssertEqual(completion?.bytes, 0)
    XCTAssertEqual(mailbox.count, 0)
    XCTAssertEqual(mailbox.bytesQueued, 0)
    XCTAssertEqual(mailbox.bytesReceived, 0)
    XCTAssertEqual(mailbox.directCompletionCount, 0)
  }
}
