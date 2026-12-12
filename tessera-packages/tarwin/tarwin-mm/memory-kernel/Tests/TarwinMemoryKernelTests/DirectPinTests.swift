import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import XCTest

/// Device-access pinning at the memory-space boundary: the pin owns copy-on-
/// write separation and translation withdrawal, the frame lookup is the exact
/// resident-frame snapshot a device programs from, and release is atomic and
/// exactly once before backing returns to reclamation.
final class DirectPinTests: XCTestCase {
  private func create(
    _ host: Host, pages: Int, discardable: Bool = false
  ) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.createObject(
      UnsafePointer(host.memory), kind: .anonymous, pages: pages, discardable: discardable) ?? nil
  }

  private func destroy(_ host: Host, _ object: MemoryObjectHandle) -> Bool? {
    KernelMemorySpace<HostLock>.destroyObject(UnsafePointer(host.memory), object: object)
  }

  private func write(
    _ host: Host, _ object: MemoryObjectHandle, bytes: [UInt8], offset: Int = 0
  ) -> Bool? {
    bytes.withUnsafeBytes { input in
      KernelMemorySpace<HostLock>.writeObject(
        UnsafePointer(host.memory), object: object, offset: offset, from: input,
        machine: host.machine())
    }
  }

  private func pin(
    _ host: Host, _ object: MemoryObjectHandle, _ pages: Range<Int>
  ) -> Bool {
    host.memory.pointee.pinObject(
      object, pageRange: pages, translations: host.translations,
      invalidateDevice: { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(
          device: device, pasid: pasid, base: base, size: size)
      })
  }

  private func reclaimOnce(_ host: Host) -> ReclaimMechanism? {
    host.memory.pointee.reclaimStep(
      device: .laptop, coldThreshold: .max, translations: host.translations,
      invalidateDevice: { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(
          device: device, pasid: pasid, base: base, size: size)
      })
  }

  private func translationFrames(
    _ host: Host, _ object: MemoryObjectHandle, _ pages: Range<Int>
  ) -> [TranslationFrame?]? {
    var output = [TranslationFrame?](repeating: nil, count: pages.count)
    let written = output.withUnsafeMutableBufferPointer { buffer in
      host.memory.pointee.objectTranslationFrames(object, pageRange: pages, into: buffer)
    }
    return written ? output : nil
  }

  private func backing(_ host: Host, _ object: MemoryObjectHandle, page: Int = 0) -> FaultBacking? {
    let backing: FaultBacking?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.faultBacking(object, page: page)
    }
    return backing ?? nil
  }

  /// Compress one resident composition-owned page through the memory owner's
  /// real reclamation path. The loop is bounded by reclamation evidence, not
  /// by a guessed aging count.
  private func compressResidentObject(
    _ host: Host, _ object: MemoryObjectHandle, page: Int = 0
  ) -> Bool {
    for _ in 0..<8 where backing(host, object, page: page) == .resident {
      guard
        let step = host.memory.pointee.reclaimStep(
          device: .laptop, coldThreshold: .max, translations: host.translations,
          invalidateDevice: { device, pasid, base, size in
            host.machine().invalidateDeviceTranslations(
              device: device, pasid: pasid, base: base, size: size)
          }),
        step != .exhausted
      else { return false }
    }
    return backing(host, object, page: page) == .compressed
  }

  private func copySlice(
    _ host: Host, _ object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.sliceObjectCopyOnWrite(
      UnsafePointer(host.memory), object: object, offset: offset, length: length,
      machine: host.machine()) ?? nil
  }

  private func pinWithFrames(
    _ host: Host, _ object: MemoryObjectHandle, _ pages: Range<Int>, sentinel: TranslationFrame,
    outputCount: Int? = nil, firstTouchCPU: Int? = nil
  ) -> (written: Bool, frames: [TranslationFrame]) {
    var output = [TranslationFrame](repeating: sentinel, count: outputCount ?? pages.count)
    let written = output.withUnsafeMutableBufferPointer { buffer in
      host.memory.pointee.pinObject(
        object, pageRange: pages, into: buffer, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          host.machine().invalidateDeviceTranslations(
            device: device, pasid: pasid, base: base, size: size)
        }, firstTouchCPU: firstTouchCPU)
    }
    return (written, output)
  }

  private func pinForDevice(
    _ host: Host, _ object: MemoryObjectHandle, _ pages: Range<Int>, sentinel: TranslationFrame,
    outputCount: Int? = nil,
    pressure: UnsafePointer<KernelMemoryPressure<HostLock>>? = nil,
    firstTouchCPU: Int? = nil
  ) -> (admission: KernelMemoryDevicePinResult, frames: [TranslationFrame]) {
    var output = [TranslationFrame](repeating: sentinel, count: outputCount ?? pages.count)
    let admission = output.withUnsafeMutableBufferPointer { buffer in
      host.memory.pointee.pinObjectForDevice(
        object, pageRange: pages, into: buffer, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          host.machine().invalidateDeviceTranslations(
            device: device, pasid: pasid, base: base, size: size)
        }, pressure: pressure, firstTouchCPU: firstTouchCPU)
    }
    return (admission, output)
  }

  /// Map a composition-owned object into one process so a copy-on-write
  /// separation has a real processor translation and device binding to
  /// revoke.
  private func mapObjectForDevicePin(
    _ host: Host, _ client: inout Client, _ object: MemoryObjectHandle, at address: UInt64
  ) -> UInt64? {
    guard let map = client.process.pointee.initialMap else { return nil }
    _ = host.memory.pointee.reserveRange(base: address, size: Host.pageSize, in: map)
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory), object: object, offset: 0, size: Host.pageSize,
      protection: Client.readWrite, rights: TarwinRights.read | TarwinRights.write,
      at: address, in: map, machine: host.machine())
    return placed ?? nil
  }

  /// Device-pin admission materializes demand-zero backing itself. That
  /// zero-filled first touch belongs to the thread performing admission, so
  /// all three pinning surfaces place it by the current processor's firmware
  /// memory node rather than treating device ownership as node-neutral.
  func testDevicePinMaterializationUsesTheAdmittingProcessorsMemoryNode() {
    let host = Host(pages: 32, twoMemoryNodes: true)
    guard let pinned = create(host, pages: 1),
      let framed = create(host, pages: 1),
      let admitted = create(host, pages: 1),
      let sentinelObject = create(host, pages: 1),
      write(host, sentinelObject, bytes: [0x71]) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(sentinelObject, page: 0)
    else { return XCTFail("object creation refused") }

    XCTAssertTrue(
      host.memory.pointee.pinObject(
        pinned, pageRange: 0..<1, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          host.machine().invalidateDeviceTranslations(
            device: device, pasid: pasid, base: base, size: size)
        }, firstTouchCPU: 0))
    let frameAnswer = pinWithFrames(host, framed, 0..<1, sentinel: sentinel, firstTouchCPU: 7)
    XCTAssertTrue(frameAnswer.written)
    let admission = pinForDevice(host, admitted, 0..<1, sentinel: sentinel, firstTouchCPU: 7)
    XCTAssertEqual(admission.admission, .pinned)

    guard let first = host.memory.pointee.objectTranslationFrame(pinned, page: 0),
      case .frame(let firstFrame) = first.location,
      case .frame(let secondFrame) = frameAnswer.frames[0].location,
      case .frame(let thirdFrame) = admission.frames[0].location
    else { return XCTFail("pinned backing did not publish frames") }
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(firstFrame), 0)
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(secondFrame), 1)
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(thirdFrame), 1)
    XCTAssertEqual(host.memory.pointee.unpinObject(pinned, pageRange: 0..<1), true)
    XCTAssertEqual(host.memory.pointee.unpinObject(framed, pageRange: 0..<1), true)
    XCTAssertEqual(host.memory.pointee.unpinObject(admitted, pageRange: 0..<1), true)
    XCTAssertEqual(destroy(host, sentinelObject), true)
  }

  /// A demand-zero hole has no publishable frame. Materialization supplies
  /// one serialized frame answer, pinning keeps that exact answer stable, and
  /// destroying the object makes the handle stale rather than recycling it
  /// into a later object's frame.
  func testTranslationFrameSnapshotTracksResidencyAndObjectLifetime() {
    let host = Host()
    guard let object = create(host, pages: 2) else { return XCTFail("object creation refused") }
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 0))
    XCTAssertEqual(write(host, object, bytes: [0x5a]), true)

    guard let materialized = host.memory.pointee.objectTranslationFrame(object, page: 0),
      case .frame(let before) = materialized.location
    else { return XCTFail("materialized backing has no frame") }
    XCTAssertTrue(materialized.taggable)
    XCTAssertTrue(pin(host, object, 0..<1))
    guard let pinnedFrame = host.memory.pointee.objectTranslationFrame(object, page: 0),
      case .frame(let pinned) = pinnedFrame.location
    else { return XCTFail("pinned backing has no frame") }
    XCTAssertTrue(pinnedFrame.taggable)
    XCTAssertEqual(pinned, before)
    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 1))
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 2))

    XCTAssertEqual(destroy(host, object), true)
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 0))
  }

  /// A range lookup is one exact serialized snapshot: resident holes stay
  /// nil and are not materialized by the query, while malformed geometry,
  /// a wrong output count, an out-of-object range and a stale handle write
  /// nothing and fail before one output element changes.
  func testTranslationFrameRangeSnapshotIsExactAndDoesNotMaterialize() {
    let host = Host()
    guard let object = create(host, pages: 3) else { return XCTFail("object creation refused") }
    XCTAssertEqual(write(host, object, bytes: [0x31], offset: 0), true)
    XCTAssertEqual(write(host, object, bytes: [0x33], offset: Int(Host.pageSize) * 2), true)

    guard let snapshot = translationFrames(host, object, 0..<3) else {
      return XCTFail("resident range snapshot refused")
    }
    XCTAssertNotNil(snapshot[0])
    XCTAssertNil(snapshot[1])
    XCTAssertNotNil(snapshot[2])
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 1))
    guard let before = snapshot[0] else { return XCTFail("first frame missing") }

    var short = [TranslationFrame?](repeating: before, count: 2)
    let shortWrite = short.withUnsafeMutableBufferPointer { buffer in
      host.memory.pointee.objectTranslationFrames(object, pageRange: 0..<3, into: buffer)
    }
    XCTAssertFalse(shortWrite)
    XCTAssertEqual(short, [before, before])

    var one = [TranslationFrame?](repeating: before, count: 1)
    let malformedWrite = one.withUnsafeMutableBufferPointer { buffer in
      host.memory.pointee.objectTranslationFrames(object, pageRange: 1..<1, into: buffer)
    }
    XCTAssertFalse(malformedWrite)
    XCTAssertEqual(one, [before])
    XCTAssertNil(translationFrames(host, object, 2..<4))

    XCTAssertEqual(destroy(host, object), true)
    XCTAssertNil(translationFrames(host, object, 0..<3))
  }

  /// The pin-and-frame operation materializes demand-zero backing, answers
  /// every frame in the same memory-owner instant, and keeps those exact
  /// frame identities stable until the balancing release.
  func testPinPublishesExactFramesAndMaterializesInOneOperation() {
    let host = Host()
    guard let object = create(host, pages: 2) else { return XCTFail("object creation refused") }
    XCTAssertEqual(write(host, object, bytes: [0x91], offset: 0), true)
    guard let sentinel = host.memory.pointee.objectTranslationFrame(object, page: 0)
    else { return XCTFail("materialized sentinel has no frame") }
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 1))

    let pinned = pinWithFrames(host, object, 0..<2, sentinel: sentinel)
    XCTAssertTrue(pinned.written)
    XCTAssertEqual(pinned.frames.count, 2)
    XCTAssertEqual(pinned.frames[0], host.memory.pointee.objectTranslationFrame(object, page: 0))
    XCTAssertEqual(pinned.frames[1], host.memory.pointee.objectTranslationFrame(object, page: 1))
    XCTAssertTrue(pinned.frames[0].taggable)
    XCTAssertTrue(pinned.frames[1].taggable)

    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<2))
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 0..<2))
    XCTAssertEqual(destroy(host, object), true)
  }

  /// A compressed page has no frame a device may use. The atomic pin output
  /// restores it through the composition's backing ownership first, then
  /// publishes the resident frame the same pin holds.
  func testPinFramePublicationRestoresCompressedBackingBeforePublication() {
    let host = Host(compressedSlots: 2)
    guard let object = create(host, pages: 1) else { return XCTFail("object creation refused") }
    XCTAssertEqual(write(host, object, bytes: [UInt8](repeating: 0x96, count: 128)), true)
    XCTAssertTrue(compressResidentObject(host, object))
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 0))

    guard let sentinelObject = create(host, pages: 1),
      write(host, sentinelObject, bytes: [0x97], offset: 0) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(sentinelObject, page: 0)
    else { return XCTFail("sentinel object fixture") }
    let pinned = pinWithFrames(host, object, 0..<1, sentinel: sentinel)
    XCTAssertTrue(pinned.written)
    XCTAssertEqual(pinned.frames.count, 1)
    XCTAssertEqual(host.memory.pointee.objectTranslationFrame(object, page: 0), pinned.frames[0])
    XCTAssertTrue(pinned.frames[0].taggable)
    XCTAssertEqual(backing(host, object), .resident)

    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertEqual(destroy(host, object), true)
    XCTAssertEqual(destroy(host, sentinelObject), true)
  }

  /// DMA may write, so pinning a copy-on-write window separates its frame
  /// before the device receives it. The output is the child's new private
  /// frame in the same operation, while the parent's original frame answer
  /// remains exactly unchanged.
  func testPinFramePublicationSeparatesCopyOnWriteBeforePublication() {
    let host = Host()
    guard let parent = create(host, pages: 1) else { return XCTFail("parent creation refused") }
    XCTAssertEqual(write(host, parent, bytes: [0x95], offset: 0), true)
    guard let parentFrame = host.memory.pointee.objectTranslationFrame(parent, page: 0)
    else { return XCTFail("parent has no resident frame") }
    guard let child = copySlice(host, parent, offset: 0, length: Host.pageSize)
    else { return XCTFail("copy-on-write child creation refused") }
    XCTAssertEqual(host.memory.pointee.objectTranslationFrame(child, page: 0), parentFrame)

    let pinned = pinWithFrames(host, child, 0..<1, sentinel: parentFrame)
    XCTAssertTrue(pinned.written)
    XCTAssertEqual(pinned.frames.count, 1)
    XCTAssertNotEqual(pinned.frames[0], parentFrame)
    XCTAssertEqual(host.memory.pointee.objectTranslationFrame(child, page: 0), pinned.frames[0])
    XCTAssertEqual(host.memory.pointee.objectTranslationFrame(parent, page: 0), parentFrame)

    XCTAssertTrue(host.memory.pointee.unpinObject(child, pageRange: 0..<1))
    XCTAssertEqual(destroy(host, child), true)
    XCTAssertEqual(destroy(host, parent), true)
  }

  /// A refused pin-and-frame operation writes no output element and retains
  /// no pin: the output count must exactly match the page range, the range
  /// must be inside the object, and a destroyed handle is stale rather than
  /// recycled into another object's frames.
  func testPinFramePublicationFailureWritesNothingAndRetainsNoPin() {
    let host = Host()
    guard let object = create(host, pages: 2) else { return XCTFail("object creation refused") }
    XCTAssertEqual(write(host, object, bytes: [0x92], offset: 0), true)
    guard let sentinel = host.memory.pointee.objectTranslationFrame(object, page: 0)
    else { return XCTFail("materialized sentinel has no frame") }

    let short = pinWithFrames(host, object, 0..<2, sentinel: sentinel, outputCount: 1)
    XCTAssertFalse(short.written)
    XCTAssertEqual(short.frames, [sentinel])
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 0..<2))

    let outside = pinWithFrames(host, object, 1..<3, sentinel: sentinel)
    XCTAssertFalse(outside.written)
    XCTAssertEqual(outside.frames, [sentinel, sentinel])
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 1..<3))

    guard let sealedObject = create(host, pages: 2) else { return XCTFail("sealed object creation refused") }
    XCTAssertEqual(write(host, sealedObject, bytes: [0x94], offset: 0), true)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.sealObject(
        UnsafePointer(host.memory), object: sealedObject, machine: host.machine()), true)
    let readonly = pinWithFrames(host, sealedObject, 0..<2, sentinel: sentinel)
    XCTAssertFalse(readonly.written)
    XCTAssertEqual(readonly.frames, [sentinel, sentinel])
    XCTAssertFalse(host.memory.pointee.unpinObject(sealedObject, pageRange: 0..<2))
    XCTAssertEqual(destroy(host, sealedObject), true)

    XCTAssertEqual(destroy(host, object), true)
    let stale = pinWithFrames(host, object, 0..<2, sentinel: sentinel)
    XCTAssertFalse(stale.written)
    XCTAssertEqual(stale.frames, [sentinel, sentinel])
  }

  /// Device admission is not a separate evidence query followed by a pin:
  /// ordinary writable RAM is validated, materialized, pinned and published
  /// in one memory-owner instant, and the exact answers remain stable until
  /// their one balancing release.
  func testDevicePinAdmissionPublishesOrdinaryRamInOneOperation() {
    let host = Host()
    guard let object = create(host, pages: 2) else { return XCTFail("object creation refused") }
    XCTAssertEqual(write(host, object, bytes: [0x9a], offset: 0), true)
    guard let sentinelObject = create(host, pages: 1),
      write(host, sentinelObject, bytes: [0x90], offset: 0) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(sentinelObject, page: 0)
    else { return XCTFail("sentinel object fixture") }

    let pinned = pinForDevice(host, object, 0..<2, sentinel: sentinel)
    XCTAssertEqual(pinned.admission, .pinned)
    XCTAssertEqual(pinned.frames.count, 2)
    XCTAssertEqual(pinned.frames[0], host.memory.pointee.objectTranslationFrame(object, page: 0))
    XCTAssertEqual(pinned.frames[1], host.memory.pointee.objectTranslationFrame(object, page: 1))
    XCTAssertNotEqual(pinned.frames[0], sentinel)
    XCTAssertNotEqual(pinned.frames[1], sentinel)

    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<2))
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 0..<2))
    XCTAssertEqual(destroy(host, object), true)
    XCTAssertEqual(destroy(host, sentinelObject), true)
  }

  /// Device-DMA admission is a backing-allocation edge too: restoring and
  /// pinning the range observes the exact free-memory threshold crossing in
  /// the same way as a fault or loader write, so the pressure thread is not
  /// left asleep until a later allocation happens to notice the crossing.
  func testDevicePinObservationKicksWhenBackingAllocationCrossesAPressureBoundary() {
    let host = Host()
    let pressure = Pressure(host, warning: 24, critical: 8, relief: 0)
    guard let object = create(host, pages: 8) else { return XCTFail("object creation refused") }
    guard let sentinelObject = create(host, pages: 1),
      write(host, sentinelObject, bytes: [0x92], offset: 0) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(sentinelObject, page: 0)
    else { return XCTFail("sentinel object fixture") }
    let wakes = host.sleepers.wakes

    let pinned = pinForDevice(
      host, object, 0..<8, sentinel: sentinel, pressure: pressure.pressurePointer)
    XCTAssertEqual(pinned.admission, .pinned)
    XCTAssertEqual(host.sleepers.wakes, wakes + 1)

    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<8))
    XCTAssertEqual(destroy(host, object), true)
    XCTAssertEqual(destroy(host, sentinelObject), true)
    _ = pressure.freePages
  }

  /// Every pre-pin refusal carries its exact admission class, writes no
  /// frame answer and retains no pin. Geometry outside the object is
  /// distinguished from a malformed request, a stale handle from an object
  /// whose write authority has been sealed away.
  func testDevicePinAdmissionRefusalsAreExactAndInert() {
    let host = Host()
    guard let object = create(host, pages: 2) else { return XCTFail("object creation refused") }
    XCTAssertEqual(write(host, object, bytes: [0x9b], offset: 0), true)
    guard let sentinelObject = create(host, pages: 1),
      write(host, sentinelObject, bytes: [0x91], offset: 0) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(sentinelObject, page: 0)
    else { return XCTFail("sentinel object fixture") }

    let negative = pinForDevice(host, object, -1..<1, sentinel: sentinel)
    XCTAssertEqual(negative.admission, .invalidRequest)
    XCTAssertEqual(negative.frames, [sentinel, sentinel])
    let short = pinForDevice(host, object, 0..<2, sentinel: sentinel, outputCount: 1)
    XCTAssertEqual(short.admission, .invalidRequest)
    XCTAssertEqual(short.frames, [sentinel])
    let empty = pinForDevice(host, object, 1..<1, sentinel: sentinel)
    XCTAssertEqual(empty.admission, .invalidRequest)
    XCTAssertTrue(empty.frames.isEmpty)

    let outside = pinForDevice(host, object, 1..<3, sentinel: sentinel)
    XCTAssertEqual(outside.admission, .rangeOutsideObject)
    XCTAssertEqual(outside.frames, [sentinel, sentinel])
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 1..<3))

    guard let sealedObject = create(host, pages: 2) else { return XCTFail("sealed object creation refused") }
    XCTAssertEqual(write(host, sealedObject, bytes: [0x9c], offset: 0), true)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.sealObject(
        UnsafePointer(host.memory), object: sealedObject, machine: host.machine()), true)
    let readonly = pinForDevice(host, sealedObject, 0..<2, sentinel: sentinel)
    XCTAssertEqual(readonly.admission, .unwritable)
    XCTAssertEqual(readonly.frames, [sentinel, sentinel])
    XCTAssertFalse(host.memory.pointee.unpinObject(sealedObject, pageRange: 0..<2))
    XCTAssertEqual(destroy(host, sealedObject), true)

    guard let parent = create(host, pages: 1) else { return XCTFail("shared parent creation refused") }
    XCTAssertEqual(write(host, parent, bytes: [0xa6], offset: 0), true)
    guard
      let window = KernelMemorySpace<HostLock>.sliceObjectShared(
        UnsafePointer(host.memory), object: parent, offset: 0, length: Host.pageSize) ?? nil
    else { return XCTFail("shared window creation refused") }
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.sealObject(
        UnsafePointer(host.memory), object: parent, machine: host.machine()), true)
    let sealedBacking = pinForDevice(host, window, 0..<1, sentinel: sentinel)
    XCTAssertEqual(sealedBacking.admission, .unwritable)
    XCTAssertEqual(sealedBacking.frames, [sentinel])
    XCTAssertFalse(host.memory.pointee.unpinObject(window, pageRange: 0..<1))
    XCTAssertEqual(destroy(host, window), true)
    XCTAssertEqual(destroy(host, parent), true)

    XCTAssertEqual(destroy(host, object), true)
    let stale = pinForDevice(host, object, 0..<2, sentinel: sentinel)
    XCTAssertEqual(stale.admission, .staleObject)
    XCTAssertEqual(stale.frames, [sentinel, sentinel])
    XCTAssertEqual(destroy(host, sentinelObject), true)
  }

  /// Physical descriptors are evidence of another owner, not DMA backing.
  /// Admission refuses direct MMIO and firmware memory and, crucially, the
  /// shared windows that alias them: a window has no physical-use word of
  /// its own, so only the ultimate backing classification in the same
  /// serialized operation can close that hole.
  func testDevicePinAdmissionRefusesPhysicalBackingThroughSharedWindows() {
    let host = Host(deviceFrames: 1)
    guard let ordinary = create(host, pages: 1), write(host, ordinary, bytes: [0x9d]) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(ordinary, page: 0)
    else { return XCTFail("sentinel object fixture") }

    guard
      let physical = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1,
        physicalBase: 31 * Host.pageSize, physicalUse: .mmioRange) ?? nil
    else { return XCTFail("physical object creation refused") }
    let direct = pinForDevice(host, physical, 0..<1, sentinel: sentinel)
    XCTAssertEqual(direct.admission, .deviceMemory)
    XCTAssertEqual(direct.frames, [sentinel])
    guard
      let window = KernelMemorySpace<HostLock>.sliceObjectShared(
        UnsafePointer(host.memory), object: physical, offset: 0, length: Host.pageSize) ?? nil
    else { return XCTFail("shared physical window creation refused") }
    let aliased = pinForDevice(host, window, 0..<1, sentinel: sentinel)
    XCTAssertEqual(aliased.admission, .deviceMemory)
    XCTAssertEqual(aliased.frames, [sentinel])
    XCTAssertEqual(destroy(host, window), true)
    XCTAssertEqual(destroy(host, physical), true)

    guard
      let firmware = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1,
        physicalBase: 31 * Host.pageSize, physicalUse: .firmwareTable) ?? nil
    else { return XCTFail("firmware object creation refused") }
    let firmwareDirect = pinForDevice(host, firmware, 0..<1, sentinel: sentinel)
    XCTAssertEqual(firmwareDirect.admission, .firmwareMemory)
    guard
      let firmwareWindow = KernelMemorySpace<HostLock>.sliceObjectShared(
        UnsafePointer(host.memory), object: firmware, offset: 0, length: Host.pageSize) ?? nil
    else { return XCTFail("shared firmware window creation refused") }
    let firmwareAliased = pinForDevice(host, firmwareWindow, 0..<1, sentinel: sentinel)
    XCTAssertEqual(firmwareAliased.admission, .firmwareMemory)
    XCTAssertEqual(firmwareAliased.frames, [sentinel])
    XCTAssertEqual(destroy(host, firmwareWindow), true)
    XCTAssertEqual(destroy(host, firmware), true)
    XCTAssertEqual(destroy(host, ordinary), true)
  }

  /// A write-through window of ordinary RAM is DMA backing even though the
  /// physical-use classification lives on its backing object. Admission
  /// follows that backing exactly: the same resident frame is pinned through
  /// the window and published to the device owner.
  func testDevicePinAdmissionPublishesSharedOrdinaryRamWindow() {
    let host = Host()
    guard let parent = create(host, pages: 1) else { return XCTFail("parent creation refused") }
    XCTAssertEqual(write(host, parent, bytes: [0xa4], offset: 0), true)
    guard let parentFrame = host.memory.pointee.objectTranslationFrame(parent, page: 0)
    else { return XCTFail("parent has no resident frame") }
    guard
      let window = KernelMemorySpace<HostLock>.sliceObjectShared(
        UnsafePointer(host.memory), object: parent, offset: 0, length: Host.pageSize) ?? nil
    else { return XCTFail("shared window creation refused") }
    guard let sentinelObject = create(host, pages: 1),
      write(host, sentinelObject, bytes: [0xa5], offset: 0) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(sentinelObject, page: 0)
    else { return XCTFail("sentinel object fixture") }

    let pinned = pinForDevice(host, window, 0..<1, sentinel: sentinel)
    XCTAssertEqual(pinned.admission, .pinned)
    XCTAssertEqual(pinned.frames, [parentFrame])
    XCTAssertTrue(host.memory.pointee.unpinObject(window, pageRange: 0..<1))
    XCTAssertFalse(host.memory.pointee.unpinObject(window, pageRange: 0..<1))
    XCTAssertEqual(destroy(host, window), true)
    XCTAssertEqual(destroy(host, parent), true)
    XCTAssertEqual(destroy(host, sentinelObject), true)
  }

  /// Restoration is inside the admission operation: a compressed page is
  /// decompressed through the composition's backing ownership before the pin
  /// exists, and only the resident replacement frame reaches the caller.
  func testDevicePinAdmissionRestoresCompressedBackingBeforePinning() {
    let host = Host(compressedSlots: 2)
    guard let object = create(host, pages: 1) else { return XCTFail("object creation refused") }
    XCTAssertEqual(write(host, object, bytes: [UInt8](repeating: 0x9e, count: 128)), true)
    XCTAssertTrue(compressResidentObject(host, object))
    guard let sentinelObject = create(host, pages: 1),
      write(host, sentinelObject, bytes: [0x9f], offset: 0) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(sentinelObject, page: 0)
    else { return XCTFail("sentinel object fixture") }

    let pinned = pinForDevice(host, object, 0..<1, sentinel: sentinel)
    XCTAssertEqual(pinned.admission, .pinned)
    XCTAssertEqual(pinned.frames.count, 1)
    XCTAssertNotEqual(pinned.frames[0], sentinel)
    XCTAssertEqual(backing(host, object), .resident)
    XCTAssertEqual(host.memory.pointee.objectTranslationFrame(object, page: 0), pinned.frames[0])
    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertEqual(destroy(host, object), true)
    XCTAssertEqual(destroy(host, sentinelObject), true)
  }

  /// A refused device invalidation is an admission refusal before
  /// copy-on-write separation. No frame answer is written and no pin is
  /// retained; when the device accepts the same revocation the retry
  /// publishes the child's new private frame while the parent keeps its
  /// original frame exactly.
  func testDevicePinAdmissionCopyOnWriteRevocationIsAtomic() {
    let host = Host()
    var client = Client(host)
    let base: UInt64 = 0x800_00a0_0000
    guard let parent = create(host, pages: 1) else { return XCTFail("parent creation refused") }
    XCTAssertEqual(write(host, parent, bytes: [0xa1], offset: 0), true)
    guard let parentFrame = host.memory.pointee.objectTranslationFrame(parent, page: 0)
    else { return XCTFail("parent has no resident frame") }
    guard let child = copySlice(host, parent, offset: 0, length: Host.pageSize)
    else { return XCTFail("copy-on-write child creation refused") }
    XCTAssertEqual(mapObjectForDevicePin(host, &client, child, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    guard let name = client.process.pointee.initialMap else { return XCTFail("client has no space") }
    XCTAssertNotNil(host.memory.pointee.bindDeviceMemory(device: 7, pasid: 3, ofAddressSpace: name))
    guard let sentinelObject = create(host, pages: 1),
      write(host, sentinelObject, bytes: [0xa7], offset: 0) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(sentinelObject, page: 0)
    else { return XCTFail("sentinel object fixture") }

    host.deviceInvalidationFails = true
    let refused = pinForDevice(host, child, 0..<1, sentinel: sentinel)
    XCTAssertEqual(refused.admission, .revocationRefused)
    XCTAssertEqual(refused.frames, [sentinel])
    XCTAssertFalse(host.memory.pointee.unpinObject(child, pageRange: 0..<1))
    XCTAssertEqual(host.memory.pointee.objectTranslationFrame(child, page: 0), parentFrame)

    host.deviceInvalidationFails = false
    let pinned = pinForDevice(host, child, 0..<1, sentinel: sentinel)
    XCTAssertEqual(pinned.admission, .pinned)
    XCTAssertNotEqual(pinned.frames[0], parentFrame)
    XCTAssertEqual(host.memory.pointee.objectTranslationFrame(child, page: 0), pinned.frames[0])
    XCTAssertEqual(host.memory.pointee.objectTranslationFrame(parent, page: 0), parentFrame)
    XCTAssertTrue(host.memory.pointee.unpinObject(child, pageRange: 0..<1))
  }

  /// Backing-resource exhaustion is inert admission evidence: the operation
  /// does not mistake an unmaterialized hole for publishable DMA memory,
  /// writes no frame and retains no partial pin.
  func testDevicePinAdmissionBackingExhaustionIsInert() {
    let host = Host(pages: 1)
    guard let donor = create(host, pages: 1), let target = create(host, pages: 1)
    else { return XCTFail("object creation refused") }
    XCTAssertEqual(write(host, donor, bytes: [0xa2], offset: 0), true)
    guard let sentinel = host.memory.pointee.objectTranslationFrame(donor, page: 0)
    else { return XCTFail("donor has no resident frame") }

    let refused = pinForDevice(host, target, 0..<1, sentinel: sentinel)
    XCTAssertEqual(refused.admission, .backingUnavailable)
    XCTAssertEqual(refused.frames, [sentinel])
    XCTAssertFalse(host.memory.pointee.unpinObject(target, pageRange: 0..<1))
    XCTAssertEqual(destroy(host, target), true)
    XCTAssertEqual(destroy(host, donor), true)
  }

  /// Device-pin admission is one exact object snapshot. Ordinary anonymous
  /// memory is writable non-device backing, malformed geometry is reported
  /// without hiding the object's real page count, physical MMIO is directly
  /// classified, and shared windows of MMIO or firmware memory carry their
  /// backing object's use even though the windows themselves have no direct
  /// physical-use word.
  func testDevicePinShapeJoinsGeometryWriteAuthorityAndBackingClassification() {
    let host = Host(deviceFrames: 1)
    guard let object = create(host, pages: 3) else { return XCTFail("object creation refused") }
    guard let ordinary = host.memory.pointee.objectDevicePinShape(object, pageRange: 0..<2)
    else { return XCTFail("ordinary object shape refused") }
    XCTAssertEqual(ordinary.pages, 3)
    XCTAssertTrue(ordinary.rangeInObject)
    XCTAssertTrue(ordinary.writable)
    XCTAssertFalse(ordinary.deviceMemory)
    XCTAssertNil(ordinary.physicalUse)
    XCTAssertNil(ordinary.backingPhysicalUse)

    guard let empty = host.memory.pointee.objectDevicePinShape(object, pageRange: 1..<1)
    else { return XCTFail("malformed-range shape refused") }
    XCTAssertEqual(empty.pages, 3)
    XCTAssertFalse(empty.rangeInObject)
    XCTAssertFalse(empty.writable)
    guard let outside = host.memory.pointee.objectDevicePinShape(object, pageRange: 2..<4)
    else { return XCTFail("out-of-object shape refused") }
    XCTAssertFalse(outside.rangeInObject)
    XCTAssertFalse(outside.writable)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.sealObject(
        UnsafePointer(host.memory), object: object, machine: host.machine()), true)
    guard let sealed = host.memory.pointee.objectDevicePinShape(object, pageRange: 0..<2)
    else { return XCTFail("sealed object shape refused") }
    XCTAssertTrue(sealed.rangeInObject)
    XCTAssertFalse(sealed.writable)
    XCTAssertEqual(destroy(host, object), true)
    XCTAssertNil(host.memory.pointee.objectDevicePinShape(object, pageRange: 0..<1))

    guard
      let physical = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1,
        physicalBase: 31 * Host.pageSize, physicalUse: .mmioRange) ?? nil
    else { return XCTFail("physical object creation refused") }
    guard let physicalShape = host.memory.pointee.objectDevicePinShape(physical, pageRange: 0..<1)
    else { return XCTFail("physical object shape refused") }
    XCTAssertTrue(physicalShape.rangeInObject)
    XCTAssertTrue(physicalShape.deviceMemory)
    XCTAssertEqual(physicalShape.physicalUse, .mmioRange)
    XCTAssertEqual(physicalShape.backingPhysicalUse, .mmioRange)

    guard
      let window = KernelMemorySpace<HostLock>.sliceObjectShared(
        UnsafePointer(host.memory), object: physical, offset: 0, length: Host.pageSize) ?? nil
    else { return XCTFail("shared physical window creation refused") }
    guard let windowShape = host.memory.pointee.objectDevicePinShape(window, pageRange: 0..<1)
    else { return XCTFail("shared-window shape refused") }
    XCTAssertTrue(windowShape.rangeInObject)
    XCTAssertTrue(windowShape.deviceMemory)
    XCTAssertNil(windowShape.physicalUse)
    XCTAssertEqual(windowShape.backingPhysicalUse, .mmioRange)
    XCTAssertEqual(destroy(host, window), true)
    XCTAssertEqual(destroy(host, physical), true)

    guard
      let firmware = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .physical, pages: 1,
        physicalBase: 31 * Host.pageSize, physicalUse: .firmwareTable) ?? nil
    else { return XCTFail("firmware object creation refused") }
    guard let firmwareShape = host.memory.pointee.objectDevicePinShape(firmware, pageRange: 0..<1)
    else { return XCTFail("firmware object shape refused") }
    XCTAssertTrue(firmwareShape.rangeInObject)
    XCTAssertFalse(firmwareShape.deviceMemory)
    XCTAssertEqual(firmwareShape.physicalUse, .firmwareTable)
    XCTAssertEqual(firmwareShape.backingPhysicalUse, .firmwareTable)

    guard
      let firmwareWindow = KernelMemorySpace<HostLock>.sliceObjectShared(
        UnsafePointer(host.memory), object: firmware, offset: 0, length: Host.pageSize) ?? nil
    else { return XCTFail("shared firmware window creation refused") }
    guard let firmwareWindowShape = host.memory.pointee.objectDevicePinShape(
      firmwareWindow, pageRange: 0..<1)
    else { return XCTFail("shared firmware window shape refused") }
    XCTAssertFalse(firmwareWindowShape.deviceMemory)
    XCTAssertNil(firmwareWindowShape.physicalUse)
    XCTAssertEqual(firmwareWindowShape.backingPhysicalUse, .firmwareTable)
    XCTAssertEqual(destroy(host, firmwareWindow), true)
    XCTAssertEqual(destroy(host, firmware), true)
  }

  /// Release is per page and exactly once: an already released page fails
  /// without disturbing its still-pinned neighbor, and malformed ranges fail
  /// without touching either page.
  func testUnpinReleasesExactPagesExactlyOnce() {
    let host = Host()
    guard let object = create(host, pages: 2) else { return XCTFail("object creation refused") }
    XCTAssertEqual(
      write(host, object, bytes: [UInt8](repeating: 0x63, count: Int(Host.pageSize) * 2)), true)
    XCTAssertTrue(pin(host, object, 0..<2))

    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 1..<1))
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 1..<3))
    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 1..<2))
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 1..<2))
    XCTAssertEqual(destroy(host, object), true)
  }

  /// Pins nest by count. Releasing one of two pins leaves the volatile page
  /// wired against purge, and only the balancing second release returns its
  /// backing to volatile reclamation.
  func testUnpinBalancesRepeatedPinsExactly() {
    let host = Host()
    guard let object = create(host, pages: 1, discardable: true)
    else { return XCTFail("discardable object creation refused") }
    XCTAssertEqual(write(host, object, bytes: [0x84]), true)
    XCTAssertTrue(pin(host, object, 0..<1))
    XCTAssertTrue(pin(host, object, 0..<1))

    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertNotEqual(reclaimOnce(host), .purgeVolatile)
    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertEqual(reclaimOnce(host), .purgeVolatile)
    XCTAssertEqual(destroy(host, object), true)
  }

  /// Multi-page release validates every page before changing one count. A
  /// range whose second page was never pinned answers false and leaves the
  /// first page wired, which keeps its volatile object out of purge; the
  /// exact later release returns that same object to reclamation.
  func testUnpinIsAtomicAcrossTheRangeAndReturnsMemoryToReclaim() {
    let host = Host()
    guard let object = create(host, pages: 2, discardable: true)
    else { return XCTFail("discardable object creation refused") }
    let input = [UInt8](repeating: 0x74, count: Int(Host.pageSize) * 2)
    XCTAssertEqual(write(host, object, bytes: input), true)
    XCTAssertTrue(pin(host, object, 0..<1))

    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 0..<2))
    XCTAssertNotEqual(reclaimOnce(host), .purgeVolatile)
    var reread = [UInt8](repeating: 0, count: input.count)
    let readBack = reread.withUnsafeMutableBytes { output in
      KernelMemorySpace<HostLock>.readObject(
        UnsafePointer(host.memory), object: object, offset: 0, into: output, machine: host.machine())
    }
    XCTAssertEqual(readBack, true)
    XCTAssertEqual(reread, input)

    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertEqual(reclaimOnce(host), .purgeVolatile)
    let zeroes = [UInt8](repeating: 0, count: input.count)
    reread = [UInt8](repeating: 0xaa, count: input.count)
    let afterPurge = reread.withUnsafeMutableBytes { output in
      KernelMemorySpace<HostLock>.readObject(
        UnsafePointer(host.memory), object: object, offset: 0, into: output, machine: host.machine())
    }
    XCTAssertEqual(afterPurge, true)
    XCTAssertEqual(reread, zeroes)
    XCTAssertEqual(destroy(host, object), true)
  }

  /// File-cache backing is RAM ownership, not the physical-descriptor
  /// backing DMA admission refuses. A shared file page is admitted by
  /// upgrading its lease to writable in the same operation that pins it, and
  /// the published frame is exactly that lease's physical address.
  func testDevicePinAdmissionPublishesWritableFileLease() {
    let base: UInt64 = 0x800_00d0_0000
    let bytes = [UInt8](repeating: 0x52, count: Int(Host.pageSize))
    let pager = TestFilePager(object: 92, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let map = client.process.pointee.initialMap,
      let backing = pager.backing(object: 92)
    else { return XCTFail("file mapping fixture") }
    XCTAssertTrue(host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: map) == true)
    let readWrite = MemoryCallConstants.protectionRead | MemoryCallConstants.protectionWrite
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapFile(
      UnsafePointer(host.memory), backing: backing, offset: 0, size: Host.pageSize,
      protection: readWrite, rights: TarwinRights.read | TarwinRights.write,
      at: base, in: map, machine: host.machine())
    XCTAssertEqual(placed ?? nil, base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    guard let mapped = host.memory.pointee.mappedPage(at: base, in: map),
      let leaf = host.translation(client.process, base)
    else { return XCTFail("file backing was not published") }

    guard let sentinelObject = create(host, pages: 1),
      write(host, sentinelObject, bytes: [0xa3], offset: 0) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(sentinelObject, page: 0)
    else { return XCTFail("sentinel object fixture") }
    let pinned = pinForDevice(host, mapped.object, mapped.page..<mapped.page + 1, sentinel: sentinel)
    XCTAssertEqual(pinned.admission, .pinned)
    XCTAssertEqual(pager.upgrades, 1)
    guard let leaseFrame = pinned.frames.first,
      case .lease(let physical) = leaseFrame.location
    else { return XCTFail("admitted file backing has no lease frame") }
    XCTAssertEqual(physical, leaf.physical)
    XCTAssertEqual(host.memory.pointee.objectTranslationFrame(mapped.object, page: mapped.page), leaseFrame)

    XCTAssertTrue(host.memory.pointee.unpinObject(mapped.object, pageRange: mapped.page..<mapped.page + 1))
    XCTAssertTrue(
      KernelMemorySpace<HostLock>.unmapRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize,
        in: map, machine: host.machine()) == true)
    XCTAssertEqual(destroy(host, sentinelObject), true)
  }

  /// File-backed DMA pinning upgrades the shared cache lease because the
  /// device may write. The frame lookup names exactly the lease physical
  /// address the process translation published; releasing the DMA pin does
  /// not release the backing lease early, while destroying the mapping-owned
  /// object does.
  func testSharedFilePinUpgradeLeaseFrameAndReleaseLayering() {
    let base: UInt64 = 0x800_00c0_0000
    let bytes = [UInt8](repeating: 0x42, count: Int(Host.pageSize))
    let pager = TestFilePager(object: 91, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let map = client.process.pointee.initialMap,
      let backing = pager.backing(object: 91)
    else { return XCTFail("file mapping fixture") }
    XCTAssertTrue(host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: map) == true)
    let readWrite = MemoryCallConstants.protectionRead | MemoryCallConstants.protectionWrite
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapFile(
      UnsafePointer(host.memory), backing: backing, offset: 0, size: Host.pageSize,
      protection: readWrite, rights: TarwinRights.read | TarwinRights.write,
      at: base, in: map, machine: host.machine())
    XCTAssertEqual(placed ?? nil, base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    guard let mapped = host.memory.pointee.mappedPage(at: base, in: map),
      let leaf = host.translation(client.process, base)
    else { return XCTFail("file backing was not published") }

    guard let sentinelObject = create(host, pages: 1),
      write(host, sentinelObject, bytes: [0x93], offset: 0) == true,
      let sentinel = host.memory.pointee.objectTranslationFrame(sentinelObject, page: 0)
    else { return XCTFail("sentinel object fixture") }
    let pinned = pinWithFrames(host, mapped.object, mapped.page..<mapped.page + 1, sentinel: sentinel)
    XCTAssertTrue(pinned.written)
    XCTAssertEqual(pager.upgrades, 1)
    guard let leaseFrame = pinned.frames.first,
      case .lease(let physical) = leaseFrame.location
    else { return XCTFail("pinned file backing has no lease frame") }
    XCTAssertFalse(leaseFrame.taggable)
    XCTAssertEqual(physical, leaf.physical)
    XCTAssertEqual(host.memory.pointee.objectTranslationFrame(mapped.object, page: mapped.page), leaseFrame)
    guard let batch = translationFrames(host, mapped.object, mapped.page..<mapped.page + 1),
      batch.count == 1, batch[0] == leaseFrame
    else { return XCTFail("range lookup did not reproduce the pinned lease") }

    XCTAssertTrue(host.memory.pointee.unpinObject(mapped.object, pageRange: mapped.page..<mapped.page + 1))
    XCTAssertFalse(host.memory.pointee.unpinObject(mapped.object, pageRange: mapped.page..<mapped.page + 1))
    XCTAssertTrue(pager.unpins.isEmpty, "DMA unpin must not release the backing lease early")
    XCTAssertTrue(
      KernelMemorySpace<HostLock>.unmapRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize,
        in: map, machine: host.machine()) == true)
    XCTAssertEqual(pager.unpins.count, 1)
    XCTAssertEqual(pager.unpins.first?.dirty, true, "a DMA pin is conservatively dirty")
    XCTAssertEqual(pager.writebacks.count, 1)
    XCTAssertEqual(host.releasedFileBackings, [backing])
    XCTAssertEqual(destroy(host, sentinelObject), true)
  }
}
