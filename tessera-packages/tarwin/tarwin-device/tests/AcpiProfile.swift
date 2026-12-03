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

/// Configuration space through the platform's ECAM accessors.
public struct ProfilePciAccess: PciEnumerationAccess {
  public let read: @convention(c) (UInt16, UInt16, UInt32) -> UInt32
  public let write: @convention(c) (UInt16, UInt16, UInt32, UInt32) -> Void
  public mutating func read32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32 {
    read(segment, requester, offset)
  }
  public mutating func write32(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32)
  {
    write(segment, requester, offset, value)
  }
}

/// Composes the machine's inventory from the namespace and every host
/// bridge in it, then stages it into the registry (section 19.1).
public func profileMachine(
  _ host: ProfileAcpiHost, _ table: ProfileAcpiTable, _ access: ProfilePciAccess,
  _ registry: inout HardwareRegistry,
  _ identity: @convention(c) (UnsafePointer<UInt8>, Int, UnsafeMutablePointer<UInt64>) -> Bool
) -> UInt64 {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(table) == nil else { return 0 }
  _ = acpi.initialize()
  let devices = acpi.devices()
  var hosts: [MachinePciHost] = []
  var routing: [UInt64: MachinePciRouting] = [:]
  var load = AcpiInterruptLoad()
  for device in devices where device.pciRoot != nil {
    guard let bridge = MachinePciHost(acpi: device, lastBus: 0xff) else { continue }
    hosts.append(bridge)
    if case .success(let table?) = acpi.interruptRouting(of: device.node, programming: &load) {
      routing[device.node.firmwareLocation] = MachinePciRouting(acpi: table)
    }
  }
  var access = access
  do {
    let inventory = try enumerateMachine(
      firmware: devices.map { MachineFirmwareDevice(acpi: $0) }, hosts: hosts, routing: routing,
      access: &access
    ) { path in
      var words: (UInt64, UInt64) = (0, 0)
      let derived = path.withUnsafeBufferPointer { bytes in
        withUnsafeMutablePointer(to: &words) { out in
          out.withMemoryRebound(to: UInt64.self, capacity: 2) {
            identity(bytes.baseAddress!, bytes.count, $0)
          }
        }
      }
      return derived ? StableDeviceID(high: words.0, low: words.1) : nil
    }
    let staged = inventory.devices.withUnsafeBufferPointer { snapshot in
      registry.stage(snapshot, replaced: UnsafeBufferPointer(start: nil, count: 0), reason: .orderly)
    }
    return staged ? UInt64(inventory.devices.count) : 0
  } catch {
    return 0
  }
}
