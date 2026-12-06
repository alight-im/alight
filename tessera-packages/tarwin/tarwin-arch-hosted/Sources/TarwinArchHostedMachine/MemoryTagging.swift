import KCore

// Memory tagging (sections 13.11 and 14.3) as the hardware does it: an
// allocation tag of four bits for every 16 bytes of tagged physical
// memory, a logical tag in bits 56 to 59 of a pointer, and a check of one
// against the other on access. Host code itself is not checked: the model
// checks the accesses kernel code under test makes through it.

/// How a mismatch between a pointer's tag and the memory's is reported
/// (section 13.11).
public enum HostedTagCheckMode: UInt8, Equatable, Sendable {
  /// Tags are not checked and a pointer's top byte is part of its address.
  case disabled = 0
  /// Every mismatch faults before the access happens.
  case synchronous = 1
  /// A mismatching read faults; a mismatching write happens and is
  /// reported later, through `takeAsynchronousTagFault`.
  case asymmetric = 2
}

/// A tag check that failed on a CPU.
public struct HostedTagFault: Equatable, Sendable {
  /// The pointer as it was used, logical tag included.
  public let address: UInt64
  public let access: HostedFaultAccess
  public let pointerTag: UInt8
  public let memoryTag: UInt8
  /// `.user` for user code's own access, `.kernel` for the kernel's: a
  /// user copy or an access to its own tagged memory.
  public let origin: HostedExceptionOrigin
  /// False when the access went ahead (an asymmetric write).
  public let synchronous: Bool
}

/// The geometry of tags, the same on every tagging architecture Tarwin
/// uses and the layout tarwin-mm stores with compressed and swapped pages.
public enum HostedMemoryTag {
  public static var granuleBytes: Int { 16 }
  public static var tagCount: Int { 16 }
  static var shift: UInt64 { 56 }
  static var addressMask: UInt64 { (1 << 56) - 1 }

  /// The logical tag of a pointer.
  public static func tag(of pointer: UInt64) -> UInt8 { UInt8((pointer >> shift) & 0xf) }

  /// The pointer without its top byte.
  public static func address(of pointer: UInt64) -> UInt64 { pointer & addressMask }

  /// `address` carrying `tag`; nil for a tag over four bits or an address
  /// that already uses its top byte.
  public static func pointer(_ address: UInt64, tag: UInt8) -> UInt64? {
    guard tag < 16, address >> shift == 0 else { return nil }
    return address | UInt64(tag) << shift
  }

  /// Bytes of packed tags for one page: four bits a granule, the even
  /// granule in the low half of each byte.
  public static func packedBytes(pageBytes: Int) -> Int { pageBytes / granuleBytes / 2 }
}

struct HostedTagRegion {
  var base: UInt
  var end: UInt
  /// One byte per granule of the region. Invariant: valid while the region
  /// is registered; `HostedTaggedMemory` unregisters before freeing it.
  var tags: UnsafeMutablePointer<UInt8>
}

/// The machine's tagged memory, sorted by address.
final class HostedTagState: @unchecked Sendable {
  let monitor = HostMonitor()
  var regions: [HostedTagRegion] = []
  /// Bumped whenever the region set changes, so a CPU's cached region is
  /// dropped rather than being trusted across a replacement.
  let generation = KernelAtomicUInt64(1)

  /// Inserts a region unless it overlaps one already present. Contiguous
  /// regions are distinct memory and may touch.
  func insert(_ region: HostedTagRegion) -> Bool {
    monitor.lock()
    defer { monitor.unlock() }
    var low = 0
    var high = regions.count
    while low < high {
      let middle = (low + high) / 2
      if regions[middle].base < region.base { low = middle + 1 } else { high = middle }
    }
    if low > 0, regions[low - 1].end > region.base { return false }
    if low < regions.count, regions[low].base < region.end { return false }
    regions.insert(region, at: low)
    _ = generation.wrappingAddAcquire(1)
    return true
  }

  func remove(base: UInt) {
    monitor.lock()
    defer { monitor.unlock() }
    regions.removeAll { $0.base == base }
    _ = generation.wrappingAddAcquire(1)
  }

