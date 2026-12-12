#if os(macOS)
import Darwin
#else
import TarwinTaskTransport
#endif
import TarwinArchHosted
import Testing
@testable import TarwinMMHosted

private enum TransportError: Error { case unavailable }

private final class TaskMappings: HostedTaskMappings {
  var commands: [HostedMapCommand] = []
  var protections: [(address: UInt64, size: UInt64, protection: HostedProtection)] = []
  var fail = false
  var failMapAt: UInt64?
  var failNextMapAt: UInt64?
  var snapshotCommand: ((UInt64, UInt64) throws -> HostedMemoryEntry)?

  func map(_ command: HostedMapCommand) throws {
    if command.address == failNextMapAt {
      failNextMapAt = nil
      throw TransportError.unavailable
    }
    if fail || command.address == failMapAt { throw TransportError.unavailable }
    commands.append(command)
  }

  func unmap(address: UInt64, size: UInt64) throws {
    if fail { throw TransportError.unavailable }
    commands.removeAll { (address..<(address + size)).contains($0.address) }
  }

  func protect(address: UInt64, size: UInt64, protection: HostedProtection) throws {
    if fail { throw TransportError.unavailable }
    protections.append((address, size, protection))
  }

  func snapshot(address: UInt64, size: UInt64) throws -> HostedMemoryEntry {
    guard let snapshotCommand else { throw HostedMemoryError.snapshotUnavailable }
    return try snapshotCommand(address, size)
  }
}

@Test func fileFaultCopiesOnlyAuthenticatedBytesAndCommitsAfterMap() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(8 * page), task: task)
  var reads: [UInt64] = []
  let backing = HostedFileBacking(size: page + 1) { offset, buffer in
    reads.append(offset)
    buffer.initializeMemory(as: UInt8.self, repeating: 0xff)
    return offset == page ? 1 : buffer.count
  }
  try space.reserveFile(address: page, size: 2 * page, backing: backing, offset: 0, protection: .read)
  #expect(try space.fault(address: 2 * page, access: .write) == .protection)
  #expect(try space.fault(address: 3 * page, access: .read) == .unmapped)
  #expect(reads.isEmpty)
  task.fail = true
  #expect(throws: TransportError.unavailable) {
    try space.fault(address: 2 * page, access: .read)
  }
  #expect(space.footprint == 0)
  task.fail = false
  #expect(try space.fault(address: 2 * page + 10, access: .read) == .mapped)
  #expect(reads == [page, page])
  #expect(space.footprint == page)
  let entry = try #require(task.commands.first?.entry)
  #expect(entry.protection == .read)
  let mapping = try entry.mapLocally(protection: .read)
  let pointer = try #require(UnsafeRawPointer(bitPattern: UInt(mapping.address)))
  #expect(pointer.load(as: UInt8.self) == 0xff)
  #expect(pointer.load(fromByteOffset: 1, as: UInt8.self) == 0)
  task.fail = true
  #expect(throws: TransportError.unavailable) { try space.unmap(address: page, size: 2 * page) }
  #expect(space.footprint == page)
  task.fail = false
  try space.unmap(address: page, size: 2 * page)
  #expect(space.footprint == 0)
}

@Test func sharedReadOnlyFileFaultsUseOneEntryPerPage() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(8 * page), task: task)
  var reads = 0
  let backing = HostedFileBacking(size: page) { _, buffer in
    reads += 1
    return buffer.count
  }
  try space.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: .read)
  try space.reserveFile(address: 2 * page, size: page, backing: backing, offset: 0, protection: .read)
  #expect(try space.fault(address: page, access: .read) == .mapped)
  #expect(try space.fault(address: 2 * page, access: .read) == .mapped)
  #expect(reads == 1)
  #expect(task.commands[0].entry === task.commands[1].entry)
  #expect(space.footprint == page)
}

