import KCore
import XCTest

@testable import TarwinArchHostedMachine

extension PCIKernel {
  /// The extended capabilities of a function, by identifier, found the
  /// way a kernel finds them: from offset 0x100 along the next pointers.
  func extendedCapabilities(_ a: HostedPCIAddress) -> [UInt16: UInt64] {
    var found: [UInt16: UInt64] = [:]
    var offset: UInt64 = 0x100
    var steps = 0
    while offset != 0, steps < 64 {
      let header = read(a, offset)
      guard header != 0, header != 0xFFFF_FFFF else { break }
      found[UInt16(header & 0xFFFF)] = offset
      offset = UInt64(header >> 20) & 0xFFC
      steps += 1
    }
    return found
  }

  /// Switches on every access control the function implements, as
  /// enumeration does, and returns what the hardware accepted.
  @discardableResult
  func enforceAccessControl(_ a: HostedPCIAddress, only wanted: UInt16 = 0xFFFF) -> UInt16 {
    guard let offset = extendedCapabilities(a)[0x000D] else { return 0 }
    let implemented = read(a, offset + 4) & 0xFFFF
    write(a, offset + 4, implemented | (implemented & UInt32(wanted)) << 16)
    return UInt16(read(a, offset + 4) >> 16)
  }
}

/// A root port, a switch below it and a card in each of the switch's
/// slots, enumerated, with a megabyte a slot and every card able to
/// issue requests.
struct PCISwitchedCards {
  let kernel: PCIKernel
  let root: HostedPCIFunction
  let slots: [HostedPCIFunction]
  let cards: [[HostedPCIFunction]]
  let models: [[PCICard]]

  static let megabyte: UInt64 = 1 << 20

  init(
    slots count: Int, functions: Int = 1, roots: Int = 1,
    accessControl: HostedPCIAccessControl = .port,
    describe: (PCICard) -> HostedPCIFunctionDescription = { pciCard($0) }
  ) throws {
    kernel = try PCIKernel(lastBus: 255)
    let bridge = kernel.bridge
    var first: HostedPCIFunction?
    var slots: [HostedPCIFunction] = []
    var cards: [[HostedPCIFunction]] = []
    var models: [[PCICard]] = []
    for index in 0..<roots {
      let port = try XCTUnwrap(
        bridge.addRootPort(device: UInt8(index), accessControl: accessControl))
      if first == nil { first = port }
      let down = try XCTUnwrap(
        bridge.insertSwitch(below: port, downstreamPorts: count, accessControl: accessControl))
      for slot in down {
        slots.append(slot)
        let slotModels = (0..<functions).map { _ in PCICard() }
        models.append(slotModels)
        cards.append(
          try slotModels.enumerated().map {
            try XCTUnwrap(bridge.insert(describe($1), below: slot, function: UInt8($0)))
          })
      }
    }
    root = try XCTUnwrap(first)
    self.slots = slots
    self.cards = cards
    self.models = models
    kernel.settle()
  }

  /// The bus address of a card's registers.
  func registers(slot: Int, function: Int = 0) -> UInt64 {
    0x8000_0000 + UInt64(slot) * Self.megabyte + UInt64(function) * 0x4000
  }

  /// Numbers the buses and places everything. On a CPU of the machine.
  func configure() {
    _ = kernel.enumerate()
    let perRoot = slots.count / max(Set(slots.map { $0.address!.bus }).count, 1)
    var index = 0
    while index < slots.count {
      let below = slots[index].address!
      let base = registers(slot: index)
      // The switch's upstream port is the device on the bus above the
      // slots, and the root port is above that.
      let upstream = HostedPCIAddress(bus: below.bus - 1, device: 0, function: 0)
      kernel.open(upstream, base: base, megabytes: UInt64(perRoot))
      let rootPort = slots[index].parent!.parent!.address!
      kernel.open(rootPort, base: base, megabytes: UInt64(perRoot))
      index += perRoot
    }
    for (index, slot) in slots.enumerated() {
      kernel.open(slot.address!, base: registers(slot: index), megabytes: 1)
      for (function, card) in cards[index].enumerated() {
        kernel.write(card.address!, 0x10, UInt32(registers(slot: index, function: function)))
        kernel.write(card.address!, 0x04, 0x06, width: 2)
      }
    }
  }

