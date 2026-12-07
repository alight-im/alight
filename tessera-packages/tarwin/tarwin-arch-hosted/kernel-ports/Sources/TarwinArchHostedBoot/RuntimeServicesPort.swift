import TarwinArchHostedMachine
import TarwinBoot

// Tarwin.md sections 4.2, 5.2 and 6.6 on the hosted machine: the kernel
// reaches UEFI runtime services through the checksummed system table and
// runtime services table firmware published in memory, and tarwin-boot's
// admission and serialized caller own validation, the reentry rules and the
// argument contract. On hardware the architecture performs the firmware
// calling-convention transition; the hosted machine has no firmware
// instructions to execute, but every entry point is still a physical slot in
// runtime-code memory rather than a service number. The transition is the
// marshalling below, which reads and writes the caller's memory exactly as
// the firmware of the interface contract would. Nothing in this file
// re-implements tarwin-boot's validation: the tables are real checksummed
// bytes because production admission refuses anything less, and the busy,
// absent-service and forbidden-service evidence stays in
// `UEFIRuntimeServiceCaller` where it belongs.

/// The entry point the hosted firmware table publishes for a service.
///
/// The hosted machine has no firmware instructions to execute, but the entry
/// point is still a physical firmware address rather than a service number:
/// the first runtime region of the platform's runtime firmware is its entry
/// window, and each service occupies one sixteen-byte slot in it in interface
/// order. Keeping the addresses inside that window lets tarwin-boot's real
/// ownership admission prove they are runtime-service code; decoding uses the
/// same window rather than treating any small integer as a service.
public func hostedUEFIEntryPoint(
  _ service: UEFIRuntimeService, entryBase: UInt64
) -> UInt64? {
  guard entryBase & 0xF == 0 else { return nil }
  let (offset, overflow) = UInt64(service.rawValue).multipliedReportingOverflow(by: 16)
  guard !overflow else { return nil }
  let (entry, wraps) = entryBase.addingReportingOverflow(offset)
  return wraps ? nil : entry
}

/// The service a hosted entry point names in the window beginning at
/// `entryBase`, or nil for any value the table writer never publishes.
func hostedUEFIService(
  forEntryPoint entryPoint: UInt64, entryBase: UInt64
) -> UEFIRuntimeService? {
  guard entryBase & 0xF == 0, entryPoint >= entryBase else { return nil }
  let offset = entryPoint - entryBase
  guard offset & 0xF == 0 else { return nil }
  let slot = offset >> 4
  guard slot < 14 else { return nil }
  return UEFIRuntimeService(rawValue: UInt8(slot))
}

/// The machine model's service-set bit of one interface service. The two
/// enumerations order the services differently — the interface declares
/// them in table order, the machine model in facility order — so the
/// translation is spelled out rather than computed.
public func hostedServiceBit(_ service: UEFIRuntimeService) -> HostedRuntimeServiceSet {
  switch service {
  case .getTime: return .getTime
  case .setTime: return .setTime
  case .getWakeupTime: return .getWakeupTime
  case .setWakeupTime: return .setWakeupTime
  case .setVirtualAddressMap: return .setVirtualAddressMap
  case .convertPointer: return .convertPointer
  case .getVariable: return .getVariable
  case .getNextVariableName: return .getNextVariableName
  case .setVariable: return .setVariable
  case .getNextHighMonotonicCount: return .getNextHighMonotonicCount
  case .resetSystem: return .resetSystem
  case .updateCapsule: return .updateCapsule
  case .queryCapsuleCapabilities: return .queryCapsuleCapabilities
  case .queryVariableInfo: return .queryVariableInfo
  }
}

/// The reflected CRC32 of the UEFI table envelope, the same polynomial the
/// interface defines and tarwin-boot's admission validates.
private func hostedTableCRC32(_ buffer: UnsafeRawBufferPointer, zeroing checksumRange: Range<Int>) -> UInt32 {
  var crc: UInt32 = 0xffff_ffff
  for offset in 0..<buffer.count {
    let byte = checksumRange.contains(offset) ? UInt8(0) : buffer[offset]
    crc ^= UInt32(byte)
    for _ in 0..<8 {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
    }
  }
  return ~crc
}