@Test func writableFileWriteFirstFaultIsPrivateFromTheStart() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  var reads = 0
  let backing = HostedFileBacking(size: page) { _, buffer in
    reads += 1
    buffer.initializeMemory(as: UInt8.self, repeating: 19)
    return buffer.count
  }
  let rw: HostedProtection = [.read, .write]
  try space.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: rw)

  #expect(try space.fault(address: page, access: .write) == .mapped)
  #expect(reads == 1)
  let command = try #require(task.commands.first)
  #expect(command.protection == rw)
  #expect(space.footprint == page)

  // A first write never passes through the shared cache page, so the private
  // copy carries the pager bytes and a later read fault stays the same page.
  let writable = try command.entry.mapLocally(protection: rw)
  let pointer = try #require(UnsafeMutableRawPointer(bitPattern: UInt(writable.address)))
  #expect(pointer.load(as: UInt8.self) == 19)
  try [UInt8(55)].withUnsafeBytes { try writable.write($0) }
  #expect(try space.fault(address: page, access: .read) == .notPresentOnHost)
  #expect(task.commands.count == 1)
  #expect(reads == 1)
  #expect(pointer.load(as: UInt8.self) == 55)
}

@Test func readOnlyFileRegionNeverUpgradesForWrite() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  let backing = HostedFileBacking(size: page) { _, buffer in buffer.count }
  try space.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: .read)
  #expect(try space.fault(address: page, access: .read) == .mapped)
  #expect(try space.fault(address: page, access: .write) == .protection)
  #expect(task.commands.count == 1)
  #expect(task.commands.first?.protection == .read)
  #expect(space.footprint == page)
}

@Test func writableFileReadFaultSharesCacheAndWriteUpgradesToPrivateCopy() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(8 * page), task: task)
  var reads = 0
  let backing = HostedFileBacking(size: page) { _, buffer in
    reads += 1
    buffer.initializeMemory(as: UInt8.self, repeating: 31)
    return buffer.count
  }
  let rw: HostedProtection = [.read, .write]
  try space.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: rw)
  try space.reserveFile(address: 2 * page, size: page, backing: backing, offset: 0, protection: rw)

  #expect(try space.fault(address: page, access: .read) == .mapped)
  #expect(try space.fault(address: 2 * page, access: .read) == .mapped)
  #expect(reads == 1)
  #expect(task.commands.count == 2)
  #expect(task.commands[0].entry === task.commands[1].entry)
  #expect(task.commands[0].protection == .read)
  #expect(space.footprint == page)

  #expect(try space.fault(address: page, access: .write) == .mapped)
  #expect(reads == 1)
  #expect(task.commands.count == 2)
  let upgraded = try #require(task.commands.first { $0.address == page })
  #expect(upgraded.protection == rw)
  #expect(upgraded.entry !== task.commands.first { $0.address == 2 * page }?.entry)
  #expect(space.footprint == 2 * page)

  let writable = try upgraded.entry.mapLocally(protection: rw)
  let pointer = try #require(UnsafeMutableRawPointer(bitPattern: UInt(writable.address)))
  #expect(pointer.load(as: UInt8.self) == 31)
  try [UInt8(77)].withUnsafeBytes { try writable.write($0) }
  #expect(pointer.load(as: UInt8.self) == 77)
  #expect(try space.fault(address: page, access: .write) == .notPresentOnHost)
}

@Test func failedWriteUpgradeRestoresCleanFileMappingAndCanRetry() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  var reads = 0
  let backing = HostedFileBacking(size: page) { _, buffer in
    reads += 1
    return buffer.count
  }
  let rw: HostedProtection = [.read, .write]
  try space.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: rw)
  #expect(try space.fault(address: page, access: .read) == .mapped)
  let clean = try #require(task.commands.first)

  task.failNextMapAt = page
  #expect(throws: TransportError.unavailable) { try space.fault(address: page, access: .write) }
  #expect(task.commands.count == 1)
  #expect(task.commands.first?.entry === clean.entry)
  #expect(task.commands.first?.protection == .read)
  #expect(space.footprint == page)

  #expect(try space.fault(address: page, access: .write) == .mapped)
  #expect(reads == 1)
  #expect(task.commands.first?.entry !== clean.entry)
  #expect(task.commands.first?.protection == rw)
}

