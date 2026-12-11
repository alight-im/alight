import TarwinGPU
import TarwinObject
import XCTest

final class MediatedQueueTests: XCTestCase {
  private let capacity = 4
  private let slotBytes = 128

  private func allocation(_ bytes: Int) -> UnsafeMutableRawPointer {
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    pointer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    return pointer
  }

  private func write(_ value: UInt8, at offset: Int, into pointer: UnsafeMutableRawPointer) {
    pointer.advanced(by: offset).storeBytes(of: value, as: UInt8.self)
  }

  private func byte(_ offset: Int, from pointer: UnsafeRawBufferPointer) -> UInt8 {
    pointer.load(fromByteOffset: offset, as: UInt8.self)
  }

  private func withQueue<ContextBody>(
    capacity: Int = 4,
    slotBytes: Int = 128,
    operation: UInt64 = GpuOperationClass.render,
    priority: GpuQueuePriority = .default,
    body: (
      inout GpuMediatedQueue, inout GpuContextRegistry,
      UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt16>,
      inout ProcessExecution, inout JobTree
    ) -> ContextBody
  ) -> ContextBody? {
    guard let render = TarwinEntitlement.kmetal(0) else { return nil }
    let realtime = priority == .realtime ? TarwinEntitlement.schedulingRealtime : 0
    var result: ContextBody?
    accounting(entitlements: render | realtime, executableEntitlements: render | realtime) {
      client, driver, tree, _, _, _ in
      let storage = allocation(capacity * slotBytes)
      let lengthPointer = UnsafeMutablePointer<UInt16>.allocate(capacity: capacity)
      lengthPointer.initialize(repeating: 0, count: capacity)
      defer {
        storage.deallocate()
        lengthPointer.deallocate()
      }
      var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      contextStorage.withUnsafeMutableBufferPointer { contextSlots in
        guard var registry = GpuContextRegistry(slots: contextSlots),
          let adapter = GpuAdapterFacts(
            adapter: 44, device: 55, slotEpoch: 9,
            supportedOperations: GpuOperationClass.render | GpuOperationClass.compute,
            capabilities: 0, replacing: false),
          let proof = registry.create(
            client: client, tree: tree, adapter: adapter, operations: operation)
        else {
          XCTFail("valid context registry rejected")
          return
        }
        let storageBuffer = UnsafeMutableRawBufferPointer(
          start: storage, count: capacity * slotBytes)
        let lengths = UnsafeMutableBufferPointer(start: lengthPointer, count: capacity)
        guard case .installed(let processHandle) = driver.install(client.header, rights: 0x200),
          var allocation = GpuAllocation(
            id: 91, bytes: UInt64(capacity * slotBytes), backing: .system)
        else {
          XCTFail("process handle or queue allocation rejected")
          return
        }
        var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
        let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
        guard footprint.charge(
          &allocation, client: client, name: processHandle, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire),
          var queue = GpuMediatedQueue(
            queue: 71, context: proof, allocation: allocation, operation: operation,
            slotBytes: slotBytes, slots: storageBuffer, lengths: lengths,
            priority: priority, client: client, tree: tree)
        else {
          XCTFail("charged mediated queue rejected")
          return
        }
        result = body(&queue, &registry, storageBuffer, lengths, &client, &tree)
      }
    }
    return result
  }

