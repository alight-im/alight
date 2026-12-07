import TarwinPanicRecovery
import Testing

// `DirectMapDiagnosticMemory` is the recovery kernel's one physical-read
// primitive. These tests use host memory as the virtual half of the map; the
// behavior under test is range and translation exactness, not host memory.

struct DirectMapDiagnosticsTests {
  private func withMap(
    physicalBase: UInt64 = 0x10_0000,
    body: (inout DirectMapDiagnosticMemory, UnsafeMutableRawBufferPointer) throws -> Void
  ) rethrows {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 16)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    defer {
      memory.initializeMemory(as: UInt8.self, repeating: 0)
      memory.deallocate()
    }
    for index in 0..<memory.count { memory[index] = UInt8(truncatingIfNeeded: index &* 37 &+ 11) }
    var direct = DirectMapDiagnosticMemory(
      physicalBase: physicalBase, physicalBytes: UInt64(memory.count),
      virtualBase: UInt64(UInt(bitPattern: memory.baseAddress!)))!
    try body(&direct, memory)
  }

  @Test func readsTranslateThroughTheDeclaredVirtualBase() throws {
    try withMap { direct, memory in
      var output = [UInt8](repeating: 0, count: 37)
      let read = output.withUnsafeMutableBytes {
        direct.read(physical: 0x10_0000 + 91, into: $0)
      }
      #expect(read)
      #expect(output == Array(memory[91..<128]))
    }
  }

  @Test func viewsExposeTheSameBytesWithoutCopying() throws {
    try withMap { direct, memory in
      let view = try #require(direct.view(physical: 0x10_0000 + 91, byteCount: 37))
      #expect(Array(view) == Array(memory[91..<128]))
      memory[100] = 0x5a
      #expect(view[9] == 0x5a)
    }
  }

  @Test func viewBoundariesAreExactAndHostileRequestsCannotWrap() throws {
    try withMap { direct, memory in
      #expect(direct.view(physical: 0x10_0000 - 1, byteCount: 0) == nil)
      #expect(direct.view(physical: 0x10_0000 + UInt64(memory.count) + 1, byteCount: 0) == nil)
      #expect(direct.view(physical: UInt64.max, byteCount: 1) == nil)
      #expect(direct.view(physical: 0x10_0000 + UInt64(memory.count) - 1, byteCount: 2) == nil)
      #expect(direct.view(physical: 0x10_0000 + UInt64(memory.count), byteCount: 1) == nil)
      #expect(direct.view(physical: 0x10_0000 + UInt64(memory.count), byteCount: 0) != nil)
      #expect(direct.view(physical: 0x10_0000, byteCount: memory.count) != nil)
    }
  }

  @Test func endBoundaryAndEmptyReadAreExact() throws {
    try withMap { direct, memory in
      var output = [UInt8](repeating: 0, count: 8)
      let atEnd = output.withUnsafeMutableBytes {
        direct.read(physical: 0x10_0000 + UInt64(memory.count) - 8, into: $0)
      }
      #expect(atEnd)
      #expect(output == Array(memory[(memory.count - 8)..<memory.count]))

      var empty = [UInt8]()
      #expect(empty.withUnsafeMutableBytes {
        direct.read(physical: 0x10_0000 + UInt64(memory.count), into: $0)
      })
    }
  }

  @Test func readsOutsideTheDeclaredExtentReadNothing() throws {
    try withMap { direct, memory in
      var output = [UInt8](repeating: 0xa5, count: 2)
      let before = output.withUnsafeMutableBytes {
        direct.read(physical: 0x10_0000 - 1, into: $0)
      }
      #expect(!before)
      #expect(output == [0xa5, 0xa5])

      let crossingEnd = output.withUnsafeMutableBytes {
        direct.read(physical: 0x10_0000 + UInt64(memory.count) - 1, into: $0)
      }
      #expect(!crossingEnd)
      #expect(output == [0xa5, 0xa5])

      let beyondEnd = output.withUnsafeMutableBytes {
        direct.read(physical: 0x10_0000 + UInt64(memory.count), into: $0)
      }
      #expect(!beyondEnd)
    }
  }

  @Test func topOfAddressSpaceRequestsCannotWrapIntoTheMap() throws {
    try withMap { direct, _ in
      var output = [UInt8](repeating: 0xa5, count: 1)
      let read = output.withUnsafeMutableBytes {
        direct.read(physical: UInt64.max, into: $0)
      }
      #expect(!read)
      #expect(output == [0xa5])
    }
  }

  @Test func overflowingDeclarationsHaveNoReader() {
    #expect(
      DirectMapDiagnosticMemory(
        physicalBase: UInt64.max - 7, physicalBytes: 9, virtualBase: 0x1000) == nil)
    #expect(
      DirectMapDiagnosticMemory(
        physicalBase: 0x1000, physicalBytes: 16, virtualBase: UInt64.max - 7) == nil)
    #expect(
      DirectMapDiagnosticMemory(
        physicalBase: 0x1000, physicalBytes: 0, virtualBase: 0x2000) == nil)
  }
}
