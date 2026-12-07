import KCore
import TarwinArchHostedBoot
import TarwinArchHostedMachine
import TarwinBoot

// Supplemental hosted runtime-services evidence. UEFI runtime services are
// part of sections 4.2, 5.2 and 6.6 rather than a section 34.1 catalog row
// of their own, so the key remains `hosted.`-prefixed. The important
// boundary is the complete production chain: immutable TBIB and memory-map
// admission, checksum-covered table admission, ownership binding of every
// callable entry to runtime-code memory, tarwin-boot's serialized caller and
// only then the hosted machine's firmware transition.

private struct HostedRuntimeByteSource: ByteSource {
  let bytes: UnsafeRawBufferPointer

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private final class HostedRuntimeTableMemory {
  let buffer: UnsafeMutableRawBufferPointer

  init(byteCount: Int) {
    buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 16)
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
  }

  deinit { buffer.deallocate() }
}

private struct HostedRuntimeHandoff {
  var block: [UInt8]
  var map: [UInt8]
  var blockAddress: UInt64
  var mapAddress: UInt64
  var runtimeEntryBase: UInt64
}

private func hostedRuntimeHandoff(runtimeCodeKind: UInt32 = 2) -> HostedRuntimeHandoff {
  let runtimeEntryBase = HostedRuntimeServicesConfiguration().runtimeRegions[0].physicalBase
  let regions = [
    PhysicalRegion(base: 0x1000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x10000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x12000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x20000, length: 0x1000, kind: 7, attributes: 0),
    PhysicalRegion(base: 0x40000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x50000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: runtimeEntryBase, length: 0x1000, kind: runtimeCodeKind, attributes: 0),
  ]
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = 0x12000
  info.mapCount = UInt64(regions.count)
  info.deviceTree = 0x50000
  info.uefiTable = 0x1000
  info.bootSet = 0x20000
  info.bootSetSize = 0x800
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x40000
  info.slot = 1
  info.security = 2
  info.entropy0 = 0x9e37_79b9_7f4a_7c15
  var map: [UInt8] = []
  for region in regions {
    for offset in 0..<32 { map.append(regionByte(region, offset: UInt64(offset))) }
  }
  return HostedRuntimeHandoff(
    block: (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) },
    map: map, blockAddress: 0x10000, mapAddress: 0x12000,
    runtimeEntryBase: runtimeEntryBase)
}

private func admitHostedRuntimeHandoff(
  _ fixture: HostedRuntimeHandoff, into composition: inout EarlyBootComposition
) -> Bool {
  let history = [TarwinTrainVersion.current]
  return fixture.block.withUnsafeBytes { block in
    fixture.map.withUnsafeBytes { map in
      history.withUnsafeBufferPointer { trains in
        if case .success = composition.admitHandoff(
          block: block, at: fixture.blockAddress,
          map: map, at: fixture.mapAddress,
          currentTrain: .current, trainHistory: trains)
        { return true }
        return false
      }
    }
  }
}

private enum HostedRuntimeAdmission {
  case admitted
  case ownershipRefused
  case otherRefusal
}

private func admitHostedRuntimeServices(
  fixture: HostedRuntimeHandoff, tableMemory: HostedRuntimeTableMemory,
  composition: inout EarlyBootComposition
) -> HostedRuntimeAdmission {
  guard admitHostedRuntimeHandoff(fixture, into: &composition) else { return .otherRefusal }
  let source = HostedRuntimeByteSource(bytes: UnsafeRawBufferPointer(tableMemory.buffer))
  return fixture.map.withUnsafeBytes { map in
    switch composition.admitUEFIRuntimeServices(source, map: map, at: fixture.mapAddress) {
    case .failure(.runtimeServicesOwnership(_)):
      return .ownershipRefused
    case .failure:
      return .otherRefusal
    case .success:
      return .admitted
    }
  }
}

private func writeHostedRuntimeTime(
  _ time: HostedFirmwareTime, into storage: inout [UInt8]
) {
  for index in storage.indices { storage[index] = 0 }
  storage[0] = UInt8(truncatingIfNeeded: time.year)
  storage[1] = UInt8(truncatingIfNeeded: time.year >> 8)
  storage[2] = time.month
  storage[3] = time.day
  storage[4] = time.hour
  storage[5] = time.minute
  storage[6] = time.second
}

private func readHostedRuntimeTimeYear(_ storage: [UInt8]) -> UInt16 {
  UInt16(storage[0]) | UInt16(storage[1]) << 8
}

private struct HostedRuntimeObservation {
  var ownershipAdmission = false
  var productionClockRoundTrip = false
  var monotonicCountAdvances = false
  var forbiddenServicePreflight = false
  var wrongOwnershipRefused = false
}

