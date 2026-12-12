import TarwinDevice
import TarwinGPU
import TarwinGPUMemory
import TarwinMM
import TarwinObject
import XCTest

let sharedGroup: UInt64 = 9
let sharedBase = UInt64(1) << 42

/// An IOMMU that records what it was asked and can refuse or stall.
struct TestIommu: GpuSharedVirtualHardware {
  var group = sharedGroup
  var attached: [UInt32: UInt64] = [:]
  var steps: [SvaStep] = []
  var invalidated: [(base: UInt64, size: UInt64)] = []
  var refuseAttach = false
  var refuseInvalidate = false
  var stall: SvaStep? = nil

  mutating func attach(group: UInt64, pasid: UInt32, process: UInt64) -> Bool {
    guard !refuseAttach, group == self.group else { return false }
    attached[pasid] = process
    return true
  }

  mutating func retire(_ step: SvaStep, group: UInt64, pasid: UInt32) -> SvaCompletion {
    steps.append(step)
    if stall == step { return .uncertain }
    if step == .detaching { attached[pasid] = nil }
    return .complete
  }

  mutating func invalidateRange(group: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool {
    guard !refuseInvalidate, group == self.group, attached[pasid] != nil, size != 0 else { return false }
    invalidated.append((base: base, size: size))
    return true
  }
}

/// One client process with a charged GPU allocation of two pages, its
/// address space over a memory composition, and a device domain.
final class SharedHost {
  let memory: Harness
  let user = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
  let table = UnsafeMutablePointer<SharedVirtualAddressingTable>.allocate(capacity: 1)
  let domain = UnsafeMutablePointer<SvaDomain>.allocate(capacity: 1)
  var iommu = TestIommu()
  var nextConsent: UInt64 = 700
  let lease = GroupLease(node: 71, group: sharedGroup, process: 88, epoch: 3)
  let geometry = GpuAddressSpaceGeometry(
    base: sharedBase, bytes: 1 << 30, pageBytes: UInt64(pageBytes))!
  private var headers: [UInt64: UnsafeMutablePointer<ObjectHeader>] = [:]
  private let ids = KoidSource()