  /// The region holding `host`, by binary search.
  func find(_ host: UInt) -> HostedTagRegion? {
    monitor.lock()
    defer { monitor.unlock() }
    var low = 0
    var high = regions.count
    while low < high {
      let middle = (low + high) / 2
      if regions[middle].end <= host { low = middle + 1 } else { high = middle }
    }
    guard low < regions.count, regions[low].base <= host else { return nil }
    return regions[low]
  }

  /// The tags of the page at `host` when `bytes` from there lie in one
  /// region.
  func tags(host: UInt, bytes: UInt) -> UnsafeMutablePointer<UInt8>? {
    guard let region = find(host), bytes <= region.end - host else { return nil }
    return region.tags + Int((host - region.base) >> 4)
  }
}

/// A CPU's tagging state. Touched only by the thread executing for the CPU.
struct HostedCPUTagState {
  var userMode = HostedTagCheckMode.disabled
  var kernelChecked = false
  var asynchronousPending = false
  var lastFault: HostedTagFault?
  var faults: UInt64 = 0
  /// The tag generator; zero until seeded from the host's entropy.
  var generator: UInt64 = 0
  var cachedGeneration: UInt64 = 0
  var cached: HostedTagRegion?
}

/// Host pages with allocation tags: the tagged physical memory of a
/// machine. The kernel under test backs a tagged heap or tagged user pages
/// with it and manages the tags by offset, as it does through the direct
/// map on hardware. All tags start at zero.
public final class HostedTaggedMemory: @unchecked Sendable {
  public let machine: HostedMachine
  public let base: UnsafeMutableRawPointer
  public let byteCount: Int
  public let pageBytes: Int
  private let tags: UnsafeMutablePointer<UInt8>
  private let ownsMemory: Bool

  private static func register(
    machine: HostedMachine, memory: UnsafeMutableRawPointer, byteCount: Int
  ) -> UnsafeMutablePointer<UInt8>? {
    let granule = HostedMemoryTag.granuleBytes
    guard byteCount > 0, byteCount % granule == 0,
      UInt(bitPattern: memory) & UInt(granule - 1) == 0
    else { return nil }
    let granules = byteCount / granule
    let tags = UnsafeMutablePointer<UInt8>.allocate(capacity: granules)
    tags.initialize(repeating: 0, count: granules)
    let start = UInt(bitPattern: memory)
    guard UInt(byteCount) <= UInt.max - start,
      machine.tagging.insert(
        HostedTagRegion(base: start, end: start + UInt(byteCount), tags: tags))
    else {
      tags.deallocate()
      return nil
    }
    return tags
  }

  /// `pageCount` zeroed pages. Nil when the host cannot provide them.
  public init?(machine: HostedMachine, pageCount: Int) {
    let page = hostPageBytes()
    guard pageCount > 0, pageCount <= Int.max / page,
      let memory = hostAllocatePages(bytes: pageCount * page)
    else { return nil }
    let bytes = pageCount * page
    guard let registered = Self.register(machine: machine, memory: memory, byteCount: bytes) else {
      hostReleasePages(memory, bytes: bytes)
      return nil
    }
    self.machine = machine
    base = memory
    byteCount = bytes
    pageBytes = page
    tags = registered
    ownsMemory = true
  }

  /// Allocation tags over caller-owned memory, for memory already used as
  /// a validation direct map. The memory must be granule-aligned, cover
  /// whole granules and not overlap another tagged region. The caller keeps
  /// it alive and unmaps every tagged translation naming it before this
  /// value is released. Nil when the geometry is bad or the range overlaps
  /// a region the machine already knows.
  public init?(
    machine: HostedMachine, memory: UnsafeMutableRawPointer, byteCount bytes: Int
  ) {
    guard let registered = Self.register(machine: machine, memory: memory, byteCount: bytes)
    else { return nil }
    self.machine = machine
    base = memory
    byteCount = bytes
    pageBytes = hostPageBytes()
    tags = registered
    ownsMemory = false
  }

  deinit {
    // Invariant: nothing reaches `tags` once the region is unregistered
    // except through a user mapping, which the caller removes before it
    // releases the memory the mapping names.
    machine.tagging.remove(base: UInt(bitPattern: base))
    tags.deallocate()
    if ownsMemory { hostReleasePages(base, bytes: byteCount) }
  }

