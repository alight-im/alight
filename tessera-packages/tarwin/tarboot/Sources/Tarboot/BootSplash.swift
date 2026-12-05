import TarwinBoot

// The boot splash tarboot draws into the linear framebuffer it will describe
// in the boot information block (Tarwin.md section 6.6; decision BO-091).
//
// The image is deliberately static and procedural: no asset is loaded before
// the boot set is authenticated, no progress is invented, and a machine
// without enough pixels for the mark simply boots without a splash. Only the
// visible width of each row is written; stride padding belongs to firmware's
// aperture but is not a pixel.

private struct BootSplashMosaic {
  let tile: Int
  let joint: Int
  let left: Int
  let top: Int
}

@_semantics("tarwin.context.any")
private func bootSplashPixel(red: UInt32, green: UInt32, blue: UInt32, format: UInt32) -> UInt32 {
  // Format 0 has red in the low byte and format 1 blue there; green is the
  // second byte and the top byte is not shown (Appendix A.1).
  format == 0
    ? red | green << 8 | blue << 16
    : blue | green << 8 | red << 16
}

@_semantics("tarwin.context.any")
private func bootSplashMosaic(_ mode: DisplayMode) -> BootSplashMosaic? {
  // Four tesserae in a two-by-two mosaic. Its size follows the panel rather
  // than a pixel count fixed for one machine, with a background-coloured
  // joint between the tiles.
  let tile = min(mode.width, mode.height) / 8
  guard tile > 0 else { return nil }
  let joint = max(tile / 12, 1)
  let mosaic = 2 * tile + joint
  return BootSplashMosaic(
    tile: tile, joint: joint,
    left: (mode.width - mosaic) / 2, top: (mode.height - mosaic) / 2)
}

@_semantics("tarwin.context.any")
private func bootSplashTessera(_ index: Int, format: UInt32) -> UInt32 {
  switch index {
  case 0: return bootSplashPixel(red: 42, green: 180, blue: 205, format: format)
  case 1: return bootSplashPixel(red: 35, green: 92, blue: 190, format: format)
  case 2: return bootSplashPixel(red: 225, green: 239, blue: 244, format: format)
  default: return bootSplashPixel(red: 218, green: 151, blue: 49, format: format)
  }
}

@_semantics("tarwin.context.any")
private func expectedBootSplashPixel(
  x: Int, y: Int, mode: DisplayMode, mosaic: BootSplashMosaic
) -> UInt32 {
  let background = bootSplashPixel(red: 5, green: 7, blue: 13, format: mode.format)
  let right = mosaic.left + mosaic.tile
  let lower = mosaic.top + mosaic.tile
  let secondX = right + mosaic.joint
  let secondY = lower + mosaic.joint
  if x >= mosaic.left && x < right && y >= mosaic.top && y < lower {
    return bootSplashTessera(0, format: mode.format)
  }
  if x >= secondX && x < secondX + mosaic.tile && y >= mosaic.top && y < lower {
    return bootSplashTessera(1, format: mode.format)
  }
  if x >= mosaic.left && x < right && y >= secondY && y < secondY + mosaic.tile {
    return bootSplashTessera(2, format: mode.format)
  }
  if x >= secondX && x < secondX + mosaic.tile && y >= secondY && y < secondY + mosaic.tile {
    return bootSplashTessera(3, format: mode.format)
  }
  return background
}

@_semantics("tarwin.context.any")
private func fillBootSplashRect(
  _ pixels: UnsafeMutablePointer<UInt32>, stride: Int,
  x: Int, y: Int, width: Int, height: Int, color: UInt32
) {
  var row = 0
  while row < height {
    var column = 0
    while column < width {
      pixels[(y + row) * stride + x + column] = color
      column += 1
    }
    row += 1
  }
}

