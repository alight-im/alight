// Manager-side decoding and validation of the fixed DeviceRoot records
// (Tarwin.md sections 9.4 and 19.1). The kernel owns the registry facts; this
// boundary owns the manager's fail-closed interpretation of their wire form.

import TarwinDevice

/// Why one fixed 512-byte DeviceRoot node record is not usable as hardware
/// evidence. Reserved words and trailing aperture slots are part of the wire
/// contract: accepting nonzero data there would let a future or corrupted
/// writer smuggle semantics a version-1 manager cannot enforce.
public enum DeviceRootNodeRecordRejection: Error, Equatable, Sendable {
  /// Fewer than 512 bytes were presented.
  case truncated(expected: Int, actual: Int)
  /// Word zero is not the version this manager implements.
  case unsupportedVersion(UInt64)
  /// Boot-local node identifier zero is never a hardware node.
  case zeroNode
  /// A node cannot be its own provider.
  case selfParent(UInt64)
  /// The location kind is neither PCI nor firmware.
  case unknownLocation(UInt64)
  case pciSegmentOverflow(UInt64)
  case pciRequesterOverflow(UInt64)
  /// Firmware locations have no second location word in version 1.
  case nonzeroFirmwareLocationExtension(UInt64)
  /// The salted stable identity may not be all zero.
  case zeroStableIdentity
  case deviceClassOverflow(UInt64)
  case wiredInterruptOverflow(UInt64)
  case powerStateOverflow(UInt64)
  /// Bits outside D0...D3cold are reserved in version 1.
  case invalidPowerStates(UInt64)
  /// Every assignable or merely enumerable device must report D0 support.
  case missingD0(UInt64)
  /// Wake capability is one bit in version 1; all other flag bits are zero.
  case invalidWakeFlags(UInt64)
  case revisionOverflow(UInt64)
  case apertureCountOverflow(UInt64)
  case invalidApertureFlags(index: Int, flags: UInt64)
  case invalidAperture(index: Int)
  case overlappingApertures(first: Int, second: Int)
  /// Aperture entries after the record's count are reserved and must be zero.
  case nonzeroTrailingAperture(index: Int)
}

/// Why one fixed 528-byte DeviceRoot event record is not usable as a hardware
/// registry event.
public enum DeviceRootEventRecordRejection: Error, Equatable, Sendable {
  /// Fewer than 528 bytes were presented.
  case truncated(expected: Int, actual: Int)
  case unknownKind(UInt64)
  case zeroRemovedNode
  /// `index` is the event word number. Removal records carry no node body,
  /// and addition word one is reserved.
  case nonzeroReservedWord(index: Int)
  case malformedNode(DeviceRootNodeRecordRejection)
}

/// Strict little-endian decoding for the version-1 DeviceRoot wire records.
/// The decoder validates everything one record can prove without access to
/// the rest of its batch; batch topology and overlap rules are validated by
/// the snapshot/event validators below. A rejection never produces a partial
/// node or event.
public enum DeviceRootWire {
  @inline(__always)
  private static func word(_ bytes: UnsafeRawBufferPointer, at index: Int) -> UInt64 {
    let base = index * 8
    var value: UInt64 = 0
    for byte in 0..<8 {
      value |= UInt64(bytes[base + byte]) << UInt64(byte * 8)
    }
    return value
  }

  private static func decodeLocation(
    kind: UInt64, first: UInt64, second: UInt64
  ) -> Result<DeviceLocation, DeviceRootNodeRecordRejection> {
    switch kind {
    case DeviceRootRecord.locationPci:
      guard first <= UInt64(UInt16.max) else {
        return .failure(.pciSegmentOverflow(first))
      }
      guard second <= UInt64(UInt16.max) else {
        return .failure(.pciRequesterOverflow(second))
      }
      return .success(.pci(segment: UInt16(first), requester: UInt16(second)))
    case DeviceRootRecord.locationFirmware:
      guard second == 0 else {
        return .failure(.nonzeroFirmwareLocationExtension(second))
      }
      return .success(.firmware(first))
    default:
      return .failure(.unknownLocation(kind))
    }
  }

