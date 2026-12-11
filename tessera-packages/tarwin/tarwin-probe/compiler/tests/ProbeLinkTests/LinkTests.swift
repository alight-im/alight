import Foundation
import ProbeAnalysis
import ProbeLink
import TarwinProbe
import Testing

private func linked(_ result: ProbeLinkResult) -> (code: [UInt8], entry: UInt64)? {
  if case .linked(let code, let entry) = result { return (code, entry) }
  return nil
}

private func refusal(_ result: ProbeLinkResult) -> ProbeLinkRefusal? {
  if case .refused(let refusal) = result { return refusal }
  return nil
}

private let architectures: [ProbeArchitecture] = [.aarch64, .x64, .rv64]

/// The compiler's objects for the fixture probes link on every architecture
/// into text the kernel's own checks accept: the entry starts with the
/// architecture's landing pad and the canonical image built around the text
/// parses back with the same entry and extent.
@Test func compiledProbesLinkIntoTextTheKernelAccepts() throws {
  for name in ["counter.swift", "filter.swift"] {
    let source = try #require(fixtureSource(name))
    for architecture in architectures {
      guard let object = compileProbeObject(source: source, architecture) else { continue }
      let result = linkProbeObject(object, architecture: architecture)
      guard let (code, entry) = linked(result) else {
        Issue.record("\(name) \(architecture): \(result)")
        continue
      }
      #expect(linkProbeObject(object, architecture: architecture) == result)
      #expect(
        probeEntryLandingPadValid(
          architecture: architecture, codeBytes: UInt64(code.count), entryOffset: entry,
          byte: { code[Int($0)] }))
      var image: [UInt64: UInt8] = [:]
      let imageBytes = emitProbeELFImage(
        architecture: architecture, codeBytes: UInt64(code.count),
        codeByte: { code[Int($0)] }, entryOffset: entry, elfFlags: 0,
        manifestBytes: ProbeManifestLayout.headerBytes, manifestByte: { _ in 0 },
        write: { offset, byte in
          image[offset] = byte
          return true
        })
      let layout = parseProbeELFImage(
        length: imageBytes, architecture: architecture, read: { image[$0] ?? 0 })
      #expect(layout?.executableBytes == UInt64(code.count))
      #expect(layout.map { $0.entry - 0x1000 } == entry)
      // Nothing the entry does not reach came along: the object's unreached
      // standard-library code is larger than the whole linked text.
      #expect(code.count < object.count)
    }
  }
}

/// A hand-written object: the entry jumps to a second function in another
/// section, which is the only other thing in the text.
private func chain(_ length: Int, unreached: Int = 0) -> ObjectBuilder {
  var builder = ObjectBuilder()
  builder.parts.append(
    .init(name: ".text.entry", bytes: ObjectBuilder.jump, relocations: [(5, 4, 1, -4)]))
  builder.names.append(.init(name: "tarwin_probe_entry", part: 0))
  for index in 1...length {
    let last = index == length
    builder.parts.append(
      .init(
        name: ".text.f\(index)",
        bytes: last ? ObjectBuilder.returning(4 | UInt32(index) << 8) : ObjectBuilder.jump,
        relocations: last ? [] : [(5, 4, index + 1, -4)]))
    builder.names.append(.init(name: "f\(index)", part: index))
  }
  for index in 0..<unreached {
    builder.parts.append(
      .init(name: ".text.dead\(index)", bytes: [UInt8](repeating: 0x90, count: 64)))
  }
  return builder
}

@Test func onlyWhatTheEntryReachesIsLinked() throws {
  let small = try #require(linked(linkProbeObject(chain(3).build(), architecture: .x64)))
  let padded = try #require(
    linked(linkProbeObject(chain(3, unreached: 50).build(), architecture: .x64)))
  #expect(small.code == padded.code)
  let longer = try #require(linked(linkProbeObject(chain(40).build(), architecture: .x64)))
  #expect(longer.code.count > small.code.count)
}

