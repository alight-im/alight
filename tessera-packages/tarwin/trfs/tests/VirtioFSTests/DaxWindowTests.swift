import XCTest
import VirtioGuest
@testable import TarwinVirtioFS

private func put32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
  for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (UInt32(index) * 8)) }
}

private func put64(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64) {
  for index in 0..<8 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (UInt64(index) * 8)) }
}

/// A strict synchronous FUSE endpoint for DAX ownership tests. It records the
/// operation sequence rather than emulating a filesystem, so every assertion
/// is about the order and exact content of the production client's messages.
private final class DaxFuseEndpoint: FuseMessageTransport {
  var frames: [[UInt8]] = []
  var highPriorityFrames: [[UInt8]] = []
  var failNext = false
  var failOperations = Set<UInt32>()
  var invalidated = false

  func invalidate() { invalidated = true }

  func exchange(_ frame: [UInt8], highPriority: Bool, replyCapacity: Int) -> [UInt8]? {
    guard !invalidated else { return nil }
    if highPriority {
      highPriorityFrames.append(frame)
      return replyCapacity == 0 ? [] : nil
    }
    frames.append(frame)
    if failNext {
      failNext = false
      return nil
    }
    let opcode = FuseWire.readU32(frame, 4)
    if failOperations.contains(opcode) { return nil }
    if opcode == FuseWire.initialize {
      var payload = [UInt8](repeating: 0, count: 64)
      put32(&payload, 0, 7)
      put32(&payload, 4, 34)
      let offered = FuseWire.readU32(frame, 52)
      let accepted = offered & FuseWire.mapAlignmentFlag
      put32(&payload, 12, accepted)
      put32(&payload, 20, 64 * 1024)
      payload[28] = 8
      if accepted != 0 {
        payload[30] = 12
      }
      return FuseWire.u32(UInt32(16 + payload.count)) + FuseWire.u32(0)
        + FuseWire.u64(FuseWire.readU64(frame, 8)) + payload
    }
    return FuseWire.u32(16) + FuseWire.u32(0) + FuseWire.u64(FuseWire.readU64(frame, 8))
  }
}

private final class CpuMappingRecorder {
  var events: [String] = []
  var nextToken: UInt64 = 1
  var failUnmapTokens = Set<UInt64>()

  var boundary: VirtioFSDaxCpuBoundary {
    VirtioFSDaxCpuBoundary(
      map: { [self] offset, length, writable in
        let token = nextToken
        nextToken += 1
        events.append("map:\(token):\(offset):\(length):\(writable ? "write" : "read")")
        return token
      },
      unmap: { [self] token in
        events.append("unmap:\(token)")
        return !failUnmapTokens.contains(token)
      })
  }
}

