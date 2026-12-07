import Foundation
import Testing

@testable import TarwinArchRv64

@Test func suspendTypesAdmitDefaultAndPlatformStatesOnly() throws {
  #expect(!RvHartSuspendType.defaultRetentive.losesContext)
  #expect(RvHartSuspendType.defaultNonRetentive.losesContext)
  #expect(RvHartSuspendType(rawValue: 0) == .defaultRetentive)
  #expect(RvHartSuspendType(rawValue: 0x8000_0000) == .defaultNonRetentive)
  // Both platform ranges, end to end, keep the half they are in.
  for raw: UInt32 in [0x1000_0000, 0x4321_0000, 0x7fff_ffff] {
    #expect(try #require(RvHartSuspendType(rawValue: raw)).losesContext == false)
    #expect(try #require(RvHartSuspendType(rawValue: raw | 0x8000_0000)).losesContext)
  }
  // The values between the default and the platform range are reserved in
  // both halves.
  for raw: UInt32 in [1, 0x0800_0000, 0x0fff_ffff] {
    #expect(RvHartSuspendType(rawValue: raw) == nil)
    #expect(RvHartSuspendType(rawValue: raw | 0x8000_0000) == nil)
  }
}

@Test func firmwareIdleOutcomesFollowTheRoutineAndFirmwareWords() {
  // Refused and resumed are the routine's own; firmware's word is stale.
  #expect(rvDecodeFirmwareIdle(routine: 0, firmware: 0) == .refused)
  #expect(rvDecodeFirmwareIdle(routine: 0, firmware: UInt64(bitPattern: -3)) == .refused)
  #expect(rvDecodeFirmwareIdle(routine: 2, firmware: 0) == .woke(contextLost: true))
  #expect(
    rvDecodeFirmwareIdle(routine: 2, firmware: UInt64(bitPattern: -1)) == .woke(contextLost: true))
  // Firmware returned: success is a wake, an SBI error a failure.
  #expect(rvDecodeFirmwareIdle(routine: 1, firmware: 0) == .woke(contextLost: false))
  let errors: [(Int64, RvHartSuspendError)] = [
    (-1, .failed), (-2, .notSupported), (-3, .invalidParameter), (-5, .invalidAddress),
  ]
  for (word, error) in errors {
    #expect(rvDecodeFirmwareIdle(routine: 1, firmware: UInt64(bitPattern: word)) == .failure(error))
  }
  // Words hart_suspend cannot return, and a routine value there is not.
  #expect(rvDecodeFirmwareIdle(routine: 1, firmware: 1) == .malformed)
  #expect(rvDecodeFirmwareIdle(routine: 1, firmware: UInt64(bitPattern: -4)) == .malformed)
  #expect(rvDecodeFirmwareIdle(routine: 1, firmware: UInt64(bitPattern: -6)) == .malformed)
  #expect(rvDecodeFirmwareIdle(routine: 3, firmware: 0) == .malformed)
}

@Test func suspendBanksFollowTheProcessorFeatures() {
  #expect(RvSuspendRegisterBanks.all == [.timeCompare, .hypervisor, .interruptFile])
  #expect(!RvSuspendRegisterBanks([.timeCompare]).contains(.interruptFile))
}

@Test func interruptFileEnableWordsCoverTheIdentities() {
  // Each register holds 64 identities; identity 0 does not exist, so a file
  // of 63 has one register and the largest file, 2047, has 32.
  #expect(RvSuspendContextLayout.enableWords(identities: 63) == 1)
  #expect(RvSuspendContextLayout.enableWords(identities: 255) == 4)
  #expect(
    RvSuspendContextLayout.enableWords(identities: 2047)
      == RvSuspendContextLayout.maximumEnableWords)
  // AIA numbers identities up to one less than a multiple of 64.
  #expect(RvSuspendContextLayout.enableWords(identities: 0) == nil)
  #expect(RvSuspendContextLayout.enableWords(identities: 64) == nil)
  #expect(RvSuspendContextLayout.enableWords(identities: 2048) == nil)
  #expect(RvSuspendContextLayout.enableWords(identities: 4095) == nil)
}

@Test func suspendBlockAddressesMustBePhysicalAndAligned() {
  #expect(RvSuspendContextLayout.addressesAreValid(physical: 0x8040_0000, entry: 0x8020_1234))
  #expect(!RvSuspendContextLayout.addressesAreValid(physical: 0, entry: 0x8020_1234))
  #expect(!RvSuspendContextLayout.addressesAreValid(physical: 0x8040_0000, entry: 0))
  #expect(!RvSuspendContextLayout.addressesAreValid(physical: 0x8040_0008, entry: 0x8020_1234))
  #expect(!RvSuspendContextLayout.addressesAreValid(physical: 0x8040_0000, entry: 0x8020_1236))
  // An upper-half address is not a physical one.
  #expect(
    !RvSuspendContextLayout.addressesAreValid(
      physical: 0xffff_8000_8040_0000, entry: 0x8020_1234))
  #expect(
    !RvSuspendContextLayout.addressesAreValid(
      physical: 0x8040_0000, entry: 0xffff_8000_8020_1234))
}

/// The block's offsets are a contract with `Entry.S`: the assembly's names
/// for the caller's words must be the Swift ones.
@Test func suspendBlockLayoutMatchesTheEntryAssembly() throws {
  let source = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/TarwinArchRv64Asm/Entry.S")
  let text = try String(contentsOf: source, encoding: .utf8)
  func assembly(_ name: String) throws -> Int {
    let prefix = ".equ TARWIN_RV64_SUSPEND_\(name), "
    let line = try #require(text.split(separator: "\n").first { $0.hasPrefix(prefix) })
    let value = line.dropFirst(prefix.count).prefix { $0.isNumber }
    return try #require(Int(value))
  }
  #expect(try assembly("STATE") == RvSuspendContextLayout.state)
  #expect(try assembly("RESULT") == RvSuspendContextLayout.result)
  #expect(try assembly("ENTRY") == RvSuspendContextLayout.entry)
  #expect(try assembly("PHYSICAL") == RvSuspendContextLayout.physical)
  #expect(try assembly("TRANSITION") == RvSuspendContextLayout.transition)
  #expect(try assembly("BANKS") == RvSuspendContextLayout.banks)
  #expect(try assembly("ENABLE_WORDS") == RvSuspendContextLayout.enableWords)
  #expect(try assembly("HSTATEEN0") == RvSuspendContextLayout.hstateen0)
  #expect(try assembly("HSTATEEN1") == RvSuspendContextLayout.hstateen1)
  #expect(try assembly("HSTATEEN2") == RvSuspendContextLayout.hstateen2)
  #expect(try assembly("HSTATEEN3") == RvSuspendContextLayout.hstateen3)
  #expect(try assembly("VIRTUAL") == RvSuspendContextLayout.registers)
  #expect(try assembly("SIZE") == RvSuspendContextLayout.size)
  // The enable registers the block can hold end inside it.
  #expect(
    try assembly("EIE") + 8 * RvSuspendContextLayout.maximumEnableWords
      <= RvSuspendContextLayout.size)
  #expect(RvSuspendContextLayout.size % RvSuspendContextLayout.alignment == 0)
}
