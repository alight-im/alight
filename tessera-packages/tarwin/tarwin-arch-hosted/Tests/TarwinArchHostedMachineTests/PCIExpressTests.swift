import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A device model for the PCI Express tests and benchmarks: a file of registers that knows when it was reset.
final class PCICard: HostedDeviceRegisters, @unchecked Sendable {
  private let lock = HostMonitor()
  private var words: [UInt64: UInt64] = [:]
  private var kinds: [HostedPCIResetKind] = []

  var resets: [HostedPCIResetKind] { lock.withLock { kinds } }
  func wasReset(_ kind: HostedPCIResetKind) {
    lock.withLock {
      kinds.append(kind)
      words.removeAll()
    }
  }

  func load(offset: UInt64, width: Int) -> UInt64 { lock.withLock { words[offset] ?? offset } }
  func store(offset: UInt64, width: Int, value: UInt64) { lock.withLock { words[offset] = value } }
}

/// The kernel's side: configuration space through ECAM and device memory
/// through the bridge's aperture, both mapped as device memory.
struct PCIKernel {
  let machine: HostedMachine
  let bridge: HostedPCIHostBridge
  let ecam: UInt64
  let aperture: UInt64

  static let recovery: UInt64 = 100_000_000

  init(lines: Int = 4, vectors: Int = 16, lastBus: UInt8 = 15) throws {
    machine = try XCTUnwrap(
      HostedMachine(
        cpuCount: 1, lineCount: lines, messageVectorCount: vectors, counter: .manual(start: 0)))
    bridge = try XCTUnwrap(
      HostedPCIHostBridge(
        machine: machine, lastBus: lastBus, memoryBase: 0x8000_0000, memoryBytes: 0x4000_0000))
    ecam = try XCTUnwrap(
      machine.mapDeviceMemory(bridge.configuration, byteCount: bridge.configurationBytes)
    ).base
    let window = try XCTUnwrap(bridge.memoryWindow(at: 0x8000_0000, byteCount: 0x4000_0000))
    aperture = try XCTUnwrap(machine.mapDeviceMemory(window, byteCount: 0x4000_0000)).base
  }

  func settle() { machine.advanceCounter(by: Self.recovery) }

  private func at(_ a: HostedPCIAddress, _ register: UInt64) -> UInt64 {
    ecam + (UInt64(a.bus) << 20 | UInt64(a.device) << 15 | UInt64(a.function) << 12 | register)
  }
  func read(_ a: HostedPCIAddress, _ register: UInt64, width: Int = 4) -> UInt32 {
    UInt32(truncatingIfNeeded: machine.mmioLoad(at(a, register), width: width) ?? 0xDEAD_DEAD)
  }
  func write(_ a: HostedPCIAddress, _ register: UInt64, _ value: UInt32, width: Int = 4) {
    XCTAssertTrue(machine.mmioStore(UInt64(value), to: at(a, register), width: width))
  }
  func load(_ busAddress: UInt64, width: Int = 4) -> UInt64 {
    machine.mmioLoad(aperture + busAddress - 0x8000_0000, width: width) ?? 0xDEAD_DEAD
  }
  func store(_ busAddress: UInt64, _ value: UInt64, width: Int = 4) {
    XCTAssertTrue(machine.mmioStore(value, to: aperture + busAddress - 0x8000_0000, width: width))
  }

  /// Depth-first enumeration that numbers the buses as it goes. Returns
  /// the vendor and device identifiers found at each address.
  func enumerate() -> [HostedPCIAddress: UInt32] {
    var found: [HostedPCIAddress: UInt32] = [:]
    var next: UInt8 = 0
    scan(bus: 0, next: &next, found: &found)
    return found
  }

  private func scan(bus: UInt8, next: inout UInt8, found: inout [HostedPCIAddress: UInt32]) {
    for device in UInt8(0)..<32 {
      var functions: UInt8 = 1
      var function: UInt8 = 0
      while function < functions {
        let a = HostedPCIAddress(bus: bus, device: device, function: function)
        let identity = read(a, 0)
        if identity & 0xFFFF != 0xFFFF {
          found[a] = identity
          let header = read(a, 0x0E, width: 1)
          if function == 0, header & 0x80 != 0 { functions = 8 }
          if header & 0x7F == 1 {
            next += 1
            write(a, 0x18, UInt32(bus), width: 1)
            write(a, 0x19, UInt32(next), width: 1)
            write(a, 0x1A, 0xFF, width: 1)
            scan(bus: next, next: &next, found: &found)
            write(a, 0x1A, UInt32(next), width: 1)
          }
        }
        function += 1
      }
    }
  }

  /// Opens a port's memory window over `base ..< base + 1 MiB * megabytes`
  /// and lets it pass memory and requests.
  func open(_ port: HostedPCIAddress, base: UInt64, megabytes: UInt64) {
    write(port, 0x20, UInt32(base >> 16), width: 2)
    write(port, 0x22, UInt32((base + (megabytes << 20) - 1) >> 16) & 0xFFF0, width: 2)
    write(port, 0x04, 0x06, width: 2)
  }
}

func pciCard(
  _ model: PCICard, device: UInt16 = 0x1000, barBytes: UInt64 = 0x1000, wide: Bool = false,
  messages: Int = 0, table: Int = 0, line: Int? = nil, keepsState: Bool = false
) -> HostedPCIFunctionDescription {
  var description = HostedPCIFunctionDescription(vendor: 0x1AF4, device: device, classCode: 0x01_0802)
  description.bars[0] = HostedPCIBar(byteCount: barBytes, registers: model, is64Bit: wide)
  description.messageVectors = messages
  description.messageTableVectors = table
  description.messageTableBar = wide ? 2 : 1
  description.interruptLine = line
  description.keepsStateInLowPower = keepsState
  description.onReset = { model.wasReset($0) }
  return description
}

