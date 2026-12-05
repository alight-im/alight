/// Single serialized driver worker for one exclusively claimed bulk interface.
/// All buffers here are driver-private. Read bytes do not leave the driver until
/// the matching status wrapper and exact logical-block count have been checked.
public struct USBDisk: ~Copyable {
  public let blocks: UInt64, blockBytes: Int
  public let readOnly, forceUnitAccess: Bool
  public let maxDiscardBlocks: UInt32
  /// Most logical blocks one WRITE SAME command is asked to zero. Zero means
  /// the unit gave no positive evidence of either WRITE SAME command.
  public let maxZeroBlocks: UInt32
  private let writeSame10, writeSame16: Bool
  private var transport: any SCSICommandTransport
  private var offline = false

  public init(pipes: any USBStoragePipes, interface: BulkInterface, lun: UInt8) throws {
    try self.init(scsiTransport: BulkOnly(pipes, interface, lun: lun))
  }

  /// A disk behind a USB Attached SCSI transport. The transport has already
  /// selected the interface's UAS setting and streams it uses.
  public init(uas transport: XHCIUASTransport) throws {
    try self.init(scsiTransport: transport)
  }

  /// One logical unit's disk behind a shared xHCI UAS boot transport. The
  /// channel shares the transport's endpoints, streams, tags and recovery;
  /// commands remain serialized in the transport's synchronous caller.
  public init(uas transport: XHCIUASTransport, logicalUnit lun: UInt8) throws {
    try self.init(scsiTransport: transport.logicalUnit(lun))
  }

  /// A disk behind UAS carried by a `UsbDevice` ring session. The transport
  /// has already selected the interface's UAS setting and streams it uses.
  public init(ringUAS transport: UsbRingUASTransport) throws {
    try self.init(scsiTransport: transport)
  }

  init(scsiTransport initial: any SCSICommandTransport) throws {
    var t = initial
    let inquiry = try t.run([0x12, 0, 0, 0, 36, 0], .input(36))
    // Direct-access and optical units are served. An optical unit is
    // read-only here whatever its medium: recordable optical media are
    // written in the MMC write model, not with these direct-access writes.
    guard inquiry.count >= 36, inquiry[0] == 0 || inquiry[0] == 5, inquiry[4] >= 31 else {
      throw StorageError.unsupported
    }
    let optical = inquiry[0] == 5
    // A power-on unit attention is normal. Only retry a harmless readiness
    // check and only after the target has actually reported UNIT ATTENTION.
    do { _ = try t.run([0, 0, 0, 0, 0, 0], .none) } catch StorageError.commandFailed {
      guard try Self.sense(&t) == 6 else { throw StorageError.notReady }
      _ = try t.run([0, 0, 0, 0, 0, 0], .none)
    }
    let cap = try t.run([0x25] + [UInt8](repeating: 0, count: 9), .input(8))
    guard cap.count == 8 else { throw StorageError.shortTransfer }
    var last = big(cap.prefix(4))
    var size = big(cap.suffix(4))
    if last == UInt64(UInt32.max) {
      var cdb = [UInt8](repeating: 0, count: 16)
      cdb[0] = 0x9e
      cdb[1] = 0x10
      cdb[13] = 32
      let wide = try t.run(cdb, .input(32))
      guard wide.count == 32 else { throw StorageError.shortTransfer }
      last = big(wide[0..<8])
      size = big(wide[8..<12])
    }
    guard last != .max, (512...65536).contains(size), size.nonzeroBitCount == 1
    else { throw StorageError.unsupported }
    // DBD, all current mode pages; the four-byte header suffices for WP/DPOFUA.
    let mode = try t.run([0x1a, 8, 0x3f, 0, 4, 0], .input(4))
    guard mode.count == 4, mode[0] >= 3 else { throw StorageError.unsupported }
    let capabilities =
      !optical && mode[2] & 0x80 == 0 && inquiry[2] >= 5
      ? try Self.blockCapabilities(&t)
      : (discard: UInt32(0), zero: UInt32(0), writeSame10: false, writeSame16: false)
    self.blocks = last + 1
    self.blockBytes = Int(size)
    self.readOnly = optical || mode[2] & 0x80 != 0
    self.forceUnitAccess = mode[2] & 0x10 != 0
    maxDiscardBlocks = capabilities.discard
    maxZeroBlocks = capabilities.zero
    writeSame10 = capabilities.writeSame10
    writeSame16 = capabilities.writeSame16
    self.transport = consume t
  }

