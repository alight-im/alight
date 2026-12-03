// The machine's PCI root bus for cases that drive a PCI device themselves:
// configuration access, and each function's memory registers. On the
// device-tree machines the bridge is the generic ECAM one of the tree and
// nothing ran before the image, so a function's registers are placed here, in
// the bridge's 32-bit memory window. On x64 configuration space is reached
// through the architecture's configuration ports and the firmware that
// started the image has placed every function already.

import _Volatile

/// One function of the root bus.
public struct GuestPciFunction {
  fileprivate let host: GuestPciHost
  public let device: UInt32

  public func read32(_ offset: UInt32) -> UInt32 { host.read32(device, offset & ~3) }
  public func read16(_ offset: UInt32) -> UInt32 { read32(offset) >> ((offset & 2) &* 8) & 0xffff }
  public func read8(_ offset: UInt32) -> UInt32 { read32(offset) >> ((offset & 3) &* 8) & 0xff }
  public func write32(_ offset: UInt32, _ value: UInt32) { host.write32(device, offset & ~3, value) }
  public func write16(_ offset: UInt32, _ value: UInt16) { host.write16(device, offset & ~1, value) }

  public var vendor: UInt32 { read16(0) }
  public var identifier: UInt32 { read16(2) }
  /// Base class, subclass and programming interface: `0x010802` is NVMe.
  public var classCode: UInt32 { read32(8) >> 8 }

  /// Offset of the first capability with `identifier` at or after `start`
  /// (zero: the head of the list), or nil.
  public func capability(_ identifier: UInt32, after start: UInt32 = 0) -> UInt32? {
    guard read16(6) & 0x10 != 0 else { return nil }
    var offset = start == 0 ? read8(0x34) & 0xfc : read8(start &+ 1) & 0xfc
    var bound = 0
    while offset >= 0x40, bound < 48 {
      if read8(offset) == identifier { return offset }
      offset = read8(offset &+ 1) & 0xfc
      bound &+= 1
    }
    return nil
  }

  /// Address of memory register range `index` (0 to 5), with the function's
  /// memory decoding and bus mastering on. A range nothing placed yet is
  /// placed in the bridge's window. Nil for an I/O range, a range that is
  /// not implemented, one the processor cannot reach, or a full window.
  public func memory(_ index: UInt32) -> UInt64? {
    guard index < 6 else { return nil }
    let register = 0x10 &+ index &* 4
    let low = read32(register)
    guard low & 1 == 0 else { return nil }
    let wide = low & 6 == 4
    guard !wide || index < 5 else { return nil }
    var address = UInt64(low & ~0xf)
    if wide { address |= UInt64(read32(register &+ 4)) << 32 }
    if address == 0 {
      let command = read16(4)
      write16(4, UInt16(command & ~3))
      write32(register, .max)
      var mask = UInt64(read32(register) & ~0xf)
      if wide {
        write32(register &+ 4, .max)
        mask |= UInt64(read32(register &+ 4)) << 32
      } else {
        mask |= 0xffff_ffff_0000_0000
      }
      guard mask != 0, mask != 0xffff_ffff_0000_0000 else {
        write32(register, low)
        return nil
      }
      let size = ~mask &+ 1
      guard let placed = host.place(size) else { return nil }
      address = placed
      write32(register, UInt32(truncatingIfNeeded: address))
      if wide { write32(register &+ 4, UInt32(truncatingIfNeeded: address >> 32)) }
    }
    guard address <= host.reachable else { return nil }
    write16(4, UInt16(read16(4) | 6))
    return address
  }
}

extension GuestPciFunction {
  /// I/O register range `index` (0 to 5), with the function's port decoding
  /// on. On the device-tree machines a range nothing placed yet is placed in
  /// the bridge's port window. Nil for a memory range, a range that is not
  /// implemented, or a machine whose bridge has no port window left.
  public func ports(_ index: UInt32) -> GuestPciPorts? {
    guard index < 6 else { return nil }
    let register = 0x10 &+ index &* 4
    let low = read32(register)
    guard low & 1 == 1 else { return nil }
    var port = UInt64(low & ~3)
    if port == 0 {
      write16(4, UInt16(read16(4) & ~1))
      write32(register, .max)
      let mask = read32(register) & ~3
      guard mask != 0 else {
        write32(register, low)
        return nil
      }
      let size = UInt64(~mask &+ 1) & 0xffff
      guard let placed = host.placePorts(size) else {
        write32(register, low)
        return nil
      }
      port = placed
      write32(register, UInt32(truncatingIfNeeded: port))
    }
    guard let base = host.portAddress(port) else { return nil }
    write16(4, UInt16(read16(4) | 1))
    return GuestPciPorts(base: base)
  }
}

/// A function's I/O registers: ports on x64, the bridge's port window in
/// memory on the device-tree machines.
public struct GuestPciPorts {
  fileprivate let base: UInt64

  public func read8(_ offset: UInt32) -> UInt8 {
    #if arch(x86_64)
      return UInt8(truncatingIfNeeded: in8(UInt32(truncatingIfNeeded: base) &+ offset))
    #else
      return mmioRead8(UInt(base) &+ UInt(offset))
    #endif
  }

  public func write8(_ offset: UInt32, _ value: UInt8) {
    #if arch(x86_64)
      out8(UInt32(truncatingIfNeeded: base) &+ offset, UInt32(value))
    #else
      mmioWrite8(UInt(base) &+ UInt(offset), value)
    #endif
  }
}