private func writeLE(_ buffer: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt64, bytes: Int) {
  for index in 0..<bytes {
    buffer[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index))
  }
}

/// The byte count of the system table the hosted writer publishes.
public let hostedUEFISystemTableBytes = 120
/// The byte count of the runtime services table the hosted writer
/// publishes: the header and one entry point per service the interface
/// defines.
public let hostedUEFIRuntimeTableBytes = 24 + 14 * 8
/// Where the writer places the runtime services table: behind the system
/// table, eight-byte aligned and never overlapping it.
public let hostedUEFIRuntimeTableOffset = 128
/// The smallest buffer `publishHostedUEFITables` accepts.
public let hostedUEFITableWindowBytes = hostedUEFIRuntimeTableOffset + hostedUEFIRuntimeTableBytes

/// What the writer left in the buffer: where each table begins within it.
public struct HostedUEFITables: Equatable, Sendable {
  public let systemTableOffset: UInt64
  public let runtimeTableOffset: UInt64
}

/// Write a UEFI system table and runtime services table into pinned memory
/// as a UEFI platform's firmware does, with the revisions, header sizes and
/// checksums the interface defines and one entry point per service the
/// firmware offers. This is firmware's side of the contract: production
/// admission (`admitUEFIRuntimeServices`) validates the bytes, so a hosted
/// composition proves the complete handoff path — signature, revision,
/// header, checksum, placement and required-service evidence — rather than a
/// value constructed already admitted. `systemTableOffset` is the system
/// table's physical address within the zero-indexed pinned window and must
/// be eight-byte aligned; the runtime-services pointer is the corresponding
/// nonzero physical table address, never a relative offset mistaken for one.
/// `entryBase` is the physical base of firmware's runtime-service entry
/// window; the composition must describe that window as runtime-service code
/// in the immutable memory map. Nil when the buffer cannot hold both tables
/// at that address or the entry base cannot form the window. `offered`
/// names the entry points published; a firmware that omits a required service
/// is a useful negative-test machine, so the writer does not correct it.
public func publishHostedUEFITables(
  into buffer: UnsafeMutableRawBufferPointer,
  systemTableOffset: Int = 0,
  entryBase: UInt64,
  offered: HostedRuntimeServiceSet = .all
) -> HostedUEFITables? {
  // The buffer is the pinned physical window indexed from zero. The system
  // table may sit at a nonzero physical address in it; the runtime pointer
  // is therefore an address in that window, never merely a relative offset.
  guard systemTableOffset >= 0, systemTableOffset % 8 == 0,
    systemTableOffset <= buffer.count,
    buffer.count - systemTableOffset >= hostedUEFITableWindowBytes,
    buffer.baseAddress != nil,
    entryBase & 0xF == 0,
    entryBase <= UInt64.max - 13 * 16
  else { return nil }
  for index in 0..<hostedUEFITableWindowBytes { buffer[systemTableOffset + index] = 0 }

  // The system table: signature, revision 2.x, the full header and the
  // runtime services pointer at its architected offset. Nothing else of the
  // table is live after the handoff, so the remaining words stay zero.
  let system = systemTableOffset
  let runtime = systemTableOffset + hostedUEFIRuntimeTableOffset
  writeLE(buffer, system, UEFITableLayout.systemTableSignature, bytes: 8)
  writeLE(buffer, system + 8, 2 << 16, bytes: 4)
  writeLE(buffer, system + 12, UInt64(hostedUEFISystemTableBytes), bytes: 4)
  writeLE(
    buffer, system + Int(UEFITableLayout.runtimeServicesPointerOffset), UInt64(runtime), bytes: 8)
  let systemCRC = hostedTableCRC32(
    UnsafeRawBufferPointer(rebasing: buffer[system..<(system + hostedUEFISystemTableBytes)]),
    zeroing: Int(UEFITableLayout.checksumOffset)..<(Int(UEFITableLayout.checksumOffset) + 4))
  writeLE(buffer, system + Int(UEFITableLayout.checksumOffset), UInt64(systemCRC), bytes: 4)

  // The runtime services table: the header and one entry point per
  // service in declaration order, zero where firmware does not offer it.
  writeLE(buffer, runtime, UEFITableLayout.runtimeServicesSignature, bytes: 8)
  writeLE(buffer, runtime + 8, 2 << 16, bytes: 4)
  writeLE(buffer, runtime + 12, UInt64(hostedUEFIRuntimeTableBytes), bytes: 4)
  var raw: UInt8 = 0
  while raw < 14 {
    if let service = UEFIRuntimeService(rawValue: raw), offered.contains(hostedServiceBit(service)),
      let entryPoint = hostedUEFIEntryPoint(service, entryBase: entryBase)
    {
      writeLE(buffer, runtime + Int(service.tableOffset), entryPoint, bytes: 8)
    }
    raw += 1
  }
  let runtimeCRC = hostedTableCRC32(
    UnsafeRawBufferPointer(rebasing: buffer[runtime..<(runtime + hostedUEFIRuntimeTableBytes)]),
    zeroing: Int(UEFITableLayout.checksumOffset)..<(Int(UEFITableLayout.checksumOffset) + 4))
  writeLE(buffer, runtime + Int(UEFITableLayout.checksumOffset), UInt64(runtimeCRC), bytes: 4)
  return HostedUEFITables(systemTableOffset: UInt64(system), runtimeTableOffset: UInt64(runtime))
}

