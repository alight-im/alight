/// What one logical unit of a mass-storage interface is, as its INQUIRY
/// answer reports it. A multi-LUN device — a card reader, a composite
/// stick with a CD-ROM emulation unit — numbers its units from zero to the
/// maximum GET MAX LUN returns, and every number in between answers
/// INQUIRY: which kind of device it is, or that nothing is there.
public enum USBStorageUnitKind: Equatable, Sendable {
  /// No device at this logical unit: INQUIRY's peripheral qualifier says
  /// nothing is or can be connected here (or the peripheral device type is
  /// the no-device type), or the unit refuses INQUIRY itself with
  /// ILLEGAL REQUEST.
  case absent
  /// A direct-access block device: the kind `USBDisk` serves.
  case directAccess
  /// An optical drive (CD, DVD or BD media). `USBDisk` serves it as a
  /// read-only block device of its medium's geometry: writing recordable
  /// optical media is the MMC command set's own write model, not the
  /// direct-access writes this package issues.
  case optical
  /// A device of another peripheral device type (a tape, a media
  /// changer): present, but nothing this package serves. The value is the
  /// peripheral device type.
  case other(UInt8)
}

/// The logical units of one mass-storage interface, scanned once when the
/// interface is claimed. The scan asks every unit for its INQUIRY answer
/// and nothing more: whether a direct-access unit then becomes a disk —
/// whether it has a medium, what its geometry is — is `USBDisk`'s bring-up,
/// which runs per unit. The SCSI command contract stays serialized across
/// all of a interface's units: the one worker the interface's composition
/// is built around owns every disk it makes, so two units never have a
/// command on the wire at once, however many there are.
public struct USBMassStorageUnits: Equatable, Sendable {
  /// The answer GET MAX LUN gave: the highest logical-unit number the
  /// device has. A device that STALLs the request has unit zero only.
  public let maximumLUN: UInt8
  /// What each unit answered, indexed by logical-unit number; the count is
  /// `maximumLUN + 1`.
  public let units: [USBStorageUnitKind]
  /// The numbers of the units that are direct-access block devices, in
  /// unit order.
  public var directAccessLUNs: [UInt8] {
    units.enumerated().compactMap { $0.element == .directAccess ? UInt8($0.offset) : nil }
  }

  /// The numbers of the units `USBDisk` serves, direct-access and optical,
  /// in unit order.
  public var diskLUNs: [UInt8] {
    units.enumerated().compactMap {
      $0.element == .directAccess || $0.element == .optical ? UInt8($0.offset) : nil
    }
  }

  /// Scan a Bulk-Only interface. A device whose maximum is fifteen or more
  /// is outside what the transport's four-bit unit field carries and is
  /// refused rather than truncated.
  public init(pipes: any USBStoragePipes, interface: BulkInterface) throws {
    let maximum = try pipes.getMaxLUN(interface: interface.number) ?? 0
    guard maximum < 16 else { throw StorageError.lun }
    var scanned: [USBStorageUnitKind] = []
    scanned.reserveCapacity(Int(maximum) + 1)
    for lun in 0...maximum {
      var transport: any SCSICommandTransport = try BulkOnly(pipes, interface, lun: lun)
      scanned.append(try Self.probe(&transport))
    }
    maximumLUN = maximum
    units = scanned
  }

  /// Scan over transports made per logical unit, the form a UAS
  /// composition uses: each unit's transport carries the unit in every
  /// information unit it sends, so the scan is the same commands over a
  /// transport constructed for the unit. `makeTransport` must return a
  /// fresh serialized transport for the unit it is given.
  static func scan(
    maximumLUN: UInt8, makeTransport: (UInt8) throws -> any SCSICommandTransport
  ) throws -> USBMassStorageUnits {
    var scanned: [USBStorageUnitKind] = []
    scanned.reserveCapacity(Int(maximumLUN) + 1)
    for lun in 0...maximumLUN {
      var transport = try makeTransport(lun)
      scanned.append(try probe(&transport))
    }
    return USBMassStorageUnits(maximumLUN: maximumLUN, units: scanned)
  }

