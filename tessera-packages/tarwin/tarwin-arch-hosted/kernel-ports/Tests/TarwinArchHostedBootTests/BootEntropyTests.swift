import TarwinArchHostedMachine
import TarwinBoot
import XCTest

@testable import TarwinArchHostedBoot

/// The boot entropy composition drawing through the hosted machine's real
/// entropy instruction rather than a scripted generator.
final class HostedBootEntropyTests: XCTestCase {
  private func entropy(_ info: BootInfo) -> [UInt64] {
    [
      info.entropy0, info.entropy1, info.entropy2, info.entropy3,
      info.entropy4, info.entropy5, info.entropy6, info.entropy7,
    ]
  }

  private func markEntropy(_ info: inout BootInfo) {
    info.entropy0 = 0x1000_2000_3000_4000
    info.entropy1 = 0x5000_6000_7000_8000
    info.entropy2 = 0x9000_a000_b000_c000
    info.entropy3 = 0xd000_e000_f000_1111
    info.entropy4 = 0x2222_3333_4444_5555
    info.entropy5 = 0x6666_7777_8888_9999
    info.entropy6 = 0xaaaa_bbbb_cccc_dddd
    info.entropy7 = 0xeeee_ffff_0102_0304
  }

  func testTheBootSeedComesFromEightMachineEntropyWords() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var info = emptyBootInfo()
    var health = HostedEntropyHealth()

    machine.run(cpu: 0) {
      XCTAssertTrue(
        transferHostedMachineBootEntropy(into: &info, machine: machine, health: &health, draws: 8))
    }

    XCTAssertTrue(entropy(info).contains { $0 != 0 }, "a successful boot seed carries entropy")
    XCTAssertFalse(health.failed)
    XCTAssertEqual(machine.entropyWordCount, 8, "exactly the seed words are drawn")
    XCTAssertEqual(machine.entropyUnderflowCount, 0)
  }

  func testADrawBudgetBelowTheSeedLeavesTheBootBlockUnchanged() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var info = emptyBootInfo()
    markEntropy(&info)
    let before = entropy(info)
    var health = HostedEntropyHealth()

    machine.run(cpu: 0) {
      XCTAssertFalse(
        transferHostedMachineBootEntropy(into: &info, machine: machine, health: &health, draws: 7))
    }

    XCTAssertEqual(entropy(info), before, "seven partial words are not a 64-byte seed")
    XCTAssertEqual(machine.entropyWordCount, 7, "the bound still bounds real attempts")
  }

  func testDrawingOffTheMachineLeavesTheBootBlockUnchanged() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var info = emptyBootInfo()
    markEntropy(&info)
    let before = entropy(info)
    var health = HostedEntropyHealth()

    XCTAssertFalse(
      transferHostedMachineBootEntropy(into: &info, machine: machine, health: &health, draws: 64))

    XCTAssertEqual(entropy(info), before)
    XCTAssertEqual(machine.entropyWordCount, 0, "no CPU means the instruction never ran")
  }

  func testNoEntropySourceAndAFailedSourceBothRefuseTheSeed() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var info = emptyBootInfo()
    markEntropy(&info)
    let before = entropy(info)

    XCTAssertTrue(machine.installEntropySource(nil))
    var health = HostedEntropyHealth()
    machine.run(cpu: 0) {
      XCTAssertFalse(
        transferHostedMachineBootEntropy(into: &info, machine: machine, health: &health, draws: 64))
    }
    XCTAssertEqual(entropy(info), before)
    XCTAssertEqual(machine.entropyWordCount, 0)

    XCTAssertTrue(machine.installEntropySource(.unlimited))
    machine.failEntropySource()
    machine.run(cpu: 0) {
      XCTAssertFalse(
        transferHostedMachineBootEntropy(into: &info, machine: machine, health: &health, draws: 64))
    }
    XCTAssertEqual(entropy(info), before)
    XCTAssertEqual(machine.entropyWordCount, 0, "a failed source is not drawn")
  }
}
