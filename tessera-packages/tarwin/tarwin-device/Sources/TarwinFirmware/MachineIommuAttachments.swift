import TarwinDevice

// IOMMU attachment composition of machine inventory (Tarwin.md section
// 19.4 rule 1). Enumeration records what firmware says each device may
// request as; this file turns exactly that evidence into the requester
// lists a translation unit's domain owner attaches. It never falls back to
// a PCI address, a stream-shaped guess or identity translation.

/// One translation unit, scoped to the firmware evidence kind that named
/// it. Table-relative ACPI unit numbers and boot-local device-tree node
/// numbers are not interchangeable even when their scalar values compare
/// equal.
public enum MachineIommuUnit: Equatable, Hashable, Sendable {
  case deviceTree(controllerNode: UInt64)
  case iort(unit: UInt64)
  case vtd(unit: UInt64)
  case ivrs(unit: UInt64)
}

/// The complete requester set one inseparable group must attach in one
/// translation unit before any member's slot may be enabled. Requesters are
/// sorted and unique; membership stays in inventory order for exact failure
/// ownership and deterministic diagnostics.
public struct MachineIommuAttachmentPlan: Equatable {
  public let group: UInt64
  public let unit: MachineIommuUnit
  public let requesters: [UInt32]
  public let members: [DeviceLocation]

  public init(group: UInt64, unit: MachineIommuUnit, requesters: [UInt32], members: [DeviceLocation]) {
    self.group = group
    self.unit = unit
    self.requesters = requesters
    self.members = members
  }
}

/// One direct device-tree specifier the trusted unit owner could not reduce
/// to the scalar requester its backend programs. The cells are preserved
/// because their meaning belongs to that unit's binding.
public struct MachineIommuOpaqueSpecifier: Equatable {
  public let member: DeviceLocation
  public let controllerNode: UInt64
  public let cells: [UInt32]

  public init(member: DeviceLocation, controllerNode: UInt64, cells: [UInt32]) {
    self.member = member
    self.controllerNode = controllerNode
    self.cells = cells
  }
}

/// Why one group cannot be attached. Every member without translation
/// evidence uncovers the whole inseparable group, every opaque direct
/// specifier stays exact, and more than one unit means the group cannot be
/// represented by the singular domain model of the kernel slot boundary.
public struct MachineIommuAttachmentRefusal: Equatable {
  public let group: UInt64
  public let missingTranslations: [DeviceLocation]
  public let opaqueSpecifiers: [MachineIommuOpaqueSpecifier]
  /// First-seen distinct units named by otherwise usable evidence. More
  /// than one is the mixed-unit refusal.
  public let units: [MachineIommuUnit]

  public init(
    group: UInt64, missingTranslations: [DeviceLocation],
    opaqueSpecifiers: [MachineIommuOpaqueSpecifier], units: [MachineIommuUnit]
  ) {
    self.group = group
    self.missingTranslations = missingTranslations
    self.opaqueSpecifiers = opaqueSpecifiers
    self.units = units
  }

  public var mixedUnits: Bool { units.count > 1 }
}

public enum MachineIommuAttachmentDecision: Equatable {
  case attach(MachineIommuAttachmentPlan)
  case refuse(MachineIommuAttachmentRefusal)
}

private struct MachineIommuSpecifierKey: Hashable {
  let controllerNode: UInt64
  let cells: [UInt32]
}

/// Indexed attachment decisions of every grouped device in one machine
/// inventory. Build it once beside the inventory transaction; later lookup
/// is a direct dictionary probe rather than a scan of the machine. The
/// direct-specifier decoder is trusted platform evidence for the unit's own
/// binding. With the default nil decoder every direct specifier remains
/// opaque, which is the safe answer for a unit this composition does not
/// understand.
public struct MachineIommuAttachmentSet {
  private let decisions: [UInt64: MachineIommuAttachmentDecision]
  /// Group numbers in first-seen inventory order.
  public let groups: [UInt64]

