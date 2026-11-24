import FuzzCore
import USBMassStorage

/// Malformed-input harness for the USB mass storage driver against a device
/// that is not honest (Tarwin sections 25.2 and 30: a USB stick is outside
/// the trusted computing base and holds data a file system will be mounted
/// from).
///
/// The input is the device's shape (pipes, units, capacity, block size,
/// protection, what it offers and which quirk it has), a list of transport
/// calls to lie at (by ordinal, with the lie and its argument), then the
/// requests a client makes: reads, writes, flushes and discards inside,
/// at and past the capacity.
public enum UsbStorageFuzz: FuzzTarget {
  public static let name = "usb-storage"
  public static let surface = "usb-mass-storage-bulk-only-device"
  public static let maximumInputBytes = 160
  public static let failureVocabulary = [
    // What the device saw on its pipes.
    "request-to-other-interface", "transfer-on-other-endpoint", "transfer-on-halted-endpoint",
    "command-without-reset-recovery", "invalid-command-wrapper", "command-tag-repeated",
    "transfer-over-driver-limit", "data-phase-differs-from-wrapper", "bulk-in-without-command",
    "status-read-with-wrong-length", "data-direction-differs-from-command",
    "transfer-outside-reported-capacity", "transfer-length-differs-from-blocks",
    "write-to-protected-disk", "forced-access-not-offered", "unmap-not-offered",
    "unmap-list-malformed", "unmap-outside-offer", "command-outside-the-driver-set",
    // What the driver told its client.
    "selected-absent-unit", "accepted-unusable-geometry", "capacity-differs",
    "protection-differs", "discard-not-offered", "unbounded-transport-calls",
    "out-of-range-reached-device", "refused-request-reached-device", "command-replayed",
    "read-returned-unsent-bytes", "read-length-differs", "read-without-clean-status",
    "write-reported-without-clean-status", "write-not-on-device", "flush-reported-without-status",
    "discard-reported-without-status", "discard-range-differs", "touched-device-after-detach",
    "honest-device-refused", "honest-request-failed",
  ]

  public static func seeds() -> [[UInt8]] { UsbSeeds.storage() }

  static func big(_ bytes: ArraySlice<UInt8>) -> UInt64 { bytes.reduce(0) { $0 << 8 | UInt64($1) } }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    var result = FuzzEvaluation(outcome: "refused")
    var shape = UsbStorageDevice.Shape()
    let flags = reader.u8()
    shape.writeProtected = flags & 1 != 0
    shape.forceUnitAccess = flags & 2 != 0
    shape.unitAttention = flags & 4 != 0
    shape.notReady = flags & 8 != 0
    shape.unmap = flags & 16 != 0
    shape.stallsFailedData = flags & 32 != 0
    let pipes = reader.u8()
    shape.input = 0x80 | max(1, pipes >> 4)
    shape.output = max(1, pipes & 15)
    let units = reader.u8()
    shape.maxLUN = units == 0xff ? nil : units < 0x80 ? units & 15 : units & 0x7f
    let unit = reader.u8()
    let lun = unit & 0x1f
    shape.interface = unit >> 6
    let exponent = reader.u8()
    shape.blockBytes = 1 << UInt32(9 + exponent % 8)
    let extent = reader.u32()
    shape.lastBlock = UInt64(extent)
    if flags & 64 != 0 {
      shape.lastBlock = extent == .max ? .max : 0xffff_ffff + UInt64(extent)
    }
    var honest = true
    if flags & 128 != 0 {
      shape.blockBytes = reader.u32()
      honest = false
    }
    switch reader.u8() {
    case 1: shape.version = 4
    case 2:
      shape.additionalLength = 30
      honest = false
    case 3:
      shape.modeLength = 2
      honest = false
    case 4:
      shape.peripheral = 5
      honest = false
    case 5: shape.maxUnmapBlocks = 0
    default: break
    }
    shape.salt = reader.u8()
    let device = UsbStorageDevice(shape: shape, lun: lun)
    for _ in 0..<min(Int(reader.u8()), 5) {
      let ordinal = Int(reader.u8())
      let kind = UsbStorageDevice.Lie(rawValue: reader.u8() % 10)!
      device.lies[ordinal] = (kind, reader.u32())
    }
    honest = honest && device.lies.isEmpty && !shape.notReady && shape.lastBlock != .max
    let unitExists = shape.maxLUN.map { $0 < 16 && lun <= $0 } ?? (lun == 0)