@Test func hostedWriteFaultUpgradesTheSharedFilePageOnItsSecondFault() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  let backing = HostedFileBacking(size: page) { _, buffer in
    buffer.initializeMemory(as: UInt8.self, repeating: 31)
    return buffer.count
  }
  let rw: HostedProtection = [.read, .write]
  try space.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: rw)
  let state = HostExceptionState(pc: page + 0x100, sp: 0, x: [UInt64](repeating: 0, count: 29))
  // Hosted exception evidence does not say whether the data access read or
  // wrote. The first fault populates the shared clean file-cache page.
  guard case .resume? = try space.resumeAfterFileFaultEvidence(
    kind: .badAccess, code: UInt64(KERN_PROTECTION_FAILURE), faultAddress: page,
    pc: page + 0x100, state: state, invalidAddress: UInt64(KERN_INVALID_ADDRESS),
    protectionFailure: UInt64(KERN_PROTECTION_FAILURE))
  else {
    Issue.record("first file fault did not resume")
    return
  }
  let clean = try #require(task.commands.first { $0.address == page })
  #expect(clean.protection == .read)

  // When the original access was a store it faults again immediately. A
  // protection fault on a page already readable cannot have been a read, so
  // this second fault is the copy-on-write upgrade edge.
  guard case .resume? = try space.resumeAfterFileFaultEvidence(
    kind: .badAccess, code: UInt64(KERN_PROTECTION_FAILURE), faultAddress: page,
    pc: page + 0x100, state: state, invalidAddress: UInt64(KERN_INVALID_ADDRESS),
    protectionFailure: UInt64(KERN_PROTECTION_FAILURE))
  else {
    Issue.record("write re-fault did not resume")
    return
  }
  let privateCopy = try #require(task.commands.first { $0.address == page })
  #expect(privateCopy.protection == rw)
  #expect(privateCopy.entry !== clean.entry)

  let cleanMemory = try clean.entry.mapLocally(protection: .read)
  let privateMemory = try privateCopy.entry.mapLocally(protection: rw)
  let cleanPointer = try #require(UnsafeRawPointer(bitPattern: UInt(cleanMemory.address)))
  let privatePointer = try #require(UnsafeMutableRawPointer(bitPattern: UInt(privateMemory.address)))
  try [UInt8(77)].withUnsafeBytes { try privateMemory.write($0) }
  #expect(privatePointer.load(as: UInt8.self) == 77)
  #expect(cleanPointer.load(as: UInt8.self) == 31)
}

@Test func writableFileCleanReadIsReclaimableBeforeWriteUpgrade() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  let backing = HostedFileBacking(size: page) { _, buffer in buffer.count }
  let rw: HostedProtection = [.read, .write]
  try space.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: rw)
  #expect(try space.fault(address: page, access: .read) == .mapped)
  #expect(space.footprint == page)
  let spaces = [HostedPressureAddressSpace(id: 1, band: 0, limit: 0, space: space)]
  #expect(try HostedJetsam.handle(.warning, addressSpaces: spaces,
    signal: { _, _ in }, reclaimed: { false }, terminate: { _ in Issue.record("unexpected jetsam") })
    == .noAction)
  #expect(space.footprint == 0)
  #expect(task.commands.isEmpty)
  #expect(try space.fault(address: page, access: .write) == .mapped)
  #expect(task.commands.last?.protection == rw)
  #expect(space.footprint == page)
}

@Test func trfsFaultCombinesFourBlocksAndRejectsShortBlock() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(4 * page), task: task)
  var blocks: [UInt64] = []
  var short = false
  let backing = HostedFileBacking.trfsSnapshot(size: page + 1) { index, buffer in
    blocks.append(index)
    buffer.initializeMemory(as: UInt8.self, repeating: UInt8(index + 1))
    if index == 4 { return short ? 0 : 1 }
    return buffer.count
  }
  try space.reserveFile(address: page, size: 2 * page, backing: backing, offset: 0, protection: .read)
  #expect(try space.fault(address: page, access: .read) == .mapped)
  short = true
  #expect(throws: HostedFaultError.incompleteRead) {
    try space.fault(address: 2 * page, access: .read)
  }
  #expect(space.footprint == page)
  short = false
  #expect(try space.fault(address: 2 * page, access: .read) == .mapped)
  #expect(blocks == [0, 1, 2, 3, 4, 4])
  let mapped = try task.commands[1].entry.mapLocally(protection: .read)
  let bytes = try #require(UnsafePointer<UInt8>(bitPattern: UInt(mapped.address)))
  #expect(bytes[0] == 5)
  #expect(bytes[1] == 0)
}

