import KCore
import Tarboot
import TarwinBoot
import TarwinImageLink

// Device-tree overlay staging for the flat firmware stand-in. Tarboot copies
// the platform tree into canonical overlay-capable storage, applies every
// authenticated boot-set overlay in inventory order and hands the kernel the
// merged tree. The staging tool must reproduce that behavior rather than
// handing over the unmerged platform file: otherwise the emulator boot is
// evidence for a machine section 6.3 cannot produce.

private struct StagedOverlayArrayBytes: ByteSource {
  let bytes: [UInt8]

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(bytes.count))
    return bytes[Int(offset)]
  }
}

/// Why a platform device tree cannot become the merged tree a boot set's
/// authenticated overlays require.
public enum StagedDeviceTreeOverlayRejection: Error, Equatable, Sendable {
  /// The platform tree plus tarboot's fixed overlay growth room cannot be
  /// represented in host memory.
  case treeStorageNotRepresentable
  /// The platform tree is not a well-formed flattened device tree that
  /// `openDeviceTree` can canonicalize.
  case malformedBaseTree
  /// An extent supplied as an authenticated overlay does not lie wholly in
  /// the archive or is empty. This is evidence misuse by the caller rather
  /// than overlay format evidence.
  case invalidOverlayExtent(Int)
  /// The archive source could not supply the complete authenticated overlay
  /// extent. Substitute bytes are never merged.
  case unreadableOverlay(Int)
  /// The overlay at this application-order index was refused by the same
  /// merge operation tarboot uses. The tree is discarded in every case.
  case overlayRefused(index: Int, refusal: DeviceTreeOverlayRefusal)
  /// The merge operations completed but the storage no longer carries one
  /// well-formed flattened tree.
  case mergedTreeMalformed
}

/// The merged device tree a staged handoff publishes.
public struct StagedDeviceTreeOverlayMerge: Equatable, Sendable {
  /// The exact merged flattened-tree bytes named by the boot information
  /// block. This is the tree's own `totalsize` extent, without the unused
  /// overlay growth room behind it.
  public let tree: [UInt8]
  /// Bytes of backing the staged handoff reserves for the tree copy: the
  /// platform tree plus tarboot's fixed overlay growth room before page
  /// rounding. The tail after `tree` remains zeroed padding, exactly as the
  /// unused room of tarboot's loader allocation is not tree content.
  public let storageBytes: Int
  /// How many authenticated boot-set overlays were applied, in order.
  public let overlayCount: Int
}

private func stagedOverlayBytes<S: ByteSource>(
  archive: S, extent: Range<UInt64>
) -> [UInt8]? {
  guard extent.lowerBound <= archive.byteCount(),
    extent.upperBound >= extent.lowerBound,
    extent.upperBound <= archive.byteCount()
  else { return nil }
  let byteCount = extent.upperBound - extent.lowerBound
  guard byteCount <= UInt64(Int.max) else { return nil }
  let count = Int(byteCount)
  if let bulk = archive as? any BulkByteSource {
    return bulk.bytesAt(extent.lowerBound, count: count)
  }
  return [UInt8](unsafeUninitializedCapacity: count) { buffer, initializedCount in
    for index in 0..<count {
      buffer[index] = archive.byteAt(extent.lowerBound + UInt64(index))
    }
    initializedCount = count
  }
}