  func testQueueGeometryAndOperationAdmissionAreExact() {
    guard let render = TarwinEntitlement.kmetal(0) else {
      XCTFail("render entitlement bit missing")
      return
    }
    accounting(entitlements: render, executableEntitlements: render) {
      client, driver, tree, child, _, _ in
      var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      contextStorage.withUnsafeMutableBufferPointer { contextSlots in
        guard var registry = GpuContextRegistry(slots: contextSlots),
          let adapter = GpuAdapterFacts(
            adapter: 44, device: 55, slotEpoch: 9,
            supportedOperations: GpuOperationClass.render,
            capabilities: 0, replacing: false),
          let proof = registry.create(
            client: client, tree: tree, adapter: adapter,
            operations: GpuOperationClass.render)
        else {
          XCTFail("valid context registry rejected")
          return
        }
        guard case .installed(let processHandle) = driver.install(client.header, rights: 0x200),
          var queueAllocation = GpuAllocation(id: 91, bytes: 2 * 64, backing: .system)
        else {
          XCTFail("queue allocation rejected")
          return
        }
        var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
        let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
        guard footprint.charge(
          &queueAllocation, client: client, name: processHandle, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire)
        else {
          XCTFail("queue allocation charge rejected")
          return
        }
        let storage = allocation(2 * 64)
        let lengthPointer = UnsafeMutablePointer<UInt16>.allocate(capacity: 3)
        lengthPointer.initialize(repeating: 0, count: 3)
        defer {
          storage.deallocate()
          lengthPointer.deallocate()
        }
        let validStorage = UnsafeMutableRawBufferPointer(start: storage, count: 2 * 64)
        let shortStorage = UnsafeMutableRawBufferPointer(start: storage, count: 64)
        let validLengths = UnsafeMutableBufferPointer(start: lengthPointer, count: 2)
        let oddLengths = UnsafeMutableBufferPointer(start: lengthPointer, count: 3)
        if case .some = GpuMediatedQueue(
          queue: 71, context: proof, allocation: queueAllocation, operation: GpuOperationClass.render,
          slotBytes: 64, slots: validStorage, lengths: oddLengths,
          client: client, tree: tree) {
          XCTFail("non-power-of-two private ring geometry accepted")
        }
        if case .some = GpuMediatedQueue(
          queue: 71, context: proof, allocation: queueAllocation, operation: GpuOperationClass.render,
          slotBytes: 64, slots: shortStorage, lengths: validLengths,
          client: client, tree: tree) {
          XCTFail("short private slot storage accepted")
        }
        lengthPointer[0] = 1
        if case .some = GpuMediatedQueue(
          queue: 71, context: proof, allocation: queueAllocation, operation: GpuOperationClass.render,
          slotBytes: 64, slots: validStorage, lengths: validLengths,
          client: client, tree: tree) {
          XCTFail("dirty length metadata accepted")
        }
        lengthPointer[0] = 0
        let overlappingLengths = UnsafeMutableBufferPointer(
          start: storage.assumingMemoryBound(to: UInt16.self), count: 2)
        if case .some = GpuMediatedQueue(
          queue: 71, context: proof, allocation: queueAllocation, operation: GpuOperationClass.render,
          slotBytes: 64, slots: validStorage, lengths: overlappingLengths,
          client: client, tree: tree) {
          XCTFail("length metadata overlapping command storage accepted")
        }
        if case .some = GpuMediatedQueue(
          queue: 71, context: proof, allocation: queueAllocation, operation: GpuOperationClass.render | GpuOperationClass.compute,
          slotBytes: 64, slots: validStorage, lengths: validLengths,
          client: client, tree: tree) {
          XCTFail("a queue with two engine classes accepted")
        }
        if case .some = GpuMediatedQueue(
          queue: 71, context: proof, allocation: queueAllocation, operation: GpuOperationClass.compute,
          slotBytes: 64, slots: validStorage, lengths: validLengths,
          client: client, tree: tree) {
          XCTFail("a queue accepted an operation outside its context")
        }
        guard let uncharged = GpuAllocation(id: 92, bytes: 2 * 64, backing: .system)
        else {
          XCTFail("uncharged allocation fixture rejected")
          return
        }
        if case .some = GpuMediatedQueue(
          queue: 71, context: proof, allocation: uncharged, operation: GpuOperationClass.render,
          slotBytes: 64, slots: validStorage, lengths: validLengths,
          client: client, tree: tree) {
          XCTFail("uncharged private queue storage accepted")
        }
        if case .some = GpuMediatedQueue(
          queue: 71, context: proof, allocation: queueAllocation, operation: GpuOperationClass.render,
          slotBytes: 64, slots: validStorage, lengths: validLengths,
          priority: .realtime, client: client, tree: tree) {
          XCTFail("realtime queue created without realtime admission evidence")
        }
        guard var narrowed = tree.policy(child) else {
          XCTFail("job policy missing")
          return
        }
        narrowed.entitlements = 0
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        if case .some = GpuMediatedQueue(
          queue: 71, context: proof, allocation: queueAllocation, operation: GpuOperationClass.render,
          slotBytes: 64, slots: validStorage, lengths: validLengths,
          client: client, tree: tree) {
          XCTFail("queue creation kept proof-time operation authority")
        }
      }
    }
  }

