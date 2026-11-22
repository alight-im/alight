// Compile-only concrete specialization of the AML interpreter for the kernel
// profile. The interpreter is generic over its host, so its body is only
// lowered for Embedded Swift where a concrete host instantiates it; indirect
// platform hooks keep the optimizer from folding the evaluation away.
import KCore
import TarwinFirmware
import TarwinIO

public struct ProfileAcpiHost: AcpiHost {
  public let hook: @convention(c) (UInt32, UInt64, UInt64) -> UInt64
  public let fence: AcpiMemoryFence
  public mutating func regionRead(_ access: AcpiRegionAccess) -> UInt64? {
    guard access.space != AcpiRegionSpace.systemMemory
      || fence.permits(address: access.address, width: UInt64(access.width))
    else { return nil }
    return hook(UInt32(access.space), access.address, UInt64(access.width))
  }
  public mutating func regionWrite(_ access: AcpiRegionAccess, _ value: UInt64) -> Bool {
    guard access.space != AcpiRegionSpace.systemMemory
      || fence.permits(address: access.address, width: UInt64(access.width))
    else { return false }
    return hook(0x100 | UInt32(access.space), access.address, value) == 0
  }
  public mutating func stall(microseconds: UInt64) { _ = hook(0x200, microseconds, 0) }
  public mutating func sleep(milliseconds: UInt64) { _ = hook(0x201, milliseconds, 0) }
  public mutating func timer() -> UInt64 { hook(0x202, 0, 0) }
  public mutating func notify(_ node: AcpiNodeID, _ value: UInt64) {
    _ = hook(0x203, UInt64(UInt32(bitPattern: node.index)), value)
  }
  public mutating func supportsInterface(_ name: [UInt8]) -> Bool {
    hook(0x204, UInt64(name.count), 0) != 0
  }
  public mutating func globalLock(acquire: Bool) -> Bool { hook(0x205, acquire ? 1 : 0, 0) == 0 }
  public mutating func fatal(type: UInt8, code: UInt32, argument: UInt64) -> Bool {
    hook(0x206, UInt64(code), argument) != 0
  }
}

public struct ProfileAcpiTable: ByteSource {
  public let base: UnsafePointer<UInt8>
  public let count: UInt64
  public func byteCount() -> UInt64 { count }
  public func byteAt(_ offset: UInt64) -> UInt8 { base[Int(offset)] }
}

/// Loads a table, initializes and enumerates the namespace, then calls a
/// method of the first device as a firmware service.
public func profileAcpi(
  _ host: ProfileAcpiHost, _ table: ProfileAcpiTable, _ method: UnsafeBufferPointer<UInt8>,
  _ input: UnsafeBufferPointer<UInt64>
) -> UInt64 {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(table) == nil else { return 0 }
  var total = UInt64(acpi.initialize())
  let devices = acpi.devices()
  for device in devices {
    total &+= UInt64(device.memory.count) &+ UInt64(device.interrupts.count)
    total &+= UInt64(device.hardwareID?.count ?? 0)
  }
  guard let first = devices.first, let node = acpi.lookup(Array(method), from: first.node) else {
    return total
  }
  if case .success(.integer(let value)) = acpi.evaluate(node) { total &+= value }
  if case .completed(let words) = acpi.firmwareService(node, input) {
    total &+= UInt64(words.count)
  }
  return total
}
