import TarwinTrace
import Testing

@Test func kernelLogCategoriesAndLevelsMatchTheSpecExactly() {
  let categories: [KernelCategory] = [
    .boot, .sched, .vm, .alloc, .ipc, .loader, .security, .device, .block, .trfs,
    .net, .gpu, .hypervisor, .power, .thermal, .probe, .panic,
  ]
  #expect(categories.count == 17)
  for index in 0..<categories.count {
    #expect(categories[index].rawValue == UInt8(index))
  }
  let levels: [KernelLogLevel] = [.trace, .debug, .info, .notice, .warning, .error, .fault]
  #expect(levels.count == 7)
  for index in 0..<levels.count {
    #expect(levels[index].rawValue == UInt8(index))
  }
}

@Test func kernelLogSubsystemIsCanonicalAndAllocationFreeBytes() {
  #expect(KernelLogSubsystem.byteCount == 14)
  let expected: [UInt8] = [116, 101, 115, 115, 101, 114, 97, 46, 107, 101, 114, 110, 101, 108]
  var emitted: [UInt8] = []
  KernelLogSubsystem.write { emitted.append($0) }
  #expect(emitted == expected)
  for index in 0..<UInt64(expected.count) {
    #expect(KernelLogSubsystem.byte(index) == expected[Int(index)])
  }
  #expect(KernelLogSubsystem.byte(14) == 0 && KernelLogSubsystem.byte(.max) == 0)
}