  private func granules(_ offset: Int, _ count: Int) -> Range<Int>? {
    let mask = HostedMemoryTag.granuleBytes - 1
    guard offset >= 0, count > 0, offset & mask == 0, count & mask == 0,
      offset <= byteCount, count <= byteCount - offset
    else { return nil }
    return (offset >> 4)..<((offset + count) >> 4)
  }

  /// The allocation tag of the granule holding `offset`.
  public func tag(at offset: Int) -> UInt8? {
    guard offset >= 0, offset < byteCount else { return nil }
    return tags[offset >> 4]
  }

  /// Gives every granule of the range `tag`. False, with nothing changed,
  /// unless the range is whole granules inside the memory and the tag
  /// fits four bits.
  public func setTags(_ tag: UInt8, at offset: Int, byteCount count: Int) -> Bool {
    guard tag < 16, let range = granules(offset, count) else { return false }
    (tags + range.lowerBound).update(repeating: tag, count: range.count)
    return true
  }

  /// The address of `offset` carrying the tag its granule has now: the
  /// pointer an allocator hands out.
  public func pointer(at offset: Int) -> UInt64? {
    guard let tag = tag(at: offset) else { return nil }
    return HostedMemoryTag.pointer(UInt64(UInt(bitPattern: base)) + UInt64(offset), tag: tag)
  }

  /// Packs the tags of page `page` into `buffer`, which must hold
  /// `HostedMemoryTag.packedBytes(pageBytes:)`: what is kept with the page
  /// when it is compressed or swapped (section 13.11).
  public func saveTags(page: Int, into buffer: UnsafeMutableRawBufferPointer) -> Bool {
    let packed = HostedMemoryTag.packedBytes(pageBytes: pageBytes)
    guard page >= 0, page < byteCount / pageBytes, buffer.count >= packed else { return false }
    let source = tags + page * (pageBytes >> 4)
    for index in 0..<packed {
      buffer[index] = source[index * 2] | source[index * 2 + 1] << 4
    }
    return true
  }

  /// Sets the tags of page `page` from what `saveTags` packed.
  public func restoreTags(page: Int, from buffer: UnsafeRawBufferPointer) -> Bool {
    let packed = HostedMemoryTag.packedBytes(pageBytes: pageBytes)
    guard page >= 0, page < byteCount / pageBytes, buffer.count >= packed else { return false }
    let target = tags + page * (pageBytes >> 4)
    for index in 0..<packed {
      target[index * 2] = buffer[index] & 0xf
      target[index * 2 + 1] = buffer[index] >> 4
    }
    return true
  }
}

/// What a user instruction's access to memory comes to.
public enum HostedUserAccessOutcome: Equatable {
  /// The access happens, at this host address.
  case allowed(UnsafeMutableRawPointer)
  /// The instruction takes this exception instead.
  case fault(HostedExceptionCause)
}

extension HostedCPU {
  /// The first tag in the granules of `count` bytes at `offset` that is
  /// not `tag`. `tags` are those of the page (or region) `offset` is in.
  func mismatch(
    _ tags: UnsafeMutablePointer<UInt8>, offset: Int, count: Int, tag: UInt8
  ) -> UInt8? {
    var granule = offset >> 4
    let last = (offset + count - 1) >> 4
    while granule <= last {
      if tags[granule] != tag { return tags[granule] }
      granule += 1
    }
    return nil
  }

  func recordTagFault(_ fault: HostedTagFault) {
    tagging.lastFault = fault
    tagging.faults &+= 1
    if !fault.synchronous { tagging.asynchronousPending = true }
  }

  func tagRegion(_ state: HostedTagState, host: UInt) -> HostedTagRegion? {
    let generation = state.generation.loadAcquire()
    if tagging.cachedGeneration == generation, let cached = tagging.cached,
      host >= cached.base, host < cached.end
    {
      return cached
    }
    let found = state.find(host)
    tagging.cached = found
    tagging.cachedGeneration = generation
    return found
  }
}

extension HostedMachine {
  /// Sets how the calling CPU checks user accesses, which the kernel does
  /// when it switches to a thread (section 13.11). While it is not
  /// `.disabled` the top byte of a user pointer is ignored as an address
  /// and pages mapped `.tagged` are checked, for user code and for the
  /// kernel's user copies alike. False on a thread that executes for no CPU.
  @discardableResult
  public func setUserTagChecking(_ mode: HostedTagCheckMode) -> Bool {
    guard let cpu = current() else { return false }
    cpu.tagging.userMode = mode
    return true
  }