  // Only enable UNMAP when both provisioning and block-limits pages say
  // that a single non-empty descriptor is supported. WRITE SAME is separate:
  // it is enabled only when REPORT SUPPORTED OPERATION CODES positively says
  // the command is supported, with the block-limits page's maximum when the
  // page carries one. Never infer either capability from a device's capacity
  // or media type.
  private static func blockCapabilities(_ t: inout any SCSICommandTransport) throws -> (
    discard: UInt32, zero: UInt32, writeSame10: Bool, writeSame16: Bool
  ) {
    func page(_ code: UInt8, _ t: inout any SCSICommandTransport) throws -> [UInt8]? {
      do {
        let data = try t.run([0x12, 1, code, 0, 255, 0], .input(255))
        guard data.count >= 4, data[0] == 0, data[1] == code else { return nil }
        let end = 4 + (Int(data[2]) << 8 | Int(data[3]))
        guard end <= data.count else { return nil }
        return Array(data.prefix(end))
      } catch StorageError.commandFailed {
        guard try Self.sense(&t) == 5 else { throw StorageError.commandFailed }
        return nil
      }
    }
    guard let supported = try page(0, &t)?.dropFirst(4), supported.contains(0xb0)
    else { return (0, 0, false, false) }
    var provision: [UInt8]?
    if supported.contains(0xb2) { provision = try page(0xb2, &t) }
    guard let limits = try page(0xb0, &t) else { return (0, 0, false, false) }

    var discard: UInt32 = 0
    if let provision, provision.count >= 8, provision[5] & 0x80 != 0,
      limits.count >= 28, big(limits[24..<28]) > 0
    {
      discard = UInt32(big(limits[20..<24]))
    }

    // The sixteen-byte form is preferred: it reaches the whole capacity of a
    // large disk. Ask about the ten-byte form only when the first is absent.
    let writeSame16 = try supportsOperation(0x93, commandBytes: 16, &t)
    let writeSame10 = writeSame16 ? false : try supportsOperation(0x41, commandBytes: 10, &t)
    guard writeSame16 || writeSame10 else { return (discard, 0, false, false) }
    let encodedCeiling: UInt64 = writeSame16 ? 0x7f_ffff : 0xffff
    // A zero maximum in the block-limits page means the device stated no
    // tighter bound; the command encoding (and a conservative long-command
    // ceiling for the sixteen-byte form) remains the bound.
    let stated = limits.count >= 44 ? big(limits[36..<44]) : 0
    let ceiling = stated == 0 ? encodedCeiling : min(stated, encodedCeiling)
    return (discard, UInt32(min(ceiling, UInt64(UInt32.max))), writeSame10, writeSame16)
  }

  /// REPORT SUPPORTED OPERATION CODES, one-command format. Only the exact
  /// "supported" answer is positive evidence; an illegal request simply means
  /// the target cannot say, which is no evidence.
  private static func supportsOperation(
    _ opcode: UInt8, commandBytes: Int, _ t: inout any SCSICommandTransport
  ) throws -> Bool {
    let answerBytes = 4 + commandBytes
    var cdb = [UInt8](repeating: 0, count: 12)
    cdb[0] = 0xa3
    cdb[1] = 0x0c
    cdb[2] = 1
    cdb[3] = opcode
    let length = bytes(UInt64(answerBytes), 4)
    for index in 0..<4 { cdb[6 + index] = length[index] }
    do {
      let answer = try t.run(cdb, .input(answerBytes))
      return answer.count >= 2 && answer[1] & 3 == 3
    } catch StorageError.commandFailed {
      guard try Self.sense(&t) == 5 else { throw StorageError.commandFailed }
      return false
    }
  }

  private static func senseKey(_ sense: [UInt8]) -> UInt8? {
    guard sense.count >= 8 else { return nil }
    switch sense[0] & 0x7f {
    case 0x70, 0x71: return sense[2] & 15
    case 0x72, 0x73: return sense[1] & 15
    default: return nil
    }
  }

  private static func sense(_ t: inout any SCSICommandTransport) throws -> UInt8? {
    if let automatic = t.automaticSense, !automatic.isEmpty { return senseKey(automatic) }
    return senseKey(try t.run([3, 0, 0, 0, 18, 0], .input(18)))
  }

