import GuestPlatform
import GuestSuite
import Synchronization
import TarwinCallKernel
import TarwinObject
import TarwinProbe
import TarwinProbeEntries
import TarwinProbeKernel
import TarwinProbeVerified
import TarwinSync
import TarwinSyscall

// On-target cases of the §34.1 Probes suite that enter compiled probes
// (§27.2 rules 3 and 4). build.sh has the probe compiler verify and link the
// probe sources of `guest/probes` for the machine's architecture; here the
// kernel's dispatcher maps each text below a helper
// vector, enters it through the entry trampoline with the hook's context,
// and the helpers the image calls act on real maps.
//
// The image is the architecture port: it answers `tarwin_probe_current_frame`
// from the running case's dispatcher. Native hits are entered on the boot processor, which
// acts as each kernel CPU in turn; the concurrent part runs the same helper
// frames on every processor of the machine at once. No trap is taken here:
// trap recovery inside an image is `tarwin-probe/tests/NativeHitProbe`.

/// One row of `boot/probe-fixture.S`: a compiled probe's text, its entry's
/// offset in the text and the worst-case cost the verifier proved.
private struct CompiledProbe {
  let text: UInt
  let end: UInt
  let entry: UInt64
  let cost: UInt64
}

@_silgen_name("guest_probe_table") nonisolated(unsafe) private var probeTable: CompiledProbe

/// The rows of the table, in its order.
private enum Compiled: Int {
  case tally, guardFilter, route, deliver
  case tracepoint, entry, exit, scheduler, sysEnter, sysExit, block, fileEvent, audit
  case trivial, wide

  var probe: CompiledProbe { withUnsafePointer(to: &probeTable) { $0[rawValue] } }
}

@_extern(c, "guest_probe_sync_text")
private func syncText(_ start: UnsafeMutableRawPointer, _ bytes: UInt)

/// The dispatcher of the running case and the kernel CPU the boot processor
/// is acting as.
nonisolated(unsafe) private var dispatcher: UnsafeMutablePointer<ProbeDispatcher>? = nil
nonisolated(unsafe) private var actingCpu: UInt64 = 0

/// What the architecture port reports as the helper frame of the hit running
/// on this processor (`GuestMain/ProbePort.swift`).
public func guestProbeCurrentFrame() -> UnsafeMutableRawPointer? {
  dispatcher?.pointee.currentFrame(cpu: actingCpu)
}

private let kernelCpus: UInt64 = 4
private let guardBytes = 64
private let guardByte: UInt8 = 0xa5
// Compiler-linked probes carry kernel stack-protector frame checks. The
// guard is a boot secret in a real kernel; this conformance image is not a
// production secret boundary, so it uses the same fixed nonzero low-byte-zero
// value as the native probe harness. The failure address is never expected
// to be reached; reaching it means the frame check itself has fired.
private let probeVectorStackGuard: UInt64 = 0x5441_5257_494e_0000
private let probeVectorStackFailure: UInt64 = 0x7000

/// Heap blocks of one case, returned together.
private struct Blocks {
  private var held = InlineArray<128, UnsafeMutableRawPointer?>(repeating: nil)
  private var count = 0

  mutating func take(_ bytes: Int, alignment: Int = 16) -> UnsafeMutableRawBufferPointer {
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: alignment)
    precondition(count < 128)
    held[count] = pointer
    count &+= 1
    let block = UnsafeMutableRawBufferPointer(start: pointer, count: bytes)
    for index in block.indices { block[index] = 0 }
    return block
  }

  mutating func place<T: ~Copyable>(_ value: consuming T) -> UnsafeMutablePointer<T> {
    let pointer = take(MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment).baseAddress!
      .bindMemory(to: T.self, capacity: 1)
    pointer.initialize(to: value)
    return pointer
  }

  mutating func words(_ count: Int) -> UnsafeMutablePointer<UInt64> {
    take(count &* 8, alignment: 8).baseAddress!.bindMemory(to: UInt64.self, capacity: count)
  }

  /// Map storage of `bytes` bytes followed by a guard the map must not reach.
  mutating func guarded(_ bytes: Int) -> UnsafeMutableRawBufferPointer {
    let block = take(bytes &+ guardBytes)
    var index = bytes
    while index < block.count {
      block[index] = guardByte
      index &+= 1
    }
    return UnsafeMutableRawBufferPointer(rebasing: block[0..<bytes])
  }

  mutating func release() {
    while count > 0 {
      count &-= 1
      held[count]?.deallocate()
      held[count] = nil
    }
  }
}

private func guardIntact(_ storage: UnsafeMutableRawBufferPointer) -> Bool {
  guard let base = storage.baseAddress else { return false }
  var index = 0
  while index < guardBytes {
    if (base + storage.count + index).load(as: UInt8.self) != guardByte { return false }
    index &+= 1
  }
  return true
}

private func allZero(_ storage: UnsafeMutableRawBufferPointer) -> Bool {
  for index in storage.indices where storage[index] != 0 { return false }
  return true
}

private let arrayShape = ProbeMapShape(kind: .arrayMap, capacity: 64, elementSize: 8)
private let perCpuShape = ProbeMapShape(kind: .perCpu, capacity: 8, elementSize: 8)
private let hashShape = ProbeMapShape(
  kind: .hashTable, capacity: 64, elementSize: ProbeHashMap.entryBytes)
private let ringShape = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 24)

/// The four maps `probes/tally.swift` declares, as pinned kernel storage.
private struct TallyMaps {
  let arrayBytes: UnsafeMutableRawBufferPointer
  let perCpuBytes: UnsafeMutableRawBufferPointer
  let hashBytes: UnsafeMutableRawBufferPointer
  let ringBytes: UnsafeMutableRawBufferPointer
  let ring: UnsafeMutablePointer<ProbeRingMap>
  let hash: UnsafeMutablePointer<ProbeHashMap>
  let head: UnsafeMutablePointer<Atomic<UInt64>>
  let tail: UnsafeMutablePointer<Atomic<UInt64>>
  let bindings: UnsafeMutablePointer<ProbeMapBinding>

  /// `array` is the shape the first map is created with; the probe was
  /// verified against `arrayShape`.
  init?(_ blocks: inout Blocks, array: ProbeMapShape = arrayShape) {
    guard let arrayPlan = ProbeMapBackingPlan(shape: array, cpus: kernelCpus, byteQuota: 1 << 20),
      let perCpuPlan = ProbeMapBackingPlan(
        shape: perCpuShape, cpus: kernelCpus, byteQuota: 1 << 20),
      let hashPlan = ProbeMapBackingPlan(shape: hashShape, cpus: kernelCpus, byteQuota: 1 << 20),
      let ringPlan = ProbeMapBackingPlan(shape: ringShape, cpus: kernelCpus, byteQuota: 1 << 20)
    else { return nil }
    arrayBytes = blocks.guarded(Int(arrayPlan.bytes))
    perCpuBytes = blocks.guarded(Int(perCpuPlan.bytes))
    hashBytes = blocks.guarded(Int(hashPlan.bytes))
    ringBytes = blocks.guarded(Int(ringPlan.bytes))
    guard
      let arrayMap = ProbeElementMap(
        shape: array, cpus: kernelCpus, byteQuota: arrayPlan.bytes, slots: arrayBytes),
      let perCpuMap = ProbeElementMap(
        shape: perCpuShape, cpus: kernelCpus, byteQuota: perCpuPlan.bytes, slots: perCpuBytes),
      let hashMap = ProbeHashMap(
        capacity: hashShape.capacity, byteQuota: hashPlan.bytes, slots: hashBytes),
      let ringMap = ProbeRingMap(shape: ringShape, byteQuota: ringPlan.bytes, slots: ringBytes)
    else { return nil }
    let elements = blocks.place(arrayMap)
    let perCpu = blocks.place(perCpuMap)
    hash = blocks.place(hashMap)
    ring = blocks.place(ringMap)
    head = blocks.place(Atomic<UInt64>(0))
    tail = blocks.place(Atomic<UInt64>(0))
    let locks = blocks.take(
      4 &* MemoryLayout<ProbeMapLock>.stride, alignment: MemoryLayout<ProbeMapLock>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapLock.self, capacity: 4)
    var index = 0
    while index < 4 {
      (locks + index).initialize(to: ProbeMapLock())
      index &+= 1
    }
    bindings = blocks.take(
      4 &* MemoryLayout<ProbeMapBinding>.stride, alignment: MemoryLayout<ProbeMapBinding>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapBinding.self, capacity: 4)
    bindings.initialize(to: ProbeMapBinding(map: .elements(elements), lock: UnsafePointer(locks)))
    (bindings + 1).initialize(
      to: ProbeMapBinding(map: .elements(perCpu), lock: UnsafePointer(locks + 1)))
    (bindings + 2).initialize(
      to: ProbeMapBinding(
        map: .hash(hash, key: (0x0123_4567_89ab_cdef, 0xfedc_ba98_7654_3210)),
        lock: UnsafePointer(locks + 2)))
    (bindings + 3).initialize(
      to: ProbeMapBinding(
        map: .ring(ring, head: UnsafePointer(head), tail: UnsafePointer(tail)),
        lock: UnsafePointer(locks + 3)))
  }

  var bound: UnsafeBufferPointer<ProbeMapBinding> {
    UnsafeBufferPointer(start: bindings, count: 4)
  }

  var untouched: Bool {
    allZero(arrayBytes) && allZero(perCpuBytes) && allZero(hashBytes) && allZero(ringBytes)
      && head.pointee.load(ordering: .acquiring) == 0 && ring.pointee.head == 0
  }

  var guardsIntact: Bool {
    guardIntact(arrayBytes) && guardIntact(perCpuBytes) && guardIntact(hashBytes)
      && guardIntact(ringBytes)
  }

  func ringWord(slot: UInt64, word: Int) -> UInt64 {
    ringBytes.loadUnaligned(fromByteOffset: Int(slot) &* 24 &+ word &* 8, as: UInt64.self)
  }
}

private let filterPolicyShape = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
private let filterLocalShape = ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8)

/// The lookup arrays `probes/guard.swift` declares. Element 1 of each map
/// belongs to the attaching network service rather than to the probe: the
/// case rewrites the shared protocol and each CPU's enable between hits and
/// the compiled filter must decide from the bytes of the CPU it runs on.
private struct FilterPolicyMaps {
  let policyBytes: UnsafeMutableRawBufferPointer
  let localBytes: UnsafeMutableRawBufferPointer
  let bindings: UnsafeMutablePointer<ProbeMapBinding>

  init?(_ blocks: inout Blocks) {
    guard let plan = ProbeMapBackingPlan(shape: filterPolicyShape, cpus: kernelCpus, byteQuota: 1 << 20),
      let localPlan = ProbeMapBackingPlan(
        shape: filterLocalShape, cpus: kernelCpus, byteQuota: 1 << 20)
    else { return nil }
    policyBytes = blocks.guarded(Int(plan.bytes))
    localBytes = blocks.guarded(Int(localPlan.bytes))
    guard
      let policyMap = ProbeElementMap(
        shape: filterPolicyShape, cpus: kernelCpus, byteQuota: plan.bytes, slots: policyBytes),
      let localMap = ProbeElementMap(
        shape: filterLocalShape, cpus: kernelCpus, byteQuota: localPlan.bytes, slots: localBytes)
    else { return nil }
    let elements = blocks.place(policyMap)
    let localElements = blocks.place(localMap)
    let locks = blocks.take(
      2 &* MemoryLayout<ProbeMapLock>.stride, alignment: MemoryLayout<ProbeMapLock>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapLock.self, capacity: 2)
    locks.initialize(to: ProbeMapLock())
    (locks + 1).initialize(to: ProbeMapLock())
    bindings = blocks.take(
      2 &* MemoryLayout<ProbeMapBinding>.stride, alignment: MemoryLayout<ProbeMapBinding>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapBinding.self, capacity: 2)
    bindings.initialize(to: ProbeMapBinding(map: .elements(elements), lock: UnsafePointer(locks)))
    (bindings + 1).initialize(
      to: ProbeMapBinding(map: .elements(localElements), lock: UnsafePointer(locks + 1)))
    setPolicy(17)
    var cpu: UInt64 = 0
    while cpu < kernelCpus {
      setLocalPolicy(1, cpu: cpu)
      cpu &+= 1
    }
    // CPU zero and CPU one start with different bytes so a hit can prove that
    // the helper selected its own copy rather than any shared or first copy.
    setLocalPolicy(0, cpu: 0)
  }

  var bound: UnsafeBufferPointer<ProbeMapBinding> {
    UnsafeBufferPointer(start: bindings, count: 2)
  }

  var guardsIntact: Bool { guardIntact(policyBytes) && guardIntact(localBytes) }

  func policy() -> UInt64 {
    policyBytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
  }

  func setPolicy(_ value: UInt64) {
    policyBytes.baseAddress?.storeBytes(of: value, toByteOffset: 8, as: UInt64.self)
  }

  private func localElementOffset(cpu: UInt64) -> Int {
    Int((cpu &* filterLocalShape.capacity &+ 1) &* filterLocalShape.elementSize)
  }

  func localPolicy(cpu: UInt64) -> UInt64 {
    localBytes.loadUnaligned(fromByteOffset: localElementOffset(cpu: cpu), as: UInt64.self)
  }

  func setLocalPolicy(_ value: UInt64, cpu: UInt64) {
    localBytes.baseAddress?.storeBytes(
      of: value, toByteOffset: localElementOffset(cpu: cpu), as: UInt64.self)
  }
}

private let endpointPolicyShape = ProbeMapShape(
  kind: .hashTable, capacity: 8, elementSize: ProbeHashMap.entryBytes)
private let endpointPolicyKey: UInt64 = 77
private let endpointPolicyHashKey0: UInt64 = 0x703d_2f1e_4b5a_6978
private let endpointPolicyHashKey1: UInt64 = 0x8796_a5b4_c3d2_e1f0

private let endpointLocalShape = ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8)

/// The lookup table and per-CPU array `probes/deliver.swift` declares. The
/// endpoint service owns hash key 77 and each CPU's delivery byte; the probe
/// reads them, and only owner-side operations outside a hit change them.
private struct EndpointPolicyMaps {
  let policyBytes: UnsafeMutableRawBufferPointer
  let localBytes: UnsafeMutableRawBufferPointer
  let table: UnsafeMutablePointer<ProbeHashMap>
  let bindings: UnsafeMutablePointer<ProbeMapBinding>

  init?(_ blocks: inout Blocks) {
    guard let plan = ProbeMapBackingPlan(shape: endpointPolicyShape, cpus: 1, byteQuota: 1 << 20),
      let localPlan = ProbeMapBackingPlan(
        shape: endpointLocalShape, cpus: kernelCpus, byteQuota: 1 << 20)
    else { return nil }
    policyBytes = blocks.guarded(Int(plan.bytes))
    localBytes = blocks.guarded(Int(localPlan.bytes))
    guard
      let policyTable = ProbeHashMap(
        capacity: endpointPolicyShape.capacity, byteQuota: plan.bytes, slots: policyBytes),
      let localMap = ProbeElementMap(
        shape: endpointLocalShape, cpus: kernelCpus, byteQuota: localPlan.bytes, slots: localBytes)
    else { return nil }
    table = blocks.place(policyTable)
    let localElements = blocks.place(localMap)
    let locks = blocks.take(
      2 &* MemoryLayout<ProbeMapLock>.stride, alignment: MemoryLayout<ProbeMapLock>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapLock.self, capacity: 2)
    locks.initialize(to: ProbeMapLock())
    (locks + 1).initialize(to: ProbeMapLock())
    bindings = blocks.take(
      2 &* MemoryLayout<ProbeMapBinding>.stride, alignment: MemoryLayout<ProbeMapBinding>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapBinding.self, capacity: 2)
    bindings.initialize(
      to: ProbeMapBinding(
        map: .hash(table, key: (endpointPolicyHashKey0, endpointPolicyHashKey1)),
        lock: UnsafePointer(locks)))
    (bindings + 1).initialize(
      to: ProbeMapBinding(map: .elements(localElements), lock: UnsafePointer(locks + 1)))
    var cpu: UInt64 = 0
    while cpu < kernelCpus {
      setLocalPolicy(1, cpu: cpu)
      cpu &+= 1
    }
    guard setBlocked(false) else { return nil }
  }

  var bound: UnsafeBufferPointer<ProbeMapBinding> {
    UnsafeBufferPointer(start: bindings, count: 2)
  }

  var guardsIntact: Bool { guardIntact(policyBytes) && guardIntact(localBytes) }

  func setBlocked(_ blocked: Bool) -> Bool {
    let reply = table.pointee.operate(
      hook: .tracepoint, key: endpointPolicyKey, value: blocked ? 1 : 0,
      hash: probeKeyedHash(endpointPolicyKey, key: (endpointPolicyHashKey0, endpointPolicyHashKey1)),
      operation: .insert)
    return reply.status == .inserted || reply.status == .found
  }

  func blocked() -> UInt64 {
    table.pointee.operate(
      hook: .tracepoint, key: endpointPolicyKey, value: 0,
      hash: probeKeyedHash(endpointPolicyKey, key: (endpointPolicyHashKey0, endpointPolicyHashKey1)),
      operation: .lookup
    ).value
  }

  private func localElementOffset(cpu: UInt64) -> Int {
    Int((cpu &* endpointLocalShape.capacity &+ 1) &* endpointLocalShape.elementSize)
  }

  func localPolicy(cpu: UInt64) -> UInt64 {
    localBytes.loadUnaligned(fromByteOffset: localElementOffset(cpu: cpu), as: UInt64.self)
  }

  func setLocalPolicy(_ value: UInt64, cpu: UInt64) {
    localBytes.baseAddress?.storeBytes(
      of: value, toByteOffset: localElementOffset(cpu: cpu), as: UInt64.self)
  }
}

private let widePartialShape = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 9)
private let wideMaximumShape = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 256)

