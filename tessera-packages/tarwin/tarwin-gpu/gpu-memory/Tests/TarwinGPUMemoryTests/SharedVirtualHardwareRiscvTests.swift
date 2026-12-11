import TarwinDevice
import TarwinGPUMemory
import XCTest

/// An independent model of the unit: registers, command processing and the
/// architectural device directory → process directory → Sv table walk a
/// device transaction takes.
private final class Machine {
  var words: [UInt64: UInt64] = [:], owned: Set<UInt64> = [], next: UInt64 = 0x10_0000
  var cap: UInt64 = 0x10 | 1 << 9 | 1 << 10 | 1 << 25 | 46 << 32 | 7 << 38
  var features: UInt32 = 0
  var r32: [UInt32: UInt32] = [:], r64: [UInt32: UInt64] = [:]
  var head: UInt32 = 0, commandControl: UInt32 = 0, faultControl: UInt32 = 0
  var deepest: UInt64 = 4
  var stuck = false, acknowledges = true, deviceAnswers = true, rejectNext = false
  var order: [String] = []
  private var pendingDevice = false
  func process() {
    guard !stuck, commandControl & 1 != 0, commandControl & 0x700 == 0 else { return }
    let queue = RiscvIommuWalk.physical(r64[0x18, default: 0])
    let tail = r32[0x24, default: 0]
    while head != tail {
      let low = words[queue + UInt64(head) * 16, default: 0]
      let op = low & 0x7f
      if ![1, 2, 3, 4].contains(op) || (rejectNext && op != 2) {
        rejectNext = false
        commandControl |= 1 << 10
        return
      }
      if op == 4 { pendingDevice = !deviceAnswers }
      if op == 2, pendingDevice {
        pendingDevice = false
        commandControl |= 1 << 9
        return
      }
      order.append("c\(op)")
      head = (head + 1) % 256
    }
  }
  /// What `device` reaches at `address`, if anything.
  func reach(_ device: UInt32, _ address: UInt64, write: Bool, process: UInt32? = nil) -> UInt64? {
    let pointer = r64[0x10, default: 0]
    let mode = pointer & 15
    guard mode >= 2 else { return nil }
    let extended = cap & (1 << 22) != 0
    let leaf: UInt32 = extended ? 6 : 7
    let levels = UInt32(mode) - 1
    guard UInt64(device) >> UInt64(leaf + 9 * (levels - 1)) == 0 else { return nil }
    var table = RiscvIommuWalk.physical(pointer)
    var level = levels
    while level > 1 {
      let entry = words[table + UInt64((device >> (leaf + 9 * (level - 2))) & 511) * 8, default: 0]
      guard entry & 1 == 1 else { return nil }
      table = RiscvIommuWalk.physical(entry)
      level -= 1
    }
    let dc = table + UInt64(device & ((1 << leaf) - 1)) * (extended ? 64 : 32)
    let tc = words[dc, default: 0], hgatp = words[dc + 8, default: 0]
    var stage = words[dc + 24, default: 0]
    guard tc & 1 == 1, hgatp >> 60 == 0 else { return nil }
    if tc & (1 << 5) != 0 {
      var id: UInt32 = 0
      if let process { id = process } else { guard tc & (1 << 9) != 0 else { return nil } }
      let depth = UInt32(stage >> 60)
      guard (1...3).contains(depth), id >> [8, 17, 20][Int(depth) - 1] == 0 else { return nil }
      var directory = (stage & 0xfff_ffff_ffff) << 12
      var level = depth
      while level > 1 {
        let entry = words[directory + UInt64((id >> (8 + 9 * (level - 2))) & 511) * 8, default: 0]
        guard entry & 1 == 1 else { return nil }
        directory = RiscvIommuWalk.physical(entry)
        level -= 1
      }
      let pc = directory + UInt64(id & 255) * 16
      guard words[pc, default: 0] & 1 == 1 else { return nil }
      stage = words[pc + 8, default: 0]
    } else if process != nil {
      return nil
    }
    let levelsOfTable: UInt64
    switch stage >> 60 {
    case 8: levelsOfTable = 3
    case 9: levelsOfTable = 4
    case 10: levelsOfTable = 5
    default: return nil
    }
    let top = 12 + 9 * levelsOfTable
    guard address >> (top - 1) == 0 else { return nil }
    var page = (stage & 0xfff_ffff_ffff) << 12
    var shift = top - 9
    while true {
      let entry = words[page + ((address >> shift) & 511) * 8, default: 0]
      guard entry & 1 == 1 else { return nil }
      page = RiscvIommuWalk.physical(entry)
      if entry & 0xe != 0 {
        guard shift == 12, entry & 2 != 0, entry & (1 << 4) != 0, entry & (1 << 6) != 0,
          !write || (entry & 4 != 0 && entry & (1 << 7) != 0)
        else { return nil }
        return page
      }
      guard shift > 12 else { return nil }
      shift -= 9
    }
  }
}
private enum RiscvIommuWalk {
  static func physical(_ entry: UInt64) -> UInt64 { ((entry >> 10) & 0xfff_ffff_ffff) << 12 }
}
private struct Memory: RiscvIommuMemory {
  let m: Machine
  func allocatePage() -> UInt64? {
    defer { m.next += 4096 }
    m.owned.insert(m.next)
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
private struct Registers: RiscvIommuRegisters {
  let m: Machine
  func read32(_ o: UInt32) -> UInt32 {
    m.process()
    switch o {
    case 0x08: return m.features
    case 0x20: return m.head
    case 0x48: return m.commandControl | (m.acknowledges && m.commandControl & 1 != 0 ? 1 << 16 : 0)
    case 0x4c: return m.faultControl | (m.acknowledges && m.faultControl & 1 != 0 ? 1 << 16 : 0)
    default: return m.r32[o, default: 0]
    }
  }
  func read64(_ o: UInt32) -> UInt64 {
    m.process()
    return o == 0 ? m.cap : m.r64[o, default: 0]
  }
  func write32(_ o: UInt32, _ v: UInt32) {
    m.order.append("w\(String(o, radix: 16))")
    switch o {
    case 0x48: m.commandControl = (m.commandControl & 0x700 & ~v) | (v & 1)
    case 0x4c: m.faultControl = (m.faultControl & 0x300 & ~v) | (v & 1)
    default: m.r32[o] = v
    }
    m.process()
  }
  func write64(_ o: UInt32, _ v: UInt64) {
    m.order.append("w\(String(o, radix: 16))")
    if o == 0x10 {
      guard v & 15 <= m.deepest else { return }
      m.order.append("translating")
    }
    m.r64[o] = v
  }
  func expired() -> Bool { true }
}

private func refused(_ binding: consuming RiscvIommuBinding?) -> Bool {
  switch consume binding {
  case .none: true
  case .some: false
  }
}


private struct Tables: GpuRiscvIommuProcessTableProvider {
  var pins = 0, releases = 0
  mutating func pinRiscvIommuProcessTables(of process: UInt64) -> RiscvIommuProcessTables? {
    guard process == 77 else { return nil }
    pins += 1
    return RiscvIommuProcessTables(table: 0x6000_0000, space: 7, mode: .sv39)
  }
  mutating func releaseRiscvIommuProcessTables(of process: UInt64, tables: RiscvIommuProcessTables) {
    XCTAssertEqual(process, 77)
    XCTAssertEqual(tables.space, 7)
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

final class GpuRiscvIommuSharedVirtualHardwareTests: XCTestCase {
  func testAttachAndOrderedRetirementReleaseTheExactPin() {
    let machine = Machine()
    var memory = Memory(m: machine), registers = Registers(m: machine)
    let unit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: 16, registers: &registers, memory: &memory)!
    XCTAssertTrue(unit.start(allDevicesBlocked: true, registers: &registers, memory: &memory))
    var domain = RiscvIommuDomain(space: 3, processBits: 8, unit: unit, memory: &memory)!
    var tables = Tables(), lane = Lane()
    let devices: [UInt32] = [0x500]
    var storage = [GpuRiscvIommuSharedVirtualSlot](repeating: GpuRiscvIommuSharedVirtualSlot(), count: 16)
    devices.withUnsafeBufferPointer { deviceBuffer in
      storage.withUnsafeMutableBufferPointer { slots in
        withUnsafeMutablePointer(to: &domain) { domainPointer in
          withUnsafeMutablePointer(to: &memory) { memoryPointer in
            withUnsafeMutablePointer(to: &registers) { registersPointer in
              withUnsafeMutablePointer(to: &tables) { tablesPointer in
                withUnsafeMutablePointer(to: &lane) { lanePointer in
                  guard var hardware = GpuRiscvIommuSharedVirtualHardware(
                    group: 9, domain: domainPointer, unit: unit, memory: memoryPointer,
                    registers: registersPointer, tables: tablesPointer, lane: lanePointer,
                    devices: deviceBuffer, slots: slots)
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
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 3, process: 77), "released process ID not reusable")
                }
              }
            }
          }
        }
      }
    }
  }
}
