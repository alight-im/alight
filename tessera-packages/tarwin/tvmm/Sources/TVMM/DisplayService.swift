/// The VM-scoped display service consumed by the virtio-gpu 2D device.
///
/// Image, scanout and cursor identifiers are host-local handles owned by the
/// service. They never appear on the virtio wire. All methods are synchronous
/// and are called on the machine lane; false means definite failure before a
/// partial host-visible transition.
public protocol VirtioDisplayService: AnyObject {
  /// Create a 32-bit-per-pixel image of one virtio pixel format. Zero is not
  /// a valid image handle and means allocation failure; nonzero handles are
  /// distinct among live images.
  func displayAllocateImage(format: UInt64, width: UInt64, height: UInt64) -> UInt64
  func displayDestroyImage(_ image: UInt64) -> Bool

  /// Replace one rectangle with tightly packed rows in the image's pixel
  /// format. `pixels.count` is exactly `width * height * 4`; the adapter has
  /// already gathered the complete update, so a false answer may leave no
  /// partial rectangle behind.
  func displayUpdateImage(_ image: UInt64, rect: PixelRect, pixels: [UInt8]) -> Bool
  func displayFlushImage(_ image: UInt64, rect: PixelRect) -> Bool
  func displaySetScanout(_ surface: UInt64, image: UInt64, rect: PixelRect) -> Bool
  func displayUpdateCursor(
    _ surface: UInt64, image: UInt64, x: UInt64, y: UInt64, hotX: UInt64, hotY: UInt64
  ) -> Bool
  func displayMoveCursor(_ surface: UInt64, x: UInt64, y: UInt64) -> Bool
}

/// Adapter implementing the guest-memory side of virtio-gpu backing storage.
///
/// The generic device model deliberately leaves host image ownership outside
/// itself. This adapter provides the reference composition for linear 2D
/// backing: attachment validates and retains the exact scatter list, transfer
/// gathers the complete row update before calling the display service, and a
/// memory failure therefore cannot produce a half-written host image.
public final class VirtioDisplayServiceHost: VirtioServiceHost, VirtioGPUHost {
  private let service: any VirtioDisplayService
  private var images: [UInt64: (width: UInt64, height: UInt64)] = [:]
  private var backing: [UInt64: [Segment]] = [:]
  private var nextBackingToken: UInt64 = 1

  public init(
    ram: GuestAperture, memory: any PinnedQueueMemory,
    operations: VirtioServiceOperations, service: any VirtioDisplayService
  ) {
    self.service = service
    super.init(ram: ram, memory: memory, operations: operations)
  }

  public func schedule(queue: Int) { operations.scheduleContinuation(queue) }

  public func allocateImage(format: UInt64, width: UInt64, height: UInt64) -> UInt64 {
    let image = service.displayAllocateImage(format: format, width: width, height: height)
    if image != 0 { images[image] = (width, height) }
    return image
  }

  public func destroyImage(_ image: UInt64) -> Bool {
    guard service.displayDestroyImage(image) else { return false }
    images.removeValue(forKey: image)
    return true
  }

  public func pinImageBacking(_ spans: [Segment]) -> UInt64 {
    guard !spans.isEmpty, spans.allSatisfy({ $0.length != 0 && !$0.writable }) else { return 0 }
    var total: UInt64 = 0
    for span in spans {
      guard span.length <= UInt64(Int.max), total <= UInt64(Int.max) - span.length else {
        return 0
      }
      total += span.length
      guard operations.validatePayload(span) else { return 0 }
    }
    var token = nextBackingToken
    while backing[token] != nil {
      token &+= 1
      if token == 0 { token = 1 }
    }
    nextBackingToken = token &+ 1
    if nextBackingToken == 0 { nextBackingToken = 1 }
    backing[token] = spans
    return token
  }

  public func unpinImageBacking(_ token: UInt64) {
    backing.removeValue(forKey: token)
  }

  /// Read `count` bytes starting at byte `offset` of a scatter list. The
  /// complete byte string is gathered before the display service is called;
  /// any hole or short read is failure with no image effect.
  private func gather(_ spans: [Segment], offset: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0 else { return nil }
    var result: [UInt8] = []
    result.reserveCapacity(count)
    var skip = offset
    var needed = count
    for span in spans where needed != 0 {
      if skip >= span.length {
        skip -= span.length
        continue
      }
      let available = span.length - skip
      let take = min(available, UInt64(needed))
      guard take <= UInt64(Int.max), span.address <= UInt64.max - skip else { return nil }
      let bytes = memory.read(span.address + skip, count: Int(take))
      guard bytes.count == Int(take) else { return nil }
      result.append(contentsOf: bytes)
      needed -= Int(take)
      skip = 0
    }
    return needed == 0 ? result : nil
  }

  public func transferToImage(_ image: UInt64, backing token: UInt64, offset: UInt64, rect: PixelRect)
    -> Bool
  {
    guard let dimensions = images[image], let spans = backing[token],
      rect.width != 0, rect.height != 0,
      rect.width <= UInt64(Int.max / 4), rect.height <= UInt64(Int.max)
    else { return false }
    let rowBytes = Int(rect.width) * 4
    guard rect.height <= UInt64(Int.max / rowBytes) else { return false }
    var rows: [UInt8] = []
    rows.reserveCapacity(rowBytes * Int(rect.height))
    var row: UInt64 = 0
    guard dimensions.width <= UInt64.max / 4 else { return false }
    let stride = dimensions.width * 4
    while row < rect.height {
      // The wire offset is already the backing byte offset of the
      // rectangle's first pixel. Following rows are one full resource stride
      // apart in guest backing; the tightly packed rectangle is what the
      // display service receives.
      guard row == 0 || stride <= UInt64.max / row else { return false }
      let rowOffset = row * stride
      guard rowOffset <= UInt64.max - offset else { return false }
      let byteOffset = offset + rowOffset
      guard let bytes = gather(spans, offset: byteOffset, count: rowBytes)
      else { return false }
      rows.append(contentsOf: bytes)
      row += 1
    }
    return service.displayUpdateImage(image, rect: rect, pixels: rows)
  }

  public func flushImage(_ image: UInt64, rect: PixelRect) -> Bool {
    service.displayFlushImage(image, rect: rect)
  }
  public func setScanout(_ surface: UInt64, image: UInt64, rect: PixelRect) -> Bool {
    service.displaySetScanout(surface, image: image, rect: rect)
  }
  public func updateCursor(
    _ surface: UInt64, image: UInt64, x: UInt64, y: UInt64, hotX: UInt64, hotY: UInt64
  ) -> Bool {
    service.displayUpdateCursor(
      surface, image: image, x: x, y: y, hotX: hotX, hotY: hotY)
  }
  public func moveCursor(_ surface: UInt64, x: UInt64, y: UInt64) -> Bool {
    service.displayMoveCursor(surface, x: x, y: y)
  }
}
