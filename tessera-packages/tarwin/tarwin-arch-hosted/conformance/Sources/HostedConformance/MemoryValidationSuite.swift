import TarwinArchHostedMachine
import TarwinArchHostedMM

// Supplemental hosted memory evidence. The memory cases already execute
// tarwin-mm's production algorithms; this case proves the architecture edge
// beneath them is linked: a user translation cached on two hosted CPUs is
// removed through the production `TranslationInvalidator` shape, completion
// is machine-cache evidence, and the exact range does not disturb its
// neighbour. The `hosted.` key keeps the result out of native acceptance.

private func memoryValidationVerdict(_ holds: Bool) -> String {
  holds ? "completed-passed" : "completed-failed"
}

private func hostedUserByte(_ unit: HostedTranslationUnit, _ address: UInt64) -> UInt8? {
  var byte: UInt8 = 0
  return withUnsafeMutableBytes(of: &byte) { unit.copyIn(from: address, to: $0) } ? byte : nil
}

private struct HostedTranslationInvalidationObservation {
  var cachedOnBothCPUs = false
  var exactInvalidationCompleted = false
  var neighbourTranslationPreserved = false
}

/// Cache two real host-backed user pages on both CPUs, remove the first
/// translation and complete the exact invalidation through
/// `HostedUserInvalidator`. The assertions inspect what later CPU accesses
/// can reach, never the port's internal constants.
private func hostedTranslationInvalidationSequence(
  _ context: HostedCaseContext
) -> HostedTranslationInvalidationObservation? {
  let machine = context.machine
  guard machine.cpuCount == 2,
    let unit = HostedTranslationUnit(machine: machine, identifierBits: 16, broadcast: true)
  else { return nil }
  let pageBytes = unit.pageBytes
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 2 * pageBytes, alignment: pageBytes)
  defer { memory.deallocate() }
  memory.initializeMemory(as: UInt8.self, repeating: 1, count: pageBytes)
  (memory + pageBytes).initializeMemory(as: UInt8.self, repeating: 2, count: pageBytes)

  let user: UInt64 = 0x4000_0000
  let page = UInt64(pageBytes)
  let table = unit.makeTable()
  guard table.map(user, host: memory, pageCount: 1, access: .read),
    table.map(user + page, host: memory + pageBytes, pageCount: 1, access: .read)
  else { return nil }

  var observed = HostedTranslationInvalidationObservation()
  var cacheHolds = true
  for cpu in 0..<machine.cpuCount {
    guard let cached = context.onCPU(cpu, {
      unit.install(table, identifier: 7)
        && hostedUserByte(unit, user) == 1
        && hostedUserByte(unit, user + page) == 2
    }), cached else {
      cacheHolds = false
      break
    }
  }
  observed.cachedOnBothCPUs = cacheHolds
  guard cacheHolds, let removed = table.unmap(user, pageCount: 1), removed == 1,
    unit.staleTranslationCount == machine.cpuCount,
    var invalidator = HostedUserInvalidator(unit: unit, identifier: 7)
  else { return observed }

  invalidator.invalidate(base: user, size: page, tables: false)
  observed.exactInvalidationCompleted = invalidator.intact && unit.staleTranslationCount == 0

  var accessHolds = true
  for cpu in 0..<machine.cpuCount {
    guard let evidence = context.onCPU(cpu, {
      let before = unit.translationCacheCounts
      let removedFaults = hostedUserByte(unit, user) == nil
      let neighbourReadable = hostedUserByte(unit, user + page) == 2
      let after = unit.translationCacheCounts
      return (
        removedFaults, neighbourReadable,
        after.hits - before.hits, after.misses - before.misses
      )
    }) else {
      accessHolds = false
      break
    }
    // The withdrawn page costs a walk and answers as unmapped. The neighbour
    // answers from the translation already cached on this CPU: exactly one
    // hit, rather than a second walk that would merely reload it.
    guard evidence.0 && evidence.1 && evidence.2 == 1 && evidence.3 == 1 else {
      accessHolds = false
      break
    }
  }
  observed.neighbourTranslationPreserved = accessHolds
  if let neighbourRemoved = table.unmap(user + page, pageCount: 1), neighbourRemoved == 1 {
    invalidator.invalidate(base: user + page, size: page, tables: false)
  }
  return observed
}

