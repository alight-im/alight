import FirmwareUpdateDevice
import UsbDfu
import UsbDfuSimulation
import XCTest

/// The cost of moving an image does not grow with the image.
final class ScaleTests: XCTestCase {
  /// Register and memory accesses of the host controller per block
  /// written, early in an image and late in a large one.
  func testWriteCostPerBlockStaysFlat() throws {
    var options = SimulatedDfuDevice.Options()
    options.startsInUpgradeMode = true
    options.manifestationTolerant = true
    options.capacity = 8 << 20
    let rig = try Rig(options)
    XCTAssertTrue(try rig.start())
    let image = pattern(4 << 20, seed: 1)
    try rig.call { $0.beginWrite(target: 0, bytes: UInt64(image.count), &$1) }.get()
    var at = 0
    var marks: [(blocks: Int, accesses: Int, turns: Int)] = []
    var turns = 0
    while rig.driver.phase == .writing || rig.driver.phase == .committing {
      if at < image.count,
        case .success(let taken) = rig.call({
          $0.write(Array(image[at..<min(image.count, at + 16384)]), &$1)
        })
      {
        at += taken
      }
      try rig.turn()
      turns += 1
      if rig.device.blocksTaken % 512 == 0, marks.last?.blocks != rig.device.blocksTaken {
        marks.append((rig.device.blocksTaken, rig.bus.model.accesses, turns))
      }
      XCTAssertLessThan(turns, 200_000)
    }
    XCTAssertEqual(rig.driver.phase, .written(restarts: false))
    XCTAssertEqual(rig.device.images[0], image)
    XCTAssertGreaterThanOrEqual(marks.count, 8)
    let early = marks[2].accesses - marks[1].accesses
    let late = marks[marks.count - 1].accesses - marks[marks.count - 2].accesses
    let earlyTurns = marks[2].turns - marks[1].turns
    let lateTurns = marks[marks.count - 1].turns - marks[marks.count - 2].turns
    print("DFU write: \(late / 512) controller accesses and \(Double(lateTurns) / 512) turns a block")
    XCTAssertLessThanOrEqual(late * 10, early * 11)
    XCTAssertLessThanOrEqual(lateTurns * 10, earlyTurns * 11)
    rig.assertClean()
  }

  /// The time the driver itself spends on an image is linear in it.
  func testDriverTimeIsLinearInTheImage() throws {
    func seconds(_ bytes: Int) throws -> Double {
      var options = SimulatedDfuDevice.Options()
      options.startsInUpgradeMode = true
      options.manifestationTolerant = true
      options.capacity = 8 << 20
      let rig = try Rig(options)
      XCTAssertTrue(try rig.start())
      let image = pattern(bytes, seed: bytes)
      let clock = ContinuousClock()
      let began = clock.now
      XCTAssertEqual(try rig.write(image, piece: 16384, turns: 100_000), .written(restarts: false))
      let took = clock.now - began
      XCTAssertEqual(rig.device.images[0].count, bytes)
      return Double(took.components.seconds) + Double(took.components.attoseconds) * 1e-18
    }
    let small = try seconds(256 << 10)
    let large = try seconds(2 << 20)
    print("DFU write: \(Int(Double(2 << 20) / large / 1024)) KiB a second through the simulated bus")
    // Eight times the image in well under sixteen times the time.
    XCTAssertLessThan(large, small * 16 + 0.5)
  }

  func testReadCostPerBlockStaysFlat() throws {
    var options = SimulatedDfuDevice.Options()
    options.startsInUpgradeMode = true
    let image = pattern(2 << 20, seed: 3)
    let rig = try Rig(options, firmware: image)
    XCTAssertTrue(try rig.start())
    try rig.call { $0.beginRead(target: 0, &$1) }.get()
    var read = 0
    var marks: [(bytes: Int, accesses: Int)] = []
    var turns = 0
    while rig.driver.phase == .reading {
      if case .success(let bytes) = rig.call({ $0.read(atMost: 65536, &$1) }) { read += bytes.count }
      try rig.turn()
      turns += 1
      if read / (256 << 10) > marks.count { marks.append((read, rig.bus.model.accesses)) }
      XCTAssertLessThan(turns, 200_000)
    }
    while case .success(let bytes) = rig.call({ $0.read(atMost: 65536, &$1) }), !bytes.isEmpty {
      read += bytes.count
    }
    XCTAssertEqual(read, image.count)
    XCTAssertGreaterThanOrEqual(marks.count, 6)
    func cost(_ index: Int) -> Double {
      Double(marks[index].accesses - marks[index - 1].accesses)
        / Double(marks[index].bytes - marks[index - 1].bytes)
    }
    XCTAssertLessThanOrEqual(cost(marks.count - 1), cost(1) * 1.1)
    rig.assertClean()
  }
}