/// The two rings `probes/wide.swift` declares. Their minimum valid capacity
/// is filled deterministically before the full-ring refusal is tested; their
/// backing is followed by guards because a byte-exact 9-byte record must not
/// become a padded 16-byte write.
private struct WideMaps {
  let partialBytes: UnsafeMutableRawBufferPointer
  let maximumBytes: UnsafeMutableRawBufferPointer
  let partialRing: UnsafeMutablePointer<ProbeRingMap>
  let maximumRing: UnsafeMutablePointer<ProbeRingMap>
  let partialHead: UnsafeMutablePointer<Atomic<UInt64>>
  let partialTail: UnsafeMutablePointer<Atomic<UInt64>>
  let maximumHead: UnsafeMutablePointer<Atomic<UInt64>>
  let maximumTail: UnsafeMutablePointer<Atomic<UInt64>>
  let bindings: UnsafeMutablePointer<ProbeMapBinding>

  init?(_ blocks: inout Blocks) {
    guard let partialPlan = ProbeMapBackingPlan(
      shape: widePartialShape, cpus: kernelCpus, byteQuota: 1 << 20),
      let maximumPlan = ProbeMapBackingPlan(
        shape: wideMaximumShape, cpus: kernelCpus, byteQuota: 1 << 20)
    else { return nil }
    partialBytes = blocks.guarded(Int(partialPlan.bytes))
    maximumBytes = blocks.guarded(Int(maximumPlan.bytes))
    guard
      let partial = ProbeRingMap(
        shape: widePartialShape, byteQuota: partialPlan.bytes, slots: partialBytes),
      let maximum = ProbeRingMap(
        shape: wideMaximumShape, byteQuota: maximumPlan.bytes, slots: maximumBytes)
    else { return nil }
    partialRing = blocks.place(partial)
    maximumRing = blocks.place(maximum)
    partialHead = blocks.place(Atomic<UInt64>(0))
    partialTail = blocks.place(Atomic<UInt64>(0))
    maximumHead = blocks.place(Atomic<UInt64>(0))
    maximumTail = blocks.place(Atomic<UInt64>(0))
    let locks = blocks.take(
      2 &* MemoryLayout<ProbeMapLock>.stride, alignment: MemoryLayout<ProbeMapLock>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapLock.self, capacity: 2)
    locks.initialize(to: ProbeMapLock())
    (locks + 1).initialize(to: ProbeMapLock())
    bindings = blocks.take(
      2 &* MemoryLayout<ProbeMapBinding>.stride, alignment: MemoryLayout<ProbeMapBinding>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapBinding.self, capacity: 2)
    bindings.initialize(
      to: ProbeMapBinding(
        map: .ring(partialRing, head: UnsafePointer(partialHead), tail: UnsafePointer(partialTail)),
        lock: UnsafePointer(locks)))
    (bindings + 1).initialize(
      to: ProbeMapBinding(
        map: .ring(maximumRing, head: UnsafePointer(maximumHead), tail: UnsafePointer(maximumTail)),
        lock: UnsafePointer(locks + 1)))
  }

  var bound: UnsafeBufferPointer<ProbeMapBinding> {
    UnsafeBufferPointer(start: bindings, count: 2)
  }

  var guardsIntact: Bool {
    guardIntact(partialBytes) && guardIntact(maximumBytes)
  }
}

/// A probe text mapped the way an architecture port maps it: the helper
/// vector page, then the text.
private struct MappedText {
  let base: UInt64
  let bytes: UInt64
  let entry: UInt64
  let vector: UnsafeMutableRawBufferPointer
}

private func mapText(_ blocks: inout Blocks, _ which: Compiled) -> MappedText? {
  let probe = which.probe
  let page = Int(ProbeHelperVector.pageBytes)
  guard probe.end > probe.text, let first = UnsafeRawPointer(bitPattern: probe.text),
    probe.entry < UInt64(probe.end &- probe.text)
  else { return nil }
  let bytes = Int(probe.end &- probe.text)
  let mapped = blocks.take(page &+ (bytes &+ page &- 1) / page &* page, alignment: page)
  let vector = UnsafeMutableRawBufferPointer(rebasing: mapped[0..<page])
  guard ProbeHelperVector.fill(
    vector, stackGuard: probeVectorStackGuard, stackFailure: probeVectorStackFailure,
    entry: probeHelperEntryAddress),
    let text = mapped.baseAddress.map({ $0 + page })
  else { return nil }
  text.copyMemory(from: first, byteCount: bytes)
  syncText(text, UInt(bytes))
  let base = UInt64(UInt(bitPattern: text))
  return MappedText(base: base, bytes: UInt64(bytes), entry: base &+ probe.entry, vector: vector)
}

private func mapTally(_ blocks: inout Blocks) -> MappedText? { mapText(&blocks, .tally) }

private func mapGuard(_ blocks: inout Blocks) -> MappedText? { mapText(&blocks, .guardFilter) }

private func mapWide(_ blocks: inout Blocks) -> MappedText? { mapText(&blocks, .wide) }

private func loaded(
  _ blocks: inout Blocks, _ text: MappedText, hook: ProbeHook,
  maps: UnsafeBufferPointer<ProbeMapBinding>
) -> UInt64? {
  guard
    let image = ProbeLoadedImage(
      entry: text.entry, textBase: text.base, textBytes: text.bytes, hook: hook, maps: maps)
  else { return nil }
  return ProbeDispatcher.image(UnsafePointer(blocks.place(image)))
}

private func installDispatcher(_ blocks: inout Blocks) -> Bool {
  guard let bytes = ProbeDispatcher.storageBytes(cpus: kernelCpus),
    let made = ProbeDispatcher(storage: blocks.take(Int(bytes)), cpus: kernelCpus)
  else { return false }
  dispatcher = blocks.place(made)
  actingCpu = 0
  return true
}

/// One hit of `image` on kernel CPU `cpu`.
private func hit(
  _ image: UInt64, cpu: UInt64, _ context: borrowing ProbeContext, packet: ProbePacket = .none
) -> UInt64 {
  guard let dispatcher else { return ProbeNativeVerdict.failed }
  actingCpu = cpu
  let word = dispatcher.pointee.enter(image: image, cpu: cpu, context: context, packet: packet)
  // A hit leaves no frame current, whatever its outcome.
  return dispatcher.pointee.currentFrame(cpu: cpu) == nil ? word : UInt64.max
}

private let noMaps = UnsafeBufferPointer<ProbeMapBinding>(start: nil, count: 0)
private let noVerdict = ProbeNativeVerdict.encode(.none) ?? .max

private func schedulerContext(event: UInt64, thread: UInt64, cpu: UInt64, target: UInt64)
  -> ProbeContext
{
  ProbeContext.scheduler(
    ProbeSchedulerEvent(rawValue: event) ?? .contextSwitch, thread: thread, cpu: cpu,
    sourceCPU: cpu, targetCPU: target)
}

// MARK: probes.maps-and-rings

private func fixedCapacities(_ checks: inout Observations, _ blocks: inout Blocks) {
  // A map's storage is exactly what its shape plans, inside the quota.
  var planned = true
  var refusedOverQuota = true
  var refusedOtherStorage = true
  for shape in [arrayShape, perCpuShape, hashShape, ringShape] {
    guard let plan = ProbeMapBackingPlan(shape: shape, cpus: kernelCpus, byteQuota: 1 << 20)
    else {
      planned = false
      continue
    }
    let copies = shape.kind == .perCpu ? kernelCpus : 1
    if plan.bytes != copies &* shape.capacity &* shape.elementSize { planned = false }
    if ProbeMapBackingPlan(shape: shape, cpus: kernelCpus, byteQuota: plan.bytes) == nil {
      planned = false
    }
    if ProbeMapBackingPlan(shape: shape, cpus: kernelCpus, byteQuota: plan.bytes &- 1) != nil {
      refusedOverQuota = false
    }
    let short = blocks.take(Int(plan.bytes) &- 1)
    let long = blocks.take(Int(plan.bytes) &+ 1)
    switch shape.kind {
    case .arrayMap, .perCpu:
      if ProbeElementMap(shape: shape, cpus: kernelCpus, byteQuota: plan.bytes, slots: short) != nil
        || ProbeElementMap(shape: shape, cpus: kernelCpus, byteQuota: plan.bytes, slots: long)
          != nil
      {
        refusedOtherStorage = false
      }
    case .hashTable:
      if ProbeHashMap(capacity: shape.capacity, byteQuota: plan.bytes, slots: short) != nil
        || ProbeHashMap(capacity: shape.capacity, byteQuota: plan.bytes, slots: long) != nil
      {
        refusedOtherStorage = false
      }
    case .ring:
      if ProbeRingMap(shape: shape, byteQuota: plan.bytes, slots: short) != nil
        || ProbeRingMap(shape: shape, byteQuota: plan.bytes, slots: long) != nil
      {
        refusedOtherStorage = false
      }
    }
  }
  checks.expect(planned, "each kind of map plans exactly its capacity, per CPU for a per-CPU array")
  checks.expect(refusedOverQuota, "a map one byte past its quota is not created")
  checks.expect(refusedOtherStorage, "a map is created only over storage of exactly its size")
}

private func nativeTally(_ checks: inout Observations, _ blocks: inout Blocks) {
  guard let maps = TallyMaps(&blocks), let text = mapTally(&blocks),
    let image = loaded(&blocks, text, hook: .scheduler, maps: maps.bound),
    var consumer = ProbeRingConsumer(shape: ringShape)
  else {
    checks.fail("the tracing probe and its maps are set up")
    return
  }
  let threads: UInt64 = 150
  let rounds: UInt64 = 3000
  let modelSlots = blocks.words(64)
  let modelEvents = blocks.words(Int(kernelCpus) &* 8)
  let modelHits = blocks.words(Int(threads))
  let modelDrops = blocks.words(Int(kernelCpus))
  let modelRecords = blocks.words(Int(rounds) &* 3)
  var modelHead: UInt64 = 0
  var modelTail: UInt64 = 0
  var verdicts = true
  var recordsInOrder = true
  var drained = true
  var backpressureKept = false

  /// The session's side: take up to `limit` records and compare each with
  /// the model's next one.
  func drain(_ limit: UInt64) {
    var taken: UInt64 = 0
    while taken < limit {
      let expected = modelRecords + Int(modelTail) &* 3
      var matches = false
      let result = consumer.step(
        head: maps.head.pointee.load(ordering: .acquiring),
        copyByte: { slot, byte in
          slot < ringShape.capacity && byte < 24 ? maps.ringBytes[Int(slot &* 24 &+ byte)] : nil
        },
        sink: { bytes, read in
          guard bytes == 24 else { return true }
          var same = true
          var index: UInt64 = 0
          while index < 24 {
            let want = UInt8((expected[Int(index / 8)] >> ((index % 8) &* 8)) & 255)
            if read(index) != want { same = false }
            index &+= 1
          }
          matches = same
          return true
        },
        releaseTail: { maps.tail.pointee.store($0, ordering: .releasing) })
      if result == .empty { return }
      guard result == .progress else {
        drained = false
        return
      }
      if !matches || modelTail >= modelHead { recordsInOrder = false }
      modelTail &+= 1
      taken &+= 1
    }
  }

  var state: UInt64 = 0x5eed
  var round: UInt64 = 0
  while round < rounds {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    let event = 1 &+ (state >> 40) % 3
    let thread = 1000 &+ (state >> 20) % threads
    let cpu = round % kernelCpus
    let target = (state >> 10) % kernelCpus
    // probes/tally.swift, restated. The hash table is judged afterwards.
    modelSlots[Int(thread % 64)] &+= 1
    modelEvents[Int(cpu &* 8 &+ event % 4)] &+= 1
    modelHits[Int(thread &- 1000)] &+= 1
    if event == 3 {
      if modelHead &- modelTail < ringShape.capacity {
        let record = modelRecords + Int(modelHead) &* 3
        record[0] = thread
        record[1] = cpu
        record[2] = target
        modelHead &+= 1
      } else {
        modelDrops[Int(cpu)] &+= 1
      }
    }
    let context = schedulerContext(event: event, thread: thread, cpu: cpu, target: target)
    if hit(image, cpu: cpu, context) != noVerdict { verdicts = false }
    if round % 64 == 63 { drain(10) }
    round &+= 1
  }
  checks.expect(verdicts, "every hit of the compiled tracing probe ends with no verdict")

  // The array, as the bytes of its storage.
  var arrayMatches = true
  var slot = 0
  while slot < 64 {
    if maps.arrayBytes.loadUnaligned(fromByteOffset: slot &* 8, as: UInt64.self) != modelSlots[slot]
    {
      arrayMatches = false
    }
    slot &+= 1
  }
  checks.expect(arrayMatches, "the array holds what the probe's source stores")

  // The per-CPU array and the hash table, read the way a probe reads them.
  var perCpuMatches = true
  var hashConsistent = true
  var present: UInt64 = 0
  var refusedHits: UInt64 = 0
  var countedRefusals: UInt64 = 0
  var countedDrops = true
  var totalDrops: UInt64 = 0
  var cpu: UInt64 = 0
  while cpu < kernelCpus {
    if var frame = ProbeHelperFrame(hook: .scheduler, cpu: cpu, maps: maps.bound) {
      var kind: UInt64 = 0
      while kind < 4 {
        if frame.mapLoad(1, kind, 0, 8) != modelEvents[Int(cpu &* 8 &+ kind)] {
          perCpuMatches = false
        }
        kind &+= 1
      }
      countedRefusals &+= frame.mapLoad(1, 4, 0, 8)
      if frame.mapLoad(1, 5, 0, 8) != modelDrops[Int(cpu)] { countedDrops = false }
      totalDrops &+= modelDrops[Int(cpu)]
      if cpu == 0 {
        var key: UInt64 = 0
        while key < threads {
          let stored = frame.hashLookup(2, 1000 &+ key, UInt64.max)
          if stored == UInt64.max {
            refusedHits &+= modelHits[Int(key)]
          } else {
            present &+= 1
            if stored != modelHits[Int(key)] { hashConsistent = false }
          }
          key &+= 1
        }
      }
      if frame.faulted { perCpuMatches = false }
    } else {
      perCpuMatches = false
    }
    cpu &+= 1
  }
  checks.expect(perCpuMatches, "each CPU's copy of the per-CPU array holds that CPU's events only")
  checks.expect(
    hashConsistent && present > 0 && present <= hashShape.capacity,
    "the hash table holds a thread's hits for no more threads than its capacity")
  checks.expect(
    present < threads && countedRefusals == refusedHits,
    "an insert the full table refused is reported to the probe and stores nothing")
  checks.expect(maps.hash.pointee.canonicallyEncoded(), "the hash table's storage is canonical")

  // The ring: nothing unconsumed was overwritten, every refusal was counted.
  checks.expect(
    maps.ring.pointee.head == modelHead
      && maps.head.pointee.load(ordering: .acquiring) == modelHead,
    "the ring published exactly the records that had room")
  checks.expect(
    totalDrops > 0 && countedDrops && maps.ring.pointee.dropped == totalDrops,
    "a record emitted into a full ring is dropped, counted and reported to the probe")

  // A session that cannot take a record yet keeps it.
  if modelTail < modelHead {
    let before = consumer.consumed
    let held = consumer.step(
      head: maps.head.pointee.load(ordering: .acquiring),
      copyByte: { slot, byte in maps.ringBytes[Int(slot &* 24 &+ byte)] },
      sink: { _, _ in false },
      releaseTail: { maps.tail.pointee.store($0, ordering: .releasing) })
    backpressureKept =
      held == .backpressure && consumer.consumed == before
      && maps.tail.pointee.load(ordering: .acquiring) == before
  }
  checks.expect(backpressureKept, "a record the session refuses stays in the ring")
  drain(UInt64.max)
  checks.expect(
    drained && recordsInOrder && modelTail == modelHead && modelHead > ringShape.capacity,
    "the session reads every published record once, in order, across the ring's wrap")

  // A session cursor is not trusted beyond the ring's capacity.
  if var stray = ProbeRingConsumer(shape: ringShape) {
    let result = stray.step(
      head: ringShape.capacity &+ 1, copyByte: { _, _ in 0 }, sink: { _, _ in true },
      releaseTail: { _ in })
    checks.expect(
      result == .invalid && !stray.valid, "a head further ahead than the ring holds is refused")
  }

  // Past the capacity there is no element.
  if var frame = ProbeHelperFrame(hook: .scheduler, cpu: 0, maps: maps.bound) {
    frame.mapStore(0, 64, 0, 8, 1)
    frame.mapStore(1, 8, 0, 8, 1)
    frame.mapStore(0, 63, 4, 8, 1)
    checks.expect(
      frame.faults == 3 && frame.mapLoad(0, 63, 0, 8) == modelSlots[63],
      "a store past a map's last element, or past an element's end, is refused")
  }
  checks.expect(maps.guardsIntact, "no map wrote outside its storage")
}

private func wideMaximumWord(
  _ index: UInt64, event: UInt64, thread: UInt64, cpu: UInt64, source: UInt64, target: UInt64
) -> UInt64 {
  switch index {
  case 0: return event
  case 1: return thread
  case 2: return cpu
  case 3: return source
  case 4: return target
  case 5...31: return 0x6463_6261_5958_5700 | index
  default: return 0
  }
}

private func widePartialMatches(
  _ storage: UnsafeMutableRawBufferPointer, record: UInt64, thread: UInt64
) -> Bool {
  let base = record &* 9
  var byte: UInt64 = 0
  while byte < 8 {
    if storage[Int(base &+ byte)] != UInt8((thread >> (byte &* 8)) & 255) { return false }
    byte &+= 1
  }
  return storage[Int(base &+ 8)] == 0x5a
}

private func wideMaximumMatches(
  _ storage: UnsafeMutableRawBufferPointer, record: UInt64, event: UInt64, thread: UInt64,
  cpu: UInt64, source: UInt64, target: UInt64
) -> Bool {
  let base = record &* 256
  var word: UInt64 = 0
  while word < 32 {
    let expected = wideMaximumWord(
      word, event: event, thread: thread, cpu: cpu, source: source, target: target)
    var byte: UInt64 = 0
    while byte < 8 {
      if storage[Int(base &+ word &* 8 &+ byte)] != UInt8((expected >> (byte &* 8)) & 255) {
        return false
      }
      byte &+= 1
    }
    word &+= 1
  }
  return true
}

