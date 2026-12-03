import Foundation
import KCore
import PlatformDevices
import TarwinDeviceKit
import XCTest

/// System memory that counts how often firmware reads it.
private final class CountingHost: AMLHost, @unchecked Sendable {
  var memory: [UInt64: UInt8] = [:]
  var reads = 0
  func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? {
    guard space == 0, bytes == 1 else { return nil }
    reads += 1
    return UInt64(memory[address] ?? 0)
  }
  func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64) -> Bool {
    guard space == 0, bytes == 1 else { return false }
    memory[address] = UInt8(value & 0xff)
    return true
  }
  func supportsInterface(_ name: [UInt8]) -> Bool { false }
}

final class HotPlugTests: XCTestCase {
  private let dock = "\\_SB_.PCI0.DCK0"
  private let keyboard = "\\_SB_.PCI0.DCK0.KBD_"
  private let slot = "\\_SB_.PCI0.DCK0.SLOT"
  private let fixed = "\\_SB_.PCI0.FIX_"

  /// A machine with a dock: byte 0x1000 says whether it is attached, byte
  /// 0x1001 where its keyboard's registers are.
  private func table() -> [UInt8] {
    // Memory32Fixed at a base patched in from the register, then the end.
    let template: [UInt8] = [0x86, 0x09, 0x00, 0x01, 0, 0, 0, 0, 0, 0x10, 0, 0, 0x79, 0]
    return AML.table([
      AML.region("DOCK", space: 0, base: 0x1000, length: 2),
      AML.field("DOCK", flags: 0x01, [("DSTA", 8), ("DKBD", 8)]),
      AML.name("INIS", AML.integer(0)),
      AML.scope(
        "\\_SB_",
        [
          AML.device(
            "PCI0",
            [
              AML.name("_HID", AML.eisa("PNP0A08")),
              AML.device(
                "DCK0",
                [
                  AML.name("_HID", AML.string("ACME0D0C")),
                  AML.method(
                    "_STA",
                    [
                      AML.if(AML.call("DSTA"), [AML.return(AML.integer(0x0f))]),
                      AML.return(AML.integer(0)),
                    ]),
                  AML.method("_INI", [AML.increment(AML.call("INIS"))]),
                  AML.method("_EJ0", arguments: 1, [AML.store(AML.integer(0), AML.call("DSTA"))]),
                  AML.device(
                    "KBD_",
                    [
                      AML.name("_HID", AML.string("ACME0001")),
                      AML.name("TMPL", AML.buffer(template)),
                      AML.method("_INI", [AML.increment(AML.call("INIS"))]),
                      AML.method(
                        "_CRS",
                        [
                          AML.createField(AML.call("TMPL"), bit: 56, bits: 8, "BASE"),
                          AML.store(AML.call("DKBD"), AML.call("BASE")),
                          AML.return(AML.call("TMPL")),
                        ]),
                    ]),
                  AML.device("SLOT", [AML.name("_ADR", AML.integer(0x3_0000))]),
                ]),
              AML.device("FIX_", [AML.name("_HID", AML.string("ACME0002"))]),
            ])
        ]),
      AML.scope(
        "\\_GPE",
        [
          AML.method("_E01", [AML.notify("\\_SB_.PCI0.DCK0", 1)]),
          AML.method("_L02", [AML.notify("\\_SB_.PCI0.DCK0", 3)]),
          AML.method(
            "_L03", [AML.notify("\\_SB_.PCI0.FIX_", 0x80), AML.notify("\\_SB_.PCI0.FIX_", 2)]),
          AML.method("_L04", [AML.notify("\\_SB_.PCI0", 0)]),
          // More notifications than anything holds.
          AML.method(
            "_L05",
            [
              AML.store(AML.integer(0), AML.local(0)),
              AML.while(
                AML.less(AML.local(0), AML.integer(1000)),
                [AML.notify("\\_SB_.PCI0.FIX_", 0x81), AML.increment(AML.local(0))]),
            ]),
          AML.method("_L08", [AML.notify("\\_SB_.PCI0.DCK0.KBD_", 1)]),
          AML.method("_L06", [AML.notify("\\_SB_.PCI0.DCK0", 1), AML.return(AML.call("NOPE"))]),
        ]),
    ])
  }

  private func machine(docked: Bool) throws -> (platform: ACPIPlatform, host: CountingHost) {
    let host = CountingHost()
    host.memory[0x1000] = docked ? 1 : 0
    host.memory[0x1001] = 0xd0
    return (try ACPIPlatform.make(definitionBlocks: [table()], host: host).get(), host)
  }

