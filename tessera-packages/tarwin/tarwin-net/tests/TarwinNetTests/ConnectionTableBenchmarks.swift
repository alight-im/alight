import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Tarwin's performance rule applies to transport demux: receiving one packet
/// cannot cost more because the host already has many unrelated connections.
/// These benchmarks populate the fixed table near capacity and prove lookup
/// and slot recycling stay in the same cost band as the inventory grows.
final class ConnectionTableBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func connection(port: UInt16) -> TcpConnection {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 80, remotePort: port,
      mtu: 1500)!
    return TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 1)!
  }

  private func flow(port: UInt16) -> TcpFlow {
    TcpFlow(
      local: NetAddress([192, 0, 2, 2])!, remote: NetAddress([192, 0, 2, 1])!,
      localPort: 80, remotePort: port)
  }

  private static func checkScale(
    _ first: UInt64, _ last: UInt64, operations: Int, _ name: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let perOperation = Double(last) / Double(operations)
    print("\(name): \(perOperation) ns per operation (first batch \(first), last \(last))")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "\(name) grew from \(first) to \(last) ns per batch as the table filled",
      file: file, line: line)
    XCTAssertLessThan(
      perOperation, 200_000,
      "\(name) exceeded the constant-time state-machine bound",
      file: file, line: line)
  }

  func testInlineFlowLookupCostDoesNotGrowWithConnectionCount() {
    let capacity = 512
    let table = ConnectionTable(capacity: capacity)
    let lookups = 20_000
    var failures = 0

    func populate(from startIndex: Int, to endIndex: Int) {
      for index in startIndex..<endIndex {
        let port = UInt16(20_000 + index)
        if table.insert(connection(port: port)) == nil { failures += 1 }
      }
    }
    func measure() -> UInt64 {
      let flows = (0..<64).map { flow(port: UInt16(20_000 + $0)) }
      var checksum: UInt64 = 0
      let start = Self.nanoseconds()
      for iteration in 0..<lookups {
        guard let id = table.find(flows[iteration % flows.count]) else {
          failures += 1
          continue
        }
        checksum &+= id
      }
      XCTAssertGreaterThan(checksum, 0)
      return Self.nanoseconds() - start
    }

    populate(from: 0, to: 128)
    let sparse = measure()
    populate(from: 128, to: 512)
    let dense = measure()
    XCTAssertEqual(failures, 0)
    Self.checkScale(sparse, dense, operations: lookups, "connection inline-flow lookup")
  }

  func testInsertRemoveRecyclingCostDoesNotGrowAtCapacity() {
    let capacity = 512
    let table = ConnectionTable(capacity: capacity)
    var failures = 0
    for index in 0..<capacity {
      let port = UInt16(30_000 + index)
      if table.insert(connection(port: port)) == nil { failures += 1 }
    }
    guard var current = table.find(flow(port: UInt16(30_000 + capacity - 1))) else {
      return XCTFail("benchmark connection was not indexed")
    }

    let iterations = 2_000
    let batch = 250
    var batchTimes: [UInt64] = []
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      if let removed = table.remove(current), let connection = removed {
        if let replacement = table.insert(consume connection) {
          current = replacement
        } else {
          failures += 1
        }
      } else {
        failures += 1
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    if let first = batchTimes.first, let last = batchTimes.last {
      Self.checkScale(first, last, operations: batch, "connection remove+insert")
    }
  }
}
