import TarwinDevice
import TarwinGPUMemory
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


private struct Tables: GpuSmmuv3ProcessTableProvider {
  var pins = 0, releases = 0
  mutating func pinSmmuv3ProcessTables(of process: UInt64) -> Smmuv3ProcessTables? {
    guard process == 77 else { return nil }
    pins += 1
    return Smmuv3ProcessTables(table: 0x6000_0000, asid: 7, inputBits: 39, granule: .k4, topByteIgnored: true, attributes: 0xff)
  }
  mutating func releaseSmmuv3ProcessTables(of process: UInt64, tables: Smmuv3ProcessTables) {
    XCTAssertEqual(process, 77)
    XCTAssertEqual(tables.asid, 7)
    releases += 1
  }
}
private struct Lane: GpuSharedVirtualDeviceLane {
  var events: [String] = []
  var stop: SvaCompletion = .complete
  var drain: SvaCompletion = .complete
  mutating func stopSharedVirtualPageRequests(group: UInt64, pasid: UInt32) -> SvaCompletion {
    events.append("stop\(pasid)")
    return stop
  }
  mutating func drainSharedVirtualWrites(group: UInt64, pasid: UInt32) -> SvaCompletion {
    events.append("drain\(pasid)")
    return drain
  }
}

final class GpuSmmuv3SharedVirtualHardwareTests: XCTestCase {
  func testAttachAndOrderedRetirementReleaseTheExactPin() {
    let machine = Machine()
    var memory = Memory(m: machine), registers = Registers(m: machine)
    let unit = Smmuv3Unit(registerBytes: 0x20000, streamBits: 8, registers: &registers, memory: &memory)!
    XCTAssertTrue(unit.start(allRequestersBlocked: true, registers: &registers, memory: &memory))
    var domain = Smmuv3Domain(asid: 1, substreamBits: 8, unit: unit, memory: &memory)!
    var tables = Tables(), lane = Lane()
    let streams: [UInt32] = [9]
    var storage = [GpuSmmuv3SharedVirtualSlot](repeating: GpuSmmuv3SharedVirtualSlot(), count: 16)
    streams.withUnsafeBufferPointer { streamBuffer in
      storage.withUnsafeMutableBufferPointer { slots in
        withUnsafeMutablePointer(to: &domain) { domainPointer in
          withUnsafeMutablePointer(to: &memory) { memoryPointer in
            withUnsafeMutablePointer(to: &registers) { registersPointer in
              withUnsafeMutablePointer(to: &tables) { tablesPointer in
                withUnsafeMutablePointer(to: &lane) { lanePointer in
                  guard var hardware = GpuSmmuv3SharedVirtualHardware(
                    group: 9, domain: domainPointer, unit: unit, memory: memoryPointer,
                    registers: registersPointer, tables: tablesPointer, lane: lanePointer,
                    streams: streamBuffer, slots: slots)
                  else { return XCTFail("adapter construction refused fixed storage") }
                  XCTAssertFalse(hardware.attach(group: 8, pasid: 3, process: 77))
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 3, process: 77))
                  lanePointer.pointee.stop = .uncertain
                  XCTAssertEqual(hardware.retire(.stoppingRequests, group: 9, pasid: 3), .uncertain)
                  XCTAssertEqual(tablesPointer.pointee.releases, 0, "an uncertain step released the pin")
                  lanePointer.pointee.stop = .complete
                  for step in [SvaStep.stoppingRequests, .detaching, .invalidatingIotlb, .invalidatingAtc, .drainingWrites, .releasingPageTables] {
                    XCTAssertEqual(hardware.retire(step, group: 9, pasid: 3), .complete, "\(step)")
                  }
                  XCTAssertEqual(lanePointer.pointee.events, ["stop3", "stop3", "drain3"])
                  XCTAssertEqual(tablesPointer.pointee.releases, 1)
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 3, process: 77), "released substream not reusable")
                }
              }
            }
          }
        }
      }
    }
  }
}
