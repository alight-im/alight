import TarwinDevice

// PCI-family resource evidence for SR-IOV (DeviceKit.md section 10.1).
// The register primitive in TarwinDevice cannot know which upstream
// apertures the PCI family owns, while the enablement policy cannot know
// which VF BARs hardware actually implements. These conversions join those
// two exact pieces of evidence without letting either side restate the
// other. Upstream aperture selection itself remains the serialized resource
// allocator's obligation.

/// Construct BAR-numbered capacity evidence from measured VF BARs and the
/// upstream windows selected for them. Coverage is exact: every implemented
/// BAR has exactly one window and no extra window exists. A window must use
/// the measured per-VF size and memory type of its own BAR, the selected
/// system page granularity, disjoint apertures and enough capacity for the
/// exact VF count. Nil means no capacity evidence may reach enablement.
public func pciSriovCapacityEvidence(
  windows: [PciSriovBarWindow], sizedBars: PciSriovSizedBarSet,
  count: UInt16, systemPageBytes: UInt64
) -> [PciSriovBar]? {
  guard count != 0, windows.count == sizedBars.count, windows.count <= 6,
    systemPageBytes >= 4_096, systemPageBytes <= UInt64(1) << 43,
    systemPageBytes & (systemPageBytes - 1) == 0
  else { return nil }

  let orderedWindows = windows.sorted { $0.barIndex < $1.barIndex }
  for position in orderedWindows.indices {
    let window = orderedWindows[position]
    guard window.systemPageBytes == systemPageBytes,
      deviceAligned(window.aperture.base, window.perVirtualFunctionBytes),
      window.fits(count: count)
    else { return nil }
    if position != orderedWindows.startIndex,
      orderedWindows[position - 1].barIndex == window.barIndex
    { return nil }
    for otherPosition in orderedWindows.indices {
      guard otherPosition > position else { continue }
      if window.aperture.overlaps(orderedWindows[otherPosition].aperture) { return nil }
    }
  }

  var evidence: [PciSriovBar] = []
  evidence.reserveCapacity(sizedBars.count)
  for ordinal in 0..<sizedBars.count {
    guard let sized = sizedBars[ordinal: ordinal],
      let window = orderedWindows.first(where: { $0.barIndex == sized.barIndex }),
      window.prefetchable == sized.prefetchable,
      window.perVirtualFunctionBytes == sized.bytes,
      let bar = PciSriovBar(
        barIndex: sized.barIndex, prefetchable: sized.prefetchable,
        perVirtualFunctionBytes: sized.bytes,
        assignedApertureBytes: window.aperture.length)
    else { return nil }
    evidence.append(bar)
  }
  return evidence.sorted { $0.barIndex < $1.barIndex }
}

/// Convert validated upstream windows into the fixed aperture evidence the
/// mediated register primitive programs. The conversion first constructs
/// the same capacity evidence used by enablement admission, so a sequence
/// cannot program one memory shape and validate another. Nil means the input
/// has no exact resource authority and no register may be written.
public func pciSriovBarApertures(
  windows: [PciSriovBarWindow], sizedBars: PciSriovSizedBarSet,
  count: UInt16, systemPageBytes: UInt64
) -> PciSriovBarApertureSet? {
  guard
    pciSriovCapacityEvidence(
      windows: windows, sizedBars: sizedBars,
      count: count, systemPageBytes: systemPageBytes) != nil
  else { return nil }
  var apertures = PciSriovBarApertureSet()
  for window in windows {
    guard
      let aperture = PciSriovBarAperture(
        barIndex: window.barIndex, range: window.aperture),
      apertures.insert(aperture)
    else { return nil }
  }
  return apertures
}
