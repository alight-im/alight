import FuzzCore
import Synchronization
import TarwinProbe

/// One kernel object at a fixed address, as a pinned map object is.
final class Pinned<Value: ~Copyable> {
  let pointer: UnsafeMutablePointer<Value>

  init(_ value: consuming Value) {
    pointer = .allocate(capacity: 1)
    pointer.initialize(to: value)
  }

  deinit {
    pointer.deinitialize(count: 1)
    pointer.deallocate()
  }
}

/// The helper frames of eight CPUs and one hit's frame on one of them.
final class HelperHarness {
  static let cpus: UInt64 = 8
  let slots: UnsafeMutableRawBufferPointer
  let frames: ProbeHelperFrames
  let bindings: UnsafeMutablePointer<ProbeMapBinding>
  let count: Int

  init?(_ maps: [ProbeMapBinding]) {
    guard let bytes = ProbeHelperFrames.storageBytes(cpus: Self.cpus) else { return nil }
    slots = .allocate(byteCount: Int(bytes), alignment: 16)
    guard let frames = ProbeHelperFrames(storage: slots, cpus: Self.cpus) else {
      slots.deallocate()
      return nil
    }
    self.frames = frames
    count = maps.count
    bindings = .allocate(capacity: max(1, maps.count))
    for (index, map) in maps.enumerated() { (bindings + index).initialize(to: map) }
  }

  deinit {
    bindings.deinitialize(count: count)
    bindings.deallocate()
    slots.deallocate()
  }

  /// One hit: `body` stands for the image and reaches its frame the way a
  /// helper entry does, through the CPU's slot. Returns the dispatcher's
  /// word, whether the image was entered, and the faults its helpers took.
  func hit(
    hook: ProbeHook, cpu: UInt64, packet: UnsafeRawBufferPointer = .init(start: nil, count: 0),
    returning word: UInt64, _ body: (UnsafeMutablePointer<ProbeHelperFrame>) -> Void
  ) -> (word: UInt64, entered: Bool, faults: UInt64)? {
    guard
      var frame = ProbeHelperFrame(
        hook: hook, cpu: cpu, maps: UnsafeBufferPointer(start: bindings, count: count),
        packet: packet)
    else { return nil }
    var entered = false
    let result = frames.run(&frame) {
      entered = true
      if let current = frames.current(cpu: cpu) { body(current) }
      return word
    }
    return (result, entered, frame.faults)
  }
}

extension ProbeFuzz {
  static let failedWord: UInt64 = 0xff

  private static func hitVerdict(
    _ hit: (word: UInt64, entered: Bool, faults: UInt64)?, cpu: UInt64, returned: UInt64,
    _ evaluation: inout FuzzEvaluation
  ) {
    guard let hit else {
      evaluation.fail("faulted-hit-not-failed")
      return
    }
    if cpu >= HelperHarness.cpus {
      evaluation.require(!hit.entered && hit.word == failedWord, "faulted-hit-not-failed")
      evaluation.edge("helpers:cpu-outside-table")
    } else {
      evaluation.require(
        hit.entered && hit.word == (hit.faults == 0 ? returned : failedWord),
        "faulted-hit-not-failed")
      evaluation.edge("helpers:hit:\(hit.faults == 0 ? "clean" : "faulted")")
    }
  }

  // MARK: Arrays and per-CPU arrays

  static func elements(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "elements")
    let hook = hooks[Int(bytes.u8()) % hooks.count]
    let perCPU = bytes.u8() & 1 == 1
    let capacity = 1 + UInt64(bytes.u8() % 12)
    let elementSize = 1 + UInt64(bytes.u8() % 24)
    let cpus = perCPU ? 1 + UInt64(bytes.u8() % 4) : 1
    let cpu = word(&bytes)
    let adoption = bytes.u8()
    let shape = ProbeMapShape(
      kind: perCPU ? .perCpu : .arrayMap, capacity: capacity, elementSize: elementSize)
    let size = Int(cpus * capacity * elementSize)
    let storage = GuardedStorage(count: size)

