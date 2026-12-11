import Foundation
import Testing

@testable import TarwinDebugImage

private func runMapPacket(
  _ text: String, regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)],
  invalidate: Bool = false
) -> String? {
  var session = RemoteStop()
  let connected = session.connect(true, true, { true })
  #expect(connected)
  let bytes = Array(text.utf8)
  var output: [UInt8] = []
  var dropped = false
  _ = handleDebugPacket(
    &session, UInt64(bytes.count), { bytes[Int($0)] },
    registerBytes: 0,
    getRegisterByte: { _ in 0 },
    setRegisterByte: { _, _ in false },
    readMemory: { _ in nil },
    writeMemory: { _, _ in false },
    continueAll: { true },
    stepAll: { true },
    memoryMapRegionCount: UInt64(regions.count),
    memoryMapRegion: { index in
      if invalidate && regions.count > 1 && index == UInt64(regions.count - 1) { return nil }
      guard index < UInt64(regions.count) else { return nil }
      return regions[Int(index)]
    },
    send: { output.append($0) })
  guard output.count >= 4, output[0] == 36, output[output.count - 3] == 35 else {
    return nil
  }
  var payload: [UInt8] = []
  var index = 1
  while index < output.count - 3 {
    var byte = output[index]
    if byte == 125 {  // }
      index += 1
      guard index < output.count - 3 else { dropped = true; break }
      byte = output[index] ^ 0x20
    }
    payload.append(byte)
    index += 1
  }
  #expect(!dropped)
  return String(decoding: payload, as: UTF8.self)
}

/// Read the whole document through bounded chunks the way a debugger does:
/// every chunk answered with 'm' means more, the chunk answered with 'l'
/// ends the transfer.
private func readWholeMap(
  regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)], chunk: UInt64 = 64
) -> String? {
  var document = ""
  var offset: UInt64 = 0
  while true {
    guard
      let reply = runMapPacket(
        "qXfer:memory-map:read::\(String(offset, radix: 16)),\(String(chunk, radix: 16))",
        regions: regions)
    else { return nil }
    guard let marker = reply.first else { return nil }
    document += String(reply.dropFirst())
    if marker == "l" { return document }
    if marker != "m" { return nil }
    offset += UInt64(reply.count - 1)
  }
}

@Test
func memoryMapAdvertisedOnlyForValidRegionEvidence() {
  let regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (0x4000_0000, 0x4000_0000, .ram)
  ]
  let advertised = runMapPacket("qSupported", regions: regions)
  #expect(advertised?.contains("qXfer:memory-map:read+") == true)
  let absent = runMapPacket("qSupported", regions: [])
  #expect(absent?.contains("qXfer:memory-map:read+") == false)
  #expect(runMapPacket("qMemoryRegionInfoSupported", regions: regions) == "OK")
  #expect(runMapPacket("qMemoryRegionInfoSupported", regions: []) == "")
  // Overlapping, zero-length, wrapping and descending regions are no memory
  // map: the feature is not advertised and reads receive no document.
  for broken in [
    [(0x1000, 0x1000, .ram), (0x1800, 0x1000, .ram)],
    [(0x1000, 0, .ram)],
    [(0xffff_ffff_ffff_f000, 0x2000, .ram)],
    [(0x2000, 0x1000, .ram), (0x1000, 0x1000, .ram)],
  ] as [[(start: UInt64, length: UInt64, type: DebugMemoryType)]] {
    #expect(runMapPacket("qSupported", regions: broken)?.contains("memory-map") == false)
    #expect(runMapPacket("qMemoryRegionInfoSupported", regions: broken) == "")
    #expect(runMapPacket("qXfer:memory-map:read::0,40", regions: broken) == "")
  }
  // A region accessor that stops answering mid-list is no evidence either.
  #expect(
    runMapPacket(
      "qXfer:memory-map:read::0,40",
      regions: [(0x1000, 0x1000, .ram), (0x2000, 0x1000, .ram)], invalidate: true) == "")
}

@Test
func memoryMapAcceptsARegionEndingAtTheTopOfTheAddressSpace() {
  let exactTop: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (0xffff_ffff_ffff_f000, 0x1000, .ram)
  ]
  let beyondTop: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (0xffff_ffff_ffff_f001, 0x1000, .ram)
  ]
  // The end of the first region is UInt64.max exactly. That valid boundary
  // must not overflow validation; one byte further is not a region.
  #expect(runMapPacket("qSupported", regions: exactTop)?.contains("memory-map") == true)
  #expect(runMapPacket("qSupported", regions: beyondTop)?.contains("memory-map") == false)
}

