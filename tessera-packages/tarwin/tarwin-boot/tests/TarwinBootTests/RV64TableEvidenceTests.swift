import KCore
import TarwinBoot
import Testing

private func le(_ value: UInt64, _ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
}

/// One RHCT node: type, length, revision, body.
private func node(_ type: UInt16, _ body: [UInt8]) -> [UInt8] {
  le(UInt64(type), 2) + le(UInt64(6 + body.count), 2) + le(1, 2) + body
}

private func isaNode(_ isa: String) -> [UInt8] {
  var text = Array(isa.utf8) + [0]
  let stated = text.count
  if text.count % 2 != 0 { text.append(0) }
  return node(0, le(UInt64(stated), 2) + text)
}

private func mmuNode(_ type: UInt8) -> [UInt8] { node(2, [0, type]) }
private let cmoNode = node(1, [0, 6, 0, 6])

private func hartNode(_ uid: UInt32, _ offsets: [Int]) -> [UInt8] {
  node(0xffff, le(UInt64(offsets.count), 2) + le(UInt64(uid), 4)
    + offsets.flatMap { le(UInt64($0), 4) })
}

/// A checksummed RHCT whose node array holds `nodes` in order.
private func rhct(_ nodes: [[UInt8]]) -> [UInt8] {
  let body = nodes.flatMap { $0 }
  var bytes = Array("RHCT".utf8) + le(UInt64(56 + body.count), 4) + [1, 0]
  bytes += [UInt8](repeating: 0x20, count: 26)
  bytes += le(0, 4) + le(10_000_000, 8) + le(UInt64(nodes.count), 4) + le(56, 4) + body
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return bytes
}

/// Shared nodes first, then one hart info node per hart: each hart is given
/// the indices of the shared nodes that describe it.
private func machine(shared: [[UInt8]], harts: [(uid: UInt32, nodes: [Int])]) -> [UInt8] {
  var offsets: [Int] = []
  var at = 56
  for item in shared {
    offsets.append(at)
    at += item.count
  }
  return rhct(shared + harts.map { hartNode($0.uid, $0.nodes.map { offsets[$0] }) })
}

private func snapshot(
  _ table: [UInt8], uid: UInt32, sbi: UInt64 = 0x0200_0000, vlenb: UInt64 = 16, words: Int = 7
) -> [UInt64]? {
  var out = Array(repeating: UInt64.max, count: words)
  let ok = out.withUnsafeMutableBufferPointer {
    tableRV64ProcessorEvidence(
      HostBytes(table), processorUID: uid, sbiVersion: sbi, vlenb: vlenb, into: $0)
  }
  return ok ? out : nil
}

// The same hart described to the device-tree reducer.
private func word(_ value: UInt32) -> [UInt8] { le(UInt64(value.byteSwapped), 4) }
private func text(_ value: String) -> [UInt8] { Array(value.utf8) + [0] }
private func tree(extensions: [String], mmu: String) -> [UInt8] {
  var strings: [UInt8] = []
  var body: [UInt8] = []
  func pad() { while body.count % 4 != 0 { body.append(0) } }
  func open(_ name: String) {
    body += word(1) + text(name)
    pad()
  }
  func property(_ name: String, _ value: [UInt8]) {
    body += word(3) + word(UInt32(value.count)) + word(UInt32(strings.count)) + value
    strings += text(name)
    pad()
  }
  open("")
  open("cpus")
  property("#address-cells", word(1))
  open("cpu@0")
  property("reg", word(0))
  property("riscv,isa-extensions", extensions.flatMap(text))
  property("mmu-type", text(mmu))
  body += word(2) + word(2) + word(2) + word(9)
  let structure = 56, names = structure + body.count
  var blob = word(0xd00d_feed) + word(UInt32(names + strings.count)) + word(UInt32(structure))
  blob += word(UInt32(names)) + word(40) + word(17) + word(16) + word(0)
  blob += word(UInt32(strings.count)) + word(UInt32(body.count))
  return blob + Array(repeating: 0, count: 16) + body + strings
}

private func treeSnapshot(extensions: [String], mmu: String) -> [UInt64]? {
  var out = Array(repeating: UInt64.max, count: 7)
  let ok = out.withUnsafeMutableBufferPointer {
    treeRV64ProcessorEvidence(
      HostBytes(tree(extensions: extensions, mmu: mmu)), hardwareID: 0, sbiVersion: 0x0200_0000,
      vlenb: 16, into: $0)
  }
  return ok ? out : nil
}

