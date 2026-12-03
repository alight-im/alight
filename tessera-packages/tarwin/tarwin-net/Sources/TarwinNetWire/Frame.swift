import TarwinIPC

public enum NetDirection: UInt8 {
  case transmit = 1
  case receive = 2
}
private func get(_ r: borrowing RingRecord, _ n: Int) -> UInt64 {
  UInt64(r.words[n]) | UInt64(r.words[n + 1]) << 32
}
private func put(_ r: inout RingRecord, _ n: Int, _ value: UInt64) {
  r.words[n] = UInt32(truncatingIfNeeded: value)
  r.words[n + 1] = UInt32(value >> 32)
}
private func header(_ r: borrowing RingRecord, used: Int) -> NetDirection? {
  guard r.words[0] & 0xffff_00ff == 1 else { return nil }
  for i in used..<32 where r.words[i] != 0 { return nil }
  return NetDirection(rawValue: UInt8(truncatingIfNeeded: r.words[0] >> 8))
}
/// Offload bits in a network ring entry mirror the InterfaceOffloads
/// capability bits of Tarwin §21.4: checksum 1, TCP segmentation 2, UDP
/// segmentation 4, receive coalescing 8, VLAN 16. On transmit they request
/// the hardware action; on receive completion they report what the driver
/// did. A TCP-segmentation transmit frame is one oversized IP packet whose
/// TCP checksum field is that packet's partial pseudo-header seed;
/// segmentSize is payload bytes in
/// every emitted segment except the last, and the device replicates the
/// TCP/IP headers while rewriting sequence numbers, lengths and checksums.
/// A coalesced receive frame is the mirror: receive coalescing together
/// with the TCP or the UDP segmentation bit, the first merged packet's
/// headers (its length fields describe that one packet) over the merged
/// payload, and segmentSize the payload bytes of every merged packet except
/// the last. A coalesced TCP frame also carries the checksum bit: the
/// per-segment checksums are gone, so the driver's validation is the only
/// one there is. No other bits exist.
///
/// VLAN (bit 16) moves one 802.1Q tag out of the frame bytes and into the
/// entry's `vlanTag` (the 16-bit tag control information: priority, drop
/// eligibility and VLAN identifier). On transmit the device inserts that tag
/// after the source address; on receive completion the driver reports the
/// tag it removed. Without the bit the field is zero and any tag is in the
/// frame bytes.
public let netFrameOffloadMask: UInt32 = 0x1f
public let netFrameOffloadVlan: UInt32 = 16

public func netFrameVlanValid(_ offloads: UInt32, _ vlanTag: UInt16) -> Bool {
  offloads & netFrameOffloadVlan != 0 || vlanTag == 0
}

public func netFrameOffloadsValid(_ offloads: UInt32, _ segmentSize: UInt32) -> Bool {
  guard offloads & ~netFrameOffloadMask == 0 else { return false }
  // A segmentation request or report is meaningless without the segment
  // size the hardware must use or used; without segmentation the field
  // must be absent rather than noise a peer could misread.
  let segmentation = offloads & 0x6 != 0
  return segmentation ? segmentSize > 0 : segmentSize == 0
}

/// One 16-byte network DMA vector: IOVA, byte count, zero. This mirrors the
/// block protocol's vector shape so driver scatter/gather validation has one
/// memory-list convention across §19 rings.
public struct NetDmaVector: Equatable {
  public let address: UInt64, bytes: UInt32
  public init(address: UInt64, bytes: UInt32) {
    self.address = address
    self.bytes = bytes
  }
}