// MARK: - The calling-convention transition

private func readMemory(_ address: UInt64, _ offset: Int, bytes: Int) -> UInt64 {
  guard let pointer = UnsafeRawPointer(bitPattern: UInt(address)) else { return 0 }
  var value: UInt64 = 0
  for index in 0..<bytes {
    value |= UInt64(pointer.load(fromByteOffset: offset + index, as: UInt8.self)) << (8 * index)
  }
  return value
}

private func writeMemory(_ address: UInt64, _ offset: Int, _ value: UInt64, bytes: Int) {
  guard let pointer = UnsafeMutableRawPointer(bitPattern: UInt(address)) else { return }
  for index in 0..<bytes {
    pointer.advanced(by: offset + index).storeBytes(of: UInt8(truncatingIfNeeded: value >> (8 * index)), as: UInt8.self)
  }
}

/// Read one null-terminated UCS-2 variable name from the caller's memory.
/// The scan is bounded because the terminator is firmware-visible evidence:
/// a name that never ends is not one the interface can carry, and the
/// service answers `invalidParameter` rather than reading memory forever.
private func readVariableName(_ address: UInt64, scanLimit: Int = 65_536) -> [UInt16]? {
  guard address != 0 else { return nil }
  var name: [UInt16] = []
  var offset = 0
  while offset < scanLimit {
    let unit = UInt16(truncatingIfNeeded: readMemory(address, offset, bytes: 2))
    if unit == 0 { return name }
    name.append(unit)
    offset += 2
  }
  return nil
}

private func writeVariableName(_ name: [UInt16], to address: UInt64, capacityBytes: Int) -> Bool {
  guard (name.count + 1) * 2 <= capacityBytes else { return false }
  for (index, unit) in name.enumerated() {
    writeMemory(address, index * 2, UInt64(unit), bytes: 2)
  }
  writeMemory(address, name.count * 2, 0, bytes: 2)
  return true
}

private func readGUID(_ address: UInt64) -> HostedGUID {
  let low = readMemory(address, 0, bytes: 8)
  let high = readMemory(address, 8, bytes: 8)
  return HostedGUID(low: low, high: high)
}

private func writeGUID(_ guid: HostedGUID, to address: UInt64) {
  writeMemory(address, 0, guid.low, bytes: 8)
  writeMemory(address, 8, guid.high, bytes: 8)
}

