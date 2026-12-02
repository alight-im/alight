import Foundation
import RealTimeClockDriver
import TarwinDeviceKit
import XCTest

/// Register-level faults QEMU's models never produce.
final class FaultTests: XCTestCase {
  /// A CMOS register file with a scripted update-in-progress window.
  final class Chip: PortIoBackend, @unchecked Sendable {
    var cells = [UInt8](repeating: 0, count: 128)
    var index = 0
    /// Reads of register A that still report an update in progress.
    var busyReads = 0
    /// Called after every completed register read, to model a tick mid-snapshot.
    var afterRead: ((Chip) -> Void)?
    var removed = false

    init(seconds: UInt8 = 0x09, century: UInt8 = 0x20) {
      cells[0x00] = seconds
      cells[0x02] = 0x08
      cells[0x04] = 0x07
      cells[0x07] = 0x06
      cells[0x08] = 0x05
      cells[0x09] = 0x30
      cells[0x0a] = 0x26
      cells[0x0b] = 0x02
      cells[0x0d] = 0x80
      cells[0x32] = century
    }
    func load8(port: UInt16) -> Result<UInt8, DriverError> {
      if removed { return .failure(.deviceRemoved) }
      var value = cells[index]
      if index == 0x0a, busyReads > 0 {
        busyReads -= 1
        value |= 0x80
      }
      afterRead?(self)
      return .success(value)
    }
    func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
      if removed { return .failure(.deviceRemoved) }
      if port == 0x70 { index = Int(value & 0x7f) } else { cells[index] = value }
      return .success(())
    }
  }
  private func clock(_ chip: Chip) throws -> MC146818Clock {
    try XCTUnwrap(MC146818Clock(ports: chip, indexPort: 0x70, dataPort: 0x71, centuryRegister: 0x32))
  }
  private let start: Int64 = 1_904_281_689

  func testReadWaitsOutAnUpdate() throws {
    let chip = Chip()
    var running = try clock(chip)
    chip.busyReads = 500
    XCTAssertEqual(try running.now().get().seconds, start)
    XCTAssertEqual(chip.busyReads, 0)
  }

  func testAChipThatNeverFinishesUpdatingIsReportedNotWaitedOnForever() throws {
    let chip = Chip()
    var running = try clock(chip)
    chip.busyReads = .max
    XCTAssertEqual(running.now(), .failure(.deviceNotResponding))
  }

  func testASnapshotTornByATickIsNeverReturned() throws {
    let chip = Chip(seconds: 0x59)
    var running = try clock(chip)
    var reads = 0
    chip.afterRead = { chip in
      reads += 1
      // The second rolls over into the next minute midway through the first
      // snapshot: after the seconds were read, before the minutes are.
      if reads == 4 {
        chip.cells[0x00] = 0x00
        chip.cells[0x02] = 0x09
      }
    }
    let minute = try XCTUnwrap(
      CivilTime(year: 2030, month: 5, day: 6, hour: 7, minute: 9, second: 0))
    XCTAssertEqual(try running.now().get().seconds, minute.unixSeconds)
  }

  func testLostPowerAndImpossibleContentsAreHardwareErrors() throws {
    for damage in [(0x0d, 0x00), (0x00, 0x7a), (0x08, 0x13), (0x07, 0x31 + 1), (0x32, 0x18), (0x04, 0x24)]
      as [(Int, UInt8)]
    {
      let chip = Chip()
      var running = try clock(chip)
      chip.cells[damage.0] = damage.1
      guard case .failure(.hardware) = running.now() else {
        return XCTFail("register \(damage.0) = \(damage.1) was read as a time")
      }
      // Nothing can be armed against a clock whose time cannot be trusted.
      guard case .failure(.hardware) = running.setAlarm(atSeconds: start + 60) else {
        return XCTFail("an alarm was armed on a clock with no valid time")
      }
    }
  }

  func testRemovalSurfacesFromEveryOperation() throws {
    let chip = Chip()
    var running = try clock(chip)
    chip.removed = true
    XCTAssertEqual(running.now(), .failure(.deviceRemoved))
    XCTAssertEqual(running.cancelAlarm().mapError { $0 }.map { true }, .failure(.deviceRemoved))
    XCTAssertEqual(running.serviceInterrupt(), .failure(.deviceRemoved))
    XCTAssertNil(MC146818Clock(ports: chip, indexPort: 0x70, dataPort: 0x71, centuryRegister: nil))
  }

  func testACenturyIndexInsideTheClockRegistersIsRefused() {
    for index in [0, 9, 13, 128, 255] as [UInt8] {
      XCTAssertNil(
        MC146818Clock(ports: Chip(), indexPort: 0x70, dataPort: 0x71, centuryRegister: index))
    }
  }

  /// A register block whose identification bytes are supplied by the test.
  struct Block: MmioRegisterBackend {
    let identity: [UInt8]
    let byteCount: UInt64 = 0x1000
    func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering) -> Result<
      UInt64, DriverError
    > {
      offset >= 0xfe0 ? .success(UInt64(identity[Int(offset - 0xfe0) / 4])) : .success(0)
    }
    func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering)
      -> Result<Void, DriverError>
    { .success(()) }
  }

  func testOnlyAPL031IsAccepted() {
    let genuine: [UInt8] = [0x31, 0x10, 0x14, 0x00, 0x0d, 0xf0, 0x05, 0xb1]
    XCTAssertNotNil(PL031Clock(backend: Block(identity: genuine)))
    // A PL011 UART, a PL061 GPIO block, another designer, a non-PrimeCell.
    for (index, value) in [(0, 0x11), (0, 0x61), (1, 0x11), (2, 0x15), (7, 0xb0)] as [(Int, UInt8)] {
      var other = genuine
      other[index] = value
      XCTAssertNil(PL031Clock(backend: Block(identity: other)), "identity \(other)")
    }
  }
}
