import TarwinBlockWire
import TarwinIPC

func unitLimits(
  _ descriptor: [UInt8], _ lun: UInt8, mode: UInt8 = 0, discard: Bool = false,
  zero: Bool = false
) throws -> BlockLimits {
  guard descriptor.count >= 19, Int(descriptor[0]) == descriptor.count, descriptor[1] == 2,
    descriptor[2] == lun, descriptor[3] == 1, (9...12).contains(descriptor[10]), descriptor[5] <= 2,
    let limits = BlockLimits(
      capacity: descriptor.be(11, 8), blockBytes: 1 << descriptor[10], maxVectors: 32,
      flush: true, fua: mode & 0x10 != 0, discard: discard, zero: zero,
      readOnly: descriptor[5] != 0 || mode & 0x80 != 0)
  else { throw UFSError.configuration }
  return limits
}

/// UNMAP(10) with one block descriptor. The parameter list lives in the
/// private control slice of the command page; no client buffer is mapped.
func unmapPayload(lba: UInt64, blocks: UInt32) -> (cdb: [UInt8], list: [UInt8]) {
  var cdb = [UInt8](repeating: 0, count: 16)
  cdb[0] = 0x42
  cdb.field(7, 24, 2, big: true)
  var list = [UInt8](repeating: 0, count: 24)
  list.field(0, 22, 2, big: true)
  list.field(2, 16, 2, big: true)
  list.field(8, lba, 8, big: true)
  list.field(16, UInt64(blocks), 4, big: true)
  return (cdb, list)
}

/// WRITE SAME(16) with NDOB set: the device writes zeros and no data-out
/// buffer crosses the transport at all.
func writeSameZeroCommand(lba: UInt64, blocks: UInt32) -> [UInt8] {
  var cdb = [UInt8](repeating: 0, count: 16)
  cdb[0] = 0x93
  cdb[1] = 1  // NDOB: no data-out buffer; the written logical block is zeros.
  cdb.field(2, lba, 8, big: true)
  cdb.field(10, UInt64(blocks), 4, big: true)
  return cdb
}

struct ProvisioningLimits: Equatable {
  var unmapBlocks: UInt32 = 0
  var writeSameBlocks: UInt32 = 0
}

/// The Block Limits VPD page bounds one UNMAP descriptor's LBA count and
/// one WRITE SAME command. Offsets include the four-byte VPD header: UNMAP
/// maxima are at bytes 20 and 24, and the eight-byte WRITE SAME maximum at
/// byte 36. A successful INQUIRY returning another page is device evidence
/// that cannot be trusted.
func provisioningLimits(_ data: [UInt8]) throws -> ProvisioningLimits {
  guard data.count >= 4, data[1] == 0xb0 else { throw UFSError.malformed }
  let length = data.be(2, 2)
  guard length + 4 <= UInt64(data.count) else { throw UFSError.malformed }
  var limits = ProvisioningLimits()
  if length >= 24 {
    let lbaCount = data.be(20, 4)
    let descriptors = data.be(24, 4)
    if lbaCount != 0, descriptors != 0 { limits.unmapBlocks = UInt32(lbaCount) }
  }
  if length >= 40 {
    limits.writeSameBlocks = UInt32(min(data.be(36, 8), UInt64(UInt32.max)))
  }
  return limits
}

/// Whether the Logical Block Provisioning VPD page says WRITE SAME(16)
/// with UNMAP is implemented. That is exact evidence that WRITE SAME(16)
/// exists; the zeroing command here does not set its UNMAP bit.
func provisioningWriteSame16(_ data: [UInt8]) throws -> Bool {
  guard data.count >= 4, data[1] == 0xb2, data.be(2, 2) >= 4,
    data.be(2, 2) + 4 <= UInt64(data.count)
  else {
    throw UFSError.malformed
  }
  return data[5] & 0x40 != 0
}

/// REPORT SUPPORTED OPERATION CODES, one-command form, for WRITE SAME(16).
func reportWriteSame16Command() -> [UInt8] {
  var cdb = [UInt8](repeating: 0, count: 16)
  cdb[0] = 0xa3  // MAINTENANCE IN
  cdb[1] = 0x0c  // REPORT SUPPORTED OPERATION CODES
  cdb[2] = 1  // one command, opcode only
  cdb[3] = 0x93
  cdb.field(6, 20, 4, big: true)
  return cdb
}