  func testSubmissionCopiesBeforeValidationAndRetiresInExactOrder() {
    withQueue(capacity: 2, priority: .realtime) {
      queue, registry, _, _, client, tree in
      let source = allocation(64)
      defer { source.deallocate() }
      write(0x5a, at: 0, into: source)
      write(0xaa, at: 63, into: source)
      var observedFirst: UInt8 = 0
      var observedLast: UInt8 = 0
      guard let first = queue.submit(
        client: client, tree: tree, contexts: registry, slotEpoch: 9,
        bytes: UnsafeRawBufferPointer(start: source, count: 64),
        validate: { privateBytes in
          source.storeBytes(of: UInt8(0), as: UInt8.self)
          observedFirst = privateBytes.load(fromByteOffset: 0, as: UInt8.self)
          observedLast = privateBytes.load(fromByteOffset: 63, as: UInt8.self)
          return observedFirst == 0x5a && observedLast == 0xaa
        })
      else {
        return XCTFail("valid mediated submission rejected")
      }
      XCTAssertEqual(first.sequence, 1)
      XCTAssertEqual(first.bytes, 64)
      XCTAssertEqual(queue.priority, .realtime)
      XCTAssertEqual(first.priority, .realtime)
      XCTAssertEqual(observedFirst, 0x5a, "validation did not use the private copy")
      XCTAssertEqual(observedLast, 0xaa)

      write(0x99, at: 0, into: source)
      XCTAssertNil(
        queue.submit(
          client: client, tree: tree, contexts: registry, slotEpoch: 9,
          bytes: UnsafeRawBufferPointer(start: source, count: 64),
          validate: { _ in false }),
        "family validation failure became queue evidence")
      write(0x77, at: 0, into: source)
      guard let second = queue.submit(
        client: client, tree: tree, contexts: registry, slotEpoch: 9,
        bytes: UnsafeRawBufferPointer(start: source, count: 32),
        validate: { $0.count == 32 && $0.load(fromByteOffset: 0, as: UInt8.self) == 0x77 })
      else {
        return XCTFail("valid post-failure submission rejected")
      }
      XCTAssertEqual(second.sequence, 2, "failed validation consumed sequence ownership")
      XCTAssertTrue(queue.isFull)
      var validationRan = false
      XCTAssertNil(
        queue.submit(
          client: client, tree: tree, contexts: registry, slotEpoch: 9,
          bytes: UnsafeRawBufferPointer(start: source, count: 32),
          validate: { _ in
            validationRan = true
            return true
          }),
        "full mediated ring accepted work")
      XCTAssertFalse(validationRan, "full ring validated instead of definitely not submitting")

      XCTAssertEqual(queue.oldest(), first)
      guard let copied = queue.withOldest({ submission, bytes -> UInt8? in
        XCTAssertEqual(submission, first)
        return bytes.count == 64 ? bytes.load(fromByteOffset: 0, as: UInt8.self) : nil
      }) else {
        return XCTFail("oldest mediated command missing")
      }
      XCTAssertEqual(copied, 0x5a)
      XCTAssertFalse(queue.retireOldest(second), "out-of-order retirement released private bytes")
      XCTAssertTrue(queue.retireOldest(first))
      XCTAssertEqual(queue.oldest(), second)
      XCTAssertTrue(queue.retireOldest(second))
      XCTAssertEqual(queue.count, 0)
      XCTAssertNil(queue.oldest())
    }
  }

  func testSubmissionRepeatsDeviceEpochAuthority() {
    withQueue { queue, registry, _, _, client, tree in
      let source = allocation(32)
      defer { source.deallocate() }
      write(1, at: 0, into: source)
      let bytes = UnsafeRawBufferPointer(start: source, count: 32)
      let validate: (UnsafeRawBufferPointer) -> Bool = { $0.count == 32 }
      XCTAssertNotNil(
        queue.submit(
          client: client, tree: tree, contexts: registry, slotEpoch: 9,
          bytes: bytes, validate: validate))
      XCTAssertNil(
        queue.submit(
          client: client, tree: tree, contexts: registry, slotEpoch: 10,
          bytes: bytes, validate: validate),
        "stale device epoch admitted mediated work")
    }
  }