  /// Every port above a slot, nearest first.
  func ports(above slot: Int) -> [HostedPCIAddress] {
    let below = slots[slot].address!
    return [
      below, HostedPCIAddress(bus: below.bus - 1, device: 0, function: 0),
      slots[slot].parent!.parent!.address!,
    ]
  }
}

/// What keeps the functions of a hierarchy apart (sections 10.9, 19.2 and
/// 19.4 item 4): access control services and the path of a function's
/// own request.
final class PCIExpressIsolationTests: XCTestCase {
  func testAPortHoldsOnlyTheAccessControlsItImplements() throws {
    let kernel = try PCIKernel()
    let bridge = kernel.bridge
    let full = try XCTUnwrap(bridge.addRootPort(device: 1))
    let partial = try XCTUnwrap(
      bridge.addRootPort(device: 2, accessControl: [.sourceValidation, .requestRedirect]))
    let bare = try XCTUnwrap(bridge.addRootPort(device: 3, accessControl: []))
    kernel.machine.run(cpu: 0) {
      _ = kernel.enumerate()
      XCTAssertNil(kernel.extendedCapabilities(bare.address!)[0x000D], "no capability to find")
      XCTAssertEqual(kernel.enforceAccessControl(bare.address!), 0)
      XCTAssertEqual(bare.enabledAccessControl, [])

      XCTAssertEqual(full.enabledAccessControl, [], "nothing is enforced until the kernel says")
      XCTAssertEqual(
        HostedPCIAccessControl(rawValue: kernel.enforceAccessControl(full.address!)), .port)
      XCTAssertEqual(full.enabledAccessControl, .port)

      // Asking for more than the port has leaves what it has.
      let offset = kernel.extendedCapabilities(partial.address!)[0x000D]!
      kernel.write(partial.address!, offset + 4, 0xFFFF_0000)
      XCTAssertEqual(
        HostedPCIAccessControl(rawValue: UInt16(kernel.read(partial.address!, offset + 4) >> 16)),
        [.sourceValidation, .requestRedirect])
      XCTAssertEqual(partial.enabledAccessControl, [.sourceValidation, .requestRedirect])
      XCTAssertEqual(
        HostedPCIAccessControl(rawValue: UInt16(kernel.read(partial.address!, offset + 4) & 0xFFFF)),
        [.sourceValidation, .requestRedirect], "the capability is not software's to change")

      XCTAssertEqual(
        HostedPCIAccessControl(
          rawValue: kernel.enforceAccessControl(
            full.address!, only: HostedPCIAccessControl.requestRedirect.rawValue)),
        .requestRedirect, "and can be switched off again")
    }
  }

