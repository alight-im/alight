import KCore
import Tarboot

/// Physical memory as the payload sees it with the MMU off: addresses are
/// pointers. A `PhysicalBytes` is read-only evidence over one extent.
struct PhysicalBytes: ByteSource {
  let base: UInt64
  let count: UInt64

  func byteCount() -> UInt64 { count }
  func byteAt(_ offset: UInt64) -> UInt8 {
    UnsafeRawPointer(bitPattern: UInt(base + offset)).unsafelyUnwrapped
      .load(as: UInt8.self)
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

/// The diagnostic console: an Arm PL011 the boot chain already configured.
/// A device without one boots silently; section 35's B-codes still decide
/// the outcome, they just have nowhere to be printed.
struct Console {
  let base: UInt64?

  func put(_ byte: UInt8) {
    guard let base else { return }
    var spins = 0
    while mmioRead32(base + 0x18) & (1 << 5) != 0, spins < 1_000_000 { spins += 1 }
    mmioWrite32(base, UInt32(byte))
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
