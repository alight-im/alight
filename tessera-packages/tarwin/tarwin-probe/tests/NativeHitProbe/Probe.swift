import Synchronization
import TarwinProbe
import TarwinProbeEntries
import TarwinProbeVerified

// The native hit probe: this file is the kernel around the probe package on
// a bare machine. It maps images the way an architecture port does (the
// helper vector page directly below the text), enters every image through
// the production `ProbeDispatcher`, reports that dispatcher's current frame
// to the helper entries, and answers the machine's real traps through the
// same dispatcher-owned recovery contract a kernel architecture port uses
// (§27.2 rule 4, PR-039, PR-041, PR-045, PR-046).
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
@_extern(c, "harness_probe_wire")
func harnessProbeWire(_ index: UInt, _ bytes: UnsafeMutablePointer<UInt>) -> UnsafeRawPointer?
@_extern(c, "harness_ed25519_public_key")
func harnessEd25519PublicKey(_ bytes: UnsafeMutablePointer<UInt>) -> UnsafeRawPointer?
@_extern(c, "harness_mldsa65_public_key")
func harnessMLDSA65PublicKey(_ bytes: UnsafeMutablePointer<UInt>) -> UnsafeRawPointer?

/// The bare machine's immutable probe trust evidence. The public-key halves
/// are compiled into the harness beside the signed wires; no private key or
/// closure-backed host representation exists in the Embedded kernel image.
struct HarnessProbeTrust: ProbeVerificationTrust {
  func probeEd25519PublicKey() -> UnsafeRawBufferPointer {
    var bytes: UInt = 0
    return UnsafeRawBufferPointer(start: harnessEd25519PublicKey(&bytes), count: Int(bytes))
  }
  func probeMLDSA65PublicKey() -> UnsafeRawBufferPointer {
    var bytes: UInt = 0
    return UnsafeRawBufferPointer(start: harnessMLDSA65PublicKey(&bytes), count: Int(bytes))
  }
  func probeDeviceKeyIsLocal() -> Bool { true }
  func probeDeviceKeyRevoked() -> Bool { false }
  func probeImageRevoked(_ identifier: ProbeBuildIdentifier) -> Bool { false }
  func probeAdmissionTrain() -> ProbeTrainVersion? {
    ProbeTrainVersion(year: 26, month: 1, week: 1)
  }
  func probeAdmissionFacts(image identifier: ProbeBuildIdentifier) -> ProbeAdmissionFacts? {
    guard let train = probeAdmissionTrain() else { return nil }
    return ProbeAdmissionFacts(train: train, deviceKeyRevoked: false, imageRevoked: false)
  }
}

typealias HarnessProbeVerifier = ProbeSignatureVerifier<HarnessProbeTrust>

func harnessProbeArchitecture() -> ProbeArchitecture {
  #if arch(arm64)
    return .aarch64
  #elseif arch(x86_64)
    return .x64
  #else
    return .rv64
  #endif
}

nonisolated(unsafe) var verifier: UnsafeMutablePointer<HarnessProbeVerifier>? = nil
nonisolated(unsafe) var arenaUsed: UInt = 0
nonisolated(unsafe) var failures: UInt64 = 0
nonisolated(unsafe) var dispatcher: UnsafeMutablePointer<ProbeDispatcher>? = nil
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
  guard let dispatcher else { return nil }
  return dispatcher.pointee.currentFrame(cpu: 0)
}

/// The harness architecture's mutable kernel trap frame. The boot assembly
/// exposes the resume program-counter and first-argument slots exactly as an
/// architecture port exposes its exception frame; this type owns only the
/// register mutation, while probe policy stays in the production dispatcher.
struct HarnessTrapFrame: ProbeTrapFrameRepair {
  let resume: UnsafeMutablePointer<UInt64>

  mutating func applyProbeTrapRecovery(_ recovery: ProbeTrapResume) -> Bool {
    resume[0] = recovery.programCounter
    resume[1] = recovery.argument
    return true
  }
}

