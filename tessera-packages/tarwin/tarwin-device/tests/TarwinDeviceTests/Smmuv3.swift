import TarwinDevice
import XCTest

/// An independent model of the unit: registers, command consumption and the
/// architectural stream → context → table walk a device transaction takes.
private final class Machine {
  var words: [UInt64: UInt64] = [:], owned: Set<UInt64> = [], next: UInt64 = 0x10_0000
  var idr0: UInt32 = 1 << 27 | 1 << 19 | 1 << 16 | 1 << 12 | 1 << 10 | 1 << 4 | 2 << 2 | 2 | 1
  var idr1: UInt32 = 8 << 21 | 7 << 16 | 16 << 6 | 16
  var idr5: UInt32 = 1 << 4 | 5
  var r32: [UInt32: UInt32] = [0x44: 1 << 20], r64: [UInt32: UInt64] = [:]
  var stuck = false, acknowledges = true, deviceAnswers = true
  /// What the unit does with a global bypass update: take it, leave it
  /// pending forever, or complete it without changing the policy.
  enum BypassUpdate { case taken, pending, ignored }
  var bypassUpdate = BypassUpdate.taken
  var executed: [UInt8] = [], order: [String] = []
  func consume() {
    guard !stuck, r32[0x20, default: 0] & 8 != 0,
      (r32[0x60, default: 0] ^ r32[0x64, default: 0]) & 1 == 0
    else { return }
    let base = r64[0x90, default: 0]
    let bits = UInt32(base & 31), mask = (UInt32(2) << bits) - 1
    var cons = r32[0x9c, default: 0] & mask
    let prod = r32[0x98, default: 0] & mask
    var pendingDevice = false
    while cons != prod {
      let slot = (base & 0x000f_ffff_ffff_ffe0) + UInt64(cons & (mask >> 1)) * 16
      let op = UInt8(truncatingIfNeeded: words[slot, default: 0])
      var reason: UInt32 = 0
      switch op {
      case 0x03, 0x04, 0x05, 0x11, 0x12, 0x20, 0x30: break
      case 0x40: pendingDevice = !deviceAnswers
      case 0x46:
        if pendingDevice { reason = 3 }
        pendingDevice = false
      default: reason = 1
      }
      if reason != 0 {
        r32[0x9c] = cons | reason << 24
        r32[0x60, default: 0] ^= 1
        return
      }
      executed.append(op)
      cons = (cons + 1) & mask
    }
    r32[0x9c] = cons
  }
  /// What a device on `stream` reaches at `address`, if anything.
  func reach(_ stream: UInt32, _ address: UInt64, write: Bool, substream: UInt32? = nil) -> UInt64?
  {
    guard r32[0x20, default: 0] & 1 != 0 else { return nil }
    let config = r32[0x88, default: 0], base = r64[0x80, default: 0] & 0x000f_ffff_ffff_ffc0
    guard stream >> (config & 63) == 0 else { return nil }
    var ste = base + UInt64(stream) * 64
    if (config >> 16) & 3 == 1 {
      let split = (config >> 6) & 31
      let l1 = words[base + UInt64(stream >> split) * 8, default: 0]
      guard l1 & 31 == UInt64(split) + 1 else { return nil }
      ste = (l1 & 0x000f_ffff_ffff_ffc0) + UInt64(stream & ((1 << split) - 1)) * 64
    }
    let s0 = words[ste, default: 0], s1 = words[ste + 8, default: 0]
    guard s0 & 1 == 1, (s0 >> 1) & 7 == 5 else { return nil }
    let cdmax = s0 >> 59
    var ssid: UInt64 = 0
    if let substream {
      guard cdmax != 0, UInt64(substream) >> cdmax == 0 else { return nil }
      ssid = UInt64(substream)
    } else if cdmax != 0 {
      guard s1 & 3 == 2 else { return nil }
    }
    var cd = (s0 & 0x000f_ffff_ffff_ffc0) + ssid * 64
    if cdmax != 0, (s0 >> 4) & 3 == 1 {
      let l1 = words[(s0 & 0x000f_ffff_ffff_ffc0) + (ssid >> 6) * 8, default: 0]
      guard l1 & 1 == 1 else { return nil }
      cd = (l1 & 0x000f_ffff_ffff_f000) + (ssid & 63) * 64
    }
    let c0 = words[cd, default: 0]
    guard c0 & (1 << 31) != 0, c0 & (1 << 41) != 0, (c0 >> 6) & 3 == 0 else { return nil }
    let bits = 64 - (c0 & 63)
    guard address >> bits == 0 else { return nil }
    var table = words[cd + 8, default: 0] & 0x0000_ffff_ffff_f000
    var shift = 12 + 9 * ((bits - 12 + 8) / 9 - 1)
    while true {
      let entry = words[table + ((address >> shift) & 511) * 8, default: 0]
      guard entry & 3 == 3 else { return nil }
      table = entry & 0x0000_ffff_ffff_f000
      if shift == 12 {
        guard entry & (1 << 6) != 0, entry & (1 << 10) != 0, !write || entry & (1 << 7) == 0
        else { return nil }
        return table
      }
      shift -= 9
    }
  }
}
private struct Memory: Smmuv3Memory {
  let m: Machine
  func allocate(pages: UInt32) -> UInt64? {
    defer { m.next += UInt64(pages) * 4096 }
    for i in 0..<UInt64(pages) { m.owned.insert(m.next + i * 4096) }
    return m.next
  }
  func word(_ p: UInt64) -> UInt64? { m.words[p, default: 0] }
  func publish(_ p: UInt64, _ v: UInt64) -> Bool {
    XCTAssertTrue(m.owned.contains(p & ~4095), "store outside structure memory")
    XCTAssertEqual(p & 7, 0)
    m.words[p] = v
    return true
  }
}
private struct Registers: Smmuv3Registers {
  let m: Machine
  func read32(_ o: UInt32) -> UInt32 {
    switch o {
    case 0x00: m.idr0
    case 0x04: m.idr1
    case 0x14: m.idr5
    case 0x24: m.acknowledges ? m.r32[0x20, default: 0] : 0
    case 0x54: m.r32[0x50, default: 0]
    default: m.r32[o, default: 0]
    }
  }
  func read64(_ o: UInt32) -> UInt64 { m.r64[o, default: 0] }
  func write32(_ o: UInt32, _ v: UInt32) {
    m.order.append("w\(String(o, radix: 16))")
    m.r32[o] = v
    if o == 0x98 || o == 0x64 { m.consume() }
    if o == 0x44, v & (1 << 31) != 0 {
      switch m.bypassUpdate {
      case .taken: m.r32[o] = v & ~(1 << 31)
      case .pending: break
      case .ignored: m.r32[o] = 0x1000
      }
    }
  }
  func write64(_ o: UInt32, _ v: UInt64) { m.r64[o] = v }
  func expired() -> Bool { true }
}

