import TarwinArchRv64
import Testing

// The save and restore routines are handed one frame of the hart's vector
// width at a 64-byte aligned address; these tests hold the lane to never
// handing them anything else.

@Test func kernelFloatingPointFrameHoldsTheWholeRegisterSetOfItsHart() throws {
  for vlenb: UInt64 in [16, 32, 64, 128, 256, 8192] {
    let frame = try #require(Rv64KernelFloatingPointLane.frameBytes(vlenb: vlenb))
    let size = try #require(Rv64KernelFloatingPointLayout.size(vlenb: vlenb))
    // Room for the fixed part and thirty-two registers of the hart's width.
    #expect(frame >= size)
    #expect(UInt64(size) >= 32 * vlenb + 32 * 8)
    #expect(frame % Rv64KernelFloatingPointLayout.alignment == 0)
  }
  // A width no hart can report.
  for vlenb: UInt64 in [0, 3, 24, 100, .max] {
    #expect(Rv64KernelFloatingPointLane.frameBytes(vlenb: vlenb) == nil)
    #expect(Rv64KernelFloatingPointLane.bytes(frames: 2, vlenb: vlenb) == nil)
    #expect(
      Rv64KernelFloatingPointLane(storage: 0x8000_0000, count: .max, frames: 2, vlenb: vlenb)
        == nil)
  }
}

@Test func kernelFloatingPointLaneGivesEveryLevelItsOwnFrame() throws {
  for vlenb: UInt64 in [16, 32, 64] {
    let size = UInt64(try #require(Rv64KernelFloatingPointLayout.size(vlenb: vlenb)))
    for frames in [1, 2, 8, 31] {
      let bytes = try #require(Rv64KernelFloatingPointLane.bytes(frames: frames, vlenb: vlenb))
      let base: UInt64 = 0xffff_8000_8010_0000
      let lane = try #require(
        Rv64KernelFloatingPointLane(storage: base, count: bytes, frames: frames, vlenb: vlenb))
      var previousEnd = base
      for depth in 0..<frames {
        let frame = try #require(lane.frame(depth))
        // Frames do not overlap, stay aligned and stay inside the memory.
        #expect(frame >= previousEnd)
        #expect(frame % UInt64(Rv64KernelFloatingPointLayout.alignment) == 0)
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
  let vlenb: UInt64 = 16
  let bytes = try #require(Rv64KernelFloatingPointLane.bytes(frames: 4, vlenb: vlenb))
  let base: UInt64 = 0x8040_0000
  func lane(_ storage: UInt64, _ count: Int, _ frames: Int) -> Rv64KernelFloatingPointLane? {
    Rv64KernelFloatingPointLane(storage: storage, count: count, frames: frames, vlenb: vlenb)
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
  #expect(Rv64KernelFloatingPointLane.bytes(frames: 0, vlenb: vlenb) == nil)
  #expect(Rv64KernelFloatingPointLane.bytes(frames: .max, vlenb: vlenb) == nil)
}

@Test func kernelFloatingPointLaneOfZeroBytesHasNoFrame() {
  // A per-CPU block starts as zero bytes: such a lane must refuse every
  // bracket rather than name address zero.
  withUnsafeTemporaryAllocation(
    byteCount: MemoryLayout<Rv64KernelFloatingPointLane>.size,
    alignment: MemoryLayout<Rv64KernelFloatingPointLane>.alignment
  ) { memory in
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    let lane = memory.baseAddress!.load(as: Rv64KernelFloatingPointLane.self)
    #expect(lane.frame(0) == nil)
    #expect(lane.frames == 0)
  }
}