/// Whether a one-command report is exact evidence of WRITE SAME(16). The
/// sixteen-byte CDB usage mask follows the four-byte header when supported.
func writeSame16Reported(_ data: [UInt8]) throws -> Bool {
  guard data.count >= 4 else { throw UFSError.malformed }
  guard data[1] & 3 == 3 else { return false }
  guard data.be(2, 2) == 16, data[4] == 0x93 else { throw UFSError.malformed }
  return true
}

private func query(_ t: Transfer, op: UInt8, id: UInt8, index: UInt8 = 0) throws -> [UInt8] {
  var req = [UInt8](repeating: 0, count: 32)
  req[0] = 0x16
  req[5] = op == 6 ? 0x81 : 1
  req[12] = op
  req[13] = id
  req[14] = index
  if op == 1 { req[19] = 0xff }
  let r = try t.sync(req, expect: 0x36)
  guard r[6] == 0 else { throw UFSError.command }
  guard r[12..<16] == req[12..<16], r[5] == req[5], r.be(18, 2) == r.be(10, 2) else {
    throw UFSError.malformed
  }
  return r
}

private func descriptor(_ t: Transfer, id: UInt8, index: UInt8 = 0) throws -> [UInt8] {
  let r = try query(t, op: 1, id: id, index: index)
  let n = Int(r.be(10, 2))
  guard (2...255).contains(n), Int(r[32]) == n, r[33] == id else { throw UFSError.malformed }
  return Array(r[32..<32 + n])
}

/// Read one 32-bit device attribute. Attribute replies carry no data
/// segment; the 32-bit value occupies the query value word rather than the
/// descriptor area used by discovery.
private func readAttribute(_ t: Transfer, id: UInt8, index: UInt8 = 0) throws -> UInt32 {
  var req = [UInt8](repeating: 0, count: 32)
  req[0] = 0x16
  req[5] = 1  // standard read request
  req[12] = 3  // READ ATTRIBUTE
  req[13] = id
  req[14] = index
  let r = try t.sync(req, expect: 0x36)
  guard r[6] == 0 else { throw UFSError.command }
  guard r[12..<16] == req[12..<16], r[5] == req[5], r.be(18, 2) == r.be(10, 2)
  else { throw UFSError.malformed }
  return UInt32(r.be(20, 4))
}

/// START STOP UNIT carrying a UFS power condition in byte four. IMMED stays
/// clear: completion is positive evidence that the requested device power
/// transition is complete, not merely accepted for later execution.
func startStopPowerCommand(_ mode: UFSDevicePowerMode) -> [UInt8] {
  var cdb = [UInt8](repeating: 0, count: 16)
  cdb[0] = 0x1b
  cdb[4] = mode.rawValue << 4
  return cdb
}

func scsiRequest(lun: UInt8, cdb: [UInt8], bytes: UInt32 = 0, read: Bool = false) -> [UInt8] {
  precondition(cdb.count == 16)
  var req = [UInt8](repeating: 0, count: 32)
  req[0] = 1
  req[1] = bytes == 0 ? 0 : read ? 0x40 : 0x20
  req[2] = lun
  req.field(12, UInt64(bytes), 4, big: true)
  req.replaceSubrange(16..<32, with: cdb)
  return req
}
func diskCommand(_ r: BlockRequest) throws -> [UInt8] {
  var cdb = [UInt8](repeating: 0, count: 16)
  switch r.op {
  case .flush: cdb[0] = 0x35
  case .read, .write, .fua:
    if r.op == .fua { cdb[1] = 8 }
    guard r.blocks <= UInt32.max else { throw UFSError.configuration }
    if r.lba + (r.blocks - 1) <= UInt32.max, r.blocks <= UInt16.max {
      cdb[0] = r.op == .read ? 0x28 : 0x2a
      cdb.field(2, r.lba, 4, big: true)
      cdb.field(7, r.blocks, 2, big: true)
    } else {
      cdb[0] = r.op == .read ? 0x88 : 0x8a
      cdb.field(2, r.lba, 8, big: true)
      cdb.field(10, r.blocks, 4, big: true)
    }
  default: throw UFSError.configuration
  }
  return cdb
}

