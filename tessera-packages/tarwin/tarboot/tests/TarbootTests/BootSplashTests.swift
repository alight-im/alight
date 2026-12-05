import TarwinBoot
import Testing

@testable import Tarboot

private func splashMode(width: UInt32 = 96, height: UInt32 = 64, stride: UInt32 = 104, format: UInt32) -> DisplayMode {
  let pixels = UInt64(stride) * UInt64(height) * 4
  return DisplayMode(width: width, height: height, stride: stride, format: format, capacity: pixels)!
}

private func pixel(_ bytes: UnsafeRawBufferPointer, x: Int, y: Int, stride: Int) -> UInt32 {
  let at = (y * stride + x) * 4
  return UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
    | UInt32(bytes[at + 3]) << 24
}

@Test func bootSplashCoversEveryVisiblePixelAndNoStridePadding() {
  let mode = splashMode(format: 0)
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: mode.byteCount, alignment: 16)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0xa5)
  #expect(drawBootSplash(mapped: storage, mode: mode))
  let bytes = UnsafeRawBufferPointer(storage)
  var colours = Set<UInt32>()
  var paddingUntouched = true
  for y in 0..<mode.height {
    for x in 0..<mode.width {
      let value = pixel(bytes, x: x, y: y, stride: mode.stride)
      colours.insert(value)
      #expect(value != 0xa5a5_a5a5)
    }
    for x in mode.width..<mode.stride {
      if pixel(bytes, x: x, y: y, stride: mode.stride) != 0xa5a5_a5a5 { paddingUntouched = false }
    }
  }
  #expect(paddingUntouched)
  // A splash is an image, not a solid clear.
  #expect(colours.count > 1)
}

@Test func bootSplashUsesThePanelColourByteOrder() {
  var values: [UInt32] = []
  for format in [UInt32(0), 1] {
    let mode = splashMode(format: format)
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: mode.byteCount, alignment: 16)
    defer { storage.deallocate() }
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    #expect(drawBootSplash(mapped: storage, mode: mode))
    let bytes = UnsafeRawBufferPointer(storage)
    // The centre lies inside the mosaic. Compare the same logical pixel in
    // the two layouts; whichever tile holds it, its chromatic channels are
    // the same panel colour in the byte order the mode declares.
    values.append(pixel(bytes, x: mode.width / 2, y: mode.height / 2, stride: mode.stride))
  }
  let redLow = values[0]
  let blueLow = values[1]
  #expect(redLow & 0xff == (blueLow >> 16) & 0xff)
  #expect((redLow >> 16) & 0xff == blueLow & 0xff)
  #expect((redLow >> 8) & 0xff == (blueLow >> 8) & 0xff)
}

@Test func bootSplashRecognitionFollowsWhatWasDrawn() {
  let mode = splashMode(format: 0)
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: mode.byteCount, alignment: 16)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  let bytes = UnsafeRawBufferPointer(storage)
  #expect(!bootSplashIsDrawn(mapped: bytes, mode: mode))
  #expect(drawBootSplash(mapped: storage, mode: mode))
  #expect(bootSplashIsDrawn(mapped: bytes, mode: mode))

  func corruptPixel(_ index: Int) {
    let at = index * 4
    let value = storage.loadUnaligned(fromByteOffset: at, as: UInt32.self) ^ 1
    storage.storeBytes(of: value, toByteOffset: at, as: UInt32.self)
  }
  corruptPixel(0)
  #expect(!bootSplashIsDrawn(mapped: bytes, mode: mode))
  #expect(drawBootSplash(mapped: storage, mode: mode))
  for y in mode.height / 4..<mode.height * 3 / 4 {
    for x in mode.width / 4..<mode.width * 3 / 4 {
      corruptPixel(y * mode.stride + x)
    }
  }
  #expect(!bootSplashIsDrawn(mapped: bytes, mode: mode))
}

@Test func bootSplashRefusesAnUnusableApertureWithoutWriting() {
  let mode = splashMode(format: 0)
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: mode.byteCount, alignment: 16)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0x5a)
  let original = Array(UnsafeRawBufferPointer(storage))
  #expect(!drawBootSplash(
    mapped: UnsafeMutableRawBufferPointer(start: storage.baseAddress, count: mode.byteCount - 4),
    mode: mode))
  let small = DisplayMode(width: 24, height: 24, stride: 24, format: 0, capacity: 24 * 24 * 4)!
  #expect(!drawBootSplash(mapped: storage, mode: small))
  #expect(Array(UnsafeRawBufferPointer(storage)) == original)
}