  public var userTagChecking: HostedTagCheckMode { current()?.tagging.userMode ?? .disabled }

  /// Turns the calling CPU's checking of the kernel's own accesses on or
  /// off; a CPU turns it on before it runs other kernel code (section
  /// 6.7). It is always synchronous (section 14.3).
  @discardableResult
  public func setKernelTagChecking(_ checked: Bool) -> Bool {
    guard let cpu = current() else { return false }
    cpu.tagging.kernelChecked = checked
    return true
  }

  public var kernelTagChecking: Bool { current()?.tagging.kernelChecked ?? false }

  /// A random tag from the calling CPU's generator that is not in
  /// `excluded` (bit n excludes tag n). Nil when every tag is excluded,
  /// the host has no entropy to seed the generator, or the caller executes
  /// for no CPU.
  public func randomTag(excluding excluded: UInt16 = 0) -> UInt8? {
    guard let cpu = current(), excluded != .max else { return nil }
    if cpu.tagging.generator == 0 {
      var seed: UInt64 = 0
      guard withUnsafeMutableBytes(of: &seed, { hostedFillEntropy($0) }) else { return nil }
      cpu.tagging.generator = seed | 1
    }
    var state = cpu.tagging.generator
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    cpu.tagging.generator = state
    let allowed = ~excluded
    var skip = Int((state >> 32) % UInt64(allowed.nonzeroBitCount))
    var remaining = allowed
    while skip > 0 {
      remaining &= remaining - 1
      skip -= 1
    }
    return UInt8(remaining.trailingZeroBitCount)
  }

  /// The kernel's access to `byteCount` bytes of its own memory through a
  /// pointer that may carry a tag. Returns the host address when the
  /// memory is untagged, the CPU does not check, or every granule has the
  /// pointer's tag. Nil is a tag-check fault, recorded for
  /// `takeTagFault`: the kernel panics on it (section 30). Also nil on a
  /// thread that executes for no CPU.
  public func kernelAccess(
    _ pointer: UInt64, byteCount: Int, _ access: HostedFaultAccess
  ) -> UnsafeMutableRawPointer? {
    guard let cpu = current(), byteCount > 0 else { return nil }
    let host = UInt(HostedMemoryTag.address(of: pointer))
    let target = UnsafeMutableRawPointer(bitPattern: host)
    guard cpu.tagging.kernelChecked, let region = cpu.tagRegion(tagging, host: host) else {
      return target
    }
    let offset = Int(host - region.base)
    let count = min(byteCount, Int(region.end - host))
    let tag = HostedMemoryTag.tag(of: pointer)
    if let found = cpu.mismatch(region.tags, offset: offset, count: count, tag: tag) {
      cpu.recordTagFault(
        HostedTagFault(
          address: pointer, access: access, pointerTag: tag, memoryTag: found, origin: .kernel,
          synchronous: true))
      return nil
    }
    return target
  }

  /// The newest tag-check fault on the calling CPU, once.
  public func takeTagFault() -> HostedTagFault? {
    guard let cpu = current() else { return nil }
    defer { cpu.tagging.lastFault = nil }
    return cpu.tagging.lastFault
  }

  /// Tag-check faults recorded on the calling CPU since it came online.
  public var tagFaultCount: UInt64 { current()?.tagging.faults ?? 0 }

  /// Whether a mismatching write went ahead on the calling CPU since the
  /// last call. The kernel reads it on entry from user code, before it
  /// switches threads, and delivers the fault of section 11.4 then.
  public func takeAsynchronousTagFault() -> Bool {
    guard let cpu = current() else { return false }
    defer { cpu.tagging.asynchronousPending = false }
    return cpu.tagging.asynchronousPending
  }

  private func userTranslation(
    _ cpu: HostedCPU, _ pointer: UInt64
  ) -> (space: HostedAddressSpace, user: UInt, found: HostedTranslation)? {
    guard let space = cpu.space else { return nil }
    var address = pointer
    if pointer >> HostedMemoryTag.shift != 0 {
      guard cpu.tagging.userMode != .disabled else { return nil }
      address = HostedMemoryTag.address(of: pointer)
    }
    guard address < UInt64(HostedAddressSpace.userLimit),
      let found = cpu.translate(space, page: UInt(address) >> UInt(space.pageShift))
    else { return nil }
    return (space, UInt(address), found)
  }

