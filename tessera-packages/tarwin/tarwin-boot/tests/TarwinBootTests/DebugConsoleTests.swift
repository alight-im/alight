import TarwinBoot
import Testing

@Test func validatesFramebufferExtent() {
  #expect(DisplayMode(width: 0, height: 8, stride: 6, format: 0, capacity: 192) == nil)
  #expect(DisplayMode(width: 6, height: 8, stride: 5, format: 0, capacity: 192) == nil)
  #expect(DisplayMode(width: 6, height: 8, stride: 6, format: 2, capacity: 192) == nil)
  #expect(DisplayMode(width: 6, height: 8, stride: 6, format: 1, capacity: 191) == nil)
  #expect(DisplayMode(width: 1, height: .max, stride: .max, format: 0, capacity: .max) == nil)
}

@Test func debugTextStaysInVisibleCells() throws {
  for format in [UInt32(0), 1] {
    let mode = try #require(DisplayMode(width: 13, height: 16, stride: 16, format: format, capacity: 1024))
    let guardWord: UInt32 = 0xdead_beef
    var storage = [UInt32](repeating: guardWord, count: 257)
    storage.withUnsafeMutableBytes { raw in
      let mapped = UnsafeMutableRawBufferPointer(rebasing: raw[4...])
      let disabled = DebugConsole(mapped: mapped, mode: mode, debugImage: false) == nil
      let short = DebugConsole(mapped: .init(rebasing: mapped[..<1020]), mode: mode, debugImage: true) == nil
      let unaligned = DebugConsole(mapped: .init(rebasing: raw[1...]), mode: mode, debugImage: true) == nil
      #expect(disabled && short && unaligned)
      guard var console = DebugConsole(mapped: mapped, mode: mode, debugImage: true) else {
        Issue.record("rejected display mode"); return
      }
      let first = console.write("a\rAZ")
      let wrapped = console.write("19")
      let full = !console.write("!")
      #expect(first && wrapped && full)
    }
    #expect(storage[0] == guardWord)
    let bg: UInt32 = format == 0 ? 0x402010 : 0x102040
    #expect(Array(storage[1...6]) == [bg, 0xffffff, 0xffffff, 0xffffff, bg, bg])
    for row in 0..<16 {
      #expect(storage[(1 + row * 16 + 12)..<(1 + row * 16 + 16)].allSatisfy { $0 == guardWord })
    }
  }
}

// Decision BO-082: what a kernel reads from the block's framebuffer fields.
@Test func aBlockDescribesAFramebufferOnlyWithALinearMode() throws {
  var info = emptyBootInfo()
  #expect(describedFramebuffer(info) == nil)
  info.framebuffer = 0x5000_0000
  info.width = 640
  info.height = 480
  info.stride = 648
  info.format = 1
  let described = try #require(describedFramebuffer(info))
  #expect(described.base == 0x5000_0000)
  #expect(described.mode.width == 640 && described.mode.height == 480)
  #expect(described.mode.stride == 648 && described.mode.format == 1)
  #expect(described.mode.byteCount == 648 * 480 * 4)

  var none = info
  none.framebuffer = 0
  #expect(describedFramebuffer(none) == nil)
  var unaligned = info
  unaligned.framebuffer += 2
  #expect(describedFramebuffer(unaligned) == nil)
  var narrow = info
  narrow.stride = 639
  #expect(describedFramebuffer(narrow) == nil)
  var unknown = info
  unknown.format = 2
  #expect(describedFramebuffer(unknown) == nil)
  var wrapping = info
  wrapping.framebuffer = UInt64.max & ~3 - UInt64(648 * 480 * 4) + 8
  #expect(describedFramebuffer(wrapping) == nil)
}

// BO-090: the console's largest operation is bounded by the display, not by
// how much has been written before. Fill a 1284 by 800 screen once: every
// cell is drawn, then the console refuses what would pass its bottom.
@Test func fillingTheWholeDisplayBenchmark() throws {
  let mode = try #require(DisplayMode(width: 1284, height: 800, stride: 1284, format: 0, capacity: 1284 * 800 * 4))
  let sentinel: UInt32 = 0xdead_beef
  var storage = [UInt32](repeating: sentinel, count: mode.byteCount / 4)
  let clock = ContinuousClock()
  storage.withUnsafeMutableBytes { raw in
    guard var console = DebugConsole(mapped: raw, mode: mode, debugImage: true) else {
      Issue.record("rejected display mode"); return
    }
    var filled = false
    let elapsed = clock.measure {
      while console.write("TARWIN KERNEL 0123456789 BOOT LOG PANIC WRITE CONSOLE TEXT EARLY FRAMEBUFFER DEBUG IMAGE LINE")
      { filled = true }
    }
    #expect(filled)
    print("debug console fills 1284x800 in \(elapsed)")
  }
  #expect(storage.allSatisfy { $0 != sentinel })
}