    var writer = UsbConfigurationWriter()
    writer.interface(shape.interface, endpoints: 2, class: 8, subclass: 6, protocol: 0x50)
    writer.endpoint(shape.input, attributes: 2, packet: 512)
    writer.endpoint(shape.output, attributes: 2, packet: 512)
    guard
      let interface = try? BulkInterface(configuration: writer.finish(), number: shape.interface)
    else {
      result.fail("honest-device-refused")
      return result
    }

    do {
      var disk = try USBDisk(pipes: device, interface: interface, lun: lun)
      result = FuzzEvaluation(outcome: "attached")
      result.require(unitExists, "selected-absent-unit")
      opened(disk.blocks, disk.blockBytes, disk.readOnly, disk.forceUnitAccess,
        disk.maxDiscardBlocks, device, &result)
      result.require(device.calls <= 80, "unbounded-transport-calls")
      var dead = false
      var steps = 0
      while !reader.exhausted, steps < 8 {
        steps += 1
        request(&disk, device, &reader, &dead, honest: honest, &result)
      }
    } catch {
      result.edge("attach:\(error)")
      if !unitExists { result.require(device.commands.isEmpty, "selected-absent-unit") }
      result.require(!(honest && unitExists), "honest-device-refused")
      result.require(device.calls <= 80, "unbounded-transport-calls")
    }
    for failure in device.drainFailures() { result.fail(failure) }
    for edge in device.drainEdges() { result.edge(edge) }
    return result
  }

  /// What an attached disk claims against the answers the device gave.
  static func opened(
    _ blocks: UInt64, _ blockBytes: Int, _ readOnly: Bool, _ forced: Bool, _ discard: UInt32,
    _ device: UsbStorageDevice, _ result: inout FuzzEvaluation
  ) {
    result.require(
      (512...65536).contains(blockBytes) && blockBytes & (blockBytes - 1) == 0 && blocks != 0,
      "accepted-unusable-geometry")
    var last: UInt64?
    var size: UInt64?
    if let short = device.capacity10, short.count == 8 {
      last = big(short[0..<4])
      size = big(short[4..<8])
      if last == 0xffff_ffff {
        if let wide = device.capacity16, wide.count >= 12 {
          last = big(wide[0..<8])
          size = big(wide[8..<12])
          result.edge("capacity:wide")
        } else {
          last = nil
        }
      }
    }
    result.require(
      last.map { $0 != .max && $0 + 1 == blocks } == true && size == UInt64(blockBytes),
      "capacity-differs")
    let mode = device.modeHeader ?? []
    result.require(
      mode.count >= 3 && readOnly == (mode[2] & 0x80 != 0) && forced == (mode[2] & 0x10 != 0),
      "protection-differs")
    if discard != 0 {
      // Discard is offered only by a device that said so in both pages
      // (SBC-3 sections 6.6.4 and 6.6.7).
      let provisioning = device.provisioningPage ?? []
      let limits = device.limitsPage ?? []
      result.require(
        provisioning.count >= 6 && provisioning[5] & 0x80 != 0 && limits.count >= 28
          && big(limits[20..<24]) == UInt64(discard) && big(limits[24..<28]) != 0 && !readOnly,
        "discard-not-offered")
    }
    result.edge("disk:ro:\(readOnly):fua:\(forced):discard:\(discard != 0)")
  }

  static func request(
    _ disk: inout USBDisk, _ device: UsbStorageDevice, _ reader: inout FuzzBytes,
    _ dead: inout Bool, honest: Bool, _ result: inout FuzzEvaluation
  ) {
    let kind = reader.u8()
    let place = reader.u8()
    let raw = reader.u64()
    let blocks = disk.blocks
    let size = disk.blockBytes
    guard blocks != 0, size > 0 else { return }
    // Mostly a few blocks; sometimes none, or more than any transfer holds.
    let most = max(1, 131_072 / size)
    var count = UInt32(1 + Int(place >> 4) % most)
    if place >> 4 == 15 { count = 0 }
    if place >> 4 == 14 { count = UInt32(truncatingIfNeeded: raw >> 32) }
    let lba: UInt64
    switch place & 7 {
    case 0: lba = 0
    case 1: lba = blocks &- UInt64(count)
    case 2: lba = blocks &- UInt64(count) &+ 1
    case 3: lba = blocks
    case 4: lba = raw
    case 5: lba = 0xffff_ffff &- UInt64(raw & 3)
    default: lba = raw % blocks
    }
    let inside = count != 0 && lba < blocks && UInt64(count) <= blocks - lba
    let callsBefore = device.calls
    let commandsBefore = device.commands.count
    var thrown: StorageError?
    var succeeded = false
    var name = "read"
    var mustStayHome = !inside || dead

    switch kind % 6 {
    case 0, 1:
      do {
        let data = try disk.read(lba: lba, blocks: count)
        succeeded = true
        let issued = Array(device.commands[commandsBefore...])
        result.require(data.count == Int(count) * size, "read-length-differs")
        if issued.count == 1, [0x28, 0x88].contains(issued[0].opcode), issued[0].lba == lba,
          issued[0].blocks == count
        {
          result.require(issued[0].clean, "read-without-clean-status")
          result.require(Array(issued[0].sent.prefix(data.count)) == data, "read-returned-unsent-bytes")
        } else {
          result.fail("read-returned-unsent-bytes")
        }
      } catch { thrown = error as? StorageError }
    case 2, 3:
      name = "write"
      let fua = kind & 0x40 != 0
      let wrongSize = kind & 0x80 != 0 && inside
      let bytes = inside && UInt64(count) * UInt64(size) <= 1 << 20 ? Int(count) * size : size
      let fill = UInt8(truncatingIfNeeded: raw >> 8)
      let data = (0..<(wrongSize ? bytes + 1 : bytes)).map { UInt8(truncatingIfNeeded: $0 &* 3) ^ fill }
      mustStayHome = mustStayHome || disk.readOnly || wrongSize || (fua && !disk.forceUnitAccess)
      do {
        try disk.write(lba: lba, blocks: count, data: data, fua: fua)
        succeeded = true
        let issued = Array(device.commands[commandsBefore...])
        if issued.count == 1, [0x2a, 0x8a].contains(issued[0].opcode), issued[0].lba == lba,
          issued[0].blocks == count, issued[0].fua == fua, issued[0].clean
        {
          result.require(
            issued[0].received == data && device.pattern(lba, Int(count)) == data, "write-not-on-device")
        } else {
          result.fail("write-reported-without-clean-status")
        }
      } catch { thrown = error as? StorageError }
    case 4:
      name = "flush"
      mustStayHome = dead
      do {
        try disk.flush()
        succeeded = true
        let issued = Array(device.commands[commandsBefore...])
        result.require(
          issued.count == 1 && issued[0].opcode == 0x35 && issued[0].clean,
          "flush-reported-without-status")
      } catch { thrown = error as? StorageError }
    default:
      name = "discard"
      mustStayHome =
        mustStayHome || disk.readOnly || disk.maxDiscardBlocks == 0 || count > disk.maxDiscardBlocks
      do {
        try disk.discard(lba: lba, blocks: count)
        succeeded = true
        let issued = Array(device.commands[commandsBefore...])
        result.require(
          issued.count == 1 && issued[0].opcode == 0x42 && issued[0].clean,
          "discard-reported-without-status")
        result.require(
          device.unmapped.last.map { $0.0 == lba && $0.1 == count } == true, "discard-range-differs")
      } catch { thrown = error as? StorageError }
    }

    let touched = device.calls != callsBefore
    if dead {
      result.require(!touched && !succeeded, "touched-device-after-detach")
    } else if mustStayHome {
      result.require(!succeeded, "out-of-range-reached-device")
      result.require(!touched, inside ? "refused-request-reached-device" : "out-of-range-reached-device")
    }
    let issued = device.commands[commandsBefore...]
    result.require(issued.filter { $0.opcode != 0x03 }.count <= 1, "command-replayed")
    result.require(device.calls - callsBefore <= 16, "unbounded-transport-calls")
    if honest, !mustStayHome, !touched || !succeeded {
      // Nothing lied, and the request is one the disk offers: only a
      // transfer over the driver's own size limit may be refused, and that
      // before the wire.
      result.require(!touched && UInt64(count) * UInt64(size) > 131_072, "honest-request-failed")
    }
    if thrown == .detached { dead = true }
    result.edge("\(name):\(succeeded ? "done" : thrown.map { "\($0)" } ?? "error"):wire:\(touched)")
  }
}