  private func added(_ change: PlatformChange) -> String? {
    if case .added(let node) = change { return node.path }
    return nil
  }

  func testADeviceThatArrivesIsEnumeratedWithWhatIsBelowIt() throws {
    let (platform, host) = try machine(docked: false)
    XCTAssertEqual(platform.inventory.nodes.map(\.path), ["\\_SB_.PCI0", fixed])
    XCTAssertEqual(platform.eventHandler(1), "\\_GPE._E01")
    XCTAssertEqual(platform.eventHandler(2), "\\_GPE._L02")
    XCTAssertNil(platform.eventHandler(0x7f))

    // Nothing changed: the event is followed and finds nothing.
    XCTAssertTrue(platform.run("\\_GPE._E01").changes.isEmpty)

    host.memory[0x1000] = 1
    let arrival = platform.run("\\_GPE._E01")
    XCTAssertNil(arrival.error)
    XCTAssertEqual(arrival.changes.count, 3)
    XCTAssertEqual(arrival.changes.prefix(2).map(added), [dock, keyboard])
    XCTAssertEqual(arrival.changes.last, .addressed(path: slot, address: 0x3_0000))
    let found = try XCTUnwrap(platform.inventory.node(at: keyboard))
    XCTAssertEqual(found.parentPath, dock)
    XCTAssertEqual(found.resources, [.memory(base: 0xd000_0000, length: 0x1000)])
    XCTAssertEqual(platform.inventory.node(at: dock)?.parentPath, "\\_SB_.PCI0")
    XCTAssertEqual(platform.inventory.children(of: dock).map(\.path), [keyboard])
    XCTAssertEqual(platform.inventory.nodes(answeringTo: "ACME0001").map(\.path), [keyboard])
    XCTAssertEqual(platform.inventory.address(of: slot), 0x3_0000)
    // Both were initialized, once.
    XCTAssertEqual(try platform.namespace.evaluate("\\INIS").get(), .integer(2))
    // Checked again while present, the dock's driver is the one to hear.
    XCTAssertEqual(platform.run("\\_GPE._E01").changes, [.notified(path: dock, value: 1)])
    XCTAssertEqual(try platform.namespace.evaluate("\\INIS").get(), .integer(2))
  }

  func testAnEjectionIsAskedForCarriedOutAndReportedChildrenFirst() throws {
    let (platform, host) = try machine(docked: true)
    XCTAssertEqual(
      platform.inventory.nodes.map(\.path), ["\\_SB_.PCI0", dock, fixed, keyboard])
    XCTAssertEqual(platform.run("\\_GPE._L02").changes, [.ejectRequested(path: dock)])
    // Asking changes nothing by itself.
    XCTAssertNotNil(platform.inventory.node(at: dock))

    let ejected = platform.eject(dock)
    XCTAssertNil(ejected.error)
    XCTAssertEqual(
      ejected.changes,
      [.removed(path: keyboard), .removed(path: dock), .addressRemoved(path: slot)])
    XCTAssertEqual(host.memory[0x1000], 0)
    XCTAssertEqual(Set(platform.inventory.nodes.map(\.path)), ["\\_SB_.PCI0", fixed])
    XCTAssertTrue(platform.inventory.children(of: dock).isEmpty)
    XCTAssertTrue(platform.inventory.nodes(answeringTo: "ACME0001").isEmpty)
    XCTAssertEqual(platform.inventory.children(of: "\\_SB_.PCI0").map(\.path), [fixed])
    XCTAssertNil(platform.inventory.address(of: slot))
    XCTAssertTrue(platform.inventory.addressed.isEmpty)

    // A device that has no way to be ejected is refused, and one that comes
    // back is initialized again.
    XCTAssertEqual(platform.eject(fixed).error, .undefined(fixed + "._EJ0"))
    host.memory[0x1000] = 1
    XCTAssertEqual(platform.run("\\_GPE._E01").changes.count, 3)
    XCTAssertEqual(try platform.namespace.evaluate("\\INIS").get(), .integer(4))
  }