  private func prepare(_ lba: UInt64, _ count: UInt32, write: Bool, fua: Bool) throws -> (
    [UInt8], Int
  ) {
    guard !offline else { throw StorageError.detached }
    guard count > 0, lba < blocks, UInt64(count) <= blocks - lba,
      count <= transport.transferLimit / blockBytes
    else { throw StorageError.bounds }
    guard !write || !readOnly else { throw StorageError.readOnly }
    guard !fua || forceUnitAccess else { throw StorageError.unsupported }
    let flags: UInt8 = fua ? 8 : 0
    let cmd: [UInt8]
    if lba + UInt64(count) - 1 <= UInt32.max, count <= UInt16.max {
      cmd = [write ? 0x2a : 0x28, flags] + bytes(lba, 4) + [0] + bytes(UInt64(count), 2) + [0]
    } else {
      cmd = [write ? 0x8a : 0x88, flags] + bytes(lba, 8) + bytes(UInt64(count), 4) + [0, 0]
    }
    return (cmd, Int(count) * blockBytes)
  }

  private mutating func issue(_ cmd: [UInt8], _ transfer: Transfer) throws -> [UInt8] {
    guard !offline else { throw StorageError.detached }
    do { return try transport.run(cmd, transfer) } catch StorageError.commandFailed {
      // A media change invalidates the cached capacity and write permissions.
      let key = try? Self.sense(&transport)
      if key == nil || key == 2 || key == 6 || key == 7 { offline = true }
      throw StorageError.commandFailed
    }
  }

  public mutating func read(lba: UInt64, blocks count: UInt32) throws -> [UInt8] {
    let (cmd, n) = try prepare(lba, count, write: false, fua: false)
    let data = try issue(cmd, .input(n))
    guard data.count == n else { throw StorageError.shortTransfer }
    return data
  }
  public mutating func write(lba: UInt64, blocks count: UInt32, data: [UInt8], fua: Bool = false)
    throws
  {
    let (cmd, n) = try prepare(lba, count, write: true, fua: fua)
    guard data.count == n else { throw StorageError.bounds }
    _ = try issue(cmd, .output(data))
  }
  public mutating func flush() throws {
    // A unit this driver can never write has nothing of the driver's in its
    // cache: the synchronize is a no-op rather than a command read-only
    // media can refuse.
    guard !readOnly else { return }
    _ = try issue([0x35] + [UInt8](repeating: 0, count: 9), .none)
  }
  /// Zero a range with one WRITE SAME command. The data phase is exactly one
  /// zero logical block whatever the range's length; the command's own block
  /// count carries the repetition. As everywhere in this driver, a command
  /// whose outcome is unknown is never replayed.
  public mutating func zero(lba: UInt64, blocks count: UInt32) throws {
    guard !offline else { throw StorageError.detached }
    guard !readOnly else { throw StorageError.readOnly }
    guard maxZeroBlocks != 0 else { throw StorageError.unsupported }
    guard count != 0, count <= maxZeroBlocks, lba < blocks, UInt64(count) <= blocks - lba
    else { throw StorageError.bounds }
    let command: [UInt8]
    if writeSame16 {
      command = [0x93, 0] + bytes(lba, 8) + bytes(UInt64(count), 4) + [0, 0]
    } else {
      guard writeSame10, lba + UInt64(count) - 1 <= UInt32.max
      else { throw StorageError.unsupported }
      command = [0x41, 0] + bytes(lba, 4) + [0] + bytes(UInt64(count), 2) + [0]
    }
    _ = try issue(command, .output([UInt8](repeating: 0, count: blockBytes)))
  }
  public mutating func discard(lba: UInt64, blocks count: UInt32) throws {
    guard !offline else { throw StorageError.detached }
    guard !readOnly else { throw StorageError.readOnly }
    guard maxDiscardBlocks != 0 else { throw StorageError.unsupported }
    guard count != 0, count <= maxDiscardBlocks, lba < blocks, UInt64(count) <= blocks - lba
    else { throw StorageError.bounds }
    let range = bytes(lba, 8) + bytes(UInt64(count), 4) + [0, 0, 0, 0]
    _ = try issue([0x42, 0, 0, 0, 0, 0, 0, 0, 24, 0], .output([0, 22, 0, 16, 0, 0, 0, 0] + range))
  }
}

private func big(_ a: ArraySlice<UInt8>) -> UInt64 { a.reduce(0) { $0 << 8 | UInt64($1) } }
private func bytes(_ x: UInt64, _ count: Int) -> [UInt8] {
  (0..<count).reversed().map { UInt8(truncatingIfNeeded: x >> ($0 * 8)) }
}