func scsiSuccess(_ r: [UInt8]) -> Bool {
  r[6] == 0 && r[7] == 0 && r[1] & 0x40 == 0
}

func exactSCSISuccess(_ r: [UInt8]) -> Bool {
  scsiSuccess(r) && r.be(12, 4) == 0
}

/// Bytes actually returned by a successful variable-length data-in command.
/// Underflow is normal for INQUIRY pages and one-command operation reports;
/// bytes outside the transferred prefix are transport padding and must not be
/// interpreted as device data.
func transferredSCSIData(_ r: [UInt8], _ data: [UInt8]) throws -> [UInt8] {
  let residual = r.be(12, 4)
  guard residual <= UInt64(data.count) else { throw UFSError.malformed }
  return Array(data.prefix(data.count - Int(residual)))
}
private func senseKey(_ r: [UInt8]) -> UInt8? {
  guard r[7] == 2, r.be(32, 2) >= 3, r.be(10, 2) >= r.be(32, 2) + 2 else { return nil }
  switch r[34] & 0x7f {
  case 0x70, 0x71: return r[36] & 15
  case 0x72, 0x73: return r[35] & 15
  default: return nil
  }
}
func validateCapacity(_ limits: BlockLimits, _ data: [UInt8]) throws {
  guard data.count == 32, data.be(0, 8) == limits.capacity - 1,
    data.be(8, 4) == UInt64(limits.blockBytes), data[12] & 1 == 0
  else { throw UFSError.configuration }
}