  func testAnEndpointsTranslationCapabilitiesAreTheKernelsToEnableAndAResetsToTake() throws {
    let kernel = try PCIKernel()
    let bridge = kernel.bridge
    let port = try XCTUnwrap(bridge.addRootPort(device: 0))
    var description = pciCard(PCICard())
    description.translationQueueDepth = 32
    description.pageRequestCapacity = 64
    description.processAddressSpaceBits = 20
    let card = try XCTUnwrap(bridge.insert(description, below: port))
    let plain = try XCTUnwrap(bridge.addIntegratedEndpoint(pciCard(PCICard()), device: 5))
    var wrong = pciCard(PCICard())
    wrong.processAddressSpaceBits = 21
    XCTAssertNil(bridge.addIntegratedEndpoint(wrong, device: 6))
    wrong = pciCard(PCICard())
    wrong.accessControl = .port
    XCTAssertNil(bridge.addIntegratedEndpoint(wrong, device: 6), "controls only a port has")
    kernel.settle()
    kernel.machine.run(cpu: 0) {
      _ = kernel.enumerate()
      XCTAssertTrue(kernel.extendedCapabilities(plain.address!).isEmpty)
      let a = card.address!
      let found = kernel.extendedCapabilities(a)
      let translation = found[0x000F]!
      let pageRequests = found[0x0013]!
      let processSpaces = found[0x001B]!
      XCTAssertNil(found[0x000D])
      XCTAssertEqual(found.count, 3)

      XCTAssertFalse(card.translationServiceEnabled)
      XCTAssertFalse(card.pageRequestsEnabled)
      XCTAssertFalse(card.processAddressSpacesEnabled)
      XCTAssertEqual(kernel.read(a, pageRequests + 8), 64, "what the function can have outstanding")
      XCTAssertNotEqual(kernel.read(a, pageRequests + 4) & 0x0100_0000, 0, "stopped while off")
      XCTAssertEqual(kernel.read(a, processSpaces + 4) >> 8 & 0x1F, 20)

      // Enable with a 64 KiB smallest unit, 16 requests and identifiers.
      kernel.write(a, translation + 4, (0x8000 | 4) << 16)
      kernel.write(a, pageRequests + 12, 16)
      kernel.write(a, pageRequests + 4, 1)
      kernel.write(a, processSpaces + 4, 1 << 16)
      XCTAssertTrue(card.translationServiceEnabled)
      XCTAssertEqual(card.smallestTranslationUnitShift, 16)
      XCTAssertTrue(card.pageRequestsEnabled)
      XCTAssertEqual(card.pageRequestAllocation, 16)
      XCTAssertEqual(kernel.read(a, pageRequests + 4) & 0x0100_0000, 0, "running")
      XCTAssertTrue(card.processAddressSpacesEnabled)
      kernel.write(a, pageRequests + 4, 0)
      XCTAssertNotEqual(kernel.read(a, pageRequests + 4) & 0x0100_0000, 0, "stopped again")
      kernel.write(a, pageRequests + 4, 1)

      // A function-level reset takes all of it.
      kernel.write(a, 0x88, 0x8000, width: 2)
      kernel.settle()
      XCTAssertFalse(card.translationServiceEnabled)
      XCTAssertEqual(card.smallestTranslationUnitShift, 12)
      XCTAssertFalse(card.pageRequestsEnabled)
      XCTAssertEqual(card.pageRequestAllocation, 0)
      XCTAssertFalse(card.processAddressSpacesEnabled)
      XCTAssertEqual(kernel.extendedCapabilities(a).count, 3, "the capabilities are still there")
    }
  }

  func testASwitchHandsARequestToAPeerUntilItsPortsRedirect() throws {
    let cards = try PCISwitchedCards(slots: 2)
    let kernel = cards.kernel
    let bridge = kernel.bridge
    let sender = cards.cards[0][0]
    let peer = cards.models[1][0]
    let target = cards.registers(slot: 1) + 0x40
    XCTAssertEqual(sender.request(address: target, width: 4, store: 7), .refused, "not yet a master")
    kernel.machine.run(cpu: 0) {
      cards.configure()
      let own = sender.address!.requester

      // As found: the switch routes by address and nothing upstream sees it.
      XCTAssertEqual(sender.request(address: target, width: 4, store: 7), .peer(0))
      XCTAssertEqual(peer.load(offset: 0x40, width: 4), 7, "the store reached the peer's registers")
      XCTAssertEqual(sender.request(address: target, width: 4), .peer(7))
      XCTAssertEqual(bridge.directPeerRequestCount, 2)
      // Memory that is not a device's goes up to the root complex.
      XCTAssertEqual(sender.request(address: 0x1000, width: 8), .upstream(requester: own))

      // The sender's port redirects, but the root port above does not
      // forward what is for something below it: the request dies there.
      let ports = cards.ports(above: 0)
      let redirect = HostedPCIAccessControl.requestRedirect.rawValue
      XCTAssertEqual(kernel.enforceAccessControl(ports[0], only: redirect), redirect)
      let unclaimed = bridge.unclaimedAccessCount
      XCTAssertEqual(sender.request(address: target, width: 4, store: 8), .unclaimed)
      XCTAssertEqual(bridge.unclaimedAccessCount, unclaimed + 1)
      XCTAssertEqual(peer.load(offset: 0x40, width: 4), 7, "nothing arrived")

      // Everything the ports implement, on every port: the request is the
      // root complex's, under the sender's own identifier.
      for slot in 0..<2 { for port in cards.ports(above: slot) { kernel.enforceAccessControl(port) } }
      XCTAssertEqual(sender.request(address: target, width: 4, store: 9), .upstream(requester: own))
      XCTAssertEqual(sender.request(address: target, width: 4), .upstream(requester: own))
      XCTAssertEqual(peer.load(offset: 0x40, width: 4), 7)
      XCTAssertEqual(bridge.directPeerRequestCount, 2)
      // The other way is closed by the other port's own control.
      XCTAssertEqual(
        cards.cards[1][0].request(address: cards.registers(slot: 0), width: 4),
        .upstream(requester: cards.cards[1][0].address!.requester))

      // The kernel's own access is what it was.
      kernel.store(target, 11)
      XCTAssertEqual(peer.load(offset: 0x40, width: 4), 11)
    }
  }