private func hostedRuntimeServicesSequence(
  _ context: HostedCaseContext
) -> HostedRuntimeObservation? {
  let machine = context.machine
  guard machine.resetDomain.installRuntimeServices(
    HostedRuntimeServicesConfiguration(nonVolatileWriteMicroseconds: 0)) != nil,
    let invoker = HostedRuntimeServiceInvoker(machine: machine)
  else { return nil }

  let fixture = hostedRuntimeHandoff()
  let tableBytes = 0x1000 + hostedUEFITableWindowBytes
  let tables = HostedRuntimeTableMemory(byteCount: tableBytes)
  guard publishHostedUEFITables(
    into: tables.buffer, systemTableOffset: 0x1000, entryBase: fixture.runtimeEntryBase) != nil
  else { return nil }

  var composition = EarlyBootComposition()
  var observed = HostedRuntimeObservation()
  guard admitHostedRuntimeHandoff(fixture, into: &composition) else { return observed }
  let source = HostedRuntimeByteSource(bytes: UnsafeRawBufferPointer(tables.buffer))
  fixture.map.withUnsafeBytes { map in
    guard case .success(let caller) = composition.admitUEFIRuntimeServices(
      source, map: map, at: fixture.mapAddress)
    else { return }
    observed.ownershipAdmission = true
    guard let roundTrip = context.onCPU(0, {
      var unsetStatus = UEFIStatus.success
      var writeStatus = UEFIStatus.unsupported
      var readStatus = UEFIStatus.unsupported
      var firstCount: UInt32 = 0
      var secondCount: UInt32 = 0
      var monotonicStatuses = false
      var forbiddenBeforeFirmware = false
      var timeStorage = [UInt8](repeating: 0, count: 16)
      timeStorage.withUnsafeMutableBytes { time in
        guard let timeAddress = time.baseAddress.map({ UInt64(UInt(bitPattern: $0)) }) else {
          return
        }
        if case .success(let status) = caller.getTime(
          time: timeAddress, invoke: invoker.invoke)
        { unsetStatus = status }
        writeHostedRuntimeTime(
          HostedFirmwareTime(year: 2026, month: 3, day: 9, hour: 14, minute: 30, second: 45),
          into: &timeStorage)
        if case .success(let status) = caller.setTime(
          time: timeAddress, invoke: invoker.invoke)
        { writeStatus = status }
        if case .success(let status) = caller.getTime(
          time: timeAddress, invoke: invoker.invoke)
        { readStatus = status }
      }
      var counterStorage = [UInt8](repeating: 0, count: 4)
      counterStorage.withUnsafeMutableBytes { count in
        guard let countAddress = count.baseAddress.map({ UInt64(UInt(bitPattern: $0)) }) else {
          return
        }
        let first = caller.getNextHighMonotonicCount(count: countAddress, invoke: invoker.invoke)
        firstCount = count.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
        let second = caller.getNextHighMonotonicCount(count: countAddress, invoke: invoker.invoke)
        secondCount = count.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
        if case .success(let firstStatus) = first, case .success(let secondStatus) = second {
          monotonicStatuses = firstStatus == .success && secondStatus == .success
        }
      }
      if case .failure(.forbiddenService(.setVirtualAddressMap)) = caller.setVirtualAddressMap(
        memoryMapSize: 0, descriptorSize: 0, descriptorVersion: 0, virtualMap: 0,
        invoke: invoker.invoke)
      { forbiddenBeforeFirmware = true }
      return (
        unset: unsetStatus == .deviceError,
        roundTrip: writeStatus == .success && readStatus == .success
          && readHostedRuntimeTimeYear(timeStorage) == 2026,
        monotonic: monotonicStatuses && secondCount == firstCount &+ 1,
        forbidden: forbiddenBeforeFirmware
      )
    })
    else { return }
    observed.productionClockRoundTrip = roundTrip.unset && roundTrip.roundTrip
    observed.monotonicCountAdvances = roundTrip.monotonic
    observed.forbiddenServicePreflight = roundTrip.forbidden
  }
  guard observed.ownershipAdmission else { return observed }

  // Ownership is not a nicety of this fixture. Re-running the same valid
  // checksummed table against a map whose entry window is merely reserved
  // memory must refuse before the caller artifact exists.
  let wrongFixture = hostedRuntimeHandoff(runtimeCodeKind: 1)
  var wrongComposition = EarlyBootComposition()
  let negative = admitHostedRuntimeServices(
    fixture: wrongFixture, tableMemory: tables, composition: &wrongComposition)
  observed.wrongOwnershipRefused = negative == .ownershipRefused
  return observed
}

func makeHostedRuntimeServicesCase() -> HostedCase {
  HostedCase(
    key: "hosted.boot.runtime-services", suite: HostedSuiteName.bootUpdate,
    title: "production UEFI runtime-service admission and invocation through hosted firmware"
  ) { context in
    guard let observed = hostedRuntimeServicesSequence(context) else {
      return .notVerified("the hosted runtime firmware topology could not be constructed")
    }
    let verdict = { $0 ? "completed-passed" : "completed-failed" }
    let rows = [
      "runtime-services\timmutability-ownership-admission\t" + verdict(observed.ownershipAdmission),
      "runtime-services\tproduction-clock-round-trip\t" + verdict(observed.productionClockRoundTrip),
      "runtime-services\tmonotonic-count-nonvolatile-advance\t" + verdict(observed.monotonicCountAdvances),
      "runtime-services\tforbidden-service-preflight\t" + verdict(observed.forbiddenServicePreflight),
      "runtime-services\tunowned-entry-refusal\t" + verdict(observed.wrongOwnershipRefused),
    ]
    let holds = observed.ownershipAdmission && observed.productionClockRoundTrip
      && observed.monotonicCountAdvances && observed.forbiddenServicePreflight
      && observed.wrongOwnershipRefused
    let row = "boot-behavior\truntime-services-production-chain\t" + verdict(holds)
    return holds
      ? .passed(
        "production runtime-service admission and invocation ran over hosted firmware ownership",
        rows: rows + [row])
      : .failed(
        "the hosted runtime-service chain violated ownership or invocation behavior",
        rows: rows + [row])
  }
}
