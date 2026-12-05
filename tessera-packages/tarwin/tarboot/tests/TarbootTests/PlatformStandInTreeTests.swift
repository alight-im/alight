import Foundation
import Tarboot
import TarwinBoot
import Testing

/// The device tree the UEFI platform stand-in publishes
/// (`uefi/qemu/platform/Main.swift`), read out of its source so the fixture
/// is held to the contract tarboot's overlay composition validates on the
/// machine: the tree must be a well-formed version-17 flattened tree or the
/// boot set's overlays have nothing to merge into and every overlay-carrying
/// set is refused (BO-098).
private func platformStandInTree() -> [UInt8]? {
  var url = URL(fileURLWithPath: #filePath)
  for _ in 0..<3 { url.deleteLastPathComponent() }
  url.appendPathComponent("uefi/qemu/platform/Main.swift")
  guard let text = try? String(contentsOf: url, encoding: .utf8),
    let start = text.range(of: "InlineArray<72, UInt8> = ["),
    let end = text.range(of: "]", range: start.upperBound..<text.endIndex)
  else { return nil }
  var bytes: [UInt8] = []
  for token in text[start.upperBound..<end.lowerBound].split(separator: ",") {
    let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { continue }
    guard trimmed.hasPrefix("0x"), let byte = UInt8(trimmed.dropFirst(2), radix: 16)
    else { return nil }
    bytes.append(byte)
  }
  return bytes.count == 72 ? bytes : nil
}

private struct TreeWriter {
  var structure: [UInt8] = []
  var strings: [UInt8] = []
  var offsets: [String: Int] = [:]

  mutating func word(_ value: UInt32) {
    for shift in [24, 16, 8, 0] { structure.append(UInt8(truncatingIfNeeded: value >> shift)) }
  }

  mutating func pad() {
    while structure.count % 4 != 0 { structure.append(0) }
  }

  mutating func stringOffset(_ key: String) -> Int {
    if let offset = offsets[key] { return offset }
    let offset = strings.count
    strings.append(contentsOf: key.utf8)
    strings.append(0)
    offsets[key] = offset
    return offset
  }

  mutating func node(
    _ name: String, _ properties: [(String, [UInt8])], _ children: [TreeNode]
  ) {
    word(1)
    structure.append(contentsOf: name.utf8)
    structure.append(0)
    pad()
    for (key, value) in properties {
      let offset = stringOffset(key)
      word(3)
      word(UInt32(value.count))
      word(UInt32(offset))
      structure.append(contentsOf: value)
      pad()
    }
    for child in children { node(child.name, child.properties, child.children) }
    word(2)
  }
}

private struct TreeNode {
  let name: String
  let properties: [(String, [UInt8])]
  let children: [TreeNode]

  init(_ name: String, _ properties: [(String, [UInt8])], _ children: [TreeNode]) {
    self.name = name
    self.properties = properties
    self.children = children
  }
}

private func flatten(_ root: TreeNode) -> [UInt8] {
  var writer = TreeWriter()
  writer.node(root.name, root.properties, root.children)
  writer.word(9)
  let structureAt = 40 + 16
  let stringsAt = structureAt + writer.structure.count
  let total = stringsAt + writer.strings.count
  var tree: [UInt8] = []
  for field in [
    UInt32(0xd00d_feed), UInt32(total), UInt32(structureAt), UInt32(stringsAt), 40, 17, 16, 0,
    UInt32(writer.strings.count), UInt32(writer.structure.count),
  ] {
    for shift in [24, 16, 8, 0] { tree.append(UInt8(truncatingIfNeeded: field >> shift)) }
  }
  tree.append(contentsOf: [UInt8](repeating: 0, count: 16))
  tree.append(contentsOf: writer.structure)
  tree.append(contentsOf: writer.strings)
  return tree
}

/// The overlay `soc/qemu/overlay.py` writes into every QEMU boot set: one
/// fragment aimed at the root adding `/tarboot-overlay-test`.
private func qemuBootSetOverlay() -> [UInt8] {
  flatten(
    TreeNode("", [], [
      TreeNode("fragment@0", [("target-path", [47, 0])], [
        TreeNode("__overlay__", [], [
          TreeNode(
            "tarboot-overlay-test",
            [("compatible", Array("tessera,overlay-test\0".utf8))], [])
        ])
      ])
    ]))
}

@Test func platformStandInTreeIsWellFormedForTheOverlayComposition() {
  guard let tree = platformStandInTree() else {
    Issue.record("the platform stand-in's device tree is unreadable")
    return
  }
  #expect(tree.withUnsafeBytes { deviceTreeByteCount($0) } == tree.count)
}

@Test func platformStandInTreeTakesTheBootSetOverlay() {
  guard let tree = platformStandInTree() else {
    Issue.record("the platform stand-in's device tree is unreadable")
    return
  }
  let overlay = qemuBootSetOverlay()
  var storage = [UInt8](repeating: 0, count: tree.count + bootDeviceTreeOverlayRoom)
  var scratch = [UInt8](repeating: 0, count: overlay.count + deviceTreeOverlayPathBytes)
  let merged: Bool = tree.withUnsafeBytes { source in
    storage.withUnsafeMutableBytes { storageBytes in
      guard openDeviceTree(source, into: storageBytes) != nil else { return false }
      return overlay.withUnsafeBytes { overlayBytes in
        scratch.withUnsafeMutableBytes { scratchBytes in
          applyDeviceTreeOverlay(overlayBytes, to: storageBytes, scratch: scratchBytes) == nil
        }
      }
    }
  }
  guard merged else {
    Issue.record("the boot set's overlay does not merge into the stand-in's tree")
    return
  }
  #expect(
    storage.withUnsafeBytes {
      deviceTreeProperty($0, path: "/tarboot-overlay-test", name: "compatible") != nil
    })
}

@Test func zeroStructureSizeIsNotAWellFormedTree() {
  guard var tree = platformStandInTree() else {
    Issue.record("the platform stand-in's device tree is unreadable")
    return
  }
  // The failure this fixture guard exists for: a structure block size of
  // zero leaves every header offset consistent-looking while the tree holds
  // no nodes at all, so the overlay composition refuses it.
  for index in 36..<40 { tree[index] = 0 }
  #expect(tree.withUnsafeBytes { deviceTreeByteCount($0) } == nil)
}
