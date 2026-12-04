import Synchronization
import TarwinGPU
import TarwinObject
import TvGpuGuest
import XCTest

/// The client's granted doorbell. A ring is the notification store, taken by
/// the device model's page as the hosting machine would deliver it; without
/// a kernel grant there is no mapping to store through.
private struct IntegrationDoorbell: ~Copyable, TvGpuDoorbellHook {
  var rings = 0
  var granted = false
  var page: TvGpuDoorbellPage
  init(page: consuming TvGpuDoorbellPage) { self.page = page }
  mutating func ring() {
    guard granted else { return }
    if page.access(
      .store, offset: TvGpuDoorbellPage.edgeOffset, bytes: TvGpuDoorbellPage.edgeBytes) == .edge
    { rings += 1 }
  }
}

private struct IntegrationInterrupt: TvGpuCompletionInterruptHook {
  var raises = 0
  mutating func raise() { raises += 1 }
}

private func integrationObject(
  _ kind: UInt32, source: borrowing KoidSource
) -> UnsafeMutablePointer<ObjectHeader>? {
  guard let header = ObjectHeader(source: source, ownerJob: 0, kind: kind, maximumRights: 0x300)
  else { return nil }
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(to: header)
  return pointer
}

private func releaseIntegrationObject(_ pointer: UnsafeMutablePointer<ObjectHeader>?) {
  guard let pointer else { return }
  XCTAssertEqual(pointer.pointee.release(), .destroy)
  pointer.deinitialize(count: 1)
  pointer.deallocate()
}

private func integrationAccounting(
  entitlements: UInt64,
  executableEntitlements: UInt64,
  _ body: (
    inout ProcessExecution, inout HandleTable, inout JobTree, JobKey, ProcessKey,
    UnsafePointer<ObjectHeader>
  ) -> Void
) {
  let ids = KoidSource()
  let policy = JobLimits(
    processes: 4, threadsPerProcess: 2, handlesPerProcess: 8,
    footprint: 32_768, cpuShare: 50, maxQos: 3, jetsamBand: 3, ioRank: 2,
    entitlements: entitlements, denials: 0, killOnClose: false)
  let root = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 2)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 2)
  let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  threads.initialize(repeating: ThreadSlot())
  var tree = JobTree(jobs: jobs, members: members, root: root, limits: policy)!
  let child = tree.create(
    ObjectHeader(
      source: ids, ownerJob: tree.root.id, kind: TarwinKind.job,
      maximumRights: 0)!, under: tree.root, policy: policy)!
  func processObject(_ job: JobKey) -> UnsafeMutablePointer<ObjectHeader> {
    let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    pointer.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: job.id, kind: TarwinKind.process,
        maximumRights: 0x300)!)
    return pointer
  }
  let process = processObject(child)
  let sibling = processObject(tree.root)
  let clientCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let driverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  var client = ProcessExecution(
    header: process, job: child, tree: tree, slots: threads, cells: clientCells, salt: 1,
    executableEntitlements: executableEntitlements)!
  let siblingKey = tree.attach(sibling.pointee, to: tree.root)!
  var driver = HandleTable(storage: driverCells, salt: 2)!
  body(&client, &driver, &tree, child, siblingKey, UnsafePointer(sibling))
  driver.drain { _ in XCTFail("unexpected final reference") }
  _ = tree.detach(client.member)
  _ = tree.detach(siblingKey)
  for pointer in [process, sibling] {
    XCTAssertEqual(pointer.pointee.release(), .destroy)
    pointer.deinitialize(count: 1)
    pointer.deallocate()
  }
  clientCells.deinitialize()
  clientCells.deallocate()
  driverCells.deinitialize()
  driverCells.deallocate()
  jobs.deinitialize()
  jobs.deallocate()
  members.deinitialize()
  members.deallocate()
  threads.deinitialize()
  threads.deallocate()
}

private func bytes(_ memory: UnsafeMutableRawPointer, _ offset: Int) -> [UInt8] {
  (0..<4).map { memory.advanced(by: offset + $0).load(as: UInt8.self) }
}

