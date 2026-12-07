import TarwinGPU
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func twoGpuClients(
  entitlements: UInt64,
  executableEntitlements: UInt64,
  _ body: (
    inout ProcessExecution, inout ProcessExecution, inout HandleTable, inout JobTree,
    JobKey, JobKey
  ) -> Void
) {
  let ids = KoidSource()
  let policy = JobLimits(
    processes: 4, threadsPerProcess: 2, handlesPerProcess: 8,
    footprint: 1 << 30, cpuShare: 50, maxQos: 3, jetsamBand: 3, ioRank: 2,
    entitlements: entitlements, denials: 0, killOnClose: false)
  let root = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 3)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 2)
  let slotsA = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  let slotsB = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  let cellsA = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let cellsB = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let driverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  slotsA.initialize(repeating: ThreadSlot())
  slotsB.initialize(repeating: ThreadSlot())
  var tree = JobTree(jobs: jobs, members: members, root: root, limits: policy)!
  let jobA = tree.create(
    ObjectHeader(source: ids, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0)!,
    under: tree.root, policy: policy)!
  let jobB = tree.create(
    ObjectHeader(source: ids, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0)!,
    under: tree.root, policy: policy)!
  func processObject(_ job: JobKey) -> UnsafeMutablePointer<ObjectHeader> {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: job.id, kind: TarwinKind.process,
        maximumRights: 0x300)!)
    return header
  }
  let headerA = processObject(jobA)
  let headerB = processObject(jobB)
  var clientA = ProcessExecution(
    header: UnsafePointer(headerA), job: jobA, tree: tree, slots: slotsA, cells: cellsA,
    salt: 3, executableEntitlements: executableEntitlements)!
  var clientB = ProcessExecution(
    header: UnsafePointer(headerB), job: jobB, tree: tree, slots: slotsB, cells: cellsB,
    salt: 4, executableEntitlements: executableEntitlements)!
  var driver = HandleTable(storage: driverCells, salt: 5)!
  body(&clientA, &clientB, &driver, &tree, jobA, jobB)
  driver.drain { _ in XCTFail("unexpected final reference") }
  _ = tree.detach(clientA.member)
  _ = tree.detach(clientB.member)
  for header in [headerA, headerB] {
    XCTAssertEqual(header.pointee.release(), .destroy)
    header.deinitialize(count: 1)
    header.deallocate()
  }
  cellsA.deinitialize()
  cellsA.deallocate()
  cellsB.deinitialize()
  cellsB.deallocate()
  driverCells.deinitialize()
  driverCells.deallocate()
  slotsA.deinitialize()
  slotsA.deallocate()
  slotsB.deinitialize()
  slotsB.deallocate()
  jobs.deinitialize()
  jobs.deallocate()
  members.deinitialize()
  members.deallocate()
}

final class GpuShareTests: XCTestCase {
  private func kmetalBit(_ index: UInt32) -> UInt64 {
    guard let bit = TarwinEntitlement.kmetal(index) else { fatalError("bad entitlement") }
    return bit
  }

