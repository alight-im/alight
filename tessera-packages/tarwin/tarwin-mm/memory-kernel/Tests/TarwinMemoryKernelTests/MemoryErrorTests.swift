import TarwinMM
import TarwinMemoryKernel
import XCTest

/// Composition of platform memory-health dispositions with object-memory
/// retirement. These tests exercise the same production translation,
/// backing-owner and victim-collection machinery as the direct retirement
/// operations; the behavior under test is that the health action selects
/// exactly the correct memory-object half and never mutates memory for the
/// passive cases.
final class MemoryErrorTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000
  private let page: UInt64 = 4096

  private func invalidate(_ host: Host, device: UInt64, pasid: UInt32, base: UInt64, size: UInt64)
    -> Bool
  {
    host.machine().invalidateDeviceTranslations(
      device: device, pasid: pasid, base: base, size: size)
  }

  func testCorrectableDispositionEvacuatesBeforePhysicalRetirement() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [17]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the mapped page has no translation")
    }
    let sourceFrame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
    var victimStorage = [UInt64](repeating: 0, count: 4)
    let response = victimStorage.withUnsafeMutableBufferPointer { victims in
      host.memory.pointee.applyMemoryErrorDisposition(
        .evacuate, frame: sourceFrame, physicalPage: leaf.physical,
        victims: victims, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          invalidate(host, device: device, pasid: pasid, base: base, size: size)
        },
        terminateVictim: { _, _ in
          XCTFail("a correctable evacuation has no memory-error victim")
          return false
        })
    }
    guard let response, case .evacuation(let evacuation) = response,
      case .moved(let replacement, let owners) = evacuation
    else { return XCTFail("the correctable disposition did not evacuate backing") }
    XCTAssertEqual(owners, 1)
    XCTAssertNotEqual(replacement, sourceFrame)
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let republished = host.translation(client.process, base) else {
      return XCTFail("the replacement backing was not republished")
    }
    XCTAssertEqual(Int((republished.physical - Host.frameBase) / Host.pageSize), replacement)
  }

  func testUncorrectableDispositionFailsBackingAndTerminatesVictims() {
    let host = Host(processes: 4)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [29]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the mapped page has no translation")
    }
    let sourceFrame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
    var victimStorage = [UInt64](repeating: 0, count: 4)
    var terminated: [(addressSpace: UInt64, physicalPage: UInt64)] = []
    let response = victimStorage.withUnsafeMutableBufferPointer { victims in
      host.memory.pointee.applyMemoryErrorDisposition(
        .terminateUserMappings, frame: sourceFrame, physicalPage: leaf.physical,
        victims: victims, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          invalidate(host, device: device, pasid: pasid, base: base, size: size)
        },
        terminateVictim: { addressSpace, physicalPage in
          terminated.append((addressSpace, physicalPage))
          return true
        })
    }
    guard let response, case .userRetirement(let retirement) = response,
      case .retired(let owners, let victims) = retirement
    else { return XCTFail("the uncorrectable disposition did not retire user backing") }
    XCTAssertEqual(owners, 1)
    XCTAssertEqual(victims, 1)
    XCTAssertEqual(terminated.count, 1)
    XCTAssertEqual(terminated.first?.physicalPage, leaf.physical)
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertNil(client.read(object, count: 1))
    guard case .exception = host.fault(client.process, base) else {
      return XCTFail("failed backing faulted in again")
    }
  }

  func testUncorrectableDispositionCollectsMappingVictimsOnceAtScale() {
    let victimProcesses = 24
    let host = Host(objects: 8, pages: 32, pagesPerObject: 8, processes: victimProcesses + 1, shares: 128, tableFrames: 256)
    var owner = Client(host)
    let object = owner.create(pages: 1).first
    XCTAssertEqual(owner.write(object, [37]), 0)
    // Two mappings in the owner are still one victim: victim identity is a
    // process that maps the page, not the number of virtual aliases.
    XCTAssertEqual(owner.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(owner.map(object, pages: 1, at: base + 8 * page).status, 0)
    XCTAssertEqual(host.fault(owner.process, base), .resume)
    XCTAssertEqual(host.fault(owner.process, base + 8 * page), .resume)

    var clients: [Client] = []
    for index in 0..<victimProcesses - 1 {
      clients.append(Client(host))
      let received = clients[index].receive(object, from: &owner)
      XCTAssertNotEqual(received, 0)
      let address = base + UInt64(index + 1) * 16 * page
      XCTAssertEqual(clients[index].map(received, pages: 1, at: address).status, 0)
      XCTAssertEqual(host.fault(clients[index].process, address), .resume)
    }
    guard let leaf = host.translation(owner.process, base) else {
      return XCTFail("the scaled mappings have no source translation")
    }
    let frame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
    var victimStorage = [UInt64](repeating: 0, count: victimProcesses + 1)
    var terminated: [UInt64] = []
    let response = victimStorage.withUnsafeMutableBufferPointer { victims in
      host.memory.pointee.applyMemoryErrorDisposition(
        .terminateUserMappings, frame: frame, physicalPage: leaf.physical,
        victims: victims, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          invalidate(host, device: device, pasid: pasid, base: base, size: size)
        },
        terminateVictim: { addressSpace, _ in
          terminated.append(addressSpace)
          return true
        })
    }
    guard let response, case .userRetirement(let retirement) = response,
      case .retired(_, let victims) = retirement
    else { return XCTFail("the scaled uncorrectable disposition did not retire backing") }
    XCTAssertEqual(victims, victimProcesses)
    XCTAssertEqual(Set(terminated).count, victimProcesses)
    XCTAssertEqual(host.composition.pointee.objects.healthRetiredFrames(), 1)
  }

  func testPassiveAndFatalDispositionsDoNotInventUserMemoryMutation() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [43]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the mapped page has no translation")
    }
    let frame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
    let actions: [(PageErrorAction, KernelMemoryErrorDisposition)] = [
      (.notManaged, .notManaged),
      (.counted, .counted),
      (.retiredFree, .retiredFree),
      (.alreadyPoisoned, .alreadyPoisoned),
      (.kernelPanic, .kernelPanicRequired),
    ]
    for (action, expected) in actions {
      var victimStorage = [UInt64]()
      var terminated = false
      let response = victimStorage.withUnsafeMutableBufferPointer { victims in
        host.memory.pointee.applyMemoryErrorDisposition(
          action, frame: frame, physicalPage: leaf.physical,
          victims: victims, translations: host.translations,
          invalidateDevice: { _, _, _, _ in
            XCTFail("a passive memory-health disposition revoked device memory")
            return false
          },
          terminateVictim: { _, _ in
            terminated = true
            return true
          })
      }
      XCTAssertEqual(response, expected)
      XCTAssertFalse(terminated)
      XCTAssertNotNil(host.translation(client.process, base))
      XCTAssertEqual(client.read(object, count: 1)?.first, 43)
    }
  }
}
