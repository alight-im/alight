import Foundation
import TarwinABI
import TarwinMM
import TarwinMMVirt
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// A Memory call works on the caller's own address space and on the object
/// it names. None of it may cost more when thousands of other objects
/// exist, or when thousands of other address spaces map the same object.
final class MemorySpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one object's create + close + settle + reclaim while
  /// `population` other objects are live: the fastest of equal batches, so
  /// a preemption on the shared host does not count.
  private func measureLife(population: Int) -> Double {
    let host = Host(objects: population + 8, pages: 16, pagesPerObject: 1, processes: 2)
    var client = Client(host, handles: population + 64)
    for index in 0..<population {
      guard client.create(pages: 1).status == 0 else {
        XCTFail("the standing population could not be built: \(index)")
        return .infinity
      }
    }
    let batches = 12
    let rounds = 400
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = client.create(pages: 1)
        guard made.status == 0,
          client.handles.call(TarwinCall.handleClose, [made.first]).status == 0
        else {
          XCTFail("the object's life failed")
          return .infinity
        }
        host.tick()
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(host.memory.pointee.objectCount, population)
    print("objects \(population): life \(Double(best) / Double(rounds)) ns")
    return Double(best) / Double(rounds)
  }

  func testAnObjectsLifeCostsTheSameAmongThousandsOfObjects() {
    let few = measureLife(population: 16)
    let many = measureLife(population: 16_384)
    // Constant work: a thousand times the objects may cost cache misses,
    // never a multiple of the work.
    XCTAssertLessThan(many, few * 4 + 1000)
  }

  /// Nanoseconds for one process's map + unmap of an object, and for one
  /// refused-or-granted shrink of an object nobody maps, while `population`
  /// other address spaces each map a shared object.
  private func measureSharing(population: Int) -> (map: Double, resize: Double) {
    let failed = (Double.infinity, Double.infinity)
    let host = Host(
      objects: 8, pages: 16, pagesPerObject: 4, processes: population + 2,
      shares: population * 2 + 8, mappingsPerSpace: 4)
    var owner = Client(host)
    let shared = owner.create(pages: 1).first
    let lone = owner.create(pages: 4, options: MemoryCallConstants.optionResizable).first
    guard shared != 0, lone != 0 else {
      XCTFail("the objects could not be made")
      return failed
    }
    let base: UInt64 = 0x800_0040_0000
    for index in 0..<population {
      var other = Client(host, handles: 4)
      let name = other.receive(shared, from: &owner)
      guard other.map(name, pages: 1, at: base).status == 0 else {
        XCTFail("the standing population could not be built: \(index)")
        return failed
      }
    }
    let batches = 12
    let rounds = 400
    var map = UInt64.max
    var resize = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard owner.map(shared, pages: 1, at: base).status == 0, owner.unmap(base, pages: 1) == 0
        else {
          XCTFail("the mapping failed")
          return failed
        }
      }
      map = min(map, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard owner.resize(lone, pages: 2) == 0, owner.resize(lone, pages: 4) == 0 else {
          XCTFail("the resize failed")
          return failed
        }
      }
      resize = min(resize, Self.nanoseconds() - start)
    }
    print(
      "address spaces \(population): map and unmap \(Double(map) / Double(rounds)) ns, "
        + "shrink and grow \(Double(resize) / Double(rounds)) ns")
    return (Double(map) / Double(rounds), Double(resize) / Double(rounds))
  }

  func testAMappingCostsTheSameAmongThousandsOfAddressSpaces() {
    let few = measureSharing(population: 16)
    let many = measureSharing(population: 4096)
    XCTAssertLessThan(many.map, few.map * 4 + 1000)
    XCTAssertLessThan(many.resize, few.resize * 4 + 1000)
  }

  /// Nanoseconds to take down one ended process's address space of
  /// `mappings` mappings, for each mapping.
  private func measureTeardown(mappings: Int) -> Double {
    let host = Host(
      objects: 8, pages: 16, pagesPerObject: 1, processes: 8, shares: 16,
      mappingsPerSpace: mappings + 4)
    var owner = Client(host)
    let shared = owner.create(pages: 1).first
    var best = UInt64.max
    for _ in 0..<6 {
      var gone = Client(host, handles: 4)
      let name = gone.receive(shared, from: &owner)
      for index in 0..<mappings {
        // A page apart, so no two mappings merge into one record's range.
        let at = 0x800_0040_0000 + UInt64(index) * 2 * Host.pageSize
        guard gone.map(name, pages: 1, at: at).status == 0 else {
          XCTFail("the mappings could not be made: \(index)")
          return .infinity
        }
      }
      gone.close(name)
      gone.exit()
      let start = Self.nanoseconds()
      host.tick()
      best = min(best, Self.nanoseconds() - start)
      guard host.memory.pointee.pendingCount == 0 else {
        XCTFail("the address space was not taken down")
        return .infinity
      }
    }
    print("mappings \(mappings): teardown \(Double(best) / Double(mappings)) ns each")
    return Double(best) / Double(mappings)
  }

  func testTakingAnAddressSpaceDownCostsItsOwnMappings() {
    let few = measureTeardown(mappings: 64)
    let many = measureTeardown(mappings: 16_384)
    // Linear in the address space's own mappings: the cost of each one
    // does not grow with how many there are, beyond the depth of the index.
    XCTAssertLessThan(many, few * 4 + 1000)
  }

  /// Nanoseconds for one page's life in the tables of one process (a write
  /// fault that publishes it, then a snapshot that takes its write
  /// permission in every address space that maps the object) while
  /// `population` other address spaces map, and have published, another
  /// object.
  private func measureFaults(population: Int) -> (fault: Double, revoke: Double) {
    let failed = (Double.infinity, Double.infinity)
    let host = Host(
      objects: 16, pages: 32, pagesPerObject: 1, processes: population + 2,
      shares: population * 2 + 8, mappingsPerSpace: 4, tableFrames: population * 4 + 64)
    var owner = Client(host)
    let crowd = owner.create(pages: 1).first
    let lone = owner.create(pages: 1).first
    let base: UInt64 = 0x800_0040_0000
    for index in 0..<population {
      var other = Client(host, handles: 4)
      let name = other.receive(crowd, from: &owner)
      guard other.map(name, pages: 1, at: base).status == 0,
        host.fault(other.process, base) == .resume
      else {
        XCTFail("the standing population could not be built: \(index)")
        return failed
      }
    }
    guard owner.map(lone, pages: 1, at: base).status == 0 else {
      XCTFail("the mapping failed")
      return failed
    }
    let batches = 12
    let rounds = 200
    var fault = UInt64.max
    var revoke = UInt64.max
    for _ in 0..<batches {
      var faults: UInt64 = 0
      var revokes: UInt64 = 0
      for _ in 0..<rounds {
        var start = Self.nanoseconds()
        guard host.fault(owner.process, base, .write) == .resume else {
          XCTFail("the fault was not resolved")
          return failed
        }
        faults += Self.nanoseconds() - start
        start = Self.nanoseconds()
        let snapshot = owner.memory.call(TarwinCall.memorySlice, [lone, 0, 4096, 1])
        revokes += Self.nanoseconds() - start
        guard snapshot.status == 0, host.translation(owner.process, base)?.writable != true,
          owner.handles.call(TarwinCall.handleClose, [snapshot.first]).status == 0
        else {
          XCTFail("the snapshot left a writable translation")
          return failed
        }
        host.tick()
      }
      fault = min(fault, faults)
      revoke = min(revoke, revokes)
    }
    print(
      "address spaces \(population): write fault \(Double(fault) / Double(rounds)) ns, "
        + "snapshot with revocation \(Double(revoke) / Double(rounds)) ns")
    return (Double(fault) / Double(rounds), Double(revoke) / Double(rounds))
  }

  func testAFaultAndARevocationCostTheSameAmongThousandsOfAddressSpaces() {
    let few = measureFaults(population: 4)
    let many = measureFaults(population: 4096)
    XCTAssertLessThan(many.fault, few.fault * 4 + 2000)
    XCTAssertLessThan(many.revoke, few.revoke * 4 + 2000)
  }

  /// Nanoseconds for one serialized fault lookup in an address space of
  /// `mappings` separate mappings. The lookup may follow the mapping index;
  /// it may never scan the mappings that do not cover the faulting address.
  private func measureFaultLookup(mappings: Int) -> Double {
    let host = Host(
      objects: 4, pages: 16, pagesPerObject: mappings, processes: 2,
      shares: 16, mappingsPerSpace: mappings + 4, publishes: false)
    var client = Client(host)
    let object = client.create(pages: UInt64(mappings)).first
    let base: UInt64 = 0x800_0040_0000
    for index in 0..<mappings {
      // A page of guard space between mappings keeps each one its own record;
      // the measured lookup must still find only the covering record.
      let at = base + UInt64(index) * 2 * Host.pageSize
      guard client.map(object, from: UInt64(index), pages: 1, at: at).status == 0 else {
        XCTFail("the standing mappings could not be built: \(index)")
        return .infinity
      }
    }
    let target = base + UInt64(mappings - 1) * 2 * Host.pageSize
    guard let map = client.process.pointee.initialMap,
      case .mapping? = host.memory.pointee.faultLookup(at: target, in: map)
    else {
      XCTFail("the target mapping did not produce a fault snapshot")
      return .infinity
    }
    let batches = 12
    let rounds = 400
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard case .mapping? = host.memory.pointee.faultLookup(at: target, in: map) else {
          XCTFail("the target mapping was lost")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    print("mappings \(mappings): fault lookup \(Double(best) / Double(rounds)) ns")
    return Double(best) / Double(rounds)
  }

  func testAFaultLookupCostsTheCoveringMappingNotEveryMapping() {
    let few = measureFaultLookup(mappings: 64)
    let many = measureFaultLookup(mappings: 4096)
    // The index depth may add cache misses as the address space grows, never
    // a multiple of the mapping count.
    XCTAssertLessThan(many, few * 4 + 1000)
  }

  /// Nanoseconds for one freeze/thaw pair of a process with four resident
  /// mapped pages while `population` other address spaces exist.
  private func measureFreeze(population: Int) -> Double {
    let host = Host(
      objects: 12, pages: 32, pagesPerObject: 4, processes: population + 4,
      shares: population * 2 + 16, mappingsPerSpace: 4)
    var owner = Client(host)
    let shared = owner.create(pages: 1).first
    let object = owner.create(pages: 4).first
    for page in 0..<4 {
      guard owner.write(object, offset: UInt64(page) * Host.pageSize, [1]) == 0 else { return .infinity }
    }
    let base: UInt64 = 0x800_0040_0000
    guard owner.map(object, pages: 4, at: base).status == 0 else { return .infinity }
    for _ in 0..<population {
      var other = Client(host, handles: 4)
      let name = other.receive(shared, from: &owner)
      guard other.map(name, pages: 1, at: base).status == 0 else { return .infinity }
    }
    let map = owner.process.pointee.initialMap!
    var best = UInt64.max
    let rounds = 200
    for _ in 0..<10 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard host.memory.pointee.setFrozen(true, ofAddressSpace: map) == 4,
          host.memory.pointee.setFrozen(false, ofAddressSpace: map) == 4
        else { return .infinity }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    print("address spaces \(population): freeze and thaw \(Double(best) / Double(rounds)) ns")
    return Double(best) / Double(rounds)
  }

  func testFreezingCostsTheProcessOwnMappingsNotOtherAddressSpaces() {
    let few = measureFreeze(population: 8)
    let many = measureFreeze(population: 1024)
    XCTAssertLessThan(many, few * 4 + 2000)
  }

  /// Nanoseconds for each address space a revocation has to reach: one
  /// snapshot of an object `sharers` address spaces map and have published.
  private func measureRevocation(sharers: Int) -> Double {
    let host = Host(
      objects: 16, pages: 32, pagesPerObject: 1, processes: sharers + 2,
      shares: sharers * 2 + 8, mappingsPerSpace: 4, tableFrames: sharers * 4 + 64)
    var owner = Client(host)
    let shared = owner.create(pages: 1).first
    let base: UInt64 = 0x800_0040_0000
    var others: [Client] = []
    for _ in 0..<sharers {
      var other = Client(host, handles: 4)
      let name = other.receive(shared, from: &owner)
      guard other.map(name, pages: 1, at: base).status == 0 else {
        XCTFail("the sharers could not be built")
        return .infinity
      }
      others.append(other)
    }
    var best = UInt64.max
    for _ in 0..<8 {
      for other in others {
        guard host.fault(other.process, base, .write) == .resume else {
          XCTFail("the fault was not resolved")
          return .infinity
        }
      }
      let start = Self.nanoseconds()
      let snapshot = owner.memory.call(TarwinCall.memorySlice, [shared, 0, 4096, 1])
      best = min(best, Self.nanoseconds() - start)
      guard snapshot.status == 0,
        others.allSatisfy({ host.translation($0.process, base)?.writable != true }),
        owner.handles.call(TarwinCall.handleClose, [snapshot.first]).status == 0
      else {
        XCTFail("the snapshot left a writable translation")
        return .infinity
      }
      host.tick()
    }
    print("sharers \(sharers): revocation \(Double(best) / Double(sharers)) ns each")
    return Double(best) / Double(sharers)
  }

  func testARevocationCostsTheAddressSpacesThatMapTheObject() {
    let few = measureRevocation(sharers: 64)
    let many = measureRevocation(sharers: 4096)
    // Linear in the sharers: each one costs what it cost among few.
    XCTAssertLessThan(many, few * 4 + 2000)
  }

  /// Nanoseconds for each consumer a cache-policy mutation has to withdraw:
  /// one toggle of an object `sharers` address spaces map and have published.
  /// As with backing migration the total work is necessarily linear in live
  /// consumers; the evidence is that unrelated sharer population does not
  /// make each consumer more expensive.
  private func measureCachePolicyRevocation(sharers: Int) -> Double {
    let host = Host(
      objects: 16, pages: 32, pagesPerObject: 1, processes: sharers + 2,
      shares: sharers * 2 + 8, mappingsPerSpace: 4, tableFrames: sharers * 4 + 64)
    host.entitlements = TarwinEntitlement.driver
    var owner = Client(host)
    let shared = owner.create(pages: 1).first
    let base: UInt64 = 0x800_0040_0000
    var others: [Client] = []
    for _ in 0..<sharers {
      var other = Client(host, handles: 4)
      let name = other.receive(shared, from: &owner)
      guard other.map(name, pages: 1, at: base).status == 0 else {
        XCTFail("the sharers could not be built")
        return .infinity
      }
      others.append(other)
    }
    var best = UInt64.max
    for round in 0..<8 {
      for other in others {
        guard host.fault(other.process, base, .write) == .resume else {
          XCTFail("the fault was not resolved")
          return .infinity
        }
      }
      let start = Self.nanoseconds()
      let changed = owner.memory.call(
        TarwinCall.memorySetCachePolicy, [shared, UInt64(1 - round % 2)])
      best = min(best, Self.nanoseconds() - start)
      guard changed.status == 0,
        others.allSatisfy({ host.translation($0.process, base) == nil })
      else {
        XCTFail("cache-policy mutation left a consumer of the old attribute")
        return .infinity
      }
      host.tick()
    }
    print("sharers \(sharers): cache-policy revocation \(Double(best) / Double(sharers)) ns each")
    return Double(best) / Double(sharers)
  }

  func testCachePolicyRevocationCostsTheConsumersOfTheBackingDomain() {
    let few = measureCachePolicyRevocation(sharers: 64)
    let many = measureCachePolicyRevocation(sharers: 4096)
    // Linear in the consumers of the object being mutated: each one costs
    // what it cost among few, and no unrelated object or address space is
    // enumerated.
    XCTAssertLessThan(many, few * 4 + 2000)
  }

  /// Nanoseconds for one page of a process to lose its frame, get one
  /// again, and for the process's footprint to be read after each, while
  /// `resident` other pages of the same mapping hold frames and
  /// `neighbours` other address spaces map the object.
  private func measureFootprint(resident: Int, neighbours: Int) -> Double {
    let host = Host(
      objects: 4, pages: resident + 16, pagesPerObject: resident + 1, processes: neighbours + 2,
      shares: neighbours * 2 + 8, mappingsPerSpace: 4, tableFrames: (resident / 256 + 8) * (neighbours + 2))
    var client = Client(host)
    let object = client.create(pages: UInt64(resident + 1)).first
    let base: UInt64 = 0x800_0040_0000
    guard client.map(object, pages: UInt64(resident + 1), at: base).status == 0 else {
      XCTFail("the mapping failed")
      return .infinity
    }
    for index in 1...resident {
      guard host.fault(client.process, base + UInt64(index) * 4096, .write) == .resume else {
        XCTFail("the standing population could not be built: \(index)")
        return .infinity
      }
    }
    for _ in 0..<neighbours {
      var other = Client(host, handles: 4)
      let name = other.receive(object, from: &client)
      guard other.map(name, pages: 1, at: base).status == 0 else {
        XCTFail("the neighbours could not be built")
        return .infinity
      }
    }
    let map = client.process.pointee.initialMap ?? 0
    let slot = host.memory.pointee.slot(ofAddressSpace: map) ?? -1
    // Large-page promotion and splitting change the page-table term at the
    // same backing transitions this measures. Subtract that separately
    // accounted term so the assertion isolates the resident-page charge.
    func footprint() -> UInt64 {
      let total =
        (host.memory.pointee.serialized { host.memory.pointee.footprintBytes(ofAddressSpace: map) }
        ?? nil) ?? 0
      return slot >= 0 ? total - host.translations.tableBytes(slot: slot) : total
    }
    let standing = footprint()
    let rounds = 200
    var best = UInt64.max
    for _ in 0..<12 {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        let fault = host.fault(client.process, base, .write)
        let afterFault = footprint()
        let decommit = client.memory.call(TarwinCall.memoryDecommit, [base, 4096])
        let afterDecommit = footprint()
        guard fault == .resume,
          afterFault == standing + 4096,
          decommit.status == 0,
          afterDecommit == standing
        else {
          XCTFail(
            "the footprint did not follow the page in round \(round): standing \(standing), "
              + "fault \(fault) then \(afterFault), decommit \(decommit.status) then \(afterDecommit)")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    print(
      "resident pages \(resident), neighbours \(neighbours): fault + decommit + two footprints "
        + "\(Double(best) / Double(rounds)) ns")
    return Double(best) / Double(rounds)
  }

  func testAFootprintCostsTheSameHoweverMuchTheProcessHolds() {
    // Both hold more than a large page around the faulting one, so the
    // fault looks at as many neighbours for a promotion in either.
    let few = measureFootprint(resident: 1024, neighbours: 0)
    let many = measureFootprint(resident: 16_384, neighbours: 0)
    // The footprint is kept, not counted: sixteen times the resident
    // pages may cost cache misses, never a walk over them.
    XCTAssertLessThan(many, few * 4 + 2000)
  }

  func testAPagesChangeReachesTheAddressSpacesThatMapItsObject() {
    let alone = measureFootprint(resident: 16, neighbours: 0)
    let shared = measureFootprint(resident: 16, neighbours: 1024)
    // Each address space that maps the object is told, and no more than
    // told: the change costs a small constant for each of them.
    XCTAssertLessThan((shared - alone) / 1024, alone + 1000)
  }

  func testAccessAgingVisitsLiveAddressSpacesNotFreeCapacity() {
    let host = Host(processes: 1024, shares: 8, mappingsPerSpace: 2, tableFrames: 16)
    var first = Client(host)
    _ = first.create(pages: 1)
    XCTAssertTrue(host.memory.pointee.collectMemoryAccesses(translations: host.translations))
    XCTAssertEqual(host.memory.pointee.lastAccessCollectionSlotProbes, 1)

    let second = Client(host)
    XCTAssertTrue(host.memory.pointee.collectMemoryAccesses(translations: host.translations))
    XCTAssertEqual(host.memory.pointee.lastAccessCollectionSlotProbes, 2)

    XCTAssertTrue(host.memory.pointee.releaseAddressSpace(second.process.pointee.initialMap ?? 0))
    XCTAssertTrue(host.memory.pointee.collectMemoryAccesses(translations: host.translations))
    XCTAssertEqual(host.memory.pointee.lastAccessCollectionSlotProbes, 2)
    host.tick()
    XCTAssertTrue(host.memory.pointee.collectMemoryAccesses(translations: host.translations))
    XCTAssertEqual(host.memory.pointee.lastAccessCollectionSlotProbes, 1)
  }
}

extension MemorySpaceBenchmarkTests {
  /// Nanoseconds for one fixed-length tagged kernel copy into an object of
  /// `objectPages` pages. Only the copy's own granules may be scanned; the
  /// object's distant pages are arrangement, not work.
  private func measureTaggedSmallCopy(objectPages: Int) -> Double {
    let host = Host(
      objects: 1, pages: objectPages, pagesPerObject: objectPages, processes: 2,
      userWords: 2048)
    var client = Client(host)
    let made = client.create(pages: UInt64(objectPages))
    guard made.status == 0,
      client.map(made.first, pages: UInt64(objectPages), at: Host.mappingBase).status == 0
    else {
      XCTFail("the tagged scale object could not be made")
      return .infinity
    }
    var object: MemoryObjectHandle? = nil
    _ = client.calls.withObject(named: made.first, need: 0) { header in
      object = host.memory.pointee.memory.object(forKoid: header.pointee.koid)
    }
    guard let object else {
      XCTFail("the tagged scale object has no identity")
      return .infinity
    }
    let zero = [UInt8(0)]
    guard zero.withUnsafeBytes({ host.memory.pointee.memory.writeObject(object, offset: 0, from: $0) })
    else {
      XCTFail("the tagged scale object's first page could not be materialized")
      return .infinity
    }
    let granules = Int(Host.pageSize) / 16
    for granule in 0..<granules {
      guard host.memory.pointee.memory.objects.setMemoryTag(
        object, page: 0, granule: granule, tag: 7)
      else {
        XCTFail("the tagged scale object's tags could not be arranged")
        return .infinity
      }
    }
    host.memoryTaggingActive = true
    for index in 0..<32 { host.words[index] = UInt64(index) }
    let tagged = Host.mappingBase | UInt64(7) << 56
    let batches = 10
    let rounds = 400
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard client.memory.call(TarwinCall.memoryWrite, [made.first, 0, tagged, 256]).status == 0
        else {
          XCTFail("the tagged copy failed")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    print("object pages \(objectPages): tagged 256-byte write \(Double(best) / Double(rounds)) ns")
    return Double(best) / Double(rounds)
  }

  func testATaggedCopyScansItsOwnGranulesNotTheObjectsSize() {
    let few = measureTaggedSmallCopy(objectPages: 4)
    let many = measureTaggedSmallCopy(objectPages: 256)
    // The copy length is identical in both measurements. Larger object
    // metadata may cost cache misses, never a multiple of the copy's work.
    XCTAssertLessThan(many, few * 4 + 1000)
  }
}