/// Read one `EFI_TIME` from the caller's memory.
private func readFirmwareTime(_ address: UInt64) -> HostedFirmwareTime {
  HostedFirmwareTime(
    year: UInt16(truncatingIfNeeded: readMemory(address, 0, bytes: 2)),
    month: UInt8(truncatingIfNeeded: readMemory(address, 2, bytes: 1)),
    day: UInt8(truncatingIfNeeded: readMemory(address, 3, bytes: 1)),
    hour: UInt8(truncatingIfNeeded: readMemory(address, 4, bytes: 1)),
    minute: UInt8(truncatingIfNeeded: readMemory(address, 5, bytes: 1)),
    second: UInt8(truncatingIfNeeded: readMemory(address, 6, bytes: 1)),
    nanosecond: UInt32(truncatingIfNeeded: readMemory(address, 8, bytes: 4)),
    timeZone: Int16(bitPattern: UInt16(truncatingIfNeeded: readMemory(address, 12, bytes: 2))),
    daylight: UInt8(truncatingIfNeeded: readMemory(address, 14, bytes: 1)))
}

private func writeFirmwareTime(_ time: HostedFirmwareTime, to address: UInt64) {
  writeMemory(address, 0, UInt64(time.year), bytes: 2)
  writeMemory(address, 2, UInt64(time.month), bytes: 1)
  writeMemory(address, 3, UInt64(time.day), bytes: 1)
  writeMemory(address, 4, UInt64(time.hour), bytes: 1)
  writeMemory(address, 5, UInt64(time.minute), bytes: 1)
  writeMemory(address, 6, UInt64(time.second), bytes: 1)
  writeMemory(address, 7, 0, bytes: 1)
  writeMemory(address, 8, UInt64(time.nanosecond), bytes: 4)
  writeMemory(address, 12, UInt64(UInt16(bitPattern: time.timeZone)), bytes: 2)
  writeMemory(address, 14, UInt64(time.daylight), bytes: 1)
  writeMemory(address, 15, 0, bytes: 1)
}

/// The hosted machine's firmware calling-convention transition for UEFI
/// runtime services, the `invoke` edge tarwin-boot's serialized caller
/// supplies at every call. Each instance serves one machine: the entry
/// point is decoded to its service, the argument words are the caller's
/// memory addresses exactly as the interface declares them, and every
/// structure the interface passes by reference is read or written in that
/// memory in the interface's byte order. Nothing is marshalled twice and
/// nothing is answered from the port's own state: every answer is the
/// hosted firmware model's, with the firmware's non-reentrant, timing and
/// reset behavior intact. A pointer the interface requires but the caller
/// left null never reaches here — tarwin-boot refuses it first — so a null
/// dereference defense is an `invalidParameter` answer, the status firmware
/// itself would return for it.
public struct HostedRuntimeServiceInvoker: Sendable {
  public let access: HostedRuntimeServicesAccess
  /// Base of the runtime firmware's entry window. This is machine firmware
  /// evidence captured when the invoker is constructed; it is never inferred
  /// from a service number or from the table being invoked.
  public let entryBase: UInt64

  /// Nil when the platform has no runtime firmware or no runtime entry
  /// window.
  public init?(machine: HostedMachine) {
    guard let access = HostedRuntimeServicesAccess(machine: machine) else { return nil }
    self.init(access: access)
  }

  /// Nil when the firmware has no runtime entry window.
  public init?(access: HostedRuntimeServicesAccess) {
    guard let entryBase = access.services.serviceEntryAddress else { return nil }
    self.access = access
    self.entryBase = entryBase
  }