/// Draw the boot splash into an already reachable linear framebuffer.
/// Returns false without a write when the mode cannot hold the mark, the
/// buffer does not cover the mode, or the pixel base is misaligned. Absence
/// of a splash is never a boot failure, so this function has no error detail.
@unsafe @discardableResult
public func drawBootSplash(mapped: UnsafeMutableRawBufferPointer, mode: DisplayMode) -> Bool {
  guard mode.width >= 32, mode.height >= 32, mapped.count >= mode.byteCount,
    let mosaic = bootSplashMosaic(mode),
    let base = mapped.baseAddress, UInt(bitPattern: base) & 3 == 0
  else { return false }
  let pixels = base.assumingMemoryBound(to: UInt32.self)

  let background = bootSplashPixel(red: 5, green: 7, blue: 13, format: mode.format)
  var y = 0
  while y < mode.height {
    var x = 0
    while x < mode.width {
      pixels[y * mode.stride + x] = background
      x += 1
    }
    y += 1
  }

  fillBootSplashRect(
    pixels, stride: mode.stride, x: mosaic.left, y: mosaic.top,
    width: mosaic.tile, height: mosaic.tile, color: bootSplashTessera(0, format: mode.format))
  fillBootSplashRect(
    pixels, stride: mode.stride, x: mosaic.left + mosaic.tile + mosaic.joint, y: mosaic.top,
    width: mosaic.tile, height: mosaic.tile, color: bootSplashTessera(1, format: mode.format))
  fillBootSplashRect(
    pixels, stride: mode.stride, x: mosaic.left, y: mosaic.top + mosaic.tile + mosaic.joint,
    width: mosaic.tile, height: mosaic.tile, color: bootSplashTessera(2, format: mode.format))
  fillBootSplashRect(
    pixels, stride: mode.stride, x: mosaic.left + mosaic.tile + mosaic.joint,
    y: mosaic.top + mosaic.tile + mosaic.joint,
    width: mosaic.tile, height: mosaic.tile, color: bootSplashTessera(3, format: mode.format))
  return true
}

/// Whether the authenticated, signature-filtered command-options word of a
/// boot set suppresses the boot splash. Train 26.11.1 assigns bit 0 to
/// headless and manufacturing contexts (decision BO-095); the word is signed
/// evidence, so no caller can know it before the set is verified.
public func bootSplashSuppressed(options: UInt64) -> Bool {
  options & (UInt64(1) << BootCommandOptionBit.suppressBootSplash.rawValue) != 0
}

/// Remove the splash from an already reachable framebuffer: the visible
/// width of every row returns to the dark background the draw began with and
/// no tessera is drawn, so the panel a suppressed boot hands the kernel is
/// the clean panel of a boot that never showed the mark. The bit that asks
/// for this is signed evidence of the boot set, so the draw of decision
/// BO-091 still precedes verification on every boot and a suppressed boot
/// erases the mark as soon as the authenticated word exists. The aperture
/// guards are the draw's own; a refusal writes nothing, and a left-over
/// splash is decoration, never a boot failure. Stride padding is never
/// written.
@unsafe @discardableResult
public func eraseBootSplash(mapped: UnsafeMutableRawBufferPointer, mode: DisplayMode) -> Bool {
  guard mode.width >= 32, mode.height >= 32, mapped.count >= mode.byteCount,
    let base = mapped.baseAddress, UInt(bitPattern: base) & 3 == 0
  else { return false }
  let pixels = base.assumingMemoryBound(to: UInt32.self)
  let background = bootSplashPixel(red: 5, green: 7, blue: 13, format: mode.format)
  var y = 0
  while y < mode.height {
    var x = 0
    while x < mode.width {
      pixels[y * mode.stride + x] = background
      x += 1
    }
    y += 1
  }
  return true
}

/// Whether an already reachable framebuffer holds the splash this file draws.
/// The checker samples the background, the joint and the centre of every
/// tessera rather than rereading the whole aperture: those points give every
/// layer of the procedural image a machine-observable witness, and the sample
/// is small enough to run in the kernel before it first writes to the display.
/// Stride padding is not a pixel and is never inspected.
@unsafe
public func bootSplashIsDrawn(mapped: UnsafeRawBufferPointer, mode: DisplayMode) -> Bool {
  guard mode.width >= 32, mode.height >= 32, mapped.count >= mode.byteCount,
    let mosaic = bootSplashMosaic(mode),
    let base = mapped.baseAddress, UInt(bitPattern: base) & 3 == 0
  else { return false }
  let pixels = base.assumingMemoryBound(to: UInt32.self)

  func holds(_ x: Int, _ y: Int) -> Bool {
    pixels[y * mode.stride + x] == expectedBootSplashPixel(x: x, y: y, mode: mode, mosaic: mosaic)
  }
  let half = mosaic.tile / 2
  let jointMiddle = mosaic.joint / 2
  let leftCentre = mosaic.left + half
  let topCentre = mosaic.top + half
  let rightCentre = mosaic.left + mosaic.tile + mosaic.joint + half
  let lowerCentre = mosaic.top + mosaic.tile + mosaic.joint + half
  return holds(0, 0)
    && holds(mode.width - 1, 0)
    && holds(0, mode.height - 1)
    && holds(mode.width - 1, mode.height - 1)
    && holds(leftCentre, topCentre)
    && holds(rightCentre, topCentre)
    && holds(leftCentre, lowerCentre)
    && holds(rightCentre, lowerCentre)
    && holds(mosaic.left + mosaic.tile + jointMiddle, topCentre)
    && holds(leftCentre, mosaic.top + mosaic.tile + jointMiddle)
}