final class TvGpuKernelIntegrationTests: XCTestCase {
  /// W4's portable evidence chain in one test: Tarwin charges and composes
  /// the queue memory, doorbell, context, entitlement and presentation
  /// work-interval proofs; the exact paravirtual contract then carries the
  /// same frame deadline through the user-mode rings, software execution,
  /// compositor copy, distinct release and a fault-injected transport
  /// violation. This is not a booted-guest, physical-scanout or deadline
  /// latency measurement result.
  func testKernelValidatedParavirtualPresentationEndToEnd() {
    let render = TarwinEntitlement.kmetal(0)!
    let performance = TarwinEntitlement.kmetal(6)!
    integrationAccounting(
      entitlements: render | performance,
      executableEntitlements: render | performance
    ) { client, driver, tree, _, _, _ in
      guard case .installed(let manage) = driver.install(client.header, rights: 0x200) else {
        return XCTFail("driver could not hold the client's Manage handle")
      }
      guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
        let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64),
        let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64)
      else { return XCTFail("canonical ring geometry rejected") }

      let commandMemoryPointer = UnsafeMutableRawPointer.allocate(
        byteCount: commandBytes, alignment: 64)
      let receiptMemoryPointer = UnsafeMutableRawPointer.allocate(
        byteCount: receiptBytes, alignment: 64)
      let targetMemoryPointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
      let outputMemoryPointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
      let commandScratchPointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
      let receiptScratchPointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
      let deviceScratchPointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
      let completionScratchPointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
      defer {
        commandMemoryPointer.deallocate()
        receiptMemoryPointer.deallocate()
        targetMemoryPointer.deallocate()
        outputMemoryPointer.deallocate()
        commandScratchPointer.deallocate()
        receiptScratchPointer.deallocate()
        deviceScratchPointer.deallocate()
        completionScratchPointer.deallocate()
      }
      targetMemoryPointer.initializeMemory(as: UInt8.self, repeating: 0xa5, count: 64)
      outputMemoryPointer.initializeMemory(as: UInt8.self, repeating: 0xcc, count: 64)
      let commandRing = UnsafeMutableRawBufferPointer(
        start: commandMemoryPointer, count: commandBytes)
      let receiptRing = UnsafeMutableRawBufferPointer(
        start: receiptMemoryPointer, count: receiptBytes)