@Test
func memoryMapDocumentRoundTripsTheCompositionRegions() {
  let regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (0x0, 0x4000_0000, .ram),
    (0x4000_0000, 0x800_0000, .rom),
    (0x9000_0000, 0x100_0000, .flash),
  ]
  guard let document = readWholeMap(regions: regions) else {
    Issue.record("no document")
    return
  }
  // The wire contract is XML: parse the region elements back out of the
  // document the debugger received and compare them with the evidence.
  var parsed: [(type: String, start: UInt64, length: UInt64)] = []
  for element in document.components(separatedBy: "<memory ") {
    guard element.hasPrefix("type=\"") else { continue }
    let fields = element.components(separatedBy: "\"")
    guard fields.count >= 6, fields[2] == " start=", fields[4] == " length=" else {
      Issue.record("malformed element \(element)")
      return
    }
    guard let start = UInt64(String(fields[3]).dropFirst(2), radix: 16),
      let length = UInt64(String(fields[5]).dropFirst(2), radix: 16)
    else {
      Issue.record("malformed numbers \(element)")
      return
    }
    parsed.append((String(fields[1]), start, length))
  }
  #expect(parsed.count == regions.count)
  for (index, region) in regions.enumerated() {
    let typeName: String
    switch region.type {
    case .ram: typeName = "ram"
    case .rom: typeName = "rom"
    case .flash: typeName = "flash"
    }
    #expect(parsed[index].type == typeName)
    #expect(parsed[index].start == region.start)
    #expect(parsed[index].length == region.length)
  }
  #expect(document.hasPrefix("<?xml version=\"1.0\"?>"))
  #expect(document.contains("<memory-map>"))
  #expect(document.hasSuffix("</memory-map>"))
}

@Test
func memoryMapReadsAreExactAboutForm() {
  let regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (0x1000, 0x4000, .ram)
  ]
  // A nonempty annex, a missing length and a zero length are not the read.
  #expect(runMapPacket("qXfer:memory-map:read:flash:0,40", regions: regions) == "")
  #expect(runMapPacket("qXfer:memory-map:read::0", regions: regions) == "")
  #expect(runMapPacket("qXfer:memory-map:read::0,0", regions: regions) == "")
  // Reading past the document's end is the protocol's empty final chunk.
  guard let document = readWholeMap(regions: regions) else {
    Issue.record("no document")
    return
  }
  let pastEnd = runMapPacket(
    "qXfer:memory-map:read::\(String(document.count + 1, radix: 16)),40", regions: regions)
  #expect(pastEnd == "l")
  // A composition without regions answers with the unsupported empty reply.
  #expect(runMapPacket("qXfer:memory-map:read::0,40", regions: []) == "")
}

/// A mutation-dispatch harness: kernel memory the packet's write accessors
/// back, the composition's memory-map evidence, and optionally a software
/// breakpoint table of one architecture.
private final class PatchRig {
  var memory: [UInt8]
  let base: UInt64
  let regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)]
  var session = RemoteStop()
  let tableRegion: UnsafeMutableRawPointer?
  var table: DebugBreakpointTable?

  init(
    bytes: Int, base: UInt64,
    regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)],
    architecture: DebugTargetArchitecture? = nil
  ) {
    memory = [UInt8](repeating: 0, count: bytes)
    self.base = base
    self.regions = regions
    if let architecture {
      let needed = DebugBreakpointTable.regionBytes(breakpoints: 8)!
      let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(needed), alignment: 8)
      tableRegion = storage
      table = DebugBreakpointTable(
        region: storage, bytes: needed, breakpoints: 8, architecture: architecture)
    } else {
      tableRegion = nil
    }
    _ = session.connect(true, true, { true })
  }
  deinit { tableRegion?.deallocate() }

  // The accessors are plain memory: these tests evidence the patch gate,
  // not the breakpoint byte illusion, and a table mutation in flight must
  // not overlap an access of the same property.
  func readMemory(_ address: UInt64) -> UInt8? {
    guard address >= base, address - base < UInt64(memory.count) else { return nil }
    return memory[Int(address - base)]
  }
  func writeMemory(_ address: UInt64, _ byte: UInt8) -> Bool {
    guard address >= base, address - base < UInt64(memory.count) else { return false }
    memory[Int(address - base)] = byte
    return true
  }

  /// Run one packet through the production dispatch and decode the reply
  /// payload, unescaping the protocol's binary output.
  func packet(_ text: String) -> String? {
    let bytes = Array(text.utf8)
    var output: [UInt8] = []
    let architecture: DebugTargetArchitecture? = table != nil ? .aarch64 : nil
    _ = handleDebugPacket(
      &session, UInt64(bytes.count), { bytes[Int($0)] },
      registerBytes: 0,
      getRegisterByte: { _ in 0 },
      setRegisterByte: { _, _ in false },
      readMemory: readMemory,
      writeMemory: writeMemory,
      continueAll: { true },
      stepAll: { true },
      setBreakpoint: { type, address, kind in
        guard type == .software, self.table != nil else { return false }
        return self.table!.set(address: address, kind: kind, read: self.readMemory, write: self.writeMemory)
      },
      clearBreakpoint: { type, address, kind in
        guard type == .software, self.table != nil else { return false }
        return self.table!.clear(address: address, kind: kind, write: self.writeMemory)
      },
      targetArchitecture: architecture,
      memoryMapRegionCount: UInt64(regions.count),
      memoryMapRegion: { index in
        guard index < UInt64(regions.count) else { return nil }
        return regions[Int(index)]
      },
      send: { output.append($0) })
    guard output.count >= 4, output[0] == 36, output[output.count - 3] == 35 else { return nil }
    var payload: [UInt8] = []
    var index = 1
    while index < output.count - 3 {
      var byte = output[index]
      if byte == 125 {
        index += 1
        guard index < output.count - 3 else { return nil }
        byte = output[index] ^ 0x20
      }
      payload.append(byte)
      index += 1
    }
    return String(decoding: payload, as: UTF8.self)
  }

  func hex(_ value: UInt64) -> String { String(value, radix: 16) }
}

