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
  // Overlapping, zero-length, wrapping and descending regions are no memory
  // map: the feature is not advertised and reads receive no document.
  for broken in [
    [(0x1000, 0x1000, .ram), (0x1800, 0x1000, .ram)],
    [(0x1000, 0, .ram)],
    [(0xffff_ffff_ffff_f000, 0x2000, .ram)],
    [(0x2000, 0x1000, .ram), (0x1000, 0x1000, .ram)],
  ] as [[(start: UInt64, length: UInt64, type: DebugMemoryType)]] {
    #expect(runMapPacket("qSupported", regions: broken)?.contains("memory-map") == false)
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