@Test func logFilterSkipsWorkAndPublishesBoundedPrivateBytes() {
  var filter = KernelLogFilter(defaultLevel: .warning)
  filter.set(.security, minimum: .info)
  filter.set(.gpu, minimum: nil)
  guard var log = KernelLogProducer(capacity: 64) else {
    Issue.record("kernel log producer")
    return
  }
  var samples = 0
  var reads = 0
  var stores = 0
  var head: UInt64 = 0
  func emit(_ category: KernelCategory, _ level: KernelLogLevel, length: UInt64) -> LogResult {
    log.record(
      category, level, filter: filter,
      monotonic: {
        samples += 1
        return 17
      },
      length: length,
      readByte: {
        reads += 1
        return UInt8($0 & 255)
      }, tail: { 0 },
      write: { slot, entry in
        #expect(slot == head && entry.monotonicNanos == 17 && entry.category == category)
        #expect(entry.length == UInt16(min(256, length)) && entry.truncated == (length > 256))
        if length > 256 { #expect(entry.bytes[255] == 255) }
        if length < 2 { #expect(entry.bytes[2] == 0) }
        stores += 1
      },
      publish: {
        #expect(stores == Int($0))
        head = $0
      })
  }
  #expect(emit(.gpu, .fault, length: 8) == .filtered)
  #expect(emit(.vm, .notice, length: 8) == .filtered)
  #expect(samples == 0 && reads == 0)
  #expect(emit(.security, .info, length: 300) == .stored)
  for _ in 1..<64 { #expect(emit(.vm, .warning, length: 1) == .stored) }
  #expect(emit(.panic, .fault, length: .max) == .full)
  #expect(head == 64 && samples == 64 && reads == 319 && log.dropped == 1)
}

@Test func kernelLogWireIsCanonicalAndByteProducerPublishesWholeSlots() {
  let filter = KernelLogFilter(defaultLevel: .trace)
  guard var log = KernelLogProducer(capacity: 64) else {
    Issue.record("kernel log producer")
    return
  }
  var slots = [UInt8](repeating: 0xff, count: 64 * Int(KernelLogWireLayout.recordBytes))
  var writes = 0
  var head: UInt64 = 0
  let stored = log.recordBytes(
    .security, .error, filter: filter,
    monotonic: { 0x0102 }, length: 300,
    readByte: { UInt8(0x80 + Int($0 % 16)) }, tail: { 0 },
    writeByte: { slot, index, byte in
      writes += 1
      slots[Int(slot) * Int(KernelLogWireLayout.recordBytes) + Int(index)] = byte
    },
    publish: { head = $0 })
  #expect(stored == .stored)
  #expect(writes == Int(KernelLogWireLayout.recordBytes) && head == 1)
  let first = Array(slots[0..<Int(KernelLogWireLayout.recordBytes)])
  guard let parsed = parseKernelLogRecord({ first[Int($0)] }) else {
    Issue.record("parse")
    return
  }
  #expect(parsed.monotonicNanos == 0x0102 && parsed.category == .security)
  #expect(parsed.level == .error && parsed.length == 256 && parsed.truncated)
  #expect(parsed.bytes[0] == 0x80 && parsed.bytes[255] == 0x8f)
  #expect(slots[Int(KernelLogWireLayout.recordBytes)...].allSatisfy { $0 == 0xff })

  var damaged = first
  damaged[32 + 255] = 0
  damaged[4] = 255
  #expect(parseKernelLogRecord({ damaged[Int($0)] }) == nil)
  damaged = first
  damaged[17] = 1
  #expect(parseKernelLogRecord({ damaged[Int($0)] }) == nil)
}

@Test func kernelLogWireRejectsNonzeroBytesAfterAShortMessage() {
  let entry = KernelLogEntry(
    monotonicNanos: 1, category: .boot, level: .info, length: 2, truncated: false)
  var bytes = [UInt8](repeating: 0, count: Int(KernelLogWireLayout.recordBytes))
  encodeKernelLogRecord(entry, { bytes[Int($0)] = $1 })
  bytes[32] = 65
  bytes[33] = 66
  #expect(parseKernelLogRecord({ bytes[Int($0)] }) != nil)
  bytes[34] = 1
  #expect(parseKernelLogRecord({ bytes[Int($0)] }) == nil)
}

@Test func kernelLogDrainValidatesBeforeTailAndHonorsLoggerBackpressure() {
  let filter = KernelLogFilter(defaultLevel: .trace)
  guard var producer = KernelLogProducer(capacity: 64) else {
    Issue.record("kernel log producer")
    return
  }
  var slots = [UInt8](repeating: 0, count: 64 * Int(KernelLogWireLayout.recordBytes))
  var head: UInt64 = 0
  let written = producer.recordBytes(
    .probe, .warning, filter: filter, monotonic: { 44 }, length: 3,
    readByte: { UInt8(65 + Int($0)) }, tail: { 0 },
    writeByte: { slot, index, byte in
      slots[Int(slot) * Int(KernelLogWireLayout.recordBytes) + Int(index)] = byte
    }, publish: { head = $0 })
  #expect(written == .stored && head == 1)

  guard var drain = KernelLogDrain(capacity: 64) else {
    Issue.record("drain creation")
    return
  }
  var delivered: [(KernelCategory, KernelLogLevel, UInt16, UInt8)] = []
  var tails: [UInt64] = []
  func copy(_ slot: UInt64, _ index: UInt64) -> UInt8? {
    slots[Int(slot) * Int(KernelLogWireLayout.recordBytes) + Int(index)]
  }
  var accept = false
  let first = drain.step(
    head: head, copyByte: copy,
    sink: { entry in
      #expect(entry.monotonicNanos == 44 && entry.length == 3)
      return accept
    }, releaseTail: { tails.append($0) })
  #expect(first == .backpressure && drain.consumed == 0 && tails.isEmpty)

  accept = true
  let second = drain.step(
    head: head, copyByte: copy,
    sink: { entry in
      delivered.append((entry.category, entry.level, entry.length, entry.bytes[2]))
      return true
    }, releaseTail: { tails.append($0) })
  #expect(second == .progress)
  #expect(delivered.count == 1)
  #expect(delivered[0].0 == .probe && delivered[0].1 == .warning)
  #expect(delivered[0].2 == 3 && delivered[0].3 == 67)
  #expect(drain.consumed == 1 && tails == [1])
  #expect(
    drain.step(head: head, copyByte: copy, sink: { _ in true }, releaseTail: { tails.append($0) })
      == .empty)
}

@Test func kernelLogDrainRejectsMalformedSlotsAndImpossibleHeadsWithoutSkippingThem() {
  let entry = KernelLogEntry(
    monotonicNanos: 9, category: .boot, level: .info, length: 1, truncated: false)
  var slot = [UInt8](repeating: 0, count: Int(KernelLogWireLayout.recordBytes))
  encodeKernelLogRecord(entry, { slot[Int($0)] = $1 })
  slot[32 + 1] = 1  // Noncanonical payload padding.

  guard var drain = KernelLogDrain(capacity: 64) else {
    Issue.record("drain creation")
    return
  }
  var tails: [UInt64] = []
  let malformed = drain.step(
    head: 1, copyByte: { copiedSlot, index in copiedSlot == 0 ? slot[Int(index)] : nil },
    sink: { _ in true }, releaseTail: { tails.append($0) })
  #expect(malformed == .invalid && drain.consumed == 0 && tails.isEmpty)
  #expect(
    drain.step(
      head: 66, copyByte: { _, _ in 0 }, sink: { _ in true }, releaseTail: { _ in }) == .invalid)
  switch KernelLogDrain(capacity: 63) {
  case .some: Issue.record("invalid drain capacity accepted")
  case .none: break
  }
}

private func kernelLogListFilter(
  _ entries: [KernelLogListEntry], subsystemByte: @escaping (UInt64) -> UInt8 = {
    KernelLogSubsystem.byte($0)
  }, subsystemByteCount: UInt64 = KernelLogSubsystem.byteCount
) -> KernelLogFilter? {
  KernelLogFilter(
    subsystemByteCount: subsystemByteCount, subsystemByte: subsystemByte,
    entryCount: UInt64(entries.count), entry: { entries[Int($0)] })
}

@Test func orderedExactLogListRulesUseFirstMatchAndDefaultDisable() {
  let disabledFirst = kernelLogListFilter([
    KernelLogListEntry(category: .security, level: .error, action: .disable),
    KernelLogListEntry(category: .security, level: .error, action: .enable),
    KernelLogListEntry(category: .vm, level: .warning, action: .enable),
  ])
  guard let disabledFirst else {
    Issue.record("disabled-first list")
    return
  }
  #expect(disabledFirst.action(.security, .error) == .disable)
  #expect(disabledFirst.action(.vm, .warning) == .enable)
  // Rules are exact triples: neither another level in the same category nor
  // another category at the same level is enabled by either rule.
  #expect(disabledFirst.action(.security, .fault) == .disable)
  #expect(disabledFirst.action(.net, .warning) == .disable)

  let enabledFirst = kernelLogListFilter([
    KernelLogListEntry(category: .security, level: .error, action: .enable),
    KernelLogListEntry(category: .security, level: .error, action: .disable),
  ])
  #expect(enabledFirst?.action(.security, .error) == .enable)
}

@Test func kernelLogProducerCapacityIsTheKernelRingLimit() {
  for capacity: UInt64 in [0, 63, 96, 65_537] {
    switch KernelLogProducer(capacity: capacity) {
    case .some: Issue.record("invalid kernel log ring capacity accepted")
    case .none: break
    }
  }
  switch KernelLogProducer(capacity: 65_536) {
  case .some: break
  case .none: Issue.record("maximum valid kernel log ring rejected")
  }
}

@Test func kernelLogListCompilationRejectsWrongSubsystemMalformedAndUnboundedInput() {
  let entries = [KernelLogListEntry(category: .boot, level: .fault, action: .enable)]
  #expect(
    kernelLogListFilter(entries, subsystemByte: { _ in 0 }) == nil)
  #expect(
    kernelLogListFilter(
      entries, subsystemByteCount: KernelLogSubsystem.byteCount - 1) == nil)
  #expect(
    KernelLogFilter(
      subsystemByteCount: KernelLogSubsystem.byteCount,
      subsystemByte: { KernelLogSubsystem.byte($0) },
      entryCount: KernelLogListLimits.maximumEntries + 1,
      entry: { _ in entries[0] }) == nil)
  #expect(
    KernelLogFilter(
      subsystemByteCount: KernelLogSubsystem.byteCount,
      subsystemByte: { KernelLogSubsystem.byte($0) },
      entryCount: 1,
      entry: { _ in nil }) == nil)

  // Full coverage of the 119 outcomes does not make an unreadable trailing
  // rule disappear: installation consumes the complete bounded input.
  var allTriples: [KernelLogListEntry] = []
  for categoryRaw in UInt8(0)..<17 {
    for levelRaw in UInt8(0)..<7 {
      guard let category = KernelCategory(rawValue: categoryRaw),
        let level = KernelLogLevel(rawValue: levelRaw)
      else {
        Issue.record("kernel log matrix construction")
        return
      }
      allTriples.append(KernelLogListEntry(category: category, level: level, action: .enable))
    }
  }
  #expect(allTriples.count == 119)
  #expect(
    KernelLogFilter(
      subsystemByteCount: KernelLogSubsystem.byteCount,
      subsystemByte: { KernelLogSubsystem.byte($0) },
      entryCount: 120,
      entry: { index in index < 119 ? allTriples[Int(index)] : nil }) == nil)
}