private func refused(_ binding: consuming Smmuv3Binding?) -> Bool {
  switch consume binding {
  case .none: true
  case .some: false
  }
}

final class Smmuv3Tests: XCTestCase {
  private func started(streamBits: UInt8 = 8) -> (Machine, Smmuv3Unit, Memory, Registers) {
    let machine = Machine()
    var m = Memory(m: machine)
    var r = Registers(m: machine)
    let unit = Smmuv3Unit(registerBytes: 0x20000, streamBits: streamBits, registers: &r, memory: &m)!
    XCTAssertTrue(unit.start(allRequestersBlocked: true, registers: &r, memory: &m))
    return (machine, unit, m, r)
  }

  func testUnitRefusesUnsupportedHardware() {
    func probe(_ change: (Machine) -> Void, bytes: UInt32 = 0x20000, streams: UInt8 = 8) -> Bool {
      let machine = Machine()
      change(machine)
      var m = Memory(m: machine)
      var r = Registers(m: machine)
      return Smmuv3Unit(registerBytes: bytes, streamBits: streams, registers: &r, memory: &m) != nil
    }
    XCTAssertTrue(probe { _ in })
    XCTAssertFalse(probe { $0.idr0 &= ~2 }, "stage 2 only")
    XCTAssertFalse(probe { $0.idr0 &= ~(3 << 2) }, "no AArch64 tables")
    XCTAssertFalse(probe { $0.idr0 |= 3 << 21 }, "big-endian only")
    XCTAssertFalse(probe { $0.idr0 |= 2 << 24 }, "stall forced")
    XCTAssertFalse(probe { $0.idr5 &= ~(1 << 4) }, "no 4 KiB granule")
    XCTAssertFalse(probe { $0.idr5 |= 7 }, "reserved output size")
    XCTAssertFalse(probe { $0.idr1 |= 1 << 30 }, "preset tables")
    XCTAssertFalse(probe { $0.idr0 = .max }, "absent unit")
    XCTAssertFalse(probe({ _ in }, bytes: 0x10000), "second register page missing")
    XCTAssertFalse(probe({ _ in }, streams: 17), "more streams than implemented")
  }

