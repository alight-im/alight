import Foundation
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import XCTest

/// An independent model of a RISC-V IOMMU: its registers, its command
/// queue and the architectural device directory → Sv39 table walk a device
/// transaction takes. The kernel's DMA path is judged by what a device
/// reaches through this walk, never by what the path believes it wrote.
final class IommuModel {
  var words: [UInt64: UInt64] = [:], owned: Set<UInt64> = [], next: UInt64 = 0x10_0000
  var cap: UInt64 = 0x10 | 1 << 9 | 1 << 10 | 1 << 25 | 46 << 32 | 7 << 38
  var features: UInt32 = 0
  var r32: [UInt32: UInt32] = [:], r64: [UInt32: UInt64] = [:]
  var head: UInt32 = 0, commandControl: UInt32 = 0, faultControl: UInt32 = 0
  var pageRequestControl: UInt32 = 0
  var deepest: UInt64 = 4
  var stuck = false, acknowledges = true, deviceAnswers = true, rejectNext = false
  var order: [String] = []
  /// The raw architectural command words in completion order, for tests
  /// that must prove the exact PASID, device, address and span operands.
  var commands: [(low: UInt64, high: UInt64)] = []
  private var pendingDevice = false
  func process() {
    guard !stuck, commandControl & 1 != 0, commandControl & 0x700 == 0 else { return }
    let queue = IommuModelWalk.physical(r64[0x18, default: 0])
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
      commands.append((low: low, high: words[queue + UInt64(head) * 16 + 8, default: 0]))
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
    var table = IommuModelWalk.physical(pointer)
    var level = levels
    while level > 1 {
      let entry = words[table + UInt64((device >> (leaf + 9 * (level - 2))) & 511) * 8, default: 0]
      guard entry & 1 == 1 else { return nil }
      table = IommuModelWalk.physical(entry)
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
        directory = IommuModelWalk.physical(entry)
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
      page = IommuModelWalk.physical(entry)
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
enum IommuModelWalk {
  static func physical(_ entry: UInt64) -> UInt64 { ((entry >> 10) & 0xfff_ffff_ffff) << 12 }
}
struct IommuModelMemory: RiscvIommuMemory {
  let m: IommuModel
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
struct IommuModelRegisters: RiscvIommuRegisters {
  let m: IommuModel
  func read32(_ o: UInt32) -> UInt32 {
    m.process()
    switch o {
    case 0x08: return m.features
    case 0x20: return m.head
    case 0x48: return m.commandControl | (m.acknowledges && m.commandControl & 1 != 0 ? 1 << 16 : 0)
    case 0x4c: return m.faultControl | (m.acknowledges && m.faultControl & 1 != 0 ? 1 << 16 : 0)
    case 0x50:
      return m.pageRequestControl
        | (m.acknowledges && m.pageRequestControl & 1 != 0 ? 1 << 16 : 0)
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
    case 0x50: m.pageRequestControl = v & 1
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
