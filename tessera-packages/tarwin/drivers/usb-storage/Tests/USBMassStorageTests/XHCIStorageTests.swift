@testable import USBMassStorage
import TarwinDeviceKit
import UsbHost
import UsbSimulation
import XCTest

/// What one logical unit of the simulated device is.
enum SimulatedStorageUnit {
  /// A direct-access block device of this many 512-byte blocks.
  case directAccess(blocks: Int)
  /// An optical drive with a read-only medium of this many 2048-byte
  /// blocks.
  case optical(blocks: Int)
  /// INQUIRY answers with the no-device peripheral qualifier and type.
  case absent
  /// INQUIRY answers as a connected device of another peripheral type.
  case otherDevice(UInt8)
  /// Even INQUIRY is refused with ILLEGAL REQUEST, the other shape a unit
  /// that is not there can take.
  case refusing

  /// The unit's logical block size.
  var blockBytes: Int {
    if case .optical = self { return 2048 }
    return SimulatedMassStorage.blockBytes
  }

  /// Whether the unit is a direct-access or optical device with a medium.
  var isBlockDevice: Bool {
    switch self {
    case .directAccess, .optical: return true
    default: return false
    }
  }

  /// Whether the unit is an optical drive.
  var isOptical: Bool {
    if case .optical = self { return true }
    return false
  }
}

/// A Bulk-Only SCSI disk behind the simulated xHCI controller. The model
/// checks the transport's phases itself and keeps one medium per unit in
/// memory. A command that fails records ILLEGAL REQUEST sense for the unit,
/// which REQUEST SENSE then reports once.
final class SimulatedMassStorage: SimulatedUsbDevice {
  static let blockBytes = 512
  let units: [SimulatedStorageUnit]
  private var media: [Int: [UInt8]] = [:]
  private var senseKeys: [Int: UInt8] = [:]
  private var phase: Phase = .idle
  private enum Phase {
    case idle
    case inputData(tag: UInt32, bytes: [UInt8], transferBytes: Int)
    case outputData(tag: UInt32, lun: Int, cdb: [UInt8], bytes: [UInt8], transferBytes: Int)
    case status(tag: UInt32, status: UInt8, residue: Int)
  }

  convenience init(blocks: Int = 128) {
    self.init(units: [.directAccess(blocks: blocks)])
  }

  init(units: [SimulatedStorageUnit], speed: UsbSpeed = .high) {
    self.units = units
    for (index, unit) in units.enumerated() {
      switch unit {
      case .directAccess(let blocks):
        media[index] = [UInt8](repeating: 0, count: blocks * unit.blockBytes)
      case .optical(let blocks):
        // A pressed disc is not zeros: every byte is its own position, so a
        // read at the wrong geometry or address cannot pass for right.
        media[index] = (0..<blocks * unit.blockBytes).map {
          UInt8(truncatingIfNeeded: $0 ^ ($0 >> 8))
        }
      default: break
      }
    }
    let packet: UInt16 =
      speed.usesSuperSpeedEndpointCompanions ? 1024 : speed == .high ? 512 : 64
    super.init(
      speed: speed,
      configurations: [
        SimulatedConfiguration(interfaces: [
          SimulatedInterface(
            number: 0, classCode: 8, subclass: 6, interfaceProtocol: 0x50,
            endpoints: [
              SimulatedEndpoint(address: 0x81, attributes: 2, maxPacket: packet, interval: 0),
              SimulatedEndpoint(address: 0x02, attributes: 2, maxPacket: packet, interval: 0),
            ])
        ])
      ])
  }

  override func reset() {
    super.reset()
    phase = .idle
  }