  func testTightenedJobCeilingStopsNewMediatedSubmission() {
    guard let render = TarwinEntitlement.kmetal(0) else {
      XCTFail("render entitlement bit missing")
      return
    }
    accounting(
      entitlements: render | TarwinEntitlement.schedulingRealtime,
      executableEntitlements: render | TarwinEntitlement.schedulingRealtime
    ) { client, driver, tree, child, _, _ in
      let storage = allocation(2 * 64)
      let lengthPointer = UnsafeMutablePointer<UInt16>.allocate(capacity: 2)
      lengthPointer.initialize(repeating: 0, count: 2)
      defer {
        storage.deallocate()
        lengthPointer.deallocate()
      }
      var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      contextStorage.withUnsafeMutableBufferPointer { contextSlots in
        guard case .installed(let processHandle) = driver.install(client.header, rights: 0x200),
          var queueAllocation = GpuAllocation(id: 91, bytes: 2 * 64, backing: .system)
        else {
          XCTFail("queue allocation rejected")
          return
        }
        var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
        let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
        guard footprint.charge(
          &queueAllocation, client: client, name: processHandle, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire)
        else {
          XCTFail("queue allocation charge rejected")
          return
        }
        guard var registry = GpuContextRegistry(slots: contextSlots),
          let adapter = GpuAdapterFacts(
            adapter: 44, device: 55, slotEpoch: 9,
            supportedOperations: GpuOperationClass.render,
            capabilities: 0, replacing: false),
          let proof = registry.create(
            client: client, tree: tree, adapter: adapter,
            operations: GpuOperationClass.render),
          var queue = GpuMediatedQueue(
            queue: 71, context: proof, allocation: queueAllocation, operation: GpuOperationClass.render,
            slotBytes: 64,
            slots: UnsafeMutableRawBufferPointer(start: storage, count: 2 * 64),
            lengths: UnsafeMutableBufferPointer(start: lengthPointer, count: 2),
            priority: .realtime, client: client, tree: tree)
        else {
          XCTFail("valid mediated queue rejected")
          return
        }
        let source = allocation(32)
        defer { source.deallocate() }
        let bytes = UnsafeRawBufferPointer(start: source, count: 32)
        let validate: (UnsafeRawBufferPointer) -> Bool = { _ in true }
        XCTAssertNotNil(
          queue.submit(
            client: client, tree: tree, contexts: registry, slotEpoch: 9,
            bytes: bytes, validate: validate))
        guard var narrowed = tree.policy(child) else {
          XCTFail("job policy missing")
          return
        }
        narrowed.entitlements = render
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        XCTAssertNil(
          queue.submit(
            client: client, tree: tree, contexts: registry, slotEpoch: 9,
            bytes: bytes, validate: validate),
          "realtime mediated submission kept creation-time realtime authority")
        let replacementStorage = allocation(2 * 64)
        let replacementLengthPointer = UnsafeMutablePointer<UInt16>.allocate(capacity: 2)
        replacementLengthPointer.initialize(repeating: 0, count: 2)
        defer {
          replacementStorage.deallocate()
          replacementLengthPointer.deallocate()
        }
        if case .some = GpuMediatedQueue(
          queue: 72, context: proof, allocation: queueAllocation, operation: GpuOperationClass.render,
          slotBytes: 64,
          slots: UnsafeMutableRawBufferPointer(start: replacementStorage, count: 2 * 64),
          lengths: UnsafeMutableBufferPointer(start: replacementLengthPointer, count: 2),
          priority: .realtime, client: client, tree: tree) {
          XCTFail("realtime queue creation kept proof-time realtime authority")
        }
        narrowed.entitlements = 0
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        XCTAssertNil(
          queue.submit(
            client: client, tree: tree, contexts: registry, slotEpoch: 9,
            bytes: bytes, validate: validate),
          "mediated submission kept creation-time entitlement authority")
      }
    }
  }

  func testDrainIsExactOrderedAndFailurePreservesOwnership() {
    withQueue { queue, registry, _, _, client, tree in
      let source = allocation(16)
      defer { source.deallocate() }
      for value: UInt8 in [11, 22, 33] {
        write(value, at: 0, into: source)
        XCTAssertNotNil(
          queue.submit(
            client: client, tree: tree, contexts: registry, slotEpoch: 9,
            bytes: UnsafeRawBufferPointer(start: source, count: 16),
            validate: { privateBytes in
              privateBytes.load(fromByteOffset: 0, as: UInt8.self) == value
            }))
      }
      queue.disconnect()
      XCTAssertNil(
        queue.submit(
          client: client, tree: tree, contexts: registry, slotEpoch: 9,
          bytes: UnsafeRawBufferPointer(start: source, count: 16),
          validate: { _ in true }),
        "disconnected queue admitted new work")
      XCTAssertFalse(queue.drain { _, _ in false })
      XCTAssertEqual(queue.count, 3, "failed drain retired command ownership")
      var sequence: [UInt64] = []
      var leading: [UInt8] = []
      XCTAssertTrue(
        queue.drain { submission, bytes in
          sequence.append(submission.sequence)
          leading.append(bytes.load(fromByteOffset: 0, as: UInt8.self))
          return true
        })
      XCTAssertEqual(sequence, [1, 2, 3])
      XCTAssertEqual(leading, [11, 22, 33])
      XCTAssertEqual(queue.count, 0)
    }
  }

  func testOverlappingSourceCannotMediateDriverPrivateMemory() {
    withQueue { queue, registry, storage, _, client, tree in
      XCTAssertNil(
        queue.submit(
          client: client, tree: tree, contexts: registry, slotEpoch: 9,
          bytes: UnsafeRawBufferPointer(start: storage.baseAddress, count: 64),
          validate: { _ in true }),
        "source overlapping the private slot became mediated evidence")
    }
  }
}
