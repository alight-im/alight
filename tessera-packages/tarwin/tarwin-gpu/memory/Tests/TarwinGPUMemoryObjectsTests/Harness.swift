import TarwinGPU
import TarwinGPUMemoryObjects
import TarwinMM
import TarwinObject
import XCTest

let testPageBytes = 4096

/// A memory composition whose frame map can include physical device-memory
/// pages. The bitmap models the platform's physical-memory description; the
/// aperture base used by the tests is an ordinary frame index times the page
/// size, exactly as the memory manager expects.
final class GpuMemoryObjectsHarness {
  let objectPages: Int
  let bytes: UnsafeMutableRawBufferPointer
  let composition = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)
  private var nextHeader = 0

  init(objects: Int, frames: Int, objectPages: Int = 4, physicalPages: ClosedRange<Int>? = nil) {
    self.objectPages = objectPages
    let records = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: objects)
    let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(
      capacity: objects * objectPages)
    let slots = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: frames)
    bytes = .allocate(byteCount: frames * testPageBytes, alignment: testPageBytes)
    let index = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: MemoryObjectSpaceIndex())
    let bitmapWords = (frames + 63) / 64
    let physical = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: bitmapWords)
    physical.initialize(repeating: 0)
    if let physicalPages {
      for page in physicalPages {
        physical[page / 64] |= UInt64(1) << UInt64(page % 64)
      }
    }
    let space = MemoryObjectSpace(
      objects: records, entries: entries, pages: slots, bytes: bytes, index: index,
      pageCapacity: objectPages, pageSize: testPageBytes,
      physicalMemory: UnsafeBufferPointer(physical))!
    composition.initialize(
      to: MemoryComposition(
        objects: space,
        bindings: UnsafeMutableBufferPointer<MemoryComposition.Binding>.allocate(capacity: objects),
        internalObjects: UnsafeMutableBufferPointer<MemoryComposition.InternalObject>.allocate(
          capacity: 4)))
  }

  var memory: MemoryComposition {
    _read { yield composition.pointee }
    _modify { yield &composition.pointee }
  }

  func header(_ kind: UInt32, maximumRights: UInt64 = 0x300) -> UnsafeMutablePointer<ObjectHeader> {
    nextHeader += 1
    let ids = KoidSource()
    let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    for _ in 1..<nextHeader { _ = ids.issue() }
    pointer.initialize(
      to: ObjectHeader(source: ids, ownerJob: 0, kind: kind, maximumRights: maximumRights)!)
    return pointer
  }

  func releaseHeader(_ header: UnsafeMutablePointer<ObjectHeader>) {
    XCTAssertEqual(header.pointee.release(), .destroy)
    header.deinitialize(count: 1)
    header.deallocate()
  }

  /// Create and publish an anonymous Memory object exactly as the memory
  /// call composition does before a driver can use it for DMA.
  func anonymous(pages: Int) -> (object: MemoryObjectHandle, header: UnsafeMutablePointer<ObjectHeader>) {
    let object = memory.objects.create(kind: .anonymous, pages: pages)!
    let header = header(TarwinKind.memory)
    XCTAssertTrue(memory.bind(koid: header.pointee.koid, object: object, options: 0))
    return (object, header)
  }

  /// Publish a physical object created by `GpuDeviceMemoryObjects`.
  func publish(_ object: MemoryObjectHandle) -> UnsafeMutablePointer<ObjectHeader> {
    let header = header(TarwinKind.memory)
    XCTAssertTrue(memory.bind(koid: header.pointee.koid, object: object, options: 0))
    return header
  }
}

/// Test allocator for the transactional device-memory composition. It uses
/// the harness' deterministic koid sequence and records every unpublished
/// header consumed by rollback.
final class TestDeviceMemoryObjectAllocator: GpuDeviceMemoryObjectAllocator {
  let harness: GpuMemoryObjectsHarness
  var failNextMint = false
  private(set) var discarded = 0

  init(harness: GpuMemoryObjectsHarness) {
    self.harness = harness
  }

  func mintMemory(maximumRights: UInt64) -> UnsafePointer<ObjectHeader>? {
    if failNextMint {
      failNextMint = false
      return nil
    }
    return UnsafePointer(harness.header(TarwinKind.memory, maximumRights: maximumRights))
  }

  func discardMintedMemory(_ memory: UnsafePointer<ObjectHeader>) {
    discarded += 1
    harness.releaseHeader(UnsafeMutablePointer(mutating: memory)!)
  }
}

/// The process/job/handle accounting needed to put a GpuAllocation into its
/// charged state. This is the same object-layer discipline as the GPU tests:
/// the client handle installed in the driver table only names the client and
/// carries no Manage or Inspect authority.
func gpuMemoryAccounting(
  footprint: UInt64 = 1 << 30,
  entitlements: UInt64 = 0,
  _ body: (inout ProcessExecution, inout HandleTable, inout JobTree) -> Void
) {
  let ids = KoidSource()
  let policy = JobLimits(
    processes: 4, threadsPerProcess: 2, handlesPerProcess: 8,
    footprint: footprint, cpuShare: 50, maxQos: 3, jetsamBand: 3, ioRank: 2,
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
    ObjectHeader(source: ids, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0)!,
    under: tree.root, policy: policy)!
  let processHeader = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  processHeader.initialize(
    to: ObjectHeader(
      source: ids, ownerJob: child.id, kind: TarwinKind.process, maximumRights: 0x300)!)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let driverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  var client = ProcessExecution(
    header: processHeader, job: child, tree: tree, slots: threads, cells: cells, salt: 1,
    executableEntitlements: entitlements)!
  var driver = HandleTable(storage: driverCells, salt: 2)!
  body(&client, &driver, &tree)
  driver.drain { _ in XCTFail("unexpected final reference") }
  _ = tree.detach(client.member)
  XCTAssertEqual(processHeader.pointee.release(), .destroy)
  processHeader.deinitialize(count: 1)
  processHeader.deallocate()
  cells.deinitialize()
  cells.deallocate()
  driverCells.deinitialize()
  driverCells.deallocate()
  jobs.deinitialize()
  jobs.deallocate()
  members.deinitialize()
  members.deallocate()
  threads.deinitialize()
  threads.deallocate()
}