  func testPortsWithoutAccessControlCannotBeMadeToIsolate() throws {
    let cards = try PCISwitchedCards(slots: 3, accessControl: [])
    let kernel = cards.kernel
    kernel.machine.run(cpu: 0) {
      cards.configure()
      for slot in 0..<3 {
        for port in cards.ports(above: slot) {
          XCTAssertEqual(kernel.enforceAccessControl(port), 0, "nothing to switch on")
        }
      }
      for (from, to) in [(0, 1), (1, 2), (2, 0)] {
        XCTAssertEqual(
          cards.cards[from][0].request(
            address: cards.registers(slot: to) + 0x10, width: 4, store: UInt64(100 + from)),
          .peer(0))
        XCTAssertEqual(cards.models[to][0].load(offset: 0x10, width: 4), UInt64(100 + from))
      }
      XCTAssertEqual(kernel.bridge.directPeerRequestCount, 3)
    }
  }

  func testFunctionsOfOneDeviceReachEachOtherUnlessTheFunctionRedirects() throws {
    // Slot 0: two functions without the capability. Slot 1: two with it.
    var slot = 0
    let cards = try PCISwitchedCards(slots: 2, functions: 2) { model in
      var description = pciCard(model)
      if slot >= 2 { description.accessControl = .function }
      slot += 1
      return description
    }
    let kernel = cards.kernel
    let bridge = kernel.bridge
    kernel.machine.run(cpu: 0) {
      cards.configure()
      for slot in 0..<2 { for port in cards.ports(above: slot) { kernel.enforceAccessControl(port) } }

      // No capability: the device routes inside itself, whatever the
      // ports above it enforce.
      let plain = cards.cards[0]
      XCTAssertEqual(kernel.enforceAccessControl(plain[0].address!), 0)
      XCTAssertEqual(
        plain[0].request(address: cards.registers(slot: 0, function: 1) + 8, width: 4, store: 21),
        .peer(0))
      XCTAssertEqual(cards.models[0][1].load(offset: 8, width: 4), 21)

      // With it, off: the same. On: up the link, and on to the root
      // complex because the ports forward it.
      let able = cards.cards[1]
      let sibling = cards.registers(slot: 1, function: 1) + 8
      XCTAssertEqual(able[0].request(address: sibling, width: 4, store: 22), .peer(0))
      XCTAssertEqual(
        HostedPCIAccessControl(rawValue: kernel.enforceAccessControl(able[0].address!)), .function)
      XCTAssertEqual(
        able[0].request(address: sibling, width: 4, store: 23),
        .upstream(requester: able[0].address!.requester))
      XCTAssertEqual(cards.models[1][1].load(offset: 8, width: 4), 22)
      // The sibling has not been told to redirect, so its requests still
      // stay inside the device.
      XCTAssertEqual(
        able[1].request(address: cards.registers(slot: 1, function: 0) + 8, width: 4, store: 24),
        .peer(0))
      XCTAssertEqual(bridge.directPeerRequestCount, 3)

      // A port that does not forward upstream drops what the function
      // redirected rather than hand it back down.
      let port = cards.ports(above: 1)[0]
      kernel.enforceAccessControl(
        port, only: HostedPCIAccessControl.port.rawValue
          & ~HostedPCIAccessControl.upstreamForwarding.rawValue)
      XCTAssertEqual(able[0].request(address: sibling, width: 4, store: 25), .unclaimed)
      XCTAssertEqual(cards.models[1][1].load(offset: 8, width: 4), 22)
    }
  }