final class DaxWindowTests: XCTestCase {
  private func configWithDax(
    offset: UInt64 = 0x2000, length: UInt64 = 0x4000, bar: UInt8 = 1,
    id: UInt8 = 0, next: UInt8 = 0, capabilityAt: Int = 0x40
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 256)
    bytes[0x34] = UInt8(capabilityAt)
    bytes[capabilityAt] = 9
    bytes[capabilityAt + 1] = next
    bytes[capabilityAt + 2] = 24
    bytes[capabilityAt + 3] = 8
    bytes[capabilityAt + 4] = bar
    bytes[capabilityAt + 5] = id
    put32(&bytes, capabilityAt + 8, UInt32(offset & 0xffff_ffff))
    put32(&bytes, capabilityAt + 12, UInt32(length & 0xffff_ffff))
    put32(&bytes, capabilityAt + 16, UInt32(offset >> 32))
    put32(&bytes, capabilityAt + 20, UInt32(length >> 32))
    return bytes
  }

  private func transportWindows(bar: UInt8 = 1) -> TransportWindows {
    TransportWindows(
      common: PciWindow(bar: bar, offset: 0, length: 0x100),
      notify: PciWindow(bar: bar, offset: 0x200, length: 0x100),
      isr: PciWindow(bar: bar, offset: 0x300, length: 0x40),
      config: PciWindow(bar: bar, offset: 0x400, length: 0x40),
      multiplier: 2)
  }

  func testSharedMemoryCapabilityDiscoversOnlyExactPageAlignedRegionZero() {
    var bars = [UInt64](repeating: 0, count: 6)
    bars[1] = 0x8000
    let bytes = configWithDax()
    guard case .present(let region) = VirtioFSDevice.discoverDaxWindow(
      configBytes: bytes, bars: bars, transport: transportWindows())
    else {
      XCTFail("valid DAX capability was not accepted")
      return
    }
    XCTAssertEqual(region.id, 0)
    XCTAssertEqual(region.bar, 1)
    XCTAssertEqual(region.offset, 0x2000)
    XCTAssertEqual(region.length, 0x4000)

    XCTAssertEqual(
      VirtioFSDevice.discoverDaxWindow(
        configBytes: configWithDax(id: 3), bars: bars, transport: transportWindows()),
      .absent)
    XCTAssertEqual(
      VirtioFSDevice.discoverDaxWindow(
        configBytes: configWithDax(offset: 0x2100), bars: bars, transport: transportWindows()),
      .invalid)
    XCTAssertEqual(
      VirtioFSDevice.discoverDaxWindow(
        configBytes: configWithDax(offset: 0x1000), bars: bars, transport: transportWindows()),
      .invalid,
      "the region must start after the transport registers, not merely inside free BAR space")
    XCTAssertEqual(
      VirtioFSDevice.discoverDaxWindow(
        configBytes: configWithDax(length: 0x7000), bars: bars, transport: transportWindows()),
      .invalid)

    // Transport ordering arithmetic is hostile geometry too: a window ending
    // at the unrepresentable top of the address space cannot have a later DAX
    // region after it, and must not trap while being rejected.
    let overflowingTransport = TransportWindows(
      common: PciWindow(bar: 1, offset: UInt64.max - 15, length: 16),
      notify: PciWindow(bar: 1, offset: 0x200, length: 0x100),
      isr: PciWindow(bar: 1, offset: 0x300, length: 0x40),
      config: PciWindow(bar: 1, offset: 0x400, length: 0x40),
      multiplier: 2)
    XCTAssertEqual(
      VirtioFSDevice.discoverDaxWindow(
        configBytes: bytes, bars: bars, transport: overflowingTransport),
      .invalid)
  }

  func testDuplicateSharedMemoryIDsAndTruncatedCapabilitiesAreDamage() {
    var bars = [UInt64](repeating: 0, count: 6)
    bars[1] = 0x10000
    var bytes = configWithDax(next: 0x44)
    bytes[0x44] = 9
    bytes[0x45] = 0
    bytes[0x46] = 24
    bytes[0x47] = 8
    bytes[0x48] = 1
    bytes[0x49] = 0
    put32(&bytes, 0x4c, 0x6000)
    put32(&bytes, 0x50, 0x1000)
    XCTAssertEqual(
      VirtioFSDevice.discoverDaxWindow(configBytes: bytes, bars: bars), .invalid)

    bytes = configWithDax()
    bytes[0x42] = 16
    XCTAssertEqual(
      VirtioFSDevice.discoverDaxWindow(configBytes: bytes, bars: bars), .invalid)
  }

  private func makeWindow(
    length: UInt64 = 0x4000, recorder: CpuMappingRecorder
  ) -> VirtioFSDaxWindow {
    VirtioFSDaxWindow(length: length, alignmentShift: 12, cpu: recorder.boundary)!
  }

  func testSetupPublishesCpuMappingBeforeFuseAndRemovalRevokesCpuFirst() throws {
    let endpoint = DaxFuseEndpoint()
    let cpu = CpuMappingRecorder()
    let window = makeWindow(recorder: cpu)
    let client = FuseClient(transport: endpoint)

    let mapping = try window.setup(
      client: client, node: 7, handle: 9, fileOffset: 0x2000,
      length: 0x1000, access: .readWrite)
    XCTAssertEqual(mapping.windowOffset, 0)
    XCTAssertEqual(cpu.events, ["map:1:0:4096:write"])
    XCTAssertEqual(endpoint.frames.count, 1)
    let setup = endpoint.frames[0]
    XCTAssertEqual(FuseWire.readU32(setup, 4), FuseWire.setupmapping)
    XCTAssertEqual(FuseWire.readU64(setup, 16), 7)
    XCTAssertEqual(FuseWire.readU64(setup, 40), 9)
    XCTAssertEqual(FuseWire.readU64(setup, 48), 0x2000)
    XCTAssertEqual(FuseWire.readU64(setup, 56), 0x1000)
    XCTAssertEqual(FuseWire.readU64(setup, 64), 3)
    XCTAssertEqual(FuseWire.readU64(setup, 72), 0)

    try window.remove(mapping, client: client)
    XCTAssertEqual(cpu.events, ["map:1:0:4096:write", "unmap:1"])
    XCTAssertEqual(endpoint.frames.count, 3)
    let removal = endpoint.frames[1]
    XCTAssertEqual(FuseWire.readU32(removal, 4), FuseWire.removemapping)
    XCTAssertEqual(FuseWire.readU32(removal, 40), 1)
    XCTAssertEqual(FuseWire.readU64(removal, 44), 0)
    XCTAssertEqual(FuseWire.readU64(removal, 52), 0x1000)
    let release = endpoint.frames[2]
    XCTAssertEqual(FuseWire.readU32(release, 4), FuseWire.release)
    XCTAssertEqual(FuseWire.readU64(release, 16), 7)
    XCTAssertEqual(FuseWire.readU64(release, 40), 9)
    XCTAssertEqual(window.liveMappingCount, 0)

    let reused = try window.setup(
      client: client, node: 7, handle: 10, fileOffset: 0x3000,
      length: 0x1000, access: .read)
    XCTAssertEqual(reused.windowOffset, 0, "a completed removal must make exactly its range reusable")
  }

  func testFailedSetupNeverLeavesCpuOrWindowOwnership() throws {
    let endpoint = DaxFuseEndpoint()
    endpoint.failNext = true
    let cpu = CpuMappingRecorder()
    let window = makeWindow(recorder: cpu)
    let client = FuseClient(transport: endpoint)

    XCTAssertThrowsError(
      try window.setup(
        client: client, node: 7, handle: 9, fileOffset: 0,
        length: 0x1000, access: .readWrite))
    XCTAssertEqual(cpu.events, ["map:1:0:4096:write", "unmap:1"])
    XCTAssertEqual(window.liveMappingCount, 0)

    endpoint.failNext = false
    let retry = try window.setup(
      client: client, node: 7, handle: 9, fileOffset: 0,
      length: 0x1000, access: .readWrite)
    XCTAssertEqual(retry.windowOffset, 0)
  }

  func testFailedRemovalKeepsServerOwnershipWithoutRestoringCpuAccess() throws {
    let endpoint = DaxFuseEndpoint()
    let cpu = CpuMappingRecorder()
    let window = makeWindow(recorder: cpu)
    let client = FuseClient(transport: endpoint)
    let mapping = try window.setup(
      client: client, node: 7, handle: 9, fileOffset: 0,
      length: 0x1000, access: .readWrite)

    endpoint.failNext = true
    XCTAssertThrowsError(try window.remove(mapping, client: client))
    XCTAssertEqual(cpu.events, ["map:1:0:4096:write", "unmap:1"])
    XCTAssertEqual(window.liveMappingCount, 1)

    try window.remove(mapping, client: client)
    XCTAssertEqual(cpu.events, ["map:1:0:4096:write", "unmap:1"])
    XCTAssertEqual(window.liveMappingCount, 0)
  }

  func testSessionDropRevokesEveryMappingAndReleasesWindowSpace() throws {
    let endpoint = DaxFuseEndpoint()
    let cpu = CpuMappingRecorder()
    let window = makeWindow(length: 0x2000, recorder: cpu)
    let client = FuseClient(transport: endpoint)
    _ = try window.setup(
      client: client, node: 7, handle: 9, fileOffset: 0,
      length: 0x1000, access: .read)
    _ = try window.setup(
      client: client, node: 8, handle: 10, fileOffset: 0,
      length: 0x1000, access: .readWrite)

    XCTAssertTrue(window.dropSessionMappings())
    XCTAssertEqual(window.liveMappingCount, 0)
    XCTAssertEqual(cpu.events.filter { $0.hasPrefix("unmap:") }.count, 2)

    let whole = try window.setup(
      client: client, node: 9, handle: 11, fileOffset: 0,
      length: 0x2000, access: .readWrite)
    XCTAssertEqual(whole.windowOffset, 0)
  }

  func testWindowRejectsMisalignedRangesAndUnmappableDuplicateTokenFailsClosed() throws {
    let endpoint = DaxFuseEndpoint()
    let cpu = CpuMappingRecorder()
    let window = makeWindow(recorder: cpu)
    let client = FuseClient(transport: endpoint)
    XCTAssertThrowsError(
      try window.setup(
        client: client, node: 7, handle: 9, fileOffset: 1,
        length: 0x1000, access: .readWrite))
    XCTAssertTrue(endpoint.frames.isEmpty)

    let duplicate = CpuMappingRecorder()
    duplicate.nextToken = 1
    let other = makeWindow(recorder: duplicate)
    _ = try other.setup(
      client: client, node: 7, handle: 9, fileOffset: 0,
      length: 0x1000, access: .readWrite)
    duplicate.nextToken = 1
    XCTAssertThrowsError(
      try other.setup(
        client: client, node: 7, handle: 9, fileOffset: 0x1000,
        length: 0x1000, access: .readWrite))
    XCTAssertTrue(other.broken)
  }

  func testRemoveMappingBatchRejectsOverlapBeforeTheWire() throws {
    let endpoint = DaxFuseEndpoint()
    let client = FuseClient(transport: endpoint)
    XCTAssertThrowsError(
      try client.removeMappings(
        node: 7, ranges: [(start: 0, length: 0x2000), (start: 0x1000, length: 0x2000)]))
    XCTAssertTrue(endpoint.frames.isEmpty)

    try client.removeMappings(
      node: 7, ranges: [(start: 0x2000, length: 0x1000), (start: 0, length: 0x1000)])
    XCTAssertEqual(endpoint.frames.count, 1)
    XCTAssertEqual(FuseWire.readU64(endpoint.frames[0], 44), 0)
    XCTAssertEqual(FuseWire.readU64(endpoint.frames[0], 60), 0x2000)
  }

  func testMapAlignmentNegotiationControlsWindowConstruction() throws {
    let endpoint = DaxFuseEndpoint()
    let cpu = CpuMappingRecorder()
    let client = FuseClient(transport: endpoint)
    try client.initialize(wantedFlags: FuseWire.mapAlignmentFlag)
    let session = try XCTUnwrap(client.session)
    XCTAssertEqual(session.mapAlignment, 12)
    XCTAssertNotNil(
      VirtioFSDaxWindow(length: 0x4000, session: session, cpu: cpu.boundary))

    let unoffered = DaxFuseEndpoint()
    let plainClient = FuseClient(transport: unoffered)
    try plainClient.initialize()
    let plainSession = try XCTUnwrap(plainClient.session)
    XCTAssertNil(plainSession.mapAlignment)
    XCTAssertNil(
      VirtioFSDaxWindow(length: 0x4000, session: plainSession, cpu: cpu.boundary))
  }

  func testAllocationLifecycleAtScale() throws {
    let endpoint = DaxFuseEndpoint()
    let cpu = CpuMappingRecorder()
    let window = makeWindow(length: 0x200000, recorder: cpu)
    let client = FuseClient(transport: endpoint)
    measure {
      do {
        for round in 0..<256 {
          let length = UInt64((round % 4 + 1) * 4096)
          let mapping = try window.setup(
            client: client, node: 7, handle: 9, fileOffset: 0,
            length: length, access: round % 2 == 0 ? .read : .readWrite)
          try window.remove(mapping, client: client)
        }
      } catch {
        XCTFail("scale lifecycle failed: \(error)")
      }
    }
  }
  func testAllocatorProbeCostGrowsWithTreeHeightNotFragmentCount() throws {
    func fragmented(_ slots: Int) throws -> (VirtioFSDaxWindow, FuseClient, [VirtioFSDaxMappingHandle]) {
      let endpoint = DaxFuseEndpoint()
      let cpu = CpuMappingRecorder()
      let window = makeWindow(length: UInt64(slots * 4096), recorder: cpu)
      let client = FuseClient(transport: endpoint)
      var mappings: [VirtioFSDaxMappingHandle] = []
      for index in 0..<slots {
        mappings.append(try window.setup(
          client: client, node: 7, handle: UInt64(index + 100), fileOffset: 0,
          length: 0x1000, access: .read))
      }
      for index in stride(from: 0, to: slots, by: 2) {
        try window.remove(mappings[index], client: client)
      }
      return (window, client, mappings)
    }

    let small = try fragmented(64)
    small.0.freeProbeCount = 0
    XCTAssertThrowsError(try small.0.setup(
      client: small.1, node: 7, handle: 9, fileOffset: 0,
      length: 0x2000, access: .read))
    let smallProbes = small.0.freeProbeCount

    let large = try fragmented(512)
    large.0.freeProbeCount = 0
    XCTAssertThrowsError(try large.0.setup(
      client: large.1, node: 7, handle: 9, fileOffset: 0,
      length: 0x2000, access: .read))
    let largeProbes = large.0.freeProbeCount

    small.0.freeProbeCount = 0
    try small.0.remove(small.2[1], client: small.1)
    let smallRemovalProbes = small.0.freeProbeCount
    large.0.freeProbeCount = 0
    try large.0.remove(large.2[1], client: large.1)
    let largeRemovalProbes = large.0.freeProbeCount

    XCTAssertGreaterThan(smallProbes, 0)
    XCTAssertLessThanOrEqual(largeProbes, smallProbes * 2)
    XCTAssertGreaterThan(smallRemovalProbes, 0)
    XCTAssertLessThanOrEqual(largeRemovalProbes, smallRemovalProbes * 2)
  }

}