  /// Decode one node record. `bytes` may be a larger caller buffer; only the
  /// first 512 bytes are the record. Every aperture outside the published
  /// count must be zero, so decoding does not depend on initialized memory
  /// beyond the semantic record.
  public static func decodeNode(
    _ bytes: UnsafeRawBufferPointer
  ) -> Result<RegistryNode, DeviceRootNodeRecordRejection> {
    guard bytes.count >= DeviceRootRecord.nodeBytes else {
      return .failure(.truncated(expected: DeviceRootRecord.nodeBytes, actual: bytes.count))
    }
    let version = word(bytes, at: 0)
    guard version == DeviceRootRecord.version else {
      return .failure(.unsupportedVersion(version))
    }
    let id = word(bytes, at: 1)
    guard id != 0 else { return .failure(.zeroNode) }
    let parent = word(bytes, at: 2)
    guard parent != id else { return .failure(.selfParent(id)) }

    let location: DeviceLocation
    switch decodeLocation(kind: word(bytes, at: 3), first: word(bytes, at: 4), second: word(bytes, at: 5)) {
    case .success(let decoded): location = decoded
    case .failure(let rejection): return .failure(rejection)
    }

    let stable = StableDeviceID(high: word(bytes, at: 6), low: word(bytes, at: 7))
    guard stable.high != 0 || stable.low != 0 else { return .failure(.zeroStableIdentity) }
    let identity = word(bytes, at: 8)
    let classWord = word(bytes, at: 9)
    guard classWord <= UInt64(UInt32.max) else {
      return .failure(.deviceClassOverflow(classWord))
    }
    let groupWord = word(bytes, at: 10)
    let apertureCountWord = word(bytes, at: 11)
    guard apertureCountWord <= UInt64(MmioApertureList.capacity) else {
      return .failure(.apertureCountOverflow(apertureCountWord))
    }
    let wiredWord = word(bytes, at: 12)
    guard wiredWord <= UInt64(UInt16.max) else {
      return .failure(.wiredInterruptOverflow(wiredWord))
    }
    let powerWord = word(bytes, at: 13)
    guard powerWord <= UInt64(UInt8.max) else {
      return .failure(.powerStateOverflow(powerWord))
    }
    guard powerWord & ~UInt64(31) == 0 else {
      return .failure(.invalidPowerStates(powerWord))
    }
    guard powerWord & UInt64(DevicePowerState.d0.bit) != 0 else {
      return .failure(.missingD0(powerWord))
    }
    let wakeWord = word(bytes, at: 14)
    guard wakeWord == 0 || wakeWord == DeviceRootRecord.deviceWakeCapable else {
      return .failure(.invalidWakeFlags(wakeWord))
    }
    let revisionWord = word(bytes, at: 15)
    guard revisionWord <= UInt64(UInt8.max) else {
      return .failure(.revisionOverflow(revisionWord))
    }

    var apertures = MmioApertureList()
    let apertureCount = Int(apertureCountWord)
    for index in 0..<MmioApertureList.capacity {
      let baseWord = 16 + index * 3
      let base = word(bytes, at: baseWord)
      let length = word(bytes, at: baseWord + 1)
      let flags = word(bytes, at: baseWord + 2)
      if index >= apertureCount {
        guard base == 0, length == 0, flags == 0 else {
          return .failure(.nonzeroTrailingAperture(index: index))
        }
        continue
      }
      guard flags == 0 || flags == DeviceRootRecord.apertureFrameBuffer else {
        return .failure(.invalidApertureFlags(index: index, flags: flags))
      }
      let range = DeviceRange(base: base, length: length)
      guard range.valid() else { return .failure(.invalidAperture(index: index)) }
      _ = apertures.append(
        MmioAperture(range: range, frameBuffer: flags == DeviceRootRecord.apertureFrameBuffer))
    }
    if apertureCount > 1 {
      for first in 0..<(apertureCount - 1) {
        for second in (first + 1)..<apertureCount {
          if apertures[first].range.overlaps(apertures[second].range) {
            return .failure(.overlappingApertures(first: first, second: second))
          }
        }
      }
    }

    return .success(
      RegistryNode(
        id: id, parentID: parent,
        device: HardwareDevice(
          location: location, parent: nil, stable: stable, identity: identity,
          deviceClass: UInt32(classWord), revision: UInt8(revisionWord),
          group: groupWord == 0 ? nil : groupWord, mmio: apertures,
          wiredInterrupts: UInt16(wiredWord), powerStates: UInt8(powerWord),
          wakeCapable: wakeWord == DeviceRootRecord.deviceWakeCapable)))
  }

