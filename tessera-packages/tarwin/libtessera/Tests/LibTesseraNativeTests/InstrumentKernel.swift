import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinCounterCalls
import TarwinCounters
import TarwinObject
import TarwinProbe
import TarwinSyscall
import TarwinTrace

// The kernel side of the section 27.4 and 28.3 calls as one process sees
// it: the kernel's entry dispatcher, its handle table and resource
// directory, its session objects (`TarwinTrace`), its counter scheduling
// (`TarwinCounters`, `TarwinCounterCalls`) and its probe attachment
// (`TarwinProbe`), over storage the test owns. User memory is this
// process's address space, so a user address is a host pointer.
//
// The kernel has no provider that decodes these calls' words yet, so the
// decoding here is the layout LibTessera sends (LT-034, LT-035) and the
// error numbers answered are this file's. What stands in for hardware: a
// counter unit that advances when a test says events happened, and a
// signature check that accepts the images a test signed.
// This file does not import LibTesseraNative, whose domain types carry the
// same names as the kernel's.

/// Counters that advance when the test says events happened in user mode
/// or in the kernel.
final class CounterUnit {
  var selections: [CounterSelection?]
  var values: [UInt64]
  var running: [Bool]
  init(count: Int) {
    selections = Array(repeating: nil, count: count)
    values = Array(repeating: 0, count: count)
    running = Array(repeating: false, count: count)
  }
  func run(_ events: UInt64, kernel: Bool) {
    for index in values.indices {
      guard running[index], let selection = selections[index],
        kernel ? selection.kernel : selection.user
      else { continue }
      values[index] &+= events
    }
  }
  var runningCount: Int { running.count { $0 } }
}

struct CounterUnitHardware: CounterHardware {
  let unit: CounterUnit
  var slots: UInt8 { UInt8(unit.values.count) }
  var overflowInterrupt: Bool { false }
  func width(_ slot: UInt8) -> UInt8 { 64 }
  mutating func claim(_ selection: CounterSelection, busy: UInt64) -> UInt8? {
    for index in unit.values.indices where busy & (1 << UInt64(index)) == 0 {
      unit.selections[index] = selection
      return UInt8(index)
    }
    return nil
  }
  mutating func start(_ slot: UInt8, value: UInt64, interrupt: Bool) {
    unit.values[Int(slot)] = value
    unit.running[Int(slot)] = true
  }
  mutating func stop(_ slot: UInt8) { unit.running[Int(slot)] = false }
  func read(_ slot: UInt8) -> UInt64 { unit.values[Int(slot)] }
  mutating func overflowed() -> UInt64 { 0 }
  mutating func release(_ slot: UInt8) { unit.selections[Int(slot)] = nil }
  mutating func detachSampling(
    _ slot: UInt8, _ selection: CounterSelection, remaining: UInt64
  ) -> Bool { false }
  mutating func endSampling(_ slot: UInt8) {}
  mutating func sampled() -> UInt64 { 0 }
  mutating func takeSample(_ slot: UInt8) -> PreciseSample? { nil }
}

final class SessionBox {
  var session: PerformanceSession
  init(_ session: consuming PerformanceSession) { self.session = session }
}

final class AttachmentBox {
  var attachment = ProbeAttachment()
  var maps: [UInt64] = []
}

final class InstrumentWorld {
  static let rights = TarwinRights.read | TarwinRights.signal | TarwinRights.manage
  let cells: UnsafeMutableBufferPointer<HandleCell>
  let table: UnsafeMutablePointer<HandleTable>
  let resourceSlots: UnsafeMutableBufferPointer<ResourceSlot>
  var directory: ResourceDirectory
  let source = KoidSource()
  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var named: [UInt64: UnsafeMutablePointer<ObjectHeader>] = [:]

  /// The calling process, and who owns each thread and process object.
  let caller: UInt64 = 7
  var owners: [UInt64: UInt64] = [:]
  let counterMemory: UnsafeMutableRawBufferPointer
  let unit = CounterUnit(count: 4)
  var cpu: CpuCounters<CounterUnitHardware>
  var sessions: [UInt64: SessionBox] = [:]

