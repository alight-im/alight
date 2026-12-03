import KCore
import TarwinPower
import TarwinPowerFirmware
import XCTest

private func tree(_ properties: [(String, TreeNode.Value)], children: Int = 1) -> TreeBlob {
  flatten(
    TreeNode(
      "", [("compatible", .text("vendor,board"))] + properties,
      (0..<children).map { TreeNode("node@\($0)", [("reg", .cells([UInt32($0)]))]) }))
}

private func fadt(profile: UInt8, length: Int = 276, spare: Int = 0) -> TreeBlob {
  var bytes = [UInt8](repeating: 0, count: length)
  bytes.replaceSubrange(0..<4, with: Array("FACP".utf8))
  for index in 0..<4 { bytes[4 + index] = UInt8(truncatingIfNeeded: length >> (8 * index)) }
  bytes[8] = 6
  if length > 45 { bytes[45] = profile }
  if length > 9 {
    bytes[9] = 0
    bytes[9] = 0 &- bytes.reduce(0, &+)
  }
  return TreeBlob(bytes: bytes + [UInt8](repeating: 0xff, count: spare))
}

final class MachineFormTests: XCTestCase {
  func testEveryChassisOfTheSpecificationIsRead() throws {
    let stated: [(String, MachineForm)] = [
      ("desktop", .desktop), ("laptop", .laptop), ("convertible", .convertible),
      ("server", .server), ("tablet", .tablet), ("handset", .handset), ("watch", .watch),
      ("embedded", .embedded),
    ]
    var seen: Set<UInt8> = []
    for (text, form) in stated {
      let read = try deviceTreeMachineForm(tree([("chassis-type", .text(text))])).get()
      XCTAssertEqual(read, form, text)
      seen.insert(read.rawValue)
    }
    XCTAssertEqual(seen.count, stated.count)
  }

  func testATreeThatSaysNothingIsUnspecified() {
    XCTAssertEqual(deviceTreeMachineForm(tree([])), .success(.unspecified))
    XCTAssertEqual(deviceTreeMachineForm(tree([], children: 0)), .success(.unspecified))
  }

  func testAChassisOfAChildNodeIsNotTheMachines() {
    let blob = flatten(
      TreeNode("", [], [TreeNode("panel", [("chassis-type", .text("handset"))])]))
    XCTAssertEqual(deviceTreeMachineForm(blob), .success(.unspecified))
  }

  func testAChassisThatCannotBeReadIsRefused() {
    XCTAssertEqual(
      deviceTreeMachineForm(tree([("chassis-type", .text("blimp"))])), .failure(.unknownForm))
    XCTAssertEqual(
      deviceTreeMachineForm(tree([("chassis-type", .texts(["tablet", "laptop"]))])),
      .failure(.malformed))
    XCTAssertEqual(
      deviceTreeMachineForm(tree([("chassis-type", .bytes(Array("tablet".utf8)))])),
      .failure(.malformed))
    XCTAssertEqual(
      deviceTreeMachineForm(tree([("chassis-type", .empty)])), .failure(.malformed))
    XCTAssertEqual(
      deviceTreeMachineForm(
        tree([("chassis-type", .text("tablet")), ("chassis-type", .text("tablet"))])),
      .failure(.malformed))
    XCTAssertEqual(deviceTreeMachineForm(TreeBlob(bytes: [1, 2, 3])), .failure(.malformed))
  }

  func testTheFixedTablesProfileIsRead() {
    XCTAssertEqual(fixedAcpiMachineForm(fadt(profile: 0)), .success(.unspecified))
    XCTAssertEqual(fixedAcpiMachineForm(fadt(profile: 1)), .success(.desktop))
    XCTAssertEqual(fixedAcpiMachineForm(fadt(profile: 2)), .success(.laptop))
    XCTAssertEqual(fixedAcpiMachineForm(fadt(profile: 3)), .success(.desktop))
    for server: UInt8 in [4, 5, 7] {
      XCTAssertEqual(fixedAcpiMachineForm(fadt(profile: server)), .success(.server))
    }
    XCTAssertEqual(fixedAcpiMachineForm(fadt(profile: 6)), .success(.embedded))
    XCTAssertEqual(fixedAcpiMachineForm(fadt(profile: 8)), .success(.tablet))
    // An ACPI 1.0 table is shorter and still holds the field; bytes after
    // the table's stated length are not part of it.
    XCTAssertEqual(fixedAcpiMachineForm(fadt(profile: 2, length: 116, spare: 40)), .success(.laptop))
  }