nonisolated(unsafe) private var windowCursor: UInt64 = 0
nonisolated(unsafe) private var portCursor: UInt64 = 0

#if arch(x86_64)
  @_silgen_name("guest_out16") private func out16(_ port: UInt32, _ value: UInt32)
  @_silgen_name("guest_out32") private func out32(_ port: UInt32, _ value: UInt32)
  @_silgen_name("guest_in32") private func in32(_ port: UInt32) -> UInt32
  @_silgen_name("guest_in8") private func in8(_ port: UInt32) -> UInt32
  @_silgen_name("guest_out8") private func out8(_ port: UInt32, _ value: UInt32)
#endif

public struct GuestPciHost {
  #if arch(x86_64)
    /// The entry stub maps the first 4 GiB.
    fileprivate let reachable: UInt64 = 0xffff_ffff

    private func select(_ device: UInt32, _ offset: UInt32) {
      out32(0xcf8, 0x8000_0000 | device << 11 | (offset & 0xfc))
    }
    fileprivate func read32(_ device: UInt32, _ offset: UInt32) -> UInt32 {
      select(device, offset)
      return in32(0xcfc)
    }
    fileprivate func write32(_ device: UInt32, _ offset: UInt32, _ value: UInt32) {
      select(device, offset)
      out32(0xcfc, value)
    }
    fileprivate func write16(_ device: UInt32, _ offset: UInt32, _ value: UInt16) {
      select(device, offset)
      out16(0xcfc &+ (offset & 2), UInt32(value))
    }
    /// Firmware placed every range; one it left out stays out.
    fileprivate func place(_ size: UInt64) -> UInt64? { nil }
    fileprivate func placePorts(_ size: UInt64) -> UInt64? { nil }
    fileprivate func portAddress(_ port: UInt64) -> UInt64? { port <= 0xffff ? port : nil }

    fileprivate init?() {}
  #else
    private let configuration: UInt64
    private let windowBase: UInt64
    private let windowLength: UInt64
    fileprivate let reachable: UInt64 = .max

    private func address(_ device: UInt32, _ offset: UInt32) -> UInt {
      UInt(configuration &+ UInt64(device << 15 | offset))
    }
    fileprivate func read32(_ device: UInt32, _ offset: UInt32) -> UInt32 {
      mmioRead32(address(device, offset))
    }
    fileprivate func write32(_ device: UInt32, _ offset: UInt32, _ value: UInt32) {
      mmioWrite32(address(device, offset), value)
    }
    fileprivate func write16(_ device: UInt32, _ offset: UInt32, _ value: UInt16) {
      mmioWrite16(address(device, offset), value)
    }
    /// The next free naturally aligned `size` bytes of the window. The first
    /// megabyte is left to the cases that place their devices there.
    fileprivate func place(_ size: UInt64) -> UInt64? {
      guard size != 0, size & (size &- 1) == 0, size <= windowLength else { return nil }
      if windowCursor < windowBase &+ 0x10_0000 { windowCursor = windowBase &+ 0x10_0000 }
      let step = size < 4096 ? 4096 : size
      let start = (windowCursor &+ step &- 1) & ~(step &- 1)
      guard start >= windowBase, start &- windowBase <= windowLength &- size else { return nil }
      windowCursor = start &+ size
      return start
    }

    /// The next free naturally aligned `size` ports of the port window. The
    /// first 4,096 ports are left alone: legacy devices decode them.
    fileprivate func placePorts(_ size: UInt64) -> UInt64? {
      guard let window = guestTreePciPorts(), size != 0, size & (size &- 1) == 0 else {
        return nil
      }
      if portCursor < window.bus &+ 0x1000 { portCursor = window.bus &+ 0x1000 }
      let start = (portCursor &+ size &- 1) & ~(size &- 1)
      guard start &- window.bus <= window.length, size <= window.length &- (start &- window.bus)
      else { return nil }
      portCursor = start &+ size
      return start
    }
    fileprivate func portAddress(_ port: UInt64) -> UInt64? {
      guard let window = guestTreePciPorts(), port >= window.bus,
        port &- window.bus < window.length
      else { return nil }
      return window.processor &+ (port &- window.bus)
    }

    fileprivate init?() {
      guard let host = guestTreePciHost() else { return nil }
      // The bridge's configuration space starts at its first bus, the root.
      configuration = host.configuration
      windowBase = host.base
      windowLength = host.length
    }
  #endif

  /// The function 0 of each device on the root bus that answers, in device
  /// order: `visit` returns true to stop at one, which is then returned.
  public func first(where visit: (GuestPciFunction) -> Bool) -> GuestPciFunction? {
    var device: UInt32 = 0
    while device < 32 {
      let function = GuestPciFunction(host: self, device: device)
      let vendor = function.vendor
      if vendor != 0xffff, vendor != 0, visit(function) { return function }
      device &+= 1
    }
    return nil
  }
}

/// The machine's PCI root bus, or nil when the machine describes none.
public func guestPciHost() -> GuestPciHost? { GuestPciHost() }

/// Waits at least `microseconds` by the Boot clock, without sleeping.
/// The Boot clock is running (`guestLowPowerPrepare`).
public func guestStall(microseconds: UInt64) {
  let end = guestBootNanoseconds() &+ microseconds &* 1000
  while guestBootNanoseconds() < end {}
}

public func guestRegisterRead16(_ address: UInt64) -> UInt16 {
  VolatileMappedRegister<UInt16>(unsafeBitPattern: UInt(address)).load()
}