  func testStartNeverTakesOverAnActiveOrBypassingUnit() {
    func attempt(blocked: Bool = true, _ change: (Machine) -> Void) -> (Bool, Machine) {
      let machine = Machine()
      var m = Memory(m: machine)
      var r = Registers(m: machine)
      let unit = Smmuv3Unit(registerBytes: 0x20000, streamBits: 8, registers: &r, memory: &m)!
      change(machine)
      return (unit.start(allRequestersBlocked: blocked, registers: &r, memory: &m), machine)
    }
    for refusal in [
      attempt { $0.r32[0x20] = 1 }, attempt { $0.r32[0x44] = 0 },
      attempt { $0.r32[0x44] = 1 << 20 | 1 << 31 }, attempt { $0.r32[0x60] = 1 },
      attempt(blocked: false) { _ in },
    ] {
      XCTAssertFalse(refusal.0)
      XCTAssertTrue(refusal.1.order.isEmpty, "a refused start writes nothing")
    }
    // Translation is enabled only after configuration and TLB invalidation
    // completed, and the abort policy for untranslated traffic is untouched.
    let good = attempt { _ in }
    XCTAssertTrue(good.0)
    XCTAssertEqual(good.1.executed, [0x04, 0x46, 0x30, 0x46])
    XCTAssertEqual(good.1.r32[0x20]! & 0xd, 0xd)
    XCTAssertNotEqual(good.1.r32[0x44]! & (1 << 20), 0)
    // An unacknowledged enable or a stuck command queue fails closed.
    XCTAssertFalse(attempt { $0.acknowledges = false }.0)
    let stuck = attempt { $0.stuck = true }
    XCTAssertFalse(stuck.0)
    XCTAssertEqual(stuck.1.r32[0x20]! & 1, 0, "translation not enabled")
  }

  func testBootFenceAbortsUntranslatedTrafficOnlyOnAnIdleUnit() {
    func fence(_ change: (Machine) -> Void) -> (Bool, Machine) {
      let machine = Machine()
      machine.r32[0x44] = 0x1000  // reset: bypass, with the reset attributes
      change(machine)
      var r = Registers(m: machine)
      return (Smmuv3Unit.abortUntranslated(registers: &r), machine)
    }
    // A bypassing unit is refused by start until it has been fenced, and the
    // fence changes nothing but the abort policy.
    let fenced = fence { _ in }
    XCTAssertTrue(fenced.0)
    var m = Memory(m: fenced.1)
    var r = Registers(m: fenced.1)
    XCTAssertEqual(fenced.1.r32[0x44]! & ~(1 << 20), 0x1000)
    let unit = Smmuv3Unit(registerBytes: 0x20000, streamBits: 8, registers: &r, memory: &m)!
    XCTAssertTrue(unit.start(allRequestersBlocked: true, registers: &r, memory: &m))
    let unfenced = Machine()
    unfenced.r32[0x44] = 0x1000
    var um = Memory(m: unfenced)
    var ur = Registers(m: unfenced)
    let bypassing = Smmuv3Unit(registerBytes: 0x20000, streamBits: 8, registers: &ur, memory: &um)!
    XCTAssertFalse(bypassing.start(allRequestersBlocked: true, registers: &ur, memory: &um))
    // Already aborting: nothing is written.
    let already = fence { $0.r32[0x44] = 0x1000 | 1 << 20 }
    XCTAssertTrue(already.0)
    XCTAssertTrue(already.1.order.isEmpty)
    // A unit in use, mid-update, with a latched error or absent is not touched.
    for refusal in [
      fence { $0.r32[0x20] = 1 }, fence { $0.r32[0x50] = 1 }, fence { $0.r32[0x60] = 1 },
      fence { $0.r32[0x44] = 0x1000 | 1 << 31 }, fence { $0.r32[0x44] = .max },
    ] {
      XCTAssertFalse(refusal.0)
      XCTAssertTrue(refusal.1.order.isEmpty, "a refused fence writes nothing")
    }
    // An update that never completes, or completes without aborting, fails.
    XCTAssertFalse(fence { $0.bypassUpdate = .pending }.0)
    XCTAssertFalse(fence { $0.bypassUpdate = .ignored }.0)
  }

