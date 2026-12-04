import PlatformDevices
import TarwinDeviceKit
import UsbTypeC
import UsbTypeCFirmware
import UsbTypeCSimulation
import XCTest

/// The machine under the firmware: the doorbells its `_DSM` rings are the
/// policy manager's.
final class Doorbells: AMLHost, @unchecked Sendable {
  let ppm: SimulatedPolicyManager
  var sends = 0
  var receives = 0
  var broken = false
  init(_ ppm: SimulatedPolicyManager) { self.ppm = ppm }

  func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? { 0 }
  func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64) -> Bool {
    guard !broken else { return false }
    switch address {
    case Firmware.doorbellBase:
      sends += 1
      _ = ppm.commit()
    case Firmware.doorbellBase + 4:
      receives += 1
      _ = ppm.refresh()
    default: return false
    }
    return true
  }
  func supportsInterface(_ name: [UInt8]) -> Bool { false }
}

final class FirmwareTests: XCTestCase {
  /// The whole path: the driver's commands go through the firmware's
  /// `_DSM`, and what the policy manager has to say arrives as the event
  /// handler's `Notify`.
  func testTheDriverRunsOverTheFirmwaresInterface() async throws {
    let bench = Bench()
    let host = Doorbells(bench.ppm)
    let platform = try ACPIPlatform.make(
      definitionBlocks: [Firmware.definitionBlock], host: host
    ).get()

    let controllers = platform.typeCControllers
    XCTAssertEqual(
      Set(controllers.map(\.node.path)), [Firmware.controller, Firmware.incomplete])
    let found = try XCTUnwrap(controllers.first { $0.node.path == Firmware.controller })
    XCTAssertEqual(found.mailbox?.base, Firmware.mailboxBase)
    XCTAssertNil(controllers.first { $0.node.path == Firmware.incomplete }?.mailbox)
    // Firmware without the interface's functions gives no mailbox.
    XCTAssertNil(platform.typeCMailbox(of: Firmware.incomplete, memory: bench.ppm))
    XCTAssertNil(platform.typeCMailbox(of: "\\_SB_.NONE", memory: bench.ppm))

    let mailbox = try XCTUnwrap(platform.typeCMailbox(of: Firmware.controller, memory: bench.ppm))
    bench.environment.mailboxes[bench.node.slotHandle] = mailbox
    let handler = try XCTUnwrap(platform.eventHandler(Firmware.event))

    /// The platform's event: the handler runs and its notifications go to
    /// the driver of the node they name.
    func settle() {
      for _ in 0..<10_000 {
        if bench.ppm.takeNotification() {
          for change in platform.run(handler).changes {
            if case .notified(let path, let value) = change, path == Firmware.controller {
              bench.driver.notified(value)
            }
          }
          continue
        }
        guard let deadline = bench.environment.deadline else { return }
        bench.environment.deadline = nil
        bench.environment.clock = max(bench.environment.clock, deadline)
        bench.driver.deadlinePassed()
      }
      XCTFail("the controller never came to rest")
    }

    bench.ppm.attach(0, .charger)
    let controller = try await bench.start(settling: false)
    settle()
    XCTAssertEqual(try controller.portCount().get(), 2)
    XCTAssertEqual(try bench.port(0).connection?.contract?.milliwatts, 65000)
    // Every command was announced through the firmware, and every read
    // was preceded by asking it to bring the mailbox up to date.
    XCTAssertEqual(host.sends, bench.ppm.commands)
    XCTAssertGreaterThan(host.receives, 0)

    bench.ppm.attach(1, .dock)
    settle()
    XCTAssertEqual(try bench.port(1).connection?.partner, .device)
    _ = try controller.request(.enterMode(index: 0, configuration: 0), port: 1).get()
    settle()
    XCTAssertEqual(try bench.port(1).connection?.activeMode?.svid, 0xff01)

    // Firmware whose method fails: the controller is given up on and
    // reads unknown, and comes back when it is asked again.
    host.broken = true
    bench.ppm.detach(1)
    settle()
    XCTAssertNil(try bench.port(1).connection)
    host.broken = false
    try controller.refresh(port: 1).get()
    settle()
    XCTAssertEqual(try bench.port(1).connection?.connected, false)
    XCTAssertEqual(try bench.port(0).connection?.connected, true)
  }

  func testAMailboxSmallerThanDefinedIsAnErrorNotATrap() throws {
    struct Short: UCSIMailboxMemory {
      func read(offset: Int, count: Int) -> [UInt8]? { nil }
      func write(offset: Int, _ bytes: [UInt8]) -> Bool { false }
    }
    let bench = Bench()
    let platform = try ACPIPlatform.make(
      definitionBlocks: [Firmware.definitionBlock], host: Doorbells(bench.ppm)
    ).get()
    let mailbox = try XCTUnwrap(platform.typeCMailbox(of: Firmware.controller, memory: Short()))
    refused(mailbox.load(offset: 0, count: 32))
    refused(mailbox.store(offset: 8, [0]))
    try mailbox.refresh().get()
  }
}
