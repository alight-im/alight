import KCore

// The firmware framebuffer (Tarwin.md sections 4.2 and 6.6, Appendix A.1):
// the linear pixel aperture the firmware leaves displayed when it hands
// over, which the boot information block describes and which the early
// console of a debug image and the boot splash draw into. It is memory
// behind the display, mapped like any device (write-combining, as a
// frame-buffer aperture is), with no registers: the firmware chose the
// mode before the kernel ran and the kernel cannot change it. The test is
// the viewer: it reads what the display shows.

/// How a 32-bit pixel holds its colour, numbered as the firmware's
/// graphics output protocol numbers its linear formats, which is what the
/// boot information block's `format` carries.
public enum HostedPixelFormat: UInt32, Equatable, Sendable {
  /// Red in the lowest byte, then green, then blue; the top byte unused.
  case redGreenBlue = 0
  /// Blue in the lowest byte, then green, then red; the top byte unused.
  case blueGreenRed = 1
}

/// A colour as the display shows it.
public struct HostedPixel: Equatable, Sendable {
  public var red: UInt8
  public var green: UInt8
  public var blue: UInt8

  public init(red: UInt8, green: UInt8, blue: UInt8) {
    self.red = red
    self.green = green
    self.blue = blue
  }

  public static let black = HostedPixel(red: 0, green: 0, blue: 0)
}

/// The mode the firmware set. `stride` counts the pixels from one row's
/// start to the next and may exceed `width`: the pixels past the width are
/// memory the display never shows.
public struct HostedFramebufferMode: Equatable, Sendable {
  public let width: UInt32
  public let height: UInt32
  public let stride: UInt32
  public let format: HostedPixelFormat

  /// Nil for an empty display, a stride shorter than a row, or an aperture
  /// larger than `HostedFramebuffer.maximumBytes`.
  public init?(
    width: UInt32, height: UInt32, stride: UInt32? = nil,
    format: HostedPixelFormat = .blueGreenRed
  ) {
    let stride = stride ?? width
    guard width > 0, height > 0, stride >= width,
      UInt64(stride) * UInt64(height) <= UInt64(HostedFramebuffer.maximumBytes / 4)
    else { return nil }
    self.width = width
    self.height = height
    self.stride = stride
    self.format = format
  }

  /// Bytes of the aperture: every row whole, padding included.
  public var byteCount: UInt64 { UInt64(stride) * UInt64(height) * 4 }

  /// The 32-bit value a store of `pixel` is in this mode.
  public func encode(_ pixel: HostedPixel) -> UInt32 {
    switch format {
    case .redGreenBlue:
      return UInt32(pixel.red) | UInt32(pixel.green) << 8 | UInt32(pixel.blue) << 16
    case .blueGreenRed:
      return UInt32(pixel.blue) | UInt32(pixel.green) << 8 | UInt32(pixel.red) << 16
    }
  }

  /// The colour the display shows for a stored value; the top byte shows
  /// nothing.
  public func decode(_ value: UInt32) -> HostedPixel {
    let low = UInt8(truncatingIfNeeded: value)
    let middle = UInt8(truncatingIfNeeded: value >> 8)
    let high = UInt8(truncatingIfNeeded: value >> 16)
    switch format {
    case .redGreenBlue: return HostedPixel(red: low, green: middle, blue: high)
    case .blueGreenRed: return HostedPixel(red: high, green: middle, blue: low)
    }
  }
}

/// The framebuffer fields of the boot information block (Appendix A.1,
/// offset 56), in its order and widths.
public struct HostedFramebufferDescription: Equatable, Sendable {
  public let base: UInt64
  public let width: UInt32
  public let height: UInt32
  public let stride: UInt32
  public let format: UInt32

  /// What the block carries on a platform with nothing displayed.
  public static let none = HostedFramebufferDescription(
    base: 0, width: 0, height: 0, stride: 0, format: 0)
}

/// A rectangle of displayed pixels.
public struct HostedDisplayArea: Equatable, Sendable {
  public var x: UInt32
  public var y: UInt32
  public var width: UInt32
  public var height: UInt32