/// The PCI Express hierarchy the device layer enumerates and drives
/// (sections 19.1, 19.2 and 19.6).
final class PCIExpressTests: XCTestCase {
  func testEnumerationFindsEveryFunctionOnceItsBusIsNumbered() throws {
    let kernel = try PCIKernel()
    let bridge = kernel.bridge
    let first = try XCTUnwrap(bridge.addRootPort(device: 1))
    let second = try XCTUnwrap(bridge.addRootPort(device: 2))
    XCTAssertNil(bridge.addRootPort(device: 2), "the place is taken")
    let integrated = try XCTUnwrap(
      bridge.addIntegratedEndpoint(pciCard(PCICard(), device: 0x2000), device: 3))
    let down = try XCTUnwrap(bridge.insertSwitch(below: first, downstreamPorts: 3))
    XCTAssertNil(bridge.insert(pciCard(PCICard()), below: first), "the slot holds a switch")
    let behindSwitch = try XCTUnwrap(bridge.insert(pciCard(PCICard(), device: 0x3000), below: down[2]))
    let zero = try XCTUnwrap(bridge.insert(pciCard(PCICard(), device: 0x4000), below: second))
    let five = try XCTUnwrap(bridge.insert(pciCard(PCICard(), device: 0x4005), below: second, function: 5))
    XCTAssertNil(bridge.insert(pciCard(PCICard()), below: second, function: 5))
    kernel.settle()

    kernel.machine.run(cpu: 0) {
      // Before any bus is numbered only the root bus answers.
      XCTAssertEqual(kernel.read(HostedPCIAddress(bus: 1, device: 0, function: 0), 0), 0xFFFF_FFFF)
      let found = kernel.enumerate()
      XCTAssertEqual(found.count, 2 + 1 + 4 + 1 + 2, "ports, switch ports and endpoints")
      for endpoint in [integrated, behindSwitch, zero, five] {
        let address = endpoint.address!
        XCTAssertNotNil(found[address])
        XCTAssertEqual(kernel.read(address, 0x0A, width: 2), 0x0108, "the class it was made with")
      }
      XCTAssertEqual(found[behindSwitch.address!], 0x3000_1AF4)
      XCTAssertEqual(found[five.address!], 0x4005_1AF4)
      XCTAssertEqual(five.address?.function, 5)
      XCTAssertEqual(five.address?.bus, zero.address?.bus)
      XCTAssertNotEqual(behindSwitch.address?.bus, zero.address?.bus)
      // The same registers through the enumeration interface.
      var access = HostedPCIConfigurationAccess(bridge: bridge)
      let requester = behindSwitch.address!.requester
      XCTAssertEqual(access.read32(segment: 0, requester: requester, offset: 0), 0x3000_1AF4)
      XCTAssertEqual(access.read32(segment: 1, requester: requester, offset: 0), 0xFFFF_FFFF)
      XCTAssertEqual(access.read32(segment: 0, requester: requester &+ 8, offset: 0), 0xFFFF_FFFF)

      // Taking a port's bus number away cuts off what is below it.
      let port = second.address!
      let child = zero.address!
      let before = bridge.unclaimedAccessCount
      kernel.write(port, 0x19, 0, width: 1)
      XCTAssertEqual(kernel.read(child, 0), 0xFFFF_FFFF)
      XCTAssertEqual(bridge.unclaimedAccessCount, before + 1)
    }
  }

  func testAWalkOfTheCapabilityListFindsWhatTheFunctionHas() throws {
    let kernel = try PCIKernel()
    let port = try XCTUnwrap(kernel.bridge.addRootPort(device: 0))
    let plain = try XCTUnwrap(kernel.bridge.insert(pciCard(PCICard()), below: port))
    let rich = try XCTUnwrap(
      kernel.bridge.insert(pciCard(PCICard(), messages: 4, table: 8), below: port, function: 1))
    kernel.settle()
    kernel.machine.run(cpu: 0) {
      _ = kernel.enumerate()
      func capabilities(_ a: HostedPCIAddress) -> Set<UInt32> {
        var seen: Set<UInt32> = []
        XCTAssertNotEqual(kernel.read(a, 0x06, width: 2) & 0x10, 0)
        var pointer = UInt64(kernel.read(a, 0x34, width: 1))
        while pointer != 0, seen.count < 48 {
          seen.insert(kernel.read(a, pointer, width: 1))
          pointer = UInt64(kernel.read(a, pointer + 1, width: 1))
        }
        return seen
      }
      XCTAssertEqual(capabilities(plain.address!), [0x01, 0x10])
      XCTAssertEqual(capabilities(rich.address!), [0x01, 0x05, 0x11, 0x10])
      XCTAssertEqual(capabilities(port.address!), [0x01, 0x05, 0x10])
      // Registers past the ones the function has read as zero.
      XCTAssertEqual(kernel.read(rich.address!, 0x100), 0, "no extended capabilities")
    }
  }

  func testABaseAddressRegisterDecodesWhereTheKernelPutsIt() throws {
    let kernel = try PCIKernel()
    let bridge = kernel.bridge
    let port = try XCTUnwrap(bridge.addRootPort(device: 0))
    let model = PCICard()
    let other = PCICard()
    let endpoint = try XCTUnwrap(bridge.insert(pciCard(model, barBytes: 0x4000, wide: true), below: port))
    let sibling = try XCTUnwrap(bridge.insert(pciCard(other, barBytes: 0x1000), below: port, function: 1))
    kernel.settle()
    kernel.machine.run(cpu: 0) {
      _ = kernel.enumerate()
      let a = endpoint.address!
      let b = sibling.address!
      // Sizing: all ones in, the size mask out.
      kernel.write(a, 0x10, 0xFFFF_FFFF)
      kernel.write(a, 0x14, 0xFFFF_FFFF)
      XCTAssertEqual(kernel.read(a, 0x10), 0xFFFF_C004, "16 KiB, 64-bit")
      XCTAssertEqual(kernel.read(a, 0x14), 0xFFFF_FFFF)
      kernel.write(b, 0x10, 0xFFFF_FFFF)
      XCTAssertEqual(kernel.read(b, 0x10), 0xFFFF_F000, "4 KiB, 32-bit")
      kernel.write(b, 0x14, 0xFFFF_FFFF)
      XCTAssertEqual(kernel.read(b, 0x14), 0, "no register there")

      kernel.write(a, 0x10, 0x9000_4000)
      kernel.write(a, 0x14, 0)
      kernel.write(b, 0x10, 0x9000_8000)
      // Nothing decodes until memory space is enabled and the port passes it.
      XCTAssertEqual(kernel.load(0x9000_4010), 0xFFFF_FFFF)
      kernel.write(a, 0x04, 0x02, width: 2)
      kernel.write(b, 0x04, 0x02, width: 2)
      XCTAssertEqual(kernel.load(0x9000_4010), 0xFFFF_FFFF, "the port's window is closed")
      kernel.open(port.address!, base: 0x9000_0000, megabytes: 1)
      XCTAssertEqual(kernel.load(0x9000_4010), 0x10, "the register at that offset")
      XCTAssertEqual(kernel.load(0x9000_7FF8, width: 8), 0x3FF8)
      kernel.store(0x9000_4020, 0xABCD)
      XCTAssertEqual(model.load(offset: 0x20, width: 4), 0xABCD)
      kernel.store(0x9000_8020, 0x1234)
      XCTAssertEqual(other.load(offset: 0x20, width: 4), 0x1234)
      XCTAssertEqual(kernel.load(0x9000_9000), 0xFFFF_FFFF, "past the end of both")
      XCTAssertEqual(kernel.load(0x9010_4010), 0xFFFF_FFFF)

      // Moving the register moves the device.
      kernel.write(a, 0x10, 0x9002_0000)
      XCTAssertEqual(kernel.load(0x9000_4020), 0xFFFF_FFFF)
      XCTAssertEqual(kernel.load(0x9002_0020), 0xABCD)
      // Outside the port's window it is cut off, wherever it sits.
      kernel.write(a, 0x10, 0x9010_0000)
      XCTAssertEqual(kernel.load(0x9010_0020), 0xFFFF_FFFF)
      kernel.write(a, 0x10, 0x9002_0000)

      // Two registers on one address: neither answers, and it is counted.
      let conflicts = bridge.conflictingAccessCount
      kernel.write(b, 0x10, 0x9002_1000)
      XCTAssertEqual(kernel.load(0x9002_1020), 0xFFFF_FFFF)
      kernel.store(0x9002_1020, 0x5555)
      XCTAssertEqual(bridge.conflictingAccessCount, conflicts + 2)
      XCTAssertEqual(kernel.load(0x9002_0020), 0xABCD, "outside the overlap")
      kernel.write(b, 0x10, 0x9000_8000)
      XCTAssertEqual(kernel.load(0x9002_1020), 0x1020, "the store did not arrive")

      // Memory space off again.
      kernel.write(a, 0x04, 0, width: 2)
      XCTAssertEqual(kernel.load(0x9002_0020), 0xFFFF_FFFF)
      XCTAssertEqual(kernel.load(0x9000_8020), 0x1234, "the sibling is its own function")
    }
  }