      let objectIDs = KoidSource()
      let commandMemoryObject = integrationObject(TarwinKind.memory, source: objectIDs)
      let commandBufferObject = integrationObject(TarwinKind.dmaBuffer, source: objectIDs)
      let receiptMemoryObject = integrationObject(TarwinKind.memory, source: objectIDs)
      let receiptBufferObject = integrationObject(TarwinKind.dmaBuffer, source: objectIDs)
      let surfaceMemoryObject = integrationObject(TarwinKind.memory, source: objectIDs)
      let surfaceBufferObject = integrationObject(TarwinKind.dmaBuffer, source: objectIDs)
      let outputMemoryObject = integrationObject(TarwinKind.memory, source: objectIDs)
      let domainObject = integrationObject(TarwinKind.iommuDomain, source: objectIDs)
      defer {
        releaseIntegrationObject(commandMemoryObject)
        releaseIntegrationObject(commandBufferObject)
        releaseIntegrationObject(receiptMemoryObject)
        releaseIntegrationObject(receiptBufferObject)
        releaseIntegrationObject(surfaceMemoryObject)
        releaseIntegrationObject(surfaceBufferObject)
        releaseIntegrationObject(outputMemoryObject)
        releaseIntegrationObject(domainObject)
      }
      guard let commandMemoryObject, let commandBufferObject,
        let receiptMemoryObject, let receiptBufferObject, let surfaceMemoryObject,
        let surfaceBufferObject, let outputMemoryObject, let domainObject
      else { return XCTFail("kernel object allocation failed") }
      XCTAssertNotEqual(commandMemoryObject.pointee.koid, commandBufferObject.pointee.koid)
      XCTAssertNotEqual(commandMemoryObject.pointee.koid, domainObject.pointee.koid)
      XCTAssertNotEqual(receiptMemoryObject.pointee.koid, receiptBufferObject.pointee.koid)
      XCTAssertNotEqual(receiptMemoryObject.pointee.koid, domainObject.pointee.koid)
      XCTAssertNotEqual(surfaceMemoryObject.pointee.koid, surfaceBufferObject.pointee.koid)
      XCTAssertNotEqual(outputMemoryObject.pointee.koid, surfaceMemoryObject.pointee.koid)

      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in
        XCTFail("the live process object was retired while charging")
      }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 4)
      var commandAllocation = GpuAllocation(
        id: 31, bytes: UInt64(commandBytes), backing: .system)!
      var receiptAllocation = GpuAllocation(
        id: 32, bytes: UInt64(receiptBytes), backing: .system)!
      var surfaceAllocation = GpuAllocation(id: 33, bytes: 64, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &commandAllocation, client: client, name: manage, driver: driver.reader,
          nonGpu: 0, tree: tree, retire: noRetire))
      XCTAssertTrue(
        footprint.charge(
          &receiptAllocation, client: client, name: manage, driver: driver.reader,
          nonGpu: 0, tree: tree, retire: noRetire))
      XCTAssertTrue(
        footprint.charge(
          &surfaceAllocation, client: client, name: manage, driver: driver.reader,
          nonGpu: 0, tree: tree, retire: noRetire),
        "surface backing was publishable before its client charge succeeded")
      let contextSlots = UnsafeMutableBufferPointer<GpuContextSlot>.allocate(capacity: 1)
      contextSlots.initialize(repeating: GpuContextSlot())
      defer {
        contextSlots.deinitialize()
        contextSlots.deallocate()
      }
      guard var contextRegistry = GpuContextRegistry(slots: contextSlots),
        let adapter = GpuAdapterFacts(
          adapter: 44, device: 55, slotEpoch: 9,
          supportedOperations: GpuOperationClass.render,
          capabilities: 0, replacing: false),
        let issuedContext = contextRegistry.create(
          client: client, tree: tree, adapter: adapter,
          operations: GpuOperationClass.render),
        let contextProof = contextRegistry.proof(
          for: issuedContext.context, client: client, tree: tree,
          device: 55, slotEpoch: 9, requiredOperations: GpuOperationClass.render)
      else { return XCTFail("live render context creation or resolution failed") }
      guard commandAllocation.chargedProcess == client.member,
        receiptAllocation.chargedProcess == client.member,
        surfaceAllocation.chargedProcess == client.member,
        let commandFacts = GpuSystemMemoryMappingFacts(
          mapping: 71, buffer: commandBufferObject.pointee.koid,
          memory: commandMemoryObject.pointee.koid, domain: domainObject.pointee.koid,
          device: 55, offset: 0, bytes: UInt64(commandBytes),
          ioAddress: 0x80_0000, access: .both),
        let receiptFacts = GpuSystemMemoryMappingFacts(
          mapping: 72, buffer: receiptBufferObject.pointee.koid,
          memory: receiptMemoryObject.pointee.koid, domain: domainObject.pointee.koid,
          device: 55, offset: 0, bytes: UInt64(receiptBytes),
          ioAddress: 0x90_0000, access: .both),
        let surfaceFacts = GpuSystemMemoryMappingFacts(
          mapping: 73, buffer: surfaceBufferObject.pointee.koid,
          memory: surfaceMemoryObject.pointee.koid, domain: domainObject.pointee.koid,
          device: 55, offset: 0, bytes: 64,
          ioAddress: 0xa0_0000, access: .both)
      else { return XCTFail("charged queue inputs or context rejected") }

      let doorbellOffsets = [UInt64(4096)]
      doorbellOffsets.withUnsafeBufferPointer { offsets in
        guard let designated = DoorbellPageSet(
          storage: offsets, apertureBytes: 8192, pageBytes: 4096)
        else { return XCTFail("designated doorbell page rejected") }
        let doorbell = DoorbellGrant(process: client.member.id, page: 4096, slotEpoch: 9)
        guard let submission = GpuUserQueue.validateSystemSubmission(
          geometry: geometry, allocation: commandAllocation,
          memory: UnsafePointer(commandMemoryObject), memoryBytes: UInt64(commandBytes),
          buffer: UnsafePointer(commandBufferObject), domain: UnsafePointer(domainObject),
          facts: commandFacts, queueOffset: 0, process: client.member,
          context: contextProof.context, device: 55, doorbell: doorbell,
          designated: designated, liveEpoch: 9),
          let completion = GpuUserQueue.validateSystemCompletion(
            geometry: geometry, allocation: receiptAllocation,
            memory: UnsafePointer(receiptMemoryObject), memoryBytes: UInt64(receiptBytes),
            buffer: UnsafePointer(receiptBufferObject), domain: UnsafePointer(domainObject),
            facts: receiptFacts, queueOffset: 0, process: client.member,
            context: contextProof.context, device: 55, liveEpoch: 9),
          GpuUserQueue.validatePair(
            submission: submission, completion: completion,
            context: contextProof, operations: GpuOperationClass.render,
            client: client, tree: tree) != nil
        else { return XCTFail("Tarwin rejected the exact queue composition") }
        guard let surfaceMemoryProof = surfaceAllocation.validateSystemBinding(
          memory: UnsafePointer(surfaceMemoryObject), memoryBytes: 64,
          buffer: UnsafePointer(surfaceBufferObject), domain: UnsafePointer(domainObject),
          facts: surfaceFacts)
        else { return XCTFail("charged surface backing did not compose for the device") }
        XCTAssertEqual(surfaceMemoryProof.device, 55)
        XCTAssertEqual(surfaceMemoryProof.access, .both)

        guard let capabilities = TvGpuParavirtualCapabilities(
          device: 55, slotEpoch: 9,
          features: TvGpuParavirtualFeature.requiredProfile1
            | TvGpuParavirtualFeature.contextCounters,
          maximumCommandCapacity: 64, maximumReceiptCapacity: 64),
          let negotiation = TvGpuQueueNegotiation.negotiate(
            capabilities: capabilities, client: client.member.id,
            context: contextProof.context, profileVersion: 1,
            requestedFeatures: TvGpuParavirtualFeature.contextCounters,
            commandCapacity: 64, receiptCapacity: 64),
          let deviceEndpoint = TvGpuDeviceEndpoint.initialize(
            commandMemory: commandRing, receiptMemory: receiptRing,
            negotiation: negotiation),
          let guestEndpoint = TvGpuGuestEndpoint(
            openingCommandMemory: commandRing, receiptMemory: receiptRing,
            negotiation: negotiation),
          let grant = MosaicGrant(
            client: client.member.id, context: contextProof.context, compositor: 9,
            epoch: 9, surface: 19, width: 4, height: 4, chargedBytes: 64),
          let target = TvGpuSoftwareImage(
            bytes: UnsafeMutableRawBufferPointer(start: targetMemoryPointer, count: 64),
            width: 4, height: 4),
          let output = TvGpuSoftwareImage(
            bytes: UnsafeMutableRawBufferPointer(start: outputMemoryPointer, count: 64),
            width: 4, height: 4),
          let outputMode = TvGpuOutputMode(identity: 31, width: 4, height: 4),
          let surface = TvGpuSoftwareSurface(grant: grant, target: target),
          let laneIdentity = TvGpuLaneIdentity(adapter: contextProof.adapter, queue: 41)
        else { return XCTFail("paravirtual negotiation or endpoint initialization failed") }

        let commandScratch = UnsafeMutableRawBufferPointer(
          start: commandScratchPointer, count: 64)
        let receiptScratch = UnsafeMutableRawBufferPointer(
          start: receiptScratchPointer, count: 64)
        let deviceScratch = UnsafeMutableRawBufferPointer(
          start: deviceScratchPointer, count: 64)
        let completionScratch = UnsafeMutableRawBufferPointer(
          start: completionScratchPointer, count: 64)
        guard var channel = TvGpuPresentationChannel(
          grant: grant, endpoint: guestEndpoint,
          commandScratch: commandScratch, receiptScratch: receiptScratch),
          var deviceLane = TvGpuSoftwareDeviceLane(
            surface: surface, endpoint: deviceEndpoint, identity: laneIdentity,
            commandScratch: deviceScratch, completionScratch: completionScratch)
        else { return XCTFail("presentation lane composition failed") }
        let outputSlotPointer = UnsafeMutablePointer<TvGpuOutputBackbuffer>.allocate(capacity: 1)
        outputSlotPointer.initialize(to: TvGpuOutputBackbuffer())
        defer {
          outputSlotPointer.deinitialize(count: 1)
          outputSlotPointer.deallocate()
        }
        let outputSlots = UnsafeMutableBufferPointer(start: outputSlotPointer, count: 1)
        guard var outputManager = TvGpuOutput(
          compositor: 9, mode: outputMode, generation: 21, storage: outputSlots)
        else { return XCTFail("compositor output generation rejected") }
        let outputBacking = outputMemoryObject.pointee.koid
        XCTAssertTrue(outputManager.register(slot: 0, backing: outputBacking))
        guard let acquisition = outputManager.acquire(slot: 0, backing: outputBacking)
        else { return XCTFail("unscanned compositor backbuffer was not acquired") }

        let intervalMemberPointer = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
        intervalMemberPointer.initialize(to: 0)
        defer {
          intervalMemberPointer.deinitialize(count: 1)
          intervalMemberPointer.deallocate()
        }
        let intervalMembers = UnsafeMutableBufferPointer(start: intervalMemberPointer, count: 1)
        let driverIdentity: UInt64 = 77
        let driverWorker: UInt64 = 78
        guard var workInterval = PresentationQueue(
          queue: 81, presenter: client.member.id, driver: driverIdentity, slotEpoch: 9,
          context: contextProof.context, device: contextProof.device,
          operations: GpuOperationClass.render,
          registry: contextRegistry, client: client, tree: tree,
          referenceCapacity: 1024, members: intervalMembers)
        else { return XCTFail("presentation work-interval composition rejected") }
        XCTAssertTrue(workInterval.addWorker(driverWorker, owner: driverIdentity, epoch: 9))

        // The kernel grants the doorbell page only because the device's
        // enumerated contract says its model faults loads and fetches: the
        // client's own translation cannot make the page store-only, and the
        // same page as ordinary device memory is refused before any mapping.
        guard let doorbellPage = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: 4096)
        else { return XCTFail("negotiated queue has no doorbell page") }
        var doorbellHook = IntegrationDoorbell(page: doorbellPage)
        var mappings = 0
        XCTAssertFalse(
          grantDoorbell(
            designated, doorbell, 9,
            enforcement: .decide(translation: .nativeStageOne, backing: .memoryMapped),
            { _, _, _, _ in mappings += 1; return true }))
        XCTAssertEqual(mappings, 0)
        let trapped = negotiation.features & TvGpuParavirtualFeature.trappedDoorbell != 0
        doorbellHook.granted = grantDoorbell(
          designated, doorbell, 9,
          enforcement: .decide(
            translation: .nativeStageOne,
            backing: .trapped(loadsFault: trapped, fetchesFault: trapped)),
          { process, page, bytes, epoch in
            mappings += 1
            return process == client.member.id && page == 4096 && bytes == 4096 && epoch == 9
          })
        XCTAssertTrue(doorbellHook.granted)
        XCTAssertEqual(mappings, 1)
        XCTAssertEqual(doorbellHook.page.access(.load, offset: 0, bytes: 4), .fault)
        var interruptHook = IntegrationInterrupt()
        guard let frameTicket = workInterval.present(
          by: client.member.id, epoch: 9, now: 1, deadline: 20,
          registry: contextRegistry, client: client, tree: tree)
        else { return XCTFail("trusted presentation interval rejected the frame deadline") }
        XCTAssertEqual(frameTicket.deadline, 20)
        guard let command = channel.present(
          by: client.member.id, epoch: 9, now: 1, deadline: frameTicket.deadline,
          operation: .clear(0xff20_1040), canRead: { _ in false },
          doorbell: &doorbellHook)
        else { return XCTFail("the kernel-validated lane rejected its first frame") }
        XCTAssertEqual(command.deadline, frameTicket.deadline)
        XCTAssertEqual(doorbellHook.rings, 1)
        XCTAssertTrue(doorbellHook.page.takeEdge(), "the device model saw no doorbell edge")
        XCTAssertEqual(deviceLane.pollCommand(now: 1, resolveRead: { _ in nil }), .accepted)
        XCTAssertTrue(
          workInterval.charge(frameTicket, worker: driverWorker, from: 1, to: 4, capacity: 1024),
          "driver worker presentation slice was not charged to its interval")
        XCTAssertEqual(bytes(targetMemoryPointer, 0), [0x40, 0x10, 0x20, 0xff])
        XCTAssertEqual(deviceLane.pollRendered(interrupt: &interruptHook), .published)
        XCTAssertEqual(interruptHook.raises, 1)
        XCTAssertEqual(channel.pollCompletion(), .completed)
        XCTAssertFalse(channel.reusable)

        guard let outstanding = channel.outstanding,
          let sampled = deviceLane.sample(by: 9, command: outstanding)
        else { return XCTFail("completed frame was not compositor-sampleable") }
        deviceLane.holdForCopy()
        let layerPointer = UnsafeMutablePointer<TvGpuSoftwareLayer>.allocate(capacity: 1)
        layerPointer.initialize(to: TvGpuSoftwareLayer(
          grant: sampled.grant, image: sampled.image.readOnly, x: 1, y: 1))
        defer { layerPointer.deallocate() }
        let layers = UnsafeBufferPointer(start: layerPointer, count: 1)
        let admission = TvGpuSoftwareComposition.beginManaged(
          by: 9, output: output, acquisition: acquisition, layers: layers)
        deviceLane.endCopy()
        XCTAssertEqual(admission.0, .admitted)
        guard var frame = admission.1 else { return XCTFail("valid compositor frame rejected") }
        XCTAssertTrue(frame.collect())
        XCTAssertTrue(outputManager.completeCopy(acquisition))
        XCTAssertTrue(outputManager.latch(acquisition))
        XCTAssertTrue(outputManager.inputMapLive)
        XCTAssertEqual(outputManager.scanningBacking, outputBacking)
        XCTAssertTrue(frame.latch(by: 9))
        XCTAssertEqual(bytes(outputMemoryPointer, (2 * 4 + 2) * 4), [0x40, 0x10, 0x20, 0xff])
        XCTAssertEqual(bytes(outputMemoryPointer, 0), [0, 0, 0, 255])
        guard let hit = frame.hit(x: 2, y: 2) else {
          return XCTFail("latched compositor frame did not hit its surface")
        }
        XCTAssertEqual(hit.client, client.member.id)
        XCTAssertEqual(hit.context, contextProof.context)
        XCTAssertEqual(hit.surface, 19)
        XCTAssertEqual(hit.epoch, grant.epoch)
        XCTAssertEqual(hit.x, 1)
        XCTAssertEqual(hit.y, 1)

        let inputSlotPointer = UnsafeMutablePointer<TvGpuInputGrantSlot>.allocate(capacity: 1)
        inputSlotPointer.initialize(to: TvGpuInputGrantSlot())
        defer {
          inputSlotPointer.deinitialize(count: 1)
          inputSlotPointer.deallocate()
        }
        let inputSlots = UnsafeMutableBufferPointer(start: inputSlotPointer, count: 1)
        guard var seatRouter = TvGpuSeatRouter(compositor: 9, storage: inputSlots),
          let inputGrant = seatRouter.publishInputGrant(grant)
        else { return XCTFail("seat router rejected the exact live surface grant") }
        let preFocusPointer = seatRouter.routePointer(hit: hit, inputGrant: inputGrant)
        XCTAssertEqual(preFocusPointer?.target.surface, 19)
        XCTAssertNil(seatRouter.routeKeyboard(inputGrant: inputGrant))
        XCTAssertTrue(seatRouter.setFocus(inputGrant))
        XCTAssertFalse(
          preFocusPointer.map { seatRouter.validatePending($0) } == true,
          "focus acquisition left routing from the prior focus epoch deliverable")
        guard let routedPointer = seatRouter.routePointer(hit: hit, inputGrant: inputGrant)
        else { return XCTFail("live input grant did not route in the current focus epoch") }
        XCTAssertEqual(routedPointer.target.surface, 19)
        XCTAssertEqual(routedPointer.localX, hit.x)
        XCTAssertEqual(routedPointer.localY, hit.y)
        let routedKeyboard = seatRouter.routeKeyboard(inputGrant: inputGrant)
        XCTAssertEqual(routedKeyboard?.target.surface, 19)
        XCTAssertNil(routedKeyboard?.localX)
        XCTAssertTrue(seatRouter.validatePending(routedPointer))
        XCTAssertTrue(routedKeyboard.map { seatRouter.validatePending($0) } == true)

        XCTAssertEqual(
          deviceLane.publishRelease(
            by: 9, epoch: grant.epoch, serial: command.serial,
            interrupt: &interruptHook),
          .published)
        XCTAssertEqual(interruptHook.raises, 2)
        XCTAssertEqual(channel.pollCompletion(), .completed)
        XCTAssertTrue(channel.reusable)
        XCTAssertTrue(
          workInterval.complete(frameTicket, by: driverIdentity, now: 12),
          "driver completion did not finish the exact presentation interval")
        frame.retire()
        XCTAssertTrue(outputManager.releaseScanout())
        seatRouter.invalidateOutput()
        XCTAssertFalse(
          seatRouter.validatePending(routedPointer),
          "output revocation left a copied pointer routing decision deliverable")
        XCTAssertFalse(
          routedKeyboard.map { seatRouter.validatePending($0) } == true,
          "output revocation left a copied keyboard routing decision deliverable")
        XCTAssertTrue(
          outputManager.unregister(slot: 0, backing: outputBacking, referencesDrained: true),
          "drained scanout backing could not leave the compositor pool")

        let performancePermitted = GpuOperationClass.currentlyPermitted(
          GpuOperationClass.performance, client: client, tree: tree)
        XCTAssertTrue(
          performancePermitted,
          "the live kernel entitlement query lost performance authority")
        XCTAssertNil(
          deviceLane.performanceCounters(performanceEntitled: false),
          "lane counters were exposed without the recorded entitlement result")
        guard let counters = deviceLane.performanceCounters(
          performanceEntitled: performancePermitted)
        else { return XCTFail("entitled context could not read its isolated counters") }
        XCTAssertEqual(counters.submissions, 1)
        XCTAssertEqual(counters.completions, 2)
        XCTAssertEqual(counters.faults, 0)

        // Fault injection: regressing the shared producer position after the
        // completed frame is never queue evidence. The next submission rings
        // no doorbell, retires the lane and leaves the exact memory owners to
        // drain instead of retrying corrupted transport state forever.
        let producerPosition = commandMemoryPointer.assumingMemoryBound(to: Atomic<UInt64>.self)
        producerPosition.pointee.store(0, ordering: .releasing)
        let ringsBeforeFault = doorbellHook.rings
        XCTAssertNil(
          channel.present(
            by: client.member.id, epoch: 9, now: 2, deadline: 30,
            operation: .clear(0xff00_0000), canRead: { _ in false },
            doorbell: &doorbellHook),
          "corrupted ring positions became a submission")
        XCTAssertTrue(channel.isRetired)
        XCTAssertEqual(doorbellHook.rings, ringsBeforeFault)

        let commandAllocationID = commandAllocation.id
        let receiptAllocationID = receiptAllocation.id
        let surfaceAllocationID = surfaceAllocation.id
        XCTAssertTrue(
          footprint.release(
            &commandAllocation, nonGpu: 0, tree: tree,
            isRetired: { $0 == commandAllocationID }),
          "charged command-ring memory retired before its references drained")
        XCTAssertTrue(
          footprint.release(
            &receiptAllocation, nonGpu: 0, tree: tree,
            isRetired: { $0 == receiptAllocationID }),
          "charged receipt-ring memory retired before its references drained")
        XCTAssertTrue(
          footprint.release(
            &surfaceAllocation, nonGpu: 0, tree: tree,
            isRetired: { $0 == surfaceAllocationID }),
          "charged surface backing retired before its references drained")
        XCTAssertTrue(
          contextRegistry.remove(contextProof.context, referencesDrained: { true }),
          "the live context generation survived positive drain evidence")
      }
    }
  }
}
