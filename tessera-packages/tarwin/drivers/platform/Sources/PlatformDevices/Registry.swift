// Joining the firmware description to the kernel's device registry.
//
// The kernel enumerates firmware-described devices itself (Tarwin.md section
// 19.1) and its registry is where slots come from, but a registry record
// carries only a 64-bit digest of the device's first identifier: not the
// `compatible` list, `_CID`, `_UID` or model that DeviceKit matches on
// (DeviceKit.md section 10.4, appendix A.3). The manager reads those from
// the firmware description through this package, and this file says which
// registry node each description belongs to.
//
// The key is the stable identifier. The kernel derives a firmware device's
// from its firmware path, byte for byte, and the manager holds the same
// derivation for the nodes drivers publish; so the path of a described node
// names its registry record exactly, with nothing inferred from order or
// resemblance. A description the registry's own evidence contradicts is not
// attached to anything.

import TarwinDeviceKit

/// One firmware device of the kernel's registry, as the `DeviceRoot` reader
/// sees it.
public struct PlatformRegistryRecord: Sendable {
  /// The registry's identifier of the node.
  public let id: UInt64
  public let stable: StableNodeID
  /// The register apertures the device's slot would grant.
  public let memory: [(base: UInt64, length: UInt64)]
  /// How many wired interrupts the slot would grant.
  public let wiredInterrupts: Int

  public init(
    id: UInt64, stable: StableNodeID, memory: [(base: UInt64, length: UInt64)] = [],
    wiredInterrupts: Int = 0
  ) {
    self.id = id
    self.stable = stable
    self.memory = memory
    self.wiredInterrupts = wiredInterrupts
  }
}

/// Why a description was not attached to the registry node its path names.
public enum PlatformContradiction: Error, Equatable, Sendable {
  /// The registry gives the device a register aperture that lies in no
  /// memory block firmware describes for it.
  case memory(base: UInt64, length: UInt64)
  /// The registry gives the device more interrupts than firmware describes.
  case interrupts(registry: Int, firmware: Int)
  /// Two registry records, or two described nodes, have this stable
  /// identifier, so neither can be told from the other.
  case ambiguous
  /// The record's stable identifier is not the one this node's path gives:
  /// it stands for another device.
  case otherDevice
}

/// Which registry node each firmware description belongs to.
public struct PlatformBinding: Sendable {
  /// Descriptions by registry node identifier.
  public let nodes: [UInt64: PlatformNode]
  /// Described nodes whose registry record disagrees with them.
  public let contradicted: [(id: UInt64, path: String, why: PlatformContradiction)]
  /// Paths firmware describes that the registry holds no device for: one
  /// the kernel keeps to itself or folded into a PCI function, or one whose
  /// description the kernel could not use.
  public let unregistered: [String]

  /// What the manager publishes for registry node `id`: its name, its
  /// position and the `dt.*` or `acpi.*` properties drivers are matched on.
  public func description(of id: UInt64) -> NodeDescriptionInput? { nodes[id]?.description }
}

extension PlatformNode {
  /// The path as the kernel writes it when it derives the device's stable
  /// identifier: a device-tree path as it is, an ACPI path with every name
  /// segment at its full four characters (`\_SB_.PCI0.ISA_.RTC_`).
  public var busPath: [UInt8] {
    switch source {
    case .deviceTree: return Array(path.utf8)
    case .acpi:
      var out: [UInt8] = []
      var segment = 0
      func pad() {
        while segment > 0, segment < 4 {
          out.append(0x5f)
          segment += 1
        }
        segment = 0
      }
      for byte in path.utf8 {
        switch byte {
        case 0x5c:
          out.append(byte)
        case 0x2e:
          pad()
          out.append(byte)
        default:
          out.append(byte)
          segment += 1
        }
      }
      pad()
      return out
    }
  }

  /// Whether a slot with these resources stays inside what firmware
  /// describes for the device.
  func contradiction(of record: PlatformRegistryRecord) -> PlatformContradiction? {
    var described = 0
    for resource in resources {
      switch resource {
      case .interrupt, .interruptCells, .gpioInterrupt: described += 1
      case .memory, .ports, .i2c, .spi, .uart, .gpioLine: break
      }
    }
    guard record.wiredInterrupts <= described else {
      return .interrupts(registry: record.wiredInterrupts, firmware: described)
    }
    for aperture in record.memory {
      var inside = false
      for case .memory(let base, let length) in resources
      where aperture.base >= base && aperture.length <= length
        && aperture.base - base <= length - aperture.length
      {
        inside = true
        break
      }
      guard inside else { return .memory(base: aperture.base, length: aperture.length) }
    }
    return nil
  }
}

extension PlatformInventory {
  /// Attaches each described node to the registry record with its stable
  /// identifier. `stableIdentity` is the system's derivation from a bus path
  /// (DeviceKit.md section 5.1); it answers nil for a path it refuses.
  ///
  /// One derivation and one lookup per described node, one insertion per
  /// record: the cost does not depend on how the two lists are ordered.
  public func bind(
    _ records: [PlatformRegistryRecord], stableIdentity: ([UInt8]) -> StableNodeID?
  ) -> PlatformBinding {
    var byStable: [StableNodeID: Int] = [:]
    var repeated: Set<StableNodeID> = []
    byStable.reserveCapacity(records.count)
    for (index, record) in records.enumerated()
    where byStable.updateValue(index, forKey: record.stable) != nil {
      repeated.insert(record.stable)
    }
    var bound: [UInt64: PlatformNode] = [:]
    var contradicted: [(id: UInt64, path: String, why: PlatformContradiction)] = []
    var unregistered: [String] = []
    var claimed: [StableNodeID: String] = [:]
    for node in nodes {
      guard let stable = stableIdentity(node.busPath), let index = byStable[stable] else {
        unregistered.append(node.path)
        continue
      }
      let record = records[index]
      if let first = claimed.updateValue(node.path, forKey: stable) {
        // The derivation gave two paths one identifier: the record is
        // neither's.
        if bound.removeValue(forKey: record.id) != nil {
          contradicted.append((record.id, first, .ambiguous))
        }
        contradicted.append((record.id, node.path, .ambiguous))
        continue
      }
      if repeated.contains(stable) {
        contradicted.append((record.id, node.path, .ambiguous))
      } else if let why = node.contradiction(of: record) {
        contradicted.append((record.id, node.path, why))
      } else {
        bound[record.id] = node
      }
    }
    return PlatformBinding(nodes: bound, contradicted: contradicted, unregistered: unregistered)
  }
}
