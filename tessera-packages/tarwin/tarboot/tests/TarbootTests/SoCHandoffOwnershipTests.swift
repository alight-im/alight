import TarwinBoot
import Testing

@testable import Tarboot

private func producedOwnershipValid(
  info: BootInfo,
  banks inputBanks: [SoCMemorySpan] = [SoCMemorySpan(base: 0x1000, length: 0x37000)],
  reservations inputReservations: [SoCMemorySpan] = [],
  panicRecord: SoCMemorySpan? = nil
) -> Bool {
  var banks = inputBanks
  var reservations = inputReservations
  var pinned = [
    SoCMemorySpan(base: 0x1000, length: 0x20000),
    SoCMemorySpan(base: 0x21000, length: 0x1000),
    SoCMemorySpan(base: 0x22000, length: 0x4000),
  ]
  return banks.withUnsafeMutableBufferPointer { bankBuffer in
    reservations.withUnsafeMutableBufferPointer { reservationBuffer in
      pinned.withUnsafeMutableBufferPointer { pinnedBuffer in
        let layout = SoCBootMemoryLayout(
          memoryBanks: UnsafeBufferPointer(bankBuffer),
          reservations: UnsafeBufferPointer(reservationBuffer),
          pinned: UnsafeBufferPointer(pinnedBuffer),
          deviceTree: SoCMemorySpan(base: 0x21000, length: 0x1000),
          bootSet: SoCMemorySpan(base: 0x1000, length: 0x20000),
          bootInformation: SoCMemorySpan(base: 0x22000, length: 0x4000),
          pageSize: 0x1000,
          positions: KernelPositions(
            region: 0xffff_8000_0000_0000..<0xffff_8000_4100_0000, spacing: 4096)!,
          panicRecord: panicRecord)
        return validProducedSoCHandoffObjects(
          info, layout: layout, kernel: SoCMemorySpan(base: 0x26000, length: 0x1000))
      }
    }
  }
}

private func ownershipInfo() -> BootInfo {
  var info = emptyBootInfo()
  info.deviceTree = 0x21000
  return info
}

@Test func producedSoCHandoffAcceptsExactlyOwnedObjects() {
  #expect(producedOwnershipValid(info: ownershipInfo()))
}

@Test func producedSoCHandoffBindsTheTreeToTheLoaderOwnedCopy() {
  var info = ownershipInfo()
  info.deviceTree = 0x20000
  #expect(!producedOwnershipValid(info: info))
}

@Test func producedSoCHandoffBindsPanicEvidenceToThePublishedRegion() {
  var info = ownershipInfo()
  info.panicRecord = 0x27000
  let region = SoCMemorySpan(base: 0x27000, length: 0x1000)
  #expect(producedOwnershipValid(info: info, panicRecord: region))
  info.panicRecord = 0x28000
  #expect(!producedOwnershipValid(info: info, panicRecord: region))
  #expect(!producedOwnershipValid(info: info))
}

@Test func producedSoCHandoffRequiresReservedRAMBehindTheEventLog() {
  var info = ownershipInfo()
  info.logAddress = 0x27000
  info.logSize = 512
  #expect(!producedOwnershipValid(info: info))
  #expect(producedOwnershipValid(
    info: info, reservations: [SoCMemorySpan(base: 0x27000, length: 0x1000)]))
}

@Test func producedSoCHandoffTreatsUnalignedAdjacentMemoryAsContiguousBacking() {
  var info = ownershipInfo()
  info.logAddress = 0x27400
  info.logSize = 0x100
  let banks = [
    SoCMemorySpan(base: 0x1000, length: 0x26480),
    SoCMemorySpan(base: 0x27480, length: 0x10b80),
  ]
  #expect(producedOwnershipValid(
    info: info,
    banks: banks,
    reservations: [SoCMemorySpan(base: 0x27000, length: 0x1000)]))
}

@Test func producedSoCHandoffRefusesObjectsSharingAnotherPinnedPage() {
  var info = ownershipInfo()
  info.logAddress = 0x23000
  info.logSize = 512
  #expect(!producedOwnershipValid(
    info: info, reservations: [SoCMemorySpan(base: 0x1000, length: 0x37000)]))
}

@Test func producedSoCHandoffDistinguishesFramebufferRAMFromMMIO() {
  var info = ownershipInfo()
  info.width = 1
  info.height = 1
  info.stride = 1
  info.format = 0

  info.framebuffer = 0x5000_0000
  #expect(producedOwnershipValid(info: info))

  info.framebuffer = 0x27000
  #expect(!producedOwnershipValid(info: info))
  #expect(producedOwnershipValid(
    info: info, reservations: [SoCMemorySpan(base: 0x27000, length: 0x1000)]))
}

@Test func producedSoCHandoffRequiresAlignedBackedFirmwareTablePrefixes() {
  var info = ownershipInfo()
  info.rsdp = 0x27008
  let reservation = SoCMemorySpan(base: 0x27000, length: 0x1000)
  #expect(!producedOwnershipValid(info: info, reservations: [reservation]))

  info.rsdp = 0x27000
  #expect(!producedOwnershipValid(info: info))
  #expect(producedOwnershipValid(info: info, reservations: [reservation]))
}