  /// Probe state: the shape of each map object, the images whose signature
  /// verifies, what is attached to which hook point, and what is pinned.
  var shapes: [UInt64: ProbeMapShape] = [:]
  var signed: [[UInt8]] = []
  var attachments: [UInt64: AttachmentBox] = [:]
  var published: [UInt64: UInt64] = [:]
  var pinnedMaps: [UInt64: Int] = [:]
  var pinnedImages = Set<UInt64>()
  var nextPin: UInt64 = 100
  let architecture: ProbeArchitecture
  /// Kernel entries, whatever their outcome.
  var entries = 0

  init(architecture: ProbeArchitecture = .aarch64) {
    self.architecture = architecture
    cells = .allocate(capacity: 256)
    table = .allocate(capacity: 1)
    table.initialize(to: HandleTable(storage: cells, salt: 5)!)
    resourceSlots = .allocate(capacity: TarwinResourceKind.kindCount)
    resourceSlots.initialize(repeating: ResourceSlot())
    directory = ResourceDirectory(slots: resourceSlots)!
    let bytes = CounterSessions.regionBytes(capacity: 64)!
    counterMemory = .allocate(byteCount: Int(bytes), alignment: 64)
    cpu = CpuCounters(
      hardware: CounterUnitHardware(unit: unit),
      sessions: CounterSessions(region: counterMemory, capacity: 64)!)
  }
  deinit {
    table.pointee.drain { _ in }
    for header in headers {
      header.deinitialize(count: 1)
      header.deallocate()
    }
    table.deinitialize(count: 1)
    table.deallocate()
    cells.deinitialize()
    cells.deallocate()
    resourceSlots.deinitialize()
    resourceSlots.deallocate()
    counterMemory.deallocate()
  }

  private func install(kind: UInt32, maximum: UInt64) -> (UnsafeMutablePointer<ObjectHeader>, UInt64)?
  {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: source, ownerJob: 1, kind: kind, maximumRights: maximum)!)
    headers.append(header)
    guard case .installed(let name) = table.pointee.install(header, rights: maximum) else {
      return nil
    }
    precondition(header.pointee.release() == .stillLive)
    named[name] = header
    return (header, name)
  }

  /// A second handle to the object behind `name`.
  func duplicate(_ name: UInt64) -> UInt64 {
    guard let header = named[name],
      case .installed(let other) = table.pointee.install(
        header, rights: header.pointee.maximumRights)
    else { preconditionFailure() }
    named[other] = header
    return other
  }

  /// A thread or process object owned by the caller or by someone else: a
  /// handle to it and its kernel object identifier.
  func target(thread: Bool, own: Bool) -> (handle: UInt64, koid: UInt64) {
    let (header, name) = install(
      kind: thread ? TarwinKind.thread : TarwinKind.process, maximum: InstrumentWorld.rights)!
    owners[header.pointee.koid] = own ? caller : caller + 1
    return (name, header.pointee.koid)
  }

  /// The boot registration of a resource and the caller's handle to it.
  func resource(_ kind: TarwinResourceKind) -> UInt64 {
    let (header, name) = install(kind: TarwinKind.resource, maximum: ResourceDirectory.maximumRights)!
    precondition(directory.register(header.pointee, kind: kind) == .created)
    return name
  }

  /// A resource-typed object that boot never registered.
  func counterfeitResource() -> UInt64 {
    install(kind: TarwinKind.resource, maximum: ResourceDirectory.maximumRights)!.1
  }

  func event() -> UInt64 { install(kind: TarwinKind.event, maximum: InstrumentWorld.rights)!.1 }

  /// A probe map object of the given shape (1 array, 2 hash table, 3 per-CPU
  /// array, 4 ring).
  func map(kind: UInt8, capacity: UInt64, elementSize: UInt64) -> UInt64 {
    let (header, name) = install(kind: TarwinKind.ring, maximum: InstrumentWorld.rights)!
    shapes[header.pointee.koid] = ProbeMapShape(
      kind: ProbeMapKind(rawValue: kind)!, capacity: capacity, elementSize: elementSize)
    return name
  }

  /// The scheduler put this thread of this process on the CPU.
  func switched(thread: UInt64, process: UInt64) { cpu.switched(thread: thread, process: process) }
  func run(_ events: UInt64, kernel: Bool = false) { unit.run(events, kernel: kernel) }

  /// A probe image as the compile service emits it, for hook family `hook`
  /// at point `point`, declaring `maps`. Signed when `sign` is set.
  func image(hook: UInt8, point: UInt64, maps: [(kind: UInt8, capacity: UInt64, elementSize: UInt64)], sign: Bool = true)
    -> [UInt8]
  {
    let shapes = maps.map {
      ProbeMapShape(kind: ProbeMapKind(rawValue: $0.kind)!, capacity: $0.capacity, elementSize: $0.elementSize)
    }
    let bytes = makeProbeImage(
      architecture: architecture, hook: ProbeHook(rawValue: hook)!, point: point, maps: shapes)
    if sign { signed.append(bytes) }
    return bytes
  }

  var attachedCount: Int { published.count }
  func isProbe(_ name: UInt64) -> Bool { named[name]?.pointee.kind == TarwinKind.probe }
  func attachedImage(at point: UInt64) -> Bool { published[point] != nil }
}