  func testAPortStopsAForgedRequesterAndATranslatedAddressOnlyWhenTold() throws {
    let cards = try PCISwitchedCards(slots: 2)
    let kernel = cards.kernel
    let bridge = kernel.bridge
    let sender = cards.cards[0][0]
    kernel.machine.run(cpu: 0) {
      cards.configure()
      let victim = cards.cards[1][0].address!.requester
      // Unenforced, the root complex sees whatever the device says.
      XCTAssertEqual(
        sender.request(address: 0x2000, width: 4, requester: victim), .upstream(requester: victim))
      XCTAssertEqual(
        sender.request(address: 0x2000, width: 4, translated: true),
        .upstream(requester: sender.address!.requester))

      let port = cards.ports(above: 0)[0]
      kernel.enforceAccessControl(port, only: HostedPCIAccessControl.sourceValidation.rawValue)
      XCTAssertEqual(
        sender.request(address: 0x2000, width: 4, requester: victim), .blocked(.sourceValidation))
      XCTAssertEqual(
        sender.request(address: 0x2000, width: 4, translated: true),
        .upstream(requester: sender.address!.requester), "not that control")
      kernel.enforceAccessControl(port)
      XCTAssertEqual(
        sender.request(address: 0x2000, width: 4, translated: true), .blocked(.translationBlocking))
      XCTAssertEqual(
        sender.request(address: 0x2000, width: 4), .upstream(requester: sender.address!.requester),
        "an honest request passes")
      XCTAssertEqual(bridge.accessControlViolationCount, 2)

      // A forged requester is stopped before the switch can route it.
      for slot in 0..<2 {
        kernel.enforceAccessControl(
          cards.ports(above: slot)[0], only: HostedPCIAccessControl.sourceValidation.rawValue)
      }
      XCTAssertEqual(
        sender.request(address: cards.registers(slot: 1), width: 4, store: 1, requester: victim),
        .blocked(.sourceValidation))
      XCTAssertEqual(
        sender.request(address: cards.registers(slot: 1), width: 4, store: 1), .peer(0),
        "source validation alone does not redirect")
    }
  }

  func testARequestGoesOnlyWhereThePathIsAlive() throws {
    let cards = try PCISwitchedCards(slots: 2)
    let kernel = cards.kernel
    let bridge = kernel.bridge
    let sender = cards.cards[0][0]
    let target = cards.registers(slot: 1) + 0x20
    kernel.machine.run(cpu: 0) {
      cards.configure()
      XCTAssertEqual(sender.request(address: target, width: 4, store: 1), .peer(0))
      XCTAssertEqual(sender.request(address: target, width: 3), .refused, "no such width")

      // The peer in D3hot decodes nothing: the switch has nowhere to send it.
      let peer = cards.cards[1][0].address!
      kernel.write(peer, 0x44, 3, width: 1)
      kernel.settle()
      XCTAssertEqual(sender.request(address: target, width: 4, store: 2), .unclaimed)
      kernel.write(peer, 0x44, 0, width: 1)
      kernel.settle()
      kernel.write(peer, 0x10, UInt32(cards.registers(slot: 1)))
      kernel.write(peer, 0x04, 0x06, width: 2)
      XCTAssertEqual(sender.request(address: target, width: 4, store: 3), .peer(0))

      // The peer's slot closed to memory: the same.
      kernel.write(cards.ports(above: 1)[0], 0x04, 0x04, width: 2)
      XCTAssertEqual(sender.request(address: target, width: 4, store: 4), .unclaimed)
      kernel.write(cards.ports(above: 1)[0], 0x04, 0x06, width: 2)

      // The sender's bus mastering off, or its port's: it may not ask.
      kernel.write(sender.address!, 0x04, 0x02, width: 2)
      XCTAssertEqual(sender.request(address: target, width: 4, store: 5), .refused)
      kernel.write(sender.address!, 0x04, 0x06, width: 2)
      kernel.write(cards.ports(above: 0)[0], 0x04, 0x02, width: 2)
      XCTAssertEqual(sender.request(address: target, width: 4, store: 5), .refused)
      kernel.write(cards.ports(above: 0)[0], 0x04, 0x06, width: 2)

      // The peer pulled out: gone, and so is the route.
      XCTAssertEqual(sender.request(address: target, width: 4), .peer(3))
      bridge.remove(below: cards.slots[1])
      XCTAssertEqual(sender.request(address: target, width: 4, store: 6), .unclaimed)
      // The sender pulled out: it can ask nothing.
      bridge.remove(below: cards.slots[0])
      XCTAssertEqual(sender.request(address: 0x1000, width: 4), .refused)
    }
  }