  public init(x: UInt32, y: UInt32, width: UInt32, height: UInt32) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

/// The firmware framebuffer of a platform.
///
/// The aperture is plain memory, as on hardware: stores from several CPUs
/// land in whatever order they are made, and whoever draws serializes its
/// own drawing. It belongs to the platform, not to one machine: what is on
/// the display stays there through a soft reboot, where no firmware runs,
/// and a reset has the firmware set the mode again, which blanks it.
///
/// The firmware's mode lasts until a display driver programs the
/// controller (`takeDisplay`). From then on the aperture is still memory
/// but the display no longer shows it and the platform no longer describes
/// it, until a reset.
public final class HostedFramebuffer: HostedDeviceRegisters, @unchecked Sendable {
  /// The largest aperture a platform has.
  public static var maximumBytes: Int { 1 << 28 }
  /// The unit a physical base is a multiple of (the boot information
  /// block's alignment).
  public static var baseAlignment: UInt64 { 4096 }

  public let mode: HostedFramebufferMode
  /// Where the aperture is in physical memory.
  public let physicalBase: UInt64
  /// Base of the host allocation, including the trailing guard page.
  private let allocation: UnsafeMutableRawPointer
  /// Base of the exact aperture. It ends at the allocation's page boundary,
  /// with one inaccessible page immediately after it, so a direct kernel
  /// mapping cannot write beyond the aperture without faulting.
  private let memory: UnsafeMutableRawPointer
  private let mappedBytes: Int
  private let byteCount: Int
  private let displayed = KernelAtomicUInt32(1)
  private let modeSets = KernelAtomicUInt32(1)

  /// Nil when the base is zero (which the boot information block reads as
  /// no framebuffer), not aligned, the aperture would run past the
  /// address space, or the host has no memory for it.
  public init?(mode: HostedFramebufferMode, physicalBase: UInt64) {
    guard physicalBase != 0, physicalBase % Self.baseAlignment == 0,
      !physicalBase.addingReportingOverflow(mode.byteCount - 1).overflow
    else { return nil }
    let page = hostPageBytes()
    let bytes = Int(mode.byteCount)
    let rounded = (bytes + page - 1) / page * page
    guard let allocation = hostAllocatePages(bytes: rounded + page) else { return nil }
    guard hostProtectNone(allocation + rounded, bytes: page) else {
      hostReleasePages(allocation, bytes: rounded + page)
      return nil
    }
    self.mode = mode
    self.physicalBase = physicalBase
    self.allocation = allocation
    memory = allocation + (rounded - bytes)
    mappedBytes = rounded + page
    byteCount = bytes
  }

  deinit { hostReleasePages(allocation, bytes: mappedBytes) }

  /// Bytes of the aperture, which is what a mapping of it covers.
  public var apertureBytes: UInt64 { UInt64(byteCount) }

  // MARK: The aperture, as the kernel reaches it

  /// One load from the aperture. An access past its end, which only a
  /// mapping longer than the aperture can make, reads all ones.
  public func load(offset: UInt64, width: Int) -> UInt64 {
    guard offset < UInt64(byteCount), UInt64(byteCount) - offset >= UInt64(width) else {
      return .max
    }
    let at = memory + Int(offset)
    switch width {
    case 1: return UInt64(at.load(as: UInt8.self))
    case 2: return UInt64(UInt16(littleEndian: at.loadUnaligned(as: UInt16.self)))
    case 4: return UInt64(UInt32(littleEndian: at.loadUnaligned(as: UInt32.self)))
    default: return UInt64(littleEndian: at.loadUnaligned(as: UInt64.self))
    }
  }

  /// One store to the aperture. A store past its end is lost.
  public func store(offset: UInt64, width: Int, value: UInt64) {
    guard offset < UInt64(byteCount), UInt64(byteCount) - offset >= UInt64(width) else { return }
    let at = memory + Int(offset)
    switch width {
    case 1: at.storeBytes(of: UInt8(truncatingIfNeeded: value), as: UInt8.self)
    case 2: at.storeBytes(of: UInt16(truncatingIfNeeded: value).littleEndian, as: UInt16.self)
    case 4: at.storeBytes(of: UInt32(truncatingIfNeeded: value).littleEndian, as: UInt32.self)
    default: at.storeBytes(of: value.littleEndian, as: UInt64.self)
    }
  }

