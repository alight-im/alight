import TarwinIPC

/// Private 26.11 driver registration shape. A registration record is control
/// evidence, never a request or completion on a block data ring: its record
/// kind is outside the operation range, so a data-ring decoder rejects it.
/// The whole shape fits one 64-byte control record. All fields are little
/// endian on supported ISAs and every reserved bit or word is zero. Word 0
/// holds version 1 (low 16) and kind 0xff. Word 1 holds feature bits flush,
/// FUA, discard, zero and read-only from bit 0 upward, the zone model in bits
/// 5/6, write-cache state in bits 7/8 and the inline-encryption form in bit 9.
/// Capacity and zoneBlocks are u64s in words 2/3 and 4/5. blockBytes,
/// maxVectors, queueCount, queueDepth and atomicUnit occupy words 6 through
/// 10. queueDepth is the depth of each hardware queue. physicalBlockBytes is
/// word 11, optimalTransferBlocks the u64 in words 12/13 and the wrapped-key
/// slot count word 14. Word 15 and every later word remain reserved zero.
public struct BlockDeviceRegistration: Equatable {
  public let limits: BlockLimits
  public let queueCount: UInt32
  public let queueDepth: UInt32

  private static let kind: UInt32 = 0xff
  private static let packedMask: UInt32 = 0x3ff

  public init?(limits: BlockLimits, queueCount: UInt32, queueDepth: UInt32) {
    guard queueCount != 0, queueDepth != 0 else { return nil }
    self.limits = limits
    self.queueCount = queueCount
    self.queueDepth = queueDepth
  }

  public func record() -> RingRecord {
    var r = RingRecord()
    r.words[0] = 1 | Self.kind << 16
    r.words[1] =
      (limits.flush ? 1 : 0)
      | (limits.fua ? 2 : 0)
      | (limits.discard ? 4 : 0)
      | (limits.zero ? 8 : 0)
      | (limits.readOnly ? 16 : 0)
      | limits.zoneModel.rawValue << 5
      | limits.writeCache.rawValue << 7
      | limits.inlineEncryption.rawValue << 9
    set(&r, 2, limits.capacity)
    set(&r, 4, limits.zoneBlocks)
    r.words[6] = limits.blockBytes
    r.words[7] = limits.maxVectors
    r.words[8] = queueCount
    r.words[9] = queueDepth
    r.words[10] = limits.atomicUnit
    r.words[11] = limits.physicalBlockBytes
    set(&r, 12, limits.optimalTransferBlocks)
    r.words[14] = limits.inlineKeySlots
    return r
  }

  public init?(record r: borrowing RingRecord) {
    let tag = r.words[0]
    let packed = r.words[1]
    guard tag & 0xffff == 1, (tag >> 16) & 0xff == Self.kind,
      tag >> 24 == 0, packed & ~Self.packedMask == 0,
      let zoneModel = BlockZoneModel(rawValue: (packed >> 5) & 3),
      let writeCache = BlockWriteCache(rawValue: (packed >> 7) & 3),
      let inlineEncryption = BlockInlineEncryption(rawValue: (packed >> 9) & 1)
    else { return nil }
    for i in 15..<32 where r.words[i] != 0 { return nil }
    guard
      let limits = BlockLimits(
        capacity: get(r, 2), blockBytes: r.words[6], maxVectors: r.words[7],
        flush: packed & 1 != 0, fua: packed & 2 != 0,
        discard: packed & 4 != 0, zero: packed & 8 != 0,
        readOnly: packed & 16 != 0, atomicUnit: r.words[10],
        zoneBlocks: get(r, 4), physicalBlockBytes: r.words[11],
        optimalTransferBlocks: get(r, 12), writeCache: writeCache, zoneModel: zoneModel,
        inlineEncryption: inlineEncryption, inlineKeySlots: r.words[14])
    else { return nil }
    self.init(limits: limits, queueCount: r.words[8], queueDepth: r.words[9])
  }
}
