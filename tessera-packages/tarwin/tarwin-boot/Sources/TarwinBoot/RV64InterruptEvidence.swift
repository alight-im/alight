import KCore

/// What a platform description says about one hart's place in the Advanced
/// Interrupt Architecture, beside the hart's own Ssaia extension. Section
/// 5.1 asks for all three of "AIA (Ssaia, IMSIC, APLIC)" (decision BO-072).
public struct RV64InterruptEvidence: Equatable, Sendable {
  /// The hart has a supervisor-level interrupt file in an IMSIC whose
  /// implemented interrupt width firmware attests.
  public let interruptFile: Bool
  /// An APLIC domain delivers its wired interrupts as messages to that
  /// IMSIC. Never true without `interruptFile`.
  public let wiredDomain: Bool
  /// The firmware-attested last implemented interrupt identity of the file.
  /// IMSIC identity zero is reserved, so the count firmware publishes is also
  /// the last identity. Architectural files end at 63 modulo 64, from 63
  /// through 2047; absent without `interruptFile`.
  public let interruptLastIdentity: UInt16?

  /// Record one hart's AIA evidence. The width is part of the file's
  /// existence evidence because Tarwin must know exactly which indirect
  /// banks exist before it can own or use the file. Consequently a missing
  /// or invalid width normalizes `interruptFile` itself to false; a wired
  /// domain cannot exist without the file either.
  public init(
    interruptFile: Bool, wiredDomain: Bool, interruptLastIdentity: UInt16? = nil
  ) {
    let validWidth = interruptLastIdentity.flatMap {
      $0 >= 63 && $0 <= 2047 && $0 & 63 == 63 ? $0 : nil
    }
    self.interruptFile = interruptFile && validWidth != nil
    self.wiredDomain = self.interruptFile && wiredDomain
    self.interruptLastIdentity = self.interruptFile ? validWidth : nil
  }

  /// A description that is malformed, ambiguous or silent about the hart.
  public static var none: RV64InterruptEvidence {
    RV64InterruptEvidence(interruptFile: false, wiredDomain: false)
  }
}

/// Supervisor external interrupt: the cause through which an IMSIC's
/// supervisor-level interrupt file reaches its hart.
private let supervisorExternalCause: UInt64 = 9

/// Convert a raw firmware identity count to the last identity when it fits
/// the architectural sixteen-bit input form. Architectural validity itself is
/// normalized by `RV64InterruptEvidence.init`.
private func rawInterruptLastIdentity(_ raw: UInt64?) -> UInt16? {
  guard let raw else { return nil }
  return UInt16(exactly: raw)
}

/// What one node of the tree says of itself, once its properties are read.
private struct ControllerNode {
  var imsic = false
  var aplic = false
  var enabled = true
  var handle: UInt64?
  var messageParent: UInt64?
  var routesAt: UInt64 = 0
  var routesLength: UInt64?
  var interruptLastIdentity: UInt64?
}

/// Whether `compatible` at `x` lists `wanted`; nil when it is not a list of
/// NUL-terminated names.
private func lists<S: ByteSource>(_ s: S, _ x: FdtItem, _ wanted: StaticString) -> Bool? {
  let end = x.valueAt + x.valueLength
  var at = x.valueAt
  var found = false
  while at < end {
    let stop = nul(s, p: at, limit: end)
    guard at < stop, stop < end else { return nil }
    if matches(s, at: at, length: stop - at, wanted) { found = true }
    at = stop + 1
  }
  return found
}

private func handleValue<S: ByteSource>(_ s: S, _ x: FdtItem) -> UInt64? {
  guard x.valueLength == 4 else { return nil }
  let value = big(s, p: x.valueAt, n: 4)
  return value == 0 || value == 0xffff_ffff ? nil : value
}

