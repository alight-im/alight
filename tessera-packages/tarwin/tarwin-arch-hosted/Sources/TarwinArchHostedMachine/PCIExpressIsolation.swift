import KCore

// What isolation between the functions of a PCI Express hierarchy rests
// on (Tarwin.md sections 10.9, 19.2 and 19.4 item 4): the extended
// capabilities a kernel finds from offset 0x100 of a function's
// configuration space, and the path a function's own request takes.
//
// A request a function issues does not go to the root complex, and so to
// the IOMMU, by itself. A multi-function device hands it to a sibling
// function whose base address register decodes its address, and a switch
// hands it from one downstream port to another whose window holds it,
// unless access control services say otherwise: the redirect a kernel
// enables in the function or the port sends the request up instead, and
// upstream forwarding in the ports above lets it pass although it is for
// something below them. Source validation and translation blocking stop
// a request that lies about its sender or claims to be translated
// already. The controls are register bits the kernel writes, so what a
// request reaches is what the kernel made of the hardware it found.

/// Access control services: what a port, or a function of a
/// multi-function device, can be told to enforce. The raw value is the
/// capability's own bit.
public struct HostedPCIAccessControl: OptionSet, Sendable, Hashable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  /// A request from below must name a requester on a bus below the port.
  public static let sourceValidation = HostedPCIAccessControl(rawValue: 1 << 0)
  /// A request from below may not claim an address already translated.
  public static let translationBlocking = HostedPCIAccessControl(rawValue: 1 << 1)
  /// A request for a peer goes upstream instead of to the peer.
  public static let requestRedirect = HostedPCIAccessControl(rawValue: 1 << 2)
  /// A completion for a peer goes upstream instead of to the peer. It is
  /// a control the function holds; completions find their requester
  /// either way.
  public static let completionRedirect = HostedPCIAccessControl(rawValue: 1 << 3)
  /// A request redirected from below is passed on upstream although its
  /// address is below the port.
  public static let upstreamForwarding = HostedPCIAccessControl(rawValue: 1 << 4)

  /// Everything a root port or a switch's downstream port can enforce.
  public static let port: HostedPCIAccessControl = [
    .sourceValidation, .translationBlocking, .requestRedirect, .completionRedirect,
    .upstreamForwarding,
  ]
  /// Everything a function of a multi-function device can enforce.
  public static let function: HostedPCIAccessControl = [.requestRedirect, .completionRedirect]
}

/// Why a port refused to pass a request.
public enum HostedPCIAccessViolation: Equatable, Sendable {
  /// The requester it named is not on a bus below the port.
  case sourceValidation
  /// It claimed a translated address where the port blocks those.
  case translationBlocking
}

/// What became of a request a function issued.
public enum HostedPCIRequestOutcome: Equatable, Sendable {
  /// The function may not issue requests (`HostedPCIFunction.canMaster`).
  case refused
  /// A port on the way up enforced an access control against it.
  case blocked(HostedPCIAccessViolation)
  /// It reached another function without leaving the hierarchy: the root
  /// complex and the IOMMU never saw it. The value is what a load read,
  /// 0 for a store.
  case peer(UInt64)
  /// A switch or a port had nowhere to send it: an unsupported request,
  /// which stores nothing and reads nothing.
  case unclaimed
  /// It reached the root complex under this requester identifier. What
  /// happens to it there is the IOMMU's: the device model takes the
  /// address to the unit as that device.
  case upstream(requester: UInt16)
}

/// The extended capabilities one function has.
struct PCIExtendedCapabilities {
  let accessControl: UInt16
  let translationQueueDepth: Int
  let pageRequestCapacity: UInt32
  let processAddressSpaceBits: Int

  /// Bytes of extended configuration space they take.
  var byteCount: Int {
    (accessControl != 0 ? 8 : 0) + (translationQueueDepth > 0 ? 8 : 0)
      + (pageRequestCapacity > 0 ? 16 : 0) + (processAddressSpaceBits > 0 ? 8 : 0)
  }
}

