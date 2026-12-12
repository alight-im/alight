import TarwinDevice

// PCI-family upstream free-window placement for SR-IOV VF BARs (DeviceKit.md
// section 10.1). The measured register evidence in TarwinDevice says which VF
// BARs exist and how large one VF slice is; the bridge/resource owner says
// which upstream memory is free. This is the deterministic placement step
// between those two facts. It does not own the free-list mutation, program a
// register, scan a bus or publish a node: those remain effects of the same
// serialized PCI-family composition, before and after this pure decision.

/// The free memory extents of the upstream bridge windows available to one
/// SR-IOV placement. `memory` is the non-prefetchable bridge window's free
/// extent and is always below 4 GiB, as the architected bridge window is.
/// `prefetchable` is the free extent of the prefetchable window and may use
/// the bridge's 64-bit decode. These are free resource extents, not the raw
/// base/limit registers: the resource owner subtracts exactly the windows
/// this placement returns, under the same serialization that made the input
/// exclusive.
///
/// The two extents may not overlap. Overlapping forwarding windows are
/// ambiguous routing evidence rather than two independent resource pools.
public struct PciSriovUpstreamFreeWindows: Equatable, Sendable {
  public let memory: DeviceRange?
  public let prefetchable: DeviceRange?

  public init?(memory: DeviceRange?, prefetchable: DeviceRange?) {
    if let memory {
      guard memory.valid(), memory.base < UInt64(1) << 32,
        memory.length <= (UInt64(1) << 32) - memory.base
      else { return nil }
    }
    if let prefetchable {
      guard prefetchable.valid() else { return nil }
    }
    if let memory, let prefetchable, memory.overlaps(prefetchable) { return nil }
    self.memory = memory
    self.prefetchable = prefetchable
  }
}

private struct PciSriovPlacementObject {
  let bar: PciSriovSizedBar
  let bytes: UInt64
  let alignment: UInt64
  let constrainedTo32: Bool
}

/// Align `value` upward without producing a wrapped base. Both inputs are
/// already validated power-of-two quantities by the caller.
private func pciSriovAlignedBase(_ value: UInt64, alignment: UInt64) -> UInt64? {
  let (sum, overflow) = value.addingReportingOverflow(alignment - 1)
  guard !overflow else { return nil }
  return sum & ~(alignment - 1)
}

/// Largest-first contiguous packing inside one free extent, with ties in the
/// caller's object order. This is the hot-plug resource policy reduced to pure
/// evidence: fallback objects are appended after memory objects already
/// served, so accepting one cannot move an earlier allocation merely because
/// its BAR number is higher. An object that cannot fit does not advance the
/// packing cursor, so a later smaller or wider object may still use the
/// extent. Bases are answered by BAR number.
private func pciSriovPack(
  _ objects: [PciSriovPlacementObject], into window: DeviceRange?
) -> [UInt8: UInt64] {
  var bases: [UInt8: UInt64] = [:]
  guard let window, window.valid() else { return bases }
  let ordered = objects.enumerated().sorted { left, right in
    left.element.bytes != right.element.bytes
      ? left.element.bytes > right.element.bytes : left.offset < right.offset
  }
  var next = window.base
  var full = false
  for entry in ordered where !full {
    let object = entry.element
    guard object.alignment != 0, object.alignment & (object.alignment - 1) == 0,
      let base = pciSriovAlignedBase(next, alignment: object.alignment),
      object.bytes != 0
    else { continue }
    let (last, overflow) = base.addingReportingOverflow(object.bytes - 1)
    guard !overflow, window.contains(DeviceRange(base: base, length: object.bytes)),
      !object.constrainedTo32 || last <= 0xffff_ffff
    else { continue }
    bases[object.bar.barIndex] = base
    if last == UInt64.max {
      full = true
    } else {
      next = last + 1
    }
  }
  return bases
}