/// The architecture port's part of a kernel-mode trap.
@_cdecl("harness_trap")
func harnessTrap(_ programCounter: UInt64, _ resume: UnsafeMutablePointer<UInt64>) -> UInt64 {
  guard let dispatcher else { return 2 }
  traps += 1
  var frame = HarnessTrapFrame(resume: resume)
  switch applyProbeTrapRecovery(
    dispatcher.pointee.trapResume(programCounter: programCounter, cpu: 0), to: &frame)
  {
  case .recovered: return 1
  case .repairRefused: return 2
  case .notProbe: break
  }
  guard foreignTrapExpected else { return 2 }
  foreignTraps += 1
  return 0
}

/// Install the boot-pinned production signature verifier in arena storage.
func installVerifier() -> Bool {
  guard let layout = ProbeVerificationStorageLayout<HarnessProbeTrust>(maximumImageBytes: 65_536)
  else { return false }
  let backing = carve(UInt(layout.totalBytes), alignment: 16)
  let objectBytes = UInt(MemoryLayout<HarnessProbeVerifier>.size)
  let objectAlignment = UInt(MemoryLayout<HarnessProbeVerifier>.alignment)
  let object = carve(objectBytes, alignment: objectAlignment).baseAddress!
    .bindMemory(to: HarnessProbeVerifier.self, capacity: 1)
  guard layout.install(storage: backing, verifierAt: object, trust: HarnessProbeTrust()) != nil
  else { return false }
  verifier = object
  return true
}

/// Map a hand-written image: vector page, then text. `entry` is the text base
/// because these images have no canonical container or separate entry offset.
func load(_ index: UInt) -> (text: UInt64, bytes: UInt64, entry: UInt64) {
  var bytes: UInt = 0
  guard let source = harnessImage(index, &bytes), bytes != 0 else {
    fail("no image")
    return (0, 0, 0)
  }
  let page = UInt(ProbeHelperVector.pageBytes)
  let mapped = carve(page + (bytes + page - 1) / page * page, alignment: page)
  let vector = UnsafeMutableRawBufferPointer(rebasing: mapped[0..<Int(page)])
  check(ProbeHelperVector.fill(vector, stackGuard: 0x5441_5257_494e_0000, stackFailure: 0x7000, entry: probeHelperEntryAddress), "vector fill")
  let text = mapped.baseAddress! + Int(page)
  text.copyMemory(from: source, byteCount: Int(bytes))
  harnessSyncText(text, bytes)
  let base = UInt64(UInt(bitPattern: text))
  return (base, UInt64(bytes), base)
}

/// Authenticate and map one compiler-signed Probe.attach wire exactly as the
/// production kernel lays it out: the complete wire is copied once, admission
/// authenticates and parses that immutable copy, and only then does the helper
/// vector overwrite the now-unneeded first metadata page directly below text.
func loadSigned(_ index: UInt) -> (text: UInt64, bytes: UInt64, entry: UInt64) {
  var byteCount: UInt = 0
  guard let source = harnessProbeWire(index, &byteCount), byteCount != 0,
    let verifier
  else {
    fail("no signed image")
    return (0, 0, 0)
  }
  let page = UInt(ProbeHelperVector.pageBytes)
  let mapped = carve((byteCount + page - 1) / page * page, alignment: page)
  mapped.baseAddress!.copyMemory(from: source, byteCount: Int(byteCount))
  let wire = UnsafeRawBufferPointer(start: mapped.baseAddress, count: Int(byteCount))
  let architecture = harnessProbeArchitecture()
  let admitted = admitVerifiedProbeAttachWire(
    wire, verifier: verifier.pointee, architecture: architecture,
    hardening: ProbeHardeningPolicy.minimumWord(for: architecture),
    train: ProbeTrainVersion(year: 26, month: 1, week: 1))
  guard case .admitted(let image) = admitted else {
    fail("signed image refused")
    return (0, 0, 0)
  }
  let vector = UnsafeMutableRawBufferPointer(rebasing: mapped[0..<Int(page)])
  check(ProbeHelperVector.fill(vector, stackGuard: 0x5441_5257_494e_0000, stackFailure: 0x7000, entry: probeHelperEntryAddress), "vector fill")
  let base = UInt64(UInt(bitPattern: mapped.baseAddress!))
  let text = base + 0x1000
  harnessSyncText(UnsafeMutableRawPointer(bitPattern: UInt(text))!, UInt(image.layout.executableBytes))
  return (text, image.layout.executableBytes, base + image.layout.entry)
}