@Test
func aMemoryWriteInsideRamChangesMemoryAndOneOutsideItChangesNothing() {
  // 4 KiB of ram at the base, then a hole, then rom.
  let base: UInt64 = 0x4000_0000
  let regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (base, 0x1000, .ram),
    (base + 0x2000, 0x1000, .rom),
  ]
  let rig = PatchRig(bytes: 0x1000, base: base, regions: regions)
  // A write wholly inside ram succeeds and the bytes land.
  let inside = rig.packet("M\(rig.hex(base + 0x100)),2:abcd")
  #expect(inside == "OK")
  #expect(rig.memory[0x100] == 0xab)
  #expect(rig.memory[0x101] == 0xcd)
  // The same write through the binary X command lands too.
  let binary = rig.packet("X\(rig.hex(base + 0x102)),2:\u{1}\u{2}")
  #expect(binary == "OK")
  #expect(rig.memory[0x102] == 1)
  #expect(rig.memory[0x103] == 2)
  // A write into the hole is refused without touching memory.
  let before = rig.memory
  #expect(rig.packet("M\(rig.hex(base + 0x1000)),2:abcd") == "E01")
  // A write into rom is refused: bytes there cannot be patched.
  #expect(rig.packet("M\(rig.hex(base + 0x2000)),2:abcd") == "E01")
  // A write that begins inside ram but crosses its end into the hole is
  // refused whole: no prefix of it mutates the machine.
  #expect(rig.packet("M\(rig.hex(base + 0xffe)),4:aabbccdd") == "E01")
  #expect(rig.packet("X\(rig.hex(base + 0xffe)),4:abcd") == "E01")
  #expect(rig.memory == before)
}

@Test
func aMemoryWriteWithoutMapEvidenceKeepsTheAccessorsAnswer() {
  let base: UInt64 = 0x4000_0000
  let rig = PatchRig(bytes: 0x1000, base: base, regions: [])
  #expect(rig.packet("M\(rig.hex(base + 0x10)),2:abcd") == "OK")
  #expect(rig.memory[0x10] == 0xab)
  // Outside the backing memory the accessor itself refuses; that behavior
  // is unchanged where no memory map exists.
  #expect(rig.packet("M\(rig.hex(base + 0x2000)),2:abcd") == "E01")
}

@Test
func aSoftwareBreakpointNeedsPatchableMemory() {
  let base: UInt64 = 0x4000_0000
  let regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (base, 0x1000, .ram),
    (base + 0x2000, 0x1000, .rom),
  ]
  let rig = PatchRig(bytes: 0x1000, base: base, regions: regions, architecture: .aarch64)
  // Inside ram the insertion succeeds and the break instruction is planted.
  #expect(rig.packet("Z0,\(rig.hex(base + 0x40)),4") == "OK")
  #expect(rig.memory[0x40] == 0x00)
  #expect(rig.memory[0x41] == 0x00)
  #expect(rig.memory[0x42] == 0x20)
  #expect(rig.memory[0x43] == 0xd4)
  let planted = rig.memory
  // In the hole and in rom the insertion is refused and memory is as it was.
  #expect(rig.packet("Z0,\(rig.hex(base + 0x1000)),4") == "E01")
  #expect(rig.packet("Z0,\(rig.hex(base + 0x2000)),4") == "E01")
  #expect(rig.memory == planted)
  // An aligned insertion straddling the end of ram is refused whole: with a
  // ram region 0x102 bytes long, the four-byte instruction at its last
  // aligned address reaches two bytes past the evidence.
  let short: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (base, 0x102, .ram)
  ]
  let straddle = PatchRig(bytes: 0x1000, base: base, regions: short, architecture: .aarch64)
  #expect(straddle.packet("Z0,\(straddle.hex(base + 0x100)),4") == "E01")
  #expect(straddle.table?.count == 0)
  // Clearing the planted breakpoint is never gated by the map: the original
  // bytes go back.
  #expect(rig.packet("z0,\(rig.hex(base + 0x40)),4") == "OK")
  #expect(rig.table?.count == 0)
  #expect(rig.memory[0x42] == 0)
}