@Test func jetsamVictimOrderCountsKernelMemoryChargedToTheProcess() throws {
  // §13.13: the footprint jetsam compares includes the kernel memory
  // charged to the process, so a process whose space holds less can still
  // be the larger victim.
  let page = hostedPageSize
  let small = try HostedAddressSpace(window: page..<(4 * page), task: TaskMappings())
  let large = try HostedAddressSpace(window: page..<(4 * page), task: TaskMappings())
  let backing = HostedFileBacking(size: 3 * page) { _, buffer in buffer.count }
  try small.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: .read)
  try large.reserveFile(address: page, size: 2 * page, backing: backing, offset: page, protection: .read)
  #expect(try small.fault(address: page, access: .read) == .mapped)
  #expect(try large.fault(address: page, access: .read) == .mapped)
  #expect(try large.fault(address: 2 * page, access: .read) == .mapped)
  #expect(small.footprint < large.footprint)
  let spaces = [
    HostedPressureAddressSpace(
      id: 1, band: 0, additionalFootprint: 8 * page, limit: 0, space: small),
    HostedPressureAddressSpace(id: 2, band: 0, limit: 0, space: large),
  ]
  #expect(spaces[0].footprint == small.footprint + 8 * page)
  #expect(spaces[1].footprint == large.footprint)
  #expect(spaces[0].footprint > spaces[1].footprint)
  var killed: [HostedJetsamEvent] = []
  _ = try HostedJetsam.handle(
    .critical, addressSpaces: spaces, signal: { _, _ in },
    reclaimed: { false }, terminate: { killed.append($0) })
  #expect(killed.map(\.process) == [1])
  #expect(killed.first?.footprint == spaces[0].footprint)
}

@Test func jetsamSignalsInBandOrderAndChoosesLargestEligibleVictim() {
  let processes = [
    HostedPressureProcess(id: 1, band: 6, footprint: 1000, limit: 1),
    HostedPressureProcess(id: 2, band: 5, footprint: 100, limit: 1),
    HostedPressureProcess(id: 3, band: 0, footprint: 20, limit: 1),
    HostedPressureProcess(id: 4, band: 0, footprint: 30, limit: 1),
  ]
  var signaled: [UInt64] = []
  var killed: [HostedJetsamEvent] = []
  let result = HostedJetsam.handle(
    .critical, processes: processes, signal: { id, _ in signaled.append(id) },
    reclaimed: { false }, terminate: { killed.append($0) })
  #expect(signaled == [3, 4, 2])
  #expect(killed.map(\.process) == [4])
  #expect(result == killed.first.map(HostedJetsamResult.terminated))
  #expect(HostedJetsam.enforceLimit(of: processes[0], terminate: { _ in }) == .noAction)
  #expect(HostedJetsam.enforceLimit(of: processes[1], terminate: { killed.append($0) })
    == killed.last.map(HostedJetsamResult.terminated))
  #expect(killed.last?.reason == .footprintLimit)
  #expect(HostedJetsam.handle(
    .critical, processes: [processes[0]], signal: { _, _ in },
    reclaimed: { false }, terminate: { _ in }) == .noEligibleProcess)
}

@Test func protectionChangesSharedMappingsWithinEntryAuthority() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  let rw: HostedProtection = [.read, .write]
  let entry = try HostedMemoryEntry.anonymous(size: page)
  try space.map(.init(address: page, size: page, entry: entry, protection: rw))

  try space.protect(address: page, size: page, protection: .read)
  #expect(try space.fault(address: page, access: .write) == .protection)
  try space.protect(address: page, size: page, protection: rw)
  #expect(task.protections.count == 2)
  #expect(task.protections.last?.protection == rw)
  #expect(try space.fault(address: page, access: .write) == .notPresentOnHost)

  try space.protect(address: page, size: page, protection: [])
  #expect(task.protections.count == 3)
  #expect(task.protections.last?.protection == [])
  #expect(try space.fault(address: page, access: .read) == .protection)
  #expect(throws: HostedMemoryError.invalidProtection) {
    try space.protect(address: page, size: page, protection: [.write, .execute])
  }
}