  func testABusCheckReportsWhatChangedBelowAndLeavesTheRestAlone() throws {
    let (platform, host) = try machine(docked: true)
    // Nothing came or went. The bus was there and still is, so its own
    // driver hears of the check: only it can read what else changed.
    let checked = PlatformChange.notified(path: "\\_SB_.PCI0", value: 0)
    XCTAssertEqual(platform.run("\\_GPE._L04").changes, [checked])
    // The dock's keyboard moved; nothing else did.
    host.memory[0x1001] = 0xe0
    let moved = platform.run("\\_GPE._L04")
    guard case .changed(let node)? = moved.changes.first, moved.changes.dropFirst() == [checked]
    else { return XCTFail("\(moved.changes)") }
    XCTAssertEqual(node.path, keyboard)
    XCTAssertEqual(node.resources, [.memory(base: 0xe000_0000, length: 0x1000)])
    XCTAssertEqual(platform.inventory.node(at: keyboard), node)
    XCTAssertEqual(platform.inventory.nodes.count, 4)
    // A device that was there throughout is not initialized again.
    XCTAssertEqual(try platform.namespace.evaluate("\\INIS").get(), .integer(2))
    XCTAssertEqual(platform.rescan("\\_SB_.NONE").diagnostics.map(\.subject), ["\\_SB_.NONE"])
  }

  /// Firmware that names only the keyboard when the whole dock came or
  /// went: nothing exists below a device that is absent, and a holder not
  /// seen before is found with what it holds.
  func testADeviceIsLookedAtAsPartOfWhatHoldsIt() throws {
    let (platform, host) = try machine(docked: false)
    XCTAssertTrue(platform.run("\\_GPE._L08").changes.isEmpty)
    XCTAssertNil(platform.inventory.node(at: keyboard))
    host.memory[0x1000] = 1
    // A device that has just appeared is an arrival and nothing more.
    let arrival = platform.run("\\_GPE._L08").changes
    XCTAssertEqual(arrival.compactMap(added), [dock, keyboard])
    XCTAssertFalse(arrival.contains(.notified(path: keyboard, value: 1)))
    XCTAssertEqual(platform.inventory.node(at: keyboard)?.parentPath, dock)
    // With the dock known, the keyboard alone is looked at.
    host.memory[0x1001] = 0xe0
    let moved = platform.run("\\_GPE._L08").changes
    XCTAssertEqual(moved.count, 2)
    XCTAssertEqual(moved.last, .notified(path: keyboard, value: 1))
    XCTAssertEqual(
      platform.inventory.node(at: keyboard)?.resources,
      [.memory(base: 0xe000_0000, length: 0x1000)])
  }

  func testOtherNotificationsGoToTheDevicesDriver() throws {
    let (platform, _) = try machine(docked: true)
    XCTAssertEqual(
      platform.run("\\_GPE._L03").changes,
      [.notified(path: fixed, value: 0x80), .wake(path: fixed)])
  }

  func testNotificationsThatWereLostMeanEverythingIsLookedAt() throws {
    let (platform, host) = try machine(docked: false)
    host.memory[0x1000] = 1
    // The handler floods; what it said about any one device is unknown, so
    // the arrival it did not mention is still found.
    let flooded = platform.run("\\_GPE._L05")
    XCTAssertNil(flooded.error)
    XCTAssertEqual(flooded.changes.compactMap(added), [dock, keyboard])
    XCTAssertEqual(platform.inventory.nodes.count, 4)
  }

  func testAHandlerThatFailsIsStillFollowed() throws {
    let (platform, host) = try machine(docked: false)
    host.memory[0x1000] = 1
    let outcome = platform.run("\\_GPE._L06")
    XCTAssertEqual(outcome.error, .undefined("NOPE"))
    XCTAssertEqual(outcome.changes.compactMap(added), [dock, keyboard])
  }

  /// Firmware that describes a dock only once it is attached: the handler
  /// loads the table and asks for a look at the bus.
  func testDevicesOfATableLoadedByAnEventAreFound() throws {
    let extra = AML.table(
      [
        AML.scope(
          "\\_SB_.PCI0",
          [AML.device("LATE", [AML.name("_HID", AML.string("ACME0100"))])])
      ], signature: "SSDT")
    let main = AML.table([
      AML.name("BLOB", AML.buffer(extra)),
      AML.scope("\\_SB_", [AML.device("PCI0", [AML.name("_HID", AML.eisa("PNP0A08"))])]),
      AML.scope(
        "\\_GPE",
        [AML.method("_L07", [AML.load("\\BLOB", AML.local(0)), AML.notify("\\_SB_.PCI0", 0)])]),
    ])
    let platform = try ACPIPlatform.make(definitionBlocks: [main]).get()
    XCTAssertEqual(platform.inventory.nodes.map(\.path), ["\\_SB_.PCI0"])
    let outcome = platform.run("\\_GPE._L07")
    XCTAssertNil(outcome.error)
    XCTAssertEqual(outcome.changes.compactMap(added), ["\\_SB_.PCI0.LATE"])
    XCTAssertEqual(platform.inventory.node(at: "\\_SB_.PCI0.LATE")?.parentPath, "\\_SB_.PCI0")
  }

