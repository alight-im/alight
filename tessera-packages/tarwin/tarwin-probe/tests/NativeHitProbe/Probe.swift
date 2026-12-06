import Synchronization
import TarwinProbe
import TarwinProbeEntries

// The native hit probe: this file is the kernel around the probe package on
// a bare machine. It maps images the way an architecture port does (the
// helper vector page directly below the text), reports the current frame to
// the helper entries, enters each image through the entry trampoline, and
// answers the machine's real traps with `probeTrapResume` (§27.2 rule 4,
// PR-039, PR-041, PR-042, PR-045).
//
// Images 0 and 1 are the fixture probes compiled, verified and linked by
// `tarwin-probe-build` for this ISA; the rest are hand-written text from
// the boot assembly doing what no verified probe does.

@_extern(c, "harness_arena") func harnessArena() -> UnsafeMutableRawPointer
@_extern(c, "harness_arena_bytes") func harnessArenaBytes() -> UInt
@_extern(c, "harness_image")
func harnessImage(_ index: UInt, _ bytes: UnsafeMutablePointer<UInt>) -> UnsafeRawPointer?
@_extern(c, "harness_write") func harnessWrite(_ text: UnsafePointer<UInt8>)
@_extern(c, "harness_sync_text") func harnessSyncText(_ start: UnsafeMutableRawPointer, _ bytes: UInt)
@_extern(c, "harness_foreign_trap") func harnessForeignTrap() -> UInt64
@_extern(c, "harness_shadow_stack") func harnessShadowStack() -> UInt64
@_extern(c, "harness_ssp") func harnessSsp() -> UInt64

nonisolated(unsafe) var arenaUsed: UInt = 0
nonisolated(unsafe) var failures: UInt64 = 0
nonisolated(unsafe) var frames: UnsafeMutablePointer<ProbeHelperFrames>? = nil
nonisolated(unsafe) var extents: UnsafeMutablePointer<ProbeImageExtents>? = nil
nonisolated(unsafe) var traps: UInt64 = 0
nonisolated(unsafe) var foreignTraps: UInt64 = 0
/// Set around kernel code that is meant to trap; any other trap that is no
/// probe's stops the run.
nonisolated(unsafe) var foreignTrapExpected = false
nonisolated(unsafe) var bindings = UnsafeBufferPointer<ProbeMapBinding>(start: nil, count: 0)
nonisolated(unsafe) var innerImage: UInt64 = 0
nonisolated(unsafe) var innerWord: UInt64 = 0
nonisolated(unsafe) var innerFaulted = false
/// Whether this machine enters hits with a live shadow stack. False both
/// where the extension is absent and on the ISAs this harness does not
/// activate it, in which case the hits run exactly as before.
nonisolated(unsafe) var shadowLive = false
nonisolated(unsafe) var initialSsp: UInt64 = 0

func carve(_ bytes: UInt, alignment: UInt = 16) -> UnsafeMutableRawBufferPointer {
  let start = (arenaUsed + alignment - 1) / alignment * alignment
  if start + bytes > harnessArenaBytes() {
    fail("arena exhausted")
    while true {}
  }
  arenaUsed = start + bytes
  return UnsafeMutableRawBufferPointer(start: harnessArena() + Int(start), count: Int(bytes))
}

func fail(_ what: StaticString) {
  failures += 1
  let prefix: StaticString = "FAIL "
  let end: StaticString = "\n"
  harnessWrite(prefix.utf8Start)
  harnessWrite(what.utf8Start)
  harnessWrite(end.utf8Start)
}

func check(_ holds: Bool, _ what: StaticString) {
  if !holds { fail(what) }
}

@_cdecl("tarwin_probe_current_frame")
func currentFrame() -> UnsafeMutableRawPointer? {
  guard let frames, let frame = frames.pointee.current(cpu: 0) else { return nil }
  return UnsafeMutableRawPointer(frame)
}

/// The architecture port's part of a kernel-mode trap.
@_cdecl("harness_trap")
func harnessTrap(_ programCounter: UInt64, _ resume: UnsafeMutablePointer<UInt64>) -> UInt64 {
  guard let frames, let extents else { return 2 }
  traps += 1
  if let answer = probeTrapResume(
    programCounter: programCounter, cpu: 0, extents: extents.pointee, frames: frames.pointee)
  {
    resume[0] = answer.programCounter
    resume[1] = answer.argument
    return 1
  }
  guard foreignTrapExpected else { return 2 }
  foreignTraps += 1
  return 0
}

