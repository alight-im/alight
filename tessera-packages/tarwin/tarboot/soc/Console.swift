import KCore
import Tarboot
import TarwinBoot

/// Physical memory as the payload sees it with the MMU off: addresses are
/// pointers. A `PhysicalBytes` is read-only evidence over one extent.
struct PhysicalBytes: BootBulkByteSource {
  let base: UInt64
  let count: UInt64

  func byteCount() -> UInt64 { count }
  func byteAt(_ offset: UInt64) -> UInt8 {
    UnsafeRawPointer(bitPattern: UInt(base + offset)).unsafelyUnwrapped
      .load(as: UInt8.self)
  }

  /// Copy one exact extent of ordinary physical memory. The raw payload runs
  /// before paging, but its boot-set bytes are contiguous memory rather than
  /// a device register window, so a bounded raw-memory copy is the same bytes
  /// as the byte-source contract with less dispatch overhead.
  func copyBytes(at offset: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard count <= UInt64(Int.max), base <= UInt64(UInt.max),
      count <= UInt64(UInt.max) - base,
      offset <= count, UInt64(output.count) <= count - offset,
      output.count == 0 || output.baseAddress != nil
    else { return false }
    guard output.count != 0 else { return true }
    guard let source = UnsafeRawPointer(bitPattern: UInt(base + offset)) else { return false }
    output.baseAddress!.copyMemory(from: source, byteCount: output.count)
    return true
  }

  var raw: UnsafeRawBufferPointer {
    UnsafeRawBufferPointer(
      start: UnsafeRawPointer(bitPattern: UInt(base)), count: Int(count))
  }
}

// Device registers are read and written by machine code (Entry.S): each
// access is exactly one load or store of the stated width, which a compiler
// that sees an ordinary pointer is free to merge, widen or hoist.
@_silgen_name("tarboot_read32") func mmioRead32(_ address: UInt64) -> UInt32
@_silgen_name("tarboot_write32") func mmioWrite32(_ address: UInt64, _ value: UInt32)
@_silgen_name("tarboot_read8") func mmioRead8(_ address: UInt64) -> UInt8
@_silgen_name("tarboot_write8") func mmioWrite8(_ address: UInt64, _ value: UInt8)

/// Locality 0 of a TCG TIS FIFO interface behind a memory-mapped window.
struct TISWindow: TPMFIFORegisters {
  let base: UInt64
  mutating func access() -> UInt8 { mmioRead8(base) }
  mutating func setAccess(_ value: UInt8) { mmioWrite8(base, value) }
  mutating func status() -> UInt32 { mmioRead32(base + 0x18) }
  mutating func setStatus(_ value: UInt8) { mmioWrite8(base + 0x18, value) }
  mutating func receive() -> UInt8 { mmioRead8(base + 0x24) }
  mutating func send(_ value: UInt8) { mmioWrite8(base + 0x24, value) }
}

/// The diagnostic console: the serial port the boot chain already
/// configured, an Arm PL011 or a byte-wide 16550. A device without one boots
/// silently; section 35's B-codes still decide the outcome, they just have
/// nowhere to be printed.
struct Console {
  enum Port {
    case none
    case pl011(UInt64)
    case ns16550(UInt64)
    case ns16550io(UInt64)
  }
  let port: Port

  init(port: Port) {
    self.port = port
  }

  /// A PL011 at `base`, or no console.
  init(base: UInt64?) {
    port = base.map { .pl011($0) } ?? .none
  }

  /// The serial port a device tree names at its root.
  init(_ tree: PhysicalBytes) {
    if let window = socDeviceWindow(tree, compatible: "arm,pl011") {
      port = .pl011(window.base)
    } else if let window = socByteSerialWindow(tree) {
      port = .ns16550(window.base)
    } else {
      port = .none
    }
  }

  func put(_ byte: UInt8) {
    var spins = 0
    switch port {
    case .none: return
    case .pl011(let base):
      // Flag register: transmit FIFO full.
      while mmioRead32(base + 0x18) & (1 << 5) != 0, spins < 1_000_000 { spins += 1 }
      mmioWrite32(base, UInt32(byte))
    case .ns16550(let base):
      // Line status register: transmit holding register empty.
      while mmioRead8(base + 5) & (1 << 5) == 0, spins < 1_000_000 { spins += 1 }
      mmioWrite8(base, byte)
    case .ns16550io(let port):
      #if arch(x86_64)
        while portIn8(UInt32(port + 5)) & (1 << 5) == 0, spins < 1_000_000 { spins += 1 }
        portOut8(UInt32(port), UInt32(byte))
      #endif
    }
  }

  func line(_ text: StaticString) {
    for index in 0..<text.utf8CodeUnitCount { put(text.utf8Start[index]) }
    put(13)
    put(10)
  }

  func text(_ text: StaticString) {
    for index in 0..<text.utf8CodeUnitCount { put(text.utf8Start[index]) }
  }

  func hex(_ value: UInt64) {
    var shift = 60
    while shift >= 0 {
      let nibble = UInt8((value >> UInt64(shift)) & 15)
      put(nibble < 10 ? 48 + nibble : 87 + nibble)
      shift -= 4
    }
  }

  func diagnostic(_ diagnostic: BootDiagnostic) {
    withUnsafeTemporaryAllocation(of: UInt16.self, capacity: bootDiagnosticLineUnits) { units in
      guard let count = writeBootDiagnostic(diagnostic, into: units) else { return }
      for index in 0..<count where units[index] != 0 { put(UInt8(truncatingIfNeeded: units[index])) }
    }
  }
}