/// Hand `visit` every node of the tree with what its own properties say.
/// False when the tree is malformed, a node repeats one of the properties
/// read here, or `visit` refuses.
private func eachController<S: ByteSource>(_ s: S, _ visit: (ControllerNode) -> Bool) -> Bool {
  var c = openTree(s)
  guard !c.failed else { return false }
  var node = ControllerNode()
  var open = false
  var seen: UInt8 = 0
  while !c.ended {
    let x = nextItem(s, c: &c)
    guard !c.failed else { return false }
    if x.token == 1 || x.token == 2 {
      // A node's properties precede its children: it is complete here.
      if open, !visit(node) { return false }
      open = x.token == 1
      node = ControllerNode()
      seen = 0
    } else if x.token == 3, open {
      func prop(_ name: StaticString, _ bit: UInt8) -> Bool? {
        guard matches(s, at: x.nameAt, length: x.nameLength, name) else { return false }
        guard seen & bit == 0 else { return nil }
        seen |= bit
        return true
      }
      guard let compatible = prop("compatible", 1), let status = prop("status", 2),
        let handle = prop("phandle", 4), let parent = prop("msi-parent", 8),
        let routes = prop("interrupts-extended", 16), let identities = prop("riscv,num-ids", 32)
      else { return false }
      if compatible {
        guard let imsic = lists(s, x, "riscv,imsics"), let aplic = lists(s, x, "riscv,aplic")
        else { return false }
        node.imsic = imsic
        node.aplic = aplic
      } else if status {
        node.enabled = matches(s, at: x.valueAt, length: x.valueLength, "okay", cstring: true)
      } else if handle {
        guard let value = handleValue(s, x) else { return false }
        node.handle = value
      } else if parent {
        // The first cell names the message controller; any further cells
        // are that controller's own specifier.
        guard x.valueLength >= 4, x.valueLength % 4 == 0 else { return false }
        node.messageParent = big(s, p: x.valueAt, n: 4)
      } else if routes {
        node.routesAt = x.valueAt
        node.routesLength = x.valueLength
      } else if identities {
        guard x.valueLength == 4 else { return false }
        node.interruptLastIdentity = big(s, p: x.valueAt, n: 4)
      }
    }
  }
  return true
}

/// The handle of the local interrupt controller of the enabled hart
/// `hardwareID`: the `riscv,cpu-intc` child of its `/cpus/cpu@…` node.
private func hartControllerHandle<S: ByteSource>(_ s: S, hardwareID: UInt64) -> UInt64? {
  var c = openTree(s)
  guard !c.failed else { return nil }
  var parent = false, cpu = false, child = false, matched = false
  var addressCells: UInt64 = 0
  var id: UInt64?
  var enabled = true
  var cpuHandle: UInt64?
  var cpuControllers = 0
  var local = false
  var childHandle: UInt64?
  var result: UInt64?
  while !c.ended {
    let x = nextItem(s, c: &c)
    guard !c.failed else { return nil }
    if x.token == 1 {
      if c.depth == 2 {
        parent = matches(s, at: x.nameAt, length: x.nameLength, "cpus")
      } else if parent, c.depth == 3 {
        cpu = x.nameLength > 4 && big(s, p: x.nameAt, n: 4) == 0x6370_7540
        id = nil
        enabled = true
        cpuHandle = nil
        cpuControllers = 0
      } else if parent, cpu, c.depth == 4 {
        child = true
        local = false
        childHandle = nil
      }
    } else if x.token == 3, parent {
      func prop(_ name: StaticString) -> Bool {
        matches(s, at: x.nameAt, length: x.nameLength, name)
      }
      if c.depth == 2, prop("#address-cells") {
        guard x.valueLength == 4 else { return nil }
        addressCells = big(s, p: x.valueAt, n: 4)
        guard addressCells == 1 || addressCells == 2 else { return nil }
      } else if c.depth == 3, cpu {
        if prop("reg") {
          guard id == nil, addressCells != 0, x.valueLength == addressCells * 4 else { return nil }
          id = big(s, p: x.valueAt, n: x.valueLength)
        } else if prop("status") {
          enabled = matches(s, at: x.valueAt, length: x.valueLength, "okay", cstring: true)
        }
      } else if c.depth == 4, child {
        if prop("compatible") {
          guard let listed = lists(s, x, "riscv,cpu-intc") else { return nil }
          local = listed
        } else if prop("phandle") {
          guard childHandle == nil, let value = handleValue(s, x) else { return nil }
          childHandle = value
        }
      }
    } else if x.token == 2, parent {
      if c.depth == 3, child {
        child = false
        if local {
          cpuControllers += 1
          cpuHandle = childHandle
        }
      } else if c.depth == 2, cpu {
        cpu = false
        if enabled, id == hardwareID {
          guard !matched else { return nil }
          matched = true
          // Two local controllers under one hart name none.
          result = cpuControllers == 1 ? cpuHandle : nil
        }
      } else if c.depth == 1 {
        parent = false
      }
    }
  }
  return matched ? result : nil
}