  func testCrossProcessExportImportSharesOneChargeAndNarrowsRights() {
    let render = kmetalBit(0)
    twoGpuClients(entitlements: render, executableEntitlements: render) {
      source, recipient, driver, tree, _, _ in
      guard case .installed(let manage) = driver.install(source.header, rights: 0x200) else {
        return XCTFail("process handle rejected")
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: source.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 90, bytes: 8192, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: source, name: manage, driver: driver.reader,
          nonGpu: source.member.fixedFootprint, tree: tree, retire: retire))
      var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 2)
      var resourceStorage = [GpuResourceSlot](repeating: GpuResourceSlot(), count: 2)
      var exportStorage = [GpuResourceExportSlot](repeating: GpuResourceExportSlot(), count: 2)
      var importStorage = [GpuResourceImportSlot](repeating: GpuResourceImportSlot(), count: 2)
      contextStorage.withUnsafeMutableBufferPointer { contextSlots in
        resourceStorage.withUnsafeMutableBufferPointer { resourceSlots in
          exportStorage.withUnsafeMutableBufferPointer { exportSlots in
            importStorage.withUnsafeMutableBufferPointer { importSlots in
              guard var contexts = GpuContextRegistry(slots: contextSlots),
                let adapter = GpuAdapterFacts(
                  adapter: 44, device: 55, slotEpoch: 77,
                  supportedOperations: GpuOperationClass.render, capabilities: 0,
                  replacing: false),
                let sourceContext = contexts.create(
                  client: source, tree: tree, adapter: adapter,
                  operations: GpuOperationClass.render),
                let recipientContext = contexts.create(
                  client: recipient, tree: tree, adapter: adapter,
                  operations: GpuOperationClass.render),
                var resources = GpuResourceRegistry(slots: resourceSlots),
                var shares = GpuShareRegistry(exportSlots: exportSlots, importSlots: importSlots)
              else { return XCTFail("valid sharing setup rejected") }

              guard let unshared = resources.createBuffer(
                context: sourceContext, allocation: allocation, offset: 0, bytes: 4096,
                usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
                client: source, tree: tree),
                let object = resources.createBuffer(
                  context: sourceContext, allocation: allocation, offset: 1024, bytes: 4096,
                  usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing,
                  operations: GpuOperationClass.render, client: source, tree: tree)
              else { return XCTFail("valid source resources rejected") }

              XCTAssertNil(
                shares.export(unshared, allocation: allocation, usage: GpuResourceUsage.rendering),
                "a resource without sharing usage exported")
              XCTAssertNil(
                shares.export(
                  object, allocation: allocation,
                  usage: GpuResourceUsage.rendering | GpuResourceUsage.scanout),
                "export expanded beyond the object's admitted usage")
              guard let exported = shares.export(
                object, allocation: allocation, usage: GpuResourceUsage.rendering)
              else { return XCTFail("valid export rejected") }
              XCTAssertEqual(shares.exportCount, 1)

              XCTAssertNil(
                shares.importShared(
                  exported, context: recipientContext, allocation: allocation,
                  usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree),
                "import expanded beyond the exported usage")
              XCTAssertNil(
                shares.importShared(
                  exported, context: recipientContext, allocation: allocation,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.compute,
                  client: recipient, tree: tree),
                "import acquired an operation class the source object never had")
              guard let alias = shares.importShared(
                exported, context: recipientContext, allocation: allocation,
                usage: GpuResourceUsage.rendering,
                operations: GpuOperationClass.render,
                client: recipient, tree: tree)
              else { return XCTFail("valid cross-process import rejected") }

              XCTAssertEqual(shares.importCount, 1)
              XCTAssertEqual(alias.process, recipient.member)
              XCTAssertEqual(alias.context, recipientContext.context)
              XCTAssertEqual(alias.allocation, object.allocation)
              XCTAssertEqual(alias.memoryObject, 0)
              XCTAssertEqual(alias.offset, 1024)
              XCTAssertEqual(alias.bytes, 4096)
              XCTAssertEqual(alias.usage, GpuResourceUsage.rendering)
              XCTAssertEqual(footprint.used, 8192, "import charged the allocation a second time")
              XCTAssertNil(
                shares.proof(
                  forImport: exported, context: recipientContext,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree),
                "an export ticket type-confused as an admitted alias")
              XCTAssertNotNil(
                shares.proof(
                  forImport: alias.resource, context: recipientContext,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree))

              // Closing the export prevents new imports but cannot revoke or
              // revalidate an alias already admitted to the recipient.
              XCTAssertTrue(shares.removeExport(exported))
              XCTAssertNil(
                shares.importShared(
                  exported, context: recipientContext, allocation: allocation,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree),
                "a closed export produced another import")
              XCTAssertNotNil(
                shares.proof(
                  forImport: alias.resource, context: recipientContext,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree),
                "closing the export revoked a live imported alias")

              var invalidRemovalPolls = 0
              let malformedRemoval = shares.removeImport(0) {
                invalidRemovalPolls += 1
                return true
              }
              let exportTagRemoval = shares.removeImport(exported) {
                invalidRemovalPolls += 1
                return true
              }
              XCTAssertEqual(
                [invalidRemovalPolls, malformedRemoval ? 1 : 0, exportTagRemoval ? 1 : 0],
                [0, 0, 0],
                "drain evidence was polled for a malformed or wrong-tag alias ticket")
              XCTAssertFalse(shares.removeImport(alias.resource, referencesDrained: { false }))
              XCTAssertTrue(shares.removeImport(alias.resource, referencesDrained: { true }))
              XCTAssertNil(
                shares.proof(
                  forImport: alias.resource, context: recipientContext,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree),
                "a removed alias remained usable")
              XCTAssertEqual(shares.importCount, 0)

              // A slot reuse receives a new generation; the closed ticket cannot
              // be replayed against it. The allocation charge remains single.
              guard let replacement = shares.export(
                object, allocation: allocation,
                usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing)
              else { return XCTFail("export generation reuse rejected") }
              XCTAssertEqual(replacement & 0xfff, exported & 0xfff)
              XCTAssertNotEqual(replacement, exported)
              XCTAssertNil(
                shares.importShared(
                  exported, context: recipientContext, allocation: allocation,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree),
                "a stale export ticket resolved against the replacement generation")
              guard let reexportable = shares.importShared(
                replacement, context: recipientContext, allocation: allocation,
                usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing,
                operations: GpuOperationClass.render,
                client: recipient, tree: tree)
              else { return XCTFail("sharing-preserving import rejected") }
              XCTAssertNil(
                shares.export(
                  reexportable, allocation: allocation,
                  usage: GpuResourceUsage.rendering | GpuResourceUsage.scanout),
                "re-export expanded imported rights")
              guard let narrowedReexport = shares.export(
                reexportable, allocation: allocation, usage: GpuResourceUsage.rendering)
              else { return XCTFail("rights-narrowing re-export rejected") }
              XCTAssertTrue(shares.removeImport(reexportable.resource, referencesDrained: { true }))
              XCTAssertTrue(shares.removeExport(narrowedReexport))
              XCTAssertTrue(shares.removeExport(replacement))
              XCTAssertEqual(shares.exportCount, 0)
              XCTAssertEqual(shares.importCount, 0)
              XCTAssertTrue(
                footprint.release(
                  &allocation, nonGpu: source.member.fixedFootprint, tree: tree,
                  isRetired: { $0 == 90 }),
                "single owner charge did not retire after aliases drained")
            }
          }
        }
      }
    }
  }

  func testImportedAliasRechecksLiveRecipientEntitlementsAndBacking() {
    let render = kmetalBit(0)
    twoGpuClients(entitlements: render, executableEntitlements: render) {
      source, recipient, driver, tree, _, recipientJob in
      guard case .installed(let manage) = driver.install(source.header, rights: 0x200) else {
        return XCTFail("process handle rejected")
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: source.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 91, bytes: 4096, backing: .system)!
      var other = GpuAllocation(id: 92, bytes: 4096, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: source, name: manage, driver: driver.reader,
          nonGpu: source.member.fixedFootprint, tree: tree, retire: retire))
      XCTAssertTrue(
        footprint.charge(
          &other, client: source, name: manage, driver: driver.reader,
          nonGpu: source.member.fixedFootprint, tree: tree, retire: retire))
      var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 2)
      var resourceStorage = [GpuResourceSlot](repeating: GpuResourceSlot(), count: 1)
      var exportStorage = [GpuResourceExportSlot](repeating: GpuResourceExportSlot(), count: 1)
      var importStorage = [GpuResourceImportSlot](repeating: GpuResourceImportSlot(), count: 1)
      contextStorage.withUnsafeMutableBufferPointer { contextSlots in
        resourceStorage.withUnsafeMutableBufferPointer { resourceSlots in
          exportStorage.withUnsafeMutableBufferPointer { exportSlots in
            importStorage.withUnsafeMutableBufferPointer { importSlots in
              guard var contexts = GpuContextRegistry(slots: contextSlots),
                let adapter = GpuAdapterFacts(
                  adapter: 44, device: 55, slotEpoch: 77,
                  supportedOperations: GpuOperationClass.render, capabilities: 0,
                  replacing: false),
                let sourceContext = contexts.create(
                  client: source, tree: tree, adapter: adapter,
                  operations: GpuOperationClass.render),
                let recipientContext = contexts.create(
                  client: recipient, tree: tree, adapter: adapter,
                  operations: GpuOperationClass.render),
                var resources = GpuResourceRegistry(slots: resourceSlots),
                var shares = GpuShareRegistry(exportSlots: exportSlots, importSlots: importSlots),
                let object = resources.createBuffer(
                  context: sourceContext, allocation: allocation, offset: 0, bytes: 4096,
                  usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing,
                  operations: GpuOperationClass.render, client: source, tree: tree),
                let exported = shares.export(
                  object, allocation: allocation,
                  usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing)
              else { return XCTFail("valid entitlement setup rejected") }

              XCTAssertNil(
                shares.importShared(
                  exported, context: recipientContext, allocation: other,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree),
                "same-shape backing substitution imported")
              let uncharged = GpuAllocation(id: 93, bytes: 4096, backing: .system)!
              XCTAssertNil(
                shares.importShared(
                  exported, context: recipientContext, allocation: uncharged,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree),
                "uncharged backing imported")
              guard let alias = shares.importShared(
                exported, context: recipientContext, allocation: allocation,
                usage: GpuResourceUsage.rendering,
                operations: GpuOperationClass.render,
                client: recipient, tree: tree)
              else { return XCTFail("valid import rejected") }

              guard var narrowed = tree.policy(recipientJob) else {
                return XCTFail("recipient job policy missing")
              }
              narrowed.entitlements = 0
              XCTAssertTrue(tree.tighten(recipientJob, to: narrowed))
              XCTAssertNil(
                shares.proof(
                  forImport: alias.resource, context: recipientContext,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree),
                "recipient kept using an alias after its job ceiling lost render")
              XCTAssertTrue(shares.removeImport(alias.resource, referencesDrained: { true }))
              XCTAssertTrue(shares.removeExport(exported))
              XCTAssertTrue(
                footprint.release(&allocation, nonGpu: source.member.fixedFootprint, tree: tree, isRetired: { $0 == 91 }))
              XCTAssertTrue(
                footprint.release(&other, nonGpu: source.member.fixedFootprint, tree: tree, isRetired: { $0 == 92 }))
            }
          }
        }
      }
    }
  }
}

