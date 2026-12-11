import KCore

/// One SMMUv3 unit of the firmware's I/O remapping table and the exact
/// stream identifier one PCI requester's translations arrive under. The
/// table identifies a remapping unit, not an isolation group or slot. Its
/// register window must also be reserved by the trusted platform memory map.
public struct FirmwareSmmuv3: Equatable {
  /// The architectural register space: page zero at the base, page one 64
  /// KiB into the window (ARM IHI0070 section 6).
  public let registers: DeviceRange
  /// The stream identifier the requester's transactions arrive under, after
  /// the root complex's input-to-output mapping.
  public let streamId: UInt32
  /// The root complex's cache-coherent attribute. A non-coherent device
  /// needs cache maintenance around DMA the platform does not snoop.
  public let coherent: Bool
  /// The wired interrupt numbers the table gives the unit's event queue,
  /// page-request interface, global error and sync completion. Zero is a
  /// legitimate firmware answer for a unit whose interrupts arrive as MSI.
  public let eventGsiv: UInt32
  public let priGsiv: UInt32
  public let gerrGsiv: UInt32
  public let syncGsiv: UInt32
}

/// Conservative subset of the ACPI IORT: the one PCI root complex of the
/// selected segment, the SMMUv3 unit its mapping names for the requester,
/// and the exact stream identifier the requester arrives under. SMMUv1/v2
/// units, vendor-specific SMMUv3 models, malformed mappings, mappings to
/// nodes that cannot translate the traffic and unknown node types are
/// rejected rather than driving a device without the firmware's complete
/// translation constraints; interrupt-terminating mappings to ITS groups
/// are validated and ignored because the kernel remaps every interrupt
/// itself. The source must be the complete immutable table selected by the
/// ACPI root. Nil means the firmware does not isolate the requester through
/// one generic SMMUv3, so no slot may be created for it.
public func firmwareIortSmmuv3<S: ByteSource>(
  _ table: S, segment: UInt16, requester: UInt16,
  reservedRegisters: (DeviceRange) -> Bool
) -> FirmwareSmmuv3? {
  let length = table.byteCount()
  guard length >= 48, length <= 1 << 20 else { return nil }
  func le(_ at: UInt64, _ size: UInt64) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<size { value |= UInt64(table.byteAt(at + i)) << (8 * i) }
    return value
  }
  guard le(0, 4) == 0x5452_4f49, le(4, 4) == length, le(44, 4) == 0 else { return nil }
  var checksum: UInt8 = 0
  for i in 0..<length { checksum &+= table.byteAt(i) }
  guard checksum == 0 else { return nil }
  let nodeCount = le(36, 4)
  var at = le(40, 4)
  guard at >= 48, at < length, nodeCount != 0, nodeCount <= length / 16 else { return nil }

  // One structural pass over every node. Nothing here allocates: node and
  // mapping references are answered by bounded rescans of the same bytes.
  var rcAt: UInt64?
  var rcCoherent = false
  var counted: UInt64 = 0
  while counted < nodeCount {
    guard length - at >= 16 else { return nil }
    let type = table.byteAt(at)
    let size = le(at + 1, 2)
    let mappingCount = le(at + 8, 4)
    let mappingOffset = le(at + 12, 4)
    guard size >= 16, size <= length - at else { return nil }
    let end = at + size
    guard mappingCount <= 256 else { return nil }
    if mappingCount != 0 {
      guard mappingOffset >= 16, mappingOffset + mappingCount * 20 <= size else { return nil }
    }
    switch type {
    case 0:
      // ITS group: at least one ITS identifier. It terminates interrupt
      // mappings only; it never translates DMA.
      guard size >= 20, le(at + 16, 4) != 0, le(at + 16, 4) * 4 + 20 <= size else { return nil }
    case 1:
      // Named component: a platform device. Its own mappings change nothing
      // about a PCI requester, but the node must still be well formed: the
      // fixed fields and a NUL-terminated device object name inside it.
      guard size >= 16 + 4 + 8 + 1 + 1 else { return nil }
      guard validFirmwareIortMemoryProperties(le(at + 20, 8)),
        le(at + 16, 4) & ~UInt64(0x3f) == 0
      else { return nil }
      var terminated = false
      for i in (at + 29)..<end where table.byteAt(i) == 0 { terminated = true }
      guard terminated else { return nil }
    case 2:
      // PCI root complex: memory properties, ATS attribute, segment,
      // address-size limit and PASID capabilities follow the header.
      guard size >= 16 + 19 else { return nil }
      // Bytes between the fixed fields and the mapping array (or the node's
      // end) are reserved padding and must be zero. Revision four adds one
      // flags word after the still-reserved byte following PASID capabilities.
      let revision = table.byteAt(at + 3)
      let fixedEnd = revision >= 4 ? at + 40 : at + 35
      guard fixedEnd <= end else { return nil }
      if revision >= 4 {
        guard table.byteAt(at + 35) == 0, le(at + 36, 4) & ~UInt64(1) == 0 else { return nil }
      }
      let paddingEnd = mappingCount == 0 ? end : at + mappingOffset
      guard paddingEnd >= fixedEnd else { return nil }
      for i in fixedEnd..<paddingEnd where table.byteAt(i) != 0 { return nil }
      guard validFirmwareIortMemoryProperties(le(at + 16, 8)),
        le(at + 24, 4) & ~UInt64(7) == 0,
        le(at + 33, 2) & ~UInt64(0x1f) == 0
      else { return nil }
      let coherency = le(at + 16, 8) & 0xffff_ffff
      let seg = UInt32(le(at + 28, 4))
      if seg == UInt32(segment) {
        guard rcAt == nil else { return nil }
        rcAt = at
        rcCoherent = coherency == 1
      }
    case 3:
      // SMMUv1/v2: this kernel drives no such unit, so a device isolated by
      // one is not isolated by anything the kernel understands.
      return nil
    case 4:
      // SMMUv3: base, flags, reserved, VATOS, model, four GSIVs, proximity
      // domain and the device-ID mapping index follow the header.
      guard size >= 68 else { return nil }
      guard le(at + 28, 4) == 0 else { return nil }
      let base = le(at + 16, 8)
      guard base != 0, base & 0xfff == 0, base >> 52 == 0 else { return nil }
      guard le(at + 40, 4) == 0 else { return nil }  // generic model only
      let flags = le(at + 24, 4)
      // Only the defined override, proximity and device-ID bits may be set.
      guard flags & ~UInt64(0x1f) == 0 else { return nil }
      if flags & 0x10 != 0 {
        // A valid device-ID mapping index must name one of the unit's own
        // mappings.
        guard le(at + 64, 4) < mappingCount else { return nil }
      }
    case 5:
      // Performance monitor counter group: no translation role.
      guard size >= 16 + 16 else { return nil }
    default:
      return nil
    }
    counted &+= 1
    at = end
  }
  guard at <= length else { return nil }

  // Validate every ID mapping of every node: exact shape, in-table output
  // reference, and an output node type that can terminate the mapping.
  func outputType(_ reference: UInt64) -> UInt8? {
    var scan = le(40, 4)
    var seen: UInt64 = 0
    while seen < nodeCount {
      guard length - scan >= 16 else { return nil }
      let size = le(scan + 1, 2)
      guard size >= 16, size <= length - scan else { return nil }
      if scan == reference { return table.byteAt(scan) }
      scan += size
      seen &+= 1
    }
    return nil
  }
  var check = le(40, 4)
  var checked: UInt64 = 0
  while checked < nodeCount {
    let size = le(check + 1, 2)
    let mappingCount = le(check + 8, 4)
    let mappingOffset = le(check + 12, 4)
    for m in 0..<mappingCount {
      let entry = check + mappingOffset + m * 20
      let inputBase = le(entry, 4)
      let idCount = le(entry + 4, 4)
      let flags = le(entry + 16, 4)
      guard flags & ~UInt64(1) == 0 else { return nil }
      if flags & 1 == 0 {
        // inputBase and idCount are each below 2^32, so the open interval
        // arithmetic cannot overflow a 64-bit word.
        guard idCount != 0, inputBase + idCount - 1 < (1 << 32) else { return nil }
      }
      let reference = le(entry + 12, 4)
      guard let target = outputType(reference) else { return nil }
      switch target {
      case 0:
        // Interrupt-terminating: validated, never used for DMA.
        break
      case 4:
        break
      default:
        // A mapping to a named component, another root complex, a PMCG or —
        // impossible here — an SMMUv1/v2 chains translation in ways this
        // subset does not implement.
        return nil
      }
    }
    checked &+= 1
    check += size
  }

  guard let rootAt = rcAt else { return nil }
  // Find the root complex's DMA mappings: the ones whose output is an
  // SMMUv3 unit. Exactly one may cover the requester.
  let mappingCount = le(rootAt + 8, 4)
  let mappingOffset = le(rootAt + 12, 4)
  var matched: (stream: UInt64, unit: UInt64)?
  for m in 0..<mappingCount {
    let entry = rootAt + mappingOffset + m * 20
    let reference = le(entry + 12, 4)
    guard outputType(reference) == 4 else { continue }
    let inputBase = le(entry, 4)
    let idCount = le(entry + 4, 4)
    let outputBase = le(entry + 8, 4)
    let single = le(entry + 16, 4) & 1 != 0
    let id = UInt64(requester)
    let inside: Bool
    let displacement: UInt64
    if single {
      inside = id == inputBase
      displacement = 0
    } else {
      inside = id >= inputBase && id < inputBase + idCount
      displacement = id &- inputBase
    }
    guard inside else { continue }
    let stream = outputBase &+ displacement
    guard stream < (1 << 32) else { return nil }
    guard matched == nil else { return nil }
    matched = (stream, reference)
  }
  guard let match = matched else { return nil }
  // The unit the mapping names: it is in the table, so it was validated in
  // the structural pass; find it again for its description.
  var scan = le(40, 4)
  var seen: UInt64 = 0
  var unit: (base: UInt64, event: UInt32, pri: UInt32, gerr: UInt32, sync: UInt32)?
  while seen < nodeCount {
    let size = le(scan + 1, 2)
    if scan == match.unit {
      unit = (
        base: le(scan + 16, 8),
        event: UInt32(le(scan + 44, 4)), pri: UInt32(le(scan + 48, 4)),
        gerr: UInt32(le(scan + 52, 4)), sync: UInt32(le(scan + 56, 4))
      )
      break
    }
    scan += size
    seen &+= 1
  }
  guard let found = unit else { return nil }
  let registers = DeviceRange(base: found.base, length: 0x2_0000)
  guard reservedRegisters(registers) else { return nil }
  return FirmwareSmmuv3(
    registers: registers, streamId: UInt32(match.stream), coherent: rcCoherent,
    eventGsiv: found.event, priGsiv: found.pri, gerrGsiv: found.gerr, syncGsiv: found.sync)
}
