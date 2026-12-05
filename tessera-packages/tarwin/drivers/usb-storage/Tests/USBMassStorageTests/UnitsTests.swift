@testable import USBMassStorage
import TarwinDeviceKit
import UsbHost
import UsbSimulation
import XCTest

/// Logical-unit scanning through the real xHCI core: a multi-LUN Bulk-Only
/// device, and REPORT LUNS discovery over shared UAS logical-unit channels.
final class UnitsTests: XCTestCase {
  /// A transport that answers only REPORT LUNS, for the list parser's
  /// hostile-input cases.
  private struct ReportAnswer: SCSICommandTransport {
    let answer: [UInt8]
    var transferLimit: Int { 2048 }
    var automaticSense: [UInt8]? { nil }
    mutating func run(_ cdb: [UInt8], _ transfer: Transfer) throws -> [UInt8] {
      guard cdb[0] == 0xa0 else { throw StorageError.unsupported }
      return answer
    }
  }

  private func reportAnswer(_ units: [UInt8]) -> [UInt8] {
    var answer = [UInt8](repeating: 0, count: 8)
    let length = units.count * 8
    for index in 0..<4 { answer[index] = UInt8(truncatingIfNeeded: length >> ((3 - index) * 8)) }
    for unit in units { answer += [0, unit, 0, 0, 0, 0, 0, 0] }
    return answer
  }

  private func machine(
    units: [SimulatedStorageUnit]
  ) throws -> (
    model: SimulatedXHCI, controller: XHCIController, device: SimulatedMassStorage,
    info: UsbDeviceInfo
  ) {
    let model = SimulatedXHCI()
    let device = SimulatedMassStorage(units: units)
    model.attach(device, port: 1)
    let controller = try XHCIController(registers: model, memory: model, delay: model)
    var found: UsbDeviceInfo?
    for _ in 0..<64 where found == nil {
      for event in try controller.service().get().events {
        if case .attached(let info) = event { found = info }
      }
      model.advance(microseconds: 1000)
    }
    return (model, controller, device, try XCTUnwrap(found))
  }