private func wideFilledRecordsMatch(
  _ maps: WideMaps, firstThread: UInt64, event: UInt64, cpu: UInt64, source: UInt64,
  target: UInt64
) -> Bool {
  var record: UInt64 = 0
  while record < 64 {
    let thread = firstThread &+ record
    if !widePartialMatches(maps.partialBytes, record: record, thread: thread)
      || !wideMaximumMatches(
        maps.maximumBytes, record: record, event: event, thread: thread, cpu: cpu,
        source: source, target: target)
    {
      return false
    }
    record &+= 1
  }
  return true
}

/// Native execution of `probes/wide.swift`: the distinct wide helper is
/// reached through the compiled text and helper vector, carries a partial
/// final word without padding writes, publishes the format's maximum record
/// byte for byte, drops rather than overwrites an unconsumed record and can
/// reuse the slot only after the consumer tail moves.
private func nativeWideRings(_ checks: inout Observations, _ blocks: inout Blocks) {
  guard let maps = WideMaps(&blocks), let text = mapWide(&blocks),
    let image = loaded(&blocks, text, hook: .scheduler, maps: maps.bound)
  else {
    checks.fail("the wide-ring probe and its maps are set up")
    return
  }

  let firstEvent = ProbeSchedulerEvent.migration.rawValue
  let firstThread: UInt64 = 0x4142_4344_4546_4748
  let firstCpu: UInt64 = 1
  let firstSource: UInt64 = 2
  let firstTarget: UInt64 = 3
  let firstContext = ProbeContext.scheduler(
    .migration, thread: firstThread, cpu: firstCpu, sourceCPU: firstSource,
    targetCPU: firstTarget)
  let firstHit = hit(image, cpu: firstCpu, firstContext)
  checks.expect(firstHit == noVerdict, "the compiled wide-ring probe completes with no verdict")
  checks.expect(
    maps.partialHead.pointee.load(ordering: .acquiring) == 1
      && maps.maximumHead.pointee.load(ordering: .acquiring) == 1
      && maps.partialRing.pointee.head == 1 && maps.maximumRing.pointee.head == 1,
    "both wide rings publish their first complete record")
  checks.expect(
    widePartialMatches(maps.partialBytes, record: 0, thread: firstThread),
    "a nine-byte record copies exactly eight context bytes and the low byte of its final word")
  checks.expect(
    wideMaximumMatches(
      maps.maximumBytes, record: 0, event: firstEvent, thread: firstThread, cpu: firstCpu,
      source: firstSource, target: firstTarget),
    "a 256-byte record copies all thirty-two little-endian words in order")

  var fill: UInt64 = 1
  var filled = true
  while fill < 64 {
    let fillContext = ProbeContext.scheduler(
      .migration, thread: firstThread &+ fill, cpu: firstCpu, sourceCPU: firstSource,
      targetCPU: firstTarget)
    if hit(image, cpu: firstCpu, fillContext) != noVerdict { filled = false }
    fill &+= 1
  }
  checks.expect(
    filled && maps.partialHead.pointee.load(ordering: .acquiring) == 64
      && maps.maximumHead.pointee.load(ordering: .acquiring) == 64,
    "the wide rings fill exactly to their minimum valid capacity")

  let secondEvent = ProbeSchedulerEvent.contextSwitch.rawValue
  let secondThread: UInt64 = 0x5152_5354_5556_5758
  let secondCpu: UInt64 = 0
  let secondSource: UInt64 = 3
  let secondTarget: UInt64 = 2
  let secondContext = ProbeContext.scheduler(
    .contextSwitch, thread: secondThread, cpu: secondCpu, sourceCPU: secondSource,
    targetCPU: secondTarget)
  let fullHit = hit(image, cpu: secondCpu, secondContext)
  checks.expect(fullHit == noVerdict, "a full-ring wide emission is an answer, not a helper fault")
  checks.expect(
    maps.partialHead.pointee.load(ordering: .acquiring) == 64
      && maps.maximumHead.pointee.load(ordering: .acquiring) == 64
      && maps.partialRing.pointee.dropped == 1 && maps.maximumRing.pointee.dropped == 1,
    "a full wide ring drops the new record, counts it and publishes no head")
  checks.expect(
    wideFilledRecordsMatch(
      maps, firstThread: firstThread, event: firstEvent, cpu: firstCpu, source: firstSource,
      target: firstTarget),
    "a full wide ring overwrites none of its unconsumed records")

  maps.partialTail.pointee.store(64, ordering: .releasing)
  maps.maximumTail.pointee.store(64, ordering: .releasing)
  let reusedHit = hit(image, cpu: secondCpu, secondContext)
  checks.expect(reusedHit == noVerdict, "the wide-ring probe completes again after consumption")
  checks.expect(
    maps.partialHead.pointee.load(ordering: .acquiring) == 65
      && maps.maximumHead.pointee.load(ordering: .acquiring) == 65
      && maps.partialRing.pointee.dropped == 1 && maps.maximumRing.pointee.dropped == 1,
    "a released wide-ring slot accepts exactly one replacement record")
  checks.expect(
    widePartialMatches(maps.partialBytes, record: 0, thread: secondThread)
      && wideMaximumMatches(
        maps.maximumBytes, record: 0, event: secondEvent, thread: secondThread, cpu: secondCpu,
        source: secondSource, target: secondTarget),
    "a reused wide-ring slot carries only the replacement record")
  checks.expect(maps.guardsIntact, "wide emission writes no byte outside either exact ring record")
}

/// Per-processor results of the concurrent part.
private struct ActorTally {
  var emitted: UInt64 = 0
  var refused: UInt64 = 0
  var consumed: UInt64 = 0
  var misordered: UInt64 = 0
  var lastValue = InlineArray<8, UInt64>(repeating: UInt64.max)
}

private func concurrentMaps(_ checks: inout Observations, _ blocks: inout Blocks, actors: Int) {
  let actors = min(actors, Int(kernelCpus))
  guard actors > 0, let maps = TallyMaps(&blocks),
    let made = ProbeRingConsumer(shape: ringShape)
  else {
    checks.fail("the maps of the concurrent part are set up")
    return
  }
  let consumer = blocks.place(made)
  let tallies = blocks.take(
    actors &* MemoryLayout<ActorTally>.stride, alignment: MemoryLayout<ActorTally>.alignment
  ).baseAddress!.bindMemory(to: ActorTally.self, capacity: actors)
  var index = 0
  while index < actors {
    (tallies + index).initialize(to: ActorTally())
    index &+= 1
  }
  let each: UInt64 = 2000

  /// Processor 0 is also the session: it takes what is in the ring and
  /// checks each producer's records arrive in the order it emitted them.
  func consume() {
    while true {
      let result = consumer.pointee.step(
        head: maps.head.pointee.load(ordering: .acquiring),
        copyByte: { slot, byte in
          slot < ringShape.capacity && byte < 24 ? maps.ringBytes[Int(slot &* 24 &+ byte)] : nil
        },
        sink: { _, read in
          var producer: UInt64 = 0
          var sequence: UInt64 = 0
          var byte: UInt64 = 0
          while byte < 8 {
            producer |= UInt64(read(byte)) << (byte &* 8)
            sequence |= UInt64(read(8 &+ byte)) << (byte &* 8)
            byte &+= 1
          }
          if producer < UInt64(actors) {
            if sequence != tallies[Int(producer)].consumed { tallies[0].misordered &+= 1 }
            tallies[Int(producer)].consumed &+= 1
          } else {
            tallies[0].misordered &+= 1
          }
          return true
        },
        releaseTail: { maps.tail.pointee.store($0, ordering: .releasing) })
      if result != .progress {
        if result != .empty { tallies[0].misordered &+= 1 }
        return
      }
    }
  }

  guestConcurrently(actors: actors) { actor in
    let cpu = UInt64(actor)
    guard var frame = ProbeHelperFrame(hook: .scheduler, cpu: cpu, maps: maps.bound) else {
      tallies[actor].misordered &+= 1
      return
    }
    var round: UInt64 = 0
    while round < each {
      // This CPU's element of the per-CPU array.
      frame.mapStore(1, 6, 0, 8, frame.mapLoad(1, 6, 0, 8) &+ 1)
      // Keys of this processor's own in the shared hash table.
      let key = round % 8
      if frame.hashInsert(2, cpu << 32 | key, round) == 1 {
        tallies[actor].lastValue[Int(key)] = round
      }
      // A record to the shared ring.
      if frame.ringEmit(3, 3, cpu, tallies[actor].emitted, round, 0) == 1 {
        tallies[actor].emitted &+= 1
      } else {
        tallies[actor].refused &+= 1
      }
      if actor == 0 { consume() }
      round &+= 1
    }
  }
  consume()

  var perCpuExact = true
  var accounted = true
  var delivered = true
  var hashHeld = true
  var emitted: UInt64 = 0
  index = 0
  while index < actors {
    let tally = tallies[index]
    if tally.emitted &+ tally.refused != each { accounted = false }
    if tally.consumed != tally.emitted { delivered = false }
    emitted &+= tally.emitted
    if var frame = ProbeHelperFrame(hook: .scheduler, cpu: UInt64(index), maps: maps.bound) {
      if frame.mapLoad(1, 6, 0, 8) != each { perCpuExact = false }
      var key: UInt64 = 0
      while key < 8 {
        let stored = frame.hashLookup(2, UInt64(index) << 32 | key, UInt64.max)
        if stored != tally.lastValue[Int(key)] { hashHeld = false }
        key &+= 1
      }
    } else {
      perCpuExact = false
    }
    index &+= 1
  }
  checks.expect(
    perCpuExact, "processors storing to a per-CPU array at once each see only their own element")
  checks.expect(
    hashHeld && maps.hash.pointee.canonicallyEncoded(),
    "a hash table written from every processor at once holds each key's last accepted value")
  checks.expect(
    accounted && delivered && tallies[0].misordered == 0
      && maps.head.pointee.load(ordering: .acquiring) == emitted
      && emitted > ringShape.capacity,
    "a ring written from every processor at once delivers each accepted record once, in order")
  checks.expect(maps.guardsIntact, "no map wrote outside its storage under concurrent use")
}

private func mapsAndRings(_ checks: inout Observations, actors: Int) {
  var blocks = Blocks()
  defer {
    dispatcher = nil
    blocks.release()
  }
  guard checks.expect(installDispatcher(&blocks), "the probe dispatcher is built") else { return }
  fixedCapacities(&checks, &blocks)
  nativeTally(&checks, &blocks)
  nativeWideRings(&checks, &blocks)
  concurrentMaps(&checks, &blocks, actors: actors)
  checks.completeSegment(0)
}

// MARK: probes.helper-isolation

/// A packet its owner gives out only through bounded reads, and what was
/// asked of it.
private struct OwnedPacket {
  var bytes = InlineArray<40, UInt8>(repeating: 0)
  var length: UInt64 = 40
  var reads: UInt64 = 0
  var furthest: UInt64 = 0
}

private let readOwnedPacket: ProbePacket.Reader = { owner, index, width, value in
  let packet = UnsafeMutablePointer(mutating: owner.assumingMemoryBound(to: OwnedPacket.self))
  packet.pointee.reads &+= 1
  guard index <= packet.pointee.length, width <= packet.pointee.length &- index else {
    return false
  }
  if index &+ width > packet.pointee.furthest { packet.pointee.furthest = index &+ width }
  var result: UInt64 = 0
  var byte: UInt64 = 0
  while byte < width {
    result = result << 8 | UInt64(packet.pointee.bytes[Int(index &+ byte)])
    byte &+= 1
  }
  value.pointee = result
  return true
}

private func helperIsolation(_ checks: inout Observations) {
  var blocks = Blocks()
  defer {
    dispatcher = nil
    blocks.release()
  }
  guard checks.expect(installDispatcher(&blocks), "the probe dispatcher is built"),
    let maps = TallyMaps(&blocks), let policy = FilterPolicyMaps(&blocks),
    let tally = mapTally(&blocks), let filter = mapGuard(&blocks),
    let tracing = loaded(&blocks, tally, hook: .scheduler, maps: maps.bound),
    let filtering = loaded(&blocks, filter, hook: .packet, maps: policy.bound)
  else {
    checks.fail("the probes and their maps are set up")
    return
  }

  // The helper vector holds the helpers' entries, the frame-check guard and
  // failure entry, and nothing else.
  var vectorExact = true
  var slot: UInt64 = 0
  while slot < ProbeHelperVector.pageBytes / 8 {
    let word = filter.vector.loadUnaligned(fromByteOffset: Int(slot &* 8), as: UInt64.self)
    if let helper = ProbeHelper(rawValue: slot) {
      if word == 0 || word != probeHelperEntryAddress(helper) { vectorExact = false }
    } else if slot == ProbeHelperVector.guardSlot {
      if word != probeVectorStackGuard { vectorExact = false }
    } else if slot == ProbeHelperVector.failureSlot {
      if word != probeVectorStackFailure { vectorExact = false }
    } else if word != 0 {
      vectorExact = false
    }
    slot &+= 1
  }
  checks.expect(
    vectorExact,
    "the helper vector holds each helper and frame-check entry exactly and is otherwise zero")
  let page = blocks.take(Int(ProbeHelperVector.pageBytes))
  checks.expect(
    !ProbeHelperVector.fill(
      page, stackGuard: probeVectorStackGuard, stackFailure: probeVectorStackFailure,
      entry: { $0 == .ringEmit ? 0 : 1 })
      && !ProbeHelperVector.fill(
        UnsafeMutableRawBufferPointer(rebasing: page[0..<64]),
        stackGuard: probeVectorStackGuard, stackFailure: probeVectorStackFailure,
        entry: { _ in 1 }),
    "a vector with a helper missing, or of another size, is not filled")

  // The compiled filter decides from its context lanes and the packet.
  let packet = blocks.place(OwnedPacket())
  func verdict(
    direction: ProbePacketDirection = .ingress, version: UInt8 = 4, proto: UInt8 = 6,
    port: UInt16 = 443, length: UInt64 = 40, flow: UInt64 = 0x12_3456, owned: Bool = false,
    cpu: UInt64 = 1, image: UInt64? = nil
  ) -> UInt64 {
    packet.pointee.bytes = .init(repeating: 0)
    packet.pointee.bytes[0] = version << 4 | 5
    packet.pointee.bytes[9] = proto
    packet.pointee.bytes[22] = UInt8(port >> 8)
    packet.pointee.bytes[23] = UInt8(port & 255)
    packet.pointee.length = length
    let context = ProbeContext.packet(
      interface: 2, direction: direction, byteCount: length, transportProtocol: UInt64(proto),
      flow: flow)
    if owned {
      return hit(
        image ?? filtering, cpu: cpu, context,
        packet: ProbePacket(owner: UnsafeRawPointer(packet), reader: readOwnedPacket))
    }
    return withUnsafeBytes(of: &packet.pointee.bytes) { bytes in
      hit(
        image ?? filtering, cpu: cpu, context,
        packet: ProbePacket(bytes: UnsafeRawBufferPointer(rebasing: bytes[0..<Int(length)])))
    }
  }
  let pass = ProbeNativeVerdict.encode(.pass) ?? .max
  let drop = ProbeNativeVerdict.encode(.drop) ?? .max
  checks.expect(
    verdict() == ProbeNativeVerdict.encode(.mark(0x3456)) && verdict(port: 80) == pass
      && verdict(proto: 17) == drop && verdict(version: 6, proto: 17) == pass,
    "the compiled filter's verdict follows the packet bytes it reads")
  checks.expect(
    verdict(direction: .egress, proto: 17) == pass && verdict(flow: 0xabcd_0007)
      == ProbeNativeVerdict.encode(.mark(7)),
    "the compiled filter's verdict follows its hook's context lanes")
  // The filter's second declared array is per CPU. CPU zero and one differ
  // before the first hit, so identical packets can only answer differently
  // when the helper selects the copy of the CPU the hit runs on.
  checks.expect(
    policy.localPolicy(cpu: 0) == 0 && policy.localPolicy(cpu: 1) == 1
      && verdict(proto: 17, port: 80, cpu: 1) == drop
      && verdict(proto: 17, port: 80, cpu: 0) == pass,
    "the compiled filter reads the per-CPU lookup copy of the CPU it runs on")
  // Rewriting the owner state then makes every kernel CPU the disabled one in
  // turn. A hit on that CPU passes the otherwise dropped packet while a hit
  // on an enabled CPU still drops it, so no shared, first or truncated copy
  // can satisfy the check.
  var everyCpuCopyExact = true
  var selected: UInt64 = 0
  var cpu: UInt64 = 0
  while selected < kernelCpus {
    cpu = 0
    while cpu < kernelCpus {
      policy.setLocalPolicy(1, cpu: cpu)
      cpu &+= 1
    }
    policy.setLocalPolicy(0, cpu: selected)
    let other: UInt64 = selected == 0 ? 1 : 0
    if policy.localPolicy(cpu: selected) != 0 || policy.localPolicy(cpu: other) != 1
      || verdict(proto: 17, port: 80, cpu: selected) != pass
      || verdict(proto: 17, port: 80, cpu: other) != drop
    {
      everyCpuCopyExact = false
    }
    selected &+= 1
  }
  cpu = 0
  while cpu < kernelCpus {
    policy.setLocalPolicy(1, cpu: cpu)
    cpu &+= 1
  }
  policy.setLocalPolicy(0, cpu: 0)
  checks.expect(
    everyCpuCopyExact && verdict(proto: 17, port: 80, cpu: 1) == drop
      && verdict(proto: 17, port: 80, cpu: 0) == pass,
    "the compiled filter reads current bytes of each hit CPU's own lookup copy")
  // The filter's declared array is live owner-filled lookup state. Rewriting
  // its filtered protocol changes later native hits exactly, with no probe
  // store or mutation helper involved.
  checks.expect(policy.policy() == 17, "the filter policy map starts with protocol 17")
  policy.setPolicy(6)
  let tcpFiltered = verdict() == drop && verdict(proto: 17, port: 80) == pass
  policy.setPolicy(17)
  checks.expect(
    tcpFiltered && verdict(proto: 17, port: 80) == drop,
    "the compiled filter reads the current bytes of its declared lookup array")
  checks.expect(
    verdict(length: 23) == pass && verdict(proto: 17, length: 9) == pass,
    "a read past the packet's end gives zero, never the bytes that follow")

  // A packet reaches the probe only through the bounded reads of its owner.
  packet.pointee.reads = 0
  packet.pointee.furthest = 0
  let viaOwner = verdict(owned: true)
  let reads = packet.pointee.reads
  checks.expect(
    viaOwner == ProbeNativeVerdict.encode(.mark(0x3456)) && reads == 3
      && packet.pointee.furthest == 24,
    "the filter gets the packet only through the reads it makes of the packet's owner")
  packet.pointee.reads = 0
  let egress = verdict(direction: .egress, owned: true)
  checks.expect(egress == pass && packet.pointee.reads == 0, "a hit that reads nothing reads nothing")

  // An image is entered only with its own hook family's context.
  let failed = ProbeNativeVerdict.failed
  packet.pointee.reads = 0
  let scheduler = schedulerContext(event: 1, thread: 1, cpu: 1, target: 1)
  let wrongContext = hit(
    filtering, cpu: 1, scheduler,
    packet: ProbePacket(owner: UnsafeRawPointer(packet), reader: readOwnedPacket))
  let packetContext = ProbeContext.packet(
    interface: 2, direction: .ingress, byteCount: 40, transportProtocol: 6, flow: 1)
  checks.expect(
    wrongContext == failed && packet.pointee.reads == 0 && hit(tracing, cpu: 1, packetContext)
      == failed && maps.untouched,
    "an image is not entered with another hook family's context")
  checks.expect(
    hit(tracing, cpu: kernelCpus, scheduler) == failed && maps.untouched,
    "an image is not entered on a CPU the dispatcher has no slot for")

  // A helper the hook does not have fails the hit: the filter's text as a
  // scheduler probe reads the packet, the tracing text as a packet filter
  // writes maps.
  packet.pointee.reads = 0
  if let misfiled = loaded(&blocks, filter, hook: .scheduler, maps: noMaps),
    let overreaching = loaded(&blocks, tally, hook: .packet, maps: maps.bound)
  {
    checks.expect(
      hit(
        misfiled, cpu: 1, scheduler,
        packet: ProbePacket(owner: UnsafeRawPointer(packet), reader: readOwnedPacket)) == failed
        && packet.pointee.reads == 0,
      "a packet read from a hook that has no packet fails the hit and reads nothing")
    checks.expect(
      hit(overreaching, cpu: 1, packetContext) == failed && maps.untouched,
      "a map or ring write from a filter hook fails the hit and writes nothing")
  } else {
    checks.fail("the misfiled images are loaded")
  }

  // A map the attachment does not bind, or binds as another kind, is not
  // reached.
  if let unbound = loaded(&blocks, tally, hook: .scheduler, maps: noMaps),
    let other = TallyMaps(&blocks)
  {
    let shuffled = blocks.take(
      4 &* MemoryLayout<ProbeMapBinding>.stride, alignment: MemoryLayout<ProbeMapBinding>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapBinding.self, capacity: 4)
    var index = 0
    while index < 4 {
      (shuffled + index).initialize(to: other.bindings[3 &- index])
      index &+= 1
    }
    let migration = schedulerContext(event: 3, thread: 77, cpu: 1, target: 2)
    checks.expect(
      hit(unbound, cpu: 1, migration) == failed && maps.untouched,
      "a probe whose attachment binds no maps reaches none")
    if let crossed = loaded(
      &blocks, tally, hook: .scheduler, maps: UnsafeBufferPointer(start: shuffled, count: 4))
    {
      checks.expect(
        hit(crossed, cpu: 1, migration) == failed && other.untouched && other.guardsIntact,
        "a helper given a map of another kind fails the hit and writes nothing")
    } else {
      checks.fail("the crossed image is loaded")
    }
  } else {
    checks.fail("the unbound image is loaded")
  }

  // The kernel's bounds hold whatever the image was verified against: the
  // tracing text over an array of 8 elements instead of its declared 64.
  if let small = TallyMaps(
    &blocks, array: ProbeMapShape(kind: .arrayMap, capacity: 8, elementSize: 8)),
    let narrowed = loaded(&blocks, tally, hook: .scheduler, maps: small.bound)
  {
    let inside = hit(narrowed, cpu: 2, schedulerContext(event: 1, thread: 64 &+ 5, cpu: 2, target: 2))
    let stored = small.arrayBytes.loadUnaligned(fromByteOffset: 5 &* 8, as: UInt64.self)
    let outside = hit(
      narrowed, cpu: 2, schedulerContext(event: 1, thread: 64 &+ 9, cpu: 2, target: 2))
    checks.expect(
      inside == noVerdict && stored == 1, "an element inside the bound map is stored")
    checks.expect(
      outside == failed && small.guardsIntact
        && small.arrayBytes.loadUnaligned(fromByteOffset: 5 &* 8, as: UInt64.self) == 1,
      "an element past the bound map's capacity fails the hit and stores nothing")
  } else {
    checks.fail("the narrowed image is loaded")
  }

  // The helper entries act only for a running hit.
  let lanes = blocks.words(8)
  tarwinProbeMapStore(0, 3, 0, 8, 99)
  let outsideHit =
    tarwinProbeMapLoad(0, 3, 0, 8) == 0 && tarwinProbeHashInsert(2, 5, 6) == 0
    && tarwinProbeRingEmit(3, 3, 1, 2, 3, 0) == 0 && tarwinProbePacketRead(0, 1) == 0
  checks.expect(
    outsideHit && maps.untouched && lanes[0] == 0,
    "a helper entry reached with no hit running does nothing")

  // After every refused hit the probes still run to their verdicts.
  let after = hit(tracing, cpu: 3, schedulerContext(event: 3, thread: 1007, cpu: 3, target: 0))
  checks.expect(
    after == noVerdict && maps.ring.pointee.head == 1 && maps.ringWord(slot: 0, word: 0) == 1007
      && maps.ringWord(slot: 0, word: 1) == 3 && maps.ringWord(slot: 0, word: 2) == 0
      && verdict(proto: 17) == drop,
    "after the refused hits both probes still run to their verdicts")
  checks.expect(
    maps.guardsIntact && policy.guardsIntact, "no hit wrote outside a map's storage")
  checks.completeSegment(0)
}