/// Install one pinned loaded-image record exactly as the attach path leaves
/// it for the dispatcher. The record is immutable arena memory for the boot.
func installLoadedImage(
  _ record: UnsafeMutablePointer<ProbeLoadedImage>, entry: UInt64, text: UInt64, bytes: UInt64,
  hook: ProbeHook, maps: UnsafeBufferPointer<ProbeMapBinding>
) -> UInt64 {
  guard let loaded = ProbeLoadedImage(
    entry: entry, textBase: text, textBytes: bytes, hook: hook, maps: maps)
  else {
    fail("loaded image refused")
    return 0
  }
  record.initialize(to: loaded)
  return ProbeDispatcher.image(UnsafePointer(record))
}

/// One dispatcher-entered hit. The boolean is test evidence that the word is
/// the dispatcher's failed-hit word rather than a verdict produced by text.
func hit(
  _ image: UInt64, context: ProbeContext, packet: ProbePacket = .none
) -> (word: UInt64, faulted: Bool) {
  guard let dispatcher else { return (0, true) }
  let word = dispatcher.pointee.enter(image: image, cpu: 0, context: context, packet: packet)
  return (word, word == ProbeNativeVerdict.failed)
}

/// An empty tracepoint record context.
func emptyTraceContext() -> ProbeContext {
  ProbeContext.tracepoint(wordCount: 0) { _ in 0 }!
}

