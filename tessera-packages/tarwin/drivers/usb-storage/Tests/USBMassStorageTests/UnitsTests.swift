@testable import USBMassStorage
import TarwinDeviceKit
import UsbHost
import UsbSimulation
import XCTest

/// Logical-unit scanning through the real xHCI core: a multi-LUN Bulk-Only
/// device, and the generic scan over per-unit UAS transports.
final class UnitsTests: XCTestCase {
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
      .directAccess(blocks: 64), .absent, .otherDevice(5), .refusing, .directAccess(blocks: 32),
    ])
    let interface = try BulkInterface(configuration: info.configurationBytes, number: 0)
    let scan = try USBMassStorageUnits(
      pipes: XHCIStoragePipes(controller: controller, device: info), interface: interface)
    XCTAssertEqual(scan.maximumLUN, 4)
    XCTAssertEqual(
      scan.units, [.directAccess, .absent, .other(5), .absent, .directAccess])
    XCTAssertEqual(scan.directAccessLUNs, [0, 4])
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
      .directAccess(blocks: 64), .absent, .otherDevice(5), .refusing, .directAccess(blocks: 32),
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

  func testScanOverUASTransports() throws {
    let model = SimulatedXHCI()
    let device = SimulatedUASStorage(speed: .superSpeed, maximumLUN: 2)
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
    let scan = try USBMassStorageUnits.scan(maximumLUN: 2) { lun in
      try XHCIUASTransport(
        controller: controller, device: info, interfaceNumber: 0, lun: lun, delay: model)
    }
    XCTAssertEqual(scan.units, [.directAccess, .absent, .absent])
    XCTAssertEqual(scan.directAccessLUNs, [0])
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }
}
