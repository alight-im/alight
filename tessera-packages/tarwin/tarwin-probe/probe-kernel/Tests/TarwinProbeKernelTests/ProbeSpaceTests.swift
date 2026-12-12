import ProbeAnalysis
import TarwinABI
import TarwinObject
import TarwinSyscall
import TarwinProbe
import TarwinProbeEntries
import TarwinProbeKernel
import XCTest

/// A canonical probe image for `point` as the compile service emits it,
/// followed by the host's model signature.
func signedImage(
  _ host: Host, hook: ProbeHook, point: UInt64, maps: [ProbeMapShape] = [], cost: UInt64 = 100,
  signed: Bool = true, train: ProbeTrainVersion? = nil
) -> [UInt8] {
  var manifest: [UInt8] = []
  XCTAssertTrue(
    encodeProbeManifest(
      hook: hook, hookIdentifier: point, architecture: host.policy.architecture,
      train: train ?? host.policy.train, hardening: host.policy.hardening, worstCaseCost: cost,
      mapCount: UInt64(maps.count), map: { maps[Int($0)] },
      write: { index, byte in
        if Int(index) == manifest.count { manifest.append(byte) } else { manifest[Int(index)] = byte }
        return true
      }))
  // endbr64, then ret.
  let code: [UInt8] = [0xf3, 0x0f, 0x1e, 0xfa, 0xc3]
  var image: [UInt8] = []
  let length = emitProbeELFImage(
    architecture: host.policy.architecture, codeBytes: UInt64(code.count),
    codeByte: { code[Int($0)] }, entryOffset: 0, elfFlags: 0,
    manifestBytes: UInt64(manifest.count), manifestByte: { manifest[Int($0)] },
    write: { index, byte in
      while image.count <= Int(index) { image.append(0) }
      image[Int(index)] = byte
      return true
    })
  XCTAssertEqual(Int(length), image.count)
  let sum = image.reduce(UInt8(0)) { $0 &+ $1 }
  image += [UInt8](
    repeating: signed ? sum : sum &+ 1, count: Int(ProbeDeviceSignatureLayout.bytes))
  return image
}