  func testDeviceReachesOnlyWhatItsDomainMaps() {
    var (machine, unit, m, r) = started()
    let a = Smmuv3Domain(asid: 1, substreamBits: 0, unit: unit, memory: &m)!
    let b = Smmuv3Domain(asid: 2, substreamBits: 0, unit: unit, memory: &m)!
    let iova: UInt64 = 0x12_4567_8000, frame: UInt64 = 0x4000_0000
    XCTAssertTrue(
      a.mapPage(iova: iova, frame: frame, access: .deviceRead, memoryReadable: false, memory: &m))
    XCTAssertNil(machine.reach(0x42, iova, write: false), "no binding yet")
    var token = a.bind(stream: 0x42, ats: false, unit: unit, memory: &m)!
    XCTAssertTrue(token.activate(unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.reach(0x42, iova, write: false), frame)
    XCTAssertNil(machine.reach(0x42, iova, write: true), "read-only for the device")
    XCTAssertNil(machine.reach(0x42, iova + 4096, write: false))
    XCTAssertNil(machine.reach(0x42, frame, write: false), "no identity mapping")
    XCTAssertNil(machine.reach(0x43, iova, write: false), "another stream")
    XCTAssertNil(machine.reach(0x42, iova, write: false, substream: 1), "substreams are off")
    var other = b.bind(stream: 0x43, ats: false, unit: unit, memory: &m)!
    XCTAssertTrue(other.activate(unit: unit, memory: &m, registers: &r))
    XCTAssertNil(machine.reach(0x43, iova, write: false), "domains do not share tables")
    // Stage 1 cannot express write-only: refuse unless reads are authorized.
    XCTAssertFalse(
      a.mapPage(
        iova: iova + 4096, frame: frame, access: .deviceWrite, memoryReadable: false, memory: &m))
    XCTAssertTrue(
      a.mapPage(
        iova: iova + 4096, frame: frame, access: .deviceWrite, memoryReadable: true, memory: &m))
    XCTAssertEqual(machine.reach(0x42, iova + 4096, write: true), frame)
    for (i, f) in [(iova + 1, frame), (UInt64(1) << 39, frame), (0, frame), (iova + 8192, 1 << 48)]
    {
      XCTAssertFalse(a.mapPage(iova: i, frame: f, access: .both, memoryReadable: true, memory: &m))
    }
    XCTAssertFalse(
      a.mapPage(iova: iova, frame: frame + 4096, access: .both, memoryReadable: true, memory: &m),
      "an existing mapping is never overwritten")
    XCTAssertTrue(token.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(other.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
  }

  func testNoRegrantAfterFailedInvalidation() {
    var (machine, unit, m, r) = started()
    let d = Smmuv3Domain(asid: 1, substreamBits: 0, unit: unit, memory: &m)!
    var token = d.bind(stream: 3, ats: false, unit: unit, memory: &m)!
    XCTAssertTrue(token.activate(unit: unit, memory: &m, registers: &r))
    let iova: UInt64 = 0x7000, frame: UInt64 = 0x8000_0000
    XCTAssertTrue(d.mapPage(iova: iova, frame: frame, access: .both, memoryReadable: true, memory: &m))
    XCTAssertFalse(d.detach(iova: iova, frame: frame + 4096, memory: &m))
    XCTAssertFalse(
      d.drainDetached(iova: iova, frame: frame, unit: unit, memory: &m, registers: &r),
      "a live mapping is not drained")
    XCTAssertTrue(d.detach(iova: iova, frame: frame, memory: &m))
    XCTAssertNil(machine.reach(3, iova, write: false))
    machine.stuck = true
    XCTAssertFalse(d.drainDetached(iova: iova, frame: frame, unit: unit, memory: &m, registers: &r))
    XCTAssertFalse(
      d.mapPage(iova: iova, frame: frame + 4096, access: .both, memoryReadable: true, memory: &m),
      "the address stays quarantined while invalidation is uncertain")
    // The unit is still busy with the earlier batch: nothing new is queued.
    let produced = machine.r32[0x98]
    XCTAssertFalse(d.drainDetached(iova: iova, frame: frame, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.r32[0x98], produced)
    machine.stuck = false
    machine.consume()
    machine.executed = []
    XCTAssertTrue(d.drainDetached(iova: iova, frame: frame, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.executed, [0x12, 0x46])
    XCTAssertTrue(
      d.mapPage(iova: iova, frame: frame + 4096, access: .both, memoryReadable: true, memory: &m))
    XCTAssertEqual(machine.reach(3, iova, write: true), frame + 4096)
    XCTAssertTrue(token.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
  }

  func testStreamIsNotReassignedUntilEveryCacheIsRetired() {
    var (machine, unit, m, r) = started(streamBits: 16)
    let a = Smmuv3Domain(asid: 1, substreamBits: 0, unit: unit, memory: &m)!
    let b = Smmuv3Domain(asid: 2, substreamBits: 0, unit: unit, memory: &m)!
    let stream: UInt32 = 0x1234
    XCTAssertTrue(refused(a.bind(stream: 1 << 16, ats: false, unit: unit, memory: &m)))
    var token = a.bind(stream: stream, ats: true, unit: unit, memory: &m)!
    func vacant(_ m: inout Memory) -> Bool {
      !refused(b.bind(stream: stream, ats: false, unit: unit, memory: &m))
    }
    XCTAssertTrue(a.mapPage(iova: 0x5000, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
    machine.stuck = true
    XCTAssertFalse(token.activate(unit: unit, memory: &m, registers: &r))
    machine.stuck = false
    machine.consume()
    XCTAssertTrue(token.activate(unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.reach(stream, 0x5000, write: true), 0x9000_0000)
    XCTAssertFalse(vacant(&m))
    XCTAssertFalse(token.retire(requesterStoppedAndDrained: false, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.reach(stream, 0x5000, write: true), 0x9000_0000)
    // The device does not answer the ATC invalidation: the stream is
    // unreachable but stays owned, and the error is acknowledged so the
    // queue keeps working for the retry.
    machine.deviceAnswers = false
    machine.executed = []
    XCTAssertFalse(token.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertNil(machine.reach(stream, 0x5000, write: false))
    XCTAssertFalse(vacant(&m))
    XCTAssertEqual(machine.executed.filter { $0 == 0x03 }.count, 1)
    machine.deviceAnswers = true
    machine.executed = []
    XCTAssertTrue(token.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertFalse(machine.executed.contains(0x03), "completed steps are not repeated")
    XCTAssertEqual(machine.executed.suffix(2), [0x40, 0x46])
    XCTAssertTrue(vacant(&m))
    XCTAssertNil(machine.reach(stream, 0x5000, write: false), "unactivated successor domain is empty")
  }

  func testAtsIsOfferedOnlyWhenImplementedAndRequested() {
    let machine = Machine()
    machine.idr0 &= ~(1 << 10)
    var m = Memory(m: machine)
    var r = Registers(m: machine)
    let unit = Smmuv3Unit(registerBytes: 0x20000, streamBits: 8, registers: &r, memory: &m)!
    XCTAssertTrue(unit.start(allRequestersBlocked: true, registers: &r, memory: &m))
    let d = Smmuv3Domain(asid: 1, substreamBits: 0, unit: unit, memory: &m)!
    XCTAssertTrue(refused(d.bind(stream: 1, ats: true, unit: unit, memory: &m)))
    XCTAssertFalse(
      unit.invalidateDeviceCache(stream: 1, address: 0, span: 52, registers: &r, memory: &m))
    let (_, capable, _, _) = started()
    var (m2, r2) = (Memory(m: Machine()), Registers(m: Machine()))
    XCTAssertFalse(
      capable.invalidateDeviceCache(stream: 1, address: 0x1000, span: 1, registers: &r2, memory: &m2),
      "address not aligned to the span")
  }

  func testProcessContextLifecycle() {
    var (machine, unit, m, r) = started()
    let d = Smmuv3Domain(asid: 1, substreamBits: 16, unit: unit, memory: &m)!
    XCTAssertEqual(d.substreamBits, 16)
    var token = d.bind(stream: 9, ats: true, unit: unit, memory: &m)!
    XCTAssertTrue(token.activate(unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(d.mapPage(iova: 0x3000, frame: 0x5000_0000, access: .both, memoryReadable: true, memory: &m))
    // A process address space built with the domain's own table builder.
    let process = Smmuv3Domain(asid: 7, substreamBits: 0, unit: unit, memory: &m)!
    XCTAssertTrue(
      process.mapPage(iova: 0x3000, frame: 0x6000_0000, access: .both, memoryReadable: true, memory: &m))
    func tables(_ asid: UInt16, bits: UInt8 = 39, granule: Smmuv3ProcessTables.Granule = .k4)
      -> Smmuv3ProcessTables
    {
      Smmuv3ProcessTables(
        table: process.root, asid: asid, inputBits: bits, granule: granule, topByteIgnored: true,
        attributes: 0xff)
    }
    let pasid: UInt32 = 300
    for bad in [tables(0), tables(1), tables(7, bits: 24), tables(7, bits: 49), tables(7, granule: .k16)]
    {
      XCTAssertFalse(d.installContext(substream: pasid, tables: bad, unit: unit, memory: &m))
    }
    XCTAssertFalse(d.installContext(substream: 0, tables: tables(7), unit: unit, memory: &m))
    XCTAssertFalse(d.installContext(substream: 1 << 16, tables: tables(7), unit: unit, memory: &m))
    XCTAssertTrue(d.installContext(substream: pasid, tables: tables(7), unit: unit, memory: &m))
    XCTAssertTrue(
      d.invalidateContextPage(substream: pasid, asid: 7, address: 0x3000, unit: unit, memory: &m, registers: &r))
    XCTAssertFalse(
      d.invalidateContextPage(substream: pasid, asid: 8, address: 0x3000, unit: unit, memory: &m, registers: &r),
      "another address space")
    XCTAssertFalse(
      d.invalidateContextPage(substream: pasid + 1, asid: 7, address: 0x3000, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.reach(9, 0x3000, write: true, substream: pasid), 0x6000_0000)
    XCTAssertEqual(machine.reach(9, 0x3000, write: true), 0x5000_0000, "plain traffic keeps the DMA domain")
    XCTAssertNil(machine.reach(9, 0x3000, write: false, substream: pasid + 1))
    XCTAssertFalse(
      d.installContext(substream: pasid, tables: tables(8), unit: unit, memory: &m),
      "a live substream is not rebound")
    XCTAssertFalse(
      d.invalidateContext(substream: pasid, asid: 7, stream: 9, unit: unit, memory: &m, registers: &r),
      "invalidation follows detach")
    XCTAssertFalse(d.releaseContext(substream: pasid, memory: &m))
    XCTAssertTrue(d.detachContext(substream: pasid, memory: &m))
    XCTAssertNil(machine.reach(9, 0x3000, write: false, substream: pasid))
    XCTAssertFalse(
      d.installContext(substream: pasid, tables: tables(8), unit: unit, memory: &m),
      "quarantined until released")
    machine.stuck = true
    XCTAssertFalse(
      d.invalidateContext(substream: pasid, asid: 7, stream: 9, unit: unit, memory: &m, registers: &r))
    machine.stuck = false
    machine.consume()
    machine.executed = []
    XCTAssertTrue(
      d.invalidateContext(substream: pasid, asid: 7, stream: 9, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.executed, [0x05, 0x11, 0x46])
    XCTAssertTrue(
      unit.invalidateDeviceCache(
        stream: 9, substream: pasid, address: 0, span: 52, registers: &r, memory: &m))
    XCTAssertTrue(d.releaseContext(substream: pasid, memory: &m))
    XCTAssertTrue(d.installContext(substream: pasid, tables: tables(8), unit: unit, memory: &m))
    XCTAssertEqual(machine.reach(9, 0x3000, write: true, substream: pasid), 0x6000_0000)
    XCTAssertTrue(token.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertNil(machine.reach(9, 0x3000, write: true, substream: pasid))
  }

  func testEventsAreClassifiedConsumedOnceAndLossIsReported() {
    var (machine, unit, m, r) = started()
    XCTAssertEqual(unit.nextEvent(registers: &r, memory: &m), .empty)
    let base = machine.r64[0xa0]! & 0x000f_ffff_ffff_ffe0
    func post(_ index: UInt64, code: UInt64, stream: UInt64, substream: UInt64? = nil, read: Bool, address: UInt64) {
      machine.words[base + index * 32] =
        code | stream << 32 | (substream.map { 1 << 11 | $0 << 12 } ?? 0)
      machine.words[base + index * 32 + 8] = read ? 1 << 35 : 0
      machine.words[base + index * 32 + 16] = address
    }
    post(0, code: 0x10, stream: 0x42, read: false, address: 0xdead_0000)
    post(1, code: 0x13, stream: 0x42, substream: 5, read: true, address: 0x1000)
    post(2, code: 0x02, stream: 0x99, read: true, address: 0x7777)
    post(3, code: 0x0b, stream: 0x42, read: true, address: 0x8888)
    machine.r32[0x100a8] = 4
    guard case .event(let first, false) = unit.nextEvent(registers: &r, memory: &m),
      case .event(let second, false) = unit.nextEvent(registers: &r, memory: &m)
    else { return XCTFail() }
    XCTAssertEqual(first.kind, .outsideDomain)
    XCTAssertEqual(first.stream, 0x42)
    XCTAssertNil(first.substream)
    XCTAssertEqual(first.address, 0xdead_0000)
    XCTAssertTrue(first.write)
    XCTAssertEqual(second.kind, .outsideDomain)
    XCTAssertEqual(second.substream, 5)
    XCTAssertEqual(second.address, 0x1000)
    XCTAssertFalse(second.write)
    guard case .event(let unassigned, false) = unit.nextEvent(registers: &r, memory: &m),
      case .event(let integrity, false) = unit.nextEvent(registers: &r, memory: &m)
    else { return XCTFail() }
    XCTAssertEqual(unassigned.kind, .unassigned)
    XCTAssertEqual(unassigned.stream, 0x99)
    XCTAssertEqual(integrity.kind, .integrity)
    XCTAssertEqual(unit.nextEvent(registers: &r, memory: &m), .empty)
    XCTAssertEqual(machine.r32[0x100ac], 4)
    // The unit dropped records: reported once, then acknowledged.
    machine.r32[0x100a8] = 4 | 1 << 31
    XCTAssertEqual(unit.nextEvent(registers: &r, memory: &m), .lost)
    XCTAssertEqual(unit.nextEvent(registers: &r, memory: &m), .empty)
    post(4, code: 0x11, stream: 1, read: false, address: 0x2000)
    machine.r32[0x100a8] = 5
    guard case .event(_, lost: true) = unit.nextEvent(registers: &r, memory: &m) else {
      return XCTFail()
    }
    XCTAssertEqual(unit.nextEvent(registers: &r, memory: &m), .empty)
    // An unbound substream is the device's doing; a bad context 0 is not.
    post(5, code: 0x0a, stream: 1, substream: 9, read: true, address: 0)
    post(6, code: 0x0a, stream: 1, read: true, address: 0)
    machine.r32[0x100a8] = 7
    guard case .event(let stray, false) = unit.nextEvent(registers: &r, memory: &m),
      case .event(let broken, false) = unit.nextEvent(registers: &r, memory: &m)
    else { return XCTFail() }
    XCTAssertEqual(stray.kind, .outsideDomain)
    XCTAssertEqual(stray.substream, 9)
    XCTAssertEqual(broken.kind, .integrity)
    XCTAssertEqual(unit.nextEvent(registers: &r, memory: &m), .empty)
    // A producer index claiming more records than the queue holds is refused.
    machine.r32[0x100a8] = (machine.r32[0x100ac]! + 200) & 0xff
    XCTAssertEqual(unit.nextEvent(registers: &r, memory: &m), .fault)
  }

  func testIllegalCommandIsNeutralizedAndQueueRecovers() {
    var (machine, unit, m, r) = started()
    let d = Smmuv3Domain(asid: 1, substreamBits: 0, unit: unit, memory: &m)!
    var token = d.bind(stream: 1, ats: false, unit: unit, memory: &m)!
    // Corrupt the next slot after the command is queued by making the model
    // reject stream-configuration commands as illegal once.
    machine.stuck = true
    XCTAssertFalse(token.activate(unit: unit, memory: &m, registers: &r))
    let base = machine.r64[0x90]! & 0x000f_ffff_ffff_ffe0
    let cons = UInt64(machine.r32[0x9c]! & 0xff)
    machine.words[base + cons * 16] = 0x7f
    machine.stuck = false
    machine.consume()
    XCTAssertNotEqual((machine.r32[0x60]! ^ machine.r32[0x64, default: 0]) & 1, 0)
    XCTAssertFalse(token.activate(unit: unit, memory: &m, registers: &r), "the failed batch stays failed")
    XCTAssertEqual((machine.r32[0x60]! ^ machine.r32[0x64]!) & 1, 0, "error acknowledged")
    XCTAssertTrue(token.activate(unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(token.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
  }

  /// Mapping and unmapping walk a fixed number of levels: cost per page does
  /// not grow with how much the domain already maps.
  func testMapAndDrainStayFlatAsTheDomainGrows() {
    var (_, unit, m, r) = started()
    let d = Smmuv3Domain(asid: 1, substreamBits: 0, unit: unit, memory: &m)!
    func cycle(_ base: UInt64, _ count: UInt64) -> UInt64 {
      let clock = ContinuousClock()
      let start = clock.now
      for i in 0..<count {
        let iova = base + i * 4096
        XCTAssertTrue(d.mapPage(iova: iova, frame: 0x1_0000_0000, access: .both, memoryReadable: true, memory: &m))
        XCTAssertTrue(d.detach(iova: iova, frame: 0x1_0000_0000, memory: &m))
        XCTAssertTrue(d.drainDetached(iova: iova, frame: 0x1_0000_0000, unit: unit, memory: &m, registers: &r))
      }
      let e = clock.now - start
      return UInt64(e.components.seconds) * 1_000_000_000 + UInt64(e.components.attoseconds / 1_000_000_000)
    }
    _ = cycle(0x1000_0000, 2000)
    let small = cycle(0x1000_0000, 2000)
    for i in 0..<UInt64(100_000) {
      XCTAssertTrue(
        d.mapPage(iova: 0x10_0000_0000 + i * 4096, frame: 0x1_0000_0000, access: .both, memoryReadable: true, memory: &m))
    }
    let large = cycle(0x1000_0000, 2000)
    print("smmuv3 map/drain benchmark: \(small) ns empty, \(large) ns beside 100,000 mappings")
    XCTAssertLessThan(large, small * 4 + 5_000_000)
  }
}

extension Smmuv3Tests {
  func testServesTheKernelDmaPathAsATranslation() {
    let (machine, unit, m, r) = started()
    var translation = Smmuv3Translation(unit: unit, registers: r, memory: m)
    XCTAssertEqual(translation.deviceCaches, unit.ats)
    checkDmaTranslation(&translation, requesters: (0x42, 0x43), exactDirections: false) {
      machine.reach($0, $1, write: $2)
    }
  }
}