@Test func sampledLogListEntriesRecordExactlyOneInSixtyFourWithoutWorkWhenSkipped() {
  guard
    let filter = kernelLogListFilter([
      KernelLogListEntry(category: .net, level: .debug, action: .sample)
    ])
  else {
    Issue.record("sample list")
    return
  }
  #expect(filter.records(.net, .debug))
  #expect(filter.action(.net, .debug) == .sample)

  guard var producer = KernelLogProducer(capacity: 64) else {
    Issue.record("kernel log producer")
    return
  }
  var timestamps = 0
  var messageReads = 0
  var stores = 0
  var head: UInt64 = 0
  for occurrence in 0..<UInt64(129) {
    let result = producer.record(
      .net, .debug, filter: filter,
      monotonic: {
        timestamps += 1
        return occurrence
      },
      length: 1,
      readByte: { _ in
        messageReads += 1
        return 65
      },
      tail: { 0 },
      write: { _, _ in stores += 1 },
      publish: { head = $0 })
    let recorded = occurrence == 0 || occurrence == 64 || occurrence == 128
    #expect(result == (recorded ? .stored : .filtered))
  }
  #expect(stores == 3 && timestamps == 3 && messageReads == 3 && head == 3)
  #expect(producer.dropped == 0)
}

@Test func canonicalLogListWireRoundTripsIntoTheHotPathFilter() {
  let rules = [
    KernelLogListEntry(category: .net, level: .debug, action: .sample),
    KernelLogListEntry(category: .security, level: .error, action: .enable),
    KernelLogListEntry(category: .security, level: .error, action: .disable),
    KernelLogListEntry(category: .vm, level: .warning, action: .enable),
  ]
  guard let bytes = KernelLogListWireLayout.byteCount(entries: UInt64(rules.count)) else {
    Issue.record("wire extent")
    return
  }
  var wire = [UInt8](repeating: 0xff, count: Int(bytes) + 8)
  var writes = 0
  let encoded = encodeKernelLogListWire(
    entryCount: UInt64(rules.count), entry: { rules[Int($0)] },
    write: { index, byte in
      writes += 1
      #expect(index < bytes)
      wire[Int(index)] = byte
      return true
    })
  #expect(encoded && writes == Int(bytes))

  guard let filter = parseKernelLogListWire(length: bytes, byte: { wire[Int($0)] }) else {
    Issue.record("canonical wire did not compile")
    return
  }
  #expect(filter.records(.net, .debug) && filter.action(.net, .debug) == .sample)
  #expect(filter.records(.security, .error))
  #expect(!filter.records(.security, .fault))
  #expect(filter.records(.vm, .warning))
  #expect(!filter.records(.boot, .fault))
  #expect(wire[Int(bytes)..<wire.count].allSatisfy { $0 == 0xff })
}