@Test func bootSplashSuppressionIsExactlyBitZero() {
  #expect(!bootSplashSuppressed(options: 0))
  #expect(bootSplashSuppressed(options: 1))
  #expect(bootSplashSuppressed(options: 0xffff_ffff_ffff_ffff))
  #expect(!bootSplashSuppressed(options: 0xffff_ffff_ffff_fffe))
  #expect(!bootSplashSuppressed(options: 1 << 1 | 1 << 4))
}

@Test func bootSplashErasureReturnsThePanelToItsBackground() {
  let mode = splashMode(format: 0)
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: mode.byteCount, alignment: 16)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0xa5)
  #expect(drawBootSplash(mapped: storage, mode: mode))
  let bytes = UnsafeRawBufferPointer(storage)
  #expect(bootSplashIsDrawn(mapped: bytes, mode: mode))
  #expect(eraseBootSplash(mapped: storage, mode: mode))
  // The background of format 0 has red in the low byte: 5 | 7 << 8 | 13 << 16.
  let background = UInt32(5) | UInt32(7) << 8 | UInt32(13) << 16
  var paddingUntouched = true
  var uniformBackground = true
  for y in 0..<mode.height {
    for x in 0..<mode.width {
      if pixel(bytes, x: x, y: y, stride: mode.stride) != background { uniformBackground = false }
    }
    for x in mode.width..<mode.stride {
      if pixel(bytes, x: x, y: y, stride: mode.stride) != 0xa5a5_a5a5 { paddingUntouched = false }
    }
  }
  #expect(uniformBackground)
  #expect(paddingUntouched)
  // The mosaic is gone: the splash witness no longer recognises the panel.
  #expect(!bootSplashIsDrawn(mapped: bytes, mode: mode))
}

@Test func bootSplashErasureUsesThePanelColourByteOrder() {
  let mode = splashMode(format: 1)
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: mode.byteCount, alignment: 16)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  #expect(drawBootSplash(mapped: storage, mode: mode))
  #expect(eraseBootSplash(mapped: storage, mode: mode))
  // Format 1 has blue in the low byte: 13 | 7 << 8 | 5 << 16.
  let background = UInt32(13) | UInt32(7) << 8 | UInt32(5) << 16
  #expect(pixel(UnsafeRawBufferPointer(storage), x: 0, y: 0, stride: mode.stride) == background)
}

@Test func bootSplashErasureRefusesAnUnusableApertureWithoutWriting() {
  let mode = splashMode(format: 0)
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: mode.byteCount, alignment: 16)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0x5a)
  let original = Array(UnsafeRawBufferPointer(storage))
  #expect(!eraseBootSplash(
    mapped: UnsafeMutableRawBufferPointer(start: storage.baseAddress, count: mode.byteCount - 4),
    mode: mode))
  let small = DisplayMode(width: 24, height: 24, stride: 24, format: 0, capacity: 24 * 24 * 4)!
  #expect(!eraseBootSplash(mapped: storage, mode: small))
  #expect(Array(UnsafeRawBufferPointer(storage)) == original)
}

@Test func bootSplashDrawBenchmark() {
  // A large linear panel: the operation is one store per visible pixel and
  // does no scan beyond the rows it draws.
  let mode = splashMode(width: 1920, height: 1080, stride: 1920, format: 0)
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: mode.byteCount, alignment: 4096)
  defer { storage.deallocate() }
  let clock = ContinuousClock()
  var drawn = false
  let elapsed = clock.measure {
    drawn = drawBootSplash(mapped: storage, mode: mode)
  }
  #expect(drawn)
  var recognised = false
  let checked = clock.measure {
    recognised = bootSplashIsDrawn(mapped: UnsafeRawBufferPointer(storage), mode: mode)
  }
  #expect(recognised)
  print("boot splash over \(mode.width)x\(mode.height): draw \(elapsed), check \(checked)")
}