  /// Decode one event record. Removal records must have a zero addition body;
  /// addition records must have a zero reserved word one and then contain a
  /// complete valid node record. Batch ordering is checked separately because
  /// one event cannot prove it.
  public static func decodeEvent(
    _ bytes: UnsafeRawBufferPointer
  ) -> Result<RegistryEvent, DeviceRootEventRecordRejection> {
    guard bytes.count >= DeviceRootRecord.eventBytes else {
      return .failure(.truncated(expected: DeviceRootRecord.eventBytes, actual: bytes.count))
    }
    switch word(bytes, at: 0) {
    case DeviceRootRecord.eventOrderlyRemoval, DeviceRootRecord.eventSurpriseRemoval:
      let kind = word(bytes, at: 0)
      let id = word(bytes, at: 1)
      guard id != 0 else { return .failure(.zeroRemovedNode) }
      for index in 2..<DeviceRootRecord.eventWords {
        guard word(bytes, at: index) == 0 else {
          return .failure(.nonzeroReservedWord(index: index))
        }
      }
      return .success(.removed(id, kind == DeviceRootRecord.eventSurpriseRemoval ? .surprise : .orderly))
    case DeviceRootRecord.eventAddition:
      guard word(bytes, at: 1) == 0 else {
        return .failure(.nonzeroReservedWord(index: 1))
      }
      let nodeBytes = UnsafeRawBufferPointer(rebasing: bytes[16...])
      switch decodeNode(nodeBytes) {
      case .success(let node): return .success(.added(node))
      case .failure(let rejection): return .failure(.malformedNode(rejection))
      }
    case let kind:
      return .failure(.unknownKind(kind))
    }
  }
}

private struct DeviceRootWireRange {
  let node: UInt64
  let aperture: Int
  let range: DeviceRange
}

/// Why a complete snapshot batch cannot be trusted even though every fixed
/// node record decoded. These are the topology and machine-consistency rules
/// the mirror would otherwise discover only after shell-specific partial
/// handling.
public enum DeviceRootSnapshotBatchRejection: Equatable, Sendable {
  case duplicateNode(index: Int, earlier: Int)
  case parentNotYetPublished(index: Int, parent: UInt64)
  case duplicateStableIdentity(index: Int, earlier: Int)
  case duplicateLocation(index: Int, earlier: Int)
  case overlappingApertures(
    firstNode: UInt64, firstAperture: Int, secondNode: UInt64, secondAperture: Int)
}

/// Why an event batch cannot be trusted even though every event record
/// decoded. Whether an addition parent already exists in the mirrored machine
/// is mirror state and remains checked by `DeviceRootInventoryMirror`; this
/// validator proves every rule internal to the wire batch itself.
public enum DeviceRootEventBatchRejection: Equatable, Sendable {
  case additionBeforeRemoval(index: Int)
  case duplicateRemoval(index: Int, earlier: Int)
  case duplicateAddition(index: Int, earlier: Int)
  case nodeRemovedAndAdded(index: Int, earlier: Int)
  case parentRemovedInBatch(index: Int, parent: UInt64)
  case parentAdditionNotPrior(index: Int, parent: UInt64)
  case duplicateStableIdentity(index: Int, earlier: Int)
  case duplicateLocation(index: Int, earlier: Int)
  case overlappingAdditionApertures(
    firstNode: UInt64, firstAperture: Int, secondNode: UInt64, secondAperture: Int)
}

/// Batch validation for decoded DeviceRoot records. These validators are
/// pure and allocation-bounded by the hardware-registry limit; they do not
/// mutate or query the manager registry.
public enum DeviceRootWireBatch {
  private static func overlapRejection(
    in nodes: [RegistryNode]
  ) -> (firstNode: UInt64, firstAperture: Int, secondNode: UInt64, secondAperture: Int)? {
    var ranges: [DeviceRootWireRange] = []
    for node in nodes {
      for aperture in 0..<node.device.mmio.count {
        ranges.append(
          DeviceRootWireRange(
            node: node.id, aperture: aperture, range: node.device.mmio[aperture].range))
      }
    }
    ranges.sort { left, right in
      if left.range.base != right.range.base { return left.range.base < right.range.base }
      if left.node != right.node { return left.node < right.node }
      return left.aperture < right.aperture
    }
    guard ranges.count > 1 else { return nil }
    for index in 1..<ranges.count {
      if ranges[index - 1].range.overlaps(ranges[index].range) {
        return (
          ranges[index - 1].node, ranges[index - 1].aperture,
          ranges[index].node, ranges[index].aperture)
      }
    }
    return nil
  }

