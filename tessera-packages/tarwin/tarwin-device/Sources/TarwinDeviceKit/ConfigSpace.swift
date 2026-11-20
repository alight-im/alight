// PCIe configuration-space access wrapper (DeviceKit.md section 9.2). The
// kernel-mediated backend applies Tarwin.md section 19.2's security filter;
// this wrapper supplies exact width, alignment and extended-space bounds so a
// malformed request never reaches that filter in a normalized form.

public enum ConfigSpaceAccessWidth: UInt64, Equatable, Sendable {
  case byte = 1
  case word = 2
  case doubleWord = 4
}

/// Mediated PCIe configuration access for the caller's own slot. `offset` is
/// within the 4 KiB PCIe configuration space. Implementations return a
/// zero-extended value for reads and must expose the kernel's filtered-write
/// refusal unchanged rather than converting it into success.
public protocol ConfigSpaceBackend: Sendable {
  func read(
    offset: UInt16, width: ConfigSpaceAccessWidth
  ) -> Result<UInt32, DriverError>
  func write(
    offset: UInt16, width: ConfigSpaceAccessWidth, value: UInt32
  ) -> Result<Void, DriverError>
}

public struct ConfigSpace: Sendable {
  public static let byteCount: UInt64 = 4096
  private let backend: any ConfigSpaceBackend

  public init(backend: any ConfigSpaceBackend) {
    self.backend = backend
  }

  private func validate(
    _ offset: UInt16, _ width: ConfigSpaceAccessWidth
  ) -> Result<Void, DriverError> {
    let widthBytes = width.rawValue
    guard UInt64(offset) % widthBytes == 0,
      UInt64(offset) < Self.byteCount,
      widthBytes <= Self.byteCount - UInt64(offset)
    else { return .failure(.invalidRequest("unaligned or out-of-range configuration access")) }
    return .success(())
  }

  private func read(
    _ offset: UInt16, _ width: ConfigSpaceAccessWidth
  ) -> Result<UInt32, DriverError> {
    switch validate(offset, width) {
    case .failure(let error): return .failure(error)
    case .success: return backend.read(offset: offset, width: width)
    }
  }

  private func write(
    _ offset: UInt16, _ width: ConfigSpaceAccessWidth, _ value: UInt32
  ) -> Result<Void, DriverError> {
    switch validate(offset, width) {
    case .failure(let error): return .failure(error)
    case .success: return backend.write(offset: offset, width: width, value: value)
    }
  }

  public func read8(_ offset: UInt16) -> Result<UInt8, DriverError> {
    read(offset, .byte).map { UInt8($0) }
  }
  public func read16(_ offset: UInt16) -> Result<UInt16, DriverError> {
    read(offset, .word).map { UInt16($0) }
  }
  public func read32(_ offset: UInt16) -> Result<UInt32, DriverError> {
    read(offset, .doubleWord)
  }

  public func write8(_ offset: UInt16, _ value: UInt8) -> Result<Void, DriverError> {
    write(offset, .byte, UInt32(value))
  }
  public func write16(_ offset: UInt16, _ value: UInt16) -> Result<Void, DriverError> {
    write(offset, .word, UInt32(value))
  }
  public func write32(_ offset: UInt16, _ value: UInt32) -> Result<Void, DriverError> {
    write(offset, .doubleWord, value)
  }
}