    // The owner adopts exactly the storage the shape needs, inside its quota.
    let wrong: ProbeElementMap?
    switch adoption % 4 {
    case 1:
      wrong = ProbeElementMap(
        shape: shape, cpus: cpus, byteQuota: UInt64(size), slots: storage.region(count: size - 1))
    case 2:
      wrong = ProbeElementMap(
        shape: shape, cpus: cpus, byteQuota: UInt64(size) + 8,
        slots: storage.region(count: size + 1))
    case 3:
      wrong = ProbeElementMap(
        shape: shape, cpus: cpus, byteQuota: UInt64(size) - 1, slots: storage.region)
    default: wrong = nil
    }
    if wrong != nil || storage.snapshot() != storage.expected([UInt8](repeating: GuardedStorage.fill, count: size)) {
      evaluation.fail("map-adopted-wrong-storage")
      return evaluation
    }
    guard
      let map = ProbeElementMap(
        shape: shape, cpus: cpus, byteQuota: UInt64(size), slots: storage.region)
    else {
      evaluation.fail("valid-map-access-faulted")
      return evaluation
    }
    var model = [UInt8](repeating: 0, count: size)
    evaluation.require(storage.snapshot() == storage.expected(model), "map-not-zeroed")
    // The service that owns the Memory object may fill lookup state before or
    // while a probe uses it. Give every element nonzero content after proving
    // adoption zeroed the object, so a filter's read is checked against real
    // data rather than accidentally passing on an all-zero map.
    for index in 0..<size {
      let byte = UInt8(truncatingIfNeeded: index &* 37 &+ 11)
      storage.region[index] = byte
      model[index] = byte
    }
    let pinned = Pinned(map)
    let lock = Pinned(ProbeMapLock())
    guard
      let harness = HelperHarness([
        ProbeMapBinding(map: .elements(pinned.pointer), lock: UnsafePointer(lock.pointer))
      ])
    else {
      evaluation.fail("faulted-hit-not-failed")
      return evaluation
    }
    let operations = Int(bytes.u8() % 13)
    let hit = harness.hit(hook: hook, cpu: cpu, returning: 0) { frame in
      for _ in 0..<operations {
        let kind = bytes.u8()
        let mapIndex = kind & 0x80 == 0 ? 0 : word(&bytes)
        let element = word(&bytes)
        let offset = word(&bytes)
        let width = kind & 0x40 == 0 ? [1, 2, 4, 8][Int(kind >> 4) & 3] : word(&bytes)
        let stores = kind & 1 == 1
        let value = stores ? bytes.u64() : 0
        let shaped =
          mapIndex == 0 && [1, 2, 4, 8].contains(width) && element < capacity
          && offset < elementSize && width <= elementSize - offset && (!perCPU || cpu < cpus)
        // Reading is not one of section 27.3's mutating effects: every hook,
        // including both filters, reads its declared array or per-CPU array.
        // Only stores are confined to observing hooks.
        let valid = shaped && (!stores || writesMaps(hook))
        let at = shaped ? Int(((perCPU ? cpu : 0) * capacity + element) * elementSize + offset) : 0
        let before = frame.pointee.faults
        var loaded: UInt64 = 0
        if stores {
          frame.pointee.mapStore(mapIndex, element, offset, width, value)
        } else {
          loaded = frame.pointee.mapLoad(mapIndex, element, offset, width)
        }
        let faulted = frame.pointee.faults != before
        if valid {
          if stores {
            for index in 0..<Int(width) {
              model[at + index] = UInt8(truncatingIfNeeded: value >> UInt64(8 * index))
            }
          }
          evaluation.require(!faulted, "valid-map-access-faulted")
          evaluation.require(stores || loaded == little(model, at, Int(width)), "map-load-differs")
          evaluation.edge("elements:\(stores ? "store" : "load"):\(width):\(perCPU)")
          if !stores && !writesMaps(hook) {
            evaluation.edge("elements:filter-load:served")
          }
        } else {
          evaluation.require(faulted && (stores || loaded == 0), "invalid-map-access-served")
          if shaped && stores && !writesMaps(hook) {
            evaluation.edge("elements:filter-store-faulted")
          }
          let reason =
            !shaped
            ? (mapIndex != 0
              ? "map" : ![1, 2, 4, 8].contains(width)
                ? "width" : element >= capacity ? "element" : perCPU && cpu >= cpus ? "cpu" : "offset")
            : "filter"
          evaluation.edge("elements:refused:\(reason)")
        }
        if storage.snapshot() != storage.expected(model) {
          evaluation.fail(writesMaps(hook) ? "map-wrote-outside-element" : "filter-hook-touched-map")
          return
        }
      }
    }
    hitVerdict(hit, cpu: cpu, returned: 0, &evaluation)
    evaluation.outcome = "elements:\(evaluation.failures.isEmpty ? "held" : "broken")"
    evaluation.edge("outcome:elements")
    return evaluation
  }

  static func elementSeeds() -> [[UInt8]] {
    // hook, per-CPU, capacity - 1, element size - 1, [CPUs - 1], CPU,
    // adoption, operations; per operation kind, element, offset, [value].
    var out: [[UInt8]] = []
    for adoption in 0..<4 as Range<UInt8> {
      out.append([3, 0, 0, 3, 15, 0, adoption, 3, 0x31, 2, 8] + [1, 2, 3, 4, 5, 6, 7, 8] + [0x30, 2, 8, 0x10, 2, 14, 0x00, 3, 15])
    }
    out.append([3, 0, 0, 3, 15, 0, 0, 5, 0x30, 4, 0, 0x30, 3, 9, 0x20, 3, 13, 0x30, 0xbf, 0, 0x30, 3, 0xa9])  // element, offset, width
    out.append([3, 0, 0, 3, 15, 0, 0, 3, 0x40, 0, 0, 3, 0x40, 0, 0, 0, 0xb0, 1, 0, 0])  // width 3, width 0, map 1
    out.append([3, 0, 0, 3, 15, 0, 0, 2, 0x31, 3, 9] + [9, 9, 9, 9, 9, 9, 9, 9] + [0x30, 3, 8])  // store past the element
    out.append([3, 0, 1, 3, 15, 3, 2, 0, 2, 0x31, 3, 8] + [1, 2, 3, 4, 5, 6, 7, 8] + [0x30, 3, 8])  // per-CPU, CPU 2
    out.append([3, 0, 1, 3, 15, 1, 2, 0, 2, 0x31, 3, 8] + [1, 2, 3, 4, 5, 6, 7, 8] + [0x30, 3, 8])  // CPU without a copy
    out.append([3, 0, 0, 3, 15, 9, 0, 1, 0x30, 0, 0])  // CPU without a frame slot
    out.append([3, 8, 0, 3, 15, 0, 0, 2, 0x31, 2, 0] + [1, 2, 3, 4, 5, 6, 7, 8] + [0x30, 2, 0])  // packet filter
    out.append([3, 9, 0, 3, 15, 0, 0, 2, 0x31, 2, 0] + [1, 2, 3, 4, 5, 6, 7, 8] + [0x30, 2, 0])  // endpoint filter
    // Both filters on both CPUs of a two-CPU array: the read is served from
    // the hit CPU's copy and the otherwise identical store is the forbidden
    // mutation. Needing both copies exact refuses first-copy and last-copy
    // implementations alike.
    let perCpuFilterLoadStore: [UInt8] = [0x30, 2, 0, 0x31, 2, 0] + [1, 2, 3, 4, 5, 6, 7, 8]
    out.append([3, 8, 1, 3, 7, 1, 0, 0, 2] + perCpuFilterLoadStore)
    out.append([3, 8, 1, 3, 7, 1, 1, 0, 2] + perCpuFilterLoadStore)
    out.append([3, 9, 1, 3, 7, 1, 0, 0, 2] + perCpuFilterLoadStore)
    out.append([3, 9, 1, 3, 7, 1, 1, 0, 2] + perCpuFilterLoadStore)
    return out
  }

  // MARK: Hash tables

  static func hash(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "hash")
    let hook = hooks[Int(bytes.u8()) % hooks.count]
    let capacity: UInt64 = [1, 2, 5, 16, 64, 128][Int(bytes.u8() % 6)]
    let key = (bytes.u64(), bytes.u64())
    let size = Int(capacity * 24)
    let storage = GuardedStorage(count: size)
    if ProbeHashMap(capacity: capacity, byteQuota: UInt64(size) - 1, slots: storage.region) != nil
      || ProbeHashMap(capacity: capacity, byteQuota: UInt64(size), slots: storage.region(count: size - 24)) != nil
    {
      evaluation.fail("map-adopted-wrong-storage")
      return evaluation
    }
    let spare = GuardedStorage(count: 8)
    guard let table = ProbeHashMap(capacity: capacity, byteQuota: UInt64(size), slots: storage.region),
      let array = ProbeElementMap(
        shape: ProbeMapShape(kind: .arrayMap, capacity: 1, elementSize: 8), cpus: 1, byteQuota: 8,
        slots: spare.region)
    else {
      evaluation.fail("hash-update-refused")
      return evaluation
    }
    evaluation.require(
      storage.snapshot() == storage.expected([UInt8](repeating: 0, count: size)), "map-not-zeroed")
    let pinned = Pinned(table)
    let other = Pinned(array)
    let lock = Pinned(ProbeMapLock())
    let otherLock = Pinned(ProbeMapLock())
    guard
      let harness = HelperHarness([
        ProbeMapBinding(map: .hash(pinned.pointer, key: key), lock: UnsafePointer(lock.pointer)),
        ProbeMapBinding(map: .elements(other.pointer), lock: UnsafePointer(otherLock.pointer)),
      ])
    else {
      evaluation.fail("faulted-hit-not-failed")
      return evaluation
    }
    var model: [UInt64: UInt64] = [:]
    // A filter's lookup table is useful because its owner filled it outside
    // the probe hit. Populate one recurrent key through the map-owner side
    // before the hit; operation key 5 below then distinguishes a served
    // filter read from a mutation that accidentally became visible.
    let ownerKey = UInt64(5) &* 0x9e37_79b9_7f4a_7c15
    let ownerValue: UInt64 = 0x5eed_0000_0000_0005
    let ownerInsert = pinned.pointer.pointee.operate(
      hook: .tracepoint, key: ownerKey, value: ownerValue,
      hash: probeKeyedHash(ownerKey, key: key), operation: .insert)
    evaluation.require(ownerInsert.status == .inserted, "hash-update-refused")
    if ownerInsert.status == .inserted { model[ownerKey] = ownerValue }
    let window = Int(min(capacity, 64))
    let operations = Int(bytes.u8())
    let hit = harness.hit(hook: hook, cpu: 1, returning: 0) { frame in
      var step = 0
      while step < operations && !bytes.exhausted {
        step += 1
        let kind = bytes.u8()
        let mapIndex: UInt64 = kind & 0xc0 == 0xc0 ? UInt64(bytes.u8()) : 0
        let selected = bytes.u8()
        // A small pool so keys recur, with a few wide keys among them.
        let probeKey =
          selected < 200 ? UInt64(selected) &* 0x9e37_79b9_7f4a_7c15 : boundaries[Int(selected) % boundaries.count]
        let value = UInt64(bytes.u8()) << 56 | UInt64(step)
        let operation = kind % 3
        // Lookup is read-only and is therefore valid at every hook, including
        // the filters. Insert and erase remain mutating operations of the
        // observing hooks alone.
        let valid = mapIndex == 0 && (operation == 0 || writesMaps(hook))
        let before = frame.pointee.faults
        let reply: UInt64
        switch operation {
        case 0: reply = frame.pointee.hashLookup(mapIndex, probeKey, ~value)
        case 1: reply = frame.pointee.hashInsert(mapIndex, probeKey, value)
        default: reply = frame.pointee.hashErase(mapIndex, probeKey)
        }
        let faulted = frame.pointee.faults != before
        guard valid else {
          evaluation.require(faulted && reply == 0, "invalid-map-access-served")
          evaluation.edge("hash:refused:\(mapIndex != 0 ? "map" : "filter")")
          continue
        }
        evaluation.require(!faulted, "valid-map-access-faulted")
        switch operation {
        case 0:
          evaluation.require(reply == model[probeKey] ?? ~value, "hash-lookup-differs")
          evaluation.edge("hash:lookup:\(model[probeKey] != nil)")
          if !writesMaps(hook) {
            evaluation.edge("hash:filter-lookup:\(model[probeKey] != nil)")
          }
        case 1:
          if reply == 1 {
            evaluation.edge("hash:insert:\(model[probeKey] != nil ? "replaced" : "added")")
            model[probeKey] = value
          } else {
            // A present key is always replaced, and a table with a free
            // slot in every collision window always has room.
            evaluation.require(
              reply == 0 && model[probeKey] == nil && model.count >= window, "hash-update-refused")
            evaluation.edge("hash:insert:full:\(model.count == Int(capacity))")
          }
        default:
          evaluation.require(reply == (model[probeKey] != nil ? 1 : 0), "hash-erase-differs")
          evaluation.edge("hash:erase:\(model[probeKey] != nil)")
          model[probeKey] = nil
        }
      }
    }
    hitVerdict(hit, cpu: 1, returned: 0, &evaluation)

    // The table itself: only canonical slots, exactly the model's entries,
    // nothing outside its storage and nothing in the neighboring map.
    let image = storage.snapshot()
    let band = GuardedStorage.band
    evaluation.require(
      Array(image[..<band]) == [UInt8](repeating: GuardedStorage.fill, count: band)
        && Array(image[(band + size)...]) == [UInt8](repeating: GuardedStorage.fill, count: band)
        && spare.snapshot() == spare.expected([UInt8](repeating: 0, count: 8)),
      "hash-wrote-outside-table")
    var stored: [UInt64: UInt64] = [:]
    var canonical = true
    var duplicate = false
    for slot in 0..<Int(capacity) {
      let at = band + slot * 24
      let state = image[at]
      canonical = canonical && state <= 2 && !image[(at + 1)..<(at + 8)].contains { $0 != 0 }
      if state == 0 { canonical = canonical && !image[(at + 8)..<(at + 24)].contains { $0 != 0 } }
      if state == 1 {
        duplicate = duplicate || stored[little(image, at + 8, 8)] != nil
        stored[little(image, at + 8, 8)] = little(image, at + 16, 8)
      }
    }
    evaluation.require(canonical && pinned.pointer.pointee.canonicallyEncoded(), "hash-not-canonical")
    // Reads leave no representation of their own. Whatever the hook, the
    // canonical table is exactly the owner/model mutation history: a filter's
    // failed insert or erase neither adds nor removes an entry.
    evaluation.require(stored == model && !duplicate, writesMaps(hook) ? "hash-lookup-differs" : "filter-hook-touched-map")
    evaluation.outcome = "hash:\(evaluation.failures.isEmpty ? "held" : "broken")"
    evaluation.edge("outcome:hash")
    evaluation.edge("hash:fill:\(model.count * 4 / Int(capacity))")
    return evaluation
  }

  static func hashSeeds() -> [[UInt8]] {
    // hook, capacity choice, sixteen key bytes, operations; per operation
    // kind, key selector, value byte.
    let key: [UInt8] = Array(1...16)
    func seed(_ hook: UInt8, _ capacity: UInt8, _ operations: [[UInt8]]) -> [UInt8] {
      [4, hook, capacity] + key + [UInt8(operations.count)] + operations.flatMap { $0 }
    }
    var out = [
      seed(0, 3, [[1, 5, 1], [0, 5, 0], [1, 5, 2], [0, 5, 0], [2, 5, 0], [0, 5, 0], [2, 5, 0], [0, 9, 0]]),
      seed(0, 0, [[1, 5, 1], [1, 6, 1], [0, 5, 0], [2, 5, 0], [1, 6, 1], [0, 6, 0]]),  // one slot
      seed(0, 1, [[1, 1, 1], [1, 2, 1], [1, 3, 1], [2, 1, 0], [1, 3, 2], [1, 4, 1], [0, 2, 0]]),
      seed(8, 3, [[1, 5, 1], [0, 5, 0], [2, 5, 0]]),  // packet filter
      seed(9, 3, [[1, 5, 1], [0, 5, 0], [2, 5, 0]]),  // endpoint filter
      seed(0, 3, [[0xc1, 1, 5, 1], [0xc0, 1, 5, 0], [0xc2, 9, 5, 0]]),  // another kind of map
      seed(0, 3, [[1, 201, 1], [1, 240, 2], [0, 201, 0], [0, 240, 0]]),  // wide keys
    ]
    // Fill a table past its collision window and remove from the middle.
    for capacity in [2, 3, 4, 5] as [UInt8] {
      var operations: [[UInt8]] = []
      for index in 0..<90 as Range<UInt8> { operations.append([1, index, index]) }
      for index in stride(from: 0, to: 90, by: 7) as StrideTo<UInt8> { operations.append([2, index, 0]) }
      for index in 0..<16 as Range<UInt8> { operations.append([index % 2, 100 + index, 1]) }
      out.append(seed(0, capacity, operations))
    }
    return out
  }

  // MARK: Rings

  static func ring(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "ring")
    let hook = hooks[Int(bytes.u8()) % hooks.count]
    let sizeSelector = bytes.u8()
    let recordBytes = sizeSelector & 0x80 == 0 ? 8 * (1 + Int(sizeSelector % 4)) : 1 + Int(sizeSelector & 0x3f)
    let recordWords = recordBytes % 8 == 0 && recordBytes <= 32 ? UInt64(recordBytes / 8) : 0
    let capacity: UInt64 = 64
    let shape = ProbeMapShape(kind: .ring, capacity: capacity, elementSize: UInt64(recordBytes))
    let size = Int(capacity) * recordBytes
    let storage = GuardedStorage(count: size)
    if ProbeRingMap(shape: shape, byteQuota: UInt64(size) - 1, slots: storage.region) != nil
      || ProbeRingMap(shape: shape, byteQuota: UInt64(size) + 64, slots: storage.region(count: size + 1)) != nil
      || ProbeRingMap(
        shape: ProbeMapShape(kind: .ring, capacity: 96, elementSize: UInt64(recordBytes)),
        byteQuota: UInt64.max, slots: storage.region) != nil
    {
      evaluation.fail("map-adopted-wrong-storage")
      return evaluation
    }
    guard let map = ProbeRingMap(shape: shape, byteQuota: UInt64(size), slots: storage.region),
      var consumer = ProbeRingConsumer(shape: shape)
    else {
      evaluation.fail("ring-emit-differs")
      return evaluation
    }
    var model = [UInt8](repeating: 0, count: size)
    evaluation.require(storage.snapshot() == storage.expected(model), "map-not-zeroed")
    let pinned = Pinned(map)
    let lock = Pinned(ProbeMapLock())
    let head = Pinned(Atomic<UInt64>(0))
    let tail = Pinned(Atomic<UInt64>(0))
    guard
      let harness = HelperHarness([
        ProbeMapBinding(
          map: .ring(pinned.pointer, head: UnsafePointer(head.pointer), tail: UnsafePointer(tail.pointer)),
          lock: UnsafePointer(lock.pointer))
      ])
    else {
      evaluation.fail("faulted-hit-not-failed")
      return evaluation
    }
    var produced: UInt64 = 0
    var consumed: UInt64 = 0
    var consumerValid = true
    var sequence: UInt64 = 0

    /// One consumer step against the shared storage, checked against the
    /// cursor rules: a head behind the cursor or more than one ring ahead is
    /// never followed, and the tail moves only past an accepted record.
    func step(head observed: UInt64, missing: Int?, accept: Bool, _ evaluation: inout FuzzEvaluation) {
      var copies = 0
      var delivered: [UInt8]?
      var deliveredCount: UInt64 = 0
      var released: [UInt64] = []
      var slots: Set<UInt64> = []
      let result = consumer.step(
        head: observed,
        copyByte: { slot, offset in
          copies += 1
          slots.insert(slot)
          guard slot < capacity, offset < UInt64(recordBytes) else {
            slots.insert(UInt64.max)
            return nil
          }
          if let missing, Int(offset) == missing % recordBytes { return nil }
          return model[Int(slot) * recordBytes + Int(offset)]
        },
        sink: { count, read in
          deliveredCount = count
          delivered = (0..<UInt64(recordBytes)).map(read)
          return accept
        },
        releaseTail: {
          released.append($0)
          tail.pointer.pointee.store($0, ordering: .releasing)
        })
      let expected: ProbeRingConsumeResult
      if !consumerValid {
        expected = .invalid
        evaluation.require(copies == 0 && delivered == nil && released.isEmpty, "consumer-used-after-invalid")
      } else if observed < consumed || observed - consumed > capacity {
        expected = .invalid
        consumerValid = false
        evaluation.require(copies == 0 && delivered == nil, "consumer-step-differs")
      } else if observed == consumed {
        expected = .empty
        evaluation.require(copies == 0 && delivered == nil, "consumer-step-differs")
      } else if missing != nil {
        expected = .invalid
        consumerValid = false
        evaluation.require(delivered == nil, "consumer-record-differs")
      } else {
        let at = Int(consumed % capacity) * recordBytes
        evaluation.require(
          delivered == Array(model[at..<(at + recordBytes)]) && deliveredCount == UInt64(recordBytes)
            && slots == [consumed % capacity], "consumer-record-differs")
        expected = accept ? .progress : .backpressure
        if accept { consumed += 1 }
      }
      evaluation.require(result == expected, "consumer-step-differs")
      evaluation.require(
        released == (expected == .progress ? [consumed] : []) && consumer.consumed == consumed
          && consumer.valid == consumerValid, "consumer-released-unaccepted")
      evaluation.edge("ring:step:\(expected)")
    }

    /// One emit helper call from a hit on CPU 0.
    func emit(map mapIndex: UInt64, words: UInt64, _ evaluation: inout FuzzEvaluation) {
      sequence += 1
      let values = (0..<4 as Range<UInt64>).map { sequence &* 0x0101_0101_0101_0101 &+ $0 << 60 }
      var reply: UInt64 = 0
      let hit = harness.hit(hook: hook, cpu: 0, returning: 1) { frame in
        reply = frame.pointee.ringEmit(mapIndex, words, values[0], values[1], values[2], values[3])
      }
      let valid = mapIndex == 0 && writesMaps(hook) && words >= 1 && words <= 4 && words == recordWords
      let observedTail = tail.pointer.pointee.load(ordering: .relaxed)
      let room = observedTail <= produced && produced - observedTail < capacity
      if valid && room {
        let at = Int(produced % capacity) * recordBytes
        for index in 0..<recordBytes {
          model[at + index] = UInt8(truncatingIfNeeded: values[index / 8] >> UInt64(8 * (index % 8)))
        }
        produced += 1
      }
      if let hit {
        let faulted = hit.faults != 0
        if !valid {
          evaluation.require(faulted && reply == 0 && hit.word == failedWord, "invalid-map-access-served")
          evaluation.edge("ring:emit:refused:\(mapIndex != 0 ? "map" : !writesMaps(hook) ? "filter" : "words")")
        } else if room {
          evaluation.require(!faulted && hit.word == 1, "valid-map-access-faulted")
          evaluation.require(reply == 1, "ring-emit-differs")
          evaluation.edge("ring:emit:written:\(produced > capacity)")
        } else {
          evaluation.require(!faulted, "valid-map-access-faulted")
          evaluation.require(reply == 0, observedTail > produced ? "ring-trusted-consumer-cursor" : "ring-emit-differs")
          evaluation.edge("ring:emit:dropped:\(observedTail > produced ? "hostile" : "full")")
        }
      } else {
        evaluation.fail("faulted-hit-not-failed")
      }
      evaluation.require(
        storage.snapshot() == storage.expected(model),
        writesMaps(hook) ? "ring-wrote-outside-slot" : "filter-hook-touched-map")
      evaluation.require(
        head.pointer.pointee.load(ordering: .relaxed) == produced
          && pinned.pointer.pointee.head == produced, "ring-head-differs")
    }

    var budget = 400
    while !bytes.exhausted && budget > 0 && evaluation.failures.isEmpty {
      let kind = bytes.u8()
      switch kind % 8 {
      case 0:
        emit(map: 0, words: recordWords == 0 ? 1 : recordWords, &evaluation)
        budget -= 1
      case 1:
        let count = Int(bytes.u8() % 80)
        for _ in 0..<min(count, budget) where evaluation.failures.isEmpty {
          emit(map: 0, words: recordWords == 0 ? 1 : recordWords, &evaluation)
        }
        budget -= count
      case 2:
        step(head: produced, missing: nil, accept: true, &evaluation)
        budget -= 1
      case 3:
        let count = Int(bytes.u8() % 80)
        for _ in 0..<min(count, budget) where evaluation.failures.isEmpty {
          step(head: produced, missing: nil, accept: true, &evaluation)
        }
        budget -= count
      case 4:
        // The consumer's cursor is user memory: it can hold anything.
        tail.pointer.pointee.store(word(&bytes), ordering: .releasing)
        evaluation.edge("ring:hostile-tail")
      case 5:
        step(head: word(&bytes), missing: nil, accept: kind & 8 == 0, &evaluation)
        budget -= 1
      case 6:
        emit(map: word(&bytes), words: word(&bytes), &evaluation)
        budget -= 1
      default:
        step(
          head: produced, missing: kind & 8 == 0 ? nil : Int(bytes.u8()), accept: kind & 16 == 0,
          &evaluation)
        budget -= 1
      }
    }
    evaluation.outcome = "ring:\(evaluation.failures.isEmpty ? "held" : "broken")"
    evaluation.edge("outcome:ring")
    evaluation.edge("ring:record:\(recordBytes % 8 == 0 && recordBytes <= 32 ? recordBytes : 0)")
    return evaluation
  }

  static func ringSeeds() -> [[UInt8]] {
    // hook, record size, then operations.
    var out: [[UInt8]] = []
    for size in 0..<4 as Range<UInt8> {
      out.append([5, 0, size, 0, 0, 2, 2, 2, 0, 2])  // emit, consume, empty
      out.append([5, 0, size, 1, 64, 0, 2, 0, 0, 3, 70, 1, 70, 3, 79])  // fill, drop, wrap
    }
    out.append([5, 0, 0, 1, 10, 4, 11, 0, 4, 0xbf, 0, 4, 10, 0])  // tail ahead of the head
    out.append([5, 0, 0, 1, 10, 5, 0x97, 2])  // head a ring and more ahead
    out.append([5, 0, 0, 1, 10, 3, 5, 5, 3, 2])  // head behind the cursor
    out.append([5, 0, 0, 1, 10, 5, 0x10, 2, 5, 10])  // one full ring ahead is followed
    out.append([5, 0, 0, 0, 23, 2, 7, 2])  // refused by the sink, then accepted
    out.append([5, 0, 0, 0, 15, 3, 2])  // a byte that cannot be copied
    out.append([5, 0, 1, 6, 0, 1, 6, 0, 0, 6, 0, 5, 6, 1, 2, 6, 0, 2, 2])  // words and map
    out.append([5, 0, 0x8b, 0, 6, 0, 1, 2])  // twelve-byte records
    out.append([5, 8, 0, 0, 2])  // packet filter
    out.append([5, 9, 0, 0, 2])  // endpoint filter
    return out
  }
}