  /// The aperture offset of a displayed pixel; nil outside the display.
  public func offset(x: UInt32, y: UInt32) -> UInt64? {
    guard x < mode.width, y < mode.height else { return nil }
    return (UInt64(y) * UInt64(mode.stride) + UInt64(x)) * 4
  }

  /// The aperture as host memory. This is only for the machine's kernel
  /// framebuffer mapping object, which keeps both this framebuffer and the
  /// accounting mapping alive for exactly as long as the pointer can be used.
  func directMemory() -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: memory, count: byteCount)
  }

  // MARK: The platform

  /// True while the display shows the aperture in the firmware's mode.
  public var isDisplayed: Bool { displayed.loadSeqCst() != 0 }

  /// What the boot information block says of the framebuffer: the
  /// aperture while the firmware's mode stands, nothing once a display
  /// driver has taken the display.
  public var bootDescription: HostedFramebufferDescription {
    guard isDisplayed else { return .none }
    return HostedFramebufferDescription(
      base: physicalBase, width: mode.width, height: mode.height, stride: mode.stride,
      format: mode.format.rawValue)
  }

  /// A display driver programs the controller: the firmware's mode is
  /// over. True for the call that ended it.
  @discardableResult
  public func takeDisplay() -> Bool {
    displayed.compareExchangeSeqCst(expected: 1, desired: 0).exchanged
  }

  /// How often the firmware has set the mode: once when the platform
  /// powered on and once for every reset since.
  public var modeSetCount: UInt32 { modeSets.loadSeqCst() }

  /// The firmware runs again after a reset: it sets the mode, which
  /// blanks the display and puts the aperture back on it.
  func platformReset() {
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
    displayed.storeSeqCst(1)
    _ = modeSets.wrappingAddRelease(1)
  }

  // MARK: The viewer

  /// What the display shows at a pixel. Nil outside the display, and once
  /// the display no longer shows the aperture.
  public func pixel(x: UInt32, y: UInt32) -> HostedPixel? {
    guard isDisplayed, let offset = offset(x: x, y: y) else { return nil }
    return mode.decode(stored(at: offset))
  }

  /// How many pixels of an area show something other than `colour`. Nil
  /// when the area is empty or not wholly on the display, and once the
  /// display no longer shows the aperture. Reads the area, nothing else.
  public func countPixels(in area: HostedDisplayArea, otherThan colour: HostedPixel) -> Int? {
    guard isDisplayed, area.width > 0, area.height > 0, area.x < mode.width,
      area.y < mode.height, area.width <= mode.width - area.x,
      area.height <= mode.height - area.y
    else { return nil }
    let wanted = mode.encode(colour)
    var count = 0
    for y in area.y..<(area.y + area.height) {
      var offset = (UInt64(y) * UInt64(mode.stride) + UInt64(area.x)) * 4
      for _ in 0..<area.width {
        if stored(at: offset) & 0x00FF_FFFF != wanted { count += 1 }
        offset += 4
      }
    }
    return count
  }

  /// The whole display.
  public var displayArea: HostedDisplayArea {
    HostedDisplayArea(x: 0, y: 0, width: mode.width, height: mode.height)
  }

  private func stored(at offset: UInt64) -> UInt32 {
    UInt32(littleEndian: (memory + Int(offset)).loadUnaligned(as: UInt32.self))
  }
}