  /// Brings one endpoint with an MSI-X table up at 0x9000_0000 (registers)
  /// and 0x9000_2000 (table) below a root port.
  private func bringUp(
    _ kernel: PCIKernel, _ description: HostedPCIFunctionDescription
  ) throws -> (port: HostedPCIFunction, endpoint: HostedPCIFunction) {
    let port = try XCTUnwrap(kernel.bridge.addRootPort(device: 0, interruptLine: 3))
    let endpoint = try XCTUnwrap(kernel.bridge.insert(description, below: port))
    kernel.settle()
    kernel.machine.run(cpu: 0) {
      _ = kernel.enumerate()
      kernel.open(port.address!, base: 0x9000_0000, megabytes: 1)
      kernel.write(endpoint.address!, 0x10, 0x9000_0000)
      kernel.write(endpoint.address!, 0x14, 0x9000_2000)
      kernel.write(endpoint.address!, 0x04, 0x02, width: 2)
    }
    return (port, endpoint)
  }

  func testTableMessagesArriveWhereTheKernelRoutedThem() throws {
    let kernel = try PCIKernel()
    let machine = kernel.machine
    let (_, endpoint) = try bringUp(kernel, pciCard(PCICard(), table: 70))
    let slot = try XCTUnwrap(endpoint.messageSlot)
    let vectors = try XCTUnwrap(machine.allocateMessageVectors(slot: slot, count: 3, target: 0))
    let foreign = try XCTUnwrap(machine.allocateMessageVectors(slot: slot + 1, count: 1, target: 0))
    let seen = Recorder<Int>()
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        seen.append(line)
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
    }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      let a = endpoint.address!
      let table: UInt64 = 0x9000_2000
      func program(_ entry: UInt64, address: UInt64, vector: Int) {
        kernel.store(table + 16 * entry, address, width: 8)
        kernel.store(table + 16 * entry + 8, UInt64(vector))
      }
      XCTAssertEqual(kernel.read(a, 0x72, width: 2) & 0x7FF, 69, "the table's size")
      XCTAssertEqual(kernel.read(a, 0x74), 1, "the table opens its own register")
      XCTAssertEqual(kernel.read(a, 0x78) & 7, 1, "which holds the pending bits too")
      let pending = table + UInt64(kernel.read(a, 0x78) & ~7)
      XCTAssertEqual(kernel.load(table + 12), 1, "entries start masked")
      XCTAssertEqual(endpoint.signalMessage(0), .dropped, "MSI-X is not enabled")
      program(0, address: HostedPCIHostBridge.messageAddress, vector: vectors[0])
      program(1, address: HostedPCIHostBridge.messageAddress, vector: vectors[1])
      program(65, address: HostedPCIHostBridge.messageAddress, vector: vectors[2])
      program(2, address: HostedPCIHostBridge.messageAddress, vector: foreign[0])
      program(3, address: 0xFEC0_0000, vector: vectors[0])
      XCTAssertEqual(kernel.load(table + 16, width: 8), HostedPCIHostBridge.messageAddress)
      kernel.write(a, 0x72, 0x8000, width: 2)
      XCTAssertEqual(endpoint.signalMessage(0), .dropped, "it may not master the bus")
      kernel.write(a, 0x04, 0x06, width: 2)
      XCTAssertTrue(endpoint.canMaster)