private func put(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64, _ width: Int) {
  for i in 0..<width { bytes[at + i] = UInt8((value >> (UInt64(i) * 8)) & 255) }
}

/// The canonical probe container of PR-016: one read/execute load at
/// 0x1000 holding sixteen bytes of text, the manifest section, the section
/// names and four section headers.
func makeProbeImage(
  architecture: ProbeArchitecture, hook: ProbeHook, point: UInt64, maps: [ProbeMapShape]
) -> [UInt8] {
  let manifest = Int(ProbeManifestLayout.headerBytes) + maps.count * Int(ProbeManifestLayout.mapBytes)
  let names = 0x1010 + manifest
  let strings: [UInt8] = [0] + Array(".text".utf8) + [0] + Array(".tarwin.probe".utf8) + [0]
    + Array(".shstrtab".utf8) + [0]
  let headers = (names + strings.count + 7) & ~7
  var bytes = [UInt8](repeating: 0, count: headers + 4 * 64)
  bytes[0] = 0x7f
  bytes[1] = 69
  bytes[2] = 76
  bytes[3] = 70
  bytes[4] = 2
  bytes[5] = 1
  bytes[6] = 1
  put(&bytes, 16, 3, 2)
  put(&bytes, 18, architecture == .aarch64 ? 183 : architecture == .x64 ? 62 : 243, 2)
  put(&bytes, 20, 1, 4)
  put(&bytes, 24, 0x1000, 8)
  put(&bytes, 32, 0x40, 8)
  put(&bytes, 40, UInt64(headers), 8)
  put(&bytes, 52, 64, 2)
  put(&bytes, 54, 56, 2)
  put(&bytes, 56, 1, 2)
  put(&bytes, 58, 64, 2)
  put(&bytes, 60, 4, 2)
  put(&bytes, 62, 3, 2)
  put(&bytes, 0x40, 1, 4)
  put(&bytes, 0x44, 5, 4)
  put(&bytes, 0x48, 0x1000, 8)
  put(&bytes, 0x50, 0x1000, 8)
  put(&bytes, 0x60, 0x10, 8)
  put(&bytes, 0x68, 0x10, 8)
  put(&bytes, 0x70, 0x1000, 8)
  let pad: [UInt8]
  switch architecture {
  case .x64: pad = [0xf3, 0x0f, 0x1e, 0xfa]
  case .aarch64: pad = [0x5f, 0x24, 0x03, 0xd5]
  case .rv64: pad = [0x17, 0, 0, 0]
  }
  for entry in [0, 8] {
    for i in pad.indices { bytes[0x1000 + entry + i] = pad[i] }
  }
  let encoded = encodeProbeManifest(
    hook: hook, hookIdentifier: point, architecture: architecture,
    train: ProbeTrainVersion(year: 26, month: 11, week: 1),
    hardening: ProbeHardeningPolicy.minimumWord(for: architecture),
    worstCaseCost: 19, mapCount: UInt64(maps.count), map: { maps[Int($0)] },
    write: { at, byte in
      bytes[0x1010 + Int(at)] = byte
      return true
    })
  precondition(encoded)
  for i in strings.indices { bytes[names + i] = strings[i] }
  func section(
    _ index: Int, name: UInt64, type: UInt64, flags: UInt64, address: UInt64, offset: UInt64,
    size: UInt64, alignment: UInt64
  ) {
    let at = headers + index * 64
    put(&bytes, at, name, 4)
    put(&bytes, at + 4, type, 4)
    put(&bytes, at + 8, flags, 8)
    put(&bytes, at + 16, address, 8)
    put(&bytes, at + 24, offset, 8)
    put(&bytes, at + 32, size, 8)
    put(&bytes, at + 48, alignment, 8)
  }
  section(1, name: 1, type: 1, flags: 6, address: 0x1000, offset: 0x1000, size: 0x10, alignment: 16)
  section(
    2, name: 7, type: 1, flags: 0, address: 0, offset: 0x1010, size: UInt64(manifest),
    alignment: 8)
  section(
    3, name: 21, type: 3, flags: 0, address: 0, offset: UInt64(names),
    size: UInt64(strings.count), alignment: 1)
  return bytes
}