func makeHostedTranslationInvalidationCase() -> HostedCase {
  HostedCase(
    key: "hosted.memory.translation-invalidation", suite: HostedSuiteName.memory,
    title: "production exact translation invalidation across hosted CPUs",
    cpuCount: 2
  ) { context in
    guard let observed = hostedTranslationInvalidationSequence(context) else {
      return .notVerified("the hosted translation topology could not be constructed")
    }
    let rows = [
      "translation-invalidation\tpages-cached-on-both-cpus\t"
        + memoryValidationVerdict(observed.cachedOnBothCPUs),
      "translation-invalidation\texact-range-completion\t"
        + memoryValidationVerdict(observed.exactInvalidationCompleted),
      "translation-invalidation\tneighbour-preservation\t"
        + memoryValidationVerdict(observed.neighbourTranslationPreserved),
    ]
    let holds = observed.cachedOnBothCPUs && observed.exactInvalidationCompleted
      && observed.neighbourTranslationPreserved && context.machine.frameFaultCount == 0
    let row = "memory-behavior\ttranslation-invalidation-production-chain\t"
      + memoryValidationVerdict(holds)
    return holds
      ? .passed(
        "production invalidation completed exactly across the hosted CPU caches",
        rows: rows + [row])
      : .failed(
        "the hosted translation invalidation chain did not hold", rows: rows + [row])
  }
}

private struct HostedSharedAddressingObservation {
  var publishedRealAccess = false
  var exactWritePermissionRefused = false
  var staleCacheSurvivedUntilRevocation = false
  var revocationReachedDeviceCache = false
  var requestAuthenticationHeld = false
  var retiredRequestInvalidated = false
  var unbindRemovedAccess = false
}

/// Drive tarwin-mm's binding table through `HostedSharedVirtualAddressing`
/// and prove the consequences in the hosted IOMMU rather than in metadata:
/// bytes cross the bound PASID, a write the table does not permit becomes a
/// PRI request carrying the exact process/epoch identity, cached translations
/// survive until the production revocation invalidates both ATC layers, and
/// a request queued across unbind can never authenticate again.
private func hostedSharedVirtualAddressingSequence(
  _ context: HostedCaseContext
) -> HostedSharedAddressingObservation? {
  let machine = context.machine
  guard let unit = HostedIOMMU(
    addressBits: 48, domainCapacity: 2, translationCacheEntries: 16,
    machine: machine, faultLine: 8, pageRequestLine: 9),
    let translations = HostedTranslationUnit(machine: machine),
    let port = HostedSharedVirtualAddressing(
      unit: unit, bindingCapacity: 4, processCapacity: 2),
    let domain = unit.createDomain()
  else { return nil }
  let device: UInt64 = 0x20
  let pasid: UInt32 = 7
  let process: UInt64 = 77
  guard unit.attach(device: device, to: domain, translationCache: true),
    port.enableDevice(device, pasidBits: 8, outstandingPageRequests: 2)
  else { return nil }
  let table = translations.makeTable()
  guard port.registerProcess(process, table: table),
    let handle = port.bind(device: device, pasid: pasid, process: process)
  else { return nil }

  let page = UInt64(unit.pageBytes)
  let base = UInt64(1) << 32
  let memory = UnsafeMutableRawPointer.allocate(
    byteCount: 2 * unit.pageBytes, alignment: unit.pageBytes)
  defer { memory.deallocate() }
  memory.initializeMemory(as: UInt8.self, repeating: 0x5A, count: 2 * unit.pageBytes)
  guard table.map(base, host: memory, pageCount: 1, access: [.read, .write]),
    table.map(base + page, host: memory + unit.pageBytes, pageCount: 1, access: [.read])
  else { return nil }

  var observed = HostedSharedAddressingObservation()
  let readBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 1)
  defer { readBuffer.deallocate() }
  readBuffer.initializeMemory(as: UInt8.self, repeating: 0)
  let read = unit.deviceRead(device: device, pasid: pasid, address: base + 2, into: readBuffer)
  var written: [UInt8] = [0xA1, 0xB2, 0xC3, 0xD4]
  let write = written.withUnsafeBytes {
    unit.deviceWrite(device: device, pasid: pasid, address: base + 16, from: $0)
  }
  observed.publishedRealAccess = read.end == .complete && write.end == .complete
    && readBuffer[0] == 0x5A && memory.load(fromByteOffset: 16, as: UInt8.self) == 0xA1
    && memory.load(fromByteOffset: 19, as: UInt8.self) == 0xD4

  // The second page is read-only. A device store may not widen the process
  // permission: hardware raises a request and the converted request carries
  // the exact production binding identity and nonzero page-table epoch.
  let store: [UInt8] = [0xEE]
  let denied = store.withUnsafeBytes {
    unit.deviceWrite(device: device, pasid: pasid, address: base + page, from: $0)
  }
  if case .pageRequested(_) = denied.end, let converted = port.takePageRequest() {
    observed.exactWritePermissionRefused = memory.load(
      fromByteOffset: unit.pageBytes, as: UInt8.self) == 0x5A
    observed.requestAuthenticationHeld = converted.request.device == device
      && converted.request.pasid == pasid && converted.request.process == process
      && converted.request.write && converted.request.pageTableEpoch != 0
    _ = port.answer(converted, .invalid)
    _ = unit.takePageResponse(device: device)
  }

  // A cached translation remains usable after the table edit until the
  // memory owner's invalidation reaches both the unit and the device ATC.
  _ = unit.deviceRead(device: device, pasid: pasid, address: base, into: readBuffer)
  guard table.unmap(base, pageCount: 1) == 1 else { return observed }
  let stale = unit.deviceRead(device: device, pasid: pasid, address: base, into: readBuffer)
  observed.staleCacheSurvivedUntilRevocation = stale.end == .complete
  guard port.invalidateProcess(process, address: base, pageCount: 1) == true else {
    return observed
  }
  let revoked = unit.deviceRead(device: device, pasid: pasid, address: base, into: readBuffer)
  if case .pageRequested(_) = revoked.end {
    observed.revocationReachedDeviceCache = true
    if let converted = port.takePageRequest() {
      _ = port.answer(converted, .invalid)
      _ = unit.takePageResponse(device: device)
    }
  }

  // Queue one more request, retire its binding before servicing, and prove
  // it is answered invalid rather than becoming valid under a later rebind.
  let absent = unit.deviceRead(
    device: device, pasid: pasid, address: base + 2 * page, into: readBuffer)
  if case .pageRequested(_) = absent.end {
    guard port.unbind(handle) else { return observed }
    if port.takePageRequest() == nil, port.staleRequestCount == 1,
      unit.takePageResponse(device: device)?.response == .invalid
    {
      observed.retiredRequestInvalidated = true
    }
  } else {
    _ = port.unbind(handle)
  }
  let after = unit.deviceRead(device: device, pasid: pasid, address: base + 2 * page, into: readBuffer)
  observed.unbindRemovedAccess = after.end == .blocked
  while unit.takeFault() != nil {}
  return observed
}

