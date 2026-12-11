import KCore
import TarwinBoot
import Testing

private struct TreeNode {
  var name: String
  var properties: [(String, [UInt8])] = []
  var children: [TreeNode] = []
}

private func word(_ value: UInt32) -> [UInt8] {
  [UInt8(value >> 24), UInt8(truncatingIfNeeded: value >> 16),
   UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
}
private func text(_ value: String) -> [UInt8] { Array(value.utf8) + [0] }

private func flatten(_ root: TreeNode) -> [UInt8] {
  var strings: [UInt8] = []
  var offsets: [String: UInt32] = [:]
  var body: [UInt8] = []
  func pad() { while body.count % 4 != 0 { body.append(0) } }
  func emit(_ node: TreeNode) {
    body += word(1) + text(node.name)
    pad()
    for (name, value) in node.properties {
      if offsets[name] == nil {
        offsets[name] = UInt32(strings.count)
        strings += text(name)
      }
      body += word(3) + word(UInt32(value.count)) + word(offsets[name]!) + value
      pad()
    }
    for child in node.children { emit(child) }
    body += word(2)
  }
  emit(root)
  body += word(9)
  let reserve = 40, structure = reserve + 16, names = structure + body.count
  var blob = word(0xd00d_feed) + word(UInt32(names + strings.count)) + word(UInt32(structure))
  blob += word(UInt32(names)) + word(UInt32(reserve)) + word(17) + word(16) + word(0)
  blob += word(UInt32(strings.count)) + word(UInt32(body.count))
  blob += Array(repeating: 0, count: 16) + body + strings
  return blob
}

/// A hart whose local interrupt controller has handle 100 + id.
private func hart(_ id: UInt32, status: String? = nil, controllers: Int = 1) -> TreeNode {
  var node = TreeNode(name: "cpu@\(id)")
  node.properties = [("device_type", text("cpu")), ("reg", word(id))]
  if let status { node.properties.append(("status", text(status))) }
  for index in 0..<controllers {
    var local = TreeNode(name: index == 0 ? "interrupt-controller" : "interrupt-controller-\(index)")
    local.properties = [
      ("compatible", text("riscv,cpu-intc")), ("#interrupt-cells", word(1)),
      ("phandle", word(100 + id)),
    ]
    node.children.append(local)
  }
  return node
}

private func imsic(
  _ name: String, handle: UInt32?, cause: UInt32, harts: [UInt32], status: String? = nil,
  numIdentities: UInt32? = 255
) -> TreeNode {
  var node = TreeNode(name: name)
  node.properties = [("compatible", text("qemu,imsics") + text("riscv,imsics"))]
  node.properties.append(("interrupts-extended", harts.flatMap { word(100 + $0) + word(cause) }))
  if let numIdentities { node.properties.append(("riscv,num-ids", word(numIdentities))) }
  if let handle { node.properties.append(("phandle", word(handle))) }
  if let status { node.properties.append(("status", text(status))) }
  return node
}

private func aplic(_ name: String, parent: UInt32?, status: String? = nil) -> TreeNode {
  var node = TreeNode(name: name)
  node.properties = [("compatible", text("qemu,aplic") + text("riscv,aplic")), ("phandle", word(60))]
  if let parent {
    node.properties.append(("msi-parent", word(parent)))
  } else {
    // Direct delivery: wired straight to the harts.
    node.properties.append(("interrupts-extended", word(100) + word(9)))
  }
  if let status { node.properties.append(("status", text(status))) }
  return node
}

private func machine(_ harts: [TreeNode], _ controllers: [TreeNode]) -> [UInt8] {
  var cpus = TreeNode(name: "cpus")
  cpus.properties = [("#address-cells", word(1)), ("#size-cells", word(0))]
  cpus.children = harts
  var soc = TreeNode(name: "soc")
  soc.children = controllers
  var root = TreeNode(name: "")
  root.children = [cpus, soc]
  return flatten(root)
}

private func evidence(_ tree: [UInt8], hart: UInt64) -> RV64InterruptEvidence {
  treeRV64InterruptEvidence(HostBytes(tree), hardwareID: hart)
}

private let full = RV64InterruptEvidence(
  interruptFile: true, wiredDomain: true, interruptLastIdentity: 255)
private let fileOnly = RV64InterruptEvidence(
  interruptFile: true, wiredDomain: false, interruptLastIdentity: 255)

@Test func rv64TreeInterruptEvidenceFollowsEachHartToItsSupervisorFile() {
  // The wired domain precedes the file it sends to, and firmware's own
  // machine-level pair is still in the tree.
  let tree = machine(
    [hart(0), hart(1), hart(2)],
    [
      aplic("interrupt-controller@c000000", parent: 40),
      aplic("interrupt-controller@d000000", parent: 41),
      imsic("interrupt-controller@24000000", handle: 40, cause: 11, harts: [0, 1, 2]),
      imsic("interrupt-controller@28000000", handle: 41, cause: 9, harts: [0, 1]),
    ])
  #expect(evidence(tree, hart: 0) == full)
  #expect(evidence(tree, hart: 1) == full)
  for width in [UInt32(63), 127, 2047] {
    let exact = imsic("interrupt-controller@28000000", handle: 41, cause: 9, harts: [0], numIdentities: width)
    #expect(
      evidence(machine([hart(0)], [exact]), hart: 0)
        == RV64InterruptEvidence(
          interruptFile: true, wiredDomain: false, interruptLastIdentity: UInt16(width)))
  }
  // Hart 2 has a machine-level file only; a hart the tree lacks has nothing.
  #expect(evidence(tree, hart: 2) == .none)
  #expect(evidence(tree, hart: 3) == .none)
}