public struct NetFrame: Equatable {
  public let direction: NetDirection, queue: UInt32, id: UInt64, epoch: UInt64, iova: UInt64,
    bytes: UInt32
  public let offloads: UInt32, segmentSize: UInt32
  /// Transmit scatter/gather extension: when `scatterVectors` is nonzero,
  /// `scatterList` is the IOVA of a pinned list of 16-byte vectors
  /// (`u64 address`, `u32 bytes`, `u32 zero`, little-endian), shaped like the
  /// block protocol's DMA vector list. `bytes` remains the whole frame's byte
  /// count; the driver validates that the vector lengths sum to it exactly.
  /// Zero in both fields is the legacy contiguous-frame encoding and the only
  /// encoding a receive post uses.
  public let scatterList: UInt64, scatterVectors: UInt32
  /// The 802.1Q tag the device inserts; meaningful only with the VLAN bit.
  public let vlanTag: UInt16
  public init?(
    direction: NetDirection, queue: UInt32, id: UInt64, epoch: UInt64, iova: UInt64, bytes: UInt32,
    offloads: UInt32 = 0, segmentSize: UInt32 = 0, scatterList: UInt64 = 0,
    scatterVectors: UInt32 = 0, vlanTag: UInt16 = 0
  ) {
    let scatterBytes = UInt64(scatterVectors) * 16
    let scatterValid =
      scatterVectors == 0
      ? scatterList == 0
      : scatterList != 0 && scatterList % 8 == 0 && scatterVectors <= 65_536
        && scatterBytes - 1 <= UInt64.max - scatterList
    guard id != 0, epoch != 0, bytes >= 14, bytes <= 65553, UInt64(bytes) - 1 <= .max - iova,
      netFrameOffloadsValid(offloads, segmentSize), scatterValid,
      netFrameVlanValid(offloads, vlanTag)
    else {
      return nil
    }
    self.vlanTag = vlanTag
    self.direction = direction
    self.queue = queue
    self.id = id
    self.epoch = epoch
    self.iova = iova
    self.bytes = bytes
    self.offloads = offloads
    self.segmentSize = segmentSize
    self.scatterList = scatterList
    self.scatterVectors = scatterVectors
  }
  public init?(record r: borrowing RingRecord) {
    guard let d = header(r, used: 15), r.words[14] <= 0xffff else { return nil }
    self.init(
      direction: d, queue: r.words[1], id: get(r, 2), epoch: get(r, 4), iova: get(r, 6),
      bytes: r.words[8], offloads: r.words[9], segmentSize: r.words[10],
      scatterList: get(r, 11), scatterVectors: r.words[13],
      vlanTag: UInt16(r.words[14]))
  }
  public func record() -> RingRecord {
    var r = RingRecord()
    r.words[0] = 1 | UInt32(direction.rawValue) << 8
    r.words[1] = queue
    put(&r, 2, id)
    put(&r, 4, epoch)
    put(&r, 6, iova)
    r.words[8] = bytes
    r.words[9] = offloads
    r.words[10] = segmentSize
    put(&r, 11, scatterList)
    r.words[13] = scatterVectors
    r.words[14] = UInt32(vlanTag)
    return r
  }
}
public struct NetFrameDone: Equatable {
  public let direction: NetDirection, queue: UInt32, id: UInt64, epoch: UInt64, bytes: UInt32
  /// What the driver reports doing with the frame: checksum validation,
  /// coalescing or segmentation applied. Same bit meanings as NetFrame.
  public let offloads: UInt32, segmentSize: UInt32
  /// The 802.1Q tag the driver removed; meaningful only with the VLAN bit.
  public let vlanTag: UInt16
  public init?(
    direction: NetDirection, queue: UInt32, id: UInt64, epoch: UInt64, bytes: UInt32,
    offloads: UInt32 = 0, segmentSize: UInt32 = 0, vlanTag: UInt16 = 0
  ) {
    guard id != 0, epoch != 0, (14...65553).contains(bytes),
      netFrameOffloadsValid(offloads, segmentSize), netFrameVlanValid(offloads, vlanTag),
      // A coalescing report names no protocol of its own: a merged frame
      // is a TCP or a UDP train, and says which.
      offloads & 0x8 == 0 || offloads & 0x6 != 0
    else { return nil }
    self.vlanTag = vlanTag
    self.direction = direction
    self.queue = queue
    self.id = id
    self.epoch = epoch
    self.bytes = bytes
    self.offloads = offloads
    self.segmentSize = segmentSize
  }
  public init?(record r: borrowing RingRecord) {
    guard let d = header(r, used: 10), r.words[9] <= 0xffff else { return nil }
    self.init(
      direction: d, queue: r.words[1], id: get(r, 2), epoch: get(r, 4), bytes: r.words[6],
      offloads: r.words[7], segmentSize: r.words[8], vlanTag: UInt16(r.words[9]))
  }
  public func record() -> RingRecord {
    var r = RingRecord()
    r.words[0] = 1 | UInt32(direction.rawValue) << 8
    r.words[1] = queue
    put(&r, 2, id)
    put(&r, 4, epoch)
    r.words[6] = bytes
    r.words[7] = offloads
    r.words[8] = segmentSize
    r.words[9] = UInt32(vlanTag)
    return r
  }
}