func makeHostedSharedVirtualAddressingCase() -> HostedCase {
  HostedCase(
    key: "hosted.memory.shared-virtual-addressing", suite: HostedSuiteName.memory,
    title: "production shared-addressing bindings over hosted PASID DMA",
    cpuCount: 1
  ) { context in
    guard let observed = hostedSharedVirtualAddressingSequence(context) else {
      return .notVerified("the hosted shared-addressing topology could not be constructed")
    }
    let rows = [
      "shared-addressing\treal-device-access\t" + memoryValidationVerdict(observed.publishedRealAccess),
      "shared-addressing\twrite-permission-exactness\t"
        + memoryValidationVerdict(observed.exactWritePermissionRefused),
      "shared-addressing\trequest-authentication\t"
        + memoryValidationVerdict(observed.requestAuthenticationHeld),
      "shared-addressing\tcache-survives-until-revocation\t"
        + memoryValidationVerdict(observed.staleCacheSurvivedUntilRevocation),
      "shared-addressing\trevocation-reaches-device-cache\t"
        + memoryValidationVerdict(observed.revocationReachedDeviceCache),
      "shared-addressing\tretired-request-invalid\t"
        + memoryValidationVerdict(observed.retiredRequestInvalidated),
      "shared-addressing\tunbind-removes-access\t"
        + memoryValidationVerdict(observed.unbindRemovedAccess),
    ]
    let holds = observed.publishedRealAccess && observed.exactWritePermissionRefused
      && observed.requestAuthenticationHeld && observed.staleCacheSurvivedUntilRevocation
      && observed.revocationReachedDeviceCache && observed.retiredRequestInvalidated
      && observed.unbindRemovedAccess && context.machine.frameFaultCount == 0
    let row = "memory-behavior\tshared-addressing-production-chain\t"
      + memoryValidationVerdict(holds)
    return holds
      ? .passed(
        "production shared-addressing bindings, PRI identity, revocation and unbind held over real hosted DMA",
        rows: rows + [row])
      : .failed(
        "the hosted shared-virtual-addressing chain did not hold", rows: rows + [row])
  }
}