// MARK: probes.hook.*

private let seenShape = ProbeMapShape(kind: .arrayMap, capacity: 16, elementSize: 8)
private let sessionShape = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 32)

/// The two maps `probes/record.swift` declares.
private struct RecordMaps {
  let seen: UnsafeMutableRawBufferPointer
  let session: UnsafeMutableRawBufferPointer
  let ring: UnsafeMutablePointer<ProbeRingMap>
  let head: UnsafeMutablePointer<Atomic<UInt64>>
  let bindings: UnsafeMutablePointer<ProbeMapBinding>

  init?(_ blocks: inout Blocks) {
    guard let seenPlan = ProbeMapBackingPlan(shape: seenShape, cpus: kernelCpus, byteQuota: 1 << 16),
      let sessionPlan = ProbeMapBackingPlan(
        shape: sessionShape, cpus: kernelCpus, byteQuota: 1 << 16)
    else { return nil }
    seen = blocks.guarded(Int(seenPlan.bytes))
    session = blocks.guarded(Int(sessionPlan.bytes))
    guard
      let seenMap = ProbeElementMap(
        shape: seenShape, cpus: kernelCpus, byteQuota: seenPlan.bytes, slots: seen),
      let sessionMap = ProbeRingMap(
        shape: sessionShape, byteQuota: sessionPlan.bytes, slots: session)
    else { return nil }
    ring = blocks.place(sessionMap)
    head = blocks.place(Atomic<UInt64>(0))
    let tail = blocks.place(Atomic<UInt64>(0))
    let locks = blocks.take(
      2 &* MemoryLayout<ProbeMapLock>.stride, alignment: MemoryLayout<ProbeMapLock>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapLock.self, capacity: 2)
    locks.initialize(to: ProbeMapLock())
    (locks + 1).initialize(to: ProbeMapLock())
    bindings = blocks.take(
      2 &* MemoryLayout<ProbeMapBinding>.stride, alignment: MemoryLayout<ProbeMapBinding>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapBinding.self, capacity: 2)
    bindings.initialize(
      to: ProbeMapBinding(map: .elements(blocks.place(seenMap)), lock: UnsafePointer(locks)))
    (bindings + 1).initialize(
      to: ProbeMapBinding(
        map: .ring(ring, head: UnsafePointer(head), tail: UnsafePointer(tail)),
        lock: UnsafePointer(locks + 1)))
  }

  var bound: UnsafeBufferPointer<ProbeMapBinding> {
    UnsafeBufferPointer(start: bindings, count: 2)
  }

  func word(_ element: Int) -> UInt64 {
    seen.loadUnaligned(fromByteOffset: element &* 8, as: UInt64.self)
  }

  func sent(_ record: UInt64, _ word: Int) -> UInt64 {
    session.loadUnaligned(fromByteOffset: Int(record) &* 32 &+ word &* 8, as: UInt64.self)
  }

  var published: UInt64 { head.pointee.load(ordering: .acquiring) }
}

/// What the hits at one observing hook showed.
private struct Observed {
  var ready = true
  var completed = true
  var lanes = true
  var records = true
  var foreign = true
  var unrepresentable = true
  var detached = true
  var contained = true

  mutating func report(_ checks: inout Observations) {
    guard checks.expect(ready, "the compiled probe is armed at the hook's point") else { return }
    checks.expect(completed, "every hit runs the probe inside its verified cost, with no verdict")
    checks.expect(lanes, "the probe sees exactly the lanes of the site's context")
    checks.expect(records, "each hit sends one record to the session, in the order of the hits")
    checks.expect(
      foreign, "a context of another hook family is a counted failed hit that enters nothing")
    checks.expect(
      unrepresentable, "a site with no representable context is a counted failed hit")
    checks.expect(detached, "once the point is drained a hit builds no context and runs nothing")
    checks.expect(contained, "the probe wrote nothing outside its maps")
  }
}

private func isNone(_ result: ProbeHitResult) -> Bool {
  if case .completed(.none) = result { return true }
  return false
}

private func isInactive(_ result: ProbeHitResult) -> Bool {
  if case .inactive = result { return true }
  return false
}

private func isWrongHook(_ result: ProbeHitResult) -> Bool {
  if case .wrongHook = result { return true }
  return false
}

private func isBudgetExceeded(_ result: ProbeHitResult) -> Bool {
  if case .budgetExceeded = result { return true }
  return false
}

/// Arms the compiled record probe of `hook` at a hook point of that family
/// and hits it with `count` contexts of the site; `context(n)` is the n-th.
/// The point is armed with the cost the verifier proved. The instruction
/// meter is the case's counter: it charges each hit exactly that cost, the
/// most the point admits.
private func observe(
  _ observed: inout Observed, _ blocks: inout Blocks, _ which: Compiled, hook: ProbeHook,
  count: Int, context: (Int) -> ProbeContext?, foreign: ProbeContext
) {
  guard let maps = RecordMaps(&blocks), let text = mapText(&blocks, which),
    let image = loaded(&blocks, text, hook: hook, maps: maps.bound), let dispatcher,
    let made = ProbeHookPoint(identifier: UInt64(which.rawValue) &+ 1, hook: hook)
  else {
    observed.ready = false
    return
  }
  let point = blocks.place(made)
  let cost = which.probe.cost
  guard point.pointee.claim(image: image), point.pointee.arm(image: image, worstCaseCost: cost),
    point.pointee.armed
  else {
    observed.ready = false
    return
  }
  var meter: UInt64 = 0
  let laneCount = Int(ProbeContextLayout.lanes(for: hook))
  var index = 0
  while index < count {
    let cpu = UInt64(index) % kernelCpus
    actingCpu = cpu
    let result = point.pointee.hit(
      cpu: cpu, context: { context(index) },
      meter: {
        meter &+= cost
        return meter
      },
      enter: { image, lanes in dispatcher.pointee.enter(image: image, cpu: cpu, context: lanes) })
    if !isNone(result) { observed.completed = false }
    if let expected = context(index) {
      expected.withLanes { expected in
        var lane = 0
        while lane < 15 {
          let want = lane < laneCount ? expected[lane] : 0
          if maps.word(lane) != want { observed.lanes = false }
          lane &+= 1
        }
        if maps.published != UInt64(index) &+ 1 {
          observed.records = false
        } else {
          var word = 0
          while word < 4 {
            if maps.sent(UInt64(index), word) != expected[word] { observed.records = false }
            word &+= 1
          }
        }
      }
    } else {
      observed.ready = false
    }
    if maps.word(15) != UInt64(index) &+ 1 { observed.lanes = false }
    index &+= 1
  }
  if point.pointee.failureCount != 0 { observed.completed = false }

  // Another family's context, and no context at all.
  let hits = maps.word(15)
  let other = point.pointee.hit(
    cpu: 0, context: { foreign }, meter: { 0 },
    enter: { image, lanes in dispatcher.pointee.enter(image: image, cpu: 0, context: lanes) })
  if !isWrongHook(other) || point.pointee.failureCount != 1 || maps.word(15) != hits
    || maps.published != hits
  {
    observed.foreign = false
  }
  var entered = false
  let absent = point.pointee.hit(
    cpu: 0, context: { nil }, meter: { 0 },
    enter: { _, _ in
      entered = true
      return 0
    })
  if !isWrongHook(absent) || entered || point.pointee.failureCount != 2 || maps.word(15) != hits {
    observed.unrepresentable = false
  }

  // Detach: unpublish, drain, and the site is one load and one compare.
  var built = false
  if !point.pointee.unpublishAndDrain(image: image) || point.pointee.armed || point.pointee.owned {
    observed.detached = false
  }
  let after = point.pointee.hit(
    cpu: 0,
    context: {
      built = true
      return context(0)
    }, meter: { 0 },
    enter: { image, lanes in dispatcher.pointee.enter(image: image, cpu: 0, context: lanes) })
  if !isInactive(after) || built || maps.word(15) != hits || maps.published != hits {
    observed.detached = false
  }
  if !guardIntact(maps.seen) || !guardIntact(maps.session) { observed.contained = false }
}

private func hookCase(
  _ checks: inout Observations, _ body: (inout Observed, inout Blocks) -> Void
) {
  var blocks = Blocks()
  defer {
    dispatcher = nil
    blocks.release()
  }
  guard checks.expect(installDispatcher(&blocks), "the probe dispatcher is built") else { return }
  var observed = Observed()
  body(&observed, &blocks)
  observed.report(&checks)
}

private let foreignPacket = ProbeContext.packet(
  interface: 1, direction: .ingress, byteCount: 60, transportProtocol: 6, flow: 9)
private let foreignScheduler = ProbeContext.scheduler(
  .wakeUp, thread: 5, cpu: 1, sourceCPU: 1, targetCPU: 2)

private func tracepointHook(_ checks: inout Observations) {
  hookCase(&checks) { observed, blocks in
    // Records of every length a tracepoint context carries, longest first so
    // a shorter record shows its unused words as zero.
    observe(
      &observed, &blocks, .tracepoint, hook: .tracepoint, count: 20,
      context: { n in
        ProbeContext.tracepoint(wordCount: UInt64(4 &- n % 5)) { word in
          0x7000 &+ UInt64(n) &* 16 &+ word
        }
      }, foreign: foreignScheduler)
  }
  // A record longer than the context carries is not truncated into one.
  checks.expect(
    ProbeContext.tracepoint(wordCount: 5, word: { $0 }) == nil,
    "a tracepoint record longer than four words has no context")
  checks.completeSegment(0)
}

private func functionHook(_ checks: inout Observations) {
  hookCase(&checks) { observed, blocks in
    observe(
      &observed, &blocks, .entry, hook: .entry, count: 21,
      context: { n in
        ProbeContext.functionEntry(argumentCount: UInt64(6 &- n % 7)) { argument in
          0xa000 &+ UInt64(n) &* 16 &+ argument
        }
      }, foreign: foreignScheduler)
    observe(
      &observed, &blocks, .exit, hook: .exit, count: 21,
      context: { n in
        ProbeContext.functionExit(
          argumentCount: UInt64(6 &- n % 7),
          argument: { argument in 0xb000 &+ UInt64(n) &* 16 &+ argument },
          result: 0xffff_0000 &+ UInt64(n))
      },
      // An entry context does not reach an exit probe.
      foreign: ProbeContext.functionEntry(argumentCount: 1, argument: { _ in 1 })
        ?? foreignScheduler)
  }
  checks.expect(
    ProbeContext.functionEntry(argumentCount: 7, argument: { $0 }) == nil
      && ProbeContext.functionExit(argumentCount: 7, argument: { $0 }, result: 0) == nil,
    "a function with more than six integer arguments has no context")
  checks.completeSegment(0)
}

private func schedulerHook(_ checks: inout Observations) {
  hookCase(&checks) { observed, blocks in
    observe(
      &observed, &blocks, .scheduler, hook: .scheduler, count: 24,
      context: { n in
        let cpu = UInt64(n) % kernelCpus
        switch n % 3 {
        case 0:
          return ProbeContext.scheduler(
            .contextSwitch, thread: 0x100 &+ UInt64(n), cpu: cpu, sourceCPU: cpu, targetCPU: cpu)
        case 1:
          return ProbeContext.scheduler(
            .wakeUp, thread: 0x200 &+ UInt64(n), cpu: cpu, sourceCPU: cpu,
            targetCPU: (cpu &+ 1) % kernelCpus)
        default:
          return ProbeContext.scheduler(
            .migration, thread: 0x300 &+ UInt64(n), cpu: cpu, sourceCPU: (cpu &+ 2) % kernelCpus,
            targetCPU: (cpu &+ 3) % kernelCpus)
        }
      }, foreign: foreignPacket)
  }
  checks.completeSegment(0)
}