/// The kernel's direct pixel mapping of the firmware framebuffer.
///
/// `HostedDeviceMapping` is the machine's explicit MMIO access surface and
/// models write-combining batching. A kernel, however, executes ordinary
/// memory stores through its mapping rather than issuing one machine-call
/// per pixel. This object is the hosted form of that direct mapping: it
/// retains the framebuffer, consumes one ordinary device-mapping slot for
/// capacity and teardown accounting, and exposes the exact aperture bytes to
/// a kernel-mode graphics writer. Immediate visibility is a valid
/// write-combining execution because hardware may drain its combining
/// buffers at any time. The aperture ends at an inaccessible host page, so
/// a store beyond the description faults instead of becoming silent memory
/// corruption.
public final class HostedFramebufferPixelMapping: @unchecked Sendable {
  /// The machine whose device-mapping slot this object holds.
  private let machine: HostedMachine
  /// The machine's mapping-accounting handle. Its MMIO surface is private
  /// to the machine; direct stores are the kernel-facing half.
  private let mapping: HostedDeviceMapping
  /// The framebuffer whose memory backs the mapping.
  private let framebuffer: HostedFramebuffer
  /// The physical base named by the boot information block.
  public let physicalBase: UInt64
  /// The firmware mode of the aperture.
  public let mode: HostedFramebufferMode
  /// Exactly the aperture's bytes, row padding included.
  public let bytes: UnsafeMutableRawBufferPointer

  fileprivate init?(machine: HostedMachine) {
    guard let framebuffer = machine.resetDomain.framebuffer, framebuffer.isDisplayed,
      let mapping = machine.mapFramebuffer()
    else { return nil }
    self.machine = machine
    self.mapping = mapping
    self.framebuffer = framebuffer
    physicalBase = framebuffer.physicalBase
    mode = framebuffer.mode
    bytes = framebuffer.directMemory()
  }

  deinit {
    _ = machine.unmapDeviceMemory(mapping)
  }

  /// The memory-ordering barrier a kernel would execute before handing the
  /// display over or relying on another observer seeing the pixels. Direct
  /// stores are already aperture memory in the hosted execution; invoking
  /// the machine barrier keeps this the same ordered operation at the port
  /// boundary and drains any MMIO write-combining state the caller also used.
  public func orderingBarrier() {
    machine.mmioOrder()
  }
}

extension HostedResetDomain {
  /// Gives the platform a display the firmware has set a mode on. Nil
  /// when it already has one or the aperture is not one a platform can
  /// have. A platform never given one is headless: its boot information
  /// block describes no framebuffer.
  public func installFramebuffer(
    mode: HostedFramebufferMode, physicalBase: UInt64 = 0x8000_0000
  ) -> HostedFramebuffer? {
    withState { domain in
      guard domain.framebufferSlot == nil,
        let framebuffer = HostedFramebuffer(mode: mode, physicalBase: physicalBase)
      else { return nil }
      domain.framebufferSlot = framebuffer
      return framebuffer
    }
  }

  /// The platform's firmware framebuffer, when it has a display.
  public var framebuffer: HostedFramebuffer? { withState { $0.framebufferSlot } }

  /// The framebuffer fields the boot information block of the next kernel
  /// entry carries.
  public var framebufferDescription: HostedFramebufferDescription {
    framebuffer?.bootDescription ?? .none
  }
}

extension HostedMachine {
  /// Maps the platform's firmware framebuffer into kernel address space,
  /// write-combining and whole, for the early console and the boot
  /// splash. Stores reach the display at `mmioOrder`, at a load from the
  /// mapping, when the mapping's buffer fills or when it is unmapped. Nil
  /// on a headless platform, once a display driver has taken the display,
  /// and when every device mapping is in use.
  public func mapFramebuffer() -> HostedDeviceMapping? {
    guard let framebuffer = resetDomain.framebuffer, framebuffer.isDisplayed else { return nil }
    return mapDeviceMemory(
      framebuffer, byteCount: framebuffer.apertureBytes, attribute: .writeCombining)
  }

  /// Maps the firmware framebuffer for direct kernel pixel stores. Nil under
  /// the same display and mapping-capacity conditions as `mapFramebuffer`.
  /// Destroying the result unmaps the aperture's device-memory slot.
  public func mapFramebufferAperture() -> HostedFramebufferPixelMapping? {
    HostedFramebufferPixelMapping(machine: self)
  }
}
