import Testing

@testable import TVMM

// Guest RAM that passes over a device window is one aperture with the
// window left out (VM-055). What a guest names in a queue is RAM only when
// none of it is in the window.

private let window = GuestAperture(base: 0xe000_0000, length: 0x2000_0000)
private let top: UInt64 = 0x1_8000_0000

private func descriptor(_ address: UInt64, _ length: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 16)
  for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: address >> (8 * index)) }
  for index in 0..<4 { bytes[8 + index] = UInt8(truncatingIfNeeded: length >> (8 * index)) }
  return bytes
}

@Test func guestBuffersAreRamOnEitherSideOfTheWindowAndNeverInIt() throws {
  let ram = try #require(GuestAperture(base: 0, length: top, gap: window))
  func admitted(_ address: UInt64, _ length: UInt32) -> Bool {
    if case .success(let chain) = descriptorChain(descriptor(address, length), 1, 0, ram) {
      return chain.count == 1 && chain[0].address == address
    }
    return false
  }
  let end = window.base + window.length
  #expect(admitted(0x1000, 4096))
  #expect(admitted(window.base - 4096, 4096))
  #expect(admitted(end, 4096))
  #expect(admitted(top - 4096, 4096))
  // In the window, into it, out of it, over it, and past the end.
  #expect(!admitted(window.base, 4096))
  #expect(!admitted(window.base - 4096, 4097))
  #expect(!admitted(end - 1, 4096))
  #expect(!admitted(window.base - 4096, UInt32(window.length) + 8192))
  #expect(!admitted(top - 4096, 4097))
  // The same buffers without a window are all RAM.
  let whole = GuestAperture(base: 0, length: top)
  if case .failure = descriptorChain(descriptor(window.base, 4096), 1, 0, whole) {
    Issue.record("RAM without a window refused a buffer")
  }
}

@Test func aGapLiesInsideItsApertureWithRamOnBothSides() {
  #expect(GuestAperture(base: 0, length: top, gap: window)?.size == top - window.length)
  let parts = GuestAperture(base: 0, length: top, gap: window)?.extents ?? []
  #expect(parts.map(\.base) == [0, window.base + window.length])
  #expect(parts.map(\.length) == [window.base, top - window.base - window.length])
  // At an edge, outside, empty, or itself with a gap.
  #expect(GuestAperture(base: window.base, length: top - window.base, gap: window) == nil)
  #expect(GuestAperture(base: 0, length: window.base + window.length, gap: window) == nil)
  #expect(GuestAperture(base: 0, length: window.base, gap: window) == nil)
  #expect(GuestAperture(base: 0, length: top, gap: GuestAperture(base: 4096, length: 0)) == nil)
  if let holed = GuestAperture(base: 4096, length: 1 << 20, gap: .init(base: 8192, length: 4096)) {
    #expect(GuestAperture(base: 0, length: top, gap: holed) == nil)
  }
}

/// Machine windows in the gap of RAM do not claim RAM; the same windows
/// against RAM without the gap do, and so does one that leaves the gap.
@Test func machineWindowsInTheGapOfRamAreNotRam() throws {
  let ram = try #require(GuestAperture(base: 0, length: top, gap: window))
  let ecam = GuestAperture(base: window.base, length: 1 << 20)
  let devices = GuestAperture(base: window.base + (1 << 20), length: 0x0ff0_0000)
  #expect(!machineAperturesOverlap(ram, ecam))
  #expect(!machineAperturesOverlap(devices, ram))
  #expect(machineAperturesOverlap(GuestAperture(base: 0, length: top), ecam))
  #expect(machineAperturesOverlap(ram, GuestAperture(base: window.base - 4096, length: 8192)))
  #expect(
    machineAperturesOverlap(
      ram, GuestAperture(base: window.base + window.length - 4096, length: 8192)))
  #expect(machineAperturesOverlap(ram, GuestAperture(base: top - 4096, length: 8192)))
  #expect(!machineAperturesOverlap(ram, GuestAperture(base: top, length: 4096)))
}

/// Benchmark: admitting a guest buffer costs the same with a window in RAM
/// as without, whatever the size of RAM, on both sides of the window.
@Test func admittingBuffersCostsNoMoreWithAWindowInRam() throws {
  let large: UInt64 = 1 << 40
  let ram = try #require(GuestAperture(base: 0, length: large, gap: window))
  let whole = GuestAperture(base: 0, length: large)
  let below = descriptor(window.base - 8192, 4096)
  let above = descriptor(large - 8192, 4096)
  func time(_ ram: GuestAperture) -> Duration {
    var best = Duration.seconds(1000)
    for _ in 0..<5 {
      let start = ContinuousClock.now
      var admitted = 0
      for round in 0..<100_000 {
        if case .success = descriptorChain(round & 1 == 0 ? below : above, 1, 0, ram) {
          admitted += 1
        }
      }
      #expect(admitted == 100_000)
      best = min(best, ContinuousClock.now - start)
    }
    return best
  }
  let plain = time(whole)
  let windowed = time(ram)
  #expect(windowed < plain * 2 + .milliseconds(5), "\(windowed) against \(plain)")
}
