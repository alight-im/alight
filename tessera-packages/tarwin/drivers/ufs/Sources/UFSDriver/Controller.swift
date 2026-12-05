import TarwinBlockWire
import TarwinIPC

func unitLimits(_ descriptor: [UInt8], _ lun: UInt8, mode: UInt8 = 0, discard: Bool = false) throws
  -> BlockLimits
{
  guard descriptor.count >= 19, Int(descriptor[0]) == descriptor.count, descriptor[1] == 2,
    descriptor[2] == lun, descriptor[3] == 1, (9...12).contains(descriptor[10]), descriptor[5] <= 2,
    let limits = BlockLimits(
      capacity: descriptor.be(11, 8), blockBytes: 1 << descriptor[10], maxVectors: 32,
      flush: true, fua: mode & 0x10 != 0, discard: discard, zero: false,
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

/// Discard is advertised only when READ CAPACITY(16) reports LBPME and the
/// Block Limits VPD page reports nonzero UNMAP maxima. A successful INQUIRY
/// returning another page is device evidence that cannot be trusted.
func provisioningLimit(_ data: [UInt8]) throws -> UInt32 {
  guard data.count == 64, data[1] == 0xb0, data.be(2, 2) >= 20 else { throw UFSError.malformed }
  let lbaCount = data.be(16, 4)
  let descriptors = data.be(20, 4)
  guard lbaCount != 0, descriptors != 0 else { return 0 }
  return UInt32(lbaCount)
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

func exactSCSISuccess(_ r: [UInt8]) -> Bool {
  r[6] == 0 && r[7] == 0 && r[1] & 0x60 == 0 && r.be(12, 4) == 0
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

/// One polled, serially owned block queue. Retain every DMA grant until
/// a matching completion or a positive controller and IOMMU drain.
public final class UFSController {
  public let limits: BlockLimits, epoch: UInt64, lun: UInt8
  /// Blocks per single-range UNMAP command, from the Block Limits VPD page.
  /// Zero when provisioning is not advertised. Split larger requests above.
  public let maxDiscardBlocks: UInt32
  private let transfer: Transfer
  private var token: UInt64?
  private init(
    _ transfer: Transfer, _ limits: BlockLimits, _ epoch: UInt64, _ lun: UInt8, discard: UInt32
  ) {
    self.transfer = transfer
    self.limits = limits
    self.epoch = epoch
    self.lun = lun
    maxDiscardBlocks = discard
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
    if capacity.data[14] & 0x80 != 0 {
      // LBPME: logical block provisioning management is enabled. INQUIRY
      // EVPD Block Limits bounds one descriptor's LBA count.
      cdb = [UInt8](repeating: 0, count: 16)
      cdb[0] = 0x12
      cdb[1] = 1
      cdb[2] = 0xb0
      cdb.field(3, 64, 2, big: true)
      let vpd = try t.readControl(lun: lun, cdb: cdb, bytes: 64)
      if exactSCSISuccess(vpd.response) {
        maxDiscard = try provisioningLimit(vpd.data)
      } else if senseKey(vpd.response) != 5 {
        throw UFSError.command
      }
    }
    return UFSController(
      t, try unitLimits(unit, lun, mode: flags, discard: maxDiscard != 0), epoch, lun,
      discard: maxDiscard)
  }
  public func submit(
    _ record: borrowing RingRecord, allows: (UInt64, UInt64, Bool) -> Bool,
    readVector: (UInt64) -> BlockDmaVector?
  ) throws {
    guard token == nil else { throw UFSError.busy }
    guard let r = BlockRequest(record: record, epoch: epoch, queue: 0), limits.supports(r) else {
      throw UFSError.configuration
    }
    if r.op == .discard {
      // The UNMAP parameter list is private; a discard never maps client DMA.
      guard r.blocks <= UInt64(maxDiscardBlocks), r.blocks <= UInt32.max else {
        throw UFSError.configuration
      }
      let unmap = unmapPayload(lba: r.lba, blocks: UInt32(r.blocks))
      try transfer.submitControl(lun: lun, cdb: unmap.cdb, dataOut: unmap.list)
      token = r.id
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
    try transfer.submit(
      scsiRequest(lun: lun, cdb: cdb, bytes: UInt32(bytes.partialValue), read: r.op == .read),
      expect: 0x21, spans: spans)
    token = r.id
  }
  public func poll() throws -> BlockCompletion? {
    guard let id = token, let r = try transfer.poll() else { return nil }
    self.token = nil
    let ok = exactSCSISuccess(r)
    return BlockCompletion(id: id, epoch: epoch, queue: 0, status: ok ? .ok : .media)
  }
  public func stop() throws {
    guard token == nil else { throw UFSError.busy }
    try transfer.stop()
  }
}
