import TarwinArchX64
import Testing

// XSAVE and XRSTOR are handed one frame of the lane's state at a 64-byte
// aligned address; these tests hold the lane to never handing them anything
// else, and the frame to covering what kernel vector code can change under
// the XCR0 it runs under.

private let ordinaryXCR0: UInt64 = 7
private let avx512XCR0: UInt64 = 0xe7

/// CPUID leaf 0xD evidence as processors report it today.
private func avx512Layout() throws -> X64AVX512StorageLayout {
  try #require(
    X64AVX512StorageLayout(
      opmaskSize: 64, opmaskOffset: 1088, zmmHi256Size: 512, zmmHi256Offset: 1152,
      hi16ZMMSize: 1024, hi16ZMMOffset: 1664))
}

@Test func kernelFloatingPointFrameCoversTheVectorStateOfTheMachine() throws {
  let layout = try avx512Layout()
  let ordinary = try #require(X64KernelFloatingPointState(xcr0: ordinaryXCR0, avx512: nil))
  #expect(ordinary == .ordinary)
  // Evidence that is not needed changes nothing.
  #expect(X64KernelFloatingPointState(xcr0: ordinaryXCR0, avx512: layout) == .ordinary)
  // Components kernel code cannot reach from a bracket are left out: AMX
  // tiles and APX registers.
  let withOthers = ordinaryXCR0 | 1 << 17 | 1 << 18 | 1 << 19
  #expect(X64KernelFloatingPointState(xcr0: withOthers, avx512: nil) == .ordinary)

  let wide = try #require(X64KernelFloatingPointState(xcr0: avx512XCR0, avx512: layout))
  // Every enabled vector component is in the frame, and the frame holds the
  // whole image the machine says those components need.
  #expect(wide.mask & avx512XCR0 == avx512XCR0)
  #expect(wide.mask & ~avx512XCR0 == 0)
  #expect(UInt64(wide.frameBytes) >= layout.storageBytes)
  #expect(wide.frameBytes % X64KernelFloatingPointLayout.alignment == 0)
  #expect(wide.frameBytes > ordinary.frameBytes)
  #expect(ordinary.mask & ordinaryXCR0 == ordinaryXCR0)
  #expect(ordinary.frameBytes % X64KernelFloatingPointLayout.alignment == 0)
}

@Test func kernelFloatingPointFrameRefusesAnXCR0ItCannotCover() throws {
  let layout = try avx512Layout()
  // AVX-512 enabled and no evidence of where its components lie.
  #expect(X64KernelFloatingPointState(xcr0: avx512XCR0, avx512: nil) == nil)
  // Part of the AVX-512 set.
  for partial: UInt64 in [0x27, 0x47, 0x87, 0x67, 0xa7, 0xc7] {
    #expect(X64KernelFloatingPointState(xcr0: partial, avx512: layout) == nil)
  }
  // Part of the ordinary set.
  for partial: UInt64 in [0, 1, 3, 5, 6, 0xe3] {
    #expect(X64KernelFloatingPointState(xcr0: partial, avx512: layout) == nil)
  }
}

@Test func kernelFloatingPointLaneGivesEveryLevelItsOwnFrame() throws {
  let states = [
    X64KernelFloatingPointState.ordinary,
    try #require(X64KernelFloatingPointState(xcr0: avx512XCR0, avx512: try avx512Layout())),
  ]
  for state in states {
    let size = UInt64(state.frameBytes)
    for frames in [1, 2, 8, 31] {
      let bytes = try #require(X64KernelFloatingPointLane.bytes(frames: frames, state: state))
      let base: UInt64 = 0xffff_8000_0010_0000
      let lane = try #require(
        X64KernelFloatingPointLane(storage: base, count: bytes, frames: frames, state: state))
      var previousEnd = base
      for depth in 0..<frames {
        let frame = try #require(lane.frame(depth))
        // Frames do not overlap, stay aligned and stay inside the memory.
        #expect(frame >= previousEnd)
        #expect(frame % UInt64(X64KernelFloatingPointLayout.alignment) == 0)
        #expect(frame + size <= base + UInt64(bytes))
        previousEnd = frame + size
      }
      #expect(lane.frame(frames) == nil)
      #expect(lane.frame(-1) == nil)
      #expect(lane.frame(.max) == nil)
    }
  }
}

@Test func kernelFloatingPointLaneRefusesMemoryItCannotUse() throws {
  let state = X64KernelFloatingPointState.ordinary
  let bytes = try #require(X64KernelFloatingPointLane.bytes(frames: 4, state: state))
  let base: UInt64 = 0x4000_0000
  func lane(_ storage: UInt64, _ count: Int, _ frames: Int) -> X64KernelFloatingPointLane? {
    X64KernelFloatingPointLane(storage: storage, count: count, frames: frames, state: state)
  }
  #expect(lane(base, bytes, 4) != nil)
  // More memory than needed is fine; less is not.
  #expect(lane(base, bytes + 1, 4) != nil)
  #expect(lane(base, bytes - 1, 4) == nil)
  #expect(lane(base + 32, bytes, 4) == nil)
  #expect(lane(0, bytes, 4) == nil)
  #expect(lane(base, bytes, 0) == nil)
  #expect(lane(base, bytes, -1) == nil)
  // Frames that would run past the end of the address space.
  let top = UInt64.max - UInt64(bytes) + 1
  #expect(lane((top + 128) & ~63, bytes, 4) == nil)
  #expect(X64KernelFloatingPointLane.bytes(frames: 0, state: state) == nil)
  #expect(X64KernelFloatingPointLane.bytes(frames: .max, state: state) == nil)
}

@Test func kernelFloatingPointLaneOfZeroBytesHasNoFrame() {
  // A per-CPU block starts as zero bytes: such a lane must refuse every
  // bracket rather than name address zero.
  withUnsafeTemporaryAllocation(
    byteCount: MemoryLayout<X64KernelFloatingPointLane>.size,
    alignment: MemoryLayout<X64KernelFloatingPointLane>.alignment
  ) { memory in
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    let lane = memory.baseAddress!.load(as: X64KernelFloatingPointLane.self)
    #expect(lane.frame(0) == nil)
    #expect(lane.frames == 0)
  }
}