@Test func rv64TableEvidenceAgreesWithTheDeviceTreeForm() throws {
  // One hart, described both ways: the two reducers must produce one snapshot.
  let names = [
    "i", "m", "a", "f", "d", "c", "b", "v", "h", "zicsr", "zifencei", "zic64b", "za64rs",
    "zicfiss", "ss1p13", "ssaia", "sstc", "sha", "svinval", "svnapot", "svpbmt",
  ]
  let fromTree = try #require(treeSnapshot(extensions: names, mmu: "riscv,sv48"))
  let string = "rv64imafdcbvh_zicsr_zifencei_zic64b_za64rs_zicfiss_ss1p13_ssaia_sstc_sha_svinval_svnapot_svpbmt"
  let table = machine(shared: [isaNode(string), cmoNode, mmuNode(1)], harts: [(0, [0, 1, 2])])
  #expect(try #require(snapshot(table, uid: 0)) == fromTree)
  // `g`, versions on single letters and on multi-letter names say the same.
  let versioned = "rv64g2p1c2bv1p0h_zic64b_za64rs1p0_zicfiss_ss1p13_ssaia1_sstc_sha_svinval_svnapot_svpbmt_xvendor9"
  let again = machine(shared: [isaNode(versioned), mmuNode(1)], harts: [(0, [0, 1])])
  #expect(try #require(snapshot(again, uid: 0)) == fromTree)
  for (mmu, type) in [("riscv,sv39", UInt8(0)), ("riscv,sv57", UInt8(2))] {
    let other = machine(shared: [isaNode(string), mmuNode(type)], harts: [(0, [0, 1])])
    #expect(try #require(snapshot(other, uid: 0)) == treeSnapshot(extensions: names, mmu: mmu))
  }
}

@Test func rv64TableEvidenceReadsOnlyTheNamedHart() throws {
  let table = machine(
    shared: [isaNode("rv64im_zicfiss"), isaNode("rv64i_zicfilp_svinval"), mmuNode(0), mmuNode(2)],
    harts: [(7, [0, 2]), (9, [1, 3])])
  let first = try #require(snapshot(table, uid: 7, sbi: 7, vlenb: 32))
  let second = try #require(snapshot(table, uid: 9, sbi: 9, vlenb: 64))
  #expect(first[1...3] != second[1...3])
  #expect(first[4] == 7 && first[6] == 32 && second[4] == 9 && second[6] == 64)
  #expect(first[5] == 0 && second[5] == 3)
  #expect(snapshot(table, uid: 8) == nil)
}

@Test func rv64TableEvidenceRefusesIncompleteOrAmbiguousHarts() {
  let isa = isaNode("rv64imac_sstc"), mmu = mmuNode(1)
  let good = machine(shared: [isa, mmu], harts: [(0, [0, 1])])
  #expect(snapshot(good, uid: 0) != nil)
  #expect(snapshot(good, uid: 0, words: 6) == nil)
  // No ISA string, no MMU node, two of either, a hart named twice.
  #expect(snapshot(machine(shared: [isa, mmu], harts: [(0, [1])]), uid: 0) == nil)
  #expect(snapshot(machine(shared: [isa, mmu], harts: [(0, [0])]), uid: 0) == nil)
  #expect(snapshot(machine(shared: [isa, isa, mmu], harts: [(0, [0, 1, 2])]), uid: 0) == nil)
  #expect(snapshot(machine(shared: [isa, mmu, mmu], harts: [(0, [0, 1, 2])]), uid: 0) == nil)
  #expect(snapshot(machine(shared: [isa, mmu], harts: [(0, [0, 1]), (0, [0, 1])]), uid: 0) == nil)
  // Not an RV64 string, an unknown paged mode, an offset into the middle of
  // a node, a string without its terminator.
  #expect(snapshot(machine(shared: [isaNode("rv32imac"), mmu], harts: [(0, [0, 1])]), uid: 0) == nil)
  #expect(snapshot(machine(shared: [isa, mmuNode(3)], harts: [(0, [0, 1])]), uid: 0) == nil)
  #expect(snapshot(rhct([isa, mmu, hartNode(0, [56 + 2, 56 + isa.count])]), uid: 0) == nil)
  var open = good
  open[56 + 8 + 13] = 0x78
  open[9] = 0
  open[9] = 0 &- open.reduce(0, &+)
  #expect(snapshot(open, uid: 0) == nil)
  // A flipped bit and every truncation are refused and leave no evidence.
  for count in 0...good.count {
    var bytes = Array(good.prefix(count))
    if count == good.count { bytes[60] ^= 1 }
    var out = Array(repeating: UInt64.max, count: 7)
    let ok = out.withUnsafeMutableBufferPointer {
      tableRV64ProcessorEvidence(
        HostBytes(bytes), processorUID: 0, sbiVersion: 1, vlenb: 16, into: $0)
    }
    #expect(!ok && out.allSatisfy { $0 == 0 })
  }
}

@Test func rv64TableEvidenceScalesWithTheTableNotTheHartCount() throws {
  // 4096 harts sharing three nodes: one pass over the table answers for any.
  let string = "rv64imafdcbvh_zicsr_zifencei_zic64b_za64rs_zicfiss_ss1p13_ssaia_sstc_sha_svinval_svnapot_svpbmt"
  let table = machine(
    shared: [isaNode(string), cmoNode, mmuNode(1)],
    harts: (0..<4096).map { (UInt32($0), [0, 1, 2]) })
  let clock = ContinuousClock()
  var answered = 0
  let elapsed = clock.measure {
    for uid in stride(from: 0, to: 4096, by: 256) where snapshot(table, uid: UInt32(uid)) != nil {
      answered += 1
    }
  }
  #expect(answered == 16)
  print("rv64 table evidence: \(table.count) byte table, 16 harts in \(elapsed)")
}