/// One polled block queue owning every configured legacy transfer slot.
/// Ordinary commands may be outstanding in independent slots; flush remains
/// a full durability barrier. Retain every DMA grant until its keyed
/// completion or a positive controller and IOMMU drain.
public final class UFSController {
  public let limits: BlockLimits, epoch: UInt64, lun: UInt8
  /// Blocks per single-range UNMAP command, from the Block Limits VPD page.
  /// Zero when provisioning is not advertised. Split larger requests above.
  public let maxDiscardBlocks: UInt32
  /// Blocks per WRITE SAME(16) zero command, from the Block Limits VPD page.
  /// Zero when WRITE SAME is not advertised. Split larger requests above.
  public let maxZeroBlocks: UInt32
  private let transfer: Transfer
  /// Live block token by hardware slot. The legacy slots complete
  /// independently, so completions are keyed by request identifier and may
  /// leave the device out of submission order.
  private var tokens: [Int: UInt64] = [:]
  /// The conservative flush barrier: a flush starts only on an idle device,
  /// and nothing later is admitted until that flush completes.
  private var flushSlots: Set<Int> = []
  /// Exact original publication evidence used by fatal-fault recovery. The
  /// copied ring record names immutable kernel-retained DMA grants; replay
  /// order is the order in which this controller first rang the hardware,
  /// not the order in which independent legacy slots completed.
  private struct ReplayEntry {
    let record: RingRecord
    let sequence: UInt64
  }
  private var replayEntries: [Int: ReplayEntry] = [:]
  private var replaySequence: UInt64 = 0
  private var replaying = false
  /// A partial recovery cannot admit ordinary polling or new work: older
  /// writes may be absent while younger ones are live. `recoverFromFatalFault`
  /// remains admitted so it can positively clear the hardware and restart the
  /// complete ordered replay.
  private var recoveryBroken = false
  private init(
    _ transfer: Transfer, _ limits: BlockLimits, _ epoch: UInt64, _ lun: UInt8, discard: UInt32,
    zero: UInt32
  ) {
    self.transfer = transfer
    self.limits = limits
    self.epoch = epoch
    self.lun = lun
    maxDiscardBlocks = discard
    maxZeroBlocks = zero
  }
  public static func start(
    _ io: any UFSAccess, pages: UFSPages, lun: UInt8, epoch: UInt64, timeoutNs: UInt64
  ) throws -> UFSController {
    guard lun < 0x80 else { throw UFSError.configuration }
    return try start(io, pages: pages, epoch: epoch, timeoutNs: timeoutNs) { units in
      units.contains(lun) ? lun : nil
    }
  }
  public static func start(
    _ io: any UFSAccess, pages: UFSPages, epoch: UInt64, timeoutNs: UInt64,
    select: ([UInt8]) -> UInt8?
  ) throws -> UFSController {
    guard epoch != 0 else { throw UFSError.configuration }
    let t = Transfer(io, pages, timeoutNs)
    do {
      try t.startLink()
      return try discover(t, epoch: epoch, select: select)
    } catch let cause as UFSError {
      guard t.claimed else { throw cause }
      guard cause == .configuration || cause == .command else {
        throw UFSStartupQuarantine(cause: cause, stopFailure: nil)
      }
      do { try t.stop() } catch let failure as UFSError {
        throw UFSStartupQuarantine(cause: cause, stopFailure: failure)
      }
      throw cause
    }
  }
  private static func discover(
    _ t: Transfer, epoch: UInt64, select: ([UInt8]) -> UInt8?
  ) throws -> UFSController {
    let io = t.io
    let nop = try t.sync(.init(repeating: 0, count: 32), expect: 0x20)
    guard nop[6] == 0 else { throw UFSError.command }
    _ = try query(t, op: 6, id: 1)
    let start = io.nowNs()
    while try query(t, op: 5, id: 1).be(20, 4) != 0 {
      guard io.nowNs() &- start < t.timeoutNs else { throw UFSError.timeout }
      io.pause()
    }
    let device = try descriptor(t, id: 0)
    guard device.count >= 18, device[6] > 0, device.be(16, 2) >> 8 == 4 else {
      throw UFSError.configuration
    }
    let units = try reportUnits(t, expected: device[6])
    guard let lun = select(units), units.contains(lun) else {
      throw UFSError.configuration
    }
    let unit = try descriptor(t, id: 2, index: lun)
    if unit[6] != 0 { t.limitSlots(Int(unit[6])) }
    let geometry = try unitLimits(unit, lun)
    // A fresh LU can report Unit Attention on the first TEST UNIT READY.
    let ready = scsiRequest(lun: lun, cdb: .init(repeating: 0, count: 16))
    var status = try t.sync(ready, expect: 0x21)
    if senseKey(status) == 6 {
      status = try t.sync(ready, expect: 0x21)
    }
    guard exactSCSISuccess(status) else { throw UFSError.command }
    var cdb = [UInt8](repeating: 0, count: 16)
    cdb[0] = 0x9e
    cdb[1] = 0x10
    cdb[13] = 32
    let capacity = try t.readControl(lun: lun, cdb: cdb, bytes: 32)
    guard exactSCSISuccess(capacity.response) else { throw UFSError.command }
    try validateCapacity(geometry, capacity.data)
    // MODE SENSE(10) caching page; only its eight-byte header is required.
    cdb = [UInt8](repeating: 0, count: 16)
    cdb[0] = 0x5a
    cdb[1] = 8
    cdb[2] = 8
    cdb[8] = 8
    let mode = try t.readControl(lun: lun, cdb: cdb, bytes: 8)
    let flags: UInt8
    if exactSCSISuccess(mode.response) {
      guard mode.data.be(0, 2) >= 6 else { throw UFSError.malformed }
      flags = mode.data[3]
    } else if senseKey(mode.response) == 5 {
      flags = 0
    } else {
      throw UFSError.command
    }
    var maxDiscard: UInt32 = 0
    var maxZero: UInt32 = 0
    // INQUIRY EVPD Block Limits bounds UNMAP and WRITE SAME. WRITE SAME is
    // ordinary block zeroing rather than provisioning, so the page is read
    // whether or not READ CAPACITY(16) reports LBPME. A target that rejects
    // the page with illegal request advertises neither bound.
    cdb = [UInt8](repeating: 0, count: 16)
    cdb[0] = 0x12
    cdb[1] = 1
    cdb[2] = 0xb0
    cdb.field(3, 64, 2, big: true)
    let vpd = try t.readControl(lun: lun, cdb: cdb, bytes: 64)
    if scsiSuccess(vpd.response) {
      let provisioning = try provisioningLimits(transferredSCSIData(vpd.response, vpd.data))
      if capacity.data[14] & 0x80 != 0 { maxDiscard = provisioning.unmapBlocks }
      maxZero = provisioning.writeSameBlocks
      if maxZero == 0 {
        // A zero maximum is not a refusal: it is the absence of a reported
        // bound. Use explicit command evidence before advertising it. The
        // provisioning page can say WRITE SAME(16) exists; when it cannot,
        // REPORT SUPPORTED OPERATION CODES answers for the opcode itself.
        var evidenced = false
        if capacity.data[14] & 0x80 != 0 {
          cdb = [UInt8](repeating: 0, count: 16)
          cdb[0] = 0x12
          cdb[1] = 1
          cdb[2] = 0xb2
          cdb.field(3, 8, 2, big: true)
          let logicalBlockProvisioning = try t.readControl(lun: lun, cdb: cdb, bytes: 8)
          if scsiSuccess(logicalBlockProvisioning.response) {
            evidenced = try provisioningWriteSame16(
              transferredSCSIData(
                logicalBlockProvisioning.response, logicalBlockProvisioning.data))
          } else if senseKey(logicalBlockProvisioning.response) != 5 {
            throw UFSError.command
          }
        }
        if !evidenced {
          let report = try t.readControl(
            lun: lun, cdb: reportWriteSame16Command(), bytes: 20)
          if scsiSuccess(report.response) {
            // Unsupported commands commonly return only the four-byte header,
            // leaving a residual. A positive answer must include the whole
            // sixteen-byte CDB usage mask; otherwise the reply is malformed.
            evidenced = try writeSame16Reported(
              transferredSCSIData(report.response, report.data))
          } else if senseKey(report.response) != 5 {
            throw UFSError.command
          }
        }
        // Devices have existed whose WRITE SAME(16) implementation cannot
        // cross 0xffff blocks even when the SCSI length field is wider. When
        // no explicit bound is reported, use that interoperable cap.
        if evidenced { maxZero = 0xffff }
      }
    } else if senseKey(vpd.response) != 5 {
      throw UFSError.command
    }
    return UFSController(
      t,
      try unitLimits(
        unit, lun, mode: flags, discard: maxDiscard != 0, zero: maxZero != 0),
      epoch, lun, discard: maxDiscard, zero: maxZero)
  }
  /// Whether the serialized driver has positive evidence that the UniPro
  /// link is in Hibern8. Automatic-entry interrupt evidence is folded into
  /// this state before the next submission or poll.
  public var linkIsHibern8: Bool { transfer.linkHibern8 }