@Test func rv64TreeInterruptEvidenceNeedsAWiredDomainSendingToTheSameFile() {
  let file = imsic("interrupt-controller@28000000", handle: 41, cause: 9, harts: [0])
  #expect(evidence(machine([hart(0)], [file]), hart: 0) == fileOnly)
  // Direct delivery, another level's file, or a disabled domain is no domain.
  for domain in [
    aplic("interrupt-controller@d000000", parent: nil),
    aplic("interrupt-controller@d000000", parent: 40),
    aplic("interrupt-controller@d000000", parent: 41, status: "disabled"),
  ] {
    #expect(evidence(machine([hart(0)], [file, domain]), hart: 0) == fileOnly)
  }
  // A file no node can name cannot be anyone's parent.
  let anonymous = imsic("interrupt-controller@28000000", handle: nil, cause: 9, harts: [0])
  #expect(
    evidence(
      machine([hart(0)], [anonymous, aplic("interrupt-controller@d000000", parent: 41)]), hart: 0)
      == fileOnly)
  #expect(
    evidence(
      machine([hart(0)], [file, aplic("interrupt-controller@d000000", parent: 41)]), hart: 0)
      == full)
}

@Test func rv64TreeInterruptEvidenceRefusesAmbiguousOrDisabledDescriptions() {
  let domain = aplic("interrupt-controller@d000000", parent: 41)
  let file = imsic("interrupt-controller@28000000", handle: 41, cause: 9, harts: [0])
  // Disabled file, disabled hart, the hart named twice, two files for one
  // hart, one file naming the hart twice, two local controllers, and a
  // second node under the file's handle.
  let disabled = imsic("interrupt-controller@28000000", handle: 41, cause: 9, harts: [0], status: "disabled")
  #expect(evidence(machine([hart(0)], [disabled, domain]), hart: 0) == .none)
  #expect(evidence(machine([hart(0, status: "disabled")], [file, domain]), hart: 0) == .none)
  #expect(evidence(machine([hart(0), hart(0)], [file, domain]), hart: 0) == .none)
  let second = imsic("interrupt-controller@29000000", handle: 42, cause: 9, harts: [0])
  #expect(evidence(machine([hart(0)], [file, second, domain]), hart: 0) == .none)
  let twice = imsic("interrupt-controller@28000000", handle: 41, cause: 9, harts: [0, 0])
  #expect(evidence(machine([hart(0)], [twice, domain]), hart: 0) == .none)
  #expect(evidence(machine([hart(0, controllers: 2)], [file, domain]), hart: 0) == .none)
  var impostor = TreeNode(name: "serial@10000000")
  impostor.properties = [("phandle", word(41))]
  #expect(evidence(machine([hart(0)], [file, domain, impostor]), hart: 0) == .none)
  // A missing or architecturally impossible interrupt width is not a usable
  // interrupt file: indirect banks beyond the implemented width need not exist.
  let silent = imsic(
    "interrupt-controller@28000000", handle: 41, cause: 9, harts: [0], numIdentities: nil)
  let impossible = imsic(
    "interrupt-controller@28000000", handle: 41, cause: 9, harts: [0], numIdentities: 64)
  #expect(evidence(machine([hart(0)], [silent, domain]), hart: 0) == .none)
  #expect(evidence(machine([hart(0)], [impossible, domain]), hart: 0) == .none)
  // Every truncation of a complete tree gives no evidence.
  let good = machine([hart(0)], [file, domain])
  #expect(evidence(good, hart: 0) == full)
  for count in 0..<good.count {
    #expect(evidence(Array(good.prefix(count)), hart: 0) == .none)
  }
}

