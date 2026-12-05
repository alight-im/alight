import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The NVMe controller as a driver meets it in the PCI Express hierarchy:
/// enumerated, its base address registers programmed, its DMA attached to
/// an IOMMU domain under its requester identity, its commands and
/// doorbells reached through the memory aperture alone.
private final class NVMePCIRig {
  let kernel: PCIKernel
  let unit: HostedIOMMU
  let controller: HostedNVMeController
  let endpoint: HostedPCIFunction
  let domain: HostedDMADomain
  let memory: NVMeMemory
  let bar0: UInt64 = 0x9000_0000
  let table: UInt64 = 0x9000_4000

  var machine: HostedMachine { kernel.machine }

  /// The first I/O virtual address of the contiguously mapped memory,
  /// aligned to the unit's translation granule.
  var iovaBase: UInt64 = 0

  func iova(_ page: Int) -> UInt64 { iovaBase + UInt64(page) * 4096 }

  init?(line: Int? = nil) throws {
    kernel = try PCIKernel()
    guard let unit = HostedIOMMU() else { return nil }
    self.unit = unit
    guard let controller = HostedNVMeController(
      machine: kernel.machine, memoryAccess: unit,
      namespaces: [HostedNVMeNamespaceDescription(blocks: 256)!],
      queueCapacity: 4, executionTicks: 1_000)
    else { return nil }
    self.controller = controller
    guard let description = controller.functionDescription(interruptLine: line),
      let port = kernel.bridge.addRootPort(device: 0, interruptLine: 3),
      let endpoint = kernel.bridge.insert(description, below: port)
    else { return nil }
    self.endpoint = endpoint
    controller.attach(to: endpoint)
    // The unit's granule follows the host's page size: one aligned,
    // granule-rounded allocation mapped contiguously, so the dense 4 KiB
    // layout is identical on every host.
    memory = NVMeMemory(16, alignment: unit.pageBytes)
    kernel.settle()
    let kernelRef = kernel
    kernel.machine.run(cpu: 0) {
      _ = kernelRef.enumerate()
      kernelRef.open(port.address!, base: 0x9000_0000, megabytes: 1)
      kernelRef.write(endpoint.address!, 0x10, 0x9000_0000)
      kernelRef.write(endpoint.address!, 0x14, 0)
      kernelRef.write(endpoint.address!, 0x18, 0x9000_4000)
      kernelRef.write(endpoint.address!, 0x04, 0x06, width: 2) // memory space, bus mastering
    }
    guard let slot = endpoint.messageSlot,
      let domain = unit.createDomain()
    else { return nil }
    self.domain = domain
    guard unit.attach(device: slot, to: domain) else { return nil }
    let granule = UInt64(unit.pageBytes)
    iovaBase = (UInt64(16 * 4096) + granule - 1) / granule * granule
    guard unit.map(domain, address: iovaBase, host: memory.base,
      pageCount: memory.byteCount / unit.pageBytes,
      access: [.deviceRead, .deviceWrite])
    else { return nil }
  }

  /// A register or doorbell access through the memory aperture.
  func load(_ offset: UInt64, width: Int = 4) -> UInt64 {
    kernel.load(bar0 + offset, width: width)
  }

  func store(_ offset: UInt64, _ value: UInt64, width: Int = 4) {
    kernel.store(bar0 + offset, value, width: width)
  }

  func enable() {
    store(0x24, 63 << 16 | 63)
    store(0x28, iova(0), width: 8)
    store(0x30, iova(1), width: 8)
    store(0x14, 1 | 6 << 16 | 4 << 20)
    _ = machine.advanceCounter(by: 600)
    XCTAssertEqual(load(0x1C) & 1, 1, "the controller is ready")
  }

  func submit(
    qid: Int, slot: Int, opcode: UInt8, cid: UInt16, nsid: UInt32 = 0,
    prp1: UInt64 = 0, prp2: UInt64 = 0, dwords: [Int: UInt32] = [:]
  ) {
    let ringPage = qid == 0 ? 0 : 2
    let offset = ringPage * 4096 + slot * 64
    memory.fill(offset, 64, 0)
    memory.put32(offset, UInt32(opcode) | UInt32(cid) << 16)
    memory.put32(offset + 4, nsid)
    memory.put64(offset + 24, prp1)
    memory.put64(offset + 32, prp2)
    for (dword, value) in dwords {
      memory.put32(offset + dword * 4, value)
    }
  }