private func systemCallHook(_ checks: inout Observations) {
  hookCase(&checks) { observed, blocks in
    observe(
      &observed, &blocks, .sysEnter, hook: .sysEnter, count: 16,
      context: { n in
        ProbeContext.systemCallEntry(number: 3 &+ UInt64(n)) { argument in
          0xc000 &+ UInt64(n) &* 16 &+ argument
        }
      }, foreign: foreignScheduler)
    observe(
      &observed, &blocks, .sysExit, hook: .sysExit, count: 16,
      context: { n in
        ProbeContext.systemCallExit(
          number: 3 &+ UInt64(n),
          argument: { argument in 0xd000 &+ UInt64(n) &* 16 &+ argument },
          status: UInt64(n % 4), detail: 0xe0 &+ UInt64(n), first: 0xf000 &+ UInt64(n),
          second: 0xf800 &+ UInt64(n))
      },
      // An entry context does not reach an exit probe.
      foreign: ProbeContext.systemCallEntry(number: 3, argument: { $0 }))
  }
  checks.completeSegment(0)
}

private func blockAndFileHook(_ checks: inout Observations) {
  hookCase(&checks) { observed, blocks in
    observe(
      &observed, &blocks, .block, hook: .block, count: 16,
      context: { n in
        ProbeContext.block(
          n % 2 == 0 ? .request : .completion, device: 2, request: 0x500 &+ UInt64(n / 2),
          firstBlock: UInt64(n / 2) &* 8, blockCount: 8, quality: UInt64(n % 3),
          status: n % 2 == 0 ? 0 : UInt64(n % 5))
      },
      // A file event does not reach a block probe.
      foreign: ProbeContext.file(
        .request, volume: 1, node: 2, request: 3, operation: 4, status: 0))
    observe(
      &observed, &blocks, .fileEvent, hook: .fileEvent, count: 16,
      context: { n in
        ProbeContext.file(
          n % 2 == 0 ? .request : .completion, volume: 4, node: 0x900 &+ UInt64(n / 2),
          request: 0x600 &+ UInt64(n / 2), operation: UInt64(n % 4),
          status: n % 2 == 0 ? 0 : UInt64(n % 3))
      },
      foreign: ProbeContext.block(
        .request, device: 1, request: 2, firstBlock: 3, blockCount: 4, quality: 0, status: 0))
  }
  checks.completeSegment(0)
}

private func auditHook(_ checks: inout Observations) {
  hookCase(&checks) { observed, blocks in
    observe(
      &observed, &blocks, .audit, hook: .audit, count: 18,
      context: { n in
        switch n % 3 {
        case 0:
          return ProbeContext.audit(
            .handleCreation, process: 0x40 &+ UInt64(n), object: 0x8000 &+ UInt64(n),
            right: 0b1011, result: 0)
        case 1:
          return ProbeContext.audit(
            .entitlementCheck, process: 0x40 &+ UInt64(n), object: 0, right: 0x77 &+ UInt64(n),
            result: UInt64(n % 2))
        default:
          return ProbeContext.audit(
            .processCreation, process: 0x40 &+ UInt64(n), object: 0x9000 &+ UInt64(n), right: 0,
            result: 0)
        }
      }, foreign: foreignPacket)
  }
  checks.completeSegment(0)
}

/// A filter image armed at a point of its family.
private func armed(
  _ blocks: inout Blocks, _ which: Compiled, hook: ProbeHook, identifier: UInt64,
  maps: UnsafeBufferPointer<ProbeMapBinding>
) -> (point: UnsafeMutablePointer<ProbeHookPoint>, image: UInt64)? {
  guard let text = mapText(&blocks, which),
    let image = loaded(&blocks, text, hook: hook, maps: maps),
    let made = ProbeHookPoint(identifier: identifier, hook: hook)
  else { return nil }
  let point = blocks.place(made)
  guard point.pointee.claim(image: image),
    point.pointee.arm(image: image, worstCaseCost: which.probe.cost)
  else { return nil }
  return (point, image)
}

private func packetHook(_ checks: inout Observations) {
  var blocks = Blocks()
  defer {
    dispatcher = nil
    blocks.release()
  }
  guard checks.expect(installDispatcher(&blocks), "the probe dispatcher is built"),
    let dispatcher, let (point, image) = armed(
      &blocks, .route, hook: .packet, identifier: 21, maps: noMaps)
  else {
    checks.fail("the compiled packet filter is armed at the hook's point")
    return
  }
  // Endpoints 1...8 resolve; the site checks a redirect's endpoint.
  func decide(
    interface: UInt64, direction: ProbePacketDirection = .ingress, bytes: UInt64 = 60,
    proto: UInt64 = 6, flow: UInt64 = 0, cpu: UInt64 = 0
  ) -> ProbePacketDecision {
    actingCpu = cpu
    return point.pointee.filterPacket(
      cpu: cpu,
      context: {
        ProbeContext.packet(
          interface: interface, direction: direction, byteCount: bytes, transportProtocol: proto,
          flow: flow)
      }, meter: { 0 },
      enter: { image, lanes in dispatcher.pointee.enter(image: image, cpu: cpu, context: lanes) },
      redirectEndpointValid: { $0 >= 1 && $0 <= 8 })
  }

  // probes/route.swift, restated, over every combination of its lanes.
  var agrees = true
  var seen = InlineArray<4, Bool>(repeating: false)
  var step: UInt64 = 0
  while step < 480 {
    let interface = 1 &+ step % 8
    let direction: ProbePacketDirection = step % 5 == 4 ? .egress : .ingress
    let bytes: UInt64 = step % 3 == 2 ? 9000 : 40 &+ step
    let proto: UInt64 = step % 4 == 3 ? 17 : 6
    let flow = step &* 0x9e37 &+ step / 7
    let expected: ProbePacketDecision
    if direction == .egress {
      expected = .pass
    } else if proto == 17 {
      expected = .drop
    } else if bytes > 1500 {
      expected = .redirect(interface)
    } else if flow & 1 == 1 {
      expected = .mark((flow >> 1) & 0xffff)
    } else {
      expected = .pass
    }
    let decision = decide(
      interface: interface, direction: direction, bytes: bytes, proto: proto, flow: flow,
      cpu: step % kernelCpus)
    if decision != expected { agrees = false }
    switch decision {
    case .pass: seen[0] = true
    case .drop: seen[1] = true
    case .redirect: seen[2] = true
    case .mark: seen[3] = true
    }
    step &+= 1
  }
  checks.expect(agrees, "the site does with each packet what the compiled filter's source says")
  checks.expect(
    seen[0] && seen[1] && seen[2] && seen[3] && point.pointee.failureCount == 0,
    "pass, drop, redirect and mark each come back from the compiled filter")

  // A redirect is only as good as its endpoint.
  let unresolved = decide(interface: 40, bytes: 9000)
  checks.expect(
    unresolved == .drop && point.pointee.failureCount == 1,
    "a redirect to an endpoint that does not resolve drops the packet and is counted")
  let nowhere = decide(interface: 0, bytes: 9000)
  checks.expect(
    nowhere == .drop && point.pointee.failureCount == 2,
    "a redirect to no endpoint drops the packet and is counted")

  // A hit that fails drops the packet.
  let failed = decide(interface: 1, cpu: kernelCpus)
  checks.expect(
    failed == .drop && point.pointee.failureCount == 3,
    "a hit that cannot run drops the packet and is counted")

  // No probe, no opinion.
  var built = false
  let drained = point.pointee.unpublishAndDrain(image: image)
  let unfiltered = point.pointee.filterPacket(
    cpu: 0,
    context: {
      built = true
      return nil
    }, meter: { 0 }, enter: { _, _ in 2 }, redirectEndpointValid: { _ in true })
  checks.expect(
    drained && unfiltered == .pass && !built && point.pointee.failureCount == 3,
    "with the filter detached the packet passes and no context is built")
  checks.completeSegment(0)
}

private func endpointHook(_ checks: inout Observations) {
  var blocks = Blocks()
  defer {
    dispatcher = nil
    blocks.release()
  }
  guard checks.expect(installDispatcher(&blocks), "the probe dispatcher is built"),
    let policy = EndpointPolicyMaps(&blocks),
    let dispatcher, let (point, image) = armed(
      &blocks, .deliver, hook: .endpoint, identifier: 22, maps: policy.bound)
  else {
    checks.fail("the compiled endpoint filter is armed at the hook's point")
    return
  }
  let payload = blocks.take(64)
  func delivers(
    _ point: UnsafeMutablePointer<ProbeHookPoint>, endpoint: UInt64, bytes: UInt64 = 60,
    proto: UInt64 = 6, flow: UInt64 = 0, first: UInt8 = 0x45, cpu: UInt64 = 0
  ) -> Bool {
    payload[0] = first
    actingCpu = cpu
    return point.pointee.filterEndpoint(
      cpu: cpu,
      context: {
        ProbeContext.endpoint(
          endpoint: endpoint, byteCount: bytes, transportProtocol: proto, flow: flow)
      }, meter: { 0 },
      enter: { image, lanes in
        dispatcher.pointee.enter(
          image: image, cpu: cpu, context: lanes,
          packet: ProbePacket(bytes: UnsafeRawBufferPointer(payload)))
      })
  }

  // probes/deliver.swift, restated, over every combination of its inputs.
  var agrees = true
  var delivered: UInt64 = 0
  var withheld: UInt64 = 0
  var step: UInt64 = 0
  while step < 480 {
    let endpoint = 7 &+ step % 4
    let bytes: UInt64 = step % 7 == 6 ? 1501 &+ step : 1500 &- step
    let proto: UInt64 = step % 3 == 2 ? 17 : 6
    let flow = step % 11 == 10 ? step << 8 | 0xff : step << 8 | (step % 0xff)
    let first: UInt8 = step % 13 == 12 ? 0 : 0x45
    let expected =
      !(proto == 17 && endpoint == 9) && bytes <= 1500 && flow & 0xff != 0xff && first != 0
    let got = delivers(
      point, endpoint: endpoint, bytes: bytes, proto: proto, flow: flow, first: first,
      cpu: step % kernelCpus)
    if got != expected { agrees = false }
    if got { delivered &+= 1 } else { withheld &+= 1 }
    step &+= 1
  }
  checks.expect(
    agrees, "the site delivers exactly the packets the compiled filter's source passes")
  checks.expect(
    delivered > 0 && withheld > 0 && point.pointee.failureCount == 0,
    "pass and drop each come back from the compiled filter")

  // Key 77 is live endpoint-service lookup state. The compiled filter reads
  // it on every hit; rewriting it outside the hit withholds and then restores
  // delivery exactly, without any mutation helper available to the filter.
  checks.expect(policy.blocked() == 0, "the endpoint policy table starts unblocked")
  let blockingWritten = policy.setBlocked(true)
  let blocked = blockingWritten && !delivers(point, endpoint: 7, bytes: 60, proto: 6, flow: 0)
  let restoringWritten = policy.setBlocked(false)
  checks.expect(
    blocked && restoringWritten
      && delivers(point, endpoint: 7, bytes: 60, proto: 6, flow: 0),
    "the compiled endpoint filter reads the current value of its declared hash lookup")
  checks.expect(
    point.pointee.failureCount == 0,
    "a lookup-driven endpoint drop is a verdict, not a probe failure")

  // The endpoint filter's second lookup map is per CPU. After the matrix,
  // which ran with delivery enabled everywhere, identical packets distinguish
  // CPU zero from CPU one only through the copy the hit's own CPU reads.
  policy.setLocalPolicy(0, cpu: 0)
  let initialLocalPolicyDistinct = policy.localPolicy(cpu: 0) == 0
    && policy.localPolicy(cpu: 1) == 1
  let cpu0Withheld = !delivers(point, endpoint: 7, bytes: 60, proto: 6, flow: 0, cpu: 0)
  let cpu1Delivered = delivers(point, endpoint: 7, bytes: 60, proto: 6, flow: 0, cpu: 1)
  // Rewriting the owner state then makes every kernel CPU the disabled one in
  // turn. The packet is withheld exactly on that CPU and delivered on an
  // enabled CPU, so no shared, first or truncated copy can satisfy the check.
  var everyCpuCopyExact = true
  var selected: UInt64 = 0
  var cpu: UInt64 = 0
  while selected < kernelCpus {
    cpu = 0
    while cpu < kernelCpus {
      policy.setLocalPolicy(1, cpu: cpu)
      cpu &+= 1
    }
    policy.setLocalPolicy(0, cpu: selected)
    let other: UInt64 = selected == 0 ? 1 : 0
    if policy.localPolicy(cpu: selected) != 0 || policy.localPolicy(cpu: other) != 1
      || delivers(point, endpoint: 7, bytes: 60, proto: 6, flow: 0, cpu: selected)
      || !delivers(point, endpoint: 7, bytes: 60, proto: 6, flow: 0, cpu: other)
    {
      everyCpuCopyExact = false
    }
    selected &+= 1
  }
  cpu = 0
  while cpu < kernelCpus {
    policy.setLocalPolicy(1, cpu: cpu)
    cpu &+= 1
  }
  checks.expect(
    initialLocalPolicyDistinct && cpu0Withheld && cpu1Delivered && everyCpuCopyExact
      && delivers(point, endpoint: 7, bytes: 60, proto: 6, flow: 0, cpu: 1),
    "the compiled endpoint filter reads current bytes of each hit CPU's own lookup copy")
  checks.expect(
    point.pointee.failureCount == 0,
    "a per-CPU lookup-driven endpoint drop is a verdict, not a probe failure")

  // A hit that fails does not deliver.
  checks.expect(
    !delivers(point, endpoint: 7, cpu: kernelCpus) && point.pointee.failureCount == 1,
    "a hit that cannot run withholds the packet and is counted")

  // An endpoint filter has two verdicts. The packet filter's text at an
  // endpoint point answers with a redirect, which is not one of them.
  if let (other, _) = armed(&blocks, .route, hook: .endpoint, identifier: 23, maps: noMaps) {
    let redirected = delivers(other, endpoint: 7, bytes: 1, proto: 9000, flow: 6)
    checks.expect(
      !redirected && other.pointee.failureCount == 1,
      "a verdict an endpoint filter does not have withholds the packet and is counted")
  } else {
    checks.fail("the packet filter's text is armed at an endpoint point")
  }

  var built = false
  let drained = point.pointee.unpublishAndDrain(image: image)
  let unfiltered = point.pointee.filterEndpoint(
    cpu: 0,
    context: {
      built = true
      return nil
    }, meter: { 0 }, enter: { _, _ in 2 })
  checks.expect(
    drained && unfiltered && !built,
    "with the filter detached the packet is delivered and no context is built")
  checks.expect(policy.guardsIntact, "the endpoint filter wrote no byte outside its lookup table")
  checks.completeSegment(0)
}

// MARK: probes.overhead

// §34.1 Probes: "overhead". The attached probe is the compiled and verified
// `probes/trivial.swift` text, entered through the same helper-vector and
// native trampoline path as every other native probe here; it reads nothing,
// writes nothing and returns no verdict. A repetition is `rounds` tracepoint
// hits through the kernel's hook-point dispatcher. Unarmed and armed
// repetitions interleave and each side keeps its best, so interruption and
// emulator jitter raise a measurement instead of lowering it. The case proves
// the measurement and the attach/detach lifecycle on target; whether the
// number meets §27.4's reference-device budget is the controller's sealed
// `probe.trivial-ns` performance gate, not a judgement this emulator makes.

private let overheadRounds: UInt64 = 4096
private let overheadRepetitions: UInt64 = 7

private struct TrivialOverhead {
  var clock = false
  var built = false
  var completed = false
  var armFailed = false
  var drainFailed = false
  var cost: UInt64 = 0
  var unarmedBest: UInt64 = .max
  var armedBest: UInt64 = .max
  var unarmedEntries: UInt64 = 0
  var armedEntries: UInt64 = 0
  var failures: UInt64 = 0
  var owned = true
  var repetitionsMeasured: UInt64 = 0
  var positiveRoundTotals = true
  var unarmedTotals = InlineArray<7, UInt64>(repeating: 0)
  var armedTotals = InlineArray<7, UInt64>(repeating: 0)
  var unarmedStarts = InlineArray<7, UInt64>(repeating: 0)
  var unarmedEnds = InlineArray<7, UInt64>(repeating: 0)
  var armedStarts = InlineArray<7, UInt64>(repeating: 0)
  var armedEnds = InlineArray<7, UInt64>(repeating: 0)
}

private func trivialOverheadRepetition(
  _ point: UnsafeMutablePointer<ProbeHookPoint>,
  dispatcher: UnsafeMutablePointer<ProbeDispatcher>, entries: inout UInt64,
  started: inout UInt64, ended: inout UInt64
) -> UInt64 {
  let start = guestBootNanoseconds()
  var round: UInt64 = 0
  while round < overheadRounds {
    point.pointee.observe(
      cpu: 0,
      context: { ProbeContext.tracepoint(wordCount: 1, word: { _ in 0 }) },
      meter: { 0 },
      enter: { image, lanes in
        entries &+= 1
        actingCpu = 0
        return dispatcher.pointee.enter(image: image, cpu: 0, context: lanes)
      })
    round &+= 1
  }
  let end = guestBootNanoseconds()
  started = start
  ended = end
  return end &- start
}

private func measureTrivialOverhead() -> TrivialOverhead {
  var result = TrivialOverhead()
  guard guestLowPowerPrepare() else { return result }
  result.clock = true
  var blocks = Blocks()
  defer {
    dispatcher = nil
    blocks.release()
  }
  guard installDispatcher(&blocks), let dispatcher,
    let text = mapText(&blocks, .trivial),
    let image = loaded(&blocks, text, hook: .tracepoint, maps: noMaps),
    let made = ProbeHookPoint(identifier: 24, hook: .tracepoint)
  else { return result }
  result.built = true
  let point = blocks.place(made)
  result.cost = Compiled.trivial.probe.cost

  var repetition: UInt64 = 0
  while repetition < overheadRepetitions {
    var unarmedStart: UInt64 = 0
    var unarmedEnd: UInt64 = 0
    let unarmed = trivialOverheadRepetition(
      point, dispatcher: dispatcher, entries: &result.unarmedEntries,
      started: &unarmedStart, ended: &unarmedEnd)
    guard point.pointee.claim(image: image),
      point.pointee.arm(image: image, worstCaseCost: result.cost)
    else {
      result.armFailed = true
      return result
    }
    var armedStart: UInt64 = 0
    var armedEnd: UInt64 = 0
    let armed = trivialOverheadRepetition(
      point, dispatcher: dispatcher, entries: &result.armedEntries,
      started: &armedStart, ended: &armedEnd)
    if !point.pointee.unpublishAndDrain(image: image) { result.drainFailed = true }
    let slot = Int(repetition)
    result.unarmedTotals[slot] = unarmed
    result.armedTotals[slot] = armed
    result.unarmedStarts[slot] = unarmedStart
    result.unarmedEnds[slot] = unarmedEnd
    result.armedStarts[slot] = armedStart
    result.armedEnds[slot] = armedEnd
    if unarmed == 0 || armed == 0 { result.positiveRoundTotals = false }
    result.repetitionsMeasured &+= 1
    if unarmed < result.unarmedBest { result.unarmedBest = unarmed }
    if armed < result.armedBest { result.armedBest = armed }
    repetition &+= 1
  }
  result.failures = point.pointee.failureCount
  result.owned = point.pointee.owned
  result.completed = !result.armFailed && !result.drainFailed
  return result
}

