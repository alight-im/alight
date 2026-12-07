import TarwinAttest
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinSecurity
import Testing

// Recovery erase through the canonical secure-element destruction inventory.
// The register model is driven through the real mailbox wire; assertions are
// about the erase behavior visible at the `EraseDevice` boundary.

private final class EraseElementRegisters: SecureElementRegisters {
  private static let identity: UInt32 = 0x4543_4944
  private static let ready: UInt32 = 2
  private var status: UInt32 = 0
  private var length: UInt32 = 0
  private var buffer = [UInt8](repeating: 0, count: 256)
  private var occupied: [Bool]
  var storageFailing = false
  private(set) var eraseCommands = 0

  init(slots: Int) { occupied = [Bool](repeating: true, count: slots) }
  func occupied(_ slot: Int) -> Bool { occupied[slot] }

  private func word(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
      | UInt32(bytes[at + 3]) << 24
  }
  private func put(_ value: UInt32, _ at: Int) {
    for index in 0..<4 {
      buffer[at + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
    }
  }
  private func answer(_ code: SecureElementStatus, body: [UInt8] = []) {
    buffer = [UInt8](repeating: 0, count: buffer.count)
    put(code.rawValue, 0)
    for index in 0..<body.count { buffer[4 + index] = body[index] }
    length = UInt32(4 + body.count)
    status = Self.ready
  }
  private func submit() {
    let message = Array(buffer[..<Int(length)])
    guard message.count >= 4, let command = SecureElementCommand(rawValue: word(message, 0)) else {
      answer(.malformed)
      return
    }
    let operands = Array(message.dropFirst(4))
    switch command {
    case .describe:
      var body: [UInt8] = []
      for value in [UInt32(1), 1, UInt32(occupied.count), 64, UInt32(buffer.count)] {
        var bytes = [UInt8](repeating: 0, count: 4)
        for index in 0..<4 { bytes[index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8)) }
        body += bytes
      }
      answer(.done, body: body)
    case .erase:
      eraseCommands += 1
      guard operands.count == 4 else { answer(.malformed); return }
      let slot = word(operands, 0)
      guard slot < UInt32(occupied.count) else { answer(.outOfRange); return }
      guard !storageFailing else { answer(.storageFailure); return }
      guard occupied[Int(slot)] else { answer(.empty); return }
      occupied[Int(slot)] = false
      answer(.done)
    default:
      answer(.unknownCommand)
    }
  }

  func load(_ offset: UInt32) -> UInt32 {
    switch offset {
    case 0: return Self.identity
    case 4: return status
    case 0x0c: return length
    case 0x100...: return word(buffer, Int(offset - 0x100))
    default: return 0
    }
  }
  func store(_ offset: UInt32, _ value: UInt32) {
    switch offset {
    case 8:
      if value == 1 { submit() }
      if value == 2 { status = 0; length = 0 }
    case 0x0c: length = value
    case 0x100...: put(value, Int(offset - 0x100))
    default: break
    }
  }
  func pause() {}
}

private struct Enrollment: RecoveryCredentialEnrollment {
  var verdict: CredentialVerdict = .confirmed
  private(set) var checks = 0
  private(set) var removed = false
  mutating func checkCredential(_ credential: UnsafeRawBufferPointer) -> CredentialVerdict {
    checks += 1
    return credential.isEmpty ? .rejected : verdict
  }
  mutating func removeCredential() -> Bool {
    removed = true
    return true
  }
}

private struct UserData: RecoveryUserDataVolume {
  private(set) var discards = 0
  mutating func discardUserData() -> Bool {
    discards += 1
    return true
  }
}

private func installEraseTestKey(_ keyring: inout KernelKeyring, byte: UInt8) -> UInt64? {
  var material = [UInt8](repeating: byte, count: 32)
  return material.withUnsafeMutableBytes { keyring.install(material: $0, as: .authentication) }
}