enum Lookup {
  case success(UnsafeMutablePointer<ObjectHeader>)
  case failure(UInt32)
}

struct InstrumentCalls: CallProvider {
  let world: InstrumentWorld

  func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.performanceSessionCreate: return 2
    case TarwinCall.performanceSessionStart: return 4
    case TarwinCall.performanceSessionRead, TarwinCall.performanceSessionStop,
      TarwinCall.handleClose:
      return 1
    case TarwinCall.probeAttach: return 7
    default: return nil
    }
  }

  func copyUserWords(from address: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard let from = UnsafePointer<UInt64>(bitPattern: UInt(address)) else { return false }
    for i in into.indices { into[i] = from[i] }
    return true
  }

  private func error(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 1)) }

  private func object(_ name: UInt64, kind: UInt32) -> Lookup
  {
    guard let header = world.named[name] else { return .failure(2) }
    return header.pointee.kind == kind ? .success(header) : .failure(3)
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch number {
    case TarwinCall.performanceSessionCreate: return create(scope: words[0], name: words[1])
    case TarwinCall.handleClose: return close(words[0])
    case TarwinCall.probeAttach: return attach(words)
    default: break
    }
    guard case .success(let header) = object(words[0], kind: TarwinKind.performanceSession),
      let box = world.sessions[header.pointee.koid]
    else { return error(world.named[words[0]] == nil ? 2 : 3) }
    var selection: CounterSelection?
    if number == TarwinCall.performanceSessionStart {
      selection = CounterSelection(word: words[1], raw: words[2], period: words[3])
      guard selection != nil else { return error(1) }
    }
    guard box.session.usable(by: world.caller) else { return error(4) }
    guard
      let answer = performanceSessionCall(
        number, &box.session, caller: world.caller, selection: selection, on: &world.cpu,
        elsewhere: {})
    else { return error(23) }
    return CallResult(first: answer)
  }

  private func create(scope: UInt64, name: UInt64) -> CallResult {
    var session: PerformanceSession?
    switch scope {
    case 1, 2:
      let made = object(name, kind: scope == 1 ? TarwinKind.thread : TarwinKind.process)
      guard case .success(let target) = made else {
        if case .failure(let code) = made { return error(code) }
        return error(1)
      }
      let koid = target.pointee.koid
      session = createOwnedPerformanceSession(
        TarwinCall.performanceSessionCreate, scope == 1 ? .thread : .process, koid,
        world.owners[koid] ?? 0, world.caller)
    case 3:
      let made = object(name, kind: TarwinKind.resource)
      guard case .success(let debug) = made else {
        if case .failure(let code) = made { return error(code) }
        return error(1)
      }
      session = createSystemPerformanceSession(
        TarwinCall.performanceSessionCreate, 0, world.caller, debugResource: debug.pointee,
        resources: world.directory)
    default: return error(1)
    }
    guard let session else { return error(4) }
    guard
      let (header, handle) = world.installSession()
    else { return error(33) }
    world.sessions[header.pointee.koid] = SessionBox(session)
    return CallResult(first: handle)
  }

  private func close(_ name: UInt64) -> CallResult {
    let outcome = world.table.pointee.closeDetailed(name, retire: { _ in })
    guard outcome.closed else { return error(2) }
    world.named[name] = nil
    guard outcome.lastHandle else { return CallResult() }
    if outcome.kind == TarwinKind.performanceSession, let box = world.sessions[outcome.koid] {
      _ = performanceSessionDestroyed(&box.session, on: &world.cpu, elsewhere: {})
      world.sessions[outcome.koid] = nil
    }
    if outcome.kind == TarwinKind.probe, let box = world.attachments[outcome.koid] {
      let world = world
      let detached = box.attachment.detachForLastHandleClose(
        outcome,
        { point, _ in
          world.published[point] = nil
          return true
        }, { world.pinnedImages.remove($0) },
        { pin in
          world.pinnedMaps[pin, default: 1] -= 1
          if world.pinnedMaps[pin] == 0 { world.pinnedMaps[pin] = nil }
        })
      if detached { world.attachments[outcome.koid] = nil }
    }
    return CallResult()
  }

  private func attach(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let made = object(words[0], kind: TarwinKind.resource)
    guard case .success(let resource) = made else {
      if case .failure(let code) = made { return error(code) }
      return error(1)
    }
    guard let hook = ProbeHook(rawValue: UInt8(truncatingIfNeeded: words[1])), words[1] < 256,
      words[4] != 0, words[4] <= 1 << 20, words[6] <= 64,
      let image = UnsafePointer<UInt8>(bitPattern: UInt(words[3]))
    else { return error(1) }
    let length = words[4]
    var maps: [ProbeMapObject] = []
    if words[6] != 0 {
      guard let names = UnsafePointer<UInt64>(bitPattern: UInt(words[5])) else { return error(1) }
      for index in 0..<Int(words[6]) {
        guard let header = world.named[names[index]] else { return error(2) }
        guard let shape = world.shapes[header.pointee.koid] else { return error(3) }
        maps.append(ProbeMapObject(object: header.pointee.koid, shape: shape))
      }
    }
    let bytes = Array(UnsafeBufferPointer(start: image, count: Int(length)))
    let world = world
    guard let probe = world.makeProbeObject() else { return error(30) }
    let box = AttachmentBox()
    let attached = attachSignedProbeImage(
      TarwinCall.probeAttach, &box.attachment, resource: resource.pointee,
      resources: world.directory, probeObject: probe.pointee,
      module: 1, hookToken: words[2], hook: hook,
      imageLength: length, imageRead: { bytes[Int($0)] },
      architecture: world.architecture,
      hardening: ProbeHardeningPolicy.minimumWord(for: world.architecture),
      train: ProbeTrainVersion(year: 26, month: 11, week: 1),
      cpus: 4, byteQuota: 1 << 24,
      attachmentMap: { $0 < UInt64(maps.count) ? maps[Int($0)] : nil },
      pinMap: { koid in
        world.pinnedMaps[koid, default: 0] += 1
        return koid
      },
      unpinMap: { pin in
        world.pinnedMaps[pin, default: 1] -= 1
        if world.pinnedMaps[pin] == 0 { world.pinnedMaps[pin] = nil }
      },
      verifyAndPin: { _, _ in
        guard world.signed.contains(bytes) else { return 0 }
        world.nextPin += 1
        world.pinnedImages.insert(world.nextPin)
        return world.nextPin
      },
      publish: { point, image in
        guard world.published[point] == nil else { return false }
        world.published[point] = image
        return true
      },
      unpin: { world.pinnedImages.remove($0) })
    guard attached else { return error(4) }
    guard case .installed(let name) = world.table.pointee.install(probe, rights: ProbeObjectRights.maximum)
    else { return error(33) }
    precondition(probe.pointee.release() == .stillLive)
    world.named[name] = probe
    world.attachments[probe.pointee.koid] = box
    return CallResult(first: name)
  }
}