/// Map image `index`: vector page, then text. Gives the text's address.
func load(_ index: UInt) -> (text: UInt64, bytes: UInt64) {
  var bytes: UInt = 0
  guard let source = harnessImage(index, &bytes), bytes != 0 else {
    fail("no image")
    return (0, 0)
  }
  let page = UInt(ProbeHelperVector.pageBytes)
  let mapped = carve(page + (bytes + page - 1) / page * page, alignment: page)
  let vector = UnsafeMutableRawBufferPointer(rebasing: mapped[0..<Int(page)])
  check(ProbeHelperVector.fill(vector, stackGuard: 0x5441_5257_494e_0000, stackFailure: 0x7000, entry: probeHelperEntryAddress), "vector fill")
  let text = mapped.baseAddress! + Int(page)
  text.copyMemory(from: source, byteCount: Int(bytes))
  harnessSyncText(text, bytes)
  return (UInt64(UInt(bitPattern: text)), UInt64(bytes))
}

/// One hit of the image at `text`.
func hit(
  _ text: UInt64, hook: ProbeHook, context: UnsafeRawPointer?, maps: Bool = true,
  packet: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0)
) -> (word: UInt64, faulted: Bool) {
  guard let frames,
    var frame = ProbeHelperFrame(
      hook: hook, cpu: 0,
      maps: maps ? bindings : UnsafeBufferPointer(start: nil, count: 0), packet: packet)
  else { return (0, true) }
  let word = frames.pointee.run(&frame, entry: text, context: context, shadowStack: shadowLive)
  return (word, frame.faulted)
}

/// What an interrupt arriving inside a hit does: another hit on the CPU.
@_cdecl("harness_nested_hit")
func nestedHit() {
  let result = hit(innerImage, hook: .tracepoint, context: nil)
  innerWord = result.word
  innerFaulted = result.faulted
}

func word(_ bytes: UnsafeMutableRawBufferPointer, _ index: Int) -> UInt64 {
  bytes.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self)
}

