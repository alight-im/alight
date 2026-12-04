import TarwinSched
import TarwinSchedPorts

/// Thread areas as a kernel would keep them: pinned, aligned, and full of
/// whatever was there before.
final class Areas: LazyVectorStorage {
  private struct Key: Hashable {
    let thread: UInt64
    let unit: UInt8
  }
  private var areas: [Key: UnsafeMutableRawBufferPointer] = [:]
  var lookups = 0

  deinit { for area in areas.values { area.deallocate() } }

  @discardableResult
  func give(_ unit: ExtendedVectorUnit, thread: UInt64, bytes: Int, alignment: Int) -> LazyVectorArea {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: alignment)
    memory.initializeMemory(as: UInt8.self, repeating: 0xA5)
    areas[Key(thread: thread, unit: unit.rawValue)]?.deallocate()
    areas[Key(thread: thread, unit: unit.rawValue)] = memory
    return LazyVectorArea(address: UInt64(UInt(bitPattern: memory.baseAddress!)), count: bytes)
  }

  func take(_ unit: ExtendedVectorUnit, thread: UInt64) {
    areas.removeValue(forKey: Key(thread: thread, unit: unit.rawValue))?.deallocate()
  }

  func release(thread: UInt64) -> UInt8 {
    var released: UInt8 = 0
    for unit in [ExtendedVectorUnit.sve, .sme, .amx] {
      let key = Key(thread: thread, unit: unit.rawValue)
      if let memory = areas.removeValue(forKey: key) {
        memory.deallocate()
        released |= unit.bit
      }
    }
    return released
  }

  func area(of unit: ExtendedVectorUnit, thread: UInt64) -> LazyVectorArea? {
    lookups += 1
    guard let memory = areas[Key(thread: thread, unit: unit.rawValue)] else { return nil }
    return LazyVectorArea(address: UInt64(UInt(bitPattern: memory.baseAddress!)), count: memory.count)
  }
}

func memory(_ area: LazyVectorArea) -> UnsafeMutableRawPointer {
  UnsafeMutableRawPointer(bitPattern: UInt(area.address))!
}

/// The architecture's own switch, which these tests do not look at.
struct OrdinaryMachine: SchedulerMachine {
  mutating func save(thread: UInt64) {}
  mutating func restore(thread: UInt64) {}
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

/// Long enough on a CPU that a yield hands it to the other thread.
let tick: UInt64 = 1_000_000