/// What an interrupt arriving inside a hit does: another hit on the CPU.
@_cdecl("harness_nested_hit")
func nestedHit() {
  let result = hit(innerImage, context: emptyTraceContext())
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
  // The kernel's fixed storage: one production dispatcher for one CPU, plus
  // the fixture probes' maps (an array of 64 words, a ring of two-word
  // records, a hash table). No image-extent side table is used: trap ownership
  // is the running-image evidence of the same dispatcher that entered the hit.
  let dispatcherObject = carve(
    UInt(MemoryLayout<ProbeDispatcher>.size), alignment: UInt(MemoryLayout<ProbeDispatcher>.alignment)
  ).baseAddress!.bindMemory(to: ProbeDispatcher.self, capacity: 1)
  guard let dispatcherBytes = ProbeDispatcher.storageBytes(cpus: 1),
    let dispatcherValue = ProbeDispatcher(
      storage: carve(UInt(dispatcherBytes)), cpus: 1, shadowStack: shadowLive)
  else { return 1 }
  dispatcherObject.initialize(to: dispatcherValue)
  dispatcher = dispatcherObject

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

  // Every image is represented by the same pinned `ProbeLoadedImage` record
  // a real attachment leaves beside its sealed text. The second counter record
  // deliberately names no maps so helper refusal is still exercised through
  // the dispatcher rather than by a hand-built helper frame.
  check(installVerifier(), "verifier installed")
  let counter = loadSigned(0)
  let filter = loadSigned(1)
  let returns = load(2)
  let trapping = load(3)
  let storing = load(4)
  let calling = load(5)
  let callingThenTrapping = load(6)
  let stray = load(7)
  let loadedRecords = carve(
    UInt(9 * MemoryLayout<ProbeLoadedImage>.stride),
    alignment: UInt(MemoryLayout<ProbeLoadedImage>.alignment)
  ).baseAddress!.bindMemory(to: ProbeLoadedImage.self, capacity: 9)
  let noMaps = UnsafeBufferPointer<ProbeMapBinding>(start: nil, count: 0)
  let counterImage = installLoadedImage(
    loadedRecords, entry: counter.entry, text: counter.text, bytes: counter.bytes,
    hook: .tracepoint, maps: bindings)
  let counterWithoutMapsImage = installLoadedImage(
    loadedRecords + 1, entry: counter.entry, text: counter.text, bytes: counter.bytes,
    hook: .tracepoint, maps: noMaps)
  let filterImage = installLoadedImage(
    loadedRecords + 2, entry: filter.entry, text: filter.text, bytes: filter.bytes,
    hook: .packet, maps: bindings)
  let returnsImage = installLoadedImage(
    loadedRecords + 3, entry: returns.entry, text: returns.text, bytes: returns.bytes,
    hook: .tracepoint, maps: noMaps)
  let trappingImage = installLoadedImage(
    loadedRecords + 4, entry: trapping.entry, text: trapping.text, bytes: trapping.bytes,
    hook: .tracepoint, maps: noMaps)
  let storingImage = installLoadedImage(
    loadedRecords + 5, entry: storing.entry, text: storing.text, bytes: storing.bytes,
    hook: .tracepoint, maps: noMaps)
  let callingImage = installLoadedImage(
    loadedRecords + 6, entry: calling.entry, text: calling.text, bytes: calling.bytes,
    hook: .tracepoint, maps: noMaps)
  let callingThenTrappingImage = installLoadedImage(
    loadedRecords + 7, entry: callingThenTrapping.entry, text: callingThenTrapping.text,
    bytes: callingThenTrapping.bytes, hook: .tracepoint, maps: noMaps)
  let strayImage = installLoadedImage(
    loadedRecords + 8, entry: stray.entry, text: stray.text, bytes: stray.bytes,
    hook: .tracepoint, maps: noMaps)
  check(
    counterImage != 0 && counterWithoutMapsImage != 0 && filterImage != 0 && returnsImage != 0
      && trappingImage != 0 && storingImage != 0 && callingImage != 0
      && callingThenTrappingImage != 0 && strayImage != 0,
    "loaded images installed")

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
    // Lane zero is the typed tracepoint record's word count. The fixture
    // interprets it as its key, so the native model uses exactly those typed
    // lanes rather than a private raw layout the production dispatcher never
    // exposes.
    lanes[0] = (state >> 33) % 5
    lanes[1] = round % 5
    lanes[2] = state >> 60
    lanes[3] = (state >> 20) & 0xff
    lanes[4] = 7
    lanes[5] = 0
    lanes[6] = 0
    lanes[7] = 0
    var cleared = 1 + Int(lanes[0])
    while cleared < 5 {
      lanes[cleared] = 0
      cleared += 1
    }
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
    let context = ProbeContext.tracepoint(wordCount: lanes[0]) { lanes[Int(1 + $0)] }!
    let result = hit(counterImage, context: context)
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
    // The production packet context's second lane is its direction. The
    // fixture masks that lane into its mark verdict, so egress exercises the
    // mark path with the architecturally meaningful value 2.
    let direction: ProbePacketDirection = mark == 0 ? .ingress : .egress
    let context = ProbeContext.packet(
      interface: 0, direction: direction, byteCount: UInt64(length),
      transportProtocol: UInt64(proto), flow: 0)
    let result = hit(
      filterImage, context: context,
      packet: ProbePacket(bytes: UnsafeRawBufferPointer(rebasing: packet[0..<length])))
    return result.faulted ? ProbeNativeVerdict.failed : result.word
  }
  check(
    verdict(version: 6, proto: 17, port: 443, length: 40, mark: 0)
      == ProbeNativeVerdict.encode(.pass), "filter passes another version")
  check(
    verdict(version: 4, proto: 17, port: 443, length: 40, mark: 0)
      == ProbeNativeVerdict.encode(.drop), "filter drops the protocol")
  check(
    verdict(version: 4, proto: 6, port: 443, length: 40, mark: 1)
      == ProbeNativeVerdict.encode(.mark(2)), "filter marks the port")
  check(
    verdict(version: 4, proto: 6, port: 80, length: 40, mark: 0)
      == ProbeNativeVerdict.encode(.pass), "filter passes another port")
  check(
    verdict(version: 4, proto: 6, port: 443, length: 23, mark: 0)
      == ProbeNativeVerdict.encode(.pass), "filter reads past the packet as zero")

  // 3. A helper asked for what the attachment lacks fails the hit.
  var refused = hit(filterImage, context: emptyTraceContext())
  check(refused.word == ProbeNativeVerdict.failed && refused.faulted, "wrong hook context")
  lanes[0] = 3
  lanes[1] = 2
  lanes[2] = 500
  let mapContext = ProbeContext.tracepoint(wordCount: lanes[0]) { lanes[Int(1 + $0)] }!
  refused = hit(counterWithoutMapsImage, context: mapContext)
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
    let image = kind == 0 ? returnsImage : kind == 1 ? trappingImage : storingImage
    let result = hit(image, context: emptyTraceContext())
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
  let callbackAddress = UInt64(UInt(bitPattern: unsafeBitCast(callback, to: UnsafeRawPointer.self)))
  let nestedContext = ProbeContext.tracepoint(wordCount: 2) { index in
    index == 0 ? callbackAddress : 21
  }!
  innerImage = trappingImage
  var outer = hit(callingImage, context: nestedContext)
  check(outer.word == 21 && !outer.faulted, "the interrupted hit finishes")
  check(innerWord == ProbeNativeVerdict.failed && innerFaulted, "the interrupting hit fails")
  innerImage = returnsImage
  outer = hit(callingThenTrappingImage, context: nestedContext)
  check(outer.word == ProbeNativeVerdict.failed && outer.faulted, "the interrupted hit fails")
  check(innerWord == 7 && !innerFaulted, "the interrupting hit finishes")
  innerImage = trappingImage
  outer = hit(callingThenTrappingImage, context: nestedContext)
  check(outer.word == ProbeNativeVerdict.failed && outer.faulted, "both fail: outer")
  check(innerWord == ProbeNativeVerdict.failed && innerFaulted, "both fail: inner")
  check(traps == failed + 4 && foreignTraps == 0, "nested traps")
  check(currentFrame() == nil, "no frame left current after nesting")

  // 6. A trap outside every image is not a probe's, with or without a hit
  //    running; a hit current at the time is neither unwound nor failed.
  foreignTrapExpected = true
  check(harnessForeignTrap() == 9 && foreignTraps == 1, "a kernel trap with no hit")
  if var frame = ProbeHelperFrame(hook: .tracepoint, cpu: 0, maps: bindings),
    let dispatcher
  {
    let inside = dispatcher.pointee.frames.run(&frame) { harnessForeignTrap() }
    check(inside == 9 && !frame.faulted && foreignTraps == 2, "a kernel trap inside a hit")
  }
  // The same text entered through the dispatcher is a probe trap. Entered
  // manually through only the frame table it is kernel code: no running-image
  // slot names it, so the trap remains foreign even though the bytes are the
  // same. This is the production dispatcher ownership rule rather than a
  // separate extent table's approximation of it.
  var strayed = hit(strayImage, context: emptyTraceContext())
  check(
    strayed.word == ProbeNativeVerdict.failed && strayed.faulted && foreignTraps == 2,
    "a dispatcher-entered image's trap")
  if var frame = ProbeHelperFrame(hook: .tracepoint, cpu: 0, maps: noMaps),
    let dispatcher
  {
    let manual = dispatcher.pointee.frames.run(
      &frame, entry: stray.entry, context: nil, shadowStack: shadowLive)
    check(manual == 9 && !frame.faulted && foreignTraps == 3, "the same text outside the dispatcher")
  }
  foreignTrapExpected = false

  // 7. After all of it the compiled probe still runs to its verdict.
  lanes[0] = 4
  lanes[1] = 0
  lanes[2] = 0
  lanes[3] = 0
  lanes[4] = 0
  let before = word(elementBytes, 4)
  let finalContext = ProbeContext.tracepoint(wordCount: lanes[0]) { lanes[Int(1 + $0)] }!
  let after = hit(counterImage, context: finalContext)
  check(after.word == ProbeNativeVerdict.encode(.none) && !after.faulted, "a hit after the traps")
  check(word(elementBytes, 4) == before &+ 1, "its map store")

  // 8. With a live shadow stack every hit, trapped or not, left the hart's
  //    shadow pointer exactly where the run found it: no hit may leak or
  //    consume a shadow word across the entry trampoline.
  if shadowLive {
    check(harnessSsp() == initialSsp, "shadow stack balanced across the run")
  }
  return failures
}
