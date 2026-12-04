import TarwinDeviceKit
import UsbTypeC
import UsbTypeCSimulation
import XCTest

/// What the driver costs as the machine and its history grow. Counts of
/// commands are compared; times are printed, never asserted.
final class ScaleTests: XCTestCase {
  private func seconds(_ body: () throws -> Void) rethrows -> Double {
    let clock = ContinuousClock()
    let start = clock.now
    try body()
    let elapsed = clock.now - start
    return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
  }

  /// The twenty-thousandth plug costs what the first did.
  func testAnEventCostsTheSameHoweverManyCameBefore() async throws {
    let bench = Bench()
    try await bench.start()
    func cycle() -> Int {
      let before = bench.ppm.commands
      bench.ppm.attach(0, .charger)
      bench.settle()
      bench.ppm.detach(0)
      bench.settle()
      return bench.ppm.commands - before
    }
    let first = cycle()
    var last = 0
    let events = 20_000
    let elapsed = seconds { for _ in 0..<events / 2 { last = cycle() } }
    XCTAssertEqual(last, first)
    XCTAssertEqual(try bench.port(0).connection?.connected, false)
    print(
      "usb-typec: \(events) plug events, \(first) commands a cycle,",
      "\(elapsed / Double(events) * 1e6) µs an event")
  }

  /// Reading what is held asks the controller nothing.
  func testAHeldReadingCostsNoCommand() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .charger)
    let controller = try await bench.start()
    let before = (bench.ppm.commands, bench.ppm.refreshes)
    let reads = 1_000_000
    var milliwatts: UInt64 = 0
    let elapsed = try seconds {
      for _ in 0..<reads {
        milliwatts &+= UInt64(
          try controller.reading(port: 0).get().reading.connection?.contract?.milliwatts ?? 0)
      }
    }
    XCTAssertEqual(milliwatts, UInt64(reads) * 65000)
    XCTAssertEqual(bench.ppm.commands, before.0)
    XCTAssertEqual(bench.ppm.refreshes, before.1)
    print("usb-typec: \(reads) readings, \(elapsed / Double(reads) * 1e9) ns each")
  }

  /// A plug on one port costs the same on a machine with one port as on
  /// one with as many as UCSI can number.
  func testAnEventCostsTheSameHoweverManyPortsThereAre() async throws {
    var costs: [Int: Int] = [:]
    for ports in [1, 16, 127] {
      let bench = Bench(ports: ports)
      var elapsed = 0.0
      let controller = try await bench.start()
      XCTAssertEqual(try controller.portCount().get(), ports)
      let before = bench.ppm.commands
      let events = 2000
      elapsed = seconds {
        for _ in 0..<events / 2 {
          bench.ppm.attach(ports - 1, .dock)
          bench.settle()
          bench.ppm.detach(ports - 1)
          bench.settle()
        }
      }
      costs[ports] = bench.ppm.commands - before
      print(
        "usb-typec: \(ports) ports, \(Double(costs[ports]!) / Double(events)) commands an event,",
        "\(elapsed / Double(events) * 1e6) µs an event")
    }
    XCTAssertEqual(costs[1], costs[16])
    XCTAssertEqual(costs[1], costs[127])
  }

  /// Requests cost the same however many were made before, and none is
  /// kept.
  func testARequestCostsTheSameHoweverManyCameBefore() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .charger)
    let controller = try await bench.start()
    func swap(_ role: UsbTypeCDataRole) throws -> Int {
      let before = bench.ppm.commands
      _ = try controller.request(.dataRole(role), port: 0).get()
      bench.settle()
      return bench.ppm.commands - before
    }
    let first = try swap(.host) + swap(.device)
    var last = 0
    let requests = 20_000
    let elapsed = try seconds {
      for _ in 0..<requests / 2 { last = try swap(.host) + swap(.device) }
    }
    XCTAssertEqual(last, first)
    XCTAssertEqual(try bench.port(0).lastRequest?.outcome, .completed)
    print("usb-typec: \(requests) requests, \(elapsed / Double(requests) * 1e6) µs each")
  }
}