  public init(
    inventory: MachineInventory,
    decodeDirectSpecifier: (UInt64, [UInt32]) -> UInt32? = { _, _ in nil }
  ) {
    var members: [UInt64: [DeviceLocation]] = [:]
    members.reserveCapacity(inventory.devices.count)
    var groupOrder: [UInt64] = []
    for device in inventory.devices {
      guard let group = device.group else { continue }
      if members[group] == nil { groupOrder.append(group) }
      members[group, default: []].append(device.location)
    }

    var decodedSpecifiers: [MachineIommuSpecifierKey: UInt32?] = [:]
    var composed: [UInt64: MachineIommuAttachmentDecision] = [:]
    composed.reserveCapacity(groupOrder.count)

    for group in groupOrder {
      guard let groupMembers = members[group] else { continue }
      var missing: [DeviceLocation] = []
      var opaque: [MachineIommuOpaqueSpecifier] = []
      var units: [MachineIommuUnit] = []
      var unitSet = Set<MachineIommuUnit>()
      var requesters = Set<UInt32>()

      func admit(_ unit: MachineIommuUnit, requester: UInt32) {
        if unitSet.insert(unit).inserted { units.append(unit) }
        requesters.insert(requester)
      }

      for member in groupMembers {
        guard let translation = inventory.iommuTranslations[member] else {
          missing.append(member)
          continue
        }
        switch translation {
        case .deviceTreeStream(let controllerNode, let streamId):
          admit(.deviceTree(controllerNode: controllerNode), requester: streamId)
        case .iortStream(let unit, let streamId):
          admit(.iort(unit: unit), requester: streamId)
        case .iortPlatformStreams(let streams):
          // A platform device may generate any stream of its component, so
          // every one is a requester the unit must translate before the
          // slot is enabled. An empty expansion is affirmative evidence of
          // no translated DMA: the device cannot be attached.
          if streams.isEmpty { missing.append(member) }
          for stream in streams {
            admit(.iort(unit: stream.unit), requester: stream.streamId)
          }
        case .vtdRequester(let unit, let requester):
          admit(.vtd(unit: unit), requester: UInt32(requester))
        case .ivrsDeviceIndex(let unit, let deviceIndex):
          admit(.ivrs(unit: unit), requester: UInt32(deviceIndex))
        case .deviceTreeSpecifiers(let specifiers):
          if specifiers.isEmpty { missing.append(member) }
          for specifier in specifiers {
            let key = MachineIommuSpecifierKey(
              controllerNode: specifier.controllerNode, cells: specifier.cells)
            let scalar: UInt32?
            if let cached = decodedSpecifiers[key] {
              scalar = cached
            } else {
              scalar = decodeDirectSpecifier(specifier.controllerNode, specifier.cells)
              decodedSpecifiers[key] = .some(scalar)
            }
            guard let requester = scalar else {
              opaque.append(
                MachineIommuOpaqueSpecifier(
                  member: member, controllerNode: specifier.controllerNode,
                  cells: specifier.cells))
              continue
            }
            admit(.deviceTree(controllerNode: specifier.controllerNode), requester: requester)
          }
        }
      }

      if missing.isEmpty, opaque.isEmpty, units.count == 1, !requesters.isEmpty,
        let unit = units.first
      {
        composed[group] = .attach(
          MachineIommuAttachmentPlan(
            group: group, unit: unit, requesters: requesters.sorted(),
            members: groupMembers))
      } else {
        composed[group] = .refuse(
          MachineIommuAttachmentRefusal(
            group: group, missingTranslations: missing, opaqueSpecifiers: opaque, units: units))
      }
    }

    decisions = composed
    groups = groupOrder
  }

  /// The exact attachment decision of one group, or nil when the group is
  /// absent from this machine inventory. Lookup is indexed by group.
  public func decision(forGroup group: UInt64) -> MachineIommuAttachmentDecision? {
    decisions[group]
  }
}
