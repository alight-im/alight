import TarwinIPCServices
import XCTest

/// The boot wiring: validation verdicts, dependency ordering and the
/// resolution that is the boot chain's service discovery.
final class BootWiringTests: XCTestCase {

  /// A wiring as backing storage: names and entries must outlive the test.
  private struct WiringStorage {
    var names: [UnsafeRawBufferPointer] = []
    var entryBacking: [[BootWiringEntry]] = []

    mutating func service(_ name: String, _ entries: [BootWiringEntry]) -> BootWiringService {
      names.append(nameBytes(name))
      entryBacking.append(entries)
      let entriesCopy = UnsafeMutableBufferPointer<BootWiringEntry>.allocate(
        capacity: max(entries.count, 1))
      for (index, entry) in entries.enumerated() { entriesCopy[index] = entry }
      return BootWiringService(
        name: names.last!,
        entries: UnsafeBufferPointer(start: entriesCopy.baseAddress, count: entries.count))
    }
  }

  private func withServices(
    _ build: (inout WiringStorage) -> [BootWiringService],
    body: (UnsafeBufferPointer<BootWiringService>) -> Void
  ) {
    var storage = WiringStorage()
    let services = build(&storage)
    let array = UnsafeMutableBufferPointer<BootWiringService>.allocate(capacity: services.count)
    for (index, service) in services.enumerated() { array[index] = service }
    body(UnsafeBufferPointer(array))
    array.deallocate()
  }

