import Testing

@testable import TVMM

func installDax(_ list: [DaxExtent]) -> Bool { return true }
func failDax(_ list: [DaxExtent]) -> Bool { return false }
func installIo(_ list: [GuestTranslation]) -> Bool { return true }
@Test
func daxReplaceSplitsOnlyTheGrantedIntervalAndRollsBackFailure() {
  var w = DaxWindow(size: 16384, align: 4096, extentLimit: 3, epoch: 9)
  #expect(w.replace(9, 0, 16384, 4, 4096, 20480, false, false, installDax) == true)
  #expect(w.replace(8, 4096, 4096, 5, 0, 4096, false, false, installDax) == false)
  #expect(w.replace(9, 4096, 4096, 5, 0, 4096, true, false, installDax) == false)
  #expect(w.replace(9, 4096, 4096, 5, 0, 4096, true, true, failDax) == false)
  #expect(w.live.count == 1)
  #expect(w.replace(9, 4096, 4096, 5, 0, 4096, true, true, installDax) == true)
  #expect(w.live.count == 3)
  #expect(w.live[1].file == 5 && w.live[1].start == 4096)
  #expect(w.live[2].file == 4 && w.live[2].offset == 12288)
  #expect(w.replace(9, 0, 16384, 0, 0, 0, false, false, installDax) == true)
  #expect(w.live.count == 0)
}
@Test
func iommuUnmapCannotPartiallyDropNestedTranslation() {
  var d = GuestDomain(
    id: 1, pageSize: 4096, maxMappings: 2, ram: GuestAperture(base: 0, length: 8192))
  var map: [UInt8] = []
  for _ in 0..<36 { map.append(0) }
  map[0] = 3
  map[4] = 1
  map[16] = 255
  map[17] = 31
  map[32] = 3
  #expect(d.command(map, installIo) == 0)
  #expect(d.command(map, installIo) != 0)
  var unmap: [UInt8] = []
  for n in 0..<28 { unmap.append(map[n]) }
  unmap[0] = 4
  unmap[17] = 15
  #expect(d.command(unmap, installIo) != 0)
  #expect(d.maps.count == 1)
  unmap[17] = 31
  #expect(d.command(unmap, installIo) == 0)
  #expect(d.maps.count == 0)
}

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func daxClockNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// §24.3 DAX scale check: with a fixed maximum-size extent index, repeated
/// replacement and lookup work must not grow with the number of operations
/// already performed. The index lookup itself is binary rather than a scan of
/// mapping history.
@Test func daxIndexedReplacementAndLookupCostDoesNotGrowWithHistory() {
  var extents: [DaxExtent] = []
  for index in 0..<256 {
    let start = UInt64(index * 4096)
    extents.append(
      DaxExtent(
        start: start, end: start + 4096, file: UInt64(index + 1), offset: 0, writable: false))
  }
  var window = DaxWindow(size: 256 * 4096, align: 4096, extentLimit: 256, epoch: 7)
  window.live = extents
  var times: [UInt64] = []
  var lookups: UInt64 = 0
  var startTime = daxClockNanoseconds()
  for iteration in 0..<4_000 {
    _ = window.replace(7, 0, 4096, 99, 0, 4096, false, false, installDax)
    for step in 0..<16 {
      let offset = UInt64(((iteration + step * 37) % 256) * 4096 + 17)
      if window.extent(at: offset) != nil { lookups += 1 }
    }
    if (iteration + 1) % 500 == 0 {
      let end = daxClockNanoseconds()
      times.append(end - startTime)
      startTime = end
    }
  }
  #expect(lookups == 64_000)
  print("dax replace/lookup batch times (ns per 500): \(times)")
  let samples = times.dropFirst()
  let half = samples.count / 2
  let early = samples.prefix(half).min() ?? .max
  let late = samples.suffix(half).min() ?? .max
  #expect(late <= max(early * 2, 2_000_000))
}