  func testAFixedTableThatCannotBeTrustedIsRefused() {
    XCTAssertEqual(fixedAcpiMachineForm(fadt(profile: 9)), .failure(.unknownForm))
    var damaged = fadt(profile: 2)
    damaged.bytes[100] ^= 1
    XCTAssertEqual(fixedAcpiMachineForm(damaged), .failure(.malformed))
    var renamed = fadt(profile: 2)
    renamed.bytes[0] = UInt8(ascii: "X")
    XCTAssertEqual(fixedAcpiMachineForm(renamed), .failure(.malformed))
    var cut = fadt(profile: 2)
    cut.bytes.removeLast(8)
    XCTAssertEqual(fixedAcpiMachineForm(cut), .failure(.malformed))
    XCTAssertEqual(fixedAcpiMachineForm(fadt(profile: 2, length: 44)), .failure(.malformed))
    XCTAssertEqual(fixedAcpiMachineForm(TreeBlob(bytes: [])), .failure(.malformed))
  }

  /// §26.1 and §26.4 rule 3 from the description: connected standby is
  /// admitted on the machines the firmware calls mobile, and a handheld
  /// with no skin zone is treated as overheating where a desktop is not.
  func testTheFormDecidesConnectedStandbyAndSkinTemperature() throws {
    func standby(_ form: MachineForm) -> SleepAdmission {
      let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
      gate.initialize(to: WakeGate())
      defer {
        gate.deinitialize(count: 1)
        gate.deallocate()
      }
      var scratch = [Int](repeating: 0, count: suspendScratchCount(nodes: 1, edges: 0)!)
      var order = [Int](repeating: 0, count: 1)
      var alarmSlots = [WakeAlarmSlot](repeating: WakeAlarmSlot(), count: 2)
      var lockSlots = [WakeLockSlot](repeating: WakeLockSlot(), count: 2)
      var buckets = [Int](repeating: -1, count: 2)
      return scratch.withUnsafeMutableBufferPointer { scratch in
        order.withUnsafeMutableBufferPointer { order in
          alarmSlots.withUnsafeMutableBufferPointer { alarmSlots in
            lockSlots.withUnsafeMutableBufferPointer { lockSlots in
              buckets.withUnsafeMutableBufferPointer { buckets in
                var sleep = SystemSleep(
                  nodes: 1, dependencies: UnsafeBufferPointer(start: nil, count: 0),
                  scratch: scratch, order: order, gate: UnsafePointer(gate), form: form)!
                var alarms = WakeAlarms(slots: alarmSlots)!
                var locks = WakeLocks(slots: lockSlots, deviceBuckets: buckets)!
                let maintenance = alarms.schedulePeriodic(
                  process: 1, port: 2, key: 3, deadline: 100, tolerance: 0, period: 100)
                return sleep.admit(
                  .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none,
                  timerSleepAdmission: .admissible, maintenanceWake: maintenance, now: 0,
                  expired: { _ in })
              }
            }
          }
        }
      }
    }
    func offered(_ form: MachineForm) -> Bool {
      if case .admitted = standby(form) { return true }
      return false
    }
    let phone = try deviceTreeMachineForm(tree([("chassis-type", .text("handset"))])).get()
    let tower = try deviceTreeMachineForm(tree([("chassis-type", .text("desktop"))])).get()
    let notebook = try fixedAcpiMachineForm(fadt(profile: 2)).get()
    let rack = try fixedAcpiMachineForm(fadt(profile: 4)).get()
    XCTAssertTrue(offered(phone))
    XCTAssertTrue(offered(notebook))
    XCTAssertEqual(standby(tower), .unsupported)
    XCTAssertEqual(standby(rack), .unsupported)
    XCTAssertEqual(standby(.unspecified), .unsupported)
    XCTAssertTrue(phone.isHandheld)
    XCTAssertFalse(notebook.isHandheld)
    XCTAssertFalse(tower.isHandheld)
  }

  /// The devicetree read ends with the root's properties: it costs the same
  /// on a tree a thousand times larger.
  func testReadingTheFormDoesNotGrowWithTheTree() {
    func cost(_ children: Int) -> Double {
      let blob = tree([("chassis-type", .text("tablet"))], children: children)
      let rounds = 20_000
      var read = 0
      let clock = ContinuousClock()
      let took = clock.measure {
        for _ in 0..<rounds where deviceTreeMachineForm(blob) == .success(.tablet) { read += 1 }
      }
      XCTAssertEqual(read, rounds)
      let (seconds, attoseconds) = took.components
      return (Double(seconds) * 1e9 + Double(attoseconds) / 1e9) / Double(rounds)
    }
    _ = cost(16)
    let small = cost(16)
    let large = cost(16_000)
    print("machine form from a devicetree: \(small) ns with 16 nodes, \(large) ns with 16000")
    XCTAssertLessThan(large, small * 4 + 200)
  }
}