@Test func protectingACleanWritableFilePageForWriteTakesItsPrivateCopy() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  let rw: HostedProtection = [.read, .write]
  var reads = 0
  let backing = HostedFileBacking(size: page) { _, buffer in
    reads += 1
    buffer.initializeMemory(as: UInt8.self, repeating: 42)
    return buffer.count
  }
  try space.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: rw)
  #expect(try space.fault(address: page, access: .read) == .mapped)
  let shared = try #require(task.commands.first?.entry)

  try space.protect(address: page, size: page, protection: rw)

  #expect(reads == 1)
  #expect(task.protections.count == 1)
  #expect(task.protections.first?.protection == rw)
  let privateCopy = try #require(task.commands.first?.entry)
  #expect(privateCopy !== shared)
  #expect(try space.fault(address: page, access: .write) == .notPresentOnHost)
  let bytes = try privateCopy.mapLocally(protection: .read)
  let pointer = try #require(UnsafeRawPointer(bitPattern: UInt(bytes.address)))
  #expect(pointer.load(as: UInt8.self) == 42)
}

@Test func explicitlyReadOnlyWritableFilePageDoesNotUpgradeForWrite() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  var reads = 0
  let backing = HostedFileBacking(size: page) { _, buffer in
    reads += 1
    return buffer.count
  }
  let rw: HostedProtection = [.read, .write]
  try space.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: rw)
  #expect(try space.fault(address: page, access: .read) == .mapped)
  let shared = try #require(task.commands.first?.entry)

  try space.protect(address: page, size: page, protection: .read)
  #expect(try space.fault(address: page, access: .write) == .protection)
  #expect(task.commands.first?.entry === shared)
  #expect(reads == 1)

  try space.protect(address: page, size: page, protection: rw)
  #expect(task.commands.first?.entry !== shared)
  #expect(try space.fault(address: page, access: .write) == .notPresentOnHost)
}

@Test func readOnlyFileAuthorityStillRefusesWriteProtectionBeforeCopying() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  var reads = 0
  let backing = HostedFileBacking(size: page) { _, buffer in
    reads += 1
    return buffer.count
  }
  try space.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: .read)
  #expect(try space.fault(address: page, access: .read) == .mapped)
  let shared = try #require(task.commands.first?.entry)

  #expect(throws: HostedMemoryError.invalidProtection) {
    try space.protect(address: page, size: page, protection: [.read, .write])
  }
  #expect(reads == 1)
  #expect(task.commands.first?.entry === shared)
  #expect(task.protections.isEmpty)
}

@Test func sealedCodeProtectionCanMoveBetweenReadAndReadExecute() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  let byte: UInt8 = 0
  let code = try withUnsafeBytes(of: byte) { bytes in
    try HostedMemoryEntry.sealedCode(size: page, verifiedBytes: bytes)
  }
  let rx: HostedProtection = [.read, .execute]
  try space.map(.init(address: page, size: page, entry: code, protection: rx))

  try space.protect(address: page, size: page, protection: .read)
  #expect(try space.fault(address: page, access: .execute) == .protection)
  try space.protect(address: page, size: page, protection: rx)
  #expect(try space.fault(address: page, access: .execute) == .notPresentOnHost)
  #expect(task.protections.map(\.protection) == [.read, rx])
  #expect(throws: HostedMemoryError.invalidProtection) {
    try space.protect(address: page, size: page, protection: [.read, .write])
  }
}

@Test func forkedSharedMappingsOwnIndependentProtectionState() throws {
  let page = hostedPageSize
  let parentTask = TaskMappings()
  let parent = try HostedAddressSpace(window: page..<(2 * page), task: parentTask)
  let rw: HostedProtection = [.read, .write]
  let entry = try HostedMemoryEntry.anonymous(size: page)
  try parent.map(.init(address: page, size: page, entry: entry, protection: rw))
  try parent.protect(address: page, size: page, protection: [])

  let childTask = TaskMappings()
  let child = try parent.fork(into: childTask)
  #expect(childTask.protections.contains { $0.protection.isEmpty })
  #expect(try child.fault(address: page, access: .read) == .protection)

  try parent.protect(address: page, size: page, protection: .read)
  #expect(try parent.fault(address: page, access: .read) == .notPresentOnHost)
  #expect(try child.fault(address: page, access: .read) == .protection)

  try child.protect(address: page, size: page, protection: .read)
  #expect(try child.fault(address: page, access: .read) == .notPresentOnHost)
  try parent.protect(address: page, size: page, protection: [])
  #expect(try parent.fault(address: page, access: .read) == .protection)
  #expect(try child.fault(address: page, access: .read) == .notPresentOnHost)
}

