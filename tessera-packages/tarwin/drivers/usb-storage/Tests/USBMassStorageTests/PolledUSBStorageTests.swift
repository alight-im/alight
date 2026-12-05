import PolledUSBStorage
import TarwinDeviceKit
import UsbSimulation
import XCTest

private final class PolledXHCIRegisters: PolledUSBStorageRegisters {
  let model: SimulatedXHCI
  init(model: SimulatedXHCI) { self.model = model }

  func load32(_ address: UInt64) -> UInt32 {
    UInt32((try? model.load(offset: address, width: .u32, ordering: .relaxed).get()) ?? 0)
  }

  func store32(_ address: UInt64, _ value: UInt32) {
    _ = model.store(offset: address, width: .u32, value: UInt64(value), ordering: .relaxed)
  }

  func stall(microseconds: UInt64) { model.wait(microseconds: microseconds) }
}

private final class PolledXHCIMemory: PolledUSBStorageMemory {
  let model: SimulatedXHCI
  let area: PolledUSBStorageWorkArea

  init(model: SimulatedXHCI, area: PolledUSBStorageWorkArea) {
    self.model = model
    self.area = area
  }

  private func cpu(_ bus: UInt64, _ count: Int) -> UnsafeMutableRawPointer? {
    guard bus >= area.bus, count >= 0 else { return nil }
    let offset = bus - area.bus
    guard offset <= area.bytes, UInt64(count) <= area.bytes - offset else { return nil }
    return area.base + Int(offset)
  }

  private func bytes(_ bus: UInt64, _ count: Int) -> [UInt8] {
    (try? model.read(bus, count: count).get()) ?? [UInt8](repeating: 0, count: count)
  }

  private func put(_ bus: UInt64, _ bytes: [UInt8]) {
    _ = model.write(bus, bytes)
    guard let cpu = cpu(bus, bytes.count) else { return }
    bytes.withUnsafeBytes { source in
      guard let base = source.baseAddress else { return }
      cpu.copyMemory(from: base, byteCount: source.count)
    }
  }

  func load8(_ bus: UInt64) -> UInt8 { bytes(bus, 1)[0] }

  func load32(_ bus: UInt64) -> UInt32 {
    bytes(bus, 4).enumerated().reduce(0) { $0 | UInt32($1.element) << UInt32($1.offset * 8) }
  }

  func load64(_ bus: UInt64) -> UInt64 {
    bytes(bus, 8).enumerated().reduce(0) { $0 | UInt64($1.element) << UInt64($1.offset * 8) }
  }

  func store8(_ bus: UInt64, _ value: UInt8) { put(bus, [value]) }

