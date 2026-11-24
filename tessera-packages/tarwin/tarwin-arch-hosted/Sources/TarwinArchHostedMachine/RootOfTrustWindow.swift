import KCore

/// The six register operations a kernel's FIFO transport performs on the
/// root of trust, in the member shapes of tarwin-boot's `TPMFIFORegisters`,
/// so that `TPMFIFO<HostedTPMWindow>` is the transport a kernel runs, over
/// the hosted chip, and with it a `TpmPort`. Each call is one register
/// access: `access` and its store a byte at 0x00, `status` four bytes and
/// its store one at 0x18, the data FIFO a byte at 0x24.
///
/// A window made over a device mapping reaches the chip as kernel code
/// does, through device memory; once the mapping is gone every load reads
/// all ones and every store is lost, which is what the transport takes for
/// an absent device. The window does not serialize: one command at a time
/// is the caller's to arrange, as with the registers themselves.
public struct HostedTPMWindow: Sendable {
  private enum Path: Sendable {
    case bus(HostedTPM)
    case mapped(HostedMachine, base: UInt64)
  }
  private let path: Path

  /// The chip's registers as its bus reaches them, for firmware-time code
  /// that runs before the kernel has mapped anything.
  public init(_ tpm: HostedTPM) { path = .bus(tpm) }

  /// The registers behind a device mapping of the chip. Nil when the
  /// mapping does not cover the register window.
  public init?(machine: HostedMachine, mapping: HostedDeviceMapping) {
    guard mapping.byteCount >= HostedTPM.registerBytes else { return nil }
    path = .mapped(machine, base: mapping.base)
  }

  private func load(_ offset: UInt64, _ width: Int) -> UInt64 {
    switch path {
    case .bus(let tpm): return tpm.load(offset: offset, width: width)
    case .mapped(let machine, let base):
      return machine.mmioLoad(base + offset, width: width) ?? (width == 4 ? 0xffff_ffff : 0xff)
    }
  }

  private func store(_ offset: UInt64, _ value: UInt8) {
    switch path {
    case .bus(let tpm): tpm.store(offset: offset, width: 1, value: UInt64(value))
    case .mapped(let machine, let base): _ = machine.mmioStore(UInt64(value), to: base + offset, width: 1)
    }
  }

  public mutating func access() -> UInt8 { UInt8(truncatingIfNeeded: load(0x00, 1)) }
  public mutating func setAccess(_ value: UInt8) { store(0x00, value) }
  public mutating func status() -> UInt32 { UInt32(truncatingIfNeeded: load(0x18, 4)) }
  public mutating func setStatus(_ value: UInt8) { store(0x18, value) }
  public mutating func receive() -> UInt8 { UInt8(truncatingIfNeeded: load(0x24, 1)) }
  public mutating func send(_ value: UInt8) { store(0x24, value) }
}