@Test
func thePatchGateFollowsTheRegionEvidenceExactly() {
  // Unit-level behavior of the coverage walk itself.
  let regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (0x1000, 0x1000, .ram),
    (0x2000, 0x1000, .flash),
    (0x3000, 0x1000, .ram),
  ]
  let accessor: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)? = { index in
    guard index < UInt64(regions.count) else { return nil }
    return regions[Int(index)]
  }
  func forbids(_ address: UInt64, _ length: UInt64) -> Bool {
    debugMemoryMapForbidsPatch(
      regionCount: UInt64(regions.count), region: accessor, address: address, length: length)
  }
  // Wholly inside either ram region: allowed. Contiguous coverage spanning
  // nothing is not possible here because the regions are disjoint.
  #expect(!forbids(0x1000, 0x1000))
  #expect(!forbids(0x3000, 0x800))
  // Flash, holes, straddles and a wrapped range are forbidden.
  #expect(forbids(0x2000, 1))
  #expect(forbids(0x1fff, 2))
  #expect(forbids(0x4000, 1))
  #expect(forbids(0xffff_ffff_ffff_ffff, 2))
  // Zero length is never forbidden; an empty or invalid map holds no opinion.
  #expect(!forbids(0x2000, 0))
  #expect(
    !debugMemoryMapForbidsPatch(
      regionCount: 0, region: { _ in nil }, address: 0x2000, length: 8))
  let invalid: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)? = { _ in
    (0x1000, 0, .ram)
  }
  #expect(
    !debugMemoryMapForbidsPatch(
      regionCount: 1, region: invalid, address: 0x1000, length: 8))
}

@Test
func memoryRegionInfoAnswersValidRegionsAndHolesFromTheSameMapEvidence() {
  let regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (0x1000, 0x1000, .ram),
    (0x3000, 0x1000, .rom),
  ]
  // A valid region reports the whole containing region. The backing type is
  // not execution-permission evidence, so the reply uses the protocol's
  // defined rwx fallback rather than inventing an execute bit.
  #expect(
    runMapPacket("qMemoryRegionInfo:1000", regions: regions)
      == "start:1000;size:1000;permissions:rwx;")
  #expect(
    runMapPacket("qMemoryRegionInfo:1fff", regions: regions)
      == "start:1000;size:1000;permissions:rwx;")
  #expect(
    runMapPacket("qMemoryRegionInfo:3000", regions: regions)
      == "start:3000;size:1000;permissions:rwx;")

  // Holes start at the asked address and extend exactly to the next valid
  // region. Before the first region, that is the distance to region zero.
  #expect(runMapPacket("qMemoryRegionInfo:2000", regions: regions) == "start:2000;size:1000;")
  #expect(runMapPacket("qMemoryRegionInfo:2fff", regions: regions) == "start:2fff;size:1;")
  #expect(runMapPacket("qMemoryRegionInfo:400", regions: regions) == "start:400;size:c00;")
  // After the last region the hole reaches the end of the 64-bit address
  // space. The absent permissions field is what tells LLDB it is unmapped.
  #expect(
    runMapPacket("qMemoryRegionInfo:4000", regions: regions)
      == "start:4000;size:ffffffffffffc000;")
  #expect(
    runMapPacket("qMemoryRegionInfo:ffffffffffffffff", regions: regions)
      == "start:ffffffffffffffff;size:1;")

  // No valid whole map means no memory-region answer at all.
  #expect(runMapPacket("qMemoryRegionInfo:1000", regions: []) == "")
  #expect(
    runMapPacket(
      "qMemoryRegionInfo:1000",
      regions: [(0x1000, 0x1000, .ram), (0x1800, 0x1000, .ram)]) == "")
  // Malformed or overflowing address input is an error, never a clamped probe.
  #expect(runMapPacket("qMemoryRegionInfo:", regions: regions) == "E01")
  #expect(runMapPacket("qMemoryRegionInfo:x", regions: regions) == "E01")
  #expect(runMapPacket("qMemoryRegionInfo:10000000000000000", regions: regions) == "E01")
  #expect(runMapPacket("qMemoryRegionInfo:1000,0", regions: regions) == "E01")
}