@Test func whatAProbeImageCannotHoldIsRefused() {
  // An undefined symbol that is no helper.
  var builder = chain(1)
  builder.names.append(.init(name: "memset", part: nil))
  builder.parts[0].relocations = [(5, 4, 2, -4)]
  #expect(
    refusal(linkProbeObject(builder.build(), architecture: .x64)) == .unresolved("memset"))

  // The same symbol, referenced only from code the entry does not reach.
  builder = chain(1, unreached: 1)
  builder.names.append(.init(name: "memset", part: nil))
  builder.parts[2].relocations = [(5, 4, 2, -4)]
  #expect(linked(linkProbeObject(builder.build(), architecture: .x64)) != nil)

  // Writable data, and data without file bytes.
  for (flags, type): (UInt64, UInt32) in [(3, 1), (3, 8), (0x402, 1), (0, 1)] {
    builder = chain(1)
    builder.parts.append(.init(name: ".data", bytes: [0, 0, 0, 0], flags: flags, type: type))
    builder.names.append(.init(name: "state", part: 2, info: 0x11))
    builder.parts[1].bytes = ObjectBuilder.endbr + [0x8b, 0x05, 0, 0, 0, 0, 0xc3]
    builder.parts[1].relocations = [(6, 2, 2, -4)]
    #expect(refusal(linkProbeObject(builder.build(), architecture: .x64)) == .section(".data"))
  }

  // Read-only data is carried and reached relative to the instruction.
  builder = chain(1)
  builder.parts.append(.init(name: ".rodata", bytes: [1, 2, 3, 4], flags: 2))
  builder.names.append(.init(name: "table", part: 2, info: 0x11))
  builder.parts[1].bytes = ObjectBuilder.endbr + [0x8b, 0x05, 0, 0, 0, 0, 0xc3]
  builder.parts[1].relocations = [(6, 2, 2, -4)]
  #expect(linked(linkProbeObject(builder.build(), architecture: .x64)) != nil)

  // Relocations that need the load address or a table: absolute 64-bit,
  // GOT-relative, absolute 32-bit.
  for kind: UInt32 in [1, 9, 10, 11, 41, 42] {
    builder = chain(2)
    builder.parts[0].relocations = [(5, kind, 1, -4)]
    #expect(
      refusal(linkProbeObject(builder.build(), architecture: .x64))
        == .relocation(section: ".text.entry", kind: kind))
  }

  // A relocation whose place is not inside its section.
  builder = chain(2)
  builder.parts[0].relocations = [(7, 4, 1, -4)]
  #expect(
    refusal(linkProbeObject(builder.build(), architecture: .x64))
      == .reach(section: ".text.entry", offset: 7))

  // No entry, a local entry, an entry that is data.
  builder = chain(1)
  builder.names[0].name = "other"
  #expect(refusal(linkProbeObject(builder.build(), architecture: .x64)) == .entryMissing)
  builder = chain(1)
  builder.names[0].info = 0x02
  #expect(refusal(linkProbeObject(builder.build(), architecture: .x64)) == .entryMissing)
  builder = chain(1)
  builder.parts[0].flags = 2
  #expect(refusal(linkProbeObject(builder.build(), architecture: .x64)) == .entryMissing)

  // An object for another machine, and one that is not an object.
  let object = chain(1).build()
  #expect(refusal(linkProbeObject(object, architecture: .aarch64)) == .malformed)
  #expect(refusal(linkProbeObject([], architecture: .x64)) == .malformed)

  // More text than a probe may have.
  builder = chain(1)
  builder.parts[1].bytes += [UInt8](repeating: 0x90, count: Int(ProbeLinkLayout.maximumBytes))
  #expect(refusal(linkProbeObject(builder.build(), architecture: .x64)) == .tooLarge)
}


@Test func theWideRingHelperResolvesToItsOwnVectorStub() throws {
  var builder = chain(1)
  builder.names.append(.init(name: "tarwin_probe_ring_emit_wide", part: nil))
  builder.parts[0].relocations = [(5, 4, 2, -4)]
  let linked = try #require(linked(linkProbeObject(builder.build(), architecture: .x64)))
  // The entry section is the first section of the text, directly after the
  // linked header: its jump's displacement field is at headerBytes + 5 and
  // the x64 program counter of that jump is headerBytes + 9. The target must
  // be the eighth helper stub rather than the narrow ring helper's earlier
  // stub, a backward displacement the comparison reads as signed.
  let field = Int(ProbeLinkLayout.headerBytes) + 5
  let raw = UInt32(linked.code[field]) | UInt32(linked.code[field + 1]) << 8
    | UInt32(linked.code[field + 2]) << 16 | UInt32(linked.code[field + 3]) << 24
  let displacement = Int64(Int32(bitPattern: raw))
  #expect(
    displacement + Int64(ProbeLinkLayout.headerBytes) + 9
      == Int64(ProbeLinkLayout.stubOffset(.ringEmitWide)))
  #expect(ProbeLinkLayout.stubOffset(.ringEmitWide) != ProbeLinkLayout.stubOffset(.ringEmit))
}

