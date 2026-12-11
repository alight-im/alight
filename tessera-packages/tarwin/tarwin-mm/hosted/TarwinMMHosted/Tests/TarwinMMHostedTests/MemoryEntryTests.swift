import Testing
import TarwinMMHosted

#if os(macOS)
import Darwin
#endif

@Test func positivePartialAnonymousRequestsRoundToWholeZeroedPages() throws {
  let oneByte = try HostedMemoryEntry.anonymous(size: 1)
  #expect(oneByte.size == hostedPageSize)
  let oneByteMapping = try oneByte.mapLocally(protection: [.read, .write])
  let oneByteBase = try #require(UnsafeRawPointer(bitPattern: UInt(oneByteMapping.address)))
  #expect(UnsafeRawBufferPointer(start: oneByteBase, count: Int(oneByte.size)).allSatisfy { $0 == 0 })

  let pastOnePage = try HostedMemoryEntry.anonymous(size: hostedPageSize + 1)
  #expect(pastOnePage.size == 2 * hostedPageSize)
  let pastOnePageMapping = try pastOnePage.mapLocally(protection: [.read, .write])
  let pastOnePageBase = try #require(UnsafeRawPointer(bitPattern: UInt(pastOnePageMapping.address)))
  #expect(
    UnsafeRawBufferPointer(start: pastOnePageBase, count: Int(pastOnePage.size)).allSatisfy {
      $0 == 0
    })

  let exact = try HostedMemoryEntry.anonymous(size: hostedPageSize)
  #expect(exact.size == hostedPageSize)
  let purgeable = try HostedPurgeableMemory(size: 1)
  #expect(purgeable.entry.size == hostedPageSize)
}

@Test func anonymousRejectsEmptyUnroundableAndUnrepresentableSizes() {
  #expect(throws: HostedMemoryError.invalidRange) {
    try HostedMemoryEntry.anonymous(size: 0)
  }
  #expect(throws: HostedMemoryError.invalidRange) {
    try HostedMemoryEntry.anonymous(size: UInt64.max)
  }
  #expect(throws: HostedMemoryError.invalidRange) {
    try HostedMemoryEntry.anonymous(size: UInt64.max - hostedPageSize + 2)
  }
  // This request does not overflow the rounding arithmetic itself, but the
  // rounded page extent is one byte beyond the host's signed byte indexing.
  // Both hosted backing implementations reject it before asking the host for
  // an impossible object.
  #expect(throws: HostedMemoryError.invalidRange) {
    try HostedMemoryEntry.anonymous(size: UInt64(Int.max) - hostedPageSize + 2)
  }
}

@Test func restrictedViewsRequireWholeNonEmptyPages() throws {
  let entry = try HostedMemoryEntry.anonymous(size: 2 * hostedPageSize)
  let tail = try entry.restricted(to: .read, offset: hostedPageSize, size: hostedPageSize)
  #expect(tail.size == hostedPageSize)
  #expect(throws: HostedMemoryError.invalidRange) {
    try entry.restricted(to: .read, offset: 0, size: 0)
  }
  #expect(throws: HostedMemoryError.invalidRange) {
    try entry.restricted(to: .read, offset: 0, size: 1)
  }
  #expect(throws: HostedMemoryError.invalidRange) {
    try entry.restricted(to: .read, offset: hostedPageSize / 2, size: hostedPageSize)
  }
}

@Test func mapCommandsRejectEmptyProtection() throws {
  let entry = try HostedMemoryEntry.anonymous(size: hostedPageSize)
  #expect(throws: HostedMemoryError.invalidProtection) {
    try HostedMapCommand(
      address: 0, size: hostedPageSize, entry: entry, protection: [])
  }
}

#if os(macOS)
@Test func restrictedEntryUsesSamePagesWithoutGrantingWrite() throws {
  let entry = try HostedMemoryEntry.anonymous(size: hostedPageSize)
  let writer = try entry.mapLocally(protection: [.read, .write])
  let readOnly = try entry.restricted(to: .read)
  let reader = try readOnly.mapLocally(protection: .read)
  try [UInt8(42)].withUnsafeBytes { try writer.write($0) }
  #expect(UnsafeRawPointer(bitPattern: UInt(reader.address))!.load(as: UInt8.self) == 42)
  #expect(throws: HostedMemoryError.invalidProtection) {
    try readOnly.mapLocally(protection: [.read, .write])
  }
  var address: UInt64 = 0
  #expect(mach_vm_map(
    mach_task_self_, &address, hostedPageSize, 0, VM_FLAGS_ANYWHERE, readOnly.port, 0, 0,
    VM_PROT_READ, VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE) != KERN_SUCCESS)
  #expect(mach_vm_protect(
    mach_task_self_, reader.address, hostedPageSize, 0, VM_PROT_READ | VM_PROT_WRITE)
    == KERN_PROTECTION_FAILURE)
}

@Test func privateMappingDoesNotChangeTemplate() throws {
  let entry = try HostedMemoryEntry.anonymous(size: hostedPageSize)
  let original = try entry.mapLocally(protection: [.read, .write])
  try [UInt8(7)].withUnsafeBytes { try original.write($0) }
  let copy = try entry.mapLocally(protection: [.read, .write], copy: true)
  try [UInt8(8)].withUnsafeBytes { try copy.write($0) }
  #expect(UnsafeRawPointer(bitPattern: UInt(original.address))!.load(as: UInt8.self) == 7)
  #expect(UnsafeRawPointer(bitPattern: UInt(copy.address))!.load(as: UInt8.self) == 8)
}

@Test func purgeableMemoryReportsDiscardOnce() throws {
  let memory = try HostedPurgeableMemory(size: hostedPageSize)
  let user = try memory.entry.mapLocally(protection: [.read, .write])
  try [UInt8(7)].withUnsafeBytes { try user.write($0) }
  #expect(try memory.state() == .nonvolatile)
  #expect(try !memory.discardIfVolatile())
  try memory.makeVolatile()
  #expect(try memory.state() == .volatile)
  #expect(try memory.discardIfVolatile())
  #expect(try memory.state() == .empty)
  #expect(try !memory.makeNonvolatile())
  #expect(try memory.makeNonvolatile())
  #expect(UnsafeRawPointer(bitPattern: UInt(user.address))!.load(as: UInt8.self) == 0)
}
#endif
