@testable import USBMassStorage
import UsbHost
import UsbSimulation
import XCTest

/// A Bulk-Only SCSI disk behind the simulated xHCI controller. The model
/// checks the transport's phases itself and keeps the medium in memory.
private final class SimulatedMassStorage: SimulatedUsbDevice {
  static let blockBytes = 512
  private var medium: [UInt8]
  private var phase: Phase = .idle
  private enum Phase {
    case idle
    case inputData(tag: UInt32, bytes: [UInt8], transferBytes: Int)
    case outputData(tag: UInt32, cdb: [UInt8], bytes: [UInt8], transferBytes: Int)
    case status(tag: UInt32, status: UInt8, residue: Int)
  }

  init(blocks: Int = 128) {
    medium = [UInt8](repeating: 0, count: blocks * Self.blockBytes)
    super.init(
      speed: .high,
      configurations: [
        SimulatedConfiguration(interfaces: [
          SimulatedInterface(
            number: 0, classCode: 8, subclass: 6, interfaceProtocol: 0x50,
            endpoints: [
              SimulatedEndpoint(address: 0x81, attributes: 2, maxPacket: 512, interval: 0),
              SimulatedEndpoint(address: 0x02, attributes: 2, maxPacket: 512, interval: 0),
            ])
        ])
      ])
  }

  override func reset() {
    super.reset()
    phase = .idle
  }

  override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    guard setup.index == 0 else {
      noteProtocolError("a mass-storage request to another interface")
      return .stall
    }
    switch (setup.requestType, setup.request) {
    case (0xa1, 0xfe):
      guard setup.length == 1 else {
        noteProtocolError("GET MAX LUN with length \(setup.length)")
        return .stall
      }
      return .data([0])
    case (0x21, 0xff):
      guard setup.length == 0, data.isEmpty else {
        noteProtocolError("a bulk-only reset with a data stage")
        return .stall
      }
      phase = .idle
      return .ack
    default: return nil
    }
  }

  private func little(_ value: UInt32) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
  }
  private func big(_ bytes: ArraySlice<UInt8>) -> Int {
    bytes.reduce(0) { $0 << 8 | Int($1) }
  }
  private func statusBytes(tag: UInt32, status: UInt8, residue: Int) -> [UInt8] {
    [0x55, 0x53, 0x42, 0x53] + little(tag) + little(UInt32(residue)) + [status]
  }

  private func command(_ cdb: [UInt8], inputLength: Int) -> (bytes: [UInt8], status: UInt8) {
    switch cdb[0] {
    case 0x12:  // INQUIRY
      if cdb[1] & 1 != 0 {
        switch cdb[2] {
        case 0:
          return (Array([0, 0, 0, 2, 0xb0, 0xb2].prefix(inputLength)), 0)
        case 0xb0:
          var page = [UInt8](repeating: 0, count: 28)
          page[1] = 0xb0
          page[3] = 24
          page[23] = 64
          page[27] = 1
          return (Array(page.prefix(inputLength)), 0)
        case 0xb2:
          return (Array([0, 0xb2, 0, 4, 0, 0x80, 0, 0].prefix(inputLength)), 0)
        default:
          return ([], 1)
        }
      }
      var answer = [UInt8](repeating: 0, count: 36)
      answer[2] = 5
      answer[3] = 2
      answer[4] = 31
      answer.replaceSubrange(8..<16, with: Array("TARWIN  ".utf8))
      answer.replaceSubrange(16..<32, with: Array("XHCI DISK       ".utf8))
      return (Array(answer.prefix(inputLength)), 0)
    case 0x03:  // REQUEST SENSE: no sense data outstanding.
      var sense = [UInt8](repeating: 0, count: 18)
      sense[0] = 0x70
      sense[7] = 10
      return (Array(sense.prefix(inputLength)), 0)
    case 0x1a:  // MODE SENSE(6), all pages, DBD: header only in four bytes.
      return (Array([3, 0, 0, 0].prefix(inputLength)), 0)
    case 0x25:  // READ CAPACITY(10)
      var answer = [UInt8](repeating: 0, count: 8)
      let last = medium.count / Self.blockBytes - 1
      for i in 0..<4 { answer[i] = UInt8(truncatingIfNeeded: last >> ((3 - i) * 8)) }
      answer[7] = UInt8(Self.blockBytes & 0xff)
      answer[6] = UInt8(Self.blockBytes >> 8)
      return (Array(answer.prefix(inputLength)), 0)
    case 0x28:  // READ(10)
      guard cdb.count >= 10 else { return ([], 1) }
      let lba = big(cdb[2..<6])
      let count = big(cdb[7..<9])
      let start = lba * Self.blockBytes
      let end = start + count * Self.blockBytes
      guard end <= medium.count, inputLength == count * Self.blockBytes else { return ([], 1) }
      return (Array(medium[start..<end]), 0)
    default:
      return ([], 1)
    }
  }

  override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x02 else { return .stall }
    switch phase {
    case .idle:
      guard data.count == 31, data[0..<4].elementsEqual([0x55, 0x53, 0x42, 0x43]) else {
        noteProtocolError("a command wrapper that is not one")
        return .stall
      }
      let tag = UInt32(data[4]) | UInt32(data[5]) << 8 | UInt32(data[6]) << 16 | UInt32(data[7]) << 24
      let transferBytes = Int(
        UInt32(data[8]) | UInt32(data[9]) << 8 | UInt32(data[10]) << 16 | UInt32(data[11]) << 24)
      let input = data[12] & 0x80 != 0
      let length = Int(data[14] & 0x1f)
      guard data[13] == 0, (1...16).contains(length) else {
        noteProtocolError("a command wrapper for another unit or command length")
        return .stall
      }
      let cdb = Array(data[15..<15 + length])
      if input {
        let answer = command(cdb, inputLength: transferBytes)
        if answer.bytes.isEmpty, transferBytes != 0 {
          phase = .status(tag: tag, status: 1, residue: transferBytes)
        } else {
          phase = .inputData(tag: tag, bytes: answer.bytes, transferBytes: transferBytes)
        }
      } else if transferBytes == 0 {
        let good = cdb[0] == 0 || cdb[0] == 0x35
        phase = .status(tag: tag, status: good ? 0 : 1, residue: 0)
      } else {
        guard cdb[0] == 0x2a || cdb[0] == 0x42 else {
          phase = .status(tag: tag, status: 1, residue: transferBytes)
          return .ack
        }
        phase = .outputData(tag: tag, cdb: cdb, bytes: [], transferBytes: transferBytes)
      }
      return .ack
    case .outputData(let tag, let cdb, var bytes, let transferBytes):
      bytes += data
      guard bytes.count <= transferBytes else {
        noteProtocolError("more data-out bytes than the command wrapper declared")
        phase = .idle
        return .stall
      }
      if bytes.count < transferBytes {
        phase = .outputData(tag: tag, cdb: cdb, bytes: bytes, transferBytes: transferBytes)
        return .ack
      }
      var status: UInt8 = 0
      if cdb[0] == 0x2a {
        let lba = big(cdb[2..<6])
        let count = big(cdb[7..<9])
        let start = lba * Self.blockBytes
        let end = start + count * Self.blockBytes
        if count * Self.blockBytes == bytes.count, end <= medium.count {
          medium.replaceSubrange(start..<end, with: bytes)
        } else {
          status = 1
        }
      } else {
        // UNMAP with one descriptor, as the driver emits it.
        guard bytes.count == 24, bytes[0] == 0, bytes[1] == 22, bytes[2] == 0, bytes[3] == 16
        else {
          noteProtocolError("an UNMAP parameter list that is not one descriptor")
          status = 1
          phase = .status(tag: tag, status: status, residue: 0)
          return .ack
        }
        let lba = big(bytes[8..<16])
        let count = big(bytes[16..<20])
        let start = lba * Self.blockBytes
        let end = start + count * Self.blockBytes
        if end <= medium.count {
          medium.replaceSubrange(start..<end, with: repeatElement(0, count: end - start))
        } else {
          status = 1
        }
      }
      phase = .status(tag: tag, status: status, residue: 0)
      return .ack
    default:
      noteProtocolError("data-out outside the command phase")
      return .stall
    }
  }

  override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x81 else { return .stall }
    switch phase {
    case .inputData(let tag, let bytes, let transferBytes):
      guard length == transferBytes else {
        noteProtocolError("a data-in transfer of \(length) bytes where \(transferBytes) were declared")
        phase = .idle
        return .stall
      }
      let moved = min(bytes.count, transferBytes)
      phase = .status(tag: tag, status: 0, residue: transferBytes - moved)
      return .data(Array(bytes.prefix(moved)))
    case .status(let tag, let status, let residue):
      guard length == 13 else {
        noteProtocolError("a status transfer of \(length) bytes")
        phase = .idle
        return .stall
      }
      phase = .idle
      return .data(statusBytes(tag: tag, status: status, residue: residue))
    default:
      noteProtocolError("data-in outside the command phase")
      return .stall
    }
  }
}