@Test func pressureReclaimsOldestCleanFilePagesAndVolatileEntriesBeforeJetsam() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(8 * page), task: task)
  var reads: [UInt64] = []
  let backing = HostedFileBacking(size: 3 * page) { offset, buffer in
    reads.append(offset)
    buffer.initializeMemory(as: UInt8.self, repeating: 42)
    return buffer.count
  }
  let volatile = try HostedPurgeableMemory(size: page)
  let protected = try HostedPurgeableMemory(size: page)
  let rw: HostedProtection = [.read, .write]
  try space.reserveFile(address: page, size: 2 * page, backing: backing, offset: 0, protection: .read)
  try space.reserveFile(address: 3 * page, size: page, backing: backing, offset: 2 * page, protection: rw)
  try space.map(.init(address: 4 * page, size: page, entry: volatile.entry, protection: rw))
  try space.map(.init(address: 5 * page, size: page, entry: protected.entry, protection: rw))
  #expect(try space.fault(address: 2 * page, access: .read) == .mapped)
  try volatile.makeVolatile()
  #expect(try space.fault(address: page, access: .read) == .mapped)
  #expect(try space.fault(address: 3 * page, access: .write) == .mapped)

  let spaces = [HostedPressureAddressSpace(id: 1, band: 0, limit: 0, space: space)]
  var signaled: [UInt64] = []
  var killed: [HostedJetsamEvent] = []
  func pressure(_ level: HostedMemoryPressure, enough: () -> Bool) throws -> HostedJetsamResult {
    try HostedJetsam.handle(level, addressSpaces: spaces,
      signal: { id, _ in signaled.append(id) }, reclaimed: enough, terminate: { killed.append($0) })
  }
  #expect(space.footprint == 5 * page)
  #expect(try pressure(.normal) { false } == .noAction)
  #expect(signaled.isEmpty)
  #expect(try pressure(.warning) { space.footprint <= 4 * page } == .noAction)
  #expect(!task.commands.contains { $0.address == 2 * page })
  #expect(task.commands.contains { $0.address == page })
  #expect(try volatile.state() == .volatile)
  #expect(space.occupiedRanges.contains { $0.contains(2 * page) })

  #expect(try pressure(.critical) { space.footprint <= 3 * page } == .noAction)
  #expect(try volatile.state() == .empty)
  #expect(task.commands.contains { $0.address == page })
  #expect(killed.isEmpty)

  #expect(try space.fault(address: 2 * page, access: .read) == .mapped)
  #expect(reads == [page, 0, 2 * page, page])
  let reloaded = try #require(task.commands.last).entry.mapLocally(protection: .read)
  let bytes = try #require(UnsafeRawPointer(bitPattern: UInt(reloaded.address)))
  #expect(bytes.load(as: UInt8.self) == 42)

  #expect(try pressure(.critical) { false } == killed.last.map(HostedJetsamResult.terminated))
  #expect(signaled == [1, 1, 1])
  #expect(killed.count == 1)
  #expect(killed.first?.footprint == 2 * page)
  #expect(try protected.state() == .nonvolatile)
  #expect(task.commands.contains { $0.address == 3 * page })
  #expect(try !volatile.makeNonvolatile())
  #expect(space.footprint == 2 * page)
}

@Test func failedPressureUnmapKeepsTheFilePageChargedAndCanBeRetried() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(2 * page), task: task)
  try space.reserveFile(address: page, size: page,
    backing: HostedFileBacking(size: page) { _, buffer in buffer.count }, offset: 0, protection: .read)
  #expect(try space.fault(address: page, access: .read) == .mapped)
  let spaces = [HostedPressureAddressSpace(id: 1, band: 0, limit: 0, space: space)]
  func reclaim() throws -> HostedJetsamResult {
    try HostedJetsam.handle(.warning, addressSpaces: spaces,
      signal: { _, _ in }, reclaimed: { false }, terminate: { _ in Issue.record("unexpected jetsam") })
  }
  task.fail = true
  #expect(throws: TransportError.unavailable) { try reclaim() }
  #expect(space.footprint == page)
  #expect(try space.fault(address: page, access: .read) == .notPresentOnHost)
  task.fail = false
  #expect(try reclaim() == .noAction)
  #expect(space.footprint == 0)
  #expect(try space.fault(address: page, access: .read) == .mapped)
}