/// The linker reads objects from whoever asked for a compile: any damage to
/// one ends in a result, never in a trap or a read outside the object.
@Test func damagedObjectsEndInAResult() throws {
  var objects = [chain(4, unreached: 2).build()]
  if let source = fixtureSource("counter.swift") {
    for architecture in architectures {
      if let object = compileProbeObject(source: source, architecture) { objects.append(object) }
    }
  }
  var state: UInt64 = 0x9e37_79b9_7f4a_7c15
  func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
  for (index, object) in objects.enumerated() {
    let architecture: ProbeArchitecture = index == 0 ? .x64 : architectures[index - 1]
    var length = 0
    while length < object.count {
      _ = linkProbeObject(Array(object[..<length]), architecture: architecture)
      length += max(1, object.count / 300)
    }
    for _ in 0..<1500 {
      var damaged = object
      for _ in 0..<(1 + next() % 3) {
        let at = Int(next() % UInt64(damaged.count))
        damaged[at] = next() % 4 == 0 ? UInt8(next() & 255) : damaged[at] ^ (1 << UInt8(next() % 8))
      }
      switch linkProbeObject(damaged, architecture: architecture) {
      case .linked(let code, let entry):
        #expect(UInt64(code.count) <= ProbeLinkLayout.maximumBytes + 16 && entry == 0)
      case .refused: break
      }
    }
  }
}

// MARK: Running linked probes

private func load(_ name: String) throws -> LoadedProbe? {
  let source = try #require(fixtureSource(name))
  guard let object = compileProbeObject(source: source, .x64),
    let (code, entry) = linked(linkProbeObject(object, architecture: .x64))
  else { return nil }
  return LoadedProbe(code: code, entryOffset: entry)
}

/// What `Fixtures/counter.swift` does, written against plain collections.
private struct CounterModel {
  var hits = [UInt64](repeating: 0, count: 64)
  var totals: [UInt64: UInt64] = [:]
  var events: [(UInt64, UInt64)] = []

  mutating func hit(_ lanes: [UInt64]) {
    let key = lanes[0]
    var sum: UInt64 = 0
    for lane in 0..<Int(min(lanes[1], 3)) { sum &+= lanes[2 + lane] }
    for slot in 0..<200 { hits[slot % 64] &+= sum }
    hits[Int(key % 64)] &+= 1
    if key % 64 < 10 { totals[key] = (totals[key] ?? 0) &+ sum }
    if sum > 100 { events.append((key, sum)) }
  }
}

/// A hand-written chain runs: the veneer, the jumps between sections and
/// the final function's verdict word.
@Test func aLinkedChainRunsToItsVerdict() throws {
  let (code, entry) = try #require(linked(linkProbeObject(chain(5).build(), architecture: .x64)))
  guard let probe = LoadedProbe(code: code, entryOffset: entry) else { return }
  let word = HostMaps().hit(probe, hook: .packet, lanes: [0])
  #expect(word == ProbeNativeVerdict.encode(.mark(5)))
}