private func overhead(_ checks: inout Observations, figures: inout Figures) {
  let result = measureTrivialOverhead()

  figures.note("rounds", overheadRounds)
  figures.note("repetitions", overheadRepetitions)
  figures.note("verified-worst-case-instructions", result.cost)
  if result.unarmedBest != .max {
    figures.note("unarmed-total-nanoseconds", result.unarmedBest)
    figures.note("unarmed-hit-nanoseconds", result.unarmedBest / overheadRounds)
  }
  if result.armedBest != .max {
    figures.note("armed-total-nanoseconds", result.armedBest)
    figures.note("armed-hit-nanoseconds", result.armedBest / overheadRounds)
  }
  if result.unarmedBest != .max && result.armedBest != .max {
    figures.note(
      "hit-overhead-nanoseconds",
      result.armedBest > result.unarmedBest
        ? (result.armedBest &- result.unarmedBest) / overheadRounds : 0)
  }
  // The sealed performance statistic is made from seven repetition
  // observations. Keep each complete interleaved round total in the raw
  // capture rather than only its derived best pair. The start/end clock rows
  // are not decoration: the controller replays their subtraction and ordering
  // to prove that the seven pairs really alternated instead of accepting an
  // adapter's prose claim that they were interleaved.
  if result.repetitionsMeasured == overheadRepetitions {
    figures.note("unarmed-repetition-1-start-nanoseconds", result.unarmedStarts[0])
    figures.note("unarmed-repetition-1-end-nanoseconds", result.unarmedEnds[0])
    figures.note("unarmed-repetition-1-total-nanoseconds", result.unarmedTotals[0])
    figures.note("armed-repetition-1-start-nanoseconds", result.armedStarts[0])
    figures.note("armed-repetition-1-end-nanoseconds", result.armedEnds[0])
    figures.note("armed-repetition-1-total-nanoseconds", result.armedTotals[0])
    figures.note("unarmed-repetition-2-start-nanoseconds", result.unarmedStarts[1])
    figures.note("unarmed-repetition-2-end-nanoseconds", result.unarmedEnds[1])
    figures.note("unarmed-repetition-2-total-nanoseconds", result.unarmedTotals[1])
    figures.note("armed-repetition-2-start-nanoseconds", result.armedStarts[1])
    figures.note("armed-repetition-2-end-nanoseconds", result.armedEnds[1])
    figures.note("armed-repetition-2-total-nanoseconds", result.armedTotals[1])
    figures.note("unarmed-repetition-3-start-nanoseconds", result.unarmedStarts[2])
    figures.note("unarmed-repetition-3-end-nanoseconds", result.unarmedEnds[2])
    figures.note("unarmed-repetition-3-total-nanoseconds", result.unarmedTotals[2])
    figures.note("armed-repetition-3-start-nanoseconds", result.armedStarts[2])
    figures.note("armed-repetition-3-end-nanoseconds", result.armedEnds[2])
    figures.note("armed-repetition-3-total-nanoseconds", result.armedTotals[2])
    figures.note("unarmed-repetition-4-start-nanoseconds", result.unarmedStarts[3])
    figures.note("unarmed-repetition-4-end-nanoseconds", result.unarmedEnds[3])
    figures.note("unarmed-repetition-4-total-nanoseconds", result.unarmedTotals[3])
    figures.note("armed-repetition-4-start-nanoseconds", result.armedStarts[3])
    figures.note("armed-repetition-4-end-nanoseconds", result.armedEnds[3])
    figures.note("armed-repetition-4-total-nanoseconds", result.armedTotals[3])
    figures.note("unarmed-repetition-5-start-nanoseconds", result.unarmedStarts[4])
    figures.note("unarmed-repetition-5-end-nanoseconds", result.unarmedEnds[4])
    figures.note("unarmed-repetition-5-total-nanoseconds", result.unarmedTotals[4])
    figures.note("armed-repetition-5-start-nanoseconds", result.armedStarts[4])
    figures.note("armed-repetition-5-end-nanoseconds", result.armedEnds[4])
    figures.note("armed-repetition-5-total-nanoseconds", result.armedTotals[4])
    figures.note("unarmed-repetition-6-start-nanoseconds", result.unarmedStarts[5])
    figures.note("unarmed-repetition-6-end-nanoseconds", result.unarmedEnds[5])
    figures.note("unarmed-repetition-6-total-nanoseconds", result.unarmedTotals[5])
    figures.note("armed-repetition-6-start-nanoseconds", result.armedStarts[5])
    figures.note("armed-repetition-6-end-nanoseconds", result.armedEnds[5])
    figures.note("armed-repetition-6-total-nanoseconds", result.armedTotals[5])
    figures.note("unarmed-repetition-7-start-nanoseconds", result.unarmedStarts[6])
    figures.note("unarmed-repetition-7-end-nanoseconds", result.unarmedEnds[6])
    figures.note("unarmed-repetition-7-total-nanoseconds", result.unarmedTotals[6])
    figures.note("armed-repetition-7-start-nanoseconds", result.armedStarts[6])
    figures.note("armed-repetition-7-end-nanoseconds", result.armedEnds[6])
    figures.note("armed-repetition-7-total-nanoseconds", result.armedTotals[6])
  }
  checks.expect(result.clock, "the machine has a boot clock")
  checks.expect(result.built, "the compiled trivial probe is loaded at a tracepoint")
  checks.expect(
    result.cost != 0 && result.cost <= ProbeLimit.instructions,
    "the trivial probe carries a verified cost inside the instruction bound")
  checks.expect(result.completed, "every repetition arms, measures and drains the probe")
  checks.expect(
    result.repetitionsMeasured == overheadRepetitions,
    "all seven interleaved repetition totals remain in the capture")
  checks.expect(result.positiveRoundTotals, "the clock resolves every 4,096-hit round")
  checks.expect(!result.armFailed, "the trivial probe is armed by its owning image")
  checks.expect(!result.drainFailed && !result.owned, "every repetition's probe drains exactly once")
  checks.expect(result.unarmedEntries == 0, "an unarmed hit never enters a probe")
  checks.expect(
    result.armedEntries == overheadRounds &* overheadRepetitions,
    "every armed hit enters the compiled probe exactly once")
  checks.expect(result.failures == 0, "no trivial hit is rejected")
  checks.completeSegment(0)
}

// MARK: probes.signed-native and probes.resource

@_silgen_name("guest_signed_probe_wire") nonisolated(unsafe) private var signedProbeWireStart: UInt8
@_silgen_name("guest_signed_probe_wire_end") nonisolated(unsafe) private var signedProbeWireEnd: UInt8
@_silgen_name("guest_signed_probe_keys") nonisolated(unsafe) private var signedProbeKeysStart: UInt8
@_silgen_name("guest_signed_probe_keys_end") nonisolated(unsafe) private var signedProbeKeysEnd: UInt8

private func fixtureBytes(_ start: UnsafePointer<UInt8>, _ end: UnsafePointer<UInt8>)
  -> UnsafeRawBufferPointer
{
  UnsafeRawBufferPointer(start: UnsafeRawPointer(start), count: end - start)
}

/// The immutable resident `Probe.attach` wire emitted by the probe compiler.
private func signedProbeWire() -> UnsafeRawBufferPointer {
  fixtureBytes(&signedProbeWireStart, &signedProbeWireEnd)
}

/// The compile service's public identity halves, Ed25519 first and ML-DSA-65
/// second, exactly as verification consumes them.
private func signedProbeKeys() -> UnsafeRawBufferPointer {
  fixtureBytes(&signedProbeKeysStart, &signedProbeKeysEnd)
}

private func signedProbeImageBytes() -> UnsafeRawBufferPointer? {
  splitProbeAttachWire(signedProbeWire())?.image
}

private func guestProbeArchitecture() -> ProbeArchitecture {
  #if arch(arm64)
    return .aarch64
  #elseif arch(x86_64)
    return .x64
  #else
    return .rv64
  #endif
}

private let signedProbeTrain = ProbeTrainVersion(year: 26, month: 11, week: 1)
private let signedProbeHookIdentifier: UInt64 = 77
// The compile service's public-identity output is exactly the Ed25519 public
// key followed by the ML-DSA-65 public key.
private let signedEd25519PublicKeyBytes = 32
private let signedMLDSA65PublicKeyBytes = 1952
private let signedPublicIdentityBytes = signedEd25519PublicKeyBytes + signedMLDSA65PublicKeyBytes

// The controlled counter source used to exercise production metered-hit
// wiring on target. It is deliberately exact rather than a substitute hardware
// PMU: every read is counted, monotonically advances the selected CPU by the
// case's configured step, and is bound to the canonical meter-evidence object.
// The integration under test therefore decides admission, evidence identity,
// first-sample reuse and budget enforcement through the same production code a
// kernel uses with its architecture counter reader. Hardware counter
// programming itself remains the architecture probe's evidence.
nonisolated(unsafe) private var conformanceMeterStep: UInt64 = 0
nonisolated(unsafe) private var conformanceMeterReads: UInt64 = 0
nonisolated(unsafe) private var conformanceMeter0: UInt64 = 0
nonisolated(unsafe) private var conformanceMeter1: UInt64 = 0
nonisolated(unsafe) private var conformanceMeter2: UInt64 = 0
nonisolated(unsafe) private var conformanceMeter3: UInt64 = 0

private func resetConformanceMeter(step: UInt64) {
  conformanceMeterStep = step
  conformanceMeterReads = 0
  conformanceMeter0 = 0
  conformanceMeter1 = 0
  conformanceMeter2 = 0
  conformanceMeter3 = 0
}

private func conformanceProbeMeterRead(_ owner: UnsafeRawPointer?, _ cpu: UInt64) -> UInt64 {
  conformanceMeterReads &+= 1
  switch cpu {
  case 0:
    conformanceMeter0 &+= conformanceMeterStep
    return conformanceMeter0
  case 1:
    conformanceMeter1 &+= conformanceMeterStep
    return conformanceMeter1
  case 2:
    conformanceMeter2 &+= conformanceMeterStep
    return conformanceMeter2
  default:
    conformanceMeter3 &+= conformanceMeterStep
    return conformanceMeter3
  }
}

private func probeIntegrationSlab<T: ~Copyable>(
  _ blocks: inout Blocks, _ type: T.Type, _ count: Int
) -> UnsafeMutableBufferPointer<T> {
  let raw = blocks.take(
    count &* MemoryLayout<T>.stride, alignment: MemoryLayout<T>.alignment)
  let typed = raw.baseAddress!.bindMemory(to: T.self, capacity: count)
  return UnsafeMutableBufferPointer(start: typed, count: count)
}

private func probeIntegrationObject<T: ~Copyable>(
  _ blocks: inout Blocks, _ type: T.Type
) -> UnsafeMutablePointer<T> {
  blocks.take(MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment).baseAddress!
    .bindMemory(to: T.self, capacity: 1)
}

private func installProbeIntegrationQueue(_ blocks: inout Blocks) -> UnsafePointer<AddressQueue>? {
  let buckets = probeIntegrationSlab(&blocks, AddressBucket.self, 1)
  let sleepers = probeIntegrationSlab(&blocks, AddressSleeper.self, 1)
  for index in buckets.indices { buckets.baseAddress!.advanced(by: index).initialize(to: AddressBucket()) }
  for index in sleepers.indices { sleepers.baseAddress!.advanced(by: index).initialize(to: AddressSleeper()) }
  guard let queue = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)
  else { return nil }
  return UnsafePointer(blocks.place(queue))
}

private func installProbeIntegrationMeters(
  _ blocks: inout Blocks
) -> UnsafeMutablePointer<ProbeInstructionMeters>? {
  guard let layout = ProbeInstructionMeterStorageLayout(cpus: kernelCpus) else { return nil }
  let backing = blocks.take(layout.totalBytes, alignment: 4096)
  let object = probeIntegrationObject(&blocks, ProbeInstructionMeters.self)
  return layout.install(storage: backing, metersAt: object)
}

/// A backing that fails closed if probe attach machinery ever consumes it.
/// The signed-native case uses `VerifiedProbeKernelIntegration` for hook hits;
/// metered hits inspect the verifier only as the pinned boot object whose
/// capacity was validated with the probe space and never perform attach-time
/// sealing or pinning. Keeping this backing incapable preserves that boundary
/// instead of pretending the flat conformance image has W^X page control.
private struct FailClosedProbeBacking: ProbeVerifiedBacking {
  func sealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool { false }
  func unsealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) {}
  func sealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) -> Bool { false }
  func unsealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) {}
  func pinVerifiedProbeMap(
    _ memory: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> ProbeMapMemory? { nil }
  func unpinVerifiedProbeMap(_ token: UInt64) {}
  func verifiedProbeMapKey() -> (UInt64, UInt64) { (0, 0) }
  func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64) {
    (probeVectorStackGuard, probeVectorStackFailure)
  }
  func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool { false }
}

/// The smallest real object/resource/probe-space composition sufficient for
/// production verified-probe integration. It uses the production storage
/// layouts rather than fabricating `KernelProbeSpace` bytes, so the on-target
/// hit validates the same CPU-population and image-capacity composition rules
/// as a kernel boot.
private struct SignedProbeIntegrationFixture {
  let probes: UnsafePointer<KernelProbeSpace>
  let meters: UnsafeMutablePointer<ProbeInstructionMeters>
  let spareMeters: UnsafeMutablePointer<ProbeInstructionMeters>
  let meterSource: ProbeInstructionMeterSource
  let spareMeterSource: ProbeInstructionMeterSource

  init?(
    _ blocks: inout Blocks, architecture: ProbeArchitecture, hardening: UInt64,
    maximumImageBytes: UInt64
  ) {
    let signatureBytes = ProbeDeviceSignatureLayout.bytes
    guard maximumImageBytes != 0,
      maximumImageBytes <= UInt64.max - signatureBytes
    else { return nil }
    let needed = maximumImageBytes + signatureBytes
    let page = UInt64(4096)
    guard needed <= UInt64.max - (page - 1) else { return nil }
    var imageSlotBytes = (needed + page - 1) / page * page
    if imageSlotBytes < 8192 { imageSlotBytes = 8192 }
    guard imageSlotBytes <= UInt64(Int.max) else { return nil }

    let koids = blocks.place(KoidSource())
    guard let addressWaits = installProbeIntegrationQueue(&blocks),
      let objectWaits = installProbeIntegrationQueue(&blocks)
    else { return nil }
    let readers = probeIntegrationSlab(&blocks, EpochReaderSlot.self, Int(kernelCpus))
    for index in readers.indices {
      readers.baseAddress!.advanced(by: index).initialize(to: EpochReaderSlot())
    }
    guard let objectSpace = KernelObjectSpace(
      koids: UnsafePointer(koids), readers: readers,
      addressWaits: addressWaits, objectWaits: objectWaits,
      eventSlots: probeIntegrationSlab(&blocks, EventSlot.self, 1),
      eventHeaders: probeIntegrationSlab(&blocks, ObjectHeader.self, 2),
      eventRecords: probeIntegrationSlab(&blocks, EventEndpoints.self, 1),
      eventIndex: probeIntegrationSlab(&blocks, Int.self, 1),
      waitPins: probeIntegrationSlab(&blocks, WaitPin.self, 1),
      pinIndex: probeIntegrationSlab(&blocks, Int.self, 1))
    else { return nil }
    let objects = blocks.place(objectSpace)

    let resourceSlots = probeIntegrationSlab(
      &blocks, ResourceSlot.self, TarwinResourceKind.kindCount)
    for index in resourceSlots.indices {
      resourceSlots.baseAddress!.advanced(by: index).initialize(to: ResourceSlot())
    }
    guard var resourceDirectory = ResourceDirectory(slots: resourceSlots),
      let resourceHeader = ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.resource,
        maximumRights: ResourceDirectory.maximumRights)
    else { return nil }
    let probeResource = blocks.place(resourceHeader)
    guard resourceDirectory.register(probeResource.pointee, kind: .probe) == .created
    else { return nil }
    resourceDirectory.seal()
    let resources = blocks.place(resourceDirectory)