@Test func rv64TreeInterruptEvidenceScalesWithTheTreeNotTheHartCount() {
  let ids = Array(UInt32(0)..<256)
  let tree = machine(
    ids.map { hart($0) },
    [
      imsic("interrupt-controller@28000000", handle: 41, cause: 9, harts: ids),
      aplic("interrupt-controller@d000000", parent: 41),
    ])
  let clock = ContinuousClock()
  var answered = 0
  let elapsed = clock.measure {
    for id in stride(from: 0, to: 256, by: 16) where evidence(tree, hart: UInt64(id)) == full {
      answered += 1
    }
  }
  #expect(answered == 16)
  print("rv64 tree interrupt evidence: \(tree.count) byte tree, 16 harts in \(elapsed)")
}

// ACPI.

private func le(_ value: UInt64, _ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
}

private func rintc(_ hart: UInt64, enabled: Bool = true, base: UInt64 = 0x2800_0000, size: UInt32 = 0x1000) -> [UInt8] {
  [0x18, 36, 1, 0] + le(enabled ? 1 : 0, 4) + le(hart, 8) + le(hart, 4) + le(0, 4)
    + le(base, 8) + le(UInt64(size), 4)
}
private func imsicEntry(identities: UInt16 = 255) -> [UInt8] {
  [0x19, 16, 1, 0] + le(0, 4) + le(UInt64(identities), 2) + le(255, 2) + [0, 2, 0, 24]
}
private func aplicEntry(deliveryControllers: UInt16 = 0, sources: UInt16 = 96) -> [UInt8] {
  [0x1a, 36, 1, 0] + le(0, 4) + le(0, 8) + le(UInt64(deliveryControllers), 2)
    + le(UInt64(sources), 2) + le(0, 4) + le(0xd00_0000, 8) + le(0x8000, 4)
}
private func madt(_ entries: [[UInt8]]) -> [UInt8] {
  let body = entries.flatMap { $0 }
  var bytes = Array("APIC".utf8) + le(UInt64(44 + body.count), 4) + [6, 0]
  bytes += [UInt8](repeating: 0x20, count: 26) + le(0, 8) + body
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return bytes
}
private func tableEvidence(_ table: [UInt8], hart: UInt64) -> RV64InterruptEvidence {
  madtRV64InterruptEvidence(HostBytes(table), hardwareID: hart)
}

@Test func rv64TableInterruptEvidenceNeedsTheHartsRegionTheControllerAndAMessageDomain() {
  let table = madt([rintc(0), rintc(1, base: 0), rintc(2, enabled: false), imsicEntry(), aplicEntry()])
  #expect(tableEvidence(table, hart: 0) == full)
  // No region, not enabled, not in the table.
  #expect(tableEvidence(table, hart: 1) == .none)
  #expect(tableEvidence(table, hart: 2) == .none)
  #expect(tableEvidence(table, hart: 3) == .none)
  #expect(tableEvidence(madt([rintc(0, size: 0), imsicEntry(), aplicEntry()]), hart: 0) == .none)
  // No IMSIC structure, or one without supervisor identities.
  #expect(tableEvidence(madt([rintc(0), aplicEntry()]), hart: 0) == .none)
  #expect(tableEvidence(madt([rintc(0), imsicEntry(identities: 0), aplicEntry()]), hart: 0) == .none)
  #expect(tableEvidence(madt([rintc(0), imsicEntry(identities: 64), aplicEntry()]), hart: 0) == .none)
  // No APLIC, one in direct delivery mode, or one without sources.
  #expect(tableEvidence(madt([rintc(0), imsicEntry()]), hart: 0) == fileOnly)
  #expect(tableEvidence(madt([rintc(0), imsicEntry(), aplicEntry(deliveryControllers: 1)]), hart: 0) == fileOnly)
  #expect(tableEvidence(madt([rintc(0), imsicEntry(), aplicEntry(sources: 0)]), hart: 0) == fileOnly)
  // One message domain among several is enough.
  #expect(
    tableEvidence(
      madt([rintc(0), imsicEntry(), aplicEntry(deliveryControllers: 1), aplicEntry()]), hart: 0)
      == full)
}

@Test func rv64TableInterruptEvidenceRefusesMalformedTables() {
  let good = madt([rintc(0), imsicEntry(), aplicEntry()])
  #expect(tableEvidence(madt([rintc(0), rintc(0), imsicEntry(), aplicEntry()]), hart: 0) == .none)
  #expect(tableEvidence(madt([rintc(0), imsicEntry(), imsicEntry(), aplicEntry()]), hart: 0) == .none)
  for count in 0..<good.count {
    #expect(tableEvidence(Array(good.prefix(count)), hart: 0) == .none)
  }
  // Any single flipped byte breaks the checksum.
  for index in stride(from: 0, to: good.count, by: 7) {
    var damaged = good
    damaged[index] ^= 0x40
    #expect(tableEvidence(damaged, hart: 0) == .none)
  }
}