/// Reduce what a device tree says about the hart `hardwareID` to its
/// interrupt evidence (decision BO-072).
///
/// The hart has an interrupt file when exactly one enabled `riscv,imsics`
/// node routes to the hart's own local interrupt controller with the
/// supervisor external cause and publishes a valid `riscv,num-ids` width:
/// an IMSIC firmware keeps for machine level routes with another cause and
/// is not one. A wired domain exists when an
/// enabled `riscv,aplic` node names that IMSIC node as its `msi-parent`; an
/// APLIC in direct delivery mode, or one whose messages go to another
/// level's IMSIC, is not one.
///
/// Costs three passes over the tree whatever the number of harts. A tree is
/// only as true as its source: the caller takes it from the verified boot
/// chain.
public func treeRV64InterruptEvidence<S: ByteSource>(
  _ s: S, hardwareID: UInt64
) -> RV64InterruptEvidence {
  guard let local = hartControllerHandle(s, hardwareID: hardwareID) else { return .none }
  var files = 0
  var file: UInt64?
  var interruptLastIdentity: UInt64?
  let read = eachController(s) { node in
    guard node.imsic, node.enabled, let length = node.routesLength else { return true }
    // One pair per hart: the local controller's handle and its one cell.
    guard length != 0, length % 8 == 0 else { return false }
    var at: UInt64 = 0
    var routed = false
    while at < length {
      if big(s, p: node.routesAt + at, n: 4) == local,
        big(s, p: node.routesAt + at + 4, n: 4) == supervisorExternalCause
      {
        guard !routed else { return false }
        routed = true
      }
      at += 8
    }
    if routed {
      files += 1
      file = node.handle
      interruptLastIdentity = node.interruptLastIdentity
    }
    return true
  }
  guard read, files == 1 else { return .none }
  guard let file else {
    return RV64InterruptEvidence(
      interruptFile: true, wiredDomain: false,
      interruptLastIdentity: rawInterruptLastIdentity(interruptLastIdentity))
  }
  var wired = false
  var holders = 0
  let scanned = eachController(s) { node in
    if node.aplic, node.enabled, node.messageParent == file { wired = true }
    if node.handle == file { holders += 1 }
    return true
  }
  // A second node under the file's handle makes the reference ambiguous.
  guard scanned, holders == 1 else { return .none }
  return RV64InterruptEvidence(
    interruptFile: true, wiredDomain: wired,
    interruptLastIdentity: rawInterruptLastIdentity(interruptLastIdentity))
}

/// Reduce what the ACPI MADT says about the hart `hardwareID` to its
/// interrupt evidence (decision BO-072).
///
/// The hart has an interrupt file when its enabled RINTC structure gives it
/// an IMSIC region and the table's one IMSIC structure has a valid
/// supervisor identity width. A wired domain exists when an APLIC structure
/// with sources has no interrupt delivery controllers, which is how the
/// table states that the domain delivers by message.
///
/// One pass over the table. False evidence for a table that is malformed,
/// fails its checksum, names the hart twice or carries two IMSIC structures.
public func madtRV64InterruptEvidence<S: ByteSource>(
  _ s: S, hardwareID: UInt64
) -> RV64InterruptEvidence {
  guard s.byteCount() >= 44, little(s, at: 0, bytes: 4) == 0x4349_5041 else { return .none }
  let end = little(s, at: 4, bytes: 4)
  guard end >= 44, end <= s.byteCount() else { return .none }
  var sum: UInt8 = 0
  for index in 0..<end { sum &+= s.byteAt(index) }
  guard sum == 0 else { return .none }
  var named = false, region = false, controller = false, wired = false
  var interruptLastIdentity: UInt16?
  var at: UInt64 = 44
  while at < end {
    guard end - at >= 2 else { return .none }
    let size = UInt64(s.byteAt(at + 1))
    guard size >= 2, size <= end - at else { return .none }
    switch s.byteAt(at) {
    case 0x18:  // RINTC
      guard size >= 36 else { return .none }
      if little(s, at: at + 4, bytes: 4) & 1 != 0, little(s, at: at + 8, bytes: 8) == hardwareID {
        guard !named else { return .none }
        named = true
        region = little(s, at: at + 24, bytes: 8) != 0 && little(s, at: at + 32, bytes: 4) != 0
      }
    case 0x19:  // IMSIC
      guard size >= 16, !controller else { return .none }
      controller = true
      interruptLastIdentity = UInt16(exactly: little(s, at: at + 8, bytes: 2))
    case 0x1a:  // APLIC
      guard size >= 36 else { return .none }
      if little(s, at: at + 16, bytes: 2) == 0, little(s, at: at + 18, bytes: 2) != 0,
        little(s, at: at + 32, bytes: 4) != 0
      {
        wired = true
      }
    default: break
    }
    at += size
  }
  return RV64InterruptEvidence(
    interruptFile: named && region && interruptLastIdentity != nil,
    wiredDomain: wired, interruptLastIdentity: interruptLastIdentity)
}