    guard let probeLayout = ProbeKernelStorageLayout(
      probeSlots: 1, imageSlotBytes: Int(imageSlotBytes), hookPointCapacity: 1)
    else { return nil }
    let probeBacking = blocks.take(probeLayout.totalBytes, alignment: 4096)
    let hookDirectory = probeIntegrationObject(&blocks, ProbeHookDirectory.self)
    let probeSpaceObject = probeIntegrationObject(&blocks, KernelProbeSpace.self)
    let policy = ProbeKernelPolicy(
      architecture: architecture, hardening: hardening, train: signedProbeTrain,
      cpus: kernelCpus, byteQuota: signedMapByteQuota)
    guard probeLayout.install(
      storage: probeBacking, hookDirectoryAt: hookDirectory,
      probeSpaceAt: probeSpaceObject, objects: UnsafePointer(objects),
      koids: UnsafePointer(koids), resources: UnsafePointer(resources), policy: policy),
      let meterObject = installProbeIntegrationMeters(&blocks),
      let spareMeterObject = installProbeIntegrationMeters(&blocks)
    else { return nil }
    probes = UnsafePointer(probeSpaceObject)
    meters = meterObject
    spareMeters = spareMeterObject
    meterSource = ProbeInstructionMeterSource(
      evidence: UnsafePointer(meterObject), owner: nil, reader: conformanceProbeMeterRead)
    spareMeterSource = ProbeInstructionMeterSource(
      evidence: UnsafePointer(spareMeterObject), owner: nil, reader: conformanceProbeMeterRead)
  }

  func armMeters(prearmed: UInt64 = 0) -> Bool {
    guard prearmed <= kernelCpus else { return false }
    var firstArmed = false
    var secondArmed = false
    if case .armed(let newly) = meters.pointee.armAll({ _ in true }) {
      firstArmed = newly == kernelCpus - prearmed
    }
    if case .armed(let newly) = spareMeters.pointee.armAll({ _ in true }) {
      secondArmed = newly == kernelCpus
    }
    return firstArmed && secondArmed
      && meterSource.admissionArmed && spareMeterSource.admissionArmed
  }
}

private typealias SignedProbeIntegration = VerifiedProbeKernelIntegration<
  SignedProbeTrust, FailClosedProbeBacking>

nonisolated(unsafe) private var signedTrustLocal = true
nonisolated(unsafe) private var signedTrustKeyRevoked = false
nonisolated(unsafe) private var signedTrustImageRevoked = false
nonisolated(unsafe) private var signedTrustTrainAvailable = true

private func resetSignedTrust() {
  signedTrustLocal = true
  signedTrustKeyRevoked = false
  signedTrustImageRevoked = false
  signedTrustTrainAvailable = true
}

/// Immutable trust evidence for the compiler-signed fixture. The public-key
/// bytes are in read-only kernel memory; revocations and train availability
/// are varied only between complete verification attempts so each attempt
/// still reads one consistent admission snapshot.
private struct SignedProbeTrust: ProbeVerificationTrust {
  func probeEd25519PublicKey() -> UnsafeRawBufferPointer {
    let keys = signedProbeKeys()
    guard keys.count == signedPublicIdentityBytes, let base = keys.baseAddress else {
      return UnsafeRawBufferPointer(start: nil, count: 0)
    }
    return UnsafeRawBufferPointer(start: base, count: signedEd25519PublicKeyBytes)
  }

  func probeMLDSA65PublicKey() -> UnsafeRawBufferPointer {
    let keys = signedProbeKeys()
    guard keys.count == signedPublicIdentityBytes, let base = keys.baseAddress else {
      return UnsafeRawBufferPointer(start: nil, count: 0)
    }
    return UnsafeRawBufferPointer(
      start: base + signedEd25519PublicKeyBytes, count: signedMLDSA65PublicKeyBytes)
  }

  func probeDeviceKeyIsLocal() -> Bool { signedTrustLocal }
  func probeDeviceKeyRevoked() -> Bool { signedTrustKeyRevoked }
  func probeImageRevoked(_ identifier: ProbeBuildIdentifier) -> Bool {
    signedTrustImageRevoked
  }
  func probeAdmissionTrain() -> ProbeTrainVersion? {
    signedTrustTrainAvailable ? signedProbeTrain : nil
  }
  func probeAdmissionFacts(image identifier: ProbeBuildIdentifier) -> ProbeAdmissionFacts? {
    guard signedTrustTrainAvailable else { return nil }
    return ProbeAdmissionFacts(
      train: signedProbeTrain, deviceKeyRevoked: signedTrustKeyRevoked,
      imageRevoked: signedTrustImageRevoked)
  }
}

private typealias SignedProbeVerifier = ProbeSignatureVerifier<SignedProbeTrust>

private func installSignedVerifier(
  _ blocks: inout Blocks, maximumImageBytes: UInt64
) -> UnsafeMutablePointer<SignedProbeVerifier>? {
  guard let layout = ProbeVerificationStorageLayout<SignedProbeTrust>(maximumImageBytes: maximumImageBytes)
  else { return nil }
  let backing = blocks.take(layout.totalBytes, alignment: 4096)
  let object = blocks.take(
    MemoryLayout<SignedProbeVerifier>.size, alignment: MemoryLayout<SignedProbeVerifier>.alignment
  ).baseAddress!.bindMemory(to: SignedProbeVerifier.self, capacity: 1)
  guard layout.install(storage: backing, verifierAt: object, trust: SignedProbeTrust()) != nil
  else { return nil }
  return object
}

private let signedArrayShape = ProbeMapShape(kind: .arrayMap, capacity: 64, elementSize: 8)
private let signedRingShape = ProbeMapShape(kind: .ring, capacity: 1024, elementSize: 16)
private let signedHashShape = ProbeMapShape(
  kind: .hashTable, capacity: 1024, elementSize: ProbeHashMap.entryBytes)
private let signedMapByteQuota: UInt64 = 64 * 8 + 1024 * 16 + 1024 * ProbeHashMap.entryBytes

private func signedManifestMapShape(_ index: UInt64) -> ProbeMapShape? {
  switch index {
  case 0: return signedArrayShape
  case 1: return signedRingShape
  case 2: return signedHashShape
  default: return nil
  }
}

/// The three maps `probes/signed.swift` declares, in manifest order.
private struct SignedFixtureMaps {
  let arrayBytes: UnsafeMutableRawBufferPointer
  let ringBytes: UnsafeMutableRawBufferPointer
  let hashBytes: UnsafeMutableRawBufferPointer
  let ring: UnsafeMutablePointer<ProbeRingMap>
  let hash: UnsafeMutablePointer<ProbeHashMap>
  let head: UnsafeMutablePointer<Atomic<UInt64>>
  let tail: UnsafeMutablePointer<Atomic<UInt64>>
  let bindings: UnsafeMutablePointer<ProbeMapBinding>

  init?(_ blocks: inout Blocks) {
    guard let arrayPlan = ProbeMapBackingPlan(
        shape: signedArrayShape, cpus: kernelCpus, byteQuota: 1 << 20),
      let ringPlan = ProbeMapBackingPlan(
        shape: signedRingShape, cpus: kernelCpus, byteQuota: 1 << 20),
      let hashPlan = ProbeMapBackingPlan(
        shape: signedHashShape, cpus: kernelCpus, byteQuota: 1 << 20)
    else { return nil }
    arrayBytes = blocks.guarded(Int(arrayPlan.bytes))
    ringBytes = blocks.guarded(Int(ringPlan.bytes))
    hashBytes = blocks.guarded(Int(hashPlan.bytes))
    guard
      let arrayMap = ProbeElementMap(
        shape: signedArrayShape, cpus: kernelCpus, byteQuota: arrayPlan.bytes,
        slots: arrayBytes),
      let ringMap = ProbeRingMap(
        shape: signedRingShape, byteQuota: ringPlan.bytes, slots: ringBytes),
      let hashMap = ProbeHashMap(
        capacity: signedHashShape.capacity, byteQuota: hashPlan.bytes, slots: hashBytes)
    else { return nil }
    let array = blocks.place(arrayMap)
    ring = blocks.place(ringMap)
    hash = blocks.place(hashMap)
    head = blocks.place(Atomic<UInt64>(0))
    tail = blocks.place(Atomic<UInt64>(0))
    let locks = blocks.take(
      3 &* MemoryLayout<ProbeMapLock>.stride, alignment: MemoryLayout<ProbeMapLock>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapLock.self, capacity: 3)
    var index = 0
    while index < 3 {
      (locks + index).initialize(to: ProbeMapLock())
      index &+= 1
    }
    bindings = blocks.take(
      3 &* MemoryLayout<ProbeMapBinding>.stride,
      alignment: MemoryLayout<ProbeMapBinding>.alignment
    ).baseAddress!.bindMemory(to: ProbeMapBinding.self, capacity: 3)
    bindings.initialize(to: ProbeMapBinding(map: .elements(array), lock: UnsafePointer(locks)))
    (bindings + 1).initialize(
      to: ProbeMapBinding(
        map: .ring(ring, head: UnsafePointer(head), tail: UnsafePointer(tail)),
        lock: UnsafePointer(locks + 1)))
    (bindings + 2).initialize(
      to: ProbeMapBinding(
        map: .hash(hash, key: (0x0123_4567_89ab_cdef, 0xfedc_ba98_7654_3210)),
        lock: UnsafePointer(locks + 2)))
  }

  var bound: UnsafeBufferPointer<ProbeMapBinding> {
    UnsafeBufferPointer(start: bindings, count: 3)
  }

  var guardsIntact: Bool {
    guardIntact(arrayBytes) && guardIntact(ringBytes) && guardIntact(hashBytes)
  }

  func ringWord(slot: UInt64, word: Int) -> UInt64 {
    ringBytes.loadUnaligned(fromByteOffset: Int(slot) &* 16 &+ word &* 8, as: UInt64.self)
  }
}

/// §34.1 `probes.signed-native`: authenticate the exact compiler-emitted
/// `Probe.attach` wire through the production hybrid verifier, inspect only
/// the authenticated canonical ELF half, and enter that image through the
/// production dispatcher against real maps. Negative admissions are decided
/// before any byte is executed.
private func signedNative(_ checks: inout Observations) {
  var blocks = Blocks()
  defer { blocks.release() }
  let wire = signedProbeWire()
  let architecture = guestProbeArchitecture()
  let hardening = ProbeHardeningPolicy.minimumWord(for: architecture)
  guard wire.count > Int(ProbeDeviceSignatureLayout.bytes),
    let parts = splitProbeAttachWire(wire),
    let verifier = installSignedVerifier(&blocks, maximumImageBytes: UInt64(parts.image.count)),
    installDispatcher(&blocks), let dispatcher,
    let integrationFixture = SignedProbeIntegrationFixture(
      &blocks, architecture: architecture, hardening: hardening,
      maximumImageBytes: UInt64(parts.image.count))
  else {
    checks.fail("the signed probe wire, verifier, dispatcher and probe space are set up")
    return
  }
  let integrationBacking = blocks.place(FailClosedProbeBacking())
  guard let integration = SignedProbeIntegration(
    probes: integrationFixture.probes, verifier: verifier,
    backing: UnsafePointer(integrationBacking), dispatcher: UnsafePointer(dispatcher),
    instructionMeters: UnsafePointer(integrationFixture.meters))
  else {
    checks.fail("the exact verified probe integration is constructed")
    return
  }

  resetSignedTrust()
  let positive = admitVerifiedProbeAttachWire(
    wire, verifier: verifier.pointee, architecture: architecture,
    hardening: hardening, train: signedProbeTrain)
  guard case .admitted(let image) = positive else {
    checks.fail("the compiler-signed probe wire is admitted")
    return
  }
  checks.expect(
    image.manifest.hook == .tracepoint
      && image.manifest.hookIdentifier == signedProbeHookIdentifier
      && image.manifest.mapCount == 3
      && image.manifest.worstCaseCost != 0
      && image.manifest.worstCaseCost <= ProbeLimit.instructions,
    "the admitted image carries the fixture's signed hook, maps and cost")

  var attachmentFacts = verifiedProbeImageMatchesAttachment(
    image, hook: .tracepoint, hookIdentifier: signedProbeHookIdentifier, mapCount: 3)
  attachmentFacts = attachmentFacts
    && !verifiedProbeImageMatchesAttachment(
      image, hook: .packet, hookIdentifier: signedProbeHookIdentifier, mapCount: 3)
  attachmentFacts = attachmentFacts
    && !verifiedProbeImageMatchesAttachment(
      image, hook: .tracepoint, hookIdentifier: signedProbeHookIdentifier &+ 1, mapCount: 3)
  attachmentFacts = attachmentFacts
    && !verifiedProbeImageMatchesAttachment(
      image, hook: .tracepoint, hookIdentifier: signedProbeHookIdentifier, mapCount: 2)
  checks.expect(attachmentFacts, "attachment facts match only the signed hook and map list")

  let exactMaps = verifiedProbeImageAcceptedForAttachment(
    image, hook: .tracepoint, hookIdentifier: signedProbeHookIdentifier, mapCount: 3,
    cpus: kernelCpus, byteQuota: signedMapByteQuota,
    imageRead: { parts.image[Int($0)] }, attachmentMap: signedManifestMapShape)
  let wrongMaps = verifiedProbeImageAcceptedForAttachment(
    image, hook: .tracepoint, hookIdentifier: signedProbeHookIdentifier, mapCount: 3,
    cpus: kernelCpus, byteQuota: signedMapByteQuota,
    imageRead: { parts.image[Int($0)] },
    attachmentMap: { index in
      index == 1
        ? ProbeMapShape(kind: .ring, capacity: signedRingShape.capacity &+ 1, elementSize: 16)
        : signedManifestMapShape(index)
    })
  checks.expect(
    exactMaps && !wrongMaps,
    "the signed manifest accepts exactly the resolved map shapes inside the byte quota")

  var negativeAdmissions = true
  signedTrustLocal = false
  if admitVerifiedProbeAttachWire(
    wire, verifier: verifier.pointee, architecture: architecture,
    hardening: hardening, train: signedProbeTrain) != .foreignDevice
  { negativeAdmissions = false }
  resetSignedTrust()
  signedTrustKeyRevoked = true
  if admitVerifiedProbeAttachWire(
    wire, verifier: verifier.pointee, architecture: architecture,
    hardening: hardening, train: signedProbeTrain) != .signerRevoked
  { negativeAdmissions = false }
  resetSignedTrust()
  signedTrustImageRevoked = true
  if admitVerifiedProbeAttachWire(
    wire, verifier: verifier.pointee, architecture: architecture,
    hardening: hardening, train: signedProbeTrain) != .imageRevoked(image.buildIdentifier)
  { negativeAdmissions = false }
  resetSignedTrust()
  signedTrustTrainAvailable = false
  if admitVerifiedProbeAttachWire(
    wire, verifier: verifier.pointee, architecture: architecture,
    hardening: hardening, train: signedProbeTrain) != .trainUnavailable
  { negativeAdmissions = false }
  resetSignedTrust()

  let tampered = blocks.take(wire.count, alignment: Int(ProbeHelperVector.pageBytes))
  if let target = tampered.baseAddress, let source = wire.baseAddress {
    target.copyMemory(from: source, byteCount: wire.count)
  }
  tampered[min(parts.image.count / 2, wire.count &- 1)] ^= 1
  if admitVerifiedProbeAttachWire(
    UnsafeRawBufferPointer(tampered), verifier: verifier.pointee,
    architecture: architecture, hardening: hardening, train: signedProbeTrain)
    != .signatureInvalid
  { negativeAdmissions = false }
  checks.expect(
    negativeAdmissions,
    "foreign, revoked, trainless and byte-tampered wires are refused before execution")

  guard let maps = SignedFixtureMaps(&blocks) else {
    checks.fail("the signed probe's maps are set up")
    return
  }
  let page = Int(ProbeHelperVector.pageBytes)
  let mapped = blocks.take(
    (wire.count &+ page &- 1) / page &* page, alignment: page)
  guard let target = mapped.baseAddress, let source = wire.baseAddress else {
    checks.fail("the production layout can hold the signed attach wire")
    return
  }
  target.copyMemory(from: source, byteCount: wire.count)
  let residentWire = UnsafeRawBufferPointer(start: target, count: wire.count)
  // Match the production loader's order: authenticate and inspect the exact
  // resident copy, then let the helper vector overwrite the first metadata
  // page directly below the canonical text. ELF headers, sections and the
  // detached signature never become executable image memory.
  guard case .admitted(let residentImage) = admitVerifiedProbeAttachWire(
    residentWire, verifier: verifier.pointee, architecture: architecture,
    hardening: hardening, train: signedProbeTrain),
    residentImage.layout == image.layout && residentImage.manifest == image.manifest
  else {
    checks.fail("the resident signed wire is admitted before execution")
    return
  }
  let vector = UnsafeMutableRawBufferPointer(rebasing: mapped[0..<page])
  guard ProbeHelperVector.fill(
    vector, stackGuard: probeVectorStackGuard, stackFailure: probeVectorStackFailure,
    entry: probeHelperEntryAddress),
    let textPointer = mapped.baseAddress.map({ $0 + page })
  else {
    checks.fail("the admitted image is mapped below its helper vector")
    return
  }
  let imageBase = UInt64(UInt(bitPattern: mapped.baseAddress!))
  let textBase = UInt64(UInt(bitPattern: textPointer))
  syncText(textPointer, UInt(image.layout.executableBytes))
  let mappedImage = MappedText(
    base: textBase, bytes: image.layout.executableBytes,
    entry: imageBase &+ image.layout.entry, vector: vector)
  guard let loadedImage = loaded(&blocks, mappedImage, hook: .tracepoint, maps: maps.bound)
  else {
    checks.fail("the admitted image is installed for the dispatcher")
    return
  }

  let lanes = blocks.words(8)
  lanes[0] = 4
  lanes[1] = 9
  lanes[2] = 2
  lanes[3] = 50
  lanes[4] = 70
  lanes[5] = 0
  lanes[6] = 0
  lanes[7] = 0
  guard let context = ProbeContext.tracepoint(
    wordCount: lanes[0], word: { lanes[Int(1 + $0)] })
  else {
    checks.fail("the signed probe's tracepoint context is made")
    return
  }
  guard let hookPointValue = ProbeHookPoint(
    identifier: signedProbeHookIdentifier, hook: .tracepoint)
  else {
    checks.fail("the signed probe's hook point is made")
    return
  }
  let hookPoint = blocks.place(hookPointValue)
  guard hookPoint.pointee.claim(image: loadedImage),
    hookPoint.pointee.arm(image: loadedImage, worstCaseCost: image.manifest.worstCaseCost)
  else {
    checks.fail("the admitted signed image is armed at its signed hook")
    return
  }
  let meteredCpu: UInt64 = 2

  // Before the canonical evidence object records every CPU's boot-persistent
  // meter, production integration fails closed without one counter read and
  // without entering the image. This is the composition hole an uncontrolled
  // zero-returning meter closure cannot expose.
  resetConformanceMeter(step: image.manifest.worstCaseCost)
  actingCpu = meteredCpu
  let unmetered = integration.meteredHit(
    point: UnsafePointer(hookPoint), cpu: meteredCpu, context: { context },
    meterSource: integrationFixture.meterSource)
  checks.expect(
    isBudgetExceeded(unmetered) && conformanceMeterReads == 0
      && allZero(maps.arrayBytes) && maps.ring.pointee.head == 0
      && hookPoint.pointee.failureCount == 1,
    "missing meter evidence closes the signed hook before entry as a counted failed hit")

  // One CPU of evidence is exactly partial evidence, not a degraded whole-
  // machine answer. The hook still closes before entry and counts the hit.
  checks.expect(
    integrationFixture.meters.pointee.recordArmed(cpu: 0),
    "the first exact per-CPU instruction meter is recorded")
  resetConformanceMeter(step: image.manifest.worstCaseCost)
  actingCpu = meteredCpu
  let partialEvidence = integration.meteredHit(
    point: UnsafePointer(hookPoint), cpu: meteredCpu, context: { context },
    meterSource: integrationFixture.meterSource)
  checks.expect(
    isBudgetExceeded(partialEvidence) && conformanceMeterReads == 0
      && hookPoint.pointee.failureCount == 2,
    "partial per-CPU meter evidence closes the signed hook before entry as a counted failed hit")

  guard integrationFixture.armMeters(prearmed: 1) else {
    checks.fail("the exact per-CPU instruction-meter evidence is armed")
    return
  }
  checks.expect(
    integrationFixture.meters.pointee.armed(cpus: kernelCpus)
      && !integrationFixture.meters.pointee.armed(cpus: 0)
      && !integrationFixture.meters.pointee.armed(cpus: 1)
      && !integrationFixture.meters.pointee.armed(cpus: kernelCpus - 1)
      && !integrationFixture.meters.pointee.armed(cpus: kernelCpus + 1),
    "completed instruction-meter evidence admits only the exact CPU population")

  // The positive hit runs through VerifiedProbeKernelIntegration.meteredHit:
  // exact evidence identity, constant-time admission, first-sample reuse,
  // publication, the production dispatcher and the signed instruction bound.
  // The controlled reader advances by the verified cost on each read, so this
  // hit is exactly at the admitted boundary.
  resetConformanceMeter(step: image.manifest.worstCaseCost)
  actingCpu = meteredCpu
  let metered = integration.meteredHit(
    point: UnsafePointer(hookPoint), cpu: meteredCpu, context: { context },
    meterSource: integrationFixture.meterSource)
  checks.expect(
    isNone(metered) && conformanceMeterReads == 2,
    "the signed probe completes through production metered integration at its exact cost")

  // Equally complete evidence of another object is not evidence for this
  // composition. Identity is checked before admission or image entry.
  resetConformanceMeter(step: image.manifest.worstCaseCost)
  actingCpu = meteredCpu
  let wrongEvidence = integration.meteredHit(
    point: UnsafePointer(hookPoint), cpu: meteredCpu, context: { context },
    meterSource: integrationFixture.spareMeterSource)
  checks.expect(
    isBudgetExceeded(wrongEvidence) && conformanceMeterReads == 0
      && hookPoint.pointee.failureCount == 3,
    "meter evidence of another object is refused before entry as a counted failed hit")

  let array = maps.arrayBytes
  var arrayMatches = true
  var element: UInt64 = 0
  while element < signedArrayShape.capacity {
    // The fixture's two hundred array stores visit elements 0...7 four times
    // and the rest three times; the keyed tail adds one at element 9.
    let expected: UInt64 = (element < 8 ? 480 : 360) &+ (element == 9 ? 1 : 0)
    if array.loadUnaligned(fromByteOffset: Int(element) &* 8, as: UInt64.self) != expected {
      arrayMatches = false
    }
    element &+= 1
  }
  checks.expect(arrayMatches, "the signed probe's array stores exactly what its source stores")

  var presentEntries = 0
  var hashExactly = true
  var hashSlot: UInt64 = 0
  while hashSlot < signedHashShape.capacity {
    let entry = Int(hashSlot) &* Int(ProbeHashMap.entryBytes)
    let state = maps.hashBytes[entry]
    let key = maps.hashBytes.loadUnaligned(fromByteOffset: entry &+ 8, as: UInt64.self)
    let value = maps.hashBytes.loadUnaligned(fromByteOffset: entry &+ 16, as: UInt64.self)
    if state == 1 && key == 9 && value == 120 {
      presentEntries &+= 1
    } else if state != 0 {
      hashExactly = false
    }
    var zero = 1
    while zero < 8 {
      if maps.hashBytes[entry &+ zero] != 0 { hashExactly = false }
      zero &+= 1
    }
    hashSlot &+= 1
  }
  hashExactly = hashExactly && presentEntries == 1
  var hashMatches = false
  if var frame = ProbeHelperFrame(hook: .tracepoint, cpu: 0, maps: maps.bound) {
    hashMatches = frame.hashLookup(2, 9, UInt64.max) == 120 && !frame.faulted
  }
  checks.expect(
    hashExactly && hashMatches,
    "the signed probe's hash table holds exactly its insert, visible through the helper")
  var unusedRingSlotsZero = true
  var ringSlot: UInt64 = 1
  while ringSlot < signedRingShape.capacity {
    if maps.ringWord(slot: ringSlot, word: 0) != 0
      || maps.ringWord(slot: ringSlot, word: 1) != 0
    { unusedRingSlotsZero = false }
    ringSlot &+= 1
  }
  checks.expect(
    maps.ring.pointee.head == 1 && maps.head.pointee.load(ordering: .acquiring) == 1
      && maps.ring.pointee.dropped == 0
      && maps.ringWord(slot: 0, word: 0) == 9
      && maps.ringWord(slot: 0, word: 1) == 120 && unusedRingSlotsZero,
    "the signed probe publishes exactly its source's ring record")
  checks.expect(maps.guardsIntact, "the signed probe wrote no byte outside its maps")

  // Meter enforcement remains exact above the signed boundary. The probe is
  // entered because its opening meter sample is valid; its instruction charge
  // is rejected when the closing sample passes the signed cost. This ordering
  // is the production fast path rather than a hook-local meter closure.
  resetConformanceMeter(step: image.manifest.worstCaseCost &+ 1)
  actingCpu = meteredCpu
  let overBudget = integration.meteredHit(
    point: UnsafePointer(hookPoint), cpu: meteredCpu, context: { context },
    meterSource: integrationFixture.meterSource)
  checks.expect(
    isBudgetExceeded(overBudget) && conformanceMeterReads == 2
      && hookPoint.pointee.failureCount == 4,
    "one instruction beyond the signed cost is a counted failed hit")

  checks.expect(
    hookPoint.pointee.unpublishAndDrain(image: loadedImage),
    "the signed probe drains from its hook exactly once")
  resetConformanceMeter(step: image.manifest.worstCaseCost)
  actingCpu = meteredCpu
  let inactive = integration.meteredHit(
    point: UnsafePointer(hookPoint), cpu: meteredCpu, context: { context },
    meterSource: integrationFixture.meterSource)
  checks.expect(
    isInactive(inactive) && conformanceMeterReads == 0,
    "the unarmed production fast path performs no counter read")
}

