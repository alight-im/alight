/// Opaque, stable identity of one partition as known to the trusted block
/// binding. It is not a filesystem-supplied string and never comes from the
/// disk being authenticated. The security service normally derives it from
/// the trusted partition table/device identity; equality is all TRFS needs.
public struct TrfsPartitionIdentity: Equatable {
  public let low: UInt64, high: UInt64
  public init?(low: UInt64, high: UInt64) {
    guard low != 0 || high != 0 else { return nil }
    self.low = low
    self.high = high
  }
}

/// Trusted geometry/key binding for one encrypted TRFS mount. `keyObject` is
/// the kernel's nonexportable key reference for exactly this partition and
/// key epoch. It is never serialised and no bytes of the key are representable
/// here. The security service changes the object, not the tweak, on epoch
/// rotation; TRFS's data-unit tweak remains the partition-relative sector.
public struct TrfsVolumeCryptoBinding: Equatable {
  public let partition: TrfsPartitionIdentity
  public let keyEpoch: UInt64
  public let keyObject: UInt64
  public let blocks: UInt64

  public init?(
    partition: TrfsPartitionIdentity, keyEpoch: UInt64, keyObject: UInt64, blocks: UInt64
  ) {
    guard keyEpoch != 0, keyObject != 0, blocks >= 4 else { return nil }
    self.partition = partition
    self.keyEpoch = keyEpoch
    self.keyObject = keyObject
    self.blocks = blocks
  }

  func matches<IO: TrfsRetiredBlockIO>(_ io: IO) -> Bool {
    io.partition == partition && io.blocks == blocks
  }
}
