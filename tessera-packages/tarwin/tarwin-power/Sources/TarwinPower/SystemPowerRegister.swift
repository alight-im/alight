/// One validated little-endian 32-bit register write of a system-power
/// controller (Tarwin §26.1's platform power-off/restart primitive).
///
/// Firmware bindings such as devicetree `syscon-poweroff` and
/// `syscon-reboot` describe a byte offset inside an already mapped register
/// aperture, a value and an optional write mask. The composition owns the
/// aperture's base address and its synchronized little-endian register
/// accesses; this value owns only the exact write shape. Keeping the shape
/// validated here prevents a malformed firmware mask or an unaligned offset
/// from becoming a partial platform access on the point-of-no-return path.
public struct SystemPowerRegisterWrite: Equatable, Sendable {
  /// Byte offset of the register inside the aperture. It is aligned to the
  /// binding's 32-bit access size.
  public let offset: UInt32
  /// The bits firmware asks the write to set under `mask`.
  public let value: UInt32
  /// Bits the write may change. `UInt32.max` means a whole-register write;
  /// zero is never a useful power command and is rejected.
  public let mask: UInt32

  /// Nil when the offset is not 32-bit aligned, the mask is zero, or the
  /// value names bits outside the mask. Rejecting the last case keeps the
  /// row exact: firmware cannot silently rely on truncation semantics that
  /// the binding does not define.
  public init?(offset: UInt32, value: UInt32, mask: UInt32) {
    guard offset & 3 == 0, mask != 0, value & ~mask == 0 else { return nil }
    self.offset = offset
    self.value = value
    self.mask = mask
  }

  /// Perform the write through the composition's 32-bit little-endian
  /// register accesses. `read` and `write` take the register's absolute
  /// aperture address in the address space the composition uses. A masked
  /// write reads first and preserves bits outside `mask`; a whole-register
  /// write does not read at all. False means only that address arithmetic
  /// overflowed, before any access. The caller remains responsible for the
  /// synchronization, ordering and point-of-no-return interpretation of the
  /// platform register.
  @discardableResult
  public func write(
    at base: UInt64, read: (UInt64) -> UInt32, write: (UInt64, UInt32) -> Void
  ) -> Bool {
    let (address, overflow) = base.addingReportingOverflow(UInt64(offset))
    guard !overflow else { return false }
    var bits = value
    if mask != .max {
      bits = (read(address) & ~mask) | value
    }
    write(address, bits)
    return true
  }
}