extension HostedPCIFunction {
  /// Writes the extended capability list: access control services, the
  /// address translation service, the page request interface and process
  /// address space identifiers, those the function has, linked from
  /// offset 0x100. A function with none has no list there.
  func layOutExtended() {
    var offset = PCIOffset.registerBytes
    var last = 0
    func capability(_ identifier: UInt16, bytes: Int) -> Int {
      let at = offset
      // Version 1; the next pointer is filled in by whatever follows.
      put32(at, UInt32(identifier) | 1 << 16)
      if last != 0 {
        config[last + 2] |= UInt8(at & 0xF) << 4
        config[last + 3] = UInt8(at >> 4)
      }
      last = at
      offset += bytes
      return at
    }
    if extended.accessControl != 0 {
      accessControlOffset = capability(0x000D, bytes: 8)
      let controls = UInt8(extended.accessControl & 0xFF)
      put(accessControlOffset + 4, [controls, 0])
      put(accessControlOffset + 6, [0, 0], writable: [controls, 0])
    }
    if extended.translationQueueDepth > 0 {
      translationOffset = capability(0x000F, bytes: 8)
      // A depth of 32 is written as zero.
      put(translationOffset + 4, [UInt8(extended.translationQueueDepth & 0x1F), 0])
      // The smallest translation unit and the enable.
      put(translationOffset + 6, [0, 0], writable: [0x1F, 0x80])
    }
    if extended.pageRequestCapacity > 0 {
      pageRequestOffset = capability(0x0013, bytes: 16)
      put(pageRequestOffset + 4, [0, 0], writable: [0x01, 0])
      // Stopped: nothing is outstanding while the interface is off.
      put(pageRequestOffset + 6, [0, 0x01])
      put32(pageRequestOffset + 8, extended.pageRequestCapacity)
      put32(pageRequestOffset + 12, 0, writable: 0xFFFF_FFFF)
    }
    if extended.processAddressSpaceBits > 0 {
      processSpaceOffset = capability(0x001B, bytes: 8)
      put(processSpaceOffset + 4, [0, UInt8(extended.processAddressSpaceBits)])
      put(processSpaceOffset + 6, [0, 0], writable: [0x01, 0])
    }
  }

  /// The page request interface reports itself stopped while it is off.
  /// Under the lock.
  func pageRequestsChanged() {
    if config[pageRequestOffset + 4] & 0x01 != 0 {
      config[pageRequestOffset + 7] &= ~0x01
    } else {
      config[pageRequestOffset + 7] |= 0x01
    }
  }

  /// The access controls the kernel has switched on. Under the lock.
  var accessControls: HostedPCIAccessControl {
    accessControlOffset == 0
      ? [] : HostedPCIAccessControl(rawValue: word(accessControlOffset + 6))
  }

  // MARK: What a test and a device model read

  /// The access controls the kernel has switched on in the function.
  public var enabledAccessControl: HostedPCIAccessControl {
    bridge.lock.withLock { accessControls }
  }

  /// Whether the kernel enabled the address translation service, without
  /// which the function may not ask for translations or issue translated
  /// requests.
  public var translationServiceEnabled: Bool {
    bridge.lock.withLock { translationOffset != 0 && config[translationOffset + 7] & 0x80 != 0 }
  }

  /// The smallest unit a translation covers, as a power of two of bytes:
  /// what the kernel wrote beside the enable, 12 for a 4 KiB page.
  public var smallestTranslationUnitShift: Int {
    bridge.lock.withLock {
      translationOffset == 0 ? 12 : 12 + Int(config[translationOffset + 6] & 0x1F)
    }
  }

  /// Whether the kernel enabled the page request interface.
  public var pageRequestsEnabled: Bool {
    bridge.lock.withLock { pageRequestOffset != 0 && config[pageRequestOffset + 4] & 0x01 != 0 }
  }

  /// How many page requests the kernel allows the function to have
  /// outstanding.
  public var pageRequestAllocation: UInt32 {
    bridge.lock.withLock { pageRequestOffset == 0 ? 0 : dword(pageRequestOffset + 12) }
  }

  /// Whether the kernel enabled process address space identifiers, without
  /// which the function may not put one on a request.
  public var processAddressSpacesEnabled: Bool {
    bridge.lock.withLock { processSpaceOffset != 0 && config[processSpaceOffset + 6] & 0x01 != 0 }
  }

  /// The device model issues a memory request of its own for bus address
  /// `address`: a load of `width` bytes, or a store of `store`.
  /// `translated` claims the address was translated already, as a
  /// function using the address translation service does; `requester` is
  /// the identifier the request names, the function's own unless the
  /// device lies. The outcome says how far the request got; only one
  /// that went `upstream` is the IOMMU's to translate.
  public func request(
    address: UInt64, width: Int, store: UInt64? = nil, translated: Bool = false,
    requester: UInt16? = nil
  ) -> HostedPCIRequestOutcome {
    bridge.request(
      from: self, address: address, width: width, store: store, translated: translated,
      requester: requester)
  }
}

/// Where a request ends. Under the lock.
private enum PCIRoute {
  case refused
  case blocked(HostedPCIAccessViolation)
  case unclaimed
  case upstream
  case peer(function: HostedPCIFunction, bar: Int, base: UInt64)
}

extension HostedPCIHostBridge {
  // MARK: Counters

  /// Requests that went from one function to another below the root
  /// complex, where no IOMMU domain confines them.
  public var directPeerRequestCount: UInt64 { lock.withLock { directPeer } }

  /// Requests a port stopped by an access control.
  public var accessControlViolationCount: UInt64 { lock.withLock { violations } }