final class XHCIStorageTests: XCTestCase {
  private func machine() throws -> (
    model: SimulatedXHCI, controller: XHCIController, device: SimulatedMassStorage,
    info: UsbDeviceInfo
  ) {
    let model = SimulatedXHCI()
    let device = SimulatedMassStorage()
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

  func testBulkOnlyDiskRunsThroughXHCI() throws {
    let (model, controller, device, info) = try machine()
    let interface = try BulkInterface(configuration: info.configurationBytes, number: 0)
    var disk = try USBDisk(
      pipes: XHCIStoragePipes(controller: controller, device: info), interface: interface, lun: 0)
    XCTAssertGreaterThan(disk.blocks, 4)

    let written = (0..<(2 * SimulatedMassStorage.blockBytes)).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }
    try disk.write(lba: 1, blocks: 2, data: written)
    try disk.flush()
    XCTAssertEqual(try disk.read(lba: 1, blocks: 2), written)
    XCTAssertEqual(try disk.read(lba: 0, blocks: 1), [UInt8](repeating: 0, count: SimulatedMassStorage.blockBytes))

    try disk.discard(lba: 1, blocks: 1)
    XCTAssertEqual(
      try disk.read(lba: 1, blocks: 1), [UInt8](repeating: 0, count: SimulatedMassStorage.blockBytes))
    XCTAssertEqual(try disk.read(lba: 2, blocks: 1), Array(written.suffix(SimulatedMassStorage.blockBytes)))
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testXHCIDetachEndsTheTransport() throws {
    let (model, controller, device, info) = try machine()
    let interface = try BulkInterface(configuration: info.configurationBytes, number: 0)
    var disk = try USBDisk(
      pipes: XHCIStoragePipes(controller: controller, device: info), interface: interface, lun: 0)
    model.detach(port: 1)
    _ = try controller.service().get()
    XCTAssertThrowsError(try disk.read(lba: 0, blocks: 1)) {
      XCTAssertEqual($0 as? StorageError, .detached)
    }
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }
}
