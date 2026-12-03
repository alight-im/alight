import TarwinArchAarch64
import Testing

// The copy routines store one frame of `ArmKernelFloatingPointLayout.size`
// bytes at an aligned address; these tests hold the lane to never handing
// them anything else.

@Test func kernelFloatingPointStorageMustHoldAWholeAlignedFrame() {
  let size = ArmKernelFloatingPointLayout.size
  let alignment = UInt64(ArmKernelFloatingPointLayout.alignment)
  #expect(ArmKernelFloatingPointLayout.validStorage(address: 0x1000, count: size))
  #expect(ArmKernelFloatingPointLayout.validStorage(address: 0x1000 + alignment, count: size + 1))
  #expect(!ArmKernelFloatingPointLayout.validStorage(address: 0x1000 + alignment / 2, count: size))
  #expect(!ArmKernelFloatingPointLayout.validStorage(address: 0x1000, count: size - 1))
  #expect(!ArmKernelFloatingPointLayout.validStorage(address: 0, count: size))
  // The control words lie inside the frame, after the vector registers.
  #expect(ArmKernelFloatingPointLayout.fpcr >= ArmKernelFloatingPointLayout.vectors + 32 * 16)
  #expect(ArmKernelFloatingPointLayout.fpsr >= ArmKernelFloatingPointLayout.fpcr + 8)
  #expect(ArmKernelFloatingPointLayout.fpsr + 8 <= size)
}

@Test func kernelFloatingPointLaneGivesEveryLevelItsOwnFrame() throws {
  let size = UInt64(ArmKernelFloatingPointLayout.size)
  for frames in [1, 2, 8, 31] {
    let bytes = try #require(ArmKernelFloatingPointLane.bytes(frames: frames))
    let base: UInt64 = 0xffff_8000_0010_0000
    let lane = try #require(
      ArmKernelFloatingPointLane(storage: base, count: bytes, frames: frames))
    var previousEnd = base
    for depth in 0..<frames {
      let frame = try #require(lane.frame(depth))
      // Frames do not overlap, stay aligned and stay inside the memory.
      #expect(frame >= previousEnd)
      #expect(ArmKernelFloatingPointLayout.validStorage(address: frame, count: Int(size)))
      #expect(frame + size <= base + UInt64(bytes))
      previousEnd = frame + size
    }
    #expect(lane.frame(frames) == nil)
    #expect(lane.frame(-1) == nil)
    #expect(lane.frame(.max) == nil)
  }
}

@Test func kernelFloatingPointLaneRefusesMemoryItCannotUse() throws {
  let bytes = try #require(ArmKernelFloatingPointLane.bytes(frames: 4))
  let base: UInt64 = 0x4000_0000
  #expect(ArmKernelFloatingPointLane(storage: base, count: bytes, frames: 4) != nil)
  // More memory than needed is fine; less is not.
  #expect(ArmKernelFloatingPointLane(storage: base, count: bytes + 1, frames: 4) != nil)
  #expect(ArmKernelFloatingPointLane(storage: base, count: bytes - 1, frames: 4) == nil)
  #expect(ArmKernelFloatingPointLane(storage: base + 8, count: bytes, frames: 4) == nil)
  #expect(ArmKernelFloatingPointLane(storage: 0, count: bytes, frames: 4) == nil)
  #expect(ArmKernelFloatingPointLane(storage: base, count: bytes, frames: 0) == nil)
  #expect(ArmKernelFloatingPointLane(storage: base, count: bytes, frames: -1) == nil)
  // Frames that would run past the end of the address space.
  let top = UInt64.max - UInt64(bytes) + 1
  #expect(ArmKernelFloatingPointLane(storage: (top + 32) & ~15, count: bytes, frames: 4) == nil)
  #expect(ArmKernelFloatingPointLane.bytes(frames: 0) == nil)
  #expect(ArmKernelFloatingPointLane.bytes(frames: .max) == nil)
}

@Test func kernelFloatingPointLaneOfZeroBytesHasNoFrame() {
  // A per-CPU block starts as zero bytes: such a lane must refuse every
  // bracket rather than name address zero.
  let lane = unsafe unsafeBitCast((UInt64(0), 0), to: ArmKernelFloatingPointLane.self)
  #expect(lane.frame(0) == nil)
}