@_cdecl("probe_main")
func probeMain() -> UInt64 {
  shadowLive = harnessShadowStack() != 0
  let shadowMark: StaticString =
    shadowLive ? "NATIVE-HIT-SHADOW-LIVE\n" : "NATIVE-HIT-SHADOW-ABSENT\n"
  if shadowLive { initialSsp = harnessSsp() }
  harnessWrite(shadowMark.utf8Start)
  // The kernel's fixed storage: one CPU's frame slot, the image extents and
  // the fixture probes' maps (an array of 64 words, a ring of two-word
  // records, a hash table).
  let frameTable = carve(UInt(MemoryLayout<ProbeHelperFrames>.size)).baseAddress!
    .bindMemory(to: ProbeHelperFrames.self, capacity: 1)
  let extentTable = carve(UInt(MemoryLayout<ProbeImageExtents>.size)).baseAddress!
    .bindMemory(to: ProbeImageExtents.self, capacity: 1)
  guard let slots = ProbeHelperFrames.storageBytes(cpus: 1),
    let table = ProbeHelperFrames(storage: carve(UInt(slots)), cpus: 1),
    let extentBytes = ProbeImageExtents.storageBytes(capacity: 16),
    let recorded = ProbeImageExtents(storage: carve(UInt(extentBytes)))
  else { return 1 }
  frameTable.initialize(to: table)
  extentTable.initialize(to: recorded)
  frames = frameTable
  extents = extentTable

  let elementBytes = carve(64 * 8)
  let ringBytes = carve(1024 * 16)
  let hashBytes = carve(UInt(1024 * ProbeHashMap.entryBytes))
  let elements = carve(UInt(MemoryLayout<ProbeElementMap>.size)).baseAddress!
    .bindMemory(to: ProbeElementMap.self, capacity: 1)
  let ring = carve(UInt(MemoryLayout<ProbeRingMap>.size)).baseAddress!
    .bindMemory(to: ProbeRingMap.self, capacity: 1)
  let hash = carve(UInt(MemoryLayout<ProbeHashMap>.size)).baseAddress!
    .bindMemory(to: ProbeHashMap.self, capacity: 1)
  let locks = carve(UInt(3 * MemoryLayout<ProbeMapLock>.stride)).baseAddress!
    .bindMemory(to: ProbeMapLock.self, capacity: 3)
  let head = carve(16).baseAddress!.bindMemory(to: Atomic<UInt64>.self, capacity: 1)
  let tail = carve(16).baseAddress!.bindMemory(to: Atomic<UInt64>.self, capacity: 1)
  let bound = carve(UInt(3 * MemoryLayout<ProbeMapBinding>.stride)).baseAddress!
    .bindMemory(to: ProbeMapBinding.self, capacity: 3)
  guard
    let elementMap = ProbeElementMap(
      shape: ProbeMapShape(kind: .arrayMap, capacity: 64, elementSize: 8), cpus: 1,
      byteQuota: 64 * 8, slots: elementBytes),
    let ringMap = ProbeRingMap(
      shape: ProbeMapShape(kind: .ring, capacity: 1024, elementSize: 16),
      byteQuota: 1024 * 16, slots: ringBytes),
    let hashMap = ProbeHashMap(
      capacity: 1024, byteQuota: 1024 * ProbeHashMap.entryBytes, slots: hashBytes)
  else { return 2 }
  elements.initialize(to: elementMap)
  ring.initialize(to: ringMap)
  hash.initialize(to: hashMap)
  var index = 0
  while index < 3 {
    (locks + index).initialize(to: ProbeMapLock())
    index += 1
  }
  head.initialize(to: Atomic(0))
  tail.initialize(to: Atomic(0))
  bound.initialize(to: ProbeMapBinding(map: .elements(elements), lock: UnsafePointer(locks)))
  (bound + 1).initialize(
    to: ProbeMapBinding(
      map: .ring(ring, head: UnsafePointer(head), tail: UnsafePointer(tail)),
      lock: UnsafePointer(locks + 1)))
  (bound + 2).initialize(
    to: ProbeMapBinding(
      map: .hash(hash, key: (0x0123_4567_89ab_cdef, 0xfedc_ba98_7654_3210)),
      lock: UnsafePointer(locks + 2)))
  bindings = UnsafeBufferPointer(start: bound, count: 3)

  // Every image mapped and its text recorded for the trap handler.
  let counter = load(0)
  let filter = load(1)
  let returns = load(2)
  let trapping = load(3)
  let storing = load(4)
  let calling = load(5)
  let callingThenTrapping = load(6)
  let stray = load(7)
  var image: UInt64 = 0
  func record(_ text: (text: UInt64, bytes: UInt64)) {
    image += 1
    check(
      extentTable.pointee.insert(image: image, base: text.text, bytes: text.bytes),
      "extent recorded")
  }
  record(counter)
  record(filter)
  record(returns)
  record(trapping)
  record(storing)
  record(calling)
  record(callingThenTrapping)

  // 1. The compiled tracing probe leaves in real maps what its source says.
  //    The model: `Fixtures/counter.swift` restated.
  let lanes = carve(8 * 8).baseAddress!.bindMemory(to: UInt64.self, capacity: 8)
  let modelHits = carve(64 * 8).baseAddress!.bindMemory(to: UInt64.self, capacity: 64)
  let modelTotals = carve(128 * 8).baseAddress!.bindMemory(to: UInt64.self, capacity: 128)
  let modelSeen = carve(128 * 8).baseAddress!.bindMemory(to: UInt64.self, capacity: 128)
  let modelEvents = carve(2 * 400 * 8).baseAddress!.bindMemory(to: UInt64.self, capacity: 800)
  var events = 0
  var state: UInt64 = 42
  var round: UInt64 = 0
  while round < 400 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    lanes[0] = (state >> 33) % 97
    lanes[1] = round % 5
    lanes[2] = state >> 60
    lanes[3] = (state >> 20) & 0xff
    lanes[4] = 7
    lanes[5] = 1 << 40
    lanes[6] = 0
    lanes[7] = 0
    let key = lanes[0]
    var sum: UInt64 = 0
    var lane = 0
    while lane < Int(min(lanes[1], 3)) {
      sum &+= lanes[2 + lane]
      lane += 1
    }
    var slot = 0
    while slot < 200 {
      modelHits[slot % 64] &+= sum
      slot += 1
    }
    modelHits[Int(key % 64)] &+= 1
    if key % 64 < 10 {
      modelTotals[Int(key)] &+= sum
      modelSeen[Int(key)] = 1
    }
    if sum > 100 {
      modelEvents[events * 2] = key
      modelEvents[events * 2 + 1] = sum
      events += 1
    }
    let result = hit(counter.text, hook: .tracepoint, context: UnsafeRawPointer(lanes))
    check(
      result.word == ProbeNativeVerdict.encode(.none) && !result.faulted, "tracing probe verdict")
    round += 1
  }
  var slot = 0
  while slot < 64 {
    check(word(elementBytes, slot) == modelHits[slot], "tracing probe array map")
    slot += 1
  }
  check(head.pointee.load(ordering: .relaxed) == UInt64(events), "tracing probe ring count")
  check(events > 0, "the run emitted events")
  var event = 0
  while event < events * 2 {
    check(word(ringBytes, event) == modelEvents[event], "tracing probe ring record")
    event += 1
  }
  if var lookups = ProbeHelperFrame(hook: .tracepoint, cpu: 0, maps: bindings) {
    var key: UInt64 = 0
    while key < 128 {
      let expected = modelSeen[Int(key)] != 0 ? modelTotals[Int(key)] : UInt64.max
      check(lookups.hashLookup(2, key, UInt64.max) == expected, "tracing probe hash map")
      key += 1
    }
    check(!lookups.faulted, "lookups")
  }

  // 2. The compiled packet filter reads the packet through its helper.
  let packet = carve(40)
  func verdict(version: UInt8, proto: UInt8, port: UInt16, length: Int, mark: UInt64) -> UInt64 {
    var byte = 0
    while byte < 40 {
      packet[byte] = 0
      byte += 1
    }
    packet[0] = version << 4 | 5
    packet[9] = proto
    packet[22] = UInt8(port >> 8)
    packet[23] = UInt8(port & 255)
    lanes[0] = 0
    lanes[1] = mark
    let result = hit(
      filter.text, hook: .packet, context: UnsafeRawPointer(lanes),
      packet: UnsafeRawBufferPointer(rebasing: packet[0..<length]))
    return result.faulted ? ProbeNativeVerdict.failed : result.word
  }
  check(
    verdict(version: 6, proto: 17, port: 443, length: 40, mark: 0)
      == ProbeNativeVerdict.encode(.pass), "filter passes another version")
  check(
    verdict(version: 4, proto: 17, port: 443, length: 40, mark: 0)
      == ProbeNativeVerdict.encode(.drop), "filter drops the protocol")
  check(
    verdict(version: 4, proto: 6, port: 443, length: 40, mark: 0x12_3456)
      == ProbeNativeVerdict.encode(.mark(0x3456)), "filter marks the port")
  check(
    verdict(version: 4, proto: 6, port: 80, length: 40, mark: 0)
      == ProbeNativeVerdict.encode(.pass), "filter passes another port")
  check(
    verdict(version: 4, proto: 6, port: 443, length: 23, mark: 0)
      == ProbeNativeVerdict.encode(.pass), "filter reads past the packet as zero")

  // 3. A helper asked for what the attachment lacks fails the hit.
  var refused = hit(filter.text, hook: .tracepoint, context: UnsafeRawPointer(lanes))
  check(refused.word == ProbeNativeVerdict.failed && refused.faulted, "packet read off a packet hook")
  lanes[0] = 3
  lanes[1] = 2
  lanes[2] = 500
  refused = hit(counter.text, hook: .tracepoint, context: UnsafeRawPointer(lanes), maps: false)
  check(refused.word == ProbeNativeVerdict.failed && refused.faulted, "maps not bound")

  // 4. A trap inside an image ends that hit as failed and nothing else: the
  //    caller's registers and stack come back, hit after hit.
  check(traps == 0, "no trap so far")
  var sum: UInt64 = 0
  var expected: UInt64 = 0
  var failed: UInt64 = 0
  round = 0
  while round < 900 {
    let kind = round % 3
    let text = kind == 0 ? returns.text : kind == 1 ? trapping.text : storing.text
    let result = hit(text, hook: .tracepoint, context: nil)
    if kind == 0 {
      check(result.word == 7 && !result.faulted, "a returning image's word")
    } else {
      check(result.word == ProbeNativeVerdict.failed && result.faulted, "a trapped hit fails")
      failed += 1
    }
    sum &+= result.word &* (round &+ 1)
    expected &+= (kind == 0 ? 7 : ProbeNativeVerdict.failed) &* (round &+ 1)
    round += 1
  }
  check(sum == expected, "the caller's state across trapped hits")
  check(traps == failed && foreignTraps == 0, "one trap a failed hit")
  check(currentFrame() == nil, "no frame left current")

  // 5. A trap unwinds only the hit that trapped.
  let callback: @convention(c) () -> Void = nestedHit
  lanes[0] = UInt64(UInt(bitPattern: unsafeBitCast(callback, to: UnsafeRawPointer.self)))
  lanes[1] = 21
  innerImage = trapping.text
  var outer = hit(calling.text, hook: .tracepoint, context: UnsafeRawPointer(lanes))
  check(outer.word == 21 && !outer.faulted, "the interrupted hit finishes")
  check(innerWord == ProbeNativeVerdict.failed && innerFaulted, "the interrupting hit fails")
  innerImage = returns.text
  outer = hit(callingThenTrapping.text, hook: .tracepoint, context: UnsafeRawPointer(lanes))
  check(outer.word == ProbeNativeVerdict.failed && outer.faulted, "the interrupted hit fails")
  check(innerWord == 7 && !innerFaulted, "the interrupting hit finishes")
  innerImage = trapping.text
  outer = hit(callingThenTrapping.text, hook: .tracepoint, context: UnsafeRawPointer(lanes))
  check(outer.word == ProbeNativeVerdict.failed && outer.faulted, "both fail: outer")
  check(innerWord == ProbeNativeVerdict.failed && innerFaulted, "both fail: inner")
  check(traps == failed + 4 && foreignTraps == 0, "nested traps")
  check(currentFrame() == nil, "no frame left current after nesting")

  // 6. A trap outside every image is not a probe's, with or without a hit
  //    running; a hit current at the time is neither unwound nor failed.
  foreignTrapExpected = true
  check(harnessForeignTrap() == 9 && foreignTraps == 1, "a kernel trap with no hit")
  if var frame = ProbeHelperFrame(hook: .tracepoint, cpu: 0, maps: bindings) {
    let inside = frameTable.pointee.run(&frame) { harnessForeignTrap() }
    check(inside == 9 && !frame.faulted && foreignTraps == 2, "a kernel trap inside a hit")
  }
  // The same text as an image: recorded, its trap fails the hit; once its
  // extent is removed, the trap is the kernel's again.
  check(
    extentTable.pointee.insert(image: 9, base: stray.text, bytes: stray.bytes), "stray recorded")
  var strayed = hit(stray.text, hook: .tracepoint, context: nil)
  check(
    strayed.word == ProbeNativeVerdict.failed && strayed.faulted && foreignTraps == 2,
    "a recorded image's trap")
  check(extentTable.pointee.remove(image: 9, base: stray.text), "stray removed")
  strayed = hit(stray.text, hook: .tracepoint, context: nil)
  check(strayed.word == 9 && !strayed.faulted && foreignTraps == 3, "a removed image's trap")
  foreignTrapExpected = false

  // 7. After all of it the compiled probe still runs to its verdict.
  lanes[0] = 5
  lanes[1] = 0
  let before = word(elementBytes, 5)
  let after = hit(counter.text, hook: .tracepoint, context: UnsafeRawPointer(lanes))
  check(after.word == ProbeNativeVerdict.encode(.none) && !after.faulted, "a hit after the traps")
  check(word(elementBytes, 5) == before &+ 1, "its map store")

  // 8. With a live shadow stack every hit, trapped or not, left the hart's
  //    shadow pointer exactly where the run found it: no hit may leak or
  //    consume a shadow word across the entry trampoline.
  if shadowLive {
    check(harnessSsp() == initialSsp, "shadow stack balanced across the run")
  }
  return failures
}