      // Masked entries hold their message as a pending bit.
      XCTAssertEqual(endpoint.signalMessage(0), .pending)
      XCTAssertEqual(endpoint.signalMessage(65), .pending)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 0)
      XCTAssertEqual(kernel.load(pending, width: 8), 1, "pending bit 0")
      XCTAssertEqual(kernel.load(pending + 8), 2, "pending bit 65")
      kernel.store(table + 12, 0)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [vectors[0]], "sent when unmasked, once")
      XCTAssertEqual(kernel.load(pending, width: 8), 0)

      for entry in [1, 2, 3, 65] as [UInt64] { kernel.store(table + 16 * entry + 12, 0) }
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [vectors[0], vectors[2]])
      XCTAssertEqual(endpoint.signalMessage(1), .sent)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.last, vectors[1])
      XCTAssertEqual(endpoint.signalMessage(70), .dropped, "past the table")

      // A vector the kernel gave another device is refused by remapping.
      let blocked = machine.blockedMessageCount
      XCTAssertEqual(endpoint.signalMessage(2), .sent)
      XCTAssertEqual(machine.blockedMessageCount, blocked + 1)
      // An address that is not the interrupt controller's goes nowhere.
      XCTAssertEqual(endpoint.signalMessage(3), .sent)
      XCTAssertEqual(kernel.bridge.strayMessageCount, 1)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 3)

      // The function mask holds everything back until it is lifted.
      kernel.write(a, 0x72, 0xC000, width: 2)
      XCTAssertEqual(endpoint.signalMessage(1), .pending)
      XCTAssertEqual(endpoint.signalMessage(1), .pending)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 3)
      kernel.write(a, 0x72, 0x8000, width: 2)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.last, vectors[1])
      XCTAssertEqual(seen.count, 4)
    }
  }

  func testMessagesWithoutATableUseTheCapabilitysOwnRegisters() throws {
    let kernel = try PCIKernel()
    let machine = kernel.machine
    let (_, endpoint) = try bringUp(kernel, pciCard(PCICard(), messages: 8))
    let slot = try XCTUnwrap(endpoint.messageSlot)
    // Eight vectors in a row, as a multiple-message block must be.
    let block = try XCTUnwrap(machine.allocateMessageVectors(slot: slot, count: 8, target: 0)).sorted()
    let base = try XCTUnwrap(block.first { $0 % 4 == 0 && block.contains($0 + 3) })
    let seen = Recorder<Int>()
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        seen.append(line)
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
    }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      let a = endpoint.address!
      XCTAssertEqual(kernel.read(a, 0x52, width: 2) >> 1 & 7, 3, "eight vectors offered")
      kernel.write(a, 0x54, UInt32(HostedPCIHostBridge.messageAddress))
      kernel.write(a, 0x58, 0)
      kernel.write(a, 0x5C, UInt32(base), width: 2)
      kernel.write(a, 0x04, 0x06, width: 2)
      XCTAssertEqual(endpoint.signalMessage(0), .dropped, "not enabled")
      // Enabled with four of the eight.
      kernel.write(a, 0x52, 0x21, width: 2)
      XCTAssertEqual(endpoint.signalMessage(3), .sent)
      XCTAssertEqual(endpoint.signalMessage(4), .dropped, "outside what was enabled")
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [base + 3])
      kernel.write(a, 0x60, 0b0010)
      XCTAssertEqual(endpoint.signalMessage(1), .pending)
      XCTAssertEqual(kernel.read(a, 0x64), 0b0010)
      XCTAssertEqual(endpoint.signalMessage(0), .sent)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [base + 3, base])
      kernel.write(a, 0x60, 0)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [base + 3, base, base + 1])
      XCTAssertEqual(kernel.read(a, 0x64), 0)
    }
  }

  func testTheInterruptPinDrivesItsLineWhileTheKernelLetsIt() throws {
    let kernel = try PCIKernel()
    let machine = kernel.machine
    let (_, endpoint) = try bringUp(kernel, pciCard(PCICard(), messages: 1, line: 2))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    XCTAssertTrue(machine.enableLine(2, target: 0, trigger: .level))
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      /// Ends the interrupt in service, so the line can be taken again.
      func complete() {
        XCTAssertTrue(machine.completeLine(2, sequence: seen.values[seen.count - 1].sequence))
      }
      let a = endpoint.address!
      XCTAssertEqual(kernel.read(a, 0x3D, width: 1), 1, "pin A")
      XCTAssertEqual(kernel.read(a, 0x06, width: 2) & 0x08, 0)
      XCTAssertTrue(endpoint.setInterruptPin(asserted: true))
      XCTAssertNotEqual(kernel.read(a, 0x06, width: 2) & 0x08, 0, "interrupt status")
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 1)
      XCTAssertEqual(seen.values[0].source, .line(2))
      complete()
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 2, "a level is delivered again until it goes")

      // Interrupt disable silences the line, not the status bit.
      kernel.write(a, 0x04, 0x0402, width: 2)
      complete()
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 2)
      XCTAssertNotEqual(kernel.read(a, 0x06, width: 2) & 0x08, 0)
      kernel.write(a, 0x04, 0x0002, width: 2)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 3)
      // So does moving the function to messages.
      kernel.write(a, 0x52, 0x01, width: 2)
      complete()
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 3)
      kernel.write(a, 0x52, 0x00, width: 2)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 4, "back on its pin")
      endpoint.setInterruptPin(asserted: false)
      complete()
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 4)
      XCTAssertEqual(kernel.read(a, 0x06, width: 2) & 0x08, 0)
    }
    let plain = try XCTUnwrap(kernel.bridge.addIntegratedEndpoint(pciCard(PCICard()), device: 9))
    XCTAssertFalse(plain.setInterruptPin(asserted: true), "no pin")
    var bad = pciCard(PCICard())
    bad.interruptLine = 99
    XCTAssertNil(kernel.bridge.addIntegratedEndpoint(bad, device: 10), "not a line of the machine")
  }

  func testHotPlugIsReportedAndARemovedCardAnswersNothing() throws {
    let kernel = try PCIKernel()
    let machine = kernel.machine
    let bridge = kernel.bridge
    let port = try XCTUnwrap(bridge.addRootPort(device: 4))
    let slot = bridge.messageSlot(requester: port.address!.requester)
    let vector = try XCTUnwrap(machine.allocateMessageVectors(slot: slot, count: 1, target: 0))[0]
    let seen = Recorder<Int>()
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        seen.append(line)
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
    }
    let model = PCICard()
    var endpoint: HostedPCIFunction?
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      _ = kernel.enumerate()
      let p = port.address!
      XCTAssertNotEqual(kernel.read(p, 0x94) & 0x60, 0, "hot-plug capable, surprise")
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x40, 0, "the slot is empty")
      XCTAssertEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0, "no link")
      kernel.write(p, 0x54, UInt32(HostedPCIHostBridge.messageAddress))
      kernel.write(p, 0x5C, UInt32(vector), width: 2)
      kernel.write(p, 0x52, 0x01, width: 2)
      kernel.write(p, 0x04, 0x06, width: 2)
      // Presence and link changes, hot-plug interrupt.
      kernel.write(p, 0x98, 0x1028, width: 2)

      endpoint = bridge.insert(pciCard(model, table: 4), below: port)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [vector], "one message for the event")
      var status = kernel.read(p, 0x9A, width: 2)
      XCTAssertEqual(status & 0x148, 0x48, "present and presence changed; the link is training")
      XCTAssertEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0, "no link yet")
      kernel.write(p, 0x9A, 0x08, width: 2)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x148, 0x40, "the presence change is acknowledged")

      // The link takes its training time. Its own change is a second event
      // once the first has been acknowledged.
      machine.advanceCounter(by: bridge.timing.linkTrainingTicks - 1)
      XCTAssertEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0)
      machine.advanceCounter(by: 1)
      status = kernel.read(p, 0x9A, width: 2)
      XCTAssertEqual(status & 0x148, 0x140, "present, with only the link change still latched")
      XCTAssertNotEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0, "link up")
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [vector, vector])
      kernel.write(p, 0x9A, 0x100, width: 2)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x148, 0x40, "the link change is acknowledged")

      // The card needs the rest of its recovery time before it answers.
      let child = HostedPCIAddress(bus: p.bus + 1, device: 0, function: 0)
      XCTAssertEqual(kernel.read(child, 0), 0xFFFF_FFFF)
      XCTAssertEqual(bridge.prematureAccessCount, 1)
      machine.advanceCounter(by: PCIKernel.recovery - bridge.timing.linkTrainingTicks - 1)
      XCTAssertEqual(kernel.read(child, 0), 0xFFFF_FFFF)
      machine.advanceCounter(by: 1)
      XCTAssertEqual(kernel.read(child, 0), 0x1000_1AF4)
      XCTAssertEqual(bridge.prematureAccessCount, 2)

      kernel.open(p, base: 0x9000_0000, megabytes: 1)
      kernel.write(child, 0x10, 0x9000_0000)
      kernel.write(child, 0x04, 0x06, width: 2)
      kernel.store(0x9000_0040, 77)
      XCTAssertEqual(kernel.load(0x9000_0040), 77)
      XCTAssertTrue(endpoint!.canMaster)

      // Pulled out without warning.
      XCTAssertEqual(bridge.remove(below: port), 1)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [vector, vector, vector])
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x148, 0x108, "gone, both changes latched")
      XCTAssertEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0)
      XCTAssertEqual(kernel.read(child, 0), 0xFFFF_FFFF)
      XCTAssertEqual(kernel.load(0x9000_0040), 0xFFFF_FFFF)
      kernel.store(0x9000_0040, 78)
      XCTAssertEqual(model.load(offset: 0x40, width: 4), 77, "a store to a removed card is lost")
      XCTAssertFalse(endpoint!.isPresent)
      XCTAssertNil(endpoint!.address)
      XCTAssertFalse(endpoint!.canMaster)
      XCTAssertEqual(endpoint!.signalMessage(0), .dropped)
      XCTAssertEqual(bridge.remove(below: port), 0, "nothing left to remove")

      // An event that is latched but not asked for does not interrupt.
      kernel.write(p, 0x9A, 0x108, width: 2)
      kernel.write(p, 0x98, 0x0020, width: 2)
      XCTAssertNotNil(bridge.insert(pciCard(PCICard()), below: port))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 3)
      // Asking for it while it is latched does.
      kernel.write(p, 0x98, 0x0028, width: 2)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 4)
    }
  }

  func testAddingAnotherFunctionDoesNotRestartItsCardsLink() throws {
    let kernel = try PCIKernel()
    let bridge = kernel.bridge
    let port = try XCTUnwrap(bridge.addRootPort(device: 5))
    XCTAssertNotNil(bridge.insert(pciCard(PCICard()), below: port, function: 0))
    kernel.machine.advanceCounter(by: bridge.timing.linkTrainingTicks / 2)
    XCTAssertNotNil(bridge.insert(pciCard(PCICard()), below: port, function: 1))

    let address = port.address!
    kernel.machine.advanceCounter(by: bridge.timing.linkTrainingTicks / 2 - 1)
    XCTAssertEqual(kernel.read(address, 0x92, width: 2) & 0x2000, 0)
    kernel.machine.advanceCounter(by: 1)
    XCTAssertNotEqual(
      kernel.read(address, 0x92, width: 2) & 0x2000, 0,
      "the second function is part of the same insertion, not a new card")
  }

  func testAPortWithoutMessagesReportsHotPlugOnItsLine() throws {
    let kernel = try PCIKernel()
    let machine = kernel.machine
    let port = try XCTUnwrap(kernel.bridge.addRootPort(device: 0, interruptLine: 1))
    XCTAssertNil(kernel.bridge.addRootPort(device: 1, interruptLine: 44))
    let seen = Recorder<Int>()
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        seen.append(line)
        // Acknowledge the event, as a level needs.
        let status = kernel.read(port.address!, 0x9A, width: 2)
        kernel.write(port.address!, 0x9A, status, width: 2)
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
    }
    XCTAssertTrue(machine.enableLine(1, target: 0, trigger: .level))
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      kernel.write(port.address!, 0x98, 0x0028, width: 2)
      XCTAssertNotNil(kernel.bridge.insert(pciCard(PCICard()), below: port))
      machine.pollInterrupts()
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [1], "until it was acknowledged, and not after")
    }
  }

  func testResetsTakeAFunctionsStateAndItsTime() throws {
    let kernel = try PCIKernel()
    let machine = kernel.machine
    let bridge = kernel.bridge
    let model = PCICard()
    let (port, endpoint) = try bringUp(kernel, pciCard(model, table: 4))
    machine.run(cpu: 0) {
      let a = endpoint.address!
      kernel.write(a, 0x04, 0x06, width: 2)
      kernel.store(0x9000_2000 + 12, 0)
      kernel.store(0x9000_0100, 9)
      XCTAssertNotEqual(kernel.read(a, 0x84) & 0x1000_0000, 0, "function-level reset offered")

      // Function-level reset.
      kernel.write(a, 0x88, 0x8000, width: 2)
      XCTAssertEqual(model.resets, [.functionLevel])
      XCTAssertEqual(endpoint.resetCount, 1)
      XCTAssertFalse(endpoint.canMaster)
      let early = bridge.prematureAccessCount
      XCTAssertEqual(kernel.read(a, 0x04, width: 2), 0xFFFF)
      kernel.write(a, 0x04, 0x06, width: 2)
      XCTAssertEqual(bridge.prematureAccessCount, early + 2, "too early, read and write")
      kernel.settle()
      XCTAssertEqual(kernel.read(a, 0x04, width: 2), 0, "the early write did nothing")
      XCTAssertEqual(kernel.read(a, 0x10), 0, "the address is gone")
      XCTAssertEqual(kernel.read(a, 0x88, width: 2) & 0x8000, 0, "the bit reads as zero")
      XCTAssertEqual(kernel.load(0x9000_0100), 0xFFFF_FFFF)
      kernel.write(a, 0x10, 0x9000_0000)
      kernel.write(a, 0x14, 0x9000_2000)
      kernel.write(a, 0x04, 0x06, width: 2)
      XCTAssertEqual(kernel.load(0x9000_0100), 0x100, "the model was reset too")
      XCTAssertEqual(kernel.load(0x9000_2000 + 12), 1, "table entries are masked again")

      // Secondary bus reset: cut off while it is held, reset when it ends.
      let p = port.address!
      kernel.write(p, 0x3E, 0x40, width: 2)
      XCTAssertEqual(model.resets, [.functionLevel, .secondaryBus])
      XCTAssertEqual(kernel.read(a, 0), 0xFFFF_FFFF, "held in reset")
      kernel.settle()
      XCTAssertEqual(kernel.read(a, 0), 0xFFFF_FFFF, "for as long as the bit is set")
      kernel.write(p, 0x3E, 0, width: 2)
      let before = bridge.prematureAccessCount
      XCTAssertEqual(kernel.read(a, 0), 0xFFFF_FFFF)
      XCTAssertEqual(bridge.prematureAccessCount, before + 1)
      kernel.settle()
      XCTAssertEqual(kernel.read(a, 0), 0x1000_1AF4)
      XCTAssertEqual(kernel.read(a, 0x10), 0)
      XCTAssertEqual(kernel.read(p, 0x19, width: 1), 1, "the port keeps its own registers")
    }
  }

  func testASecondaryBusResetReachesEverythingBelowASwitch() throws {
    let kernel = try PCIKernel()
    let bridge = kernel.bridge
    let port = try XCTUnwrap(bridge.addRootPort(device: 0))
    let down = try XCTUnwrap(bridge.insertSwitch(below: port, downstreamPorts: 2))
    let models = [PCICard(), PCICard()]
    let ends = try (0..<2).map { try XCTUnwrap(bridge.insert(pciCard(models[$0]), below: down[$0])) }
    kernel.settle()
    kernel.machine.run(cpu: 0) {
      XCTAssertEqual(kernel.enumerate().count, 6)
      let old = ends[1].address!
      kernel.write(port.address!, 0x3E, 0x40, width: 2)
      kernel.write(port.address!, 0x3E, 0, width: 2)
      kernel.settle()
      XCTAssertEqual(models.map(\.resets), [[.secondaryBus], [.secondaryBus]])
      XCTAssertEqual(kernel.read(old, 0), 0xFFFF_FFFF, "the switch lost its bus numbers")
      XCTAssertEqual(kernel.read(down[1].address!, 0x9A, width: 2) & 0x40, 0x40, "the card is still in")
      XCTAssertEqual(kernel.enumerate().count, 6, "and is found again")
      XCTAssertEqual(ends[1].address, old)
    }
  }

  func testPowerStatesStopAFunctionAndD3ToD0ResetsIt() throws {
    let kernel = try PCIKernel()
    let machine = kernel.machine
    let model = PCICard()
    let kept = PCICard()
    let (port, endpoint) = try bringUp(kernel, pciCard(model))
    let keeper = try XCTUnwrap(
      kernel.bridge.insert(pciCard(kept, keepsState: true), below: port, function: 1))
    kernel.settle()
    machine.run(cpu: 0) {
      let a = endpoint.address!
      let b = keeper.address!
      kernel.write(a, 0x04, 0x06, width: 2)
      kernel.write(b, 0x10, 0x9000_4000)
      kernel.write(b, 0x04, 0x06, width: 2)
      XCTAssertEqual(kernel.read(b, 0x44, width: 2) & 0x08, 0x08, "it says it keeps its state")
      XCTAssertEqual(kernel.read(a, 0x44, width: 2) & 0x08, 0)

      // D1 is not offered: nothing changes.
      kernel.write(a, 0x44, 1, width: 2)
      XCTAssertEqual(kernel.read(a, 0x44, width: 2) & 3, 0)
      XCTAssertEqual(kernel.load(0x9000_0010), 0x10)

      for address in [a, b] { kernel.write(address, 0x44, 3, width: 2) }
      let early = kernel.bridge.prematureAccessCount
      XCTAssertEqual(kernel.read(a, 0x44, width: 2), 0xFFFF, "inside the transition")
      XCTAssertEqual(kernel.bridge.prematureAccessCount, early + 1)
      machine.advanceCounter(by: PCIKernel.recovery / 10)
      XCTAssertEqual(kernel.read(a, 0x44, width: 2) & 3, 3)
      XCTAssertEqual(endpoint.lowPowerState, 3)
      XCTAssertEqual(kernel.load(0x9000_0010), 0xFFFF_FFFF, "memory is not decoded in D3hot")
      XCTAssertFalse(endpoint.canMaster)
      XCTAssertEqual(kernel.read(a, 0x10), 0x9000_0000, "configuration space still answers")

      for address in [a, b] { kernel.write(address, 0x44, 0, width: 2) }
      machine.advanceCounter(by: PCIKernel.recovery / 10)
      XCTAssertEqual(model.resets, [.powerState])
      XCTAssertEqual(kept.resets, [])
      XCTAssertEqual(kernel.read(a, 0x10), 0, "back in D0 with nothing")
      XCTAssertEqual(kernel.read(a, 0x04, width: 2), 0)
      XCTAssertEqual(kernel.read(b, 0x10), 0x9000_4000)
      XCTAssertEqual(kernel.load(0x9000_4010), 0x10, "the one that keeps its state is where it was")
      XCTAssertTrue(keeper.canMaster)
    }
  }

  func testTakingASlotsPowerAwayIsAColdResetOfWhatIsInIt() throws {
    let kernel = try PCIKernel()
    let bridge = kernel.bridge
    let port = try XCTUnwrap(bridge.addRootPort(device: 0, powerController: true))
    let fixed = try XCTUnwrap(bridge.addRootPort(device: 1))
    let model = PCICard()
    let endpoint = try XCTUnwrap(bridge.insert(pciCard(model), below: port))
    kernel.settle()
    kernel.machine.run(cpu: 0) {
      _ = kernel.enumerate()
      let p = port.address!
      let a = endpoint.address!
      XCTAssertNotEqual(kernel.read(p, 0x94) & 0x02, 0, "a power controller")
      XCTAssertEqual(kernel.read(fixed.address!, 0x94) & 0x02, 0)
      kernel.write(fixed.address!, 0x98, 0x0400, width: 2)
      XCTAssertEqual(kernel.read(fixed.address!, 0x98, width: 2) & 0x0400, 0, "nothing to switch")
      kernel.write(p, 0x9A, 0x108, width: 2)

      kernel.write(p, 0x98, 0x0400, width: 2)
      XCTAssertEqual(model.resets, [], "the power-off command is still executing")
      XCTAssertEqual(kernel.read(a, 0), 0x1000_1AF4, "power is applied until it completes")
      XCTAssertNotEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0, "link still up")
      kernel.machine.advanceCounter(by: bridge.timing.slotCommandTicks - 1)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0)
      XCTAssertEqual(kernel.read(a, 0), 0x1000_1AF4, "not yet")
      kernel.machine.advanceCounter(by: 1)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0x10, "the command completes")
      XCTAssertEqual(model.resets, [.cold])
      XCTAssertEqual(kernel.read(a, 0), 0xFFFF_FFFF, "no power, no answer")
      XCTAssertEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0, "link down")
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x148, 0x140, "still present; link changed")
      XCTAssertFalse(endpoint.canMaster)
      XCTAssertTrue(endpoint.isPresent)

      kernel.write(p, 0x9A, 0x10, width: 2)
      kernel.write(p, 0x98, 0, width: 2)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0, "the power-on command is executing")
      XCTAssertEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0)
      kernel.machine.advanceCounter(by: bridge.timing.slotCommandTicks)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0x10, "power is applied at completion")
      XCTAssertEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0, "the link trains again")
      kernel.machine.advanceCounter(by: bridge.timing.linkTrainingTicks)
      XCTAssertNotEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0)
      XCTAssertEqual(kernel.read(a, 0), 0xFFFF_FFFF, "not yet")
      kernel.settle()
      XCTAssertEqual(kernel.read(a, 0), 0x1000_1AF4)
      XCTAssertEqual(endpoint.resetCount, 1)
    }
  }

  func testASlotPowerFaultKeepsPowerOffUntilTheFaultClears() throws {
    let kernel = try PCIKernel()
    let bridge = kernel.bridge
    let port = try XCTUnwrap(bridge.addRootPort(device: 2, powerController: true))
    let model = PCICard()
    let endpoint = try XCTUnwrap(bridge.insert(pciCard(model), below: port))
    kernel.settle()
    kernel.machine.run(cpu: 0) {
      _ = kernel.enumerate()
      let p = port.address!
      let a = endpoint.address!
      XCTAssertEqual(kernel.read(a, 0), 0x1000_1AF4)

      XCTAssertTrue(bridge.injectSlotPowerFault(on: port))
      XCTAssertFalse(bridge.injectSlotPowerFault(on: port), "the fault is already present")
      XCTAssertEqual(model.resets, [.cold])
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x02, 0x02, "the fault is latched")
      XCTAssertEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0, "the link is down")
      XCTAssertEqual(kernel.read(a, 0), 0xFFFF_FFFF, "power is gone")

      // Software is still asking for power, but the faulting hardware does
      // not let the slot come back while the outside condition remains.
      kernel.machine.advanceCounter(by: PCIKernel.recovery + bridge.timing.linkTrainingTicks)
      XCTAssertEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0)
      XCTAssertEqual(kernel.read(a, 0), 0xFFFF_FFFF)

      XCTAssertTrue(bridge.clearSlotPowerFault(on: port))
      XCTAssertFalse(bridge.clearSlotPowerFault(on: port), "there is no second fault to clear")
      kernel.machine.advanceCounter(by: bridge.timing.linkTrainingTicks - 1)
      XCTAssertEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0)
      kernel.machine.advanceCounter(by: 1)
      XCTAssertNotEqual(kernel.read(p, 0x92, width: 2) & 0x2000, 0)
      XCTAssertEqual(kernel.read(a, 0), 0xFFFF_FFFF, "the card is still recovering")
      kernel.settle()
      XCTAssertEqual(kernel.read(a, 0), 0x1000_1AF4)

      // Clearing the hardware condition is not software acknowledging the
      // latched power-fault event.
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x02, 0x02)
      kernel.write(p, 0x9A, 0x02, width: 2)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x02, 0)
    }
  }

  func testWhatDoesNotMakeSenseIsRefused() throws {
    let kernel = try PCIKernel()
    let bridge = kernel.bridge
    let machine = kernel.machine
    XCTAssertNil(HostedPCIHostBridge(machine: machine, firstBus: 4, lastBus: 3, memoryBase: 0, memoryBytes: 1))
    XCTAssertNil(HostedPCIHostBridge(machine: machine, memoryBase: 0, memoryBytes: 0))
    XCTAssertNil(HostedPCIHostBridge(machine: machine, memoryBase: .max, memoryBytes: 2))
    XCTAssertNil(bridge.memoryWindow(at: 0x7FFF_F000, byteCount: 0x2000))
    XCTAssertNil(bridge.memoryWindow(at: 0xBFFF_F000, byteCount: 0x2000))
    XCTAssertNil(HostedPCIBar(byteCount: 24, registers: PCICard()))
    XCTAssertNil(HostedPCIBar(byteCount: 8, registers: PCICard()))
    XCTAssertNil(HostedPCIBar(byteCount: 1 << 32, registers: PCICard()))
    XCTAssertNotNil(HostedPCIBar(byteCount: 1 << 32, registers: PCICard(), is64Bit: true))

    let port = try XCTUnwrap(bridge.addRootPort(device: 0))
    var description = pciCard(PCICard(), wide: true)
    description.bars[1] = HostedPCIBar(byteCount: 4096, registers: PCICard())
    XCTAssertNil(bridge.insert(description, below: port), "inside the 64-bit register")
    description = pciCard(PCICard())
    description.bars[6] = HostedPCIBar(byteCount: 4096, registers: PCICard())
    XCTAssertNil(bridge.insert(description, below: port))
    description = pciCard(PCICard(), messages: 3)
    XCTAssertNil(bridge.insert(description, below: port), "not a power of two")
    description = pciCard(PCICard(), table: 2049)
    XCTAssertNil(bridge.insert(description, below: port))
    description = pciCard(PCICard(), table: 4)
    description.messageTableBar = 0
    XCTAssertNil(bridge.insert(description, below: port), "the table needs a register of its own")

    let other = try XCTUnwrap(
      HostedPCIHostBridge(machine: machine, segment: 1, memoryBase: 0, memoryBytes: 4096))
    XCTAssertNil(other.insert(pciCard(PCICard()), below: port), "another bridge's port")
    let endpoint = try XCTUnwrap(bridge.insert(pciCard(PCICard()), below: port))
    XCTAssertNil(bridge.insert(pciCard(PCICard()), below: endpoint), "not a port")
    XCTAssertNil(bridge.insertSwitch(below: port, downstreamPorts: 2), "the slot is taken")
    XCTAssertEqual(bridge.remove(below: port), 1)
    XCTAssertNil(bridge.insertSwitch(below: port, downstreamPorts: 33))
    XCTAssertNotEqual(
      bridge.messageSlot(requester: 8), other.messageSlot(requester: 8), "slots are per segment")

    kernel.machine.run(cpu: 0) {
      // Configuration space has no eight-byte accesses.
      let unclaimed = bridge.unclaimedAccessCount
      XCTAssertEqual(kernel.machine.mmioLoad(kernel.ecam, width: 8), .max)
      XCTAssertEqual(bridge.unclaimedAccessCount, unclaimed + 1)
    }
  }

  func testASlotControlCommandCompletesAfterItsCommandTime() throws {
    let kernel = try PCIKernel()
    let machine = kernel.machine
    let bridge = kernel.bridge
    let port = try XCTUnwrap(bridge.addRootPort(device: 6))
    let quiet = try XCTUnwrap(
      bridge.addRootPort(device: 7, slotFeatures: HostedPCISlotFeatures(noCommandCompleted: true)))
    let slot = bridge.messageSlot(requester: port.address!.requester)
    let vector = try XCTUnwrap(machine.allocateMessageVectors(slot: slot, count: 1, target: 0))[0]
    let seen = Recorder<Int>()
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        seen.append(line)
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
    }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      _ = kernel.enumerate()
      let p = port.address!
      kernel.write(p, 0x54, UInt32(HostedPCIHostBridge.messageAddress))
      kernel.write(p, 0x5C, UInt32(vector), width: 2)
      kernel.write(p, 0x52, 0x01, width: 2)
      kernel.write(p, 0x04, 0x06, width: 2)
      XCTAssertEqual(kernel.read(p, 0x94) & 0x4_0000, 0, "the slot reports command completion")
      XCTAssertNotEqual(kernel.read(quiet.address!, 0x94) & 0x4_0000, 0, "the other does not")

      // Arming command-completion and hot-plug interrupts is itself a
      // command. The completion takes the slot's command time and nothing
      // reports it early.
      let control = kernel.read(p, 0x98, width: 2)
      kernel.write(p, 0x98, control | 0x30, width: 2)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 0)
      machine.advanceCounter(by: bridge.timing.slotCommandTicks - 1)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0, "the command is still executing")
      machine.advanceCounter(by: 1)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0x10, "completed in its own time")
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [vector], "the completion interrupted once")
      kernel.write(p, 0x9A, 0x10, width: 2)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0, "write one to clear")

      // Lighting the attention indicator is a command of the same shape:
      // the field changes at once, the completion after its command time.
      let lit = (kernel.read(p, 0x98, width: 2) & ~0xC0) | 0x40
      kernel.write(p, 0x98, lit, width: 2)
      XCTAssertEqual(kernel.read(p, 0x98, width: 2) & 0xC0, 0x40, "the field is already written")
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0)
      machine.advanceCounter(by: bridge.timing.slotCommandTicks)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0x10)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [vector, vector])
      kernel.write(p, 0x9A, 0x10, width: 2)

      // Writing the same value is still a command: the write itself is
      // what the slot executes.
      kernel.write(p, 0x98, lit, width: 2)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0)
      machine.advanceCounter(by: bridge.timing.slotCommandTicks)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0x10, "even an unchanged write completes")
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [vector, vector, vector])
      kernel.write(p, 0x9A, 0x10, width: 2)

      // A slot without command-completion support never latches the event.
      let q = quiet.address!
      let quietControl = kernel.read(q, 0x98, width: 2)
      kernel.write(q, 0x98, (quietControl & ~0xC0) | 0x40, width: 2)
      machine.advanceCounter(by: 4 * bridge.timing.slotCommandTicks)
      XCTAssertEqual(kernel.read(q, 0x98, width: 2) & 0xC0, 0x40, "the command still executed")
      XCTAssertEqual(kernel.read(q, 0x9A, width: 2) & 0x10, 0, "but it is never reported")
    }
  }

  func testTheAttentionButtonIsAPressTheSlotReports() throws {
    let kernel = try PCIKernel()
    let machine = kernel.machine
    let bridge = kernel.bridge
    let port = try XCTUnwrap(bridge.addRootPort(device: 8))
    let buttonless = try XCTUnwrap(
      bridge.addRootPort(device: 9, slotFeatures: HostedPCISlotFeatures(attentionButton: false)))
    let fixed = try XCTUnwrap(bridge.addRootPort(device: 10, hotPlug: false))
    let slot = bridge.messageSlot(requester: port.address!.requester)
    let vector = try XCTUnwrap(machine.allocateMessageVectors(slot: slot, count: 1, target: 0))[0]
    let seen = Recorder<Int>()
    machine.setInterruptHandler { interrupt in
      if case .line(let line) = interrupt.source {
        seen.append(line)
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
    }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      _ = kernel.enumerate()
      let p = port.address!
      kernel.write(p, 0x54, UInt32(HostedPCIHostBridge.messageAddress))
      kernel.write(p, 0x5C, UInt32(vector), width: 2)
      kernel.write(p, 0x52, 0x01, width: 2)
      kernel.write(p, 0x04, 0x06, width: 2)
      XCTAssertNotEqual(kernel.read(p, 0x94) & 0x01, 0, "the slot capabilities name the button")
      XCTAssertEqual(kernel.read(buttonless.address!, 0x94) & 0x01, 0)

      // The press is on the empty slot, as an insertion request is. It
      // latches whether or not anyone is listening yet.
      XCTAssertTrue(bridge.pressAttentionButton(on: port))
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x01, 0x01)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 0, "the event is latched but not asked for")

      // Asking for it while it is latched interrupts.
      let control = kernel.read(p, 0x98, width: 2)
      kernel.write(p, 0x98, control | 0x21, width: 2)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [vector])
      kernel.write(p, 0x9A, 0x01, width: 2)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x01, 0, "write one to clear")

      // A second press is a new event; holding the latch down is not.
      XCTAssertTrue(bridge.pressAttentionButton(on: port))
      XCTAssertTrue(bridge.pressAttentionButton(on: port))
      machine.pollInterrupts()
      XCTAssertEqual(seen.values, [vector, vector], "one interrupt for the one new edge")
      kernel.write(p, 0x9A, 0x01, width: 2)

      // There is no button on a slot made without one, and no hot-plug on
      // a fixed port.
      XCTAssertFalse(bridge.pressAttentionButton(on: buttonless))
      XCTAssertEqual(kernel.read(buttonless.address!, 0x9A, width: 2) & 0x01, 0)
      XCTAssertFalse(bridge.pressAttentionButton(on: fixed))

      // The command-completion event the enable write armed is part of the
      // same machinery: it interrupts only because bit 4 was never enabled.
      machine.advanceCounter(by: bridge.timing.slotCommandTicks)
      XCTAssertEqual(kernel.read(p, 0x9A, width: 2) & 0x10, 0x10)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 2, "completion reporting was never armed")
    }
  }
}