/// The compiled tracing probe, linked and entered the way the kernel enters
/// it, leaves in real maps exactly what its source says.
@Test func aCompiledTracingProbeUpdatesItsMaps() throws {
  guard let probe = try load("counter.swift") else { return }
  let maps = HostMaps()
  var model = CounterModel()
  var state: UInt64 = 42
  for round in 0..<400 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    let lanes: [UInt64] = [
      (state >> 33) % 97, UInt64(round % 5), state >> 60, (state >> 20) & 0xff, 7, 1 << 40, 0, 0,
    ]
    model.hit(lanes)
    let word = maps.hit(probe, hook: .tracepoint, lanes: lanes)
    #expect(word == ProbeNativeVerdict.encode(.none))
  }
  for slot in 0..<64 { #expect(maps.word(maps.elementBytes, slot) == model.hits[slot]) }
  #expect(maps.head.pointee.load(ordering: .relaxed) == UInt64(model.events.count))
  for (index, event) in model.events.enumerated() {
    #expect(maps.word(maps.ringBytes, index * 2) == event.0)
    #expect(maps.word(maps.ringBytes, index * 2 + 1) == event.1)
  }
  hostHit.lock()
  var frame = maps.frame(hook: .tracepoint)
  for (key, total) in model.totals { #expect(frame.hashLookup(2, key, UInt64.max) == total) }
  #expect(frame.hashLookup(2, 1 << 50, 77) == 77)
  let lookupsFaulted = frame.faulted
  #expect(!lookupsFaulted)
  hostHit.unlock()
}

/// The compiled packet filter reads the packet through the helper and gives
/// the verdict its source gives for each packet.
@Test func aCompiledFilterJudgesPackets() throws {
  guard let probe = try load("filter.swift") else { return }
  let maps = HostMaps()
  func packet(version: UInt8, proto: UInt8, port: UInt16, length: Int = 40) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: length)
    if length > 0 { bytes[0] = version << 4 | 5 }
    if length > 9 { bytes[9] = proto }
    if length > 23 {
      bytes[22] = UInt8(port >> 8)
      bytes[23] = UInt8(port & 255)
    }
    return bytes
  }
  func verdict(_ bytes: [UInt8], mark: UInt64 = 0) -> UInt64? {
    maps.hit(probe, hook: .packet, lanes: [0, mark, 0, 0], packet: bytes)
  }
  #expect(verdict(packet(version: 6, proto: 17, port: 443)) == ProbeNativeVerdict.encode(.pass))
  #expect(verdict(packet(version: 4, proto: 17, port: 443)) == ProbeNativeVerdict.encode(.drop))
  #expect(verdict(packet(version: 4, proto: 6, port: 443), mark: 0x12_3456) == ProbeNativeVerdict.encode(.mark(0x3456)))
  #expect(verdict(packet(version: 4, proto: 6, port: 80)) == ProbeNativeVerdict.encode(.pass))
  // A packet too short for the port reads as zero there.
  #expect(verdict(packet(version: 4, proto: 6, port: 443, length: 23)) == ProbeNativeVerdict.encode(.pass))
  #expect(verdict([]) == ProbeNativeVerdict.encode(.pass))
}

/// A probe whose helper is asked for what its attachment does not have
/// fails the hit: the filter's packet reads at a tracing hook, the tracing
/// probe's maps at an attachment with none, and either with no hit running.
@Test func aHitWhoseHelpersFaultFails() throws {
  guard let filter = try load("filter.swift"), let counter = try load("counter.swift") else {
    return
  }
  let maps = HostMaps()
  let lanes: [UInt64] = [3, 2, 500, 9, 0, 0, 0, 0]
  #expect(ProbeNativeVerdict.decode(maps.hit(filter, hook: .tracepoint, lanes: lanes)) == nil)
  // The tracing probe at a packet hook: every map helper refuses.
  #expect(ProbeNativeVerdict.decode(maps.hit(counter, hook: .packet, lanes: lanes)) == nil)
  for slot in 0..<64 { #expect(maps.word(maps.elementBytes, slot) == 0) }
  #expect(maps.head.pointee.load(ordering: .relaxed) == 0)

  // No maps bound.
  hostHit.lock()
  let frames = hostFrameTable()
  var bare = ProbeHelperFrame(
    hook: .tracepoint, cpu: 0, maps: UnsafeBufferPointer(start: nil, count: 0))!
  let word = lanes.withUnsafeBufferPointer { lanes in
    frames.pointee.run(&bare) { counter.entry(lanes.baseAddress!) }
  }
  let bareFaulted = bare.faulted
  #expect(ProbeNativeVerdict.decode(word) == nil && bareFaulted)

  // No hit running: the helpers change nothing.
  hostFramesHidden = true
  _ = lanes.withUnsafeBufferPointer { counter.entry($0.baseAddress!) }
  hostFramesHidden = false
  hostHit.unlock()
  for slot in 0..<64 { #expect(maps.word(maps.elementBytes, slot) == 0) }

  // And the same probe with its maps works.
  #expect(maps.hit(counter, hook: .tracepoint, lanes: lanes) == ProbeNativeVerdict.encode(.none))
  #expect(maps.word(maps.elementBytes, 3) != 0)
}