  /// Read the device's current bPowerMode attribute. Like every synchronous
  /// control exchange in this legacy-slot transport, the read is admitted
  /// only while no block command is live; the transport does not multiplex a
  /// synchronous control reply against unrelated slot completions.
  public func readDevicePowerMode() throws -> UFSDevicePowerMode {
    guard tokens.isEmpty else { throw UFSError.busy }
    let value = try readAttribute(transfer, id: 2)
    guard value <= UInt32(UInt8.max), let mode = UFSDevicePowerMode(rawValue: UInt8(value))
    else { throw UFSError.malformed }
    return mode
  }

  /// Move the whole UFS device to one exact power mode through START STOP
  /// UNIT on the device well-known logical unit. The command is synchronous
  /// and IMMED is clear, so a successful return is terminal device evidence.
  /// The caller must drain all block work first; power change behind live DMA
  /// or command ownership is never attempted.
  public func setDevicePowerMode(_ mode: UFSDevicePowerMode) throws {
    guard tokens.isEmpty else { throw UFSError.busy }
    let status = try transfer.sync(
      scsiRequest(lun: 0xd0, cdb: startStopPowerCommand(mode)), expect: 0x21)
    guard exactSCSISuccess(status) else { throw UFSError.command }
  }

  /// Enter UniPro Hibern8 after the transfer list is idle. Successful return
  /// means the final host/device hibernate effect was observed. While in
  /// Hibern8 ordinary block submission refuses with `UFSError.suspended` and
  /// never rings a UTP doorbell.
  public func enterHibern8() throws {
    guard tokens.isEmpty else { throw UFSError.busy }
    try transfer.enterHibern8()
  }

  /// Leave UniPro Hibern8 and wait for the final exit effect before any UTP
  /// work can be admitted. Calling this while the link is already active is
  /// an exact no-op.
  public func exitHibern8() throws {
    try transfer.exitHibern8()
  }

  /// Program or disable controller auto-Hibern8. Support is proven from the
  /// controller capability register and the exact encoded value is read back;
  /// a controller that drops or rewrites the value is faulty rather than a
  /// controller with a different policy.
  public func configureAutoHibern8(_ setting: UFSAutoHibern8) throws {
    try transfer.configureAutoHibern8(setting)
  }