  func store32(_ bus: UInt64, _ value: UInt32) {
    put(bus, (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
  }

  func store64(_ bus: UInt64, _ value: UInt64) {
    put(bus, (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
  }

  func zero(_ bus: UInt64, count: Int) {
    put(bus, [UInt8](repeating: 0, count: count))
  }

  func publish(_ bus: UInt64, cpu: UnsafeRawBufferPointer) {
    guard let base = cpu.baseAddress, cpu.count != 0 else { return }
    _ = model.write(bus, Array(UnsafeRawBufferPointer(start: base, count: cpu.count)))
  }
}

final class PolledUSBStorageTests: XCTestCase {
  private typealias Machine = (
    model: SimulatedXHCI, device: SimulatedMassStorage, cpu: UnsafeMutableRawPointer,
    area: PolledUSBStorageWorkArea
  )

  private func machine(
    units: [SimulatedStorageUnit] = [.directAccess(blocks: 128)], attach: Bool = true,
    speed: UsbSpeed = .high, port: Int = 1, trainingFails: Bool = false
  ) throws -> Machine? {
    let model = SimulatedXHCI()
    let device = SimulatedMassStorage(units: units, speed: speed)
    if trainingFails { model.setTrainingFails(port: port, true) }
    if attach { model.attach(device, port: port) }
    let bytes = 30 * 4096
    let cpu = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4096)
    cpu.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    guard case .success(let bus) = model.allocate(bytes: bytes),
      let area = PolledUSBStorageWorkArea(base: cpu, bus: bus, bytes: UInt64(bytes))
    else {
      cpu.deallocate()
      XCTFail("the model did not provide a work area")
      return nil
    }
    return (model, device, cpu, area)
  }

  private func writer(
    for machine: Machine, firstBlock: UInt64 = 1, blockCount: UInt64 = 8
  ) -> PolledUSBMassStorage<PolledXHCIRegisters, PolledXHCIMemory>? {
    PolledUSBMassStorage(
      registers: PolledXHCIRegisters(model: machine.model),
      memory: PolledXHCIMemory(model: machine.model, area: machine.area),
      registerBase: 0, workArea: machine.area,
      partition: PolledUSBStoragePartition(firstBlock: firstBlock, blockCount: blockCount),
      limits: PolledUSBStorageLimits(
        commandMicroseconds: 1_000_000, resetMicroseconds: 500_000, spins: 8,
        pollMicroseconds: 50))
  }

  private func enumerates(machine: Machine) -> Bool {
    guard let writer = writer(for: machine) else { return false }
    return writer.blockBytes != 0
  }

  private func copy(_ bytes: [UInt8], into buffer: UnsafeMutableRawBufferPointer) {
    bytes.withUnsafeBytes { buffer.copyMemory(from: $0) }
  }

  func testPolledWriterWritesAndFlushesADirectRootPortDisk() throws {
    let machine = try XCTUnwrap(self.machine())
    defer { machine.cpu.deallocate() }
    guard var writer = writer(for: machine) else {
      XCTFail("the writer did not enumerate the disk")
      return
    }
    XCTAssertEqual(writer.blockBytes, UInt64(SimulatedMassStorage.blockBytes))
    XCTAssertEqual(writer.blockCount, 8)
    XCTAssertGreaterThanOrEqual(writer.transfer.count, 2 * SimulatedMassStorage.blockBytes)

    let written = (0..<(2 * SimulatedMassStorage.blockBytes)).map {
      UInt8(truncatingIfNeeded: $0 * 19 + 7)
    }
    copy(written, into: writer.transfer)
    let twoBlocksWritten = writer.write(block: 1, blocks: 2)
    let flushed = writer.flush()
    XCTAssertTrue(twoBlocksWritten)
    XCTAssertTrue(flushed)
    XCTAssertEqual(machine.device.mediumBytes(lba: 2, blocks: 2), written)
    XCTAssertEqual(machine.model.findings, [])
    XCTAssertEqual(machine.device.protocolErrors, [])
  }

  func testPolledWriterWritesThroughASuperSpeedRootPort() throws {
    let machine = try XCTUnwrap(self.machine(speed: .superSpeed, port: 3))
    defer { machine.cpu.deallocate() }
    guard var writer = writer(for: machine) else {
      XCTFail("the writer did not enumerate the SuperSpeed disk")
      return
    }
    copy([UInt8](repeating: 0x5a, count: 512), into: writer.transfer)
    XCTAssertTrue(writer.write(block: 0, blocks: 1))
    XCTAssertTrue(writer.flush())
    XCTAssertEqual(machine.device.mediumBytes(lba: 1, blocks: 1), [UInt8](repeating: 0x5a, count: 512))
    XCTAssertEqual(machine.model.findings, [])
    XCTAssertEqual(machine.device.protocolErrors, [])
  }

  func testPolledWriterCorrectsAFullSpeedControlEndpointAndWrites() throws {
    let machine = try XCTUnwrap(self.machine(speed: .full, port: 1))
    defer { machine.cpu.deallocate() }
    guard var writer = writer(for: machine) else {
      XCTFail("the writer did not enumerate the full-speed disk")
      return
    }
    copy([UInt8](repeating: 0xc3, count: 512), into: writer.transfer)
    XCTAssertTrue(writer.write(block: 0, blocks: 1))
    XCTAssertTrue(writer.flush())
    XCTAssertEqual(
      machine.device.mediumBytes(lba: 1, blocks: 1), [UInt8](repeating: 0xc3, count: 512))
    XCTAssertEqual(machine.model.findings, [])
    XCTAssertEqual(machine.device.protocolErrors, [])
  }

  func testPolledWriterBringsUpASuperSpeedLinkThatDidNotTrain() throws {
    let machine = try XCTUnwrap(
      self.machine(speed: .superSpeed, port: 3, trainingFails: true))
    defer { machine.cpu.deallocate() }
    XCTAssertTrue(enumerates(machine: machine))
    XCTAssertEqual(machine.model.findings, [])
    XCTAssertEqual(machine.device.protocolErrors, [])
  }

  func testPolledWriterRejectsWritesOutsideTheDumpPartition() throws {
    let machine = try XCTUnwrap(self.machine())
    defer { machine.cpu.deallocate() }
    guard var writer = writer(for: machine) else {
      XCTFail("the writer did not enumerate the disk")
      return
    }
    copy([UInt8](repeating: 0xa5, count: 512), into: writer.transfer)
    let overlappingEnd = writer.write(block: 7, blocks: 2)
    let outsidePartition = writer.write(block: 8, blocks: 1)
    let lastBlockWritten = writer.write(block: 7, blocks: 1)
    let flushed = writer.flush()
    XCTAssertFalse(overlappingEnd)
    XCTAssertFalse(outsidePartition)
    XCTAssertTrue(lastBlockWritten)
    XCTAssertTrue(flushed)
    XCTAssertEqual(machine.device.mediumBytes(lba: 8, blocks: 1), [UInt8](repeating: 0xa5, count: 512))
    XCTAssertEqual(machine.model.findings, [])
  }

  func testPolledWriterKeepsWritingAfterItsTransferRingsWrap() throws {
    let machine = try XCTUnwrap(self.machine(units: [.directAccess(blocks: 160)]))
    defer { machine.cpu.deallocate() }
    guard var writer = writer(for: machine, firstBlock: 0, blockCount: 150) else {
      XCTFail("the writer did not enumerate the disk")
      return
    }
    for index in 0..<130 {
      copy([UInt8](repeating: UInt8(index), count: 512), into: writer.transfer)
      XCTAssertTrue(writer.write(block: UInt64(index), blocks: 1), "write \(index)")
    }
    XCTAssertTrue(writer.flush())
    for index in [1, 64, 129] {
      XCTAssertEqual(
        machine.device.mediumBytes(lba: index, blocks: 1),
        [UInt8](repeating: UInt8(index), count: 512), "block \(index)")
    }
    XCTAssertEqual(machine.model.findings, [])
    XCTAssertEqual(machine.device.protocolErrors, [])
  }

  func testPolledWriterFailsBoundedWhenNoDeviceIsAttached() throws {
    let machine = try XCTUnwrap(self.machine(attach: false))
    defer { machine.cpu.deallocate() }
    XCTAssertFalse(enumerates(machine: machine))
  }

  func testPolledWriterSkipsUnitsThatAreNotWritableDisks() throws {
    let other = try XCTUnwrap(self.machine(units: [.otherDevice(5)]))
    defer { other.cpu.deallocate() }
    XCTAssertFalse(enumerates(machine: other))
    let optical = try XCTUnwrap(self.machine(units: [.optical(blocks: 64)]))
    defer { optical.cpu.deallocate() }
    XCTAssertFalse(enumerates(machine: optical))
  }
}
