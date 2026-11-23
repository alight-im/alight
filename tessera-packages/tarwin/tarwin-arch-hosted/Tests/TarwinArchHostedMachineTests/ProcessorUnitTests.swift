import XCTest

@testable import TarwinArchHostedMachine

/// Heterogeneous cores (section 5.1): a feature counts as present only if
/// every core has it.
final class HostedProcessorUnitTests: XCTestCase {
  /// CPU 0 is a large core, CPU 1 a small one.
  private func heterogeneous() throws -> (HostedMachine, big: HostedProcessorUnits, little: HostedProcessorUnits) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let big = try XCTUnwrap(HostedProcessorUnits(units: [.sve, .sme], sveBits: 256, smeBits: 512))
    let little = try XCTUnwrap(HostedProcessorUnits(units: [.sve], sveBits: 128))
    XCTAssertTrue(machine.installProcessorUnits(big, cpus: 0..<1))
    XCTAssertTrue(machine.installProcessorUnits(little, cpus: 1..<2))
    return (machine, big, little)
  }

  func testEachCPUReportsItsOwnUnitsAndTheIntersectionIsWhatEveryCoreHas() throws {
    let (machine, big, little) = try heterogeneous()
    XCTAssertNil(machine.processorUnits, "a CPU is only asked about itself")
    let first = try XCTUnwrap(machine.run(cpu: 0) { machine.processorUnits } ?? nil)
    let second = try XCTUnwrap(machine.run(cpu: 1) { machine.processorUnits } ?? nil)
    XCTAssertEqual(first, big)
    XCTAssertEqual(second, little)
    let common = first.common(with: second)
    XCTAssertTrue(common.has(.sve))
    XCTAssertFalse(common.has(.sme), "one core lacks it")
    XCTAssertEqual(common.vectorBits(of: .sve), little.vectorBits(of: .sve))
    XCTAssertEqual(common, second.common(with: first))
    XCTAssertTrue(first.covers(common))
    XCTAssertTrue(second.covers(common))
    XCTAssertFalse(second.covers(first))
    XCTAssertEqual(HostedProcessorUnits.full.common(with: .none), HostedProcessorUnits.none)
  }

  func testADescriptionIsRefusedForAnOnlineCPUAndForLengthsTheUnitCannotHave() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let little = try XCTUnwrap(HostedProcessorUnits(units: [.sve], sveBits: 128))
    XCTAssertNil(HostedProcessorUnits(units: [.sve], sveBits: 100))
    XCTAssertNil(HostedProcessorUnits(units: [.sve]))
    XCTAssertNil(HostedProcessorUnits(units: [.sme], smeBits: HostedExtendedUnit.sme.maximumVectorBits + 128))
    XCTAssertNotNil(HostedProcessorUnits(units: [.amx], sveBits: 100), "the length of an absent unit is ignored")
    XCTAssertFalse(machine.installProcessorUnits(little, cpus: 1..<3))
    machine.run(cpu: 0) {
      XCTAssertFalse(machine.installProcessorUnits(little, cpus: 0..<2), "CPU 0 is running")
      XCTAssertEqual(machine.processorUnits, .full)
    }
    XCTAssertEqual(machine.run(cpu: 1) { machine.processorUnits }, .full, "a refusal changes no CPU")
    XCTAssertTrue(machine.installProcessorUnits(little, cpus: 0..<2))
    XCTAssertEqual(machine.run(cpu: 1) { machine.processorUnits }, little)
  }

  func testAUnitTheCPULacksIsAnUndefinedInstructionAndLeavesTheThreadAlone() throws {
    let (machine, _, _) = try heterogeneous()
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 1) {
      scheduler.restore(thread: 1)
      var ran = false
      var trapped = false
      XCTAssertNil(machine.useExtendedUnit(.sme, firstUse: { _, _ in trapped = true }) { _ in ran = true })
      XCTAssertFalse(ran)
      XCTAssertFalse(trapped)
      XCTAssertEqual(machine.undefinedExtendedUnitUseCount, 1)
      XCTAssertEqual(machine.extendedUnitTrapCount, 0)
      XCTAssertEqual(machine.extendedUnitMask(ofThread: 1), 0)
      XCTAssertEqual(machine.enabledExtendedUnits, 0)
      // The unit it has still works, at this core's length.
      let words = machine.useExtendedUnit(.sve) { $0.count }
      XCTAssertEqual(words, HostedExtendedUnit.sve.wordCount(vectorBits: 128))
      scheduler.save(thread: 1)
    }
    XCTAssertEqual(machine.vectorBits(of: .sve, thread: 1), 128)
    XCTAssertNil(machine.vectorBits(of: .sme, thread: 1))
    XCTAssertEqual(machine.frameFaultCount, 0)
  }

  /// What goes wrong when a kernel offers each core's own features: the
  /// thread cannot go to the other core.
  func testAThreadThatUsedWhatOnlyOneCoreHasCannotBeLoadedOnTheOther() throws {
    let (machine, _, _) = try heterogeneous()
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      scheduler.restore(thread: 1)
      machine.useExtendedUnit(.sme) { $0[1] = 0x51 }
      scheduler.save(thread: 1)
      scheduler.restore(thread: 2)
      machine.useExtendedUnit(.sve) { words in
        XCTAssertEqual(words.count, HostedExtendedUnit.sve.wordCount(vectorBits: 256))
        words[words.count - 1] = 0x52
      }
      scheduler.save(thread: 2)
    }
    machine.run(cpu: 1) {
      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.lastFrameFault, .unitUnavailable, "the core has no such unit")
      XCTAssertEqual(machine.loadedThread, 0)
      scheduler.restore(thread: 2)
      XCTAssertEqual(machine.lastFrameFault, .unitUnavailable, "the core's vectors are shorter")
      XCTAssertEqual(machine.loadedThread, 0)
      XCTAssertEqual(machine.frameFaultCount, 2)
      XCTAssertEqual(machine.enabledExtendedUnits, 0)
    }
    XCTAssertNil(machine.cpuLoaded(withThread: 1))
    // Neither thread lost anything by the refusal.
    machine.run(cpu: 0) {
      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.useExtendedUnit(.sme) { $0[1] }, 0x51)
      scheduler.save(thread: 1)
      scheduler.restore(thread: 2)
      XCTAssertEqual(machine.useExtendedUnit(.sve) { $0[$0.count - 1] }, 0x52)
      scheduler.save(thread: 2)
    }
    XCTAssertEqual(machine.frameFaultCount, 2)
  }

  /// What section 5.1 requires: every CPU offers what all of them have,
  /// and then a thread runs anywhere.
  func testOfferingWhatEveryCoreHasLetsAThreadMigrateWithItsState() throws {
    let (machine, big, little) = try heterogeneous()
    let common = big.common(with: little)
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.offeredExtendedUnits, big, "a CPU comes online offering what it has")
      XCTAssertTrue(machine.offerExtendedUnits(common))
      scheduler.restore(thread: 1)
      XCTAssertNil(machine.useExtendedUnit(.sme) { _ in 0 }, "not offered although the core has it")
      XCTAssertEqual(machine.undefinedExtendedUnitUseCount, 1)
      machine.useExtendedUnit(.sve) { words in
        XCTAssertEqual(words.count, HostedExtendedUnit.sve.wordCount(vectorBits: common.vectorBits(of: .sve)))
        for index in words.indices { words[index] = UInt64(index) &* 0x9E37 }
      }
      scheduler.save(thread: 1)
    }
    let saved = try XCTUnwrap(machine.savedExtendedState(.sve, ofThread: 1))
    machine.run(cpu: 1) {
      XCTAssertTrue(machine.offerExtendedUnits(common))
      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.loadedThread, 1)
      XCTAssertEqual(machine.useExtendedUnit(.sve) { $0 }, saved)
      XCTAssertEqual(machine.extendedUnitTrapCount, 0, "the mask came with the thread")
      machine.useExtendedUnit(.sve) { $0[0] = 77 }
      scheduler.save(thread: 1)
    }
    // And back, on a core with longer vectors than the thread uses.
    machine.run(cpu: 0) {
      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.useExtendedUnit(.sve) { $0[0] }, 77)
      XCTAssertEqual(machine.useExtendedUnit(.sve) { $0.count }, saved.count)
    }
    XCTAssertEqual(machine.frameFaultCount, 0)
  }

  func testAnOfferIsBoundedByTheCPUAndFixedWhileAThreadIsLoaded() throws {
    let (machine, big, little) = try heterogeneous()
    var scheduler = HostedSchedulerMachine(machine: machine)
    XCTAssertFalse(machine.offerExtendedUnits(little), "off the machine")
    machine.run(cpu: 1) {
      XCTAssertFalse(machine.offerExtendedUnits(big), "more than the core has")
      XCTAssertEqual(machine.offeredExtendedUnits, little)
      XCTAssertTrue(machine.offerExtendedUnits(.none))
      scheduler.restore(thread: 1)
      XCTAssertFalse(machine.offerExtendedUnits(little), "a thread is loaded")
      XCTAssertNil(machine.useExtendedUnit(.sve) { _ in 0 })
      scheduler.save(thread: 1)
      XCTAssertTrue(machine.offerExtendedUnits(little))
    }
    // The offer is the kernel's, made on each bring-up; the units are the
    // hardware's and stay.
    machine.run(cpu: 1) {
      XCTAssertEqual(machine.offeredExtendedUnits, little)
      XCTAssertEqual(machine.processorUnits, little)
    }
  }
}