  /// Read the endpoints' maximum link capabilities and form the fastest
  /// complete mode they both advertise. The host transmit direction is bound
  /// by the peer's receive capability, exactly as the UniPro direction
  /// contract requires. No partial or asymmetric lane shape is invented.
  public func probeMaximumLinkPowerMode() throws -> UFSLinkPowerMode {
    guard tokens.isEmpty else { throw UFSError.busy }
    return try transfer.probeMaximumLinkPowerMode()
  }

  /// Change the UniPro link to a complete caller-admitted power mode. All
  /// gear, lane, termination, series and timeout attributes are written
  /// before the asynchronous PA_PWRMODE transition; the call returns only
  /// after the final power-mode effect and PWR_LOCAL terminal status.
  public func changeLinkPowerMode(_ mode: UFSLinkPowerMode) throws {
    guard tokens.isEmpty else { throw UFSError.busy }
    try transfer.changeLinkPowerMode(mode)
  }

  /// Suspend the block device in the only safe order: complete the device
  /// power transition first and only then drop the link into Hibern8. If the
  /// Hibern8 half fails, the device-mode half is not hidden or lied about;
  /// the caller can invoke `resumePower` while the link is still active.
  public func suspendPower(deviceMode: UFSDevicePowerMode, hibern8: Bool = true) throws {
    guard deviceMode != .active else { throw UFSError.configuration }
    try setDevicePowerMode(deviceMode)
    if hibern8 { try enterHibern8() }
  }

  /// Resume in the reverse order: restore the link before issuing the device
  /// power command. START STOP UNIT is synchronous, so a successful return is
  /// positive active-device evidence rather than a merely queued transition.
  public func resumePower() throws {
    try exitHibern8()
    try setDevicePowerMode(.active)
  }

  /// Recover live block ownership after a fatal controller fault in this
  /// driver instance. The platform must still guarantee that the original DMA
  /// grants remain pinned; that is the block layer's restart contract. This
  /// method first uses UTRLCLR and a host-controller reset to gain positive
  /// evidence that the old hardware no longer owns any transfer slot, then
  /// republishes every still-uncompleted request in original doorbell order.
  ///
  /// Replay is valid for the storage contract because each already accepted
  /// request is idempotent at its logical blocks: reads and flushes may be
  /// repeated, writes rewrite the same bytes, and UNMAP/WRITE SAME repeated
  /// over the same range converges to the same medium state. The conservative
  /// flush barrier means a live flush can never have younger live work behind
  /// it. If recovery fails after a partial replay, ordinary submission and
  /// polling stay closed; retrying this method starts by clearing that partial
  /// generation again, so no request is admitted out of order or forgotten.
  public func recoverFromFatalFault(
    allows: (UInt64, UInt64, Bool) -> Bool,
    readVector: (UInt64) -> BlockDmaVector?
  ) throws {
    let backup = replayEntries
    let entries = backup.values.sorted { $0.sequence < $1.sequence }
    do {
      try transfer.resetForFatalRecovery()
      // Link/controller reset can legitimately raise one unit attention.
      // Consume and retry it exactly as discovery does before replaying data;
      // a persistent or different SCSI failure is not permission to write.
      let ready = scsiRequest(lun: lun, cdb: .init(repeating: 0, count: 16))
      var status = try transfer.sync(ready, expect: 0x21)
      if senseKey(status) == 6 { status = try transfer.sync(ready, expect: 0x21) }
      guard exactSCSISuccess(status) else { throw UFSError.command }
    } catch {
      recoveryBroken = true
      throw error
    }
    tokens.removeAll(keepingCapacity: true)
    flushSlots.removeAll(keepingCapacity: true)
    replayEntries.removeAll(keepingCapacity: true)
    replaying = true
    var replacement: [Int: ReplayEntry] = [:]
    do {
      for entry in entries {
        let before = Set(tokens.keys)
        try submit(entry.record, allows: allows, readVector: readVector)
        let added = tokens.keys.filter { !before.contains($0) }
        guard added.count == 1, let slot = added.first else { throw UFSError.malformed }
        replacement[slot] = ReplayEntry(record: entry.record, sequence: entry.sequence)
      }
    } catch {
      replaying = false
      replayEntries = backup
      recoveryBroken = true
      throw error
    }
    replaying = false
    replayEntries = replacement
    recoveryBroken = false
  }

