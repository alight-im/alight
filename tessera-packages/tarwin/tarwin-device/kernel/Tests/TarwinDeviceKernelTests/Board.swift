import Foundation
import TarwinDevice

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

  /// One register mapping in a process: what `mapRegisters` made.
  struct Mapping: Equatable {
    var group: UInt64, epoch: UInt64, process: UInt64
    var base: UInt64, bytes: UInt64, frameBuffer: Bool, address: UInt64
  }
  /// The register mappings that exist. Revoking a group's maps removes
  /// them, as an address space does.
  var mappings: [Mapping] = []
  var mapCalls = 0
  /// The next `mapRegisters` answers this instead of mapping.
  var mapRefusal: MmioMapOutcome? = nil
  private var nextAddress: UInt64 = 0x7000_0000

  func map(lease: GroupLease, process: UInt64, base: UInt64, bytes: UInt64, cache: DeviceCache)
    -> MmioMapOutcome
  {
    note {
      $0.mapCalls += 1
      if let refusal = $0.mapRefusal {
        $0.mapRefusal = nil
        return refusal
      }
      let address = $0.nextAddress
      $0.nextAddress += bytes + 4096
      $0.mappings.append(
        Mapping(
          group: lease.group, epoch: lease.epoch, process: process, base: base, bytes: bytes,
          frameBuffer: cache == .frameBuffer, address: address))
      return .mapped(address)
    }
  }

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
  mutating func revokeMaps(group: UInt64) -> Bool {
    guard board.step("maps-\(group)") else { return false }
    board.note { $0.mappings.removeAll { $0.group == group } }
    return true
  }
  mutating func retireDma(group: UInt64) -> Bool { board.step("dma-\(group)") }
  mutating func reset(group: UInt64) -> Bool { board.step("reset-\(group)") }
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
