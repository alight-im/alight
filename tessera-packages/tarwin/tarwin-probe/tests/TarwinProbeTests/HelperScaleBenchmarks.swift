import Testing

@testable import TarwinProbe

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func nanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Cost of one hash helper call on a table filled to one half.
private func hashHelperCost(capacity: UInt64) -> Double {
  let maps = HelperMaps(hashCapacity: capacity)
  let frame = maps.frame()
  var key: UInt64 = 0
  var stored: UInt64 = 0
  while stored < capacity / 2 {
    stored += frame.hashInsert(2, key, key)
    key += 1
  }
  let calls: UInt64 = 60_000
  var best = Double.infinity
  for _ in 0..<5 {
    var sum: UInt64 = 0
    let start = nanoseconds()
    for call in 0..<calls { sum &+= frame.hashLookup(2, (call &* 7919) % (key * 2), 0) }
    best = min(best, Double(nanoseconds() - start) / Double(calls))
    #expect(sum != 0)
  }
  return best
}

/// A helper call costs the same on a table of a thousand entries and on one
/// of a million: the keyed hash and the bounded collision window do not
/// grow with the map.
@Test func hashHelperCostDoesNotGrowWithTheTable() {
  let small = hashHelperCost(capacity: 1 << 10)
  let large = hashHelperCost(capacity: 1 << 20)
  print("probe hash helper: \(Int(small)) ns at 1,024 entries, \(Int(large)) ns at 1,048,576")
  #expect(large < small * 4)
}

private func extentLookupCost(images: UInt64) -> Double {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(ProbeImageExtents.storageBytes(capacity: images)!), alignment: 8)
  defer { storage.deallocate() }
  let extents = TestExtents(ProbeImageExtents(storage: storage)!)
  // Ascending bases append without moving anything.
  for image in 1...images {
    #expect(extents.insert(image: image, base: image * 0x4000, bytes: 0x2000))
  }
  let lookups: UInt64 = 200_000
  var best = Double.infinity
  for _ in 0..<5 {
    var found: UInt64 = 0
    let start = nanoseconds()
    for lookup in 0..<lookups {
      let image = (lookup &* 2_654_435_761) % images + 1
      if extents.image(containing: image * 0x4000 + (lookup & 0x3fff)) == image { found += 1 }
    }
    best = min(best, Double(nanoseconds() - start) / Double(lookups))
    #expect(found > 0 && found < lookups)
  }
  return best
}

/// Finding the image a trap address belongs to is a binary search: a
/// thousand times more attached images costs a few more steps, not a
/// thousand times more.
@Test func trapLookupGrowsWithTheLogarithmOfAttachedImages() {
  let small = extentLookupCost(images: 64)
  let large = extentLookupCost(images: 64_000)
  print("probe trap lookup: \(Int(small)) ns at 64 images, \(Int(large)) ns at 64,000")
  #expect(large < small * 8)
}


private func wideRingCost(recordBytes: Int) -> Double {
  let maps = HelperMaps(ringElementBytes: recordBytes)
  let frame = maps.frame()
  let words = UInt64((recordBytes + 7) / 8)
  let calls: UInt64 = 20_000
  var best = Double.infinity
  for _ in 0..<5 {
    var accepted: UInt64 = 0
    let start = nanoseconds()
    for call in 0..<calls {
      accepted &+= frame.ringEmitWide(3, words, call, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
      maps.tail.pointee.store(maps.head.pointee.load(ordering: .relaxed), ordering: .relaxed)
    }
    best = min(best, Double(nanoseconds() - start) / Double(calls))
    #expect(accepted == calls)
  }
  return best
}

/// A wide ring record costs in proportion to the bytes copied: the maximum
/// 256-byte record is thirty-two times the payload of an eight-byte record,
/// not quadratic in the argument count or ring capacity.
@Test func wideRingEmissionCostScalesLinearlyWithRecordBytes() {
  let small = wideRingCost(recordBytes: 8)
  let large = wideRingCost(recordBytes: 256)
  print("probe wide ring emission: \(Int(small)) ns at 8 bytes, \(Int(large)) ns at 256")
  #expect(large < small * 40)
}