  init(objects: Int = 8, mappings: Int = 8, bindings: Int = 4, pasids: Int = 4) {
    memory = Harness(objects: objects, frames: objects * 4, pins: 1, objectPages: 4)
    let records = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: mappings)
    records.initialize(repeating: MappingRecord())
    let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 1)
    reservations.initialize(repeating: ReservationRecord())
    let index = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: UserAddressSpaceIndex())
    user.initialize(
      to: UserAddressSpace(
        mappings: records, reservations: reservations, index: index, architecture: .x64,
        userBits: 47)!)
    let slots = UnsafeMutableBufferPointer<SharedVirtualBinding>.allocate(capacity: bindings)
    slots.initialize(repeating: SharedVirtualBinding())
    let shared = UnsafeMutablePointer<SharedVirtualAddressingIndex>.allocate(capacity: 1)
    shared.initialize(to: SharedVirtualAddressingIndex())
    table.initialize(to: SharedVirtualAddressingTable(bindings: slots, index: shared))
    domain.initialize(to: SvaDomain(group: sharedGroup, capacity: pasids)!)
  }

  /// A Memory object of four pages with the header a handle would name.
  func object(
    kind: MemoryObjectKind = .anonymous, seal: Bool = false
  ) -> (handle: MemoryObjectHandle, header: UnsafePointer<ObjectHeader>) {
    let (koid, handle) = memory.object(kind: kind, seal: seal)
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    // The header carries the koid the composition bound: draw until the
    // source reaches it.
    while true {
      header.initialize(
        to: ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.memory, maximumRights: 0x300)!)
      if header.pointee.koid >= koid { break }
      header.deinitialize(count: 1)
    }
    precondition(header.pointee.koid == koid)
    headers[koid] = header
    return (handle, UnsafePointer(header))
  }

  /// Map `pages` pages of the object from its page `from` at `at` pages
  /// above the base, as the process's `Memory.map` would.
  @discardableResult
  func map(
    _ object: MemoryObjectHandle, at: Int, from: Int = 0, pages: Int = 4,
    _ protection: MemoryProtection = .readWrite, private isPrivate: Bool = false
  ) -> UInt64? {
    user.pointee.map(
      space: memory.memory.objects, object: object, objectOffset: UInt64(from * pageBytes),
      size: UInt64(pages * pageBytes), fixedBase: nil,
      dynamicBase: sharedBase + UInt64(at * pageBytes), protection: protection,
      writeRight: true, executeRight: protection == .readExecute,
      options: isPrivate ? UInt32(MemoryCallConstants.mapPrivate) : 0)
  }

  func records(_ count: Int = 4) -> UnsafeMutableBufferPointer<GpuTranslationRecord> {
    let storage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: count)
    storage.initialize(repeating: GpuTranslationRecord())
    return storage
  }

  /// The memory manager's address-space name for a test process. It is
  /// deliberately outside the small object-koid range so these tests cannot
  /// pass by confusing the two process namespaces.
  func memorySpace(_ process: ProcessKey) -> UInt64 { process.id + 0x1_0000_0000 }

  /// The same namespace translation for the object identity a domain verdict
  /// carries.
  func memorySpace(forObjectProcess process: UInt64) -> UInt64 { process + 0x1_0000_0000 }

  /// A fresh manager-issued consent for the host's one live slot lease.
  /// Identifiers are never reused, including after a binding retires.
  func consent(process: UInt64, group: UInt64? = nil, epoch: UInt64? = nil) -> SvaConsentProof {
    let id = nextConsent
    nextConsent += 1
    return SvaConsentProof(
      id: id, process: process,
      lease: GroupLease(
        node: lease.node, group: group ?? lease.group, process: lease.process,
        epoch: epoch ?? lease.epoch))!
  }

  func open(
    _ process: ProcessKey, context: UInt64 = 44,
    storage: UnsafeMutableBufferPointer<GpuTranslationRecord>? = nil,
    consent proof: SvaConsentProof? = nil,
    liveLease: GroupLease? = nil,
    validConsent: SvaConsentProof? = nil,
    memorySpace explicitMemorySpace: UInt64? = nil
  ) throws(GpuSharedVirtualRefusal) -> GpuSharedVirtualSpace {
    let proof = proof ?? consent(process: process.id)
    let live = liveLease ?? proof.lease
    let valid = validConsent ?? proof
    return try GpuSharedVirtualSpace(
      process: process, memorySpace: explicitMemorySpace ?? memorySpace(process), consent: proof,
      validateLease: { $0 == live }, validateConsent: { $0 == valid },
      context: context, device: 55, slotEpoch: 3, geometry: geometry,
      storage: storage ?? records(), domain: &domain.pointee, bindings: table.pointee,
      hardware: &iommu)
  }

  /// Occupy one PASID directly in the device domain, as another client's
  /// already authenticated binding.
  func occupyDomain(process: UInt64) -> Bool {
    let proof = consent(process: process)
    guard
      case .success = domain.pointee.bind(
        consent: proof, validateLease: { $0 == proof.lease },
        validateConsent: { $0 == proof }, attach: { _ in true })
    else { return false }
    return true
  }

  /// Occupy one PASID in both the device domain and the memory manager, as
  /// another client's standing shared-virtual binding.
  func occupySharedBinding(process: UInt64) -> Bool {
    let proof = consent(process: process)
    guard
      case .success = domain.pointee.bind(
        consent: proof, validateLease: { $0 == proof.lease },
        validateConsent: { $0 == proof },
        attach: { pasid in
          table.pointee.bind(device: sharedGroup, pasid: pasid, process: process) != nil
        })
    else { return false }
    return true
  }

  func retire(_ space: inout GpuSharedVirtualSpace) -> Bool {
    space.retire(domain: &domain.pointee, bindings: table.pointee, hardware: &iommu)
  }

  /// The authenticated memory-manager request for a device page request.
  func request(pasid: UInt32, page: Int, _ access: SvaPagePermissions) -> DevicePageRequest? {
    guard
      let request = SvaPageRequest(
        pasid: pasid, address: sharedBase + UInt64(page * pageBytes), access: access, last: true,
        page: UInt64(pageBytes))
    else { return nil }
    return GpuSharedVirtualSpace.pageRequest(
      request, kind: .pageRequestInterface, domain: domain.pointee, bindings: table.pointee,
      memorySpace: { self.memorySpace(forObjectProcess: $0) })
  }

  /// What the memory manager answers for a device page request.
  func service(pasid: UInt32, page: Int, _ access: SvaPagePermissions) -> MappingInfo? {
    guard let asked = request(pasid: pasid, page: page, access) else { return nil }
    return table.pointee.service(asked, space: user.pointee)
  }
}

/// A client process in a job tree with one charged system allocation of
/// two pages, and a second process of the same tree.
func withChargedClient(
  _ body: (ProcessKey, ProcessKey, inout GpuAllocation) -> Void
) {
  let ids = KoidSource()
  let policy = JobLimits(
    processes: 4, threadsPerProcess: 2, handlesPerProcess: 8,
    footprint: 1 << 20, cpuShare: 50, maxQos: 3, jetsamBand: 3, ioRank: 2,
    entitlements: 0, denials: 0, killOnClose: false)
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
  func process(_ job: JobKey) -> UnsafeMutablePointer<ObjectHeader> {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: job.id, kind: TarwinKind.process, maximumRights: 0x300)!)
    return header
  }
  let header = process(child), other = process(tree.root)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let driverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let client = ProcessExecution(
    header: header, job: child, tree: tree, slots: threads, cells: cells, salt: 1,
    executableEntitlements: 0)!
  let sibling = tree.attach(other.pointee, to: tree.root)!
  var driver = HandleTable(storage: driverCells, salt: 2)!
  guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
    return XCTFail("the driver's handle to its client was refused")
  }
  var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
  var allocation = GpuAllocation(id: 31, bytes: UInt64(2 * pageBytes), backing: .system)!
  XCTAssertTrue(
    footprint.charge(
      &allocation, client: client, name: name, driver: driver.reader, nonGpu: 0, tree: tree,
      retire: { _ in }))
  body(client.member, sibling, &allocation)
}