/// §34.1 `probes.resource`: native attach authority is the exact registered
/// Probe resource object, the Probe object is the attachment's lifetime owner,
/// declared map resources are pinned inside their byte quota and every failed
/// attach rolls back what it pinned before publication.
private func probeResources(_ checks: inout Observations) {
  var blocks = Blocks()
  defer { blocks.release() }
  guard let image = signedProbeImageBytes() else {
    checks.fail("the signed probe fixture has a canonical image half")
    return
  }
  let architecture = guestProbeArchitecture()
  let hardening = ProbeHardeningPolicy.minimumWord(for: architecture)

  let ids = KoidSource()
  guard
    let probeResourceValue = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights),
    let debugResourceValue = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights),
    let lifetimeValue = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.probe,
      maximumRights: ProbeObjectRights.maximum),
    let wrongTypeValue = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.performanceSession,
      maximumRights: ProbeObjectRights.maximum),
    let prehandledValue = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.probe,
      maximumRights: ProbeObjectRights.maximum)
  else {
    checks.fail("probe resource and lifetime objects are created")
    return
  }
  let probeResource = blocks.place(probeResourceValue)
  let debugResource = blocks.place(debugResourceValue)
  let lifetime = blocks.place(lifetimeValue)
  let wrongType = blocks.place(wrongTypeValue)
  let prehandled = blocks.place(prehandledValue)
  let prehandledRetained = prehandled.pointee.retainHandle()

  let slotPointer = blocks.take(
    TarwinResourceKind.kindCount &* MemoryLayout<ResourceSlot>.stride,
    alignment: MemoryLayout<ResourceSlot>.alignment
  ).baseAddress!.bindMemory(to: ResourceSlot.self, capacity: TarwinResourceKind.kindCount)
  var slotIndex = 0
  while slotIndex < TarwinResourceKind.kindCount {
    (slotPointer + slotIndex).initialize(to: ResourceSlot())
    slotIndex &+= 1
  }
  let slotBuffer = UnsafeMutableBufferPointer(
    start: slotPointer, count: TarwinResourceKind.kindCount)
  guard var directory = ResourceDirectory(slots: slotBuffer) else {
    checks.fail("the resource directory is created")
    return
  }
  let registrations =
    directory.register(probeResource.pointee, kind: .probe) == .created
    && directory.register(debugResource.pointee, kind: .debug) == .created

  var imageReads: UInt64 = 0
  var pinCalls: UInt64 = 0
  var unpinCalls: UInt64 = 0
  var verifyCalls: UInt64 = 0
  var publishCalls: UInt64 = 0
  var imageUnpins: UInt64 = 0

  func attach(
    resource: borrowing ObjectHeader, probeObject: borrowing ObjectHeader,
    quota: UInt64, duplicateMaps: Bool, publishSucceeds: Bool,
    attachment: inout ProbeAttachment
  ) -> Bool {
    attachSignedProbeImage(
      TarwinCall.probeAttach, &attachment,
      resource: resource, resources: directory,
      probeObject: probeObject,
      module: 88, hookToken: signedProbeHookIdentifier, hook: .tracepoint,
      imageLength: UInt64(image.count),
      imageRead: { index in
        imageReads &+= 1
        return image[Int(index)]
      },
      architecture: architecture, hardening: hardening, train: signedProbeTrain,
      cpus: kernelCpus, byteQuota: quota,
      attachmentMap: { index in
        guard let shape = signedManifestMapShape(index) else { return nil }
        let object = duplicateMaps ? 201 : 201 &+ index
        return ProbeMapObject(object: object, shape: shape)
      },
      pinMap: { object in
        pinCalls &+= 1
        return 5000 &+ object
      },
      unpinMap: { _ in unpinCalls &+= 1 },
      verifyAndPin: { module, hook in
        verifyCalls &+= 1
        return module == 88 && hook == signedProbeHookIdentifier ? 777 : 0
      },
      publish: { _, _ in
        publishCalls &+= 1
        return publishSucceeds
      },
      unpin: { _ in imageUnpins &+= 1 })
  }

  let readsBeforeAuthority = imageReads
  var wrongResourceAttachment = ProbeAttachment()
  let wrongResource = attach(
    resource: debugResource.pointee, probeObject: lifetime.pointee,
    quota: signedMapByteQuota, duplicateMaps: false, publishSucceeds: true,
    attachment: &wrongResourceAttachment)
  var wrongObjectAttachment = ProbeAttachment()
  let wrongObject = attach(
    resource: probeResource.pointee, probeObject: wrongType.pointee,
    quota: signedMapByteQuota, duplicateMaps: false, publishSucceeds: true,
    attachment: &wrongObjectAttachment)
  var prehandledAttachment = ProbeAttachment()
  let prehandledRefused = attach(
    resource: probeResource.pointee, probeObject: prehandled.pointee,
    quota: signedMapByteQuota, duplicateMaps: false, publishSucceeds: true,
    attachment: &prehandledAttachment)
  checks.expect(
    registrations && prehandledRetained && !wrongResource && !wrongObject && !prehandledRefused
      && imageReads == readsBeforeAuthority && verifyCalls == 0 && pinCalls == 0,
    "only the exact registered Probe resource and an unhandled Probe object reach image inspection")

  var attachment = ProbeAttachment()
  let attached = attach(
    resource: probeResource.pointee, probeObject: lifetime.pointee,
    quota: signedMapByteQuota, duplicateMaps: false, publishSucceeds: true,
    attachment: &attachment)
  checks.expect(
    attached && attachment.image == 777 && attachment.hookToken == signedProbeHookIdentifier
      && attachment.hook == .tracepoint && attachment.objectKoid == lifetime.pointee.koid
      && attachment.verifiedCost != 0 && attachment.mapPinCount == 3
      && imageReads > readsBeforeAuthority && verifyCalls == 1 && publishCalls == 1
      && pinCalls == 3 && unpinCalls == 0 && imageUnpins == 0,
    "the exact resource attaches the signed image and binds its Probe object")

  let beforeQuotaPins = pinCalls
  let beforeQuotaUnpins = unpinCalls
  let beforeQuotaVerify = verifyCalls
  var quotaAttachment = ProbeAttachment()
  let quotaRefused = attach(
    resource: probeResource.pointee, probeObject: lifetime.pointee,
    quota: signedMapByteQuota &- 1, duplicateMaps: false, publishSucceeds: true,
    attachment: &quotaAttachment)
  checks.expect(
    !quotaRefused && quotaAttachment.image == 0 && verifyCalls == beforeQuotaVerify
      && pinCalls > beforeQuotaPins && unpinCalls &- beforeQuotaUnpins
        == pinCalls &- beforeQuotaPins,
    "a byte quota one byte too small refuses attachment and rolls back every map pin")

  let beforeDuplicatePins = pinCalls
  let beforeDuplicateUnpins = unpinCalls
  let beforeDuplicateVerify = verifyCalls
  var duplicateAttachment = ProbeAttachment()
  let duplicateRefused = attach(
    resource: probeResource.pointee, probeObject: lifetime.pointee,
    quota: signedMapByteQuota, duplicateMaps: true, publishSucceeds: true,
    attachment: &duplicateAttachment)
  checks.expect(
    !duplicateRefused && duplicateAttachment.image == 0 && verifyCalls == beforeDuplicateVerify
      && unpinCalls &- beforeDuplicateUnpins == pinCalls &- beforeDuplicatePins,
    "a repeated map object is refused and its partial pins are rolled back")

  let beforePublishPins = pinCalls
  let beforePublishUnpins = unpinCalls
  let beforePublishVerify = verifyCalls
  let beforePublishImageUnpins = imageUnpins
  var unpublishedAttachment = ProbeAttachment()
  let unpublishedRefused = attach(
    resource: probeResource.pointee, probeObject: lifetime.pointee,
    quota: signedMapByteQuota, duplicateMaps: false, publishSucceeds: false,
    attachment: &unpublishedAttachment)
  checks.expect(
    !unpublishedRefused && unpublishedAttachment.image == 0
      && verifyCalls == beforePublishVerify &+ 1
      && imageUnpins == beforePublishImageUnpins &+ 1
      && unpinCalls &- beforePublishUnpins == pinCalls &- beforePublishPins,
    "a hook publication failure unpins image and maps before attach refuses")

  var drainedHook: UInt64 = 0
  var drainedImage: UInt64 = 0
  let beforeCloseUnpins = unpinCalls
  let beforeCloseImageUnpins = imageUnpins
  let wrongClose = attachment.detachForLastHandleClose(
    HandleCloseOutcome(
      closed: true, lastHandle: true, koid: lifetime.pointee.koid &+ 1,
      kind: TarwinKind.probe),
    { hook, image in
      drainedHook = hook
      drainedImage = image
      return true
    }, { _ in imageUnpins &+= 1 }, { _ in unpinCalls &+= 1 })
  let exactClose = attachment.detachForLastHandleClose(
    HandleCloseOutcome(
      closed: true, lastHandle: true, koid: lifetime.pointee.koid,
      kind: TarwinKind.probe),
    { hook, image in
      drainedHook = hook
      drainedImage = image
      return true
    }, { _ in imageUnpins &+= 1 }, { _ in unpinCalls &+= 1 })
  checks.expect(
    !wrongClose && exactClose && drainedHook == signedProbeHookIdentifier && drainedImage == 777
      && attachment.image == 0 && attachment.objectKoid == 0
      && imageUnpins == beforeCloseImageUnpins &+ 1
      && unpinCalls == beforeCloseUnpins &+ 3,
    "only the exact Probe object's last close drains and detaches the attachment")
  _ = prehandled.pointee.releaseHandle()
}

func nativeProbeCases() -> [GuestCase] {
  [
    GuestCase("probes.maps-and-rings") { context in
      let actors = context.actors
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "maps-and-rings"
      ) { mapsAndRings(&$0, actors: actors) }
    },
    GuestCase("probes.helper-isolation") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "helper-isolation", helperIsolation)
    },
    GuestCase("probes.signed-native") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "signed-native-probe-loading", signedNative)
    },
    GuestCase("probes.resource") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "resource-limits", probeResources)
    },
    GuestCase("probes.overhead") { context in
      measuredBehaviorWithFigures(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "overhead-measurement", overhead)
    },
    GuestCase("probes.hook.tracepoint") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "hook-tracepoint-semantics", tracepointHook)
    },
    GuestCase("probes.hook.function") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "hook-function-semantics", functionHook)
    },
    GuestCase("probes.hook.scheduler") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "hook-scheduler-semantics", schedulerHook)
    },
    GuestCase("probes.hook.syscall") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "hook-syscall-semantics", systemCallHook)
    },
    GuestCase("probes.hook.block-file") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "hook-block-file-semantics", blockAndFileHook)
    },
    GuestCase("probes.hook.packet") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "hook-packet-semantics", packetHook)
    },
    GuestCase("probes.hook.endpoint") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "hook-endpoint-semantics", endpointHook)
    },
    GuestCase("probes.hook.audit") { context in
      measuredBehavior(
        &context, rowKind: "probe-behavior", health: "tarwin-probe-health",
        behavior: "hook-audit-semantics", auditHook)
    },
  ]
}