  func testAResetPortForgetsWhatItEnforced() throws {
    let cards = try PCISwitchedCards(slots: 2)
    let kernel = cards.kernel
    let sender = cards.cards[0][0]
    let target = cards.registers(slot: 1)
    kernel.machine.run(cpu: 0) {
      cards.configure()
      for slot in 0..<2 { for port in cards.ports(above: slot) { kernel.enforceAccessControl(port) } }
      XCTAssertEqual(
        sender.request(address: target, width: 4), .upstream(requester: sender.address!.requester))
      // A secondary bus reset from the root port takes the switch's
      // configuration with it, access controls included.
      let rootPort = cards.ports(above: 0)[2]
      kernel.write(rootPort, 0x3E, 0x40, width: 2)
      kernel.write(rootPort, 0x3E, 0x00, width: 2)
      kernel.settle()
      XCTAssertEqual(cards.slots[0].enabledAccessControl, [])
      XCTAssertEqual(cards.root.enabledAccessControl, .port, "the root port itself was not reset")
      cards.configure()
      XCTAssertEqual(sender.request(address: target, width: 4), .peer(0), "until it is enforced again")
      for port in cards.ports(above: 0) { kernel.enforceAccessControl(port) }
      XCTAssertEqual(
        sender.request(address: target, width: 4), .upstream(requester: sender.address!.requester))
    }
  }

  // MARK: Benchmark

  private func nanosPerOperation(_ iterations: Int, _ body: () -> Void) -> Double {
    var best = Double.infinity
    for _ in 0..<5 {
      let start = hostMonotonicNanos()
      for _ in 0..<iterations { body() }
      best = min(best, Double(hostMonotonicNanos() - start) / Double(iterations))
    }
    return best
  }

  private func assertFlat(_ name: String, small: Double, large: Double) {
    print("benchmark \(name): small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 2_000, "\(name) grows with size")
  }

  /// A function's request, to a peer through the switch and redirected
  /// to the root complex, costs the same however many ports the switch
  /// has and however many functions the hierarchy holds.
  func testARequestDoesNotGrowWithTheHierarchy() throws {
    func measure(roots: Int, slots: Int, functions: Int) throws -> [Double] {
      let cards = try PCISwitchedCards(slots: slots, functions: functions, roots: roots)
      let kernel = cards.kernel
      let last = cards.cards.count - 1
      let sender = cards.cards[last - 1][functions - 1]
      let target = cards.registers(slot: last, function: functions - 1) + 0x40
      return try XCTUnwrap(
        kernel.machine.run(cpu: 0) { () -> [Double] in
          cards.configure()
          var routed = 0
          let peer = nanosPerOperation(50_000) {
            if case .peer = sender.request(address: target, width: 4) { routed += 1 }
          }
          XCTAssertEqual(routed, 250_000)
          for slot in [last - 1, last] {
            for port in cards.ports(above: slot) { kernel.enforceAccessControl(port) }
          }
          var passed = 0
          let redirected = nanosPerOperation(50_000) {
            if case .upstream = sender.request(address: target, width: 4) { passed += 1 }
          }
          XCTAssertEqual(passed, 250_000)
          let memory = nanosPerOperation(50_000) {
            if case .upstream = sender.request(address: 0x1000, width: 4) { passed += 1 }
          }
          return [peer, redirected, memory]
        })
    }
    let small = try measure(roots: 1, slots: 2, functions: 1)
    let large = try measure(roots: 7, slots: 32, functions: 2)
    assertFlat("PCI request routed to a peer", small: small[0], large: large[0])
    assertFlat("PCI request redirected to the root complex", small: small[1], large: large[1])
    assertFlat("PCI request for host memory", small: small[2], large: large[2])
  }
}