private func withSecureElementEraseFixture(
  failingStorage: Bool = false,
  _ body: (
    inout SecureElementEraseDevice<EraseElementRegisters, Enrollment, UserData>,
    EraseElementRegisters, inout KernelKeyring, UInt64, UInt64
  ) throws -> Void
) throws {
  let registers = EraseElementRegisters(slots: 2)
  registers.storageFailing = failingStorage
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
  scratch.initializeMemory(as: UInt8.self, repeating: 0)
  defer {
    scratch.initializeMemory(as: UInt8.self, repeating: 0)
    scratch.deallocate()
  }
  var element = try #require(SecureElementMailbox(registers: registers, scratch: scratch, pollLimit: 8))
  let described = element.describe()
  let description = try #require(described)
  var keySlots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
  var bindings = [SecureElementKeyBinding](repeating: SecureElementKeyBinding(), count: 3)
  try keySlots.withUnsafeMutableBufferPointer { keyStorage in
    guard var keyring = KernelKeyring(storage: keyStorage) else {
      Issue.record("the keyring did not accept its storage")
      return
    }
    let firstKey = try #require(installEraseTestKey(&keyring, byte: 0x31))
    let secondKey = try #require(installEraseTestKey(&keyring, byte: 0x32))
    try bindings.withUnsafeMutableBufferPointer { bindingStorage in
      guard var inventory = SecureElementKeyInventory(storage: bindingStorage) else {
        Issue.record("the inventory did not accept its storage")
        return
      }
      let recorded0 = inventory.record(description: description, slot: 0)
      let firstBinding = try #require(recorded0)
      let recorded1 = inventory.record(description: description, slot: 1)
      let secondBinding = try #require(recorded1)
      let hoisted3 = inventory.bindKeyringCopy(firstBinding, keyring: keyring, keyringReference: firstKey)
      #expect(hoisted3)
      let hoisted4 = inventory.bindKeyringCopy(secondBinding, keyring: keyring, keyringReference: secondKey)
      #expect(hoisted4)
      try withUnsafeMutablePointer(to: &element) { elementPointer in
        try withUnsafeMutablePointer(to: &keyring) { keyringPointer in
          try withUnsafeMutablePointer(to: &inventory) { inventoryPointer in
            var device = unsafe SecureElementEraseDevice(
              secureElement: elementPointer, description: description,
              keyring: keyringPointer, inventory: inventoryPointer,
              enrollment: Enrollment(), userData: UserData())
            try body(&device, registers, &keyringPointer.pointee, firstKey, secondKey)
          }
        }
      }
    }
  }
}

struct SecureElementEraseTests {
  @Test func destroyKeysUsesTheCanonicalInventoryAndRetiresEveryCopy() throws {
    try withSecureElementEraseFixture { device, registers, keyring, firstKey, secondKey in
      let hoisted5 = device.destroyKeys()
      #expect(hoisted5)
      let report = try #require(device.lastKeyDestructionReport)
      #expect(report.complete)
      #expect(report.bindingsPresent == 2)
      #expect(report.slotsErased == 2)
      #expect(report.keyringCopiesDestroyed == 2)
      #expect(report.bindingsRetired == 2)
      #expect(!registers.occupied(0))
      #expect(!registers.occupied(1))
      let hoisted6 = keyring.usable(firstKey)
      #expect(!hoisted6)
      let hoisted7 = keyring.usable(secondKey)
      #expect(!hoisted7)
      #expect(registers.eraseCommands == 2)

      let hoisted8 = device.destroyKeys()
      #expect(hoisted8)
      #expect(device.lastKeyDestructionReport?.bindingsPresent == 0)
      #expect(registers.eraseCommands == 2)
    }
  }

  @Test func eraseStopsBeforeCredentialRemovalAndDataDiscardUntilKeysAreGone() throws {
    try withSecureElementEraseFixture(failingStorage: true) { device, registers, keyring, firstKey, secondKey in
      guard var session = RecoverySession(bootSlot: .recovery, image: .release) else {
        Issue.record("the recovery session did not admit its evidence")
        return
      }
      let credential = [UInt8](repeating: 7, count: 12)
      let stopped = credential.withUnsafeBytes {
        eraseDevice(session: &session, credential: $0, device: &device)
      }
      #expect(stopped == .stopped(at: .destroyKeys))
      let failed = try #require(device.lastKeyDestructionReport)
      #expect(!failed.complete)
      #expect(failed.keyringCopiesDestroyed == 2)
      #expect(registers.occupied(0))
      #expect(registers.occupied(1))
      let hoisted9 = keyring.usable(firstKey)
      #expect(!hoisted9)
      let hoisted10 = keyring.usable(secondKey)
      #expect(!hoisted10)

      registers.storageFailing = false
      #expect(continueErase(session: &session, device: &device) == .erased)
      #expect(device.lastKeyDestructionReport?.complete == true)
      #expect(!registers.occupied(0))
      #expect(!registers.occupied(1))
    }
  }

  @Test func credentialAndUserDataStepsRemainDeviceOperations() throws {
    try withSecureElementEraseFixture { device, _, _, _, _ in
      let credential = [UInt8](repeating: 3, count: 9)
      let verdict = credential.withUnsafeBytes { device.checkCredential($0) }
      #expect(verdict == .confirmed)
      let hoisted11 = device.removeCredential()
      #expect(hoisted11)
      let hoisted12 = device.discardUserData()
      #expect(hoisted12)
    }
  }
}