  /// Validate one complete parent-first snapshot. An empty snapshot is a
  /// valid machine state (every device may have departed); malformed topology
  /// is not repaired or partially consumed.
  public static func validateSnapshot(
    _ nodes: [RegistryNode]
  ) -> DeviceRootSnapshotBatchRejection? {
    var ids: [UInt64: Int] = [:]
    var stableIDs: [StableDeviceID: Int] = [:]
    var locations: [DeviceLocation: Int] = [:]
    for index in nodes.indices {
      let node = nodes[index]
      if let earlier = ids[node.id] {
        return .duplicateNode(index: index, earlier: earlier)
      }
      ids[node.id] = index
      if node.parentID != 0, ids[node.parentID] == nil {
        return .parentNotYetPublished(index: index, parent: node.parentID)
      }
      if let earlier = stableIDs[node.device.stable] {
        return .duplicateStableIdentity(index: index, earlier: earlier)
      }
      stableIDs[node.device.stable] = index
      if let earlier = locations[node.device.location] {
        return .duplicateLocation(index: index, earlier: earlier)
      }
      locations[node.device.location] = index
    }
    if let overlap = overlapRejection(in: nodes) {
      return .overlappingApertures(
        firstNode: overlap.firstNode, firstAperture: overlap.firstAperture,
        secondNode: overlap.secondNode, secondAperture: overlap.secondAperture)
    }
    return nil
  }

  /// Validate one registry delta. Removals must precede additions, boot-local
  /// node identifiers cannot mean two things in one batch, and a parent added
  /// in the batch must precede its child. A replacement at the same physical
  /// location or stable identity is legitimate when it is represented as
  /// removal plus a fresh addition, so those identities are compared only
  /// within the addition half.
  public static func validateEvents(
    _ events: [RegistryEvent]
  ) -> DeviceRootEventBatchRejection? {
    var removals: [UInt64: Int] = [:]
    var additions: [UInt64: (index: Int, node: RegistryNode)] = [:]
    var additionPhase = false
    for index in events.indices {
      switch events[index] {
      case .removed(let id, _):
        if additionPhase { return .additionBeforeRemoval(index: index) }
        if let earlier = removals[id] {
          return .duplicateRemoval(index: index, earlier: earlier)
        }
        if let added = additions[id] {
          return .nodeRemovedAndAdded(index: index, earlier: added.index)
        }
        removals[id] = index
      case .added(let node):
        additionPhase = true
        if let earlier = additions[node.id] {
          return .duplicateAddition(index: index, earlier: earlier.index)
        }
        if let earlier = removals[node.id] {
          return .nodeRemovedAndAdded(index: index, earlier: earlier)
        }
        if node.parentID != 0 {
          if removals[node.parentID] != nil {
            return .parentRemovedInBatch(index: index, parent: node.parentID)
          }
          if let parent = additions[node.parentID], parent.index >= index {
            return .parentAdditionNotPrior(index: index, parent: node.parentID)
          }
        }
        additions[node.id] = (index, node)
      }
    }

    let addedNodes = additions.values.sorted { $0.index < $1.index }.map { $0.node }
    for node in addedNodes {
      guard let addition = additions[node.id] else { continue }
      if node.parentID != 0, let parent = additions[node.parentID], parent.index >= addition.index {
        return .parentAdditionNotPrior(index: addition.index, parent: node.parentID)
      }
    }
    var stableIDs: [StableDeviceID: Int] = [:]
    var locations: [DeviceLocation: Int] = [:]
    for node in addedNodes {
      guard let addition = additions[node.id] else { continue }
      if let earlier = stableIDs[node.device.stable] {
        return .duplicateStableIdentity(index: addition.index, earlier: earlier)
      }
      stableIDs[node.device.stable] = addition.index
      if let earlier = locations[node.device.location] {
        return .duplicateLocation(index: addition.index, earlier: earlier)
      }
      locations[node.device.location] = addition.index
    }
    if let overlap = overlapRejection(in: addedNodes) {
      return .overlappingAdditionApertures(
        firstNode: overlap.firstNode, firstAperture: overlap.firstAperture,
        secondNode: overlap.secondNode, secondAperture: overlap.secondAperture)
    }
    return nil
  }
}
