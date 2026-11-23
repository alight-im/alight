import KCore
import TarwinBoot
import Testing

/// A flattened device tree built from nested nodes.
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

private func list(_ names: [String]) -> [UInt8] { names.flatMap(text) }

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

private func hart(
  _ id: UInt32, extensions: [String]?, mmu: String?, status: String? = nil
) -> TreeNode {
  var node = TreeNode(name: "cpu@\(id)")
  node.properties.append(("device_type", text("cpu")))
  node.properties.append(("reg", word(id)))
  if let status { node.properties.append(("status", text(status))) }
  if let extensions { node.properties.append(("riscv,isa-extensions", list(extensions))) }
  if let mmu { node.properties.append(("mmu-type", text(mmu))) }
  return node
}

private func machine(_ harts: [TreeNode]) -> [UInt8] {
  var cpus = TreeNode(name: "cpus")
  cpus.properties = [("#address-cells", word(1)), ("#size-cells", word(0))]
  cpus.children = harts
  var root = TreeNode(name: "")
  // A sibling whose node name and properties resemble a hart's must not count.
  var decoy = TreeNode(name: "soc")
  decoy.children = [hart(0, extensions: ["i", "h"], mmu: "riscv,sv57")]
  root.children = [decoy, cpus]
  return flatten(root)
}

private func snapshot(
  _ tree: [UInt8], hart: UInt64, sbi: UInt64 = 0x0200_0000, vlenb: UInt64 = 16, words: Int = 7
) -> [UInt64]? {
  var out = Array(repeating: UInt64.max, count: words)
  let ok = out.withUnsafeMutableBufferPointer {
    treeRV64ProcessorEvidence(HostBytes(tree), hardwareID: hart, sbiVersion: sbi, vlenb: vlenb, into: $0)
  }
  return ok ? out : nil
}

private func has(_ words: [UInt64], _ bit: Int) -> Bool {
  words[1 + bit / 64] >> UInt64(bit % 64) & 1 == 1
}

@Test func rv64TreeEvidenceReadsOnlyTheNamedHart() throws {
  let tree = machine([
    hart(0, extensions: ["i", "m", "zicfiss"], mmu: "riscv,sv39"),
    hart(1, extensions: ["i", "zicfilp", "svinval"], mmu: "riscv,sv57"),
  ])
  let first = try #require(snapshot(tree, hart: 0, sbi: 7, vlenb: 32))
  let second = try #require(snapshot(tree, hart: 1, sbi: 9, vlenb: 64))
  // Each snapshot carries its own hart's extensions and the caller's facts.
  #expect(first[1...3] != second[1...3])
  #expect(first[4] == 7 && first[6] == 32 && second[4] == 9 && second[6] == 64)
  // Sv39 alone offers neither larger mode; Sv57 offers both.
  #expect(first[5] == 0 && second[5] == 3)
  #expect(snapshot(tree, hart: 2) == nil)
}

@Test func rv64TreeEvidenceExpandsCompositeNamesAndPagedModes() throws {
  let separate = try #require(snapshot(machine([
    hart(0, extensions: [
      "i", "zba", "zbb", "zbs", "h", "ssstateen", "shcounterenw", "shvstvala", "shtvala",
      "shvstvecd", "shvsatpa", "shgatpa",
    ], mmu: "riscv,sv48")
  ]), hart: 0))
  let composite = try #require(snapshot(machine([
    hart(0, extensions: ["i", "b", "sha"], mmu: "riscv,sv48")
  ]), hart: 0))
  #expect(separate == composite)
  // A paged hart has Sv39 and Svbare; an unpaged one states neither.
  let bare = try #require(snapshot(machine([
    hart(0, extensions: ["i", "b", "sha"], mmu: "riscv,none")
  ]), hart: 0))
  #expect(bare[5] == 0 && composite[5] == 1)
  #expect(bare[1] != composite[1])
  // Unknown names and names that only begin like a known one add nothing.
  let noisy = try #require(snapshot(machine([
    hart(0, extensions: ["i", "b", "sha", "xvendor", "zbbx", "zb", "svinva"], mmu: "riscv,sv48")
  ]), hart: 0))
  #expect(noisy == composite)
}

@Test func rv64TreeEvidenceRefusesIncompleteOrAmbiguousHarts() {
  #expect(snapshot(machine([hart(0, extensions: nil, mmu: "riscv,sv48")]), hart: 0) == nil)
  #expect(snapshot(machine([hart(0, extensions: ["i"], mmu: nil)]), hart: 0) == nil)
  #expect(snapshot(machine([hart(0, extensions: ["i"], mmu: "riscv,sv48", status: "disabled")]), hart: 0) == nil)
  #expect(snapshot(machine([
    hart(0, extensions: ["i"], mmu: "riscv,sv48"), hart(0, extensions: ["i"], mmu: "riscv,sv48"),
  ]), hart: 0) == nil)
  let good = machine([hart(0, extensions: ["i"], mmu: "riscv,sv48")])
  #expect(snapshot(good, hart: 0) != nil)
  #expect(snapshot(good, hart: 0, words: 6) == nil)
  // Every truncation of a good tree is refused and leaves no partial evidence.
  for count in 0..<good.count {
    var out = Array(repeating: UInt64.max, count: 7)
    let ok = out.withUnsafeMutableBufferPointer {
      treeRV64ProcessorEvidence(
        HostBytes(Array(good.prefix(count))), hardwareID: 0, sbiVersion: 1, vlenb: 16, into: $0)
    }
    #expect(!ok && out.allSatisfy { $0 == 0 })
  }
}

@Test func rv64TreeEvidenceScalesWithTheTreeNotTheHartCount() throws {
  // 256 harts with long lists: one pass over the tree answers for any hart.
  let names = ["i", "m", "a", "f", "d", "c", "b", "v", "sha", "sstc", "svinval", "svnapot", "svpbmt"]
  let tree = machine((0..<256).map { hart(UInt32($0), extensions: names, mmu: "riscv,sv48") })
  let clock = ContinuousClock()
  var answered = 0
  let elapsed = clock.measure {
    for id in stride(from: 0, to: 256, by: 16) where snapshot(tree, hart: UInt64(id)) != nil {
      answered += 1
    }
  }
  #expect(answered == 16)
  print("rv64 tree evidence: \(tree.count) byte tree, 16 harts in \(elapsed)")
}
