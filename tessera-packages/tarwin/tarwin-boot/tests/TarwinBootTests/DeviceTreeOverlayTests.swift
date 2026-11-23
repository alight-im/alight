import Testing
@testable import TarwinBoot

/// A flattened tree read back as what it means: every node's path with its
/// properties, and the memory reservations. Order and layout do not count.
extension DeviceTreeOverlayRefusal: Error {}

private struct TreeContent: Equatable {
  var properties: [String: [String: [UInt8]]] = [:]
  var reservations: [[UInt8]] = []
}

private func content(_ blob: [UInt8]) -> TreeContent {
  func word(_ offset: Int) -> Int {
    Int(blob[offset]) << 24 | Int(blob[offset + 1]) << 16 | Int(blob[offset + 2]) << 8
      | Int(blob[offset + 3])
  }
  func text(_ offset: Int) -> String {
    var end = offset
    while blob[end] != 0 { end += 1 }
    return String(decoding: blob[offset..<end], as: UTF8.self)
  }
  var result = TreeContent()
  var entry = word(16)
  while blob[entry..<(entry + 16)].contains(where: { $0 != 0 }) {
    result.reservations.append(Array(blob[entry..<(entry + 16)]))
    entry += 16
  }
  var offset = word(8)
  let strings = word(12)
  var path: [String] = []
  while true {
    switch word(offset) {
    case 1:
      let name = text(offset + 4)
      path.append(name)
      result.properties[path.joined(separator: "/"), default: [:]] = [:]
      offset = (offset + 4 + name.utf8.count + 1 + 3) & ~3
    case 2:
      path.removeLast()
      offset += 4
    case 3:
      let length = word(offset + 4)
      result.properties[path.joined(separator: "/"), default: [:]][text(strings + word(offset + 8))] =
        Array(blob[(offset + 12)..<(offset + 12 + length)])
      offset = (offset + 12 + length + 3) & ~3
    case 4: offset += 4
    default: return result
    }
  }
}

/// The tree `base` with `overlays` merged in order, in `room` bytes of
/// storage; or the first refusal.
private func merged(_ base: [UInt8], _ overlays: [[UInt8]], room: Int = 1 << 16)
  -> Result<[UInt8], DeviceTreeOverlayRefusal>
{
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: room, alignment: 8)
  let scratch = UnsafeMutableRawBufferPointer.allocate(
    byteCount: (overlays.map(\.count).max() ?? 0) + deviceTreeOverlayPathBytes, alignment: 8)
  defer {
    storage.deallocate()
    scratch.deallocate()
  }
  guard base.withUnsafeBytes({ openDeviceTree($0, into: storage) }) != nil else {
    return .failure(.malformed)
  }
  for overlay in overlays {
    if let refusal = overlay.withUnsafeBytes({
      applyDeviceTreeOverlay($0, to: storage, scratch: scratch)
    }) {
      return .failure(refusal)
    }
  }
  guard let count = deviceTreeByteCount(UnsafeRawBufferPointer(storage)) else {
    return .failure(.malformed)
  }
  return .success(Array(storage[..<count]))
}

@Test func openedTreeMeansWhatItsSourceMeans() throws {
  let opened = try merged(overlayFixtureBase, []).get()
  #expect(content(opened) == content(overlayFixtureBase))
}

@Test func overlaysWithLabelsMergeAsTheReferenceMergesThem() throws {
  // References to the tree's labels, the overlay's own phandles, and a
  // second overlay that refers to labels the first one brought.
  let ours = try merged(overlayFixtureBase, [overlayFixtureFirst, overlayFixtureSecond]).get()
  #expect(content(ours) == content(overlayFixtureMergedFirstSecond))
}

@Test func overlaysWithPathTargetsMergeAsTheReferenceMergesThem() throws {
  let ours = try merged(overlayFixtureBase, [overlayFixturePaths]).get()
  #expect(content(ours) == content(overlayFixtureMergedPaths))
}

@Test func overlayMayNotChangeWhatTheLoaderActedOn() {
  #expect(merged(overlayFixtureBase, [overlayFixtureCPUs]) == .failure(.targetProtected))
  #expect(merged(overlayFixtureBase, [overlayFixtureMemory]) == .failure(.targetProtected))
}