  // MARK: Requests from below

  /// The child of `port` that `function` is, or is below; nil when it is
  /// not below `port`.
  private func branch(of function: HostedPCIFunction, below port: HostedPCIFunction) -> HostedPCIFunction? {
    var node = function
    while let parent = node.parent {
      if parent === port { return node }
      node = parent
    }
    return nil
  }

  /// Whether a request a switch sends down `port` arrives at `target`:
  /// every port from there down passes it.
  private func passesDown(
    to target: HostedPCIFunction, from port: HostedPCIFunction, address: UInt64, now: UInt64
  ) -> Bool {
    var node = target.parent
    while let above = node {
      guard forwards(above, now: now), above.forwardsMemory(address) else { return false }
      if above === port { return true }
      node = above.parent
    }
    return false
  }

  /// The way a request of `source` goes, hop by hop: the cost is the
  /// depth of the hierarchy, not its width. Under the lock.
  private func route(
    _ source: HostedPCIFunction, address: UInt64, requester: UInt16, translated: Bool, now: UInt64
  ) -> PCIRoute {
    guard !source.kind.isPort, mayMaster(source, now: now) else { return .refused }
    let (hit, hits) = claimant(of: address)
    // Two registers decoding one address is the kernel's mistake; neither
    // function is a destination a switch could choose.
    let target = hits == 1 ? hit : nil

    // Inside a multi-function device: a sibling takes what is its own
    // unless the function redirects.
    if let target, target.function !== source, target.function.parent === source.parent,
      target.function.deviceNumber == source.deviceNumber,
      !source.accessControls.contains(.requestRedirect)
    {
      guard now >= target.function.readyAt else { return .unclaimed }
      return .peer(function: target.function, bar: target.bar, base: target.base)
    }

    var port = source.parent
    while let ingress = port {
      guard ingress.kind.hasSlot else {
        // A switch's upstream port only passes it on.
        port = ingress.parent
        continue
      }
      let controls = ingress.accessControls
      if controls.contains(.sourceValidation) {
        let bus = UInt8(requester >> 8)
        guard bus >= ingress.config[PCIOffset.secondaryBus],
          bus <= ingress.config[PCIOffset.subordinateBus]
        else { return .blocked(.sourceValidation) }
      }
      if translated, controls.contains(.translationBlocking) {
        return .blocked(.translationBlocking)
      }
      if ingress.forwardsMemory(address) {
        // It came from below and is for below: something redirected it.
        // The port passes it up only when told to.
        guard controls.contains(.upstreamForwarding) else { return .unclaimed }
      } else if ingress.kind == .downstreamPort, !controls.contains(.requestRedirect),
        let upstream = ingress.parent
      {
        // The switch routes by address between its downstream ports.
        if let target, let egress = branch(of: target.function, below: upstream),
          egress !== ingress, egress.forwardsMemory(address)
        {
          guard passesDown(to: target.function, from: egress, address: address, now: now),
            now >= target.function.readyAt
          else { return .unclaimed }
          return .peer(function: target.function, bar: target.bar, base: target.base)
        }
        // Inside the switch's own window with no port to take it.
        if upstream.forwardsMemory(address) { return .unclaimed }
      }
      guard ingress.kind == .downstreamPort else { return .upstream }
      port = ingress.parent
    }
    // A function of the root complex itself.
    return .upstream
  }

  func request(
    from source: HostedPCIFunction, address: UInt64, width: Int, store: UInt64?,
    translated: Bool, requester: UInt16?
  ) -> HostedPCIRequestOutcome {
    guard width == 1 || width == 2 || width == 4 || width == 8 else { return .refused }
    let now = now()
    lock.lock()
    let named = requester
      ?? (UInt16(source.bus) << 8 | UInt16(source.deviceNumber) << 3 | UInt16(source.functionNumber))
    switch route(source, address: address, requester: named, translated: translated, now: now) {
    case .refused:
      lock.unlock()
      return .refused
    case .blocked(let violation):
      violations &+= 1
      lock.unlock()
      return .blocked(violation)
    case .unclaimed:
      unclaimed &+= 1
      lock.unlock()
      return .unclaimed
    case .upstream:
      lock.unlock()
      return .upstream(requester: named)
    case .peer(let function, let bar, let base):
      let offset = address - base
      guard let registers = function.bars[bar]?.registers else {
        // The function's own message table, which counts what it refuses.
        let value = tableAccess(function, offset: offset, width: width, store: store, now: now)
        if value != nil { directPeer &+= 1 }
        lock.unlock()
        return value.map { .peer($0) } ?? .unclaimed
      }
      directPeer &+= 1
      lock.unlock()
      if let store {
        registers.store(offset: offset, width: width, value: store)
        return .peer(0)
      }
      return .peer(registers.load(offset: offset, width: width))
    }
  }
}