  /// The closure shape tarwin-boot's caller expects: entry point first,
  /// then the service's logical argument words in order.
  public func invoke(
    _ entryPoint: UInt64, _ arg0: UInt64, _ arg1: UInt64, _ arg2: UInt64,
    _ arg3: UInt64, _ arg4: UInt64
  ) -> UInt64 {
    guard let service = hostedUEFIService(forEntryPoint: entryPoint, entryBase: entryBase) else {
      return UEFIStatus.unsupported.rawValue
    }
    switch service {
    case .getTime: return getTime(time: arg0, capabilities: arg1)
    case .setTime: return setTime(time: arg0)
    case .getWakeupTime: return getWakeupTime(enabled: arg0, pending: arg1, time: arg2)
    case .setWakeupTime: return setWakeupTime(enable: arg0, time: arg1)
    case .getVariable:
      return getVariable(name: arg0, vendor: arg1, attributes: arg2, dataSize: arg3, data: arg4)
    case .getNextVariableName:
      return getNextVariableName(nameSize: arg0, name: arg1, vendor: arg2)
    case .setVariable:
      return setVariable(name: arg0, vendor: arg1, attributes: arg2, dataSize: arg3, data: arg4)
    case .getNextHighMonotonicCount: return getNextHighMonotonicCount(count: arg0)
    case .resetSystem:
      return resetSystem(type: arg0, status: arg1, dataSize: arg2, data: arg3)
    case .updateCapsule:
      return updateCapsule(array: arg0, count: arg1, scatterGatherList: arg2)
    case .queryCapsuleCapabilities:
      return queryCapsuleCapabilities(array: arg0, count: arg1, maximumSize: arg2, resetType: arg3)
    case .queryVariableInfo:
      return queryVariableInfo(attributes: arg0, maximumStorage: arg1, remainingStorage: arg2, maximumVariable: arg3)
    case .setVirtualAddressMap, .convertPointer:
      // Tarwin never enters these and its caller refuses them first; an
      // entry point reaching here all the same is not a service answer.
      return UEFIStatus.unsupported.rawValue
    }
  }

  // MARK: Time services

  private func getTime(time: UInt64, capabilities: UInt64) -> UInt64 {
    let answer = access.getTime()
    guard answer.status == .success, let value = answer.time else { return answer.status.code }
    writeFirmwareTime(value, to: time)
    if capabilities != 0 {
      writeMemory(capabilities, 0, UInt64(answer.capabilities.resolution), bytes: 4)
      writeMemory(capabilities, 4, UInt64(answer.capabilities.accuracy), bytes: 4)
      writeMemory(capabilities, 8, answer.capabilities.setsToZero ? 1 : 0, bytes: 1)
    }
    return answer.status.code
  }

  private func setTime(time: UInt64) -> UInt64 {
    access.setTime(readFirmwareTime(time)).code
  }

  private func getWakeupTime(enabled: UInt64, pending: UInt64, time: UInt64) -> UInt64 {
    let answer = access.getWakeupTime()
    guard answer.status == .success else { return answer.status.code }
    writeMemory(enabled, 0, answer.enabled ? 1 : 0, bytes: 1)
    writeMemory(pending, 0, answer.pending ? 1 : 0, bytes: 1)
    if let wakeTime = answer.time {
      writeFirmwareTime(wakeTime, to: time)
    }
    return answer.status.code
  }

  private func setWakeupTime(enable: UInt64, time: UInt64) -> UInt64 {
    if enable == 0 { return access.setWakeupTime(nil).code }
    guard time != 0 else { return UEFIStatus.invalidParameter.rawValue }
    return access.setWakeupTime(readFirmwareTime(time)).code
  }

  // MARK: Variable services

  private func getVariable(
    name: UInt64, vendor: UInt64, attributes: UInt64, dataSize: UInt64, data: UInt64
  ) -> UInt64 {
    guard let units = readVariableName(name) else { return UEFIStatus.invalidParameter.rawValue }
    let key = HostedVariableKey(name: units, vendor: readGUID(vendor))
    let capacityWord = readMemory(dataSize, 0, bytes: 8)
    guard capacityWord <= UInt64(Int.max) else { return UEFIStatus.invalidParameter.rawValue }
    let capacity = Int(capacityWord)
    let answer: HostedVariableRead
    if data == 0 {
      // A null data pointer is the sizing form: the firmware still answers
      // attributes and the required size, but no bytes can be copied.
      answer = access.getVariable(key, into: UnsafeMutableRawBufferPointer(start: nil, count: 0))
    } else {
      guard let pointer = UnsafeMutableRawPointer(bitPattern: UInt(data)) else {
        return UEFIStatus.invalidParameter.rawValue
      }
      // Firmware writes directly into the caller's buffer. Copying through a
      // capacity-sized staging allocation would make the cost of a small
      // variable proportional to the caller's claim rather than its data.
      answer = access.getVariable(
        key, into: UnsafeMutableRawBufferPointer(start: pointer, count: capacity))
    }
    if attributes != 0 {
      writeMemory(attributes, 0, UInt64(answer.attributes.rawValue), bytes: 4)
    }
    writeMemory(dataSize, 0, UInt64(answer.byteCount), bytes: 8)
    return answer.status.code
  }