  func testAnArrivalIsDescribedOnlyToTheRecordThatStandsForIt() throws {
    let (platform, host) = try machine(docked: false)
    host.memory[0x1000] = 1
    let node = try XCTUnwrap(
      platform.run("\\_GPE._E01").changes.compactMap { change -> PlatformNode? in
        if case .added(let node) = change, node.path == keyboard { return node }
        return nil
      }.first)
    func stable(_ path: [UInt8]) -> StableNodeID? {
      var high: UInt64 = 0xcbf2_9ce4_8422_2325
      var low: UInt64 = 0x9e37_79b9_7f4a_7c15
      for byte in path {
        high = (high ^ UInt64(byte)) &* 0x100_0000_01b3
        low = (low &+ UInt64(byte)) &* 0xff51_afd7_ed55_8ccd
      }
      return StableNodeID(high: high, low: low)
    }
    let own = try XCTUnwrap(stable(node.busPath))
    let other = try XCTUnwrap(stable(Array(dock.utf8)))
    let fits = PlatformRegistryRecord(id: 9, stable: own, memory: [(0xd000_0000, 0x1000)])
    XCTAssertEqual(
      try node.description(for: fits, stableIdentity: stable).get().properties["acpi.hid"],
      .string("ACME0001"))
    let beyond = PlatformRegistryRecord(id: 9, stable: own, memory: [(0xd000_0000, 0x2000)])
    XCTAssertEqual(
      node.description(for: beyond, stableIdentity: stable).failure,
      .memory(base: 0xd000_0000, length: 0x2000))
    let elsewhere = PlatformRegistryRecord(id: 9, stable: other)
    XCTAssertEqual(node.description(for: elsewhere, stableIdentity: stable).failure, .otherDevice)
  }

  /// One device arriving costs the same in a machine of 400 devices and in
  /// one of 3,200: the work is counted in what firmware is asked.
  func testFollowingAnArrivalCostsTheSameHoweverLargeTheMachine() throws {
    func measure(_ count: Int) throws -> (reads: Int, time: Duration) {
      var devices: [AML.Code] = []
      var units: [(String?, Int)] = []
      for index in 0..<count {
        let tail = String(String(index + 0x1000, radix: 16).uppercased().suffix(3))
        units.append(("S" + tail, 8))
        devices.append(
          AML.device(
            "D" + tail,
            [
              AML.name("_HID", AML.string("ACME\(1000 + index % 50)")),
              AML.name("_UID", AML.integer(UInt64(index))),
              AML.method("_STA", [AML.return(AML.call("\\S" + tail))]),
            ]))
      }
      let last = "D" + String(String(count - 1 + 0x1000, radix: 16).uppercased().suffix(3))
      let table = AML.table([
        AML.region("STAT", space: 0, base: 0x10_0000, length: UInt64(count)),
        AML.field("STAT", flags: 0x01, units),
        AML.scope("\\_SB_", devices),
        AML.scope("\\_GPE", [AML.method("_E01", [AML.notify("\\_SB_." + last, 1)])]),
      ])
      let host = CountingHost()
      for index in 0..<count - 1 { host.memory[0x10_0000 + UInt64(index)] = 0x0f }
      let platform = try ACPIPlatform.make(definitionBlocks: [table], host: host).get()
      XCTAssertEqual(platform.inventory.nodes.count, count - 1)
      var reads = 0
      var best = Duration.seconds(1000)
      for _ in 0..<20 {
        host.memory[0x10_0000 + UInt64(count - 1)] = 0x0f
        host.reads = 0
        var changes = 0
        best = min(best, ContinuousClock().measure { changes = platform.run("\\_GPE._E01").changes.count })
        reads = host.reads
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(platform.inventory.nodes.count, count)
        host.memory[0x10_0000 + UInt64(count - 1)] = 0
        XCTAssertEqual(platform.run("\\_GPE._E01").changes, [.removed(path: "\\_SB_." + last)])
      }
      return (reads, best)
    }
    let small = try measure(400)
    let large = try measure(3200)
    print(
      "following one arrival: \(large.time) among 3200 devices (\(large.reads) firmware reads), \(small.time) among 400 (\(small.reads))"
    )
    XCTAssertEqual(large.reads, small.reads)
    XCTAssertLessThanOrEqual(large.reads, 2)
    // The bookkeeping around those reads does not walk the siblings either:
    // eight times the devices is nowhere near eight times the time.
    XCTAssertLessThan(large.time, small.time * 3)
  }
}
