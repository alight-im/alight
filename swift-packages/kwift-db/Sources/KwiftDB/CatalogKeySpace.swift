/// Byte-prefix translation for server catalogs stored beside a device catalog.
internal enum CatalogKeySpace {
  private static let localCatalogPrefix = KeyEncoder.encodeTextTuple(["c"])
  private static let remoteCatalogPrefix = KeyEncoder.encodeTextTuple(["sync-remote-catalog"])

  static func remoteKey(_ key: [UInt8]) -> [UInt8] {
    guard key.starts(with: localCatalogPrefix) else { return key }
    return remoteCatalogPrefix + key.dropFirst(localCatalogPrefix.count)
  }

  static func localKey(_ key: [UInt8]) -> [UInt8] {
    guard key.starts(with: remoteCatalogPrefix) else { return key }
    return localCatalogPrefix + key.dropFirst(remoteCatalogPrefix.count)
  }

  static func remoteRange(_ range: KeyRange) -> KeyRange {
    guard range.start.starts(with: localCatalogPrefix) else { return range }
    let start = remoteKey(range.start)
    let localUpper = upperBound(localCatalogPrefix)
    let end: [UInt8]
    if range.end == localUpper {
      end = upperBound(remoteCatalogPrefix)
    } else {
      end = remoteKey(range.end)
    }
    return KeyRange(start: start, end: end)
  }

  /// Whether every key in `range` stays on the same side of the catalog
  /// boundary when catalog keys move into their isolated keyspace. Inside
  /// either side translation is a prefix replacement, so server pairs remain
  /// in the order the replica scans them; a range spanning the boundary is
  /// not order-preserving and needs an order-independent reconciliation.
  static func translationPreservesOrder(in range: KeyRange) -> Bool {
    let catalogStart = localCatalogPrefix
    let catalogEnd = upperBound(localCatalogPrefix)
    if KeyOrder.compare(range.end, catalogStart) <= 0 { return true }
    if KeyOrder.compare(range.start, catalogEnd) >= 0 { return true }
    return KeyOrder.compare(range.start, catalogStart) >= 0
      && KeyOrder.compare(range.end, catalogEnd) <= 0
  }

  static func upperBound(_ prefix: [UInt8]) -> [UInt8] {
    var result = prefix
    for index in result.indices.reversed() where result[index] != .max {
      result[index] += 1
      result.removeSubrange((index + 1)..<result.count)
      return result
    }
    return prefix + [0]
  }
}