/// Select exact upstream apertures for every measured VF BAR. The aggregate
/// aperture of one BAR is exactly `count` consecutive per-VF slices; no extra
/// tail is consumed speculatively. Its base is aligned both to the selected
/// SR-IOV system page and to the BAR's natural per-VF size, and a 32-bit BAR
/// never crosses 4 GiB.
///
/// Placement follows the PCI hot-plug resource policy: prefetchable BARs try
/// the prefetchable free extent first, all objects pack largest-first, and a
/// prefetchable BAR that found no place may join the non-prefetchable extent
/// only where doing so costs no already served object its place. Unlike
/// hot-plug BAR placement, SR-IOV enablement is all-or-nothing: an
/// implemented VF BAR left without an exact aperture would become decodable
/// at stale state when VF Memory Space Enable is set, so nil means no window
/// in the answer has authority and no partial allocation may be consumed.
///
/// The operation is bounded by the architected six VF BARs and two bridge
/// window types. The answer is sorted by BAR number. The caller must subtract
/// every returned aperture from its upstream free state before enabling the
/// feature; if register programming or enablement does not complete, the same
/// serialized owner keeps or reclaims those exact ranges rather than letting
/// another function overlap them.
public func pciSriovSelectUpstreamBarWindows(
  sizedBars: PciSriovSizedBarSet, count: UInt16, systemPageBytes: UInt64,
  freeWindows: PciSriovUpstreamFreeWindows
) -> [PciSriovBarWindow]? {
  guard count != 0, systemPageBytes >= 4_096, systemPageBytes <= UInt64(1) << 43,
    systemPageBytes & (systemPageBytes - 1) == 0
  else { return nil }

  var memoryObjects: [PciSriovPlacementObject] = []
  var prefetchObjects: [PciSriovPlacementObject] = []
  memoryObjects.reserveCapacity(sizedBars.count)
  prefetchObjects.reserveCapacity(sizedBars.count)
  for ordinal in 0..<sizedBars.count {
    guard let bar = sizedBars[ordinal: ordinal],
      bar.bytes % systemPageBytes == 0
    else { return nil }
    let (bytes, overflow) = bar.bytes.multipliedReportingOverflow(by: UInt64(count))
    guard !overflow else { return nil }
    let object = PciSriovPlacementObject(
      bar: bar, bytes: bytes, alignment: max(bar.bytes, systemPageBytes),
      constrainedTo32: !bar.wide)
    if bar.prefetchable {
      prefetchObjects.append(object)
    } else {
      memoryObjects.append(object)
    }
  }
  // Fixed storage records insertion/probe order, but placement policy must
  // be a function of hardware shape rather than how a caller populated that
  // storage. Canonical BAR order is the input tie order; fallback objects are
  // appended only after these already served memory objects.
  memoryObjects.sort { $0.bar.barIndex < $1.bar.barIndex }
  prefetchObjects.sort { $0.bar.barIndex < $1.bar.barIndex }

  let prefetchBases = pciSriovPack(prefetchObjects, into: freeWindows.prefetchable)
  var memoryBases = pciSriovPack(memoryObjects, into: freeWindows.memory)

  // Fallback uses the ordinary PCI rule for a prefetchable BAR with no room
  // in its own window, but never displaces an object the memory window had
  // already served. Because the complete SR-IOV operation is all-or-nothing,
  // a fallback order that cannot serve every object is exact refusal evidence;
  // the algorithm is not a speculative best-fit search that would make the
  // same hardware state produce different placements.
  var servedMemoryObjects = memoryObjects.filter { memoryBases[$0.bar.barIndex] != nil }
  for object in prefetchObjects where prefetchBases[object.bar.barIndex] == nil {
    var widened = servedMemoryObjects
    widened.append(object)
    let packed = pciSriovPack(widened, into: freeWindows.memory)
    guard packed.count == widened.count else { continue }
    servedMemoryObjects = widened
    memoryBases = packed
  }

  var windows: [PciSriovBarWindow] = []
  windows.reserveCapacity(sizedBars.count)
  for object in prefetchObjects + memoryObjects {
    guard let base = prefetchBases[object.bar.barIndex] ?? memoryBases[object.bar.barIndex],
      let window = PciSriovBarWindow(
        barIndex: object.bar.barIndex, prefetchable: object.bar.prefetchable,
        aperture: DeviceRange(base: base, length: object.bytes),
        perVirtualFunctionBytes: object.bar.bytes, systemPageBytes: systemPageBytes)
    else { return nil }
    windows.append(window)
  }
  return windows.sorted { $0.barIndex < $1.barIndex }
}

/// The exact resource authority of one SR-IOV enable attempt. The values are
/// bound together because the register assignment and enablement admission
/// are undefined under any other VF count, system-page granularity, measured
/// BAR coverage or upstream aperture. Consumers cannot restate one half:
/// `capacityEvidence` is the BAR-numbered input of the enablement transition,
/// while `barApertures`, `count` and `systemPageBytes` are the input of the
/// mediated register assignment. `windows` is the exact consumption the
/// upstream resource owner must record before VF decode is enabled.
public struct PciSriovResourcePlan: Equatable, Sendable {
  public let count: UInt16
  public let systemPageBytes: UInt64
  public let windows: [PciSriovBarWindow]
  public let capacityEvidence: [PciSriovBar]
  public let barApertures: PciSriovBarApertureSet

  fileprivate init(
    count: UInt16, systemPageBytes: UInt64, windows: [PciSriovBarWindow],
    capacityEvidence: [PciSriovBar], barApertures: PciSriovBarApertureSet
  ) {
    self.count = count
    self.systemPageBytes = systemPageBytes
    self.windows = windows
    self.capacityEvidence = capacityEvidence
    self.barApertures = barApertures
  }
}

/// Select and bind the complete resource plan of one SR-IOV enable attempt.
/// Nil means no placement, capacity evidence or register aperture has
/// authority. The enablement transition still owns requester geometry, the
/// bridge bus window and the configuration transition; this plan binds only
/// its resource half so count, page granularity, capacity evidence and exact
/// register writes cannot diverge.
public func pciSriovResourcePlan(
  sizedBars: PciSriovSizedBarSet, count: UInt16, systemPageBytes: UInt64,
  freeWindows: PciSriovUpstreamFreeWindows
) -> PciSriovResourcePlan? {
  guard
    let windows = pciSriovSelectUpstreamBarWindows(
      sizedBars: sizedBars, count: count, systemPageBytes: systemPageBytes,
      freeWindows: freeWindows),
    let capacity = pciSriovCapacityEvidence(
      windows: windows, sizedBars: sizedBars, count: count,
      systemPageBytes: systemPageBytes),
    let apertures = pciSriovBarApertures(
      windows: windows, sizedBars: sizedBars, count: count,
      systemPageBytes: systemPageBytes)
  else { return nil }
  return PciSriovResourcePlan(
    count: count, systemPageBytes: systemPageBytes, windows: windows,
    capacityEvidence: capacity, barApertures: apertures)
}