  /// Scan a UAS interface. REPORT LUNS is target discovery rather than a
  /// guess at every possible unit number: only complete, unique peripheral
  /// unit addresses in the interoperable `[0, unit, 0, 0, 0, 0, 0, 0]`
  /// form are accepted. The reported units are then probed through
  /// per-unit transports supplied by the caller; absent entries below the
  /// highest reported unit keep the same shape as a Bulk-Only scan.
  static func scanUAS(
    probe probeTransport: inout any SCSICommandTransport,
    makeTransport: (UInt8) throws -> any SCSICommandTransport
  ) throws -> USBMassStorageUnits {
    let reported = try reportLUNs(&probeTransport)
    guard let maximum = reported.max() else { throw StorageError.malformed }
    var scanned = [USBStorageUnitKind](repeating: .absent, count: Int(maximum) + 1)
    for lun in reported {
      var transport = try makeTransport(lun)
      scanned[Int(lun)] = try probe(&transport)
    }
    return USBMassStorageUnits(maximumLUN: maximum, units: scanned)
  }

  /// REPORT LUNS over a serialized transport. The allocation covers every
  /// peripheral-addressed unit the eight-byte form here can carry, so a
  /// list that does not fit it is outside this driver's addressing model
  /// rather than something to truncate. Unlike a block read, an underflow
  /// is normal; the list length and the bytes actually transferred must
  /// still agree exactly, because a partial list cannot be scanned safely.
  static func reportLUNs(_ transport: inout any SCSICommandTransport) throws -> [UInt8] {
    let allocation = min(8 + 256 * 8, transport.transferLimit)
    guard allocation >= 16 else { throw StorageError.unsupported }
    var cdb = [UInt8](repeating: 0, count: 12)
    cdb[0] = 0xa0
    cdb[6] = UInt8((allocation >> 24) & 0xff)
    cdb[7] = UInt8((allocation >> 16) & 0xff)
    cdb[8] = UInt8((allocation >> 8) & 0xff)
    cdb[9] = UInt8(allocation & 0xff)
    let data = try transport.run(cdb, .input(allocation))
    guard data.count >= 8 else { throw StorageError.shortTransfer }
    let length = data[0..<4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    guard length > 0, length % 8 == 0, length <= UInt64(allocation - 8),
      data.count == 8 + Int(length), data[4..<8].allSatisfy({ $0 == 0 })
    else { throw StorageError.malformed }
    var units: [UInt8] = []
    for offset in stride(from: 8, to: data.count, by: 8) {
      let lun = data[offset + 1]
      guard data[offset] == 0,
        data[(offset + 2)..<(offset + 8)].allSatisfy({ $0 == 0 }), !units.contains(lun)
      else { throw StorageError.malformed }
      units.append(lun)
    }
    return units
  }

  private init(maximumLUN: UInt8, units: [USBStorageUnitKind]) {
    self.maximumLUN = maximumLUN
    self.units = units
  }

  /// One unit's INQUIRY over its serialized transport. Only the first
  /// answer byte decides: the peripheral qualifier in its high bits says
  /// whether the device the type names is connected at all, the peripheral
  /// device type in its low bits what it is.
  static func probe(_ transport: inout any SCSICommandTransport) throws -> USBStorageUnitKind {
    let inquiry: [UInt8]
    do {
      inquiry = try transport.run([0x12, 0, 0, 0, 36, 0], .input(36))
    } catch StorageError.commandFailed {
      // A unit the device does not implement at all can refuse even
      // INQUIRY; ILLEGAL REQUEST is the sense that means the unit is not
      // there. Any other refusal is the device misbehaving, not an
      // absence.
      guard try sense(&transport) == 5 else { throw StorageError.commandFailed }
      return .absent
    }
    guard inquiry.count >= 1 else { throw StorageError.shortTransfer }
    let qualifier = inquiry[0] >> 5
    let type = inquiry[0] & 0x1f
    guard qualifier == 0, type != 0x1f else { return .absent }
    switch type {
    case 0: return .directAccess
    case 5: return .optical
    default: return .other(type)
    }
  }

  private static func sense(_ transport: inout any SCSICommandTransport) throws -> UInt8? {
    if let automatic = transport.automaticSense, !automatic.isEmpty {
      return senseKey(automatic)
    }
    return senseKey(try transport.run([3, 0, 0, 0, 18, 0], .input(18)))
  }

  private static func senseKey(_ sense: [UInt8]) -> UInt8? {
    guard sense.count >= 8 else { return nil }
    switch sense[0] & 0x7f {
    case 0x70, 0x71: return sense[2] & 15
    case 0x72, 0x73: return sense[1] & 15
    default: return nil
    }
  }
}