  func ringSubmission(_ qid: Int, tail: Int) {
    store(UInt64(0x1000 + 8 * qid), UInt64(tail))
  }

  func ringCompletionHead(_ qid: Int, head: Int) {
    store(UInt64(0x1000 + 8 * qid + 4), UInt64(head))
  }

  func completion(qid: Int, slot: Int) -> (cid: Int, status: UInt32, phase: Int) {
    let ringPage = qid == 0 ? 1 : 3
    let offset = ringPage * 4096 + slot * 16
    let dw3 = memory.dword(offset + 12)
    let status16 = dw3 >> 16
    return (Int(dw3 & 0xFFFF), status16 >> 1, Int(status16 & 1))
  }

  func settle() {
    _ = machine.advanceCounter(by: 2_000)
    _ = load(0x1C)
  }

  func createIOQueues(interrupts: Bool = true, vector: UInt32 = 1) {
    submit(qid: 0, slot: 0, opcode: 0x05, cid: 10, prp1: iova(3),
      dwords: [10: UInt32(1 | 63 << 16), 11: UInt32(vector << 16 | (interrupts ? 0x2 : 0))])
    submit(qid: 0, slot: 1, opcode: 0x01, cid: 11, prp1: iova(2),
      dwords: [10: UInt32(1 | 63 << 16), 11: 1 << 16])
    ringSubmission(0, tail: 2)
    settle()
    XCTAssertEqual(completion(qid: 0, slot: 0).status, HostedNVMeStatus.success)
    XCTAssertEqual(completion(qid: 0, slot: 1).status, HostedNVMeStatus.success)
  }

  /// Programs one MSI-X table entry through the aperture and unmasks it.
  func programTable(_ entry: UInt64, vector: Int) {
    kernel.store(table + 16 * entry, HostedPCIHostBridge.messageAddress, width: 8)
    kernel.store(table + 16 * entry + 8, UInt64(vector), width: 4)
    kernel.store(table + 16 * entry + 12, 0, width: 4)
  }

  func maskTableEntry(_ entry: UInt64) {
    kernel.store(table + 16 * entry + 12, 1, width: 4)
  }

  /// Enables MSI-X in the function's capability.
  func enableMSIX() {
    kernel.write(endpoint.address!, 0x72, 0x8000, width: 2)
  }
}

final class NVMePCITests: XCTestCase {

  private func writeOneBlock(_ rig: NVMePCIRig, slot: Int, cid: UInt16) {
    rig.memory.fill(4 * 4096, 4096, 0x5C)
    rig.submit(qid: 1, slot: slot, opcode: 0x01, cid: cid, nsid: 1, prp1: rig.iova(4),
      dwords: [10: UInt32(slot), 11: 0, 12: 0])
    rig.ringSubmission(1, tail: slot + 1)
  }

  func testCompletionInterruptsArriveOnTheVectorTheKernelRouted() throws {
    let rig = try XCTUnwrap(NVMePCIRig())
    let machine = rig.machine
    let slot = try XCTUnwrap(rig.endpoint.messageSlot)
    let vectors = try XCTUnwrap(machine.allocateMessageVectors(slot: slot, count: 2, target: 0))
    let seen = Recorder<Int>()
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        seen.append(line)
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
    }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      rig.programTable(0, vector: vectors[0])
      rig.programTable(1, vector: vectors[1])
      rig.enableMSIX()

      rig.enable()
      rig.createIOQueues()
      // The admin completions raised no message: queue 0's vector entry
      // was never asked for one because the driver consumed them first…
      machine.pollInterrupts()
      let adminMessages = seen.count

