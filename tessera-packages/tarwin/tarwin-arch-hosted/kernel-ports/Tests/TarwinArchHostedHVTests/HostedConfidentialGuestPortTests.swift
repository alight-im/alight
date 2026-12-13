import XCTest

import TarwinArchHostedHV
import TarwinArchHostedMachine
import TarwinHV
import TarwinHVNested

private final class ConfidentialHostedPages {
  let base: UnsafeMutableRawPointer
  let pageBytes: Int
  let count: Int

  init(_ count: Int, pageBytes: Int) {
    self.count = count
    self.pageBytes = pageBytes
    base = UnsafeMutableRawPointer.allocate(byteCount: count * pageBytes, alignment: pageBytes)
    base.initializeMemory(as: UInt8.self, repeating: 0, count: count * pageBytes)
  }

  deinit { base.deallocate() }

  func page(_ index: Int) -> UnsafeMutableRawPointer { base + index * pageBytes }

  func bytes(_ index: Int, count: Int) -> [UInt8] {
    var result = [UInt8]()
    result.reserveCapacity(count)
    for offset in 0..<count {
      result.append(page(index).loadUnaligned(fromByteOffset: offset, as: UInt8.self))
    }
    return result
  }

  func word(_ index: Int, at offset: Int = 0) -> UInt64 {
    page(index).loadUnaligned(fromByteOffset: offset, as: UInt64.self)
  }
}

final class HostedConfidentialGuestPortTests: XCTestCase {
  private let privateBase: UInt64 = 0x10_0000