final class ProbeSpaceTests: XCTestCase {
  let array = ProbeMapShape(kind: .arrayMap, capacity: 16, elementSize: 8)
  let ring = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 32)

  /// One hit at `point`: the image word the hook entered, if it did.
  func hit(_ host: Host, _ point: UInt64, during: () -> Void = {}) -> UInt64? {
    var entered: UInt64? = nil
    let hook = host.hooks.pointee.point(point)!.pointee.hook
    host.hooks.pointee.point(point)!.pointee.observe(
      cpu: 0,
      context: {
        switch hook {
        case .packet:
          return ProbeContext.packet(
            interface: 1, direction: .ingress, byteCount: 64, transportProtocol: 6, flow: 7)
        case .endpoint:
          return ProbeContext.endpoint(endpoint: 3, byteCount: 64, transportProtocol: 6, flow: 7)
        default:
          return ProbeContext.tracepoint(wordCount: 1, word: { _ in 7 })
        }
      },
      meter: { 0 },
      enter: { image, _ in
        entered = image
        during()
        return hook == .packet || hook == .endpoint ? 1 : 0
      })
    return entered
  }

  func testAnAttachedProbeIsEnteredUntilItsLastHandleIsClosed() {
    let host = Host()
    let point = host.hooks.pointee.register(.tracepoint)!
    var client = Client(host)
    let resource = client.probeResource()
    let map = client.memory(bytes: 4096)
    XCTAssertNil(hit(host, point))

    let made = client.attach(
      resource: resource, hook: .tracepoint, point: point,
      image: signedImage(host, hook: .tracepoint, point: point, maps: [array]), maps: [map.name])
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(host.probes.pointee.probeCount, 1)
    XCTAssertEqual(host.sealed.count, 1)
    XCTAssertEqual(host.pinned.count, 1)

    // The hook enters the record the dispatcher reads: text inside the
    // sealed range, the entry on it, the one map bound to the memory.
    let word = hit(host, point)!
    let loaded = UnsafePointer<ProbeLoadedImage>(bitPattern: UInt(word))!.pointee
    XCTAssertTrue(host.sealed.contains(UnsafeMutableRawPointer(bitPattern: UInt(loaded.textBase))!))
    XCTAssertEqual(loaded.entry, loaded.textBase)
    XCTAssertEqual(loaded.hook, .tracepoint)
    XCTAssertEqual(loaded.maps.count, 1)
    guard case .elements(let elements) = loaded.maps[0].map else { return XCTFail("not an array") }
    let value: UInt64 = 0x1122_3344_5566_7788
    XCTAssertTrue(
      elements.pointee.store(
        hook: .tracepoint, cpu: 0, index: 3, elementOffset: 0, width: 8,
        read: { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }))
    XCTAssertEqual(
      host.bytes(of: map.object).loadUnaligned(fromByteOffset: 24, as: UInt64.self), value)

    // A duplicate keeps it attached; the last close detaches.
    let copy = client.handles.call(TarwinCall.handleDuplicate, [made.first, TarwinRights.same]).first
    client.close(made.first)
    host.tick()
    XCTAssertNotNil(hit(host, point))
    client.close(copy)
    host.tick()
    XCTAssertNil(hit(host, point))
    XCTAssertEqual(host.probes.pointee.probeCount, 0)
    XCTAssertTrue(host.sealed.isEmpty)
    XCTAssertTrue(host.pinned.isEmpty)
  }

  func testAHitInsideKeepsTheImageAndMapsUntilItLeaves() {
    let host = Host()
    let point = host.hooks.pointee.register(.tracepoint)!
    var client = Client(host)
    let resource = client.probeResource()
    let map = client.memory(bytes: 4096)
    let made = client.attach(
      resource: resource, hook: .tracepoint, point: point,
      image: signedImage(host, hook: .tracepoint, point: point, maps: [array]), maps: [map.name])
    XCTAssertEqual(made.status, 0)
    let entered = hit(host, point) {
      client.close(made.first)
      host.tick()
      // No new hit enters, and nothing the running hit uses is released.
      XCTAssertNil(self.hit(host, point))
      XCTAssertEqual(host.sealed.count, 1)
      XCTAssertEqual(host.pinned.count, 1)
      XCTAssertEqual(host.probes.pointee.pendingCount, 1)
    }
    XCTAssertNotNil(entered)
    host.tick()
    XCTAssertTrue(host.sealed.isEmpty)
    XCTAssertTrue(host.pinned.isEmpty)
    XCTAssertEqual(host.probes.pointee.pendingCount, 0)
  }

  func testAttachingNeedsTheProbeResource() {
    let host = Host()
    let point = host.hooks.pointee.register(.tracepoint)!
    var client = Client(host)
    let image = signedImage(host, hook: .tracepoint, point: point)
    let debug = client.install(host.debug, rights: TarwinRights.transfer | TarwinRights.inspect)
    let blind = client.install(host.probe, rights: TarwinRights.transfer)
    let other = client.memory(bytes: 4096).name
    func attach(_ resource: UInt64) -> UInt64 {
      client.attach(resource: resource, hook: .tracepoint, point: point, image: image).status
    }
    XCTAssertEqual(attach(debug), status(4))
    XCTAssertEqual(attach(blind), status(4))
    XCTAssertEqual(attach(other), status(3))
    XCTAssertEqual(attach(0x7777), status(2))
    XCTAssertNil(hit(host, point))
    XCTAssertEqual(attach(client.probeResource()), 0)
  }

  func testFilterAttachingNeedsTheProbeAndNetworkResources() {
    let host = Host()
    var client = Client(host)
    let probe = client.probeResource()
    let network = client.networkResource()
    let debug = client.install(host.debug, rights: TarwinRights.transfer | TarwinRights.inspect)
    let blindNetwork = client.networkResource(inspect: false)
    let counterfeit = client.install(
      host.object(TarwinKind.resource, rights: ResourceDirectory.maximumRights),
      rights: TarwinRights.inspect)
    let memory = client.memory(bytes: 4096).name

    for hook in [ProbeHook.packet, .endpoint] {
      let point = host.hooks.pointee.register(hook)!
      let image = signedImage(host, hook: hook, point: point)
      let imageAccessesBeforeAuthority = host.userImageAccesses
      let standingChecksBeforeAuthority = host.imageStandingChecks
      func attach(resource: UInt64 = probe, network authority: UInt64) -> UInt64 {
        client.attach(
          resource: resource, hook: hook, point: point, image: image, network: authority).status
      }

      // The wire makes filter authority shape explicit before resolution: no
      // network word is malformed, while authority objects of the wrong kind
      // or without Inspect never reach image authentication.
      XCTAssertEqual(
        client.attach(resource: probe, hook: hook, point: point, image: image).status, status(1))
      XCTAssertEqual(attach(resource: debug, network: network), status(4))
      XCTAssertEqual(attach(network: debug), status(4))
      XCTAssertEqual(attach(network: blindNetwork), status(4))
      XCTAssertEqual(attach(network: counterfeit), status(4))
      XCTAssertEqual(attach(network: memory), status(3))
      XCTAssertEqual(attach(network: 0x7777), status(2))
      XCTAssertNil(hit(host, point))
      XCTAssertEqual(host.probes.pointee.probeCount, 0)
      XCTAssertTrue(host.sealed.isEmpty)
      XCTAssertEqual(host.userImageAccesses, imageAccessesBeforeAuthority)
      XCTAssertEqual(host.imageStandingChecks, standingChecksBeforeAuthority)

      let made = client.attach(
        resource: probe, hook: hook, point: point, image: image, network: network)
      XCTAssertEqual(made.status, 0)
      XCTAssertGreaterThan(host.userImageAccesses, imageAccessesBeforeAuthority)
      XCTAssertGreaterThan(host.imageStandingChecks, standingChecksBeforeAuthority)
      XCTAssertNotNil(hit(host, point))
      client.close(made.first)
      host.tick()
    }
  }

  func testOnlyAnImageSignedForThisKernelAndPointAttaches() {
    let host = Host()
    let point = host.hooks.pointee.register(.tracepoint)!
    let scheduler = host.hooks.pointee.register(.scheduler)!
    var client = Client(host)
    let resource = client.probeResource()
    func attach(_ image: [UInt8], hook: ProbeHook = .tracepoint, at: UInt64? = nil) -> UInt64 {
      client.attach(resource: resource, hook: hook, point: at ?? point, image: image).status
    }
    let good = signedImage(host, hook: .tracepoint, point: point)
    // Not signed, or changed after signing.
    XCTAssertEqual(attach(signedImage(host, hook: .tracepoint, point: point, signed: false)), status(4))
    var changed = good
    changed[0x1004] ^= 1
    XCTAssertEqual(attach(changed), status(4))
    // Signed, for another train, another point, or another family.
    XCTAssertEqual(
      attach(
        signedImage(
          host, hook: .tracepoint, point: point,
          train: ProbeTrainVersion(year: 26, month: 11, week: 3))), status(1))
    XCTAssertEqual(attach(signedImage(host, hook: .scheduler, point: scheduler)), status(1))
    XCTAssertEqual(attach(good, hook: .scheduler, at: scheduler), status(1))
    XCTAssertEqual(attach(good, at: 99), status(1))
    XCTAssertEqual(attach(good, hook: ProbeHook.scheduler), status(1))
    // The check is busy: nothing is decided and nothing is kept.
    host.standing = .busy
    XCTAssertEqual(attach(good), status(22))
    host.standing = nil
    XCTAssertNil(hit(host, point))
    XCTAssertTrue(host.sealed.isEmpty)
    XCTAssertEqual(attach(good), 0)
    // The point has its probe.
    XCTAssertEqual(attach(good), status(21))
  }

  func testTheMapsMustBeTheOnesTheImageDeclares() {
    let host = Host()
    let point = host.hooks.pointee.register(.tracepoint)!
    var client = Client(host)
    let resource = client.probeResource()
    let image = signedImage(host, hook: .tracepoint, point: point, maps: [array, ring])
    let first = client.memory(bytes: 4096)
    let second = client.memory(bytes: 4096)
    let small = client.memory(bytes: 64)
    let readOnly = client.memory(bytes: 4096, rights: TarwinRights.read | TarwinRights.duplicate)
    let again = client.install(first.object, rights: TarwinRights.defaultCreated)
    func attach(_ maps: [UInt64]) -> UInt64 {
      client.attach(resource: resource, hook: .tracepoint, point: point, image: image, maps: maps)
        .status
    }
    XCTAssertEqual(attach([first.name]), status(1))
    XCTAssertEqual(attach([first.name, first.name]), status(1))
    XCTAssertEqual(attach([first.name, again]), status(1))
    XCTAssertEqual(attach([first.name, small.name]), status(1))
    XCTAssertEqual(attach([first.name, readOnly.name]), status(4))
    XCTAssertEqual(attach([first.name, resource]), status(3))
    XCTAssertEqual(attach([first.name, 0x7777]), status(2))
    // Every refusal left nothing pinned and the point free.
    XCTAssertTrue(host.pinned.isEmpty)
    XCTAssertTrue(host.sealed.isEmpty)
    XCTAssertEqual(attach([first.name, second.name]), 0)
    XCTAssertEqual(host.pinned.count, 2)

    // The ring's counts and records are where its reader looks (PR-049).
    let word = hit(host, point)!
    let loaded = UnsafePointer<ProbeLoadedImage>(bitPattern: UInt(word))!.pointee
    guard case .ring(_, let head, let tail) = loaded.maps[1].map else { return XCTFail("no ring") }
    let memory = host.bytes(of: second.object).baseAddress!
    XCTAssertEqual(UnsafeRawPointer(head), UnsafeRawPointer(memory + KernelProbeSpace.ringHeadOffset))
    XCTAssertEqual(UnsafeRawPointer(tail), UnsafeRawPointer(memory + KernelProbeSpace.ringTailOffset))
  }

  func testTheWordsAndTheCallersMemoryAreChecked() {
    let host = Host()
    let point = host.hooks.pointee.register(.tracepoint)!
    var client = Client(host)
    let resource = client.probeResource()
    let network = client.networkResource()
    let image = signedImage(host, hook: .tracepoint, point: point)
    XCTAssertEqual(client.probes.call(TarwinCall.probeAttach, [resource, 1, point]).status, status(1))
    XCTAssertEqual(client.probes.call(TarwinCall.probeAttach + 1, []).status, status(10))
    func attach(_ words: [UInt64]) -> UInt64 {
      client.probes.call(TarwinCall.probeAttach, words).status
    }
    let at = Host.userBase + 64 * 8
    _ = client.attach(resource: resource, hook: .tracepoint, point: 99, image: image)
    let count = UInt64(image.count)
    XCTAssertEqual(attach([resource, 0, point, at, count, 0, 0, 0]), status(1))
    XCTAssertEqual(attach([resource, 12, point, at, count, 0, 0, 0]), status(1))
    XCTAssertEqual(attach([resource, 1, 0, at, count, 0, 0, 0]), status(1))
    XCTAssertEqual(attach([resource, 1, point, at, 10, 0, 0, 0]), status(1))
    XCTAssertEqual(attach([resource, 1, point, at, count, Host.userBase, 65, 0]), status(1))
    // Memory the caller cannot read.
    XCTAssertEqual(attach([resource, 1, point, 0x10, count, 0, 0, 0]), status(1))
    XCTAssertEqual(attach([resource, 1, point, at, count, 0x10, 1, 0]), status(1))
    // Network authority is part of the filter wire shape only: supplying it
    // for an observing hook is malformed before any object resolves.
    XCTAssertEqual(attach([resource, 1, point, at, count, 0, 0, network]), status(1))
    // An image larger than the kernel keeps.
    XCTAssertEqual(attach([resource, 1, point, at, 1 << 20, 0, 0, 0]), status(33))
    XCTAssertEqual(attach([resource, 1, point, at, count, 0, 0, 0]), 0)
  }

  func testAttachIsUnsupportedUntilEveryCPUHasAnInstructionMeter() {
    let host = Host(cpuCount: 2)
    // Only the high CPU has evidence: even one armed CPU is not admission
    // evidence for the exact two-CPU policy population.
    host.armedInstructionMeters = 2
    let point = host.hooks.pointee.register(.tracepoint)!
    var client = Client(host)
    let resource = client.probeResource()
    let image = signedImage(host, hook: .tracepoint, point: point)

    // Even a perfectly signed image is not executable evidence when one CPU
    // cannot enforce the signed instruction bound. The refusal precedes every
    // image-byte copy and the signature workspace, so neither attacker input
    // nor a busy verifier can confuse it.
    host.standing = .busy
    let imageAccessesBeforeMeter = host.userImageAccesses
    let standingChecksBeforeMeter = host.imageStandingChecks
    XCTAssertEqual(
      client.attach(resource: resource, hook: .tracepoint, point: point, image: image).status,
      status(10))
    XCTAssertNil(hit(host, point))
    XCTAssertEqual(host.probes.pointee.probeCount, 0)
    XCTAssertTrue(host.sealed.isEmpty)
    XCTAssertTrue(host.pinned.isEmpty)
    XCTAssertEqual(host.userImageAccesses, imageAccessesBeforeMeter)
    XCTAssertEqual(host.imageStandingChecks, standingChecksBeforeMeter)

    host.standing = nil
    host.armedInstructionMeters = 3
    XCTAssertEqual(
      client.attach(resource: resource, hook: .tracepoint, point: point, image: image).status, 0)
    XCTAssertGreaterThan(host.userImageAccesses, imageAccessesBeforeMeter)
    XCTAssertGreaterThan(host.imageStandingChecks, standingChecksBeforeMeter)
    XCTAssertNotNil(hit(host, point))
  }

  func testImageStorageMustGiveEverySlotAPageAlignedCanonicalVectorPage() {
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 32_768, alignment: 4096)
    defer { storage.deallocate() }
    XCTAssertTrue(KernelProbeSpace.validImageStorage(storage, probeSlots: 2))
    XCTAssertFalse(KernelProbeSpace.validImageStorage(storage, probeSlots: 0))
    XCTAssertTrue(
      KernelProbeSpace.validImageStorage(
        UnsafeMutableRawBufferPointer(rebasing: storage[0..<16_384]), probeSlots: 1))
    XCTAssertFalse(
      KernelProbeSpace.validImageStorage(
        UnsafeMutableRawBufferPointer(rebasing: storage[0..<16_383]), probeSlots: 1))

    // This slot length is not a whole number of pages, so a later slot of the
    // same length would begin inside a page rather than on its boundary.
    let straddling = UnsafeMutableRawBufferPointer.allocate(byteCount: 6_144, alignment: 4096)
    defer { straddling.deallocate() }
    XCTAssertFalse(KernelProbeSpace.validImageStorage(straddling, probeSlots: 1))

    let misalignedBase = UnsafeMutableRawBufferPointer(
      start: storage.baseAddress! + 1, count: 32_767)
    XCTAssertFalse(KernelProbeSpace.validImageStorage(misalignedBase, probeSlots: 1))
  }

  func testThePoolAndTheHandleTableBoundTheProbes() {
    let host = Host(probes: 2)
    var client = Client(host)
    let resource = client.probeResource()
    let points = (0..<3).map { _ in host.hooks.pointee.register(.tracepoint)! }
    func attach(_ point: UInt64) -> CallResult {
      client.attach(
        resource: resource, hook: .tracepoint, point: point,
        image: signedImage(host, hook: .tracepoint, point: point))
    }
    let first = attach(points[0])
    XCTAssertEqual(first.status, 0)
    XCTAssertEqual(attach(points[1]).status, 0)
    XCTAssertEqual(attach(points[2]).status, status(33))
    XCTAssertNil(hit(host, points[2]))
    // A closed probe's slot comes back after the read epoch.
    client.close(first.first)
    host.tick()
    host.tick()
    XCTAssertEqual(attach(points[2]).status, 0)

    // No room for the handle: the probe is detached again.
    let tight = Host()
    let point = tight.hooks.pointee.register(.tracepoint)!
    var full = Client(tight, handles: 1)
    let only = full.probeResource()
    XCTAssertEqual(
      full.attach(
        resource: only, hook: .tracepoint, point: point,
        image: signedImage(tight, hook: .tracepoint, point: point)
      ).status, status(33))
    tight.tick()
    XCTAssertNil(hit(tight, point))
    XCTAssertTrue(tight.sealed.isEmpty)
    XCTAssertEqual(tight.probes.pointee.probeCount, 0)
  }
}