      writeOneBlock(rig, slot: 0, cid: 1)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, adminMessages, "the command is still executing")
      rig.settle()
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.last, vectors[1], "the I/O completion queue's vector")
      XCTAssertEqual(rig.completion(qid: 1, slot: 0).cid, 1)

      // One edge while the queue is non-empty: a second completion before
      // the driver consumed the first sends nothing new.
      writeOneBlock(rig, slot: 1, cid: 2)
      rig.settle()
      machine.pollInterrupts()
      XCTAssertEqual(
        seen.values.filter { $0 == vectors[1] }.count, 1,
        "still one message for two unconsumed completions")
      rig.ringCompletionHead(1, head: 2)
      machine.pollInterrupts()

      // Consumed: the next completion is a new edge.
      writeOneBlock(rig, slot: 2, cid: 3)
      rig.settle()
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.filter { $0 == vectors[1] }.count, 2)
    }
  }

  func testAMaskedVectorHoldsTheMessageUntilUnmasked() throws {
    let rig = try XCTUnwrap(NVMePCIRig())
    let machine = rig.machine
    let slot = try XCTUnwrap(rig.endpoint.messageSlot)
    let vectors = try XCTUnwrap(machine.allocateMessageVectors(slot: slot, count: 2, target: 0))
    let seen = Recorder<Int>()
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        seen.append(line)
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
    }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      rig.programTable(0, vector: vectors[0])
      rig.programTable(1, vector: vectors[1])
      rig.maskTableEntry(1)
      rig.enableMSIX()
      rig.enable()
      rig.createIOQueues()
      machine.pollInterrupts()
      let before = seen.count

      writeOneBlock(rig, slot: 0, cid: 1)
      rig.settle()
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, before, "masked: the message is a pending bit")
      XCTAssertEqual(rig.completion(qid: 1, slot: 0).cid, 1,
        "the completion itself never waits for the interrupt")

      rig.programTable(1, vector: vectors[1]) // unmasking it sends what was held
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.last, vectors[1])
    }
  }

  func testTheWiredPinIsLevelAndEndsWhenTheDriverConsumes() throws {
    let rig = try XCTUnwrap(NVMePCIRig(line: 2))
    let machine = rig.machine
    // A level line holds its interrupt until the driver clears what
    // raised it: completing it without consuming the completion is a
    // storm, exactly as hardware would deliver one. The driver therefore
    // completes the line only once the queue is consumed — the sequences
    // the handler records are what each delivery is completed with.
    let lines = Recorder<Int>()
    let sequences = Recorder<UInt64>()
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        lines.append(line)
        sequences.append(interrupt.sequence)
      }
    }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(machine.enableLine(2, target: 0, trigger: .level))
      // No MSI-X: the pin is the way, and a pin-based completion queue's
      // interrupt vector is zero as NVMe requires.
      rig.enable()
      rig.createIOQueues(vector: 0)
      // The admin queue's completions hold the pin too: consume them and
      // drain what they raised, so the pin starts quiet.
      rig.ringCompletionHead(0, head: 2)
      var completed = 0
      func drain() {
        machine.pollInterrupts()
        while completed < sequences.count {
          _ = machine.completeLine(2, sequence: sequences.values[completed])
          completed += 1
          machine.pollInterrupts()
        }
      }
      drain()
      let before = lines.count

      writeOneBlock(rig, slot: 0, cid: 1)
      rig.settle()
      machine.pollInterrupts()
      XCTAssertEqual(lines.count, before + 1, "the pin fired for the completion")
      XCTAssertEqual(lines.values.last, 2, "on the board's line")

      // Completed while the queue is still unconsumed, the level input
      // is still up: the line fires again. An edge input would not.
      XCTAssertTrue(machine.completeLine(2, sequence: sequences.values.last!))
      machine.pollInterrupts()
      XCTAssertEqual(lines.count, before + 2, "a level line refires while its input is up")

      // The driver consumes the queue, dropping the pin; completing the
      // line now ends it.
      rig.ringCompletionHead(1, head: 1)
      XCTAssertTrue(machine.completeLine(2, sequence: sequences.values.last!))
      machine.pollInterrupts()
      XCTAssertEqual(lines.count, before + 2, "consumed, the pin is down and the line is quiet")
    }
  }

  func testInterruptMasksHoldThePinUntilUnmasked() throws {
    let rig = try XCTUnwrap(NVMePCIRig(line: 2))
    let machine = rig.machine
    let lines = Recorder<Int>()
    let sequences = Recorder<UInt64>()
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        lines.append(line)
        sequences.append(interrupt.sequence)
      }
    }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(machine.enableLine(2, target: 0, trigger: .level))
      rig.enable()
      rig.createIOQueues(vector: 0)
      // Drain the admin completions' pin deliveries, as the level test
      // does, so vector 0 is quiet before the I/O completion arrives.
      rig.ringCompletionHead(0, head: 2)
      var completed = 0
      func drain() {
        machine.pollInterrupts()
        while completed < sequences.count {
          _ = machine.completeLine(2, sequence: sequences.values[completed])
          completed += 1
          machine.pollInterrupts()
        }
      }
      drain()
      let before = lines.count

      // Mask the I/O completion queue's vector before it completes. Both
      // mask registers read the controller's current mask, not the value
      // last written to either one.
      rig.store(0x0C, 1)
      XCTAssertEqual(rig.load(0x0C) & 0x1, 0x1)
      XCTAssertEqual(rig.load(0x10) & 0x1, 0x1)
      writeOneBlock(rig, slot: 0, cid: 1)
      rig.settle()
      machine.pollInterrupts()
      XCTAssertEqual(lines.count, before, "a masked vector sets no interrupt status")
      XCTAssertEqual(rig.completion(qid: 1, slot: 0).cid, 1,
        "the completion is in memory whether or not its interrupt is masked")

      // Unmasking the vector while its completion is still unacknowledged
      // is itself the edge: the pin rises now, without another command.
      rig.store(0x10, 1)
      XCTAssertEqual(rig.load(0x0C) & 0x1, 0)
      machine.pollInterrupts()
      XCTAssertEqual(lines.count, before + 1, "unmasking asserts the still-unconsumed vector")
      XCTAssertEqual(lines.values.last, 2)

      rig.ringCompletionHead(1, head: 1)
      XCTAssertTrue(machine.completeLine(2, sequence: sequences.values.last!))
      machine.pollInterrupts()
      XCTAssertEqual(lines.count, before + 1, "consumed, the interrupt is quiet")
    }
  }

  func testDMAFollowsTheRequesterIdentityTheKernelEnumerated() throws {
    // A controller the IOMMU was never told about cannot move data: the
    // write ends in a data transfer error and the unit records nothing,
    // because no device of that identity ever attached.
    let kernel = try PCIKernel()
    let unit = try XCTUnwrap(HostedIOMMU())
    let controller = try XCTUnwrap(
      HostedNVMeController(
        machine: kernel.machine, memoryAccess: unit,
        namespaces: [HostedNVMeNamespaceDescription(blocks: 256)!],
        queueCapacity: 4, executionTicks: 1_000))
    let description = try XCTUnwrap(controller.functionDescription())
    let port = try XCTUnwrap(kernel.bridge.addRootPort(device: 0, interruptLine: 3))
    let endpoint = try XCTUnwrap(kernel.bridge.insert(description, below: port))
    controller.attach(to: endpoint)
    kernel.settle()
    kernel.machine.run(cpu: 0) {
      _ = kernel.enumerate()
      kernel.open(port.address!, base: 0x9000_0000, megabytes: 1)
      kernel.write(endpoint.address!, 0x10, 0x9000_0000)
      kernel.write(endpoint.address!, 0x14, 0)
      kernel.write(endpoint.address!, 0x04, 0x06, width: 2)
    }
    // The DMA domain is attached under a different identity than the
    // function's requester slot: nothing the controller does reaches it.
    let memory = NVMeMemory(4, alignment: unit.pageBytes)
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 0xFFFF, to: domain))
    let granule = UInt64(unit.pageBytes)
    let iovaBase = (UInt64(16 * 4096) + granule - 1) / granule * granule
    XCTAssertTrue(
      unit.map(domain, address: iovaBase, host: memory.base,
        pageCount: memory.byteCount / unit.pageBytes,
        access: [.deviceRead, .deviceWrite]))
    func iova(_ page: Int) -> UInt64 { iovaBase + UInt64(page) * 4096 }
    func store(_ offset: UInt64, _ value: UInt64, width: Int = 4) {
      kernel.store(0x9000_0000 + offset, value, width: width)
    }
    store(0x24, 63 << 16 | 63)
    store(0x28, iova(0), width: 8)
    store(0x30, iova(1), width: 8)
    store(0x14, 1 | 6 << 16 | 4 << 20)
    _ = kernel.machine.advanceCounter(by: 600)
    XCTAssertEqual(kernel.load(0x9000_0000 + 0x1C) & 1, 1)
    // An identify command: its data page write cannot complete.
    let offset = 0
    memory.put32(offset, 0x06 | 7 << 16)
    memory.put64(offset + 24, iova(2))
    memory.put32(offset + 40, 1)
    store(0x1000, 1)
    _ = kernel.machine.advanceCounter(by: 2_000)
    _ = kernel.load(0x9000_0000 + 0x1C)
    // The unit refused every access of the wrong identity: nothing was
    // delivered, and the controller counted the completion it could not
    // write. With the right identity the same driver flow completes (the
    // other tests of this suite rely on it).
    XCTAssertEqual(memory.dword(1 * 4096 + 12), 0,
      "no completion ever reached memory the device may not touch")
    XCTAssertGreaterThan(controller.lostCompletionCount, 0,
      "the controller counted the completion the unit refused")
  }
}