  private func machineUnitAndMachine() throws -> (
    machine: HostedMachine, unit: HostedVirtualizationUnit, vm: HostedVirtualMachine
  ) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0, counter: .manual(start: 0)))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, portIO: true))
    try XCTSkipUnless(unit.hasConfidentialGuests, "hosted entropy did not key confidential hardware")
    let configuration = try XCTUnwrap(
      VirtualMachineConfiguration(
        architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 40,
        cpuFeatures: 0, nested: false, confidential: true))
    let vm = try XCTUnwrap(
      HostedVirtualMachine(
        unit: unit, identifier: 9, configuration: configuration,
        hasEntitlement: true, hasResource: true, liveMachines: 0))
    return (machine, unit, vm)
  }

  private func sharedBase(for vm: HostedVirtualMachine) -> UInt64 {
    (vm.confidential?.geometry.privateLimit ?? 0) + 0x10_0000
  }

  private func populateProgram(
    _ vm: HostedVirtualMachine, frame: UnsafeMutableRawPointer,
    program: [HostedGuestInstruction], challenge: [UInt8]? = nil
  ) {
    let image = UnsafeMutableRawPointer.allocate(byteCount: vm.space.pageBytes, alignment: 16)
    image.initializeMemory(as: UInt8.self, repeating: 0, count: vm.space.pageBytes)
    defer { image.deallocate() }
    HostedGuestInstruction.assemble(program, into: image)
    if let challenge {
      for (index, byte) in challenge.enumerated() {
        image.storeBytes(of: byte, toByteOffset: 1024 + index, as: UInt8.self)
      }
    }
    XCTAssertEqual(
      vm.populateConfidentialMemory(guest: privateBase, frame: frame, source: image), .populated)
  }

  func testConfidentialLifecycleUsesProductionAdmissionAndExecutesMeasuredPrivateCode() throws {
    let hosted = try machineUnitAndMachine()
    let vm = hosted.vm
    let narrowConfiguration = try XCTUnwrap(
      VirtualMachineConfiguration(
        architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 39,
        cpuFeatures: 0, nested: false, confidential: true))
    let narrowVM = try XCTUnwrap(
      HostedVirtualMachine(
        unit: hosted.unit, identifier: 11, configuration: narrowConfiguration,
        hasEntitlement: true, hasResource: true, liveMachines: 1),
      "an admitted narrower width is implemented exactly, not widened")

    let pageBytes = vm.space.pageBytes
    let narrowPrivateLimit = UInt64(1) << 38
    let narrowShared = narrowPrivateLimit + 0x10_0000
    XCTAssertEqual(narrowVM.confidential?.geometry.privateLimit, narrowPrivateLimit)
    XCTAssertEqual(narrowVM.space.addressLimit, narrowPrivateLimit * 2)
    XCTAssertNotEqual(
      hosted.unit.makeConfidentialGuest()?.measurement,
      hosted.unit.makeConfidentialGuest(addressBits: 39)?.measurement,
      "the architectural width is part of measured launch geometry")
    let narrowBacking = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: pageBytes)
    defer { narrowBacking.deallocate() }
    XCTAssertFalse(
      narrowVM.mapMemory(
        guest: narrowPrivateLimit - UInt64(pageBytes), host: narrowBacking,
        length: UInt64(pageBytes), objectSize: UInt64(pageBytes), permissions: 3),
      "the narrower lower half remains private memory")
    XCTAssertTrue(
      narrowVM.mapMemory(
        guest: narrowShared, host: narrowBacking, length: UInt64(pageBytes),
        objectSize: UInt64(pageBytes), permissions: 3),
      "the narrower upper half is shared memory")
    XCTAssertFalse(
      narrowVM.mapMemory(
        guest: narrowPrivateLimit * 2, host: narrowBacking, length: UInt64(pageBytes),
        objectSize: UInt64(pageBytes), permissions: 3),
      "an address beyond the narrower width is outside shared geometry")
    XCTAssertTrue(narrowVM.unmapMemory(guest: narrowShared, length: UInt64(pageBytes)))
    let pages = ConfidentialHostedPages(4, pageBytes: pageBytes)
    let sharedBase = sharedBase(for: vm)
    let outcomeAddress = sharedBase

    XCTAssertNil(
      vm.makeCPU(index: 0, present: false, count: 0, creator: 11),
      "a confidential machine has no ordinary host-mutable CPU")
    XCTAssertNil(
      vm.makeConfidentialCPU(index: 3, present: false, count: 0, creator: 11, entry: privateBase + 1),
      "an unaligned measured entry cannot form a confidential CPU")
    XCTAssertFalse(
      vm.mapMemory(
        guest: privateBase, host: pages.page(1), length: UInt64(pageBytes),
        objectSize: UInt64(2 * pageBytes), permissions: 3),
      "the lower half is private physical memory, never an ordinary stage-two extent")
    XCTAssertEqual(
      vm.populateConfidentialMemory(
        guest: privateBase + 1, frame: pages.page(2), source: pages.page(2)), .invalid)
    XCTAssertFalse(
      vm.confidential?.frameIsDonated(pages.page(2)) ?? true,
      "a refused donation cannot reserve machine-wide frame ownership")

    let constructionZeroBase = privateBase + UInt64(pageBytes)
    XCTAssertEqual(
      vm.populateConfidentialMemory(guest: constructionZeroBase, frame: pages.page(2)), .populated)
    XCTAssertTrue(vm.reclaimConfidentialMemory(guest: constructionZeroBase))
    XCTAssertEqual(
      vm.populateConfidentialMemory(guest: constructionZeroBase, frame: pages.page(2)), .populated,
      "construction reclaim is measured history, not an anti-substitution tombstone")
    XCTAssertTrue(vm.reclaimConfidentialMemory(guest: constructionZeroBase))

    let program: [HostedGuestInstruction] = [
      .move(register: 1, value: outcomeAddress),
      .move(register: 2, value: 0x5A5A_0000_0000_0001),
      .store(register: 2, base: 1, offset: 0, width: 8),
      .hypercall(9),
      .shutdown,
    ]
    pages.page(0).storeBytes(of: UInt64.max, as: UInt64.self)
    populateProgram(vm, frame: pages.page(0), program: program)
    XCTAssertEqual(pages.word(0), 0, "donation erased the kernel frame it accepted")
    XCTAssertTrue(vm.confidential?.frameIsDonated(pages.page(0)) ?? false)

    let secondConfiguration = try XCTUnwrap(
      VirtualMachineConfiguration(
        architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 40,
        cpuFeatures: 0, nested: false, confidential: true))
    let secondVM = try XCTUnwrap(
      HostedVirtualMachine(
        unit: hosted.unit, identifier: 10, configuration: secondConfiguration,
        hasEntitlement: true, hasResource: true, liveMachines: 1))
    XCTAssertEqual(
      secondVM.populateConfidentialMemory(guest: privateBase, frame: pages.page(0)),
      .frameUnavailable,
      "frame ownership is machine-wide across independent confidential guests")
    XCTAssertFalse(secondVM.confidential?.frameIsDonated(pages.page(0)) ?? true)

    let limitedVM = try XCTUnwrap(
      HostedVirtualMachine(
        unit: hosted.unit, identifier: 12, configuration: secondConfiguration,
        hasEntitlement: true, hasResource: true, liveMachines: 2,
        confidentialRadixNodeCapacity: 1))
    XCTAssertEqual(
      limitedVM.populateConfidentialMemory(guest: privateBase, frame: pages.page(3)), .capacity,
      "fixed radix metadata refuses donation before hardware state becomes partial")
    XCTAssertFalse(limitedVM.confidential?.frameIsDonated(pages.page(3)) ?? true)
    XCTAssertNil(
      HostedVirtualMachine(
        unit: hosted.unit, identifier: 13, configuration: secondConfiguration,
        hasEntitlement: true, hasResource: true, liveMachines: 3,
        confidentialRadixNodeCapacity: Int.max),
      "radix sizing arithmetic fails closed instead of wrapping")

    XCTAssertTrue(
      vm.mapMemory(
        guest: sharedBase, host: pages.page(1), length: UInt64(pageBytes),
        objectSize: UInt64(2 * pageBytes), permissions: 3))
    let cpu = try XCTUnwrap(
      vm.makeConfidentialCPU(index: 3, present: false, count: 0, creator: 11, entry: privateBase))
    XCTAssertNotNil(
      vm.makeConfidentialCPU(index: 1, present: false, count: 1, creator: 11, entry: privateBase),
      "sparse object numbers do not splice the measured creation sequence")
    XCTAssertEqual(vm.confidentialPhase, .constructing)
    let beforeActivation = try XCTUnwrap(hosted.machine.run(cpu: 0) { cpu.run(thread: 11) })
    guard case .failure(.invalid) = beforeActivation else {
      XCTFail("a measured confidential CPU ran before activation")
      return
    }
    XCTAssertTrue(vm.activateConfidentialGuest())
    XCTAssertEqual(vm.confidentialPhase, .active)

    let zeroBase = privateBase + UInt64(pageBytes)
    XCTAssertEqual(
      vm.populateConfidentialMemory(guest: zeroBase, frame: pages.page(2), source: pages.page(2)),
      .invalid,
      "after activation contents cannot enter unmeasured")
    XCTAssertEqual(
      vm.populateConfidentialMemory(guest: zeroBase, frame: pages.page(2)), .populated)
    XCTAssertTrue(vm.reclaimConfidentialMemory(guest: zeroBase))
    XCTAssertFalse(vm.confidential?.frameIsDonated(pages.page(2)) ?? true)
    XCTAssertEqual(
      vm.populateConfidentialMemory(guest: zeroBase, frame: pages.page(2)), .occupied,
      "the active-machine tombstone survives in both lifecycle and hardware evidence")

    let first = try XCTUnwrap(hosted.machine.run(cpu: 0) { cpu.run(thread: 11) })
    guard case .success(let hypercall) = first else {
      XCTFail("confidential execution failed before its hypercall")
      return
    }
    XCTAssertEqual(hypercall.reason, .hypercall)
    XCTAssertEqual(hypercall.hypercall?.immediate, 9)
    XCTAssertEqual(
      pages.word(1), 0x5A5A_0000_0000_0001,
      "measured private code wrote through only the shared stage-two half")
    XCTAssertNil(cpu.hardware.programCounter, "the host cannot inspect confidential control flow")

    let second = try XCTUnwrap(hosted.machine.run(cpu: 0) { cpu.run(thread: 11) })
    guard case .success(let shutdown) = second else {
      XCTFail("confidential execution failed before shutdown")
      return
    }
    XCTAssertEqual(shutdown.reason, .shutdown)

    XCTAssertTrue(vm.destroyConfidentialGuest())
    XCTAssertEqual(vm.confidentialPhase, .destroyed)
    let afterDestroy = try XCTUnwrap(hosted.machine.run(cpu: 0) { cpu.run(thread: 11) })
    guard case .failure(.invalid) = afterDestroy else {
      XCTFail("a destroyed confidential CPU remained runnable")
      return
    }
    XCTAssertTrue(vm.reclaimConfidentialMemory(guest: privateBase))
    XCTAssertFalse(vm.confidential?.frameIsDonated(pages.page(0)) ?? true)
    XCTAssertEqual(pages.word(0), 0, "reclaim returns the donated frame scrubbed")

    XCTAssertEqual(
      secondVM.populateConfidentialMemory(guest: privateBase, frame: pages.page(0)), .populated,
      "a proved scrubbed reclaim makes the frame available to another guest")
    XCTAssertTrue(secondVM.reclaimConfidentialMemory(guest: privateBase))
    XCTAssertFalse(secondVM.confidential?.frameIsDonated(pages.page(0)) ?? true)
  }

  func testGuestAttestationAndPlatformReportAgreeThroughConfidentialLifecycle() throws {
    let hosted = try machineUnitAndMachine()
    let vm = hosted.vm
    let pageBytes = vm.space.pageBytes
    let pages = ConfidentialHostedPages(2, pageBytes: pageBytes)
    let sharedBase = sharedBase(for: vm)
    let challengeAddress = privateBase + 1024
    let lifecycleReportAddress = privateBase + 2048
    let instructionReportAddress = privateBase + 3072
    let sharedLifecycleReport = sharedBase + 512
    let sharedInstructionReport = sharedBase + 640
    var challengeBytes = [UInt8]()
    for index in 0..<TVISAAttestationFormat.challengeByteCount {
      challengeBytes.append(UInt8(truncatingIfNeeded: 0xA0 + index))
    }

    var program: [HostedGuestInstruction] = [
      .move(register: 1, value: challengeAddress),
      .move(register: 2, value: instructionReportAddress),
      .attest(challenge: 1, report: 2),
      .move(register: 5, value: lifecycleReportAddress),
      .move(register: 4, value: sharedLifecycleReport),
    ]
    for offset in stride(from: 0, to: TVISAAttestationFormat.reportByteCount, by: 8) {
      program.append(.load(register: 3, base: 5, offset: UInt64(offset), width: 8))
      program.append(.store(register: 3, base: 4, offset: UInt64(offset), width: 8))
    }
    program.append(.move(register: 5, value: instructionReportAddress))
    program.append(.move(register: 4, value: sharedInstructionReport))
    for offset in stride(from: 0, to: TVISAAttestationFormat.reportByteCount, by: 8) {
      program.append(.load(register: 3, base: 5, offset: UInt64(offset), width: 8))
      program.append(.store(register: 3, base: 4, offset: UInt64(offset), width: 8))
    }
    program.append(.shutdown)
    populateProgram(vm, frame: pages.page(0), program: program, challenge: challengeBytes)

    XCTAssertTrue(
      vm.mapMemory(
        guest: sharedBase, host: pages.page(1), length: UInt64(pageBytes),
        objectSize: UInt64(2 * pageBytes), permissions: 3))
    let cpu = try XCTUnwrap(
      vm.makeConfidentialCPU(index: 0, present: false, count: 0, creator: 11, entry: privateBase))
    var challenge = TVISAAttestationChallenge()
    for index in 0..<TVISAAttestationFormat.challengeByteCount {
      challenge[index] = challengeBytes[index]
    }
    XCTAssertNil(
      vm.confidentialAttestationReport(challenge: challenge),
      "construction evidence is not an activated platform attestation")
    XCTAssertEqual(
      vm.confidentialGuestAttestation(
        challengeAddress: challengeAddress, reportAddress: lifecycleReportAddress),
      .unavailable,
      "the machine-independent transfer is lifecycle-gated before activation")
    XCTAssertTrue(vm.activateConfidentialGuest())
    XCTAssertEqual(
      vm.confidentialGuestAttestation(
        challengeAddress: challengeAddress, reportAddress: privateBase + UInt64(pageBytes)),
      .reportMemoryFault,
      "an unbacked fixed report destination remains memory evidence, not platform refusal")
    XCTAssertEqual(
      vm.confidentialGuestAttestation(
        challengeAddress: challengeAddress, reportAddress: sharedBase),
      .unprotected,
      "shared memory is not private attestation storage")
    XCTAssertEqual(
      vm.confidentialGuestAttestation(
        challengeAddress: challengeAddress, reportAddress: lifecycleReportAddress),
      .written,
      "the production lifecycle publishes platform evidence into private memory")

    let directReport = try XCTUnwrap(
      vm.confidentialAttestationReport(challenge: challenge),
      "the security processor produces reports after activation without touching private memory")
    var directBytes = [UInt8]()
    for index in 0..<TVISAAttestationFormat.reportByteCount {
      directBytes.append(directReport[index])
    }

    let result = try XCTUnwrap(hosted.machine.run(cpu: 0) { cpu.run(thread: 11) })
    guard case .success(let exit) = result else {
      XCTFail("the attesting guest did not reach shutdown")
      return
    }
    XCTAssertEqual(exit.reason, .shutdown)
    let sharedBytes = pages.bytes(1, count: 1024)
    let lifecycleCopied = Array(
      sharedBytes[512..<(512 + TVISAAttestationFormat.reportByteCount)])
    let instructionCopied = Array(
      sharedBytes[640..<(640 + TVISAAttestationFormat.reportByteCount)])
    XCTAssertEqual(
      lifecycleCopied, directBytes,
      "the production lifecycle transfer publishes the platform's exact report bytes")
    XCTAssertEqual(
      instructionCopied, directBytes,
      "the in-guest attest instruction agrees with the production lifecycle transfer")

    let verified = lifecycleCopied.withUnsafeBytes { hosted.unit.verifyAttestationReport($0) }
    let report = try XCTUnwrap(verified, "the platform key authenticates the copied report")
    XCTAssertEqual(report.measurement, vm.confidential?.hardware.measurement ?? [])
    XCTAssertEqual(report.challenge, challengeBytes)

    XCTAssertTrue(vm.destroyConfidentialGuest())
    XCTAssertNil(
      vm.confidentialAttestationReport(challenge: challenge),
      "a destroyed principal is no longer protected attestation evidence")
    XCTAssertTrue(vm.reclaimAllConfidentialMemory())
    XCTAssertFalse(vm.confidential?.frameIsDonated(pages.page(0)) ?? true)
  }
}
