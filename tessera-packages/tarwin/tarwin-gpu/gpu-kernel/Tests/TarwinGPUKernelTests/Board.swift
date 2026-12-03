// The test hardware of tarwin-device/kernel's tests, which a test target
// cannot import: the fence space is tested over the real device space.
import Foundation
import TarwinDevice
import TarwinGPU
import TarwinGPUKernel

/// The hardware behind the registry of a test: configuration registers,
/// power and reset controls, the isolation of a group and its teardown.
/// Each records what reached it, so a test can tell an operation that
/// touched the device from one refused before it.
final class Board: @unchecked Sendable {
  private let lock = NSLock()
  var registers: [UInt64: [UInt32: UInt32]] = [:]
  var withoutConfig: Set<UInt64> = []
  var configReads = 0
  var configWrites = 0
  var recorded: [GroupLease] = []
  var isolated: [(group: UInt64, epoch: UInt64)] = []
  var refuseIsolation = false
  var power: [UInt64: DevicePowerState] = [:]
  var powerWrites = 0
  var resetsStarted: [UInt64: Int] = [:]
  /// How many polls a reset of a node stays unfinished.
  var resetPolls: [UInt64: Int] = [:]
  /// What the teardown of a group did, in order.
  var teardown: [String] = []
  /// A step named here ("dma-7") does not finish.
  var stuck: Set<String> = []
  /// The pages the enumeration designated as doorbells, and what stands
  /// behind each.
  var doorbellPages: [DoorbellPageKey: DoorbellBacking] = [:]
  /// What the client translation of this machine enforces.
  var doorbellTranslation = DoorbellTranslationFacts.nativeStageOne
  /// The doorbell mappings that exist in address spaces, and how each is
  /// kept write-only.
  var doorbellMaps: [KernelDoorbellMapping] = []
  var doorbellEnforcements: [DoorbellEnforcement] = []
  /// What the address space answers the next mappings instead of mapping.
  var doorbellMapRefusal: DoorbellMapOutcome? = nil
  /// While set, an unmapping has not reached every CPU yet.
  var doorbellUnmapsPending = false
  /// The GPU memory charged to each process, by koid, and the limit every
  /// process's footprint has.
  var gpuFootprint: [UInt64: UInt64] = [:]
  var footprintLimit = UInt64.max
  /// What the footprint's owner answers the next charges instead.
  var memoryChargeRefusal: DeviceMemoryCharge? = nil
  /// The device memory mappings that exist in address spaces, by name.
  var memoryMaps: [UInt64: BoardMemoryMap] = [:]
  var nextMemoryAddress: UInt64 = 0x7000_0000_0000
  /// What the address space answers the next mappings instead of mapping.
  var memoryMapRefusal: DeviceMemoryMapOutcome? = nil
  /// While set, an unmapping has not reached every CPU yet.
  var memoryUnmapsPending = false

  func note<R>(_ body: (Board) -> R) -> R {
    lock.lock()
    defer { lock.unlock() }
    return body(self)
  }
  func hasConfig(_ node: UInt64) -> Bool { note { !$0.withoutConfig.contains(node) } }
  func isolate(_ group: UInt64, _ epoch: UInt64) -> Bool {
    note {
      guard !$0.refuseIsolation else { return false }
      $0.isolated.append((group, epoch))
      return true
    }
  }
  fileprivate func step(_ name: String) -> Bool {
    note {
      $0.teardown.append(name)
      return !$0.stuck.contains(name)
    }
  }
}

/// Registers from 0x40 are ordinary read-write registers; lower ones are the
/// standard header, which a driver may only read.
struct BoardConfig: SlotConfigSpace {
  let board: Board
  let node: UInt64
  func policy(offset: UInt32, width: UInt32) -> ConfigPolicy {
    let mask: UInt32 = width == 1 ? 0xff : width == 2 ? 0xffff : 0xffff_ffff
    return ConfigPolicy(writable: offset >= 0x40 ? mask : 0, plainReadWrite: offset >= 0x40)
  }
  mutating func read(offset: UInt32, width: UInt32) -> ConfigReply {
    board.note {
      $0.configReads += 1
      return .value($0.registers[node]?[offset] ?? 0)
    }
  }
  mutating func write(offset: UInt32, width: UInt32, value: UInt32) -> Bool {
    board.note {
      $0.configWrites += 1
      $0.registers[node, default: [:]][offset] = value
      return true
    }
  }
}

struct BoardControl: DevicePowerHardware, DeviceResetHardware {
  let board: Board
  let node: UInt64
  mutating func configurePowerDomain(for target: DevicePowerState) -> DeviceControlCompletion {
    .complete
  }
  mutating func writeBusPower(_ target: DevicePowerState) -> DeviceControlCompletion {
    board.note {
      $0.powerWrites += 1
      $0.power[node] = target
      return .complete
    }
  }
  mutating func readBusPower() -> DevicePowerRead {
    board.note { .state($0.power[node] ?? .d0) }
  }
  mutating func startReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    board.note {
      $0.resetsStarted[node, default: 0] += 1
      return ($0.resetPolls[node] ?? 0) > 0 ? .uncertain : .complete
    }
  }
  mutating func pollReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    board.note {
      let left = $0.resetPolls[node] ?? 0
      guard left > 1 else {
        $0.resetPolls[node] = 0
        return .complete
      }
      $0.resetPolls[node] = left - 1
      return .uncertain
    }
  }
}

struct BoardTeardown: GroupTeardown {
  let board: Board
  mutating func maskInterrupts(group: UInt64) -> Bool { board.step("mask-\(group)") }
  mutating func revokeMaps(group: UInt64) -> Bool { board.step("maps-\(group)") }
  mutating func retireDma(group: UInt64) -> Bool { board.step("dma-\(group)") }
  mutating func reset(group: UInt64) -> Bool { board.step("reset-\(group)") }
}

/// A device memory mapping as the address space made it.
struct BoardMemoryMap: Equatable {
  let mapping: KernelDeviceMemoryMapping
  let address: UInt64
}

/// A page of a device's register aperture.
struct DoorbellPageKey: Hashable {
  let identity: UInt64
  let aperture: Int
  let offset: UInt64
}

/// One PCI function with its own IOMMU group (`group` nil: none), reporting
/// D0 and D3hot.
func function(
  _ id: UInt16, group: UInt64?, powerStates: UInt8 = 0b1001, mmio: [MmioAperture] = []
) -> HardwareDevice {
  HardwareDevice(
    location: .pci(segment: 0, requester: id), parent: nil,
    stable: StableDeviceID(high: 1, low: UInt64(id)), identity: UInt64(id), deviceClass: 0,
    group: group, mmio: mmio, wiredInterrupts: 1, powerStates: powerStates, wakeCapable: false)
}