  func testValidWiringValidates() {
    withServices { storage in
      [
        storage.service("tessera.init", [
          BootWiringEntry(tag: 15, kind: .kernelObject, operand: 0),
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 1),
        ]),
        storage.service("devicekit.manager", [
          BootWiringEntry(tag: 15, kind: .kernelObject, operand: 1)
        ]),
      ]
    } body: { services in
      XCTAssertEqual(BootWiring.validate(services), .valid)
    }
  }

  func testInvalidWiringsGetExactVerdicts() {
    withServices { storage in
      [storage.service("tessera.init", []), storage.service("tessera.init", [])]
    } body: { XCTAssertEqual(BootWiring.validate($0), .invalidName) }

    withServices { storage in
      [
        storage.service("tessera.init", [
          BootWiringEntry(tag: 15, kind: .kernelObject, operand: 0),
          BootWiringEntry(tag: 15, kind: .kernelObject, operand: 1),
        ])
      ]
    } body: { XCTAssertEqual(BootWiring.validate($0), .invalidEntries) }

    withServices { storage in
      [
        storage.service("tessera.init", [
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 7)
        ])
      ]
    } body: { XCTAssertEqual(BootWiring.validate($0), .unresolvedReference) }

    withServices { storage in
      [
        storage.service("a.service", [
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 2)
        ]),
        storage.service("b.service", [
          BootWiringEntry(tag: 4097, kind: .servicePeer, operand: 2)
        ]),
        storage.service("c.service", []),
      ]
    } body: { XCTAssertEqual(BootWiring.validate($0), .sharedPeer) }

    withServices { storage in
      [
        storage.service("a.service", [
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 0)
        ])
      ]
    } body: { XCTAssertEqual(BootWiring.validate($0), .cyclic) }

    // A cycle longer than a self-reference is refused at validation, not
    // left for the start order to trip over: a two-service reference loop
    // can never be ordered, so it is no wiring.
    withServices { storage in
      [
        storage.service("a.service", [
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 1)
        ]),
        storage.service("b.service", [
          BootWiringEntry(tag: 4097, kind: .servicePeer, operand: 0)
        ]),
      ]
    } body: { services in
      XCTAssertEqual(BootWiring.validate(services), .cyclic)
    }

    // A three-service ring with an acyclic member is still cyclic: the
    // ring strands itself even though one service could place. Each peer
    // end is referenced exactly once, so the verdict is the cycle's and
    // not a shared peer's.
    withServices { storage in
      [
        storage.service("a.service", [
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 1)
        ]),
        storage.service("b.service", [
          BootWiringEntry(tag: 4097, kind: .servicePeer, operand: 2)
        ]),
        storage.service("c.service", [
          BootWiringEntry(tag: 4098, kind: .servicePeer, operand: 0)
        ]),
        storage.service("d.service", []),
      ]
    } body: { services in
      XCTAssertEqual(BootWiring.validate(services), .cyclic)
    }

    // An acyclic chain of the same shape validates: the proof is exact
    // about placeability, not about whether references exist at all.
    withServices { storage in
      [
        storage.service("a.service", [
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 1)
        ]),
        storage.service("b.service", [
          BootWiringEntry(tag: 4097, kind: .servicePeer, operand: 2)
        ]),
        storage.service("c.service", []),
      ]
    } body: { services in
      XCTAssertEqual(BootWiring.validate(services), .valid)
      let order = UnsafeMutableBufferPointer<Int>.allocate(capacity: services.count)
      defer { order.deallocate() }
      // A validated wiring always orders.
      XCTAssertTrue(BootWiring.startOrder(services, into: order))
    }
  }

  func testStartOrderPlacesReferencesFirst() {
    withServices { storage in
      // init references devicekit.manager and the manager references the
      // storage driver. Whatever the listing order, the storage driver must
      // start before both. The graph is a chain because one service peer end
      // has exactly one consumer; a diamond would be invalid wiring.
      [
        storage.service("tessera.init", [
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 1)
        ]),
        storage.service("devicekit.manager", [
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 2)
        ]),
        storage.service("tessera.storage.boot", []),
      ]
    } body: { services in
      let order = UnsafeMutableBufferPointer<Int>.allocate(capacity: services.count)
      defer { order.deallocate() }
      XCTAssertTrue(BootWiring.startOrder(services, into: order))
      let positions = (0..<3).map { order[0...2].firstIndex(of: $0)! }
      XCTAssertLessThan(positions[2], positions[1], "driver before manager")
      XCTAssertLessThan(positions[2], positions[0], "driver before init")
      XCTAssertLessThan(positions[1], positions[0], "manager before init")
    }
  }

  func testStartOrderRefusesAnUnvalidatedReferenceItCannotRepresent() {
    withServices { storage in
      [
        storage.service("tessera.init", [
          // Outside every wiring this small, and outside even the one-word
          // dependency mask. Ordering must validate rather than drop the
          // reference and report a startable service.
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 64)
        ])
      ]
    } body: { services in
      let order = UnsafeMutableBufferPointer<Int>.allocate(capacity: services.count)
      defer { order.deallocate() }
      XCTAssertFalse(BootWiring.startOrder(services, into: order))
    }
  }

  func testResolutionCapturesKernelObjectsExactlyOnce() {
    let storage = TableStorage(count: 8)
    defer { storage.destroy() }
    var table = storage.makeTable()

    withServices { storage in
      [
        storage.service("tessera.init", [
          BootWiringEntry(tag: 15, kind: .kernelObject, operand: 3)
        ])
      ]
    } body: { services in
      let tags = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 1)
      let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
      defer {
        tags.deallocate()
        handles.deallocate()
      }
      var calls = 0
      let result = BootWiringResolution.resolve(
        service: 0, wiring: services, registry: &table,
        object: { ordinal in
          calls += 1
          return ordinal == 3 && calls == 1 ? 777 : nil
        },
        tags: tags, handles: handles, localEndpoint: 0)
      guard case .resolved(let count) = result else {
        return XCTFail("resolution failed: \(result)")
      }
      XCTAssertEqual(count, 1)
      XCTAssertEqual(calls, 1, "the object ordinal was read again after the proof")
      XCTAssertEqual(handles[0], 777)
      XCTAssertEqual(tags[0], 15)
    }
  }

  func testResolutionDiscoversAndConsumesExactlyOnce() {
    let storage = TableStorage(count: 8)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let driverName = nameBytes("tessera.storage.boot")
    guard case .registered = table.register(name: driverName, process: 10, endpoint: 999) else {
      return XCTFail()
    }

    withServices { storage in
      [
        storage.service("tessera.init", [
          BootWiringEntry(tag: 15, kind: .kernelObject, operand: 3),
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 1),
        ]),
        storage.service("tessera.storage.boot", []),
      ]
    } body: { services in
      let tags = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 4)
      let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
      defer {
        tags.deallocate()
        handles.deallocate()
      }
      let result = BootWiringResolution.resolve(
        service: 0, wiring: services, registry: &table,
        object: { ordinal in ordinal == 3 ? 555 : nil },
        tags: tags, handles: handles, localEndpoint: 0)
      guard case .resolved(let count) = result else {
        return XCTFail("resolution failed: \(result)")
      }
      XCTAssertEqual(count, 2)
      // The kernel object comes from the composition's ordinals; the
      // service peer is discovered in the registry by exact name.
      XCTAssertEqual(tags[0], 15)
      XCTAssertEqual(handles[0], 555)
      XCTAssertEqual(tags[1], 4096)
      XCTAssertEqual(handles[1], 999)
      // Consumed exactly once: the endpoint is out of discovery, and a
      // second resolution of the same wiring fails before consuming
      // anything else.
      XCTAssertNil(table.lookupEndpoint(999))
      let again = BootWiringResolution.resolve(
        service: 0, wiring: services, registry: &table,
        object: { _ in 555 }, tags: tags, handles: handles, localEndpoint: 0)
      guard case .failed(let failure, _) = again else {
        return XCTFail("second resolution unexpectedly succeeded")
      }
      XCTAssertEqual(failure, .consumedPeer)
    }
  }

  /// A kernel-object ordinal may not be a second representation of a
  /// bootstrap peer endpoint. Open, consumed and terminally closed endpoint
  /// identities all refuse admission, because only the servicePeer resolution
  /// edge may move that object and only exactly once.
  func testResolutionRefusesBootstrapEndpointsPassedAsKernelObjects() {
    let storage = TableStorage(count: 8)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let driverName = nameBytes("tessera.storage.boot")
    guard case .registered(let registration) = table.register(
      name: driverName, process: 10, endpoint: 999)
    else { return XCTFail() }

    withServices { storage in
      [
        storage.service("tessera.init", [
          BootWiringEntry(tag: 15, kind: .kernelObject, operand: 3)
        ]),
        storage.service("tessera.storage.boot", []),
      ]
    } body: { services in
      let tags = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 1)
      let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
      defer {
        tags.deallocate()
        handles.deallocate()
      }
      let open = BootWiringResolution.resolve(
        service: 0, wiring: services, registry: &table,
        object: { _ in 999 }, tags: tags, handles: handles, localEndpoint: 0)
      XCTAssertEqual(open, .failed(.conflictingObject, 0))
      XCTAssertEqual(table.lookupEndpoint(999)?.process, 10)

      XCTAssertTrue(table.consumeEndpoint(token: registration.token))
      let consumed = BootWiringResolution.resolve(
        service: 0, wiring: services, registry: &table,
        object: { _ in 999 }, tags: tags, handles: handles, localEndpoint: 0)
      XCTAssertEqual(consumed, .failed(.conflictingObject, 0))

      XCTAssertTrue(table.restoreConsumedEndpoint(token: registration.token, endpoint: 999))
      XCTAssertTrue(table.closeUnconsumedEndpoint(token: registration.token, endpoint: 999))
      let closed = BootWiringResolution.resolve(
        service: 0, wiring: services, registry: &table,
        object: { _ in 999 }, tags: tags, handles: handles, localEndpoint: 0)
      XCTAssertEqual(closed, .failed(.conflictingObject, 0))
      XCTAssertEqual(table.closedEndpointCount, 1)
    }
  }

  func testResolutionRefusesNegativeServiceBeforeIndexingOrObjects() {
    let storage = TableStorage(count: 8)
    defer { storage.destroy() }
    var table = storage.makeTable()

    withServices { storage in
      [storage.service("tessera.init", [])]
    } body: { services in
      let tags = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 1)
      let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
      defer {
        tags.deallocate()
        handles.deallocate()
      }
      var objectReads = 0
      let result = BootWiringResolution.resolve(
        service: -1, wiring: services, registry: &table,
        object: { _ in
          objectReads += 1
          return 777
        },
        tags: tags, handles: handles, localEndpoint: 0)
      XCTAssertEqual(result, .failed(.unregisteredService, 0))
      XCTAssertEqual(objectReads, 0)
    }
  }

  func testFailedResolutionConsumesNothing() {
    let storage = TableStorage(count: 8)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let driverName = nameBytes("tessera.storage.boot")
    guard case .registered(let registration) = table.register(
      name: driverName, process: 10, endpoint: 999)
    else { return XCTFail() }

    withServices { storage in
      [
        // The service peer resolves, but the object ordinal after it does
        // not exist: nothing may be consumed.
        storage.service("tessera.init", [
          BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 1),
          BootWiringEntry(tag: 15, kind: .kernelObject, operand: 99),
        ]),
        storage.service("tessera.storage.boot", []),
      ]
    } body: { services in
      let tags = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 4)
      let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
      defer {
        tags.deallocate()
        handles.deallocate()
      }
      let result = BootWiringResolution.resolve(
        service: 0, wiring: services, registry: &table,
        object: { _ in nil }, tags: tags, handles: handles, localEndpoint: 0)
      guard case .failed(let failure, _) = result else {
        return XCTFail("resolution unexpectedly succeeded")
      }
      XCTAssertEqual(failure, .missingObject)
      // The peer end is still the kernel's: nothing was consumed.
      XCTAssertEqual(table.lookupEndpoint(999)?.process, 10)
      XCTAssertTrue(table.consumeEndpoint(token: registration.token))
    }
  }
}
