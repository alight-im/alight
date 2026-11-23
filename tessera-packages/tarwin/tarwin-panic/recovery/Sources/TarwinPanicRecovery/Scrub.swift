import TRFS
import TarwinBoot
import TarwinUpdate

// Tarwin §30.3, "repair": before a slot is made bootable again without being
// rewritten, everything its system image holds is read once. TRFS
// authenticates every sector it returns against the snapshot's root, so a
// walk that reads every directory, every file page and every link target
// under the root the boot set signs succeeds only on an image whose every
// reachable sector is the one the release built.

public enum SystemScrub: Equatable, Sendable {
  /// The volume publishes the root and everything under it reads back.
  case intact
  /// The volume does not publish the root, or something under it does not
  /// authenticate or cannot be read.
  case damaged
  /// The work memory given cannot hold the entries still to be read; nothing
  /// is known about the image.
  case workExhausted
}

/// Words of work memory that are always enough to scrub an image of
/// `entries` files, directories and links. A scrub uses two words for each
/// entry it has listed and not yet read, which is at most the entries of the
/// directories on one path from the root.
public func systemScrubWorkWords(entries: Int) -> Int { entries * 2 }

/// Read everything the system snapshot `root` of `media` holds.
///
/// `scratch` and `page` are two distinct 4096-byte pages; `work` is the list
/// of entries still to read (`systemScrubWorkWords`). Nothing is allocated
/// and nothing is written. Each directory is enumerated once and each file
/// page and link target read once, so the cost is proportional to what the
/// image holds.
public func scrubSystemSnapshot<M: TrfsMedia>(
  media: M, root: Digest256, scratch: UnsafeMutableRawBufferPointer,
  page: UnsafeMutableRawBufferPointer, work: UnsafeMutableBufferPointer<UInt64>
) -> SystemScrub {
  guard scratch.count == 4096, page.count == 4096, !root.isZero,
    scratch.baseAddress != page.baseAddress,
    var volume = TrfsVolume(media: media, scratch: scratch)
  else { return .damaged }
  let digestBytes = UnsafeMutableRawBufferPointer(rebasing: page[0..<32])
  root.write(into: digestBytes, at: 0)
  guard let expected = TrfsDigest(UnsafeRawBufferPointer(digestBytes)),
    volume.mount(expected: expected), let head = volume.snapshot, head.digest == expected
  else { return .damaged }
  guard work.count >= 2 else { return .workExhausted }

  // A stack of (node, kind) pairs listed and not yet read.
  var pending = 1
  work[0] = 1  // The root directory.
  work[1] = UInt64(TrfsNodeKind.directory.rawValue)
  while pending > 0 {
    pending -= 1
    let node = work[pending * 2]
    switch TrfsNodeKind(rawValue: UInt8(truncatingIfNeeded: work[pending * 2 + 1])) {
    case .file?:
      guard readWholeFile(volume, node, head, page) else { return .damaged }
    case .symlink?:
      let target = UnsafeMutableBufferPointer<UInt8>(
        start: page.baseAddress?.assumingMemoryBound(to: UInt8.self), count: page.count)
      guard volume.readLinkBytes(node, in: head, into: target) != nil else { return .damaged }
    case .directory?:
      // The callback may not reenter the volume: it only lists what to read.
      var full = false
      let complete = volume.forEachEntry(of: node, in: head) { id, kind, _ in
        guard (pending + 1) * 2 <= work.count else {
          full = true
          return false
        }
        work[pending * 2] = id
        work[pending * 2 + 1] = UInt64(kind.rawValue)
        pending += 1
        return true
      }
      if full { return .workExhausted }
      guard complete == true else { return .damaged }
    case nil:
      return .damaged
    }
  }
  return .intact
}

private func readWholeFile<M: TrfsMedia>(
  _ volume: borrowing TrfsVolume<M>, _ file: UInt64, _ head: TrfsSnapshot,
  _ page: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let length = volume.length(file, in: head) else { return false }
  var offset: UInt64 = 0
  var index: UInt64 = 0
  while offset < length {
    let due = Int(min(length - offset, 4096))
    guard volume.readPage(file, index: index, in: head, into: page) == due else { return false }
    offset += UInt64(due)
    index += 1
  }
  return true
}

/// The two slots' system volumes as repair inspects them.
public struct TrfsSlotImages<M: TrfsMedia>: SlotSystemInspector {
  let a: M
  let b: M
  let scratch: UnsafeMutableRawBufferPointer
  let page: UnsafeMutableRawBufferPointer
  let work: UnsafeMutableBufferPointer<UInt64>
  /// What the most recent inspection found.
  public private(set) var lastScrub: SystemScrub?

  /// The caller serializes access to the volumes and owns the two pages and
  /// the work memory for as long as this value lives.
  public init?(
    a: M, b: M, scratch: UnsafeMutableRawBufferPointer, page: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard scratch.count == 4096, page.count == 4096, scratch.baseAddress != page.baseAddress
    else { return nil }
    self.a = a
    self.b = b
    self.scratch = scratch
    self.page = page
    self.work = work
  }

  public mutating func systemImageIntact(slot: TarwinBoot.BootSlot, root: Digest256) -> Bool {
    let result = scrubSystemSnapshot(
      media: slot == .a ? a : b, root: root, scratch: scratch, page: page, work: work)
    lastScrub = result
    return result == .intact
  }
}