extension InstrumentWorld {
  fileprivate func installSession() -> (UnsafeMutablePointer<ObjectHeader>, UInt64)? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: source, ownerJob: 1, kind: TarwinKind.performanceSession,
        maximumRights: InstrumentWorld.rights)!)
    headers.append(header)
    guard case .installed(let name) = table.pointee.install(header, rights: InstrumentWorld.rights)
    else { return nil }
    precondition(header.pointee.release() == .stillLive)
    named[name] = header
    return (header, name)
  }

  /// A probe object no handle names yet.
  fileprivate func makeProbeObject() -> UnsafeMutablePointer<ObjectHeader>? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: source, ownerJob: 1, kind: TarwinKind.probe,
        maximumRights: ProbeObjectRights.maximum)!)
    headers.append(header)
    return header
  }
}

struct InstrumentGate: NativeGate {
  let isa: CallISA
  let world: InstrumentWorld

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    world.entries += 1
    return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 16) { scratch in
      var provider = InstrumentCalls(world: world)
      let dispatched = dispatchCall(
        isa: isa, savedPC: 0x8004, libraryCode: 0x8000..<0x9000, userRange: 0x1000..<(1 << 48),
        number: number, registers: registers, scratch: scratch, provider: &provider)
      guard case .returned(let result) = dispatched else { return CallResult(status: 90 | 1 << 32) }
      return result
    }
  }
}