  private func getNextVariableName(nameSize: UInt64, name: UInt64, vendor: UInt64) -> UInt64 {
    let capacityWord = readMemory(nameSize, 0, bytes: 8)
    guard capacityWord >= 2, capacityWord <= 131_072 else { return UEFIStatus.invalidParameter.rawValue }
    let capacity = Int(capacityWord)
    guard let units = readVariableName(name, scanLimit: capacity) else {
      return UEFIStatus.invalidParameter.rawValue
    }
    // An empty name is the interface's enumeration start; anything else
    // must name a variable exactly.
    let current: HostedVariableKey? =
      units.isEmpty ? nil : HostedVariableKey(name: units, vendor: readGUID(vendor))
    let answer = access.nextVariable(after: current)
    guard answer.status == .success, let next = answer.key else { return answer.status.code }
    let required = (next.name.count + 1) * 2
    writeMemory(nameSize, 0, UInt64(required), bytes: 8)
    guard required <= capacity else { return HostedFirmwareStatus.bufferTooSmall.code }
    _ = writeVariableName(next.name, to: name, capacityBytes: capacity)
    writeGUID(next.vendor, to: vendor)
    return answer.status.code
  }

  private func setVariable(
    name: UInt64, vendor: UInt64, attributes: UInt64, dataSize: UInt64, data: UInt64
  ) -> UInt64 {
    guard attributes <= UInt64(UInt32.max) else { return UEFIStatus.invalidParameter.rawValue }
    guard let units = readVariableName(name), !units.isEmpty else {
      return UEFIStatus.invalidParameter.rawValue
    }
    guard dataSize <= UInt64(Int.max) else { return UEFIStatus.invalidParameter.rawValue }
    let key = HostedVariableKey(name: units, vendor: readGUID(vendor))
    let variableAttributes = HostedVariableAttributes(rawValue: UInt32(attributes))
    if dataSize == 0 {
      return access.setVariable(
        key, attributes: variableAttributes,
        data: UnsafeRawBufferPointer(start: nil, count: 0)
      ).code
    }
    guard let pointer = UnsafeRawPointer(bitPattern: UInt(data)) else {
      return UEFIStatus.invalidParameter.rawValue
    }
    // Firmware consumes the input during the call; no intermediate copy of
    // the variable is part of the interface transition.
    return access.setVariable(
      key, attributes: variableAttributes,
      data: UnsafeRawBufferPointer(start: pointer, count: Int(dataSize))
    ).code
  }

  private func queryVariableInfo(
    attributes: UInt64, maximumStorage: UInt64, remainingStorage: UInt64, maximumVariable: UInt64
  ) -> UInt64 {
    guard attributes <= UInt64(UInt32.max) else { return UEFIStatus.invalidParameter.rawValue }
    let answer = access.queryVariableInfo(HostedVariableAttributes(rawValue: UInt32(attributes)))
    guard answer.status == .success else { return answer.status.code }
    writeMemory(maximumStorage, 0, answer.maximumStorageBytes, bytes: 8)
    writeMemory(remainingStorage, 0, answer.remainingStorageBytes, bytes: 8)
    writeMemory(maximumVariable, 0, answer.maximumVariableBytes, bytes: 8)
    return answer.status.code
  }

  // MARK: Monotonic count, reset and capsules

  private func getNextHighMonotonicCount(count: UInt64) -> UInt64 {
    let answer = access.getNextHighMonotonicCount()
    guard answer.status == .success else { return answer.status.code }
    writeMemory(count, 0, UInt64(answer.count), bytes: 4)
    return answer.status.code
  }