  /// Test visibility into unit zero's medium.
  func mediumBytes(lba: Int, blocks: Int) -> [UInt8] {
    guard let medium = media[0], lba >= 0, blocks >= 0 else { return [] }
    let block = units[0].blockBytes
    let start = lba * block
    let end = start + blocks * block
    guard start <= medium.count, end <= medium.count else { return [] }
    return Array(medium[start..<end])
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
      return .data([UInt8(units.count - 1)])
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

  private func command(_ cdb: [UInt8], inputLength: Int, lun: Int) -> (bytes: [UInt8], status: UInt8) {
    func failed() -> (bytes: [UInt8], status: UInt8) {
      senseKeys[lun] = 5
      return ([], 1)
    }
    let unit = units[lun]
    switch cdb[0] {
    case 0x12:  // INQUIRY
      if cdb[1] & 1 != 0 {
        guard case .directAccess = unit else { return failed() }
        // (VPD pages are a direct-access matter in this model.)
        switch cdb[2] {
        case 0:
          return (Array([0, 0, 0, 2, 0xb0, 0xb2].prefix(inputLength)), 0)
        case 0xb0:
          var page = [UInt8](repeating: 0, count: 64)
          page[1] = 0xb0
          page[3] = 60
          page[23] = 64
          page[27] = 1
          page[43] = 128
          return (Array(page.prefix(inputLength)), 0)
        case 0xb2:
          return (Array([0, 0xb2, 0, 4, 0, 0x80, 0, 0].prefix(inputLength)), 0)
        default:
          return failed()
        }
      }
      if case .refusing = unit { return failed() }
      var answer = [UInt8](repeating: 0, count: 36)
      switch unit {
      case .directAccess: answer[0] = 0
      case .optical: answer[0] = 5
      case .absent: answer[0] = 0x7f
      case .otherDevice(let type): answer[0] = type
      case .refusing: break
      }
      answer[2] = 5
      answer[3] = 2
      answer[4] = 31
      answer.replaceSubrange(8..<16, with: Array("TARWIN  ".utf8))
      answer.replaceSubrange(16..<32, with: Array("XHCI DISK       ".utf8))
      return (Array(answer.prefix(inputLength)), 0)
    case 0xa3:  // REPORT SUPPORTED OPERATION CODES, one-command format.
      guard case .directAccess = unit, cdb.count >= 12, cdb[1] == 0x0c, cdb[2] == 1
      else { return failed() }
      var answer = [UInt8](repeating: 0, count: inputLength)
      if cdb[3] == 0x41 || cdb[3] == 0x93, answer.count >= 2 { answer[1] = 3 }
      return (answer, 0)
    case 0x03:  // REQUEST SENSE: the key the unit last recorded, taken once.
      var sense = [UInt8](repeating: 0, count: 18)
      sense[0] = 0x70
      sense[2] = senseKeys.removeValue(forKey: lun) ?? 0
      sense[7] = 10
      return (Array(sense.prefix(inputLength)), 0)
    case 0x1a:  // MODE SENSE(6), all pages, DBD: header only in four bytes.
      guard unit.isBlockDevice else { return failed() }
      let protect: UInt8 = unit.isOptical ? 0x80 : 0
      return (Array([3, 0, protect, 0].prefix(inputLength)), 0)
    case 0x25:  // READ CAPACITY(10)
      guard unit.isBlockDevice, let medium = media[lun] else { return failed() }
      let block = unit.blockBytes
      var answer = [UInt8](repeating: 0, count: 8)
      let last = medium.count / block - 1
      for i in 0..<4 { answer[i] = UInt8(truncatingIfNeeded: last >> ((3 - i) * 8)) }
      answer[7] = UInt8(block & 0xff)
      answer[6] = UInt8(block >> 8)
      return (Array(answer.prefix(inputLength)), 0)
    case 0x28:  // READ(10)
      guard unit.isBlockDevice, let medium = media[lun], cdb.count >= 10
      else { return failed() }
      let block = unit.blockBytes
      let lba = big(cdb[2..<6])
      let count = big(cdb[7..<9])
      let start = lba * block
      let end = start + count * block
      guard end <= medium.count, inputLength == count * block else { return failed() }
      return (Array(medium[start..<end]), 0)
    default:
      return failed()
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
      let lun = Int(data[13] & 0x0f)
      guard data[13] & 0xf0 == 0, (1...16).contains(length) else {
        noteProtocolError("a command wrapper with reserved bits or command length")
        return .stall
      }
      guard lun < units.count else {
        noteProtocolError("a command wrapper for unit \(lun) of \(units.count)")
        return .stall
      }
      let cdb = Array(data[15..<15 + length])
      if input {
        let answer = command(cdb, inputLength: transferBytes, lun: lun)
        if answer.bytes.isEmpty, transferBytes != 0 {
          phase = .status(tag: tag, status: 1, residue: transferBytes)
        } else {
          phase = .inputData(tag: tag, bytes: answer.bytes, transferBytes: transferBytes)
        }
      } else if transferBytes == 0 {
        let unit = units[lun]
        let good = unit.isBlockDevice && (cdb[0] == 0 || cdb[0] == 0x35)
        if !good { senseKeys[lun] = 5 }
        phase = .status(tag: tag, status: good ? 0 : 1, residue: 0)
      } else {
        guard cdb[0] == 0x2a || cdb[0] == 0x42 || cdb[0] == 0x41 || cdb[0] == 0x93,
          case .directAccess = units[lun]
        else {
          senseKeys[lun] = 5
          phase = .status(tag: tag, status: 1, residue: transferBytes)
          return .ack
        }
        phase = .outputData(tag: tag, lun: lun, cdb: cdb, bytes: [], transferBytes: transferBytes)
      }
      return .ack
    case .outputData(let tag, let lun, let cdb, var bytes, let transferBytes):
      bytes += data
      guard bytes.count <= transferBytes else {
        noteProtocolError("more data-out bytes than the command wrapper declared")
        phase = .idle
        return .stall
      }
      if bytes.count < transferBytes {
        phase = .outputData(tag: tag, lun: lun, cdb: cdb, bytes: bytes, transferBytes: transferBytes)
        return .ack
      }
      var status: UInt8 = 0
      if cdb[0] == 0x2a {
        let lba = big(cdb[2..<6])
        let count = big(cdb[7..<9])
        let start = lba * Self.blockBytes
        let end = start + count * Self.blockBytes
        if count * Self.blockBytes == bytes.count, end <= media[lun, default: []].count {
          media[lun]?.replaceSubrange(start..<end, with: bytes)
        } else {
          status = 1
        }
      } else if cdb[0] == 0x41 || cdb[0] == 0x93 {
        let wide = cdb[0] == 0x93
        let lba = wide ? big(cdb[2..<10]) : big(cdb[2..<6])
        let count = wide ? big(cdb[10..<14]) : big(cdb[7..<9])
        let start = lba * Self.blockBytes
        let end = start + count * Self.blockBytes
        if bytes.count == Self.blockBytes, count != 0, end <= media[lun, default: []].count {
          for position in start..<end {
            media[lun]?[position] = bytes[position % Self.blockBytes]
          }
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
        if end <= media[lun, default: []].count {
          media[lun]?.replaceSubrange(start..<end, with: repeatElement(0, count: end - start))
        } else {
          status = 1
        }
      }
      if status != 0 { senseKeys[lun] = 5 }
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
        // The command ended without its data phase: the host's data-in
        // transfer is answered with a STALL, as a device does, and the
        // status follows once the host has cleared the halt.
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


/// A USB Attached SCSI disk behind the simulated xHCI controller. It uses the
/// four pipe identities rather than endpoint order and returns SCSI status in
/// a status IU. In SuperSpeed mode its status and data pipes are keyed by the
/// command-tag stream and data transfers are posted before the command; in
/// high-speed mode every transfer uses stream zero and a readiness IU comes
/// before either data direction.
final class SimulatedUASStorage: SimulatedUsbDevice {
  static let blockBytes = 512
  private var media: [UInt8: [UInt8]]
  private let servedLUNs: [UInt8]
  private let streamed: Bool
  private var unitAttention: Bool
  var corruptNextStatus = false
  private(set) var logicalUnitResets: [UInt8] = []
  private var informationUnits: [UInt16: [[UInt8]]] = [:]
  private var phase: Phase = .idle
  private enum Phase {
    case idle
    case inputData(tag: UInt16, lun: UInt8, cdb: [UInt8], transferBytes: Int)
    case outputData(tag: UInt16, lun: UInt8, cdb: [UInt8], bytes: [UInt8], transferBytes: Int)
  }

  let maximumLUN: UInt8

  init(
    blocks: Int = 128, speed: UsbSpeed = .superSpeed, unitAttention: Bool = false,
    maximumLUN: UInt8 = 0, servedLUNs: [UInt8] = [0]
  ) {
    self.unitAttention = unitAttention
    self.maximumLUN = maximumLUN
    let units = servedLUNs.isEmpty ? [0] : Array(Set(servedLUNs)).sorted()
    self.servedLUNs = units
    media = Dictionary(
      uniqueKeysWithValues: units.map {
        ($0, [UInt8](repeating: 0, count: blocks * Self.blockBytes))
      })
    streamed = speed.usesSuperSpeedEndpointCompanions
    func endpoint(_ address: UInt8, pipe: UInt8) -> SimulatedEndpoint {
      var endpoint = SimulatedEndpoint(
        address: address, attributes: 2, maxPacket: speed == .high ? 512 : 1024, interval: 0,
        companion: speed.usesSuperSpeedEndpointCompanions ? (0, 2, 0) : nil)
      endpoint.extra = [4, 0x24, pipe, 0]
      return endpoint
    }
    super.init(
      speed: speed,
      configurations: [
        SimulatedConfiguration(interfaces: [
          SimulatedInterface(
            number: 0, classCode: 8, subclass: 6, interfaceProtocol: 0x62,
            endpoints: [
              endpoint(0x01, pipe: 1), endpoint(0x81, pipe: 2),
              endpoint(0x82, pipe: 3), endpoint(0x02, pipe: 4),
            ])
        ])
      ], usbVersion: speed.usesSuperSpeedEndpointCompanions ? 0x0310 : 0x0200)
  }

  override func reset() {
    super.reset()
    informationUnits.removeAll()
    phase = .idle
  }

  private func big(_ bytes: ArraySlice<UInt8>) -> Int {
    bytes.reduce(0) { $0 << 8 | Int($1) }
  }
  private func stream(for tag: UInt16) -> UInt16 { streamed ? tag : 0 }
  private func queue(_ bytes: [UInt8], tag: UInt16) {
    informationUnits[self.stream(for: tag), default: []].append(bytes)
  }
  private func ready(_ identifier: UInt8, tag: UInt16) -> [UInt8] {
    [identifier, 0, UInt8(tag >> 8), UInt8(tag & 0xff)]
  }
  private func status(_ status: UInt8, tag: UInt16, senseKey: UInt8 = 5) -> [UInt8] {
    var unit = [3, 0, UInt8(tag >> 8), UInt8(tag & 0xff), 0, 0, status, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    if status != 0 {
      // Fixed-format sense for an illegal request. UAS carries it in the
      // status IU itself, and the host must not lose it by asking again.
      var sense = [UInt8](repeating: 0, count: 18)
      sense[0] = 0x70
      sense[2] = senseKey
      sense[7] = 10
      unit[15] = UInt8(sense.count)
      unit += sense
    }
    return unit
  }
  private func finish(_ status: UInt8, tag: UInt16, senseKey: UInt8 = 5) {
    var unit = self.status(status, tag: tag, senseKey: senseKey)
    if corruptNextStatus {
      corruptNextStatus = false
      unit[0] = 9
    }
    queue(unit, tag: tag)
    phase = .idle
  }

  private func command(
    _ cdb: [UInt8], inputLength: Int, lun: UInt8
  ) -> (bytes: [UInt8], status: UInt8) {
    switch cdb[0] {
    case 0x12:  // INQUIRY
      if !servedLUNs.contains(lun) {
        var absent = [UInt8](repeating: 0, count: 36)
        absent[0] = 0x7f
        return (Array(absent.prefix(inputLength)), 0)
      }
      if cdb[1] & 1 != 0 {
        switch cdb[2] {
        case 0:
          return (Array([0, 0, 0, 2, 0xb0, 0xb2].prefix(inputLength)), 0)
        case 0xb0:
          var page = [UInt8](repeating: 0, count: 64)
          page[1] = 0xb0
          page[3] = 60
          page[23] = 64
          page[27] = 1
          page[43] = 128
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
      answer.replaceSubrange(16..<32, with: Array("UAS DISK        ".utf8))
      return (Array(answer.prefix(inputLength)), 0)
    case 0xa3:  // REPORT SUPPORTED OPERATION CODES, one-command format.
      guard cdb.count >= 12, cdb[1] == 0x0c, cdb[2] == 1 else { return ([], 1) }
      var answer = [UInt8](repeating: 0, count: inputLength)
      if cdb[3] == 0x41 || cdb[3] == 0x93, answer.count >= 2 { answer[1] = 3 }
      return (answer, 0)
    case 0xa0:  // REPORT LUNS: every served unit in peripheral-address form.
      var answer = [UInt8](repeating: 0, count: 8)
      let length = servedLUNs.count * 8
      for index in 0..<4 { answer[index] = UInt8(truncatingIfNeeded: length >> ((3 - index) * 8)) }
      for lun in servedLUNs { answer += [0, lun, 0, 0, 0, 0, 0, 0] }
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
      let last = (media[lun]?.count ?? 0) / Self.blockBytes - 1
      for index in 0..<4 { answer[index] = UInt8(truncatingIfNeeded: last >> ((3 - index) * 8)) }
      answer[7] = UInt8(Self.blockBytes & 0xff)
      answer[6] = UInt8(Self.blockBytes >> 8)
      return (Array(answer.prefix(inputLength)), 0)
    case 0x28:  // READ(10)
      guard cdb.count >= 10, let medium = media[lun] else { return ([], 1) }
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

  private enum DataShape {
    case none
    case input(Int)
    case output(Int)
  }
  private func dataShape(_ cdb: [UInt8]) -> DataShape {
    switch cdb[0] {
    case 0, 0x35: return .none
    case 0x03, 0x12, 0x1a: return .input(Int(cdb[4]))
    case 0x25: return .input(8)
    case 0x28: return .input(big(cdb[7..<9]) * Self.blockBytes)
    case 0xa0: return .input(big(cdb[6..<10]))
    case 0xa3: return .input(big(cdb[6..<10]))
    case 0x2a: return .output(big(cdb[7..<9]) * Self.blockBytes)
    case 0x41, 0x93: return .output(Self.blockBytes)
    case 0x42: return .output(big(cdb[7..<9]))
    default: return .none
    }
  }

  override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    if endpoint == 0x01 {
      guard stream == 0 else {
        noteProtocolError("a command or task IU on stream \(stream)")
        return .stall
      }
      guard data.count >= 4, data[1] == 0 else {
        noteProtocolError("a malformed command-pipe IU")
        return .stall
      }
      let tag = UInt16(data[2]) << 8 | UInt16(data[3])
      switch data[0] {
      case 1:
        guard data.count == 32, data[4] == 0, data[5] == 0, data[6] == 0,
          data[8] == 0, data[9] <= max(maximumLUN, servedLUNs.max() ?? 0),
          data[10...15].elementsEqual([0, 0, 0, 0, 0, 0])
        else {
          noteProtocolError("a malformed command IU")
          return .stall
        }
        let lun = data[9]
        let cdb = Array(data[16..<32])
        if !servedLUNs.contains(lun), cdb[0] != 0x12 {
          finish(1, tag: tag)
          return .ack
        }
        switch dataShape(cdb) {
        case .none:
          if cdb[0] == 0, unitAttention {
            unitAttention = false
            finish(1, tag: tag, senseKey: 6)
          } else {
            finish(cdb[0] == 0 || cdb[0] == 0x35 ? 0 : 1, tag: tag)
          }
        case .input(let bytes):
          phase = .inputData(tag: tag, lun: lun, cdb: cdb, transferBytes: bytes)
          if !streamed { queue(ready(6, tag: tag), tag: tag) }
        case .output(let bytes):
          phase = .outputData(tag: tag, lun: lun, cdb: cdb, bytes: [], transferBytes: bytes)
          if !streamed { queue(ready(7, tag: tag), tag: tag) }
        }
        return .ack
      case 5:
        guard data.count == 16, data[4] == 0x08, data[8] == 0,
          data[9] <= max(maximumLUN, servedLUNs.max() ?? 0),
          data[10...15].elementsEqual([0, 0, 0, 0, 0, 0])
        else {
          noteProtocolError("an unsupported task-management IU")
          return .stall
        }
        logicalUnitResets.append(data[9])
        informationUnits[self.stream(for: tag), default: []].append(
          [4, 0, data[2], data[3], 0, 0, 0, 8])
        phase = .idle
        return .ack
      default:
        noteProtocolError("an unknown command-pipe IU \(data[0])")
        return .stall
      }
    }
    guard endpoint == 0x02 else { return .stall }
    switch phase {
    case .outputData(let tag, let lun, let cdb, var bytes, let transferBytes):
      guard stream == self.stream(for: tag) else {
        noteProtocolError("data-out on stream \(stream) for tag \(tag)")
        return .stall
      }
      bytes += data
      guard bytes.count <= transferBytes else {
        noteProtocolError("more data-out bytes than the command transfers")
        phase = .idle
        return .stall
      }
      guard bytes.count == transferBytes else {
        phase = .outputData(tag: tag, lun: lun, cdb: cdb, bytes: bytes, transferBytes: transferBytes)
        return .ack
      }
      var status: UInt8 = 0
      if cdb[0] == 0x2a {
        let lba = big(cdb[2..<6])
        let count = big(cdb[7..<9])
        let start = lba * Self.blockBytes
        let end = start + count * Self.blockBytes
        if var medium = media[lun], end <= medium.count {
          medium.replaceSubrange(start..<end, with: bytes)
          media[lun] = medium
        } else {
          status = 1
        }
      } else if cdb[0] == 0x41 || cdb[0] == 0x93 {
        let wide = cdb[0] == 0x93
        let lba = wide ? big(cdb[2..<10]) : big(cdb[2..<6])
        let count = wide ? big(cdb[10..<14]) : big(cdb[7..<9])
        let start = lba * Self.blockBytes
        let end = start + count * Self.blockBytes
        if bytes.count == Self.blockBytes, count != 0, var medium = media[lun],
          end <= medium.count
        {
          for position in start..<end {
            medium[position] = bytes[position % Self.blockBytes]
          }
          media[lun] = medium
        } else {
          status = 1
        }
      } else if cdb[0] == 0x42 {
        guard bytes.count == 24, bytes[0] == 0, bytes[1] == 22, bytes[2] == 0, bytes[3] == 16
        else {
          noteProtocolError("an UNMAP parameter list that is not one descriptor")
          finish(1, tag: tag)
          return .ack
        }
        let lba = big(bytes[8..<16])
        let count = big(bytes[16..<20])
        let start = lba * Self.blockBytes
        let end = start + count * Self.blockBytes
        if var medium = media[lun], end <= medium.count {
          medium.replaceSubrange(start..<end, with: repeatElement(0, count: end - start))
          media[lun] = medium
        } else {
          status = 1
        }
      } else {
        status = 1
      }
      finish(status, tag: tag)
      return .ack
    default:
      // A posted SuperSpeed stream can arrive before the command IU reaches
      // the target; the endpoint NAKs it and the host asks again. Without
      // streams, data before WRITE_READY is a protocol error.
      if streamed { return .nak }
      noteProtocolError("data-out without WRITE_READY")
      return .stall
    }
  }

  override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    if endpoint == 0x81 {
      guard var queued = informationUnits[stream], !queued.isEmpty else { return .nak }
      let bytes = queued.removeFirst()
      informationUnits[stream] = queued
      return .data(bytes)
    }
    guard endpoint == 0x82 else { return .stall }
    switch phase {
    case .inputData(let tag, let lun, let cdb, let transferBytes):
      guard stream == self.stream(for: tag) else {
        noteProtocolError("data-in on stream \(stream) for tag \(tag)")
        return .stall
      }
      guard length == transferBytes else {
        noteProtocolError("a data-in transfer of \(length) bytes where \(transferBytes) belong to the command")
        phase = .idle
        return .stall
      }
      let answer = command(cdb, inputLength: transferBytes, lun: lun)
      finish(answer.status, tag: tag)
      return .data(answer.bytes)
    default:
      if streamed { return .nak }
      noteProtocolError("data-in without READ_READY")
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
    try disk.zero(lba: 2, blocks: 1)
    XCTAssertEqual(
      try disk.read(lba: 2, blocks: 1), [UInt8](repeating: 0, count: SimulatedMassStorage.blockBytes))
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

  private func uasMachine(
    speed: UsbSpeed, unitAttention: Bool = false, servedLUNs: [UInt8] = [0]
  ) throws -> (
    model: SimulatedXHCI, controller: XHCIController, device: SimulatedUASStorage,
    info: UsbDeviceInfo
  ) {
    let model = SimulatedXHCI()
    let device = SimulatedUASStorage(
      speed: speed, unitAttention: unitAttention, maximumLUN: servedLUNs.max() ?? 0,
      servedLUNs: servedLUNs)
    model.attach(device, port: speed.usesSuperSpeedEndpointCompanions ? 3 : 1)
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

  private func exerciseUAS(speed: UsbSpeed) throws {
    let (model, controller, device, info) = try uasMachine(speed: speed, unitAttention: true)
    XCTAssertNotNil(UASInterface.find(configuration: info.configurationBytes, number: 0))
    var disk = try USBDisk(
      uas: XHCIUASTransport(controller: controller, device: info, interfaceNumber: 0, delay: model))
    XCTAssertGreaterThan(disk.blocks, 4)

    let written = (0..<(2 * SimulatedUASStorage.blockBytes)).map {
      UInt8(truncatingIfNeeded: $0 * 37 + 11)
    }
    try disk.write(lba: 1, blocks: 2, data: written)
    try disk.flush()
    XCTAssertEqual(try disk.read(lba: 1, blocks: 2), written)
    XCTAssertEqual(
      try disk.read(lba: 0, blocks: 1),
      [UInt8](repeating: 0, count: SimulatedUASStorage.blockBytes))

    try disk.discard(lba: 1, blocks: 1)
    XCTAssertEqual(
      try disk.read(lba: 1, blocks: 1),
      [UInt8](repeating: 0, count: SimulatedUASStorage.blockBytes))
    XCTAssertEqual(
      try disk.read(lba: 2, blocks: 1), Array(written.suffix(SimulatedUASStorage.blockBytes)))
    try disk.zero(lba: 2, blocks: 1)
    XCTAssertEqual(
      try disk.read(lba: 2, blocks: 1),
      [UInt8](repeating: 0, count: SimulatedUASStorage.blockBytes))
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testUASDiskRunsThroughSuperSpeedStreams() throws {
    try exerciseUAS(speed: .superSpeed)
  }

  func testUASDiskRunsWithoutStreamsAtHighSpeed() throws {
    try exerciseUAS(speed: .high)
  }

  func testUASLogicalUnitsShareOneBootTransport() throws {
    let (model, controller, device, info) = try uasMachine(
      speed: .superSpeed, servedLUNs: [0, 2])
    let transport = try XHCIUASTransport(
      controller: controller, device: info, interfaceNumber: 0, delay: model)
    let scan = try USBMassStorageUnits(xhciUAS: transport)
    XCTAssertEqual(scan.diskLUNs, [0, 2])

    var disk0 = try USBDisk(uas: transport, logicalUnit: 0)
    var disk2 = try USBDisk(uas: transport, logicalUnit: 2)
    let first = (0..<SimulatedUASStorage.blockBytes).map {
      UInt8(truncatingIfNeeded: $0 * 13 + 7)
    }
    let second = (0..<SimulatedUASStorage.blockBytes).map {
      UInt8(truncatingIfNeeded: $0 * 29 + 3)
    }
    try disk0.write(lba: 1, blocks: 1, data: first)
    XCTAssertEqual(
      try disk2.read(lba: 1, blocks: 1),
      [UInt8](repeating: 0, count: SimulatedUASStorage.blockBytes))
    try disk2.write(lba: 1, blocks: 1, data: second)
    XCTAssertEqual(try disk0.read(lba: 1, blocks: 1), first)
    XCTAssertEqual(try disk2.read(lba: 1, blocks: 1), second)
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testUASCheckConditionDoesNotResetTheTransport() throws {
    let (model, controller, device, info) = try uasMachine(speed: .superSpeed)
    let transport = try XHCIUASTransport(
      controller: controller, device: info, interfaceNumber: 0, delay: model)
    XCTAssertThrowsError(
      try transport.run([0x28, 0, 0, 0, 0, 200, 0, 0, 1, 0], .input(SimulatedUASStorage.blockBytes))
    ) {
      XCTAssertEqual($0 as? StorageError, .commandFailed)
    }
    XCTAssertEqual(transport.automaticSense?.count, 18)
    XCTAssertEqual(transport.automaticSense?[2], 5)
    _ = try transport.run([0, 0, 0, 0, 0, 0], .none)
    let inquiry = try transport.run([0x12, 0, 0, 0, 36, 0], .input(36))
    XCTAssertEqual(inquiry.count, 36)
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testUASTransportRecoversAfterAProtocolError() throws {
    let (model, controller, device, info) = try uasMachine(speed: .superSpeed)
    let transport = try XHCIUASTransport(
      controller: controller, device: info, interfaceNumber: 0, delay: model)
    device.corruptNextStatus = true
    XCTAssertThrowsError(try transport.run([0, 0, 0, 0, 0, 0], .none)) {
      XCTAssertEqual($0 as? StorageError, .invalidStatus)
    }
    _ = try transport.run([0, 0, 0, 0, 0, 0], .none)
    let inquiry = try transport.run([0x12, 0, 0, 0, 36, 0], .input(36))
    XCTAssertEqual(inquiry.count, 36)
    XCTAssertEqual(device.logicalUnitResets, [0])
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testUASLogicalUnitRecoveryResetsThatUnit() throws {
    let (model, controller, device, info) = try uasMachine(
      speed: .superSpeed, servedLUNs: [0, 2])
    let transport = try XHCIUASTransport(
      controller: controller, device: info, interfaceNumber: 0, delay: model)
    let unit = transport.logicalUnit(2)
    device.corruptNextStatus = true
    XCTAssertThrowsError(try unit.run([0, 0, 0, 0, 0, 0], .none)) {
      XCTAssertEqual($0 as? StorageError, .invalidStatus)
    }
    let inquiry = try unit.run([0x12, 0, 0, 0, 36, 0], .input(36))
    XCTAssertEqual(inquiry.count, 36)
    XCTAssertEqual(device.logicalUnitResets, [2])
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testUASDetachEndsTheTransport() throws {
    let (model, controller, device, info) = try uasMachine(speed: .superSpeed)
    var disk = try USBDisk(
      uas: XHCIUASTransport(controller: controller, device: info, interfaceNumber: 0, delay: model))
    model.detach(port: 3)
    _ = try controller.service().get()
    XCTAssertThrowsError(try disk.read(lba: 0, blocks: 1)) {
      XCTAssertEqual($0 as? StorageError, .detached)
    }
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }
}