@Test func overlayNamingNothingInTheTreeIsRefused() {
  #expect(merged(overlayFixtureBase, [overlayFixtureAbsentPath]) == .failure(.targetMissing))
  #expect(merged(overlayFixtureBase, [overlayFixtureUnknownLabel]) == .failure(.symbolUnknown))
  // The second overlay needs the labels of the first.
  #expect(merged(overlayFixtureBase, [overlayFixtureSecond]) == .failure(.symbolUnknown))
}

@Test func mergeThatDoesNotFitIsRefused() throws {
  let opened = try merged(overlayFixtureBase, []).get()
  #expect(
    merged(overlayFixtureBase, [overlayFixtureFirst], room: opened.count) == .failure(.noRoom))
  #expect(merged(overlayFixtureBase, [], room: opened.count - 1) == .failure(.malformed))
}

@Test func damagedBlobsAreRefusedWhereverTheyAreCut() {
  // Every truncation of the overlay, and every single-byte change of its
  // header and structure, either merges or is refused; none reads outside.
  for length in 0..<overlayFixturePaths.count {
    let cut = Array(overlayFixturePaths[..<length])
    #expect(merged(overlayFixtureBase, [cut]) == .failure(.malformed))
  }
  for index in 0..<overlayFixturePaths.count {
    var changed = overlayFixturePaths
    changed[index] ^= 0x5a
    _ = merged(overlayFixtureBase, [changed])
  }
  for length in 0..<overlayFixtureBase.count {
    #expect(merged(Array(overlayFixtureBase[..<length]), []) == .failure(.malformed))
  }
}

/// A flattened tree with `count` device nodes under `/soc`, each with a
/// few properties: the size of a large platform's tree.
private func largeTree(devices count: Int) -> [UInt8] {
  var structure: [UInt8] = []
  var strings: [UInt8] = []
  var names: [String: Int] = [:]
  func word(_ value: Int) -> [UInt8] {
    [UInt8(value >> 24 & 255), UInt8(value >> 16 & 255), UInt8(value >> 8 & 255), UInt8(value & 255)]
  }
  func pad() { while structure.count % 4 != 0 { structure.append(0) } }
  func begin(_ name: String) {
    structure += word(1) + Array(name.utf8) + [0]
    pad()
  }
  func property(_ name: String, _ value: [UInt8]) {
    if names[name] == nil {
      names[name] = strings.count
      strings += Array(name.utf8) + [0]
    }
    structure += word(3) + word(value.count) + word(names[name]!) + value
    pad()
  }
  begin("")
  property("compatible", Array("tessera,large".utf8) + [0])
  begin("soc")
  for index in 0..<count {
    begin("device@\(index)")
    property("compatible", Array("test,device".utf8) + [0])
    property("reg", word(0) + word(index << 12) + word(0) + word(0x1000))
    property("phandle", word(index + 1))
    structure += word(2)
  }
  structure += word(2) + word(2) + word(9)
  let header = 40
  let total = header + 16 + structure.count + strings.count
  return word(0xd00d_feed) + word(total) + word(header + 16)
    + word(header + 16 + structure.count) + word(header) + word(17) + word(16) + word(0)
    + word(strings.count) + word(structure.count) + [UInt8](repeating: 0, count: 16) + structure
    + strings
}

@Test func overlayMergeBenchmark() throws {
  // A tree of 4,000 devices (about 400 KiB), an overlay merged into it.
  let base = largeTree(devices: 4000)
  let clock = ContinuousClock()
  var result: Result<[UInt8], DeviceTreeOverlayRefusal>?
  let elapsed = clock.measure {
    result = merged(base, [overlayFixturePaths], room: base.count + (1 << 16))
  }
  let tree = content(try #require(result).get())
  #expect(tree.properties["/soc/bridge@a000000/port"]?["remote"] != nil)
  #expect(tree.properties["/soc/device@3999"]?["compatible"] != nil)
  print("device-tree overlay into \(base.count) bytes: \(elapsed)")
}
