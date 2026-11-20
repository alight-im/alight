import TarwinBoot
import Testing

private func rv64Evidence(
  privilege: RV64KernelEntryPrivilege = .hypervisorSupervisor, satp: UInt64 = 0,
  sstatus: UInt64 = 0, a0: UInt64 = 7, a1: UInt64 = 0x8000
) -> RV64KernelEntryEvidence {
  RV64KernelEntryEvidence(
    privilege: privilege, satp: satp, sstatus: sstatus, a0: a0, a1: a1,
    bootHartID: 7, tbibPhysical: 0x8000)
}

@Test func rv64KernelEntryStateRequiresExactRegistersAndBareTranslation() {
  #expect(rv64KernelEntryStateValid(rv64Evidence()))
  #expect(rv64KernelEntryStateValid(rv64Evidence(privilege: .supervisor)))
  #expect(!rv64KernelEntryStateValid(rv64Evidence(satp: 1)))
  #expect(!rv64KernelEntryStateValid(rv64Evidence(sstatus: 2)))
  #expect(!rv64KernelEntryStateValid(rv64Evidence(a0: 6)))
  #expect(!rv64KernelEntryStateValid(rv64Evidence(a1: 0x9000)))
}

@Test func rv64KernelEntryRejectsUnalignedTBIB() {
  let evidence = RV64KernelEntryEvidence(
    privilege: .supervisor, satp: 0, sstatus: 0, a0: 7, a1: 0x8001,
    bootHartID: 7, tbibPhysical: 0x8001)
  #expect(!rv64KernelEntryStateValid(evidence))
}