/// Export/import resolution is on object sharing and command-validation
/// paths. Direct-index generation tickets and intrusive free lists must keep
/// import/use/remove cycles independent of retired alias history.
final class GpuShareScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func kmetalBit(_ index: UInt32) -> UInt64 {
    guard let bit = TarwinEntitlement.kmetal(index) else { fatalError("bad entitlement") }
    return bit
  }

  func testImportProofRemoveCostDoesNotGrowWithHistory() {
    let render = kmetalBit(0)
    twoGpuClients(entitlements: render, executableEntitlements: render) {
      source, recipient, driver, tree, _, _ in
      guard case .installed(let manage) = driver.install(source.header, rights: 0x200) else {
        XCTFail("process handle rejected")
        return
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: source.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 94, bytes: 4096, backing: .system)!
      guard footprint.charge(
        &allocation, client: source, name: manage, driver: driver.reader,
        nonGpu: source.member.fixedFootprint, tree: tree, retire: retire)
      else {
        XCTFail("allocation charge rejected")
        return
      }
      var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 2)
      var resourceStorage = [GpuResourceSlot](repeating: GpuResourceSlot(), count: 1)
      var exportStorage = [GpuResourceExportSlot](repeating: GpuResourceExportSlot(), count: 1)
      var importStorage = [GpuResourceImportSlot](repeating: GpuResourceImportSlot(), count: 1024)
      contextStorage.withUnsafeMutableBufferPointer { contextSlots in
        resourceStorage.withUnsafeMutableBufferPointer { resourceSlots in
          exportStorage.withUnsafeMutableBufferPointer { exportSlots in
            importStorage.withUnsafeMutableBufferPointer { importSlots in
              guard var contexts = GpuContextRegistry(slots: contextSlots),
                let adapter = GpuAdapterFacts(
                  adapter: 44, device: 55, slotEpoch: 77,
                  supportedOperations: GpuOperationClass.render, capabilities: 0,
                  replacing: false),
                let sourceContext = contexts.create(
                  client: source, tree: tree, adapter: adapter,
                  operations: GpuOperationClass.render),
                let recipientContext = contexts.create(
                  client: recipient, tree: tree, adapter: adapter,
                  operations: GpuOperationClass.render),
                var resources = GpuResourceRegistry(slots: resourceSlots),
                var shares = GpuShareRegistry(exportSlots: exportSlots, importSlots: importSlots),
                let object = resources.createBuffer(
                  context: sourceContext, allocation: allocation, offset: 0, bytes: 4096,
                  usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing,
                  operations: GpuOperationClass.render, client: source, tree: tree),
                let exported = shares.export(
                  object, allocation: allocation,
                  usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing)
              else {
                XCTFail("valid sharing benchmark setup rejected")
                return
              }
              let iterations = 5000
              let batch = 500
              var times: [UInt64] = []
              var failures = 0
              var start = Self.nanoseconds()
              for iteration in 0..<iterations {
                guard let alias = shares.importShared(
                  exported, context: recipientContext, allocation: allocation,
                  usage: GpuResourceUsage.rendering,
                  operations: GpuOperationClass.render,
                  client: recipient, tree: tree),
                  shares.proof(
                    forImport: alias.resource, context: recipientContext,
                    usage: GpuResourceUsage.rendering,
                    operations: GpuOperationClass.render,
                    client: recipient, tree: tree) != nil,
                  shares.removeImport(alias.resource, referencesDrained: { true })
                else {
                  failures &+= 1
                  continue
                }
                if (iteration + 1) % batch == 0 {
                  let end = Self.nanoseconds()
                  times.append(end - start)
                  start = end
                }
              }
              XCTAssertEqual(failures, 0)
              XCTAssertEqual(shares.importCount, 0)
              XCTAssertEqual(times.count, iterations / batch)
              let half = times.count / 2
              guard let first = times[1..<half].min(), let second = times[half...].min() else {
                return
              }
              print("gpu share import+proof+remove: \(Double(second) / Double(batch)) ns per operation")
              print("gpu share batch times (ns per \(batch)): \(times)")
              XCTAssertLessThanOrEqual(
                second, first * 3,
                "share minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations")
              XCTAssertLessThan(Double(second) / Double(batch), 200_000)
              XCTAssertTrue(shares.removeExport(exported))
              XCTAssertTrue(
                footprint.release(&allocation, nonGpu: source.member.fixedFootprint, tree: tree, isRetired: { $0 == 94 }))
            }
          }
        }
      }
    }
  }
}
