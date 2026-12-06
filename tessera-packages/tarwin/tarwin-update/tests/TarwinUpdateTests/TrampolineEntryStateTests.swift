import TarwinUpdate
import Testing

@Suite struct TrampolineEntryStateTests {
  /// Each control-flow or stale translation bit the aarch64 trampoline owns
  /// independently makes an entry non-neutral; unrelated implemented state
  /// does not.
  @Test func aarch64NeutralStateIsExact() {
    #expect(SoftRebootTrampolineEntryControl.aarch64Neutral(sctlrEL2: 0, gcscrEL2: 0, gcscre0EL1: 0))
    for bit in [0, 2, 26, 27, 30, 31, 36] {
      #expect(
        !SoftRebootTrampolineEntryControl.aarch64Neutral(
          sctlrEL2: UInt64(1) << bit, gcscrEL2: 0, gcscre0EL1: 0))
    }
    // The instruction-cache enable is not old control-flow state: section
    // 6.6 requires cache coherency, not that instruction caching be off.
    #expect(
      SoftRebootTrampolineEntryControl.aarch64Neutral(
        sctlrEL2: 1 << 12, gcscrEL2: 0, gcscre0EL1: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64Neutral(
        sctlrEL2: 0, gcscrEL2: 1, gcscre0EL1: 0))
    #expect(
      !SoftRebootTrampolineEntryControl.aarch64Neutral(
        sctlrEL2: 0, gcscrEL2: 0, gcscre0EL1: 1 << 63))
  }

  /// CET, process-context identifiers and global translations must not cross
  /// the x64 trampoline's root switch, while the long-mode and protection
  /// enables of the machine remain architectural state rather than residue.
  @Test func x64NeutralStateIsExact() {
    let architectural: UInt64 = (1 << 5) | (1 << 20) | (1 << 21)  // PAE, SMEP, SMAP
    #expect(SoftRebootTrampolineEntryControl.x64Neutral(cr4: architectural))
    for bit in [7, 17, 23] {
      #expect(!SoftRebootTrampolineEntryControl.x64Neutral(cr4: architectural | (UInt64(1) << bit)))
    }
  }

  /// rv64's unrelated environment configuration survives; only the two
  /// control-flow enables are trampoline-owned residue.
  @Test func rv64NeutralStateIsExact() {
    let configuration: UInt64 = 1 | (1 << 4) | (1 << 6)
    #expect(SoftRebootTrampolineEntryControl.rv64Neutral(senvcfg: configuration))
    #expect(!SoftRebootTrampolineEntryControl.rv64Neutral(senvcfg: configuration | 0x4))
    #expect(!SoftRebootTrampolineEntryControl.rv64Neutral(senvcfg: configuration | 0x8))
  }
}