  /// A user instruction on the calling CPU reading or writing `byteCount`
  /// bytes of the active address space, all in one page. An access the
  /// mapping does not allow is a page fault. In a `.tagged` page the
  /// pointer's tag is checked against every granule touched, as the CPU's
  /// mode says: the access faults, or (an asymmetric write) happens and
  /// is reported later. An access that crosses a page is an alignment
  /// fault here; an execute access is always a page fault.
  public func userAccess(
    _ pointer: UInt64, byteCount: Int, _ access: HostedFaultAccess
  ) -> HostedUserAccessOutcome {
    let pageFault = HostedUserAccessOutcome.fault(.pageFault(address: pointer, access: access))
    guard let cpu = current(), byteCount > 0, access != .execute,
      let (space, user, found) = userTranslation(cpu, pointer),
      found.access.contains(access == .write ? .write : .read)
    else { return pageFault }
    let offset = Int(user & UInt(space.pageBytes - 1))
    guard byteCount <= space.pageBytes - offset else { return .fault(.alignment(address: pointer)) }
    // Invariant: a mapped translation names a host page the caller owns.
    guard let target = UnsafeMutableRawPointer(bitPattern: found.host + UInt(offset)) else {
      return pageFault
    }
    let mode = cpu.tagging.userMode
    let tag = HostedMemoryTag.tag(of: pointer)
    guard mode != .disabled, let tags = found.tags,
      let memoryTag = cpu.mismatch(tags, offset: offset, count: byteCount, tag: tag)
    else { return .allowed(target) }
    let synchronous = mode == .synchronous || access == .read
    cpu.recordTagFault(
      HostedTagFault(
        address: pointer, access: access, pointerTag: tag, memoryTag: memoryTag, origin: .user,
        synchronous: synchronous))
    return synchronous ? .fault(.tagCheck(address: pointer)) : .allowed(target)
  }

  /// The user instruction that gives the granules of `byteCount` bytes at
  /// `pointer` the pointer's own tag. Nil when it completes; otherwise the
  /// exception it takes: alignment unless the range is whole granules, a
  /// write page fault unless every page is writable. Tags of a page not
  /// mapped `.tagged` are not stored.
  public func userStoreTags(_ pointer: UInt64, byteCount: Int) -> HostedExceptionCause? {
    let mask = UInt64(HostedMemoryTag.granuleBytes - 1)
    guard pointer & mask == 0, byteCount > 0, UInt64(byteCount) & mask == 0 else {
      return .alignment(address: pointer)
    }
    let fault = HostedExceptionCause.pageFault(address: pointer, access: .write)
    guard let cpu = current(), let space = cpu.space,
      UInt64(byteCount) <= UInt64(HostedAddressSpace.userLimit)
    else { return fault }
    let page = space.pageBytes
    // Nothing is stored unless every page takes the store.
    for store in [false, true] {
      var done = 0
      while done < byteCount {
        let at = pointer + UInt64(done)
        guard let (_, user, found) = userTranslation(cpu, at), found.access.contains(.write) else {
          return .pageFault(address: at, access: .write)
        }
        let offset = Int(user & UInt(page - 1))
        let chunk = min(byteCount - done, page - offset)
        if store, let tags = found.tags {
          (tags + (offset >> 4)).update(
            repeating: HostedMemoryTag.tag(of: pointer), count: chunk >> 4)
        }
        done += chunk
      }
    }
    return nil
  }

  /// The user instruction that reads the allocation tag of the granule at
  /// `pointer`: zero for a page not mapped `.tagged`, nil (a read page
  /// fault) when the page is not readable.
  public func userLoadTag(_ pointer: UInt64) -> UInt8? {
    guard let cpu = current(), let (space, user, found) = userTranslation(cpu, pointer),
      found.access.contains(.read)
    else { return nil }
    guard let tags = found.tags else { return 0 }
    return tags[Int(user & UInt(space.pageBytes - 1)) >> 4]
  }
}
