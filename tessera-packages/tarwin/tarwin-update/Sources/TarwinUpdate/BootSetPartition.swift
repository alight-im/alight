// Tarwin §6.5 rule 1 and §29.1: each slot's boot set on its own partition.
// The partition holds one boot set behind a one-sector header that names
// its size and digest. A replacement first removes the header durably, then
// writes the boot set, then writes the new header: after a power cut at any
// point the partition reads back as the complete new boot set or as nothing,
// never as a mix of two (decision UP-026).

import TarwinBoot

/// "TBSP", little-endian, then format version 1.
let bootSetPartitionMagic: UInt64 = 0x0000_0001_5053_4254
/// Header: magic and version, size, boot-set digest, digest of those 48 bytes.
let bootSetHeaderSigned = 48

/// The most a partition of `blocks` sectors holds.
public func bootSetPartitionCapacity(blocks: UInt64) -> UInt64 {
  blocks > 1 ? (blocks - 1) * UInt64(systemSectorBytes) : 0
}

/// The two slots' boot-set partitions as the update's `BootSetStore`.
/// `scratch` is whole sectors and bounds the boot set that can be read back.
public struct SlotBootSetPartitions<M: SectorMedia>: BootSetStore {
  let a: M
  let b: M
  let scratch: UnsafeMutableRawBufferPointer

  public init?(a: M, b: M, scratch: UnsafeMutableRawBufferPointer) {
    guard scratch.baseAddress != nil, scratch.count >= systemSectorBytes,
      scratch.count % systemSectorBytes == 0
    else { return nil }
    self.a = a
    self.b = b
    self.scratch = scratch
  }

  private func media(_ slot: BootSlot) -> M { slot == .a ? a : b }

  private var page: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(rebasing: scratch[0..<systemSectorBytes])
  }

  private func zeroPage() {
    page.initializeMemory(as: UInt8.self, repeating: 0)
  }

  public mutating func write(_ bootSet: UnsafeRawBufferPointer, slot: BootSlot) -> Bool {
    let media = media(slot)
    let sector = systemSectorBytes
    guard bootSet.count > 0, UInt64(bootSet.count) <= bootSetPartitionCapacity(blocks: media.blocks)
    else { return false }
    // The old header goes first, durably: from here until the new header is
    // written the partition holds no boot set.
    zeroPage()
    guard media.write(0, from: UnsafeRawBufferPointer(page)), media.flush() else { return false }
    var offset = 0
    var block: UInt64 = 1
    while bootSet.count - offset >= sector {
      guard media.write(block, from: UnsafeRawBufferPointer(rebasing: bootSet[offset..<(offset + sector)]))
      else { return false }
      offset += sector
      block += 1
    }
    if offset < bootSet.count {
      zeroPage()
      page.copyMemory(from: UnsafeRawBufferPointer(rebasing: bootSet[offset...]))
      guard media.write(block, from: UnsafeRawBufferPointer(page)) else { return false }
    }
    guard media.flush() else { return false }
    zeroPage()
    page.storeBytes(of: bootSetPartitionMagic.littleEndian, toByteOffset: 0, as: UInt64.self)
    page.storeBytes(of: UInt64(bootSet.count).littleEndian, toByteOffset: 8, as: UInt64.self)
    SHA256.hash(bootSet).write(into: page, at: 16)
    SHA256.hash(UnsafeRawBufferPointer(rebasing: page[0..<bootSetHeaderSigned]))
      .write(into: page, at: bootSetHeaderSigned)
    return media.write(0, from: UnsafeRawBufferPointer(page)) && media.flush()
  }

  /// The size of the boot set `slot`'s partition holds; nil when it holds
  /// none (never written, or a replacement was interrupted).
  public func size(of slot: BootSlot) -> UInt64? { header(media(slot))?.size }

  private func header(_ media: M) -> (size: UInt64, digest: Digest256)? {
    guard media.blocks > 1, media.read(0, into: page) else { return nil }
    let raw = UnsafeRawBufferPointer(page)
    guard
      UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self))
        == bootSetPartitionMagic,
      SHA256.hash(UnsafeRawBufferPointer(rebasing: raw[0..<bootSetHeaderSigned]))
        == Digest256(raw, at: bootSetHeaderSigned)
    else { return nil }
    let size = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
    guard size > 0, size <= bootSetPartitionCapacity(blocks: media.blocks) else { return nil }
    return (size, Digest256(raw, at: 16))
  }

  public mutating func read(slot: BootSlot, _ body: (UnsafeRawBufferPointer) -> Bool) -> Bool {
    let media = media(slot)
    let sector = systemSectorBytes
    guard let (size, digest) = header(media), size <= UInt64(scratch.count) else { return false }
    let count = Int(size)
    var offset = 0
    var block: UInt64 = 1
    while offset < count {
      guard
        media.read(
          block, into: UnsafeMutableRawBufferPointer(rebasing: scratch[offset..<(offset + sector)]))
      else { return false }
      offset += sector
      block += 1
    }
    let bytes = UnsafeRawBufferPointer(rebasing: scratch[0..<count])
    guard SHA256.hash(bytes) == digest else { return false }
    return body(bytes)
  }
}