@Test func malformedLogListWireInstallsNothing() {
  let rules = [KernelLogListEntry(category: .probe, level: .warning, action: .enable)]
  guard let bytes = KernelLogListWireLayout.byteCount(entries: 1) else {
    Issue.record("wire extent")
    return
  }
  var wire = [UInt8](repeating: 0, count: Int(bytes))
  #expect(
    encodeKernelLogListWire(entryCount: 1, entry: { _ in rules[0] }, write: { index, byte in
      wire[Int(index)] = byte
      return true
    }))
  #expect(parseKernelLogListWire(length: bytes, byte: { wire[Int($0)] }) != nil)

  for damagedIndex in [0, 4, 5, 22, 31, 35] {
    var damaged = wire
    damaged[damagedIndex] ^= 1
    #expect(parseKernelLogListWire(length: bytes, byte: { damaged[Int($0)] }) == nil)
  }
  for damagedIndex in [8, 21, 32, 33, 34] {
    var damaged = wire
    damaged[damagedIndex] = damagedIndex == 8 ? 120 : 255
    #expect(parseKernelLogListWire(length: bytes, byte: { damaged[Int($0)] }) == nil)
  }
  #expect(parseKernelLogListWire(length: bytes - 1, byte: { wire[Int($0)] }) == nil)
  #expect(parseKernelLogListWire(length: bytes + 1, byte: { wire[Int($0)] }) == nil)
  #expect(!encodeKernelLogListWire(entryCount: 1, entry: { _ in nil }, write: { _, _ in true }))
  #expect(
    !encodeKernelLogListWire(
      entryCount: KernelLogListLimits.maximumEntries + 1, entry: { _ in rules[0] },
      write: { _, _ in true }))
}

@Test func failedLogListWireWriteCannotBeAPublishedList() {
  let rule = KernelLogListEntry(category: .boot, level: .info, action: .enable)
  guard let bytes = KernelLogListWireLayout.byteCount(entries: 1) else {
    Issue.record("wire extent")
    return
  }
  for failingWrite in 0..<Int(bytes) {
    var writes = 0
    #expect(
      !encodeKernelLogListWire(entryCount: 1, entry: { _ in rule }, write: { _, _ in
        writes += 1
        return writes - 1 != failingWrite
      }))
  }
}