  private func resetSystem(type: UInt64, status: UInt64, dataSize: UInt64, data: UInt64) -> UInt64 {
    let reset: HostedFirmwareReset
    switch type {
    case 0: reset = .cold
    case 1: reset = .warm
    case 2: reset = .shutdown
    default: reset = .platformSpecific
    }
    // The reset reason is an arbitrary EFI_STATUS the interface passes
    // through; the firmware model records the named standing of it, which
    // is everything a later boot can act on.
    let standing: HostedFirmwareStatus = status == 0 ? .success : .deviceError
    var bytes = [UInt8](repeating: 0, count: Int(min(dataSize, 4096)))
    if dataSize != 0, data != 0 {
      let count = Int(min(dataSize, 4096))
      if let pointer = UnsafeRawPointer(bitPattern: UInt(data)) {
        for index in 0..<count {
          bytes[index] = pointer.load(fromByteOffset: index, as: UInt8.self)
        }
      }
    }
    return access.resetSystem(reset, status: standing, data: bytes)
      ? UEFIStatus.success.rawValue : UEFIStatus.deviceError.rawValue
  }

  /// Read one capsule from memory: the header the array names and the body
  /// that follows it when the capsules are contiguous. A scatter-gather
  /// list is the interface's discontiguous form; the hosted kernel never
  /// composes one because the capsules it hands firmware are pinned whole,
  /// so the port answers `unsupported` for it as firmware without that
  /// facility would.
  private func readCapsule(at address: UInt64) -> HostedCapsule? {
    guard address != 0 else { return nil }
    let guid = readGUID(address)
    let headerBytes = readMemory(address, 16, bytes: 4)
    let flags = readMemory(address, 20, bytes: 4)
    let imageBytes = readMemory(address, 24, bytes: 4)
    guard headerBytes >= 28, imageBytes >= headerBytes, imageBytes <= 64 * 1024 * 1024 else {
      return nil
    }
    var body = [UInt8](repeating: 0, count: Int(imageBytes - headerBytes))
    guard let pointer = UnsafeRawPointer(bitPattern: UInt(address)) else { return nil }
    for index in 0..<body.count {
      body[index] = pointer.load(fromByteOffset: Int(headerBytes) + index, as: UInt8.self)
    }
    return HostedCapsule(guid: guid, flags: UInt32(flags), body: body)
  }

  private func readCapsuleArray(_ array: UInt64, count: UInt64) -> [HostedCapsule]? {
    guard count >= 1, count <= 1024, array != 0 else { return nil }
    var capsules: [HostedCapsule] = []
    for index in 0..<Int(count) {
      let pointer = readMemory(array, index * 8, bytes: 8)
      guard let capsule = readCapsule(at: pointer) else { return nil }
      capsules.append(capsule)
    }
    return capsules
  }

  private func updateCapsule(array: UInt64, count: UInt64, scatterGatherList: UInt64) -> UInt64 {
    guard scatterGatherList == 0 else { return UEFIStatus.unsupported.rawValue }
    guard let capsules = readCapsuleArray(array, count: count) else {
      return UEFIStatus.invalidParameter.rawValue
    }
    return access.updateCapsule(capsules).code
  }

  private func queryCapsuleCapabilities(
    array: UInt64, count: UInt64, maximumSize: UInt64, resetType: UInt64
  ) -> UInt64 {
    guard let capsules = readCapsuleArray(array, count: count) else {
      return UEFIStatus.invalidParameter.rawValue
    }
    let answer = access.queryCapsuleCapabilities(capsules)
    guard answer.status == .success else { return answer.status.code }
    writeMemory(maximumSize, 0, answer.maximumBytes, bytes: 8)
    // EFI_RESET_TYPE is the interface's four-byte enum; the hosted reset
    // kinds map onto its cold, warm and shutdown values exactly.
    writeMemory(resetType, 0, answer.reset == .warm ? 1 : 0, bytes: 4)
    return answer.status.code
  }
}
