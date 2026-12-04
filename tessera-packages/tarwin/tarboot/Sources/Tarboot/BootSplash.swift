import TarwinBoot

// The boot splash tarboot draws into the linear framebuffer it will describe
// in the boot information block (Tarwin.md section 6.6; decision BO-091).
//
// The image is deliberately static and procedural: no asset is loaded before
// the boot set is authenticated, no progress is invented, and a machine
// without enough pixels for the mark simply boots without a splash. Only the
// visible width of each row is written; stride padding belongs to firmware's
// aperture but is not a pixel.

@_semantics("tarwin.context.any")
private func bootSplashPixel(red: UInt32, green: UInt32, blue: UInt32, format: UInt32) -> UInt32 {
  // Format 0 has red in the low byte and format 1 blue there; green is the
  // second byte and the top byte is not shown (Appendix A.1).
  format == 0
    ? red | green << 8 | blue << 16
    : blue | green << 8 | red << 16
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

  // Four tesserae in a two-by-two mosaic. Its size follows the panel rather
  // than a pixel count fixed for one machine, with a background-coloured
  // joint between the tiles.
  let tile = min(mode.width, mode.height) / 8
  guard tile > 0 else { return false }
  let joint = max(tile / 12, 1)
  let mosaicWidth = 2 * tile + joint
  let mosaicHeight = mosaicWidth
  let left = (mode.width - mosaicWidth) / 2
  let top = (mode.height - mosaicHeight) / 2
  let colours = (
    bootSplashPixel(red: 42, green: 180, blue: 205, format: mode.format),
    bootSplashPixel(red: 35, green: 92, blue: 190, format: mode.format),
    bootSplashPixel(red: 225, green: 239, blue: 244, format: mode.format),
    bootSplashPixel(red: 218, green: 151, blue: 49, format: mode.format)
  )
  fillBootSplashRect(
    pixels, stride: mode.stride, x: left, y: top, width: tile, height: tile, color: colours.0)
  fillBootSplashRect(
    pixels, stride: mode.stride, x: left + tile + joint, y: top,
    width: tile, height: tile, color: colours.1)
  fillBootSplashRect(
    pixels, stride: mode.stride, x: left, y: top + tile + joint,
    width: tile, height: tile, color: colours.2)
  fillBootSplashRect(
    pixels, stride: mode.stride, x: left + tile + joint, y: top + tile + joint,
    width: tile, height: tile, color: colours.3)
  return true
}