  func testScanReportsEveryUnitKind() throws {
    let (model, controller, device, info) = try machine(units: [
      .directAccess(blocks: 64), .absent, .otherDevice(1), .refusing, .directAccess(blocks: 32),
    ])
    let interface = try BulkInterface(configuration: info.configurationBytes, number: 0)
    let scan = try USBMassStorageUnits(
      pipes: XHCIStoragePipes(controller: controller, device: info), interface: interface)
    XCTAssertEqual(scan.maximumLUN, 4)
    XCTAssertEqual(
      scan.units, [.directAccess, .absent, .other(1), .absent, .directAccess])
    XCTAssertEqual(scan.directAccessLUNs, [0, 4])
    XCTAssertEqual(scan.diskLUNs, [0, 4])
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testSingleLUNDeviceScansAsOneDisk() throws {
    let (_, controller, _, info) = try machine(units: [.directAccess(blocks: 128)])
    let interface = try BulkInterface(configuration: info.configurationBytes, number: 0)
    let scan = try USBMassStorageUnits(
      pipes: XHCIStoragePipes(controller: controller, device: info), interface: interface)
    XCTAssertEqual(scan.maximumLUN, 0)
    XCTAssertEqual(scan.units, [.directAccess])
  }

  func testUnitsHaveTheirOwnMedia() throws {
    let (model, controller, device, info) = try machine(units: [
      .directAccess(blocks: 64), .absent, .otherDevice(1), .refusing, .directAccess(blocks: 32),
    ])
    let interface = try BulkInterface(configuration: info.configurationBytes, number: 0)
    let pipes = XHCIStoragePipes(controller: controller, device: info)
    let scan = try USBMassStorageUnits(pipes: pipes, interface: interface)
    XCTAssertEqual(scan.directAccessLUNs, [0, 4])
    var disk0 = try USBDisk(pipes: pipes, interface: interface, lun: scan.directAccessLUNs[0])
    var disk4 = try USBDisk(pipes: pipes, interface: interface, lun: scan.directAccessLUNs[1])
    XCTAssertEqual(disk0.blocks, 64)
    XCTAssertEqual(disk4.blocks, 32)

    let pattern = (0..<SimulatedMassStorage.blockBytes).map { UInt8(truncatingIfNeeded: $0 * 13 + 7) }
    try disk0.write(lba: 2, blocks: 1, data: pattern)
    XCTAssertEqual(try disk0.read(lba: 2, blocks: 1), pattern)
    // The other unit's medium at the same address is untouched.
    XCTAssertEqual(
      try disk4.read(lba: 2, blocks: 1),
      [UInt8](repeating: 0, count: SimulatedMassStorage.blockBytes))
    // And the smaller unit cannot reach beyond its own geometry.
    XCTAssertThrowsError(try disk4.write(lba: 40, blocks: 1, data: pattern))
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testOpticalUnitIsAServedReadOnlyDisk() throws {
    let (model, controller, device, info) = try machine(units: [
      .directAccess(blocks: 64), .optical(blocks: 24),
    ])
    let interface = try BulkInterface(configuration: info.configurationBytes, number: 0)
    let pipes = XHCIStoragePipes(controller: controller, device: info)
    let scan = try USBMassStorageUnits(pipes: pipes, interface: interface)
    XCTAssertEqual(scan.units, [.directAccess, .optical])
    XCTAssertEqual(scan.directAccessLUNs, [0])
    XCTAssertEqual(scan.diskLUNs, [0, 1])

    var disc = try USBDisk(pipes: pipes, interface: interface, lun: 1)
    XCTAssertEqual(disc.blocks, 24)
    XCTAssertEqual(disc.blockBytes, 2048)
    XCTAssertTrue(disc.readOnly)
    // The medium reads as its geometry states: the pressed bytes of blocks
    // 3 and 4, one 2048-byte block after the other.
    let expected = (0..<4096).map {
      UInt8(truncatingIfNeeded: (3 * 2048 + $0) ^ ((3 * 2048 + $0) >> 8))
    }
    XCTAssertEqual(try disc.read(lba: 3, blocks: 2), expected)
    // Writes never reach the bus: the refusal is the driver's own, and the
    // discard probe never ran on an optical unit either.
    XCTAssertThrowsError(
      try disc.write(lba: 3, blocks: 1, data: [UInt8](repeating: 0, count: 2048))
    ) { error in XCTAssertEqual(error as? StorageError, .readOnly) }
    XCTAssertThrowsError(try disc.discard(lba: 3, blocks: 1))
    // Flushing a read-only disc is a no-op: no command reaches the bus.
    try disc.flush()
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testScanOverUASReportedLogicalUnits() throws {
    let model = SimulatedXHCI()
    let device = SimulatedUASStorage(speed: .superSpeed, maximumLUN: 2, servedLUNs: [0, 2])
    model.attach(device, port: 3)
    let controller = try XHCIController(registers: model, memory: model, delay: model)
    var found: UsbDeviceInfo?
    for _ in 0..<64 where found == nil {
      for event in try controller.service().get().events {
        if case .attached(let info) = event { found = info }
      }
      model.advance(microseconds: 1000)
    }
    let info = try XCTUnwrap(found)
    let transport = try XHCIUASTransport(
      controller: controller, device: info, interfaceNumber: 0, delay: model)
    let scan = try USBMassStorageUnits(xhciUAS: transport)
    XCTAssertEqual(scan.units, [.directAccess, .absent, .directAccess])
    XCTAssertEqual(scan.directAccessLUNs, [0, 2])
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testReportLUNsAcceptsSparseUniqueUnits() throws {
    var transport: any SCSICommandTransport = ReportAnswer(answer: reportAnswer([0, 2, 255]))
    XCTAssertEqual(try USBMassStorageUnits.reportLUNs(&transport), [0, 2, 255])
  }

  func testReportLUNsRejectsListsThatCannotBeScannedSafely() throws {
    var duplicate: any SCSICommandTransport = ReportAnswer(answer: reportAnswer([0, 0]))
    XCTAssertThrowsError(try USBMassStorageUnits.reportLUNs(&duplicate)) {
      XCTAssertEqual($0 as? StorageError, .malformed)
    }

    var truncated = reportAnswer([0, 2])
    truncated.removeLast()
    var partial: any SCSICommandTransport = ReportAnswer(answer: truncated)
    XCTAssertThrowsError(try USBMassStorageUnits.reportLUNs(&partial)) {
      XCTAssertEqual($0 as? StorageError, .malformed)
    }
  }
}