/// Canonicalize `baseTree` and merge every authenticated overlay extent of a
/// boot-set archive into it, in the order the boot-set inventory proved.
///
/// This is staging's host-memory form of tarboot's single section 6.3 overlay
/// composition point. It uses the same `openDeviceTree` and
/// `applyDeviceTreeOverlay` operations, the same fixed 64 KiB growth room
/// behind the platform tree and the same fixed overlay scratch bound. The
/// overlay extents must come from `BootSetVerification.deviceTreeOverlayExtents`
/// or an equivalently authenticated inventory; this function deliberately does
/// not rescan archive paths or treat unauthenticated members as overlay
/// authority. On every refusal the partial tree is discarded with the result.
///
/// The returned `tree` is only the merged tree's exact byte count. Layout uses
/// `storageBytes` for reserved backing so the unused overlay room remains
/// owned padding rather than becoming usable memory.
public func stageDeviceTreeWithBootSetOverlays<S: ByteSource>(
  baseTree: [UInt8], archive: S, overlayExtents: [Range<UInt64>]
) throws(StagedDeviceTreeOverlayRejection) -> StagedDeviceTreeOverlayMerge {
  guard baseTree.count <= Int.max - bootDeviceTreeOverlayRoom else {
    throw .treeStorageNotRepresentable
  }
  let storageBytes = baseTree.count + bootDeviceTreeOverlayRoom
  var storage = [UInt8](repeating: 0, count: storageBytes)
  var scratch = [UInt8](
    repeating: 0, count: bootDeviceTreeOverlayRoom + deviceTreeOverlayPathBytes)
  var mergedTree: [UInt8]?
  var rejection: StagedDeviceTreeOverlayRejection?

  storage.withUnsafeMutableBytes { storageRaw in
    let opened = baseTree.withUnsafeBytes { baseRaw in
      openDeviceTree(baseRaw, into: storageRaw)
    }
    guard opened != nil else {
      rejection = .malformedBaseTree
      return
    }

    for (index, extent) in overlayExtents.enumerated() {
      guard extent.lowerBound < extent.upperBound else {
        rejection = .invalidOverlayExtent(index)
        return
      }
      if extent.upperBound - extent.lowerBound > UInt64(bootDeviceTreeOverlayRoom) {
        // tarboot's overlay scratch is fixed. A larger member is exactly its
        // scratch refusal, and staging never allocates the unbounded member
        // merely to discover the same fact.
        rejection = .overlayRefused(index: index, refusal: .scratchTooSmall)
        return
      }
      guard let overlay = stagedOverlayBytes(archive: archive, extent: extent),
        overlay.count == Int(extent.upperBound - extent.lowerBound)
      else {
        rejection = extent.lowerBound <= archive.byteCount()
          && extent.upperBound <= archive.byteCount()
          ? .unreadableOverlay(index)
          : .invalidOverlayExtent(index)
        return
      }
      let mergeRefusal = overlay.withUnsafeBytes { overlayRaw in
        scratch.withUnsafeMutableBytes { scratchRaw in
          applyDeviceTreeOverlay(overlayRaw, to: storageRaw, scratch: scratchRaw)
        }
      }
      if let mergeRefusal {
        rejection = .overlayRefused(index: index, refusal: mergeRefusal)
        return
      }
    }

    guard let count = deviceTreeByteCount(UnsafeRawBufferPointer(storageRaw)),
      count <= storageRaw.count
    else {
      rejection = .mergedTreeMalformed
      return
    }
    mergedTree = Array(storageRaw[..<count])
  }

  if let rejection { throw rejection }
  guard let mergedTree else { throw .mergedTreeMalformed }
  return StagedDeviceTreeOverlayMerge(
    tree: mergedTree, storageBytes: storageBytes, overlayCount: overlayExtents.count)
}

/// In-memory convenience form of staged overlay merging, using exactly the
/// same proof as the byte-source form. Small artifact producers and tests use
/// it; the staging command uses a bounded file-backed source instead.
public func stageDeviceTreeWithBootSetOverlays(
  baseTree: [UInt8], archive: [UInt8], overlayExtents: [Range<UInt64>]
) throws(StagedDeviceTreeOverlayRejection) -> StagedDeviceTreeOverlayMerge {
  try stageDeviceTreeWithBootSetOverlays(
    baseTree: baseTree, archive: StagedOverlayArrayBytes(bytes: archive),
    overlayExtents: overlayExtents)
}