@Test func forkedCleanWritableFilePagesUpgradeIndependentlyWithoutRereading() throws {
  let page = hostedPageSize
  let parentTask = TaskMappings()
  let parent = try HostedAddressSpace(window: page..<(2 * page), task: parentTask)
  var reads = 0
  let backing = HostedFileBacking(size: page) { _, buffer in
    reads += 1
    buffer.initializeMemory(as: UInt8.self, repeating: 42)
    return buffer.count
  }
  let rw: HostedProtection = [.read, .write]
  try parent.reserveFile(address: page, size: page, backing: backing, offset: 0, protection: rw)
  #expect(try parent.fault(address: page, access: .read) == .mapped)

  let childTask = TaskMappings()
  let child = try parent.fork(into: childTask)
  #expect(childTask.protections.isEmpty)
  #expect(try child.fault(address: page, access: .write) == .mapped)
  #expect(reads == 1)
  let childCommand = try #require(childTask.commands.first { $0.address == page })
  let parentShared = try #require(parentTask.commands.first { $0.address == page })
  #expect(childCommand.entry !== parentShared.entry)

  let childBytes = try childCommand.entry.mapLocally(protection: rw)
  try [UInt8(93)].withUnsafeBytes { try childBytes.write($0) }
  let sharedBytes = try parentShared.entry.mapLocally(protection: .read)
  let sharedPointer = try #require(UnsafeRawPointer(bitPattern: UInt(sharedBytes.address)))
  #expect(sharedPointer.load(as: UInt8.self) == 42)

  #expect(try parent.fault(address: page, access: .write) == .mapped)
  #expect(reads == 1)
  let parentCommand = try #require(parentTask.commands.first { $0.address == page })
  #expect(parentCommand.entry !== childCommand.entry)
  let parentBytes = try parentCommand.entry.mapLocally(protection: .read)
  let parentPointer = try #require(UnsafeRawPointer(bitPattern: UInt(parentBytes.address)))
  #expect(parentPointer.load(as: UInt8.self) == 42)
  let childRead = try childCommand.entry.mapLocally(protection: .read)
  let childPointer = try #require(UnsafeRawPointer(bitPattern: UInt(childRead.address)))
  #expect(childPointer.load(as: UInt8.self) == 93)
}

@Test func forkCopiesWritableFilePagesInheritsLazyRegionsAndRollsBackFailedInstall() throws {
  let page = hostedPageSize
  let task = TaskMappings()
  let space = try HostedAddressSpace(window: page..<(5 * page), task: task)
  let rw: HostedProtection = [.read, .write]
  var reads: [UInt64] = []
  let backing = HostedFileBacking(size: 2 * page) { offset, buffer in
    reads.append(offset)
    buffer.initializeMemory(as: UInt8.self, repeating: 11)
    return buffer.count
  }
  try space.reserveFile(address: page, size: 2 * page, backing: backing, offset: 0, protection: rw)
  #expect(try space.fault(address: page, access: .write) == .mapped)
  let resident = try #require(task.commands.first).entry
  let parentBytes = try resident.mapLocally(protection: rw)
  try [UInt8(25)].withUnsafeBytes { try parentBytes.write($0) }
  let shared = try HostedMemoryEntry.anonymous(size: page)
  try space.map(.init(address: 3 * page, size: page, entry: shared, protection: .read))

  task.snapshotCommand = { address, size in
    #expect(address == page)
    #expect(size == page)
    return try resident.privateCopy()
  }
  let destination = TaskMappings()
  destination.failMapAt = 3 * page
  #expect(throws: TransportError.unavailable) { try space.fork(into: destination) }
  #expect(destination.commands.isEmpty)
  #expect(space.footprint == 2 * page)

  destination.failMapAt = nil
  let child = try space.fork(into: destination)
  #expect(reads == [0])
  let copied = try #require(destination.commands.first)
  #expect(copied.copy)
  let childBytes = try copied.entry.mapLocally(protection: .read)
  let pointer = try #require(UnsafeRawPointer(bitPattern: UInt(childBytes.address)))
  #expect(pointer.load(as: UInt8.self) == 25)
  #expect(destination.commands.last?.entry === shared)
  #expect(try child.fault(address: 2 * page, access: .write) == .mapped)
  #expect(reads == [0, page])
  #expect(space.footprint == 2 * page)
  #expect(child.footprint == 3 * page)
}