  private func noteSubmitted(slot: Int, record: RingRecord) {
    replayEntries[slot] = ReplayEntry(record: record, sequence: replaySequence)
    replaySequence += 1
  }

  public func submit(
    _ record: borrowing RingRecord, allows: (UInt64, UInt64, Bool) -> Bool,
    readVector: (UInt64) -> BlockDmaVector?
  ) throws {
    guard replaying || !recoveryBroken else { throw UFSError.device }
    guard replaying || replaySequence != UInt64.max else { throw UFSError.configuration }
    guard let r = BlockRequest(record: record, epoch: epoch, queue: 0), limits.supports(r) else {
      throw UFSError.configuration
    }
    // SCSI's simple task model gives no durability ordering between
    // parallel commands. Keep flush exact by making it a barrier: it starts
    // only when the device is idle and nothing later starts before it ends.
    guard flushSlots.isEmpty, r.op != .flush || tokens.isEmpty else { throw UFSError.busy }
    if r.op == .discard {
      // The UNMAP parameter list is private; a discard never maps client DMA.
      guard r.blocks <= UInt64(maxDiscardBlocks), r.blocks <= UInt32.max else {
        throw UFSError.configuration
      }
      let unmap = unmapPayload(lba: r.lba, blocks: UInt32(r.blocks))
      let slot = try transfer.submitControl(lun: lun, cdb: unmap.cdb, dataOut: unmap.list)
      tokens[slot] = r.id
      if !replaying { noteSubmitted(slot: slot, record: record) }
      return
    }
    if r.op == .zero {
      // NDOB carries no data at all: the device itself writes zero blocks.
      guard r.blocks <= UInt64(maxZeroBlocks), r.blocks <= UInt32.max else {
        throw UFSError.configuration
      }
      let slot = try transfer.submit(
        scsiRequest(
          lun: lun, cdb: writeSameZeroCommand(lba: r.lba, blocks: UInt32(r.blocks))),
        expect: 0x21)
      tokens[slot] = r.id
      if !replaying { noteSubmitted(slot: slot, record: record) }
      return
    }
    let bytes = r.blocks.multipliedReportingOverflow(by: UInt64(limits.blockBytes))
    guard !bytes.overflow, bytes.partialValue <= 32 * 262144 else { throw UFSError.configuration }
    let cdb = try diskCommand(r)
    var spans = [BlockDmaVector]()
    if r.payload.vectors > 0 {
      let length = UInt64(r.payload.vectors) * 16
      guard transfer.pages.permits(r.payload.list, length), allows(r.payload.list, length, false)
      else { throw UFSError.configuration }
      for i in 0..<r.payload.vectors {
        guard let v = readVector(r.payload.list + UInt64(i) * 16),
          spans.allSatisfy({ p in
            p.address <= v.address
              ? v.address - p.address >= UInt64(p.bytes) : p.address - v.address >= UInt64(v.bytes)
          })
        else { throw UFSError.configuration }
        spans.append(v)
      }
      guard
        spans.withUnsafeBufferPointer({ limits.checkVectors(r, snapshot: $0, validate: allows) })
      else { throw UFSError.configuration }
    }
    let slot = try transfer.submit(
      scsiRequest(lun: lun, cdb: cdb, bytes: UInt32(bytes.partialValue), read: r.op == .read),
      expect: 0x21, spans: spans)
    tokens[slot] = r.id
    if !replaying { noteSubmitted(slot: slot, record: record) }
    if r.op == .flush { flushSlots.insert(slot) }
  }
  public func poll() throws -> BlockCompletion? {
    guard !recoveryBroken else { throw UFSError.device }
    guard let answer = try transfer.poll() else { return nil }
    guard let id = tokens.removeValue(forKey: answer.slot) else { throw UFSError.malformed }
    replayEntries.removeValue(forKey: answer.slot)
    flushSlots.remove(answer.slot)
    let ok = exactSCSISuccess(answer.response)
    return BlockCompletion(id: id, epoch: epoch, queue: 0, status: ok ? .ok : .media)
  }
  public func stop() throws {
    guard !recoveryBroken else { throw UFSError.device }
    guard tokens.isEmpty else { throw UFSError.busy }
    try transfer.stop()
  }
}