// The kernel's own sample writer and parser, so a test names no kernel type.

/// One sample record as the kernel writes it; empty when it writes none.
func kernelSampleRecord(
  time: UInt64, target: UInt64, backend: UInt8, sampledPC: UInt64, frames: [UInt64],
  shadows: [UInt64]
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  let length = writePerformanceSample(
    time, target, backend: PerformanceSampleBackend(rawValue: backend)!, sampledPC: sampledPC,
    firstFrame: frames.isEmpty ? 0 : 1,
    frameStep: { frame in
      frame <= UInt64(frames.count) ? (frame == UInt64(frames.count) ? 0 : frame + 1, frames[Int(frame) - 1]) : nil
    },
    shadowPC: { $0 < UInt64(shadows.count) ? shadows[Int($0)] : nil },
    capacity: UInt64(bytes.count),
    write: { at, byte in
      bytes[Int(at)] = byte
      return true
    })
  return Array(bytes[0..<Int(length)])
}

/// What the kernel's parser makes of a record: its two counts, or nil.
func kernelParsesSample(_ bytes: [UInt8]) -> (frames: Int, shadows: Int)? {
  guard let header = parsePerformanceSample(UInt64(bytes.count), { bytes[Int($0)] }) else {
    return nil
  }
  return (Int(header.frameCount), Int(header.shadowCount))
}

/// A probe ring map as the kernel owns it: its storage, the head it
/// publishes and the tail its reader releases.
final class KernelRing {
  let slots: UnsafeMutableRawBufferPointer
  let head: UnsafeMutablePointer<Atomic<UInt64>>
  let tail: UnsafeMutablePointer<Atomic<UInt64>>
  var ring: ProbeRingMap
  let shape: ProbeMapShape
  var consumer: ProbeRingConsumer

  init?(capacity: UInt64, recordBytes: UInt64) {
    shape = ProbeMapShape(kind: .ring, capacity: capacity, elementSize: recordBytes)
    guard validProbeMapShape(shape), let consumer = ProbeRingConsumer(shape: shape) else {
      return nil
    }
    self.consumer = consumer
    slots = .allocate(byteCount: Int(capacity * recordBytes), alignment: 64)
    guard let ring = ProbeRingMap(shape: shape, byteQuota: 1 << 26, slots: slots) else {
      slots.deallocate()
      return nil
    }
    self.ring = ring
    head = .allocate(capacity: 1)
    head.initialize(to: Atomic(0))
    tail = .allocate(capacity: 1)
    tail.initialize(to: Atomic(0))
  }
  deinit {
    slots.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }

  var dropped: UInt64 { ring.dropped }
  var released: UInt64 { tail.pointee.load(ordering: .sequentiallyConsistent) }

  /// A probe on a tracepoint writes one record. False when the ring is full.
  func emit(_ record: [UInt8]) -> Bool {
    let head = head
    return ring.emit(
      hook: .tracepoint, bytes: record.count,
      consumed: tail.pointee.load(ordering: .acquiring), read: { record[$0] },
      publish: { head.pointee.store($0, ordering: .releasing) })
  }

  /// Something other than the kernel scribbles on the published count.
  func corruptHead(_ value: UInt64) { head.pointee.store(value, ordering: .sequentiallyConsistent) }

  /// The kernel's own consumer takes one record from the same ring:
  /// "empty", "invalid", or the record.
  func kernelConsume() -> (String, [UInt8]) {
    var taken: [UInt8] = []
    let slots = slots
    let tail = tail
    let size = UInt64(ring.recordBytes)
    let result = consumer.step(
      head: head.pointee.load(ordering: .acquiring),
      copyByte: { slot, offset in slots[Int(slot * size + offset)] },
      sink: { count, read in
        taken = (0..<count).map { read($0) }
        return true
      },
      releaseTail: { tail.pointee.store($0, ordering: .releasing) })
    switch result {
    case .empty: return ("empty", [])
    case .progress: return ("record", taken)
    default: return ("invalid", [])
    }
  }
}
