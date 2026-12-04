import TarwinBoot

/// Room behind a copied platform device tree for all of a boot set's merged
/// overlays, and the largest overlay member tarboot accepts. The bound is the
/// no-allocation boot profile's fixed storage policy (decision BO-070); it is
/// shared by the raw payload's arena copy and the UEFI loader-page copy so the
/// same boot set has the same overlay admission rule on either boot path.
public let bootDeviceTreeOverlayRoom = 65536

/// Merge every authenticated device-tree overlay of an already measured boot
/// set, in the boot set's member order, into the tree copy the kernel will
/// receive.
///
/// This is the single section 6.3 overlay composition point shared by the raw
/// payload and the UEFI application. The archive and every member digest were
/// authenticated before measurement, so the byte slices this re-derives are
/// bounds-checked views of the same pinned archive, never a second authority.
/// `tree` must already be the canonical copy `openDeviceTree` wrote, with
/// `bootDeviceTreeOverlayRoom` behind the platform tree; `scratch` follows
/// `applyDeviceTreeOverlay`'s contract and bounds both the overlay size and
/// path work. False refuses this boot attempt; the tree may be partly merged
/// and must not be handed over.
@unsafe public func mergeMeasuredBootSetDeviceTreeOverlays(
  _ measured: MeasuredBootSet,
  archive: UnsafeRawBufferPointer,
  into tree: UnsafeMutableRawBufferPointer,
  scratch: UnsafeMutableRawBufferPointer
) -> Bool {
  let overlays = measured.bootSet.inventory.deviceTreeOverlayCount
  for index in 0..<overlays {
    guard let member = measured.bootSet.inventory.deviceTreeOverlay(index),
      let overlay = authenticatedBootMemberBytes(member, in: archive),
      applyDeviceTreeOverlay(overlay, to: tree, scratch: scratch) == nil
    else { return false }
  }
  return true
}
