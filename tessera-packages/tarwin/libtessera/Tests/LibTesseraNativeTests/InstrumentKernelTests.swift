import LibTesseraNative
import LibTesseraTarwin
import Synchronization
import TarwinABI
import Testing

// Probe attachment (Tarwin.md section 27.4) through the kernel's own
// provider for the call, its Probe objects, hook points, image parser and
// manifest matching, on each instruction set's calling convention. See
// ProbeKernel.swift for what is the kernel's and what stands in for a
// machine.

private func onEveryISA(
  _ body: (inout LibTessera<ProbeGate>, ProbeKernel) throws -> Void
) rethrows {
  for (isa, architecture) in [(CallISA.aarch64, 1), (.x64, 2), (.rv64, 3)] {
    let kernel = ProbeKernel(architecture: UInt8(architecture))
    var tessera = LibTessera(gate: ProbeGate(isa: isa, kernel: kernel))
    try body(&tessera, kernel)
  }
}

/// The error an attach is refused with; nil when it attaches.
private func refusal(
  _ tessera: inout LibTessera<ProbeGate>, _ image: [UInt8], resource: UInt64,
  hook: ProbeHook = .tracepoint, point: UInt64, maps: [UInt64], network: UInt64 = 0
) -> ErrorCode? {
  let handles = maps.map { Handle(raw: $0) }
  return image.withUnsafeBytes { bytes -> ErrorCode? in
    handles.withUnsafeBufferPointer { maps -> ErrorCode? in
      do {
        _ = try tessera.probeAttach(
          probe: Handle(raw: resource), image: bytes, hook: hook, point: point, maps: maps,
          network: Handle(raw: network))
        return nil
      } catch let error as TesseraError {
        return error.code
      } catch {
        Issue.record("an error the library does not throw: \(error)")
        return ErrorCode(rawValue: .max)
      }
    }
  }
}

private let tracepoint: UInt8 = 1
private let ringMap: ProbeKernel.MapShape = (4, 64, 32)
private let arrayMap: ProbeKernel.MapShape = (1, 16, 8)

@Suite struct ProbeKernelTests {
  @Test func aSignedProbeAttachesAndItsServiceReadsItsMaps() throws {
    try onEveryISA { tessera, kernel in
      let point = kernel.point(hook: tracepoint)
      let probe = Handle(raw: kernel.probeResource())
      let ringBytes = try #require(
        ProbeRingLayout.memoryBytes(
          capacity: ringMap.capacity, recordBytes: Int(ringMap.elementSize)))
      let ring = kernel.memory(bytes: ringBytes)
      let array = kernel.memory(bytes: 4096)
      let maps = [Handle(raw: ring.handle), Handle(raw: array.handle)]
      let image = kernel.image(hook: tracepoint, point: point, maps: [ringMap, arrayMap])
      #expect(!kernel.entered(point))
      let attached = try image.withUnsafeBytes { bytes in
        try maps.withUnsafeBufferPointer { maps in
          try tessera.probeAttach(
            probe: probe, image: bytes, hook: .tracepoint, point: point, maps: maps)
        }
      }
      #expect(kernel.attachedCount == 1 && kernel.pinnedMaps == 2 && kernel.sealedImages == 1)
      #expect(kernel.entered(point))

      // What the probe emits to its ring, the service reads from the
      // Memory object it passed, in order, without entering the kernel.
      guard
        var reader = ProbeRingReader(
          memory: ring.mapping, capacity: ringMap.capacity, recordBytes: Int(ringMap.elementSize))
      else {
        Issue.record("no reader")
        return
      }
      var out = [UInt8](repeating: 0, count: Int(ringMap.elementSize))
      #expect(reader.unread == 0)
      let entries = kernel.entries
      for lap in 0..<3 {
        for seed in 0..<Int(ringMap.capacity) {
          let record = (0..<out.count).map { UInt8(truncatingIfNeeded: lap &* 131 &+ seed &* 7 &+ $0) }
          #expect(kernel.emit(record, at: point, map: 0))
        }
        // The ring is full until the reader releases a slot.
        #expect(!kernel.emit(out, at: point, map: 0))
        for seed in 0..<Int(ringMap.capacity) {
          #expect(out.withUnsafeMutableBytes { reader.next(into: $0) } == .record)
          #expect(out == (0..<out.count).map { UInt8(truncatingIfNeeded: lap &* 131 &+ seed &* 7 &+ $0) })
        }
        #expect(out.withUnsafeMutableBytes { reader.next(into: $0) } == .empty)
      }
      #expect(reader.isValid && kernel.entries == entries)
      // An array map begins at the first byte of its Memory object.
      #expect(kernel.store(0x1122_3344_5566_7788, at: point, map: 1, index: 3))
      #expect(array.mapping.loadUnaligned(fromByteOffset: 24, as: UInt64.self) == 0x1122_3344_5566_7788)

      // It stays attached until the last handle is closed.
      let second = try tessera.handleDuplicate(attached, rights: .same)
      try tessera.handleClose(attached)
      kernel.tick()
      #expect(kernel.entered(point))
      try tessera.handleClose(second)
      kernel.tick()
      #expect(!kernel.entered(point))
      #expect(kernel.attachedCount == 0 && kernel.pinnedMaps == 0 && kernel.sealedImages == 0)
    }
  }

  @Test func filterAttachmentRequiresProbeAndNetworkAuthority() throws {
    try onEveryISA { tessera, kernel in
      for (rawHook, hook) in [(UInt8(9), ProbeHook.packetFilter), (UInt8(10), .endpointFilter)] {
        let point = kernel.point(hook: rawHook)
        let probe = kernel.probeResource()
        let network = kernel.networkResource()
        let image = kernel.image(hook: rawHook, point: point, maps: [])
        let before = kernel.entries

        // The library refuses an authority-shaped call that cannot be a
        // filter attachment before entering the kernel.
        #expect(
          refusal(&tessera, image, resource: probe, hook: hook, point: point, maps: [])
            == .invalidArgument)
        #expect(kernel.entries == before)

        // Probe authority alone, Network authority alone, the wrong second
        // singleton, a counterfeit or under-righted Network handle and a
        // non-resource second handle do not inspect the image as authority.
        #expect(
          refusal(
            &tessera, image, resource: kernel.debugResource(), hook: hook, point: point, maps: [],
            network: network) == .accessDenied)
        #expect(
          refusal(
            &tessera, image, resource: probe, hook: hook, point: point, maps: [],
            network: kernel.probeResource()) == .accessDenied)
        #expect(
          refusal(
            &tessera, image, resource: probe, hook: hook, point: point, maps: [],
            network: kernel.debugResource()) == .accessDenied)
        #expect(
          refusal(
            &tessera, image, resource: probe, hook: hook, point: point, maps: [],
            network: kernel.counterfeitResource()) == .accessDenied)
        #expect(
          refusal(
            &tessera, image, resource: probe, hook: hook, point: point, maps: [],
            network: kernel.networkResource(inspect: false)) == .accessDenied)
        #expect(
          refusal(
            &tessera, image, resource: probe, hook: hook, point: point, maps: [],
            network: kernel.event()) == .wrongType)
        #expect(kernel.attachedCount == 0 && !kernel.entered(point))

        let attached = try image.withUnsafeBytes { bytes in
          try tessera.probeAttach(
            probe: Handle(raw: probe), image: bytes, hook: hook, point: point,
            maps: UnsafeBufferPointer(start: nil, count: 0), network: Handle(raw: network))
        }
        #expect(kernel.entered(point))
        try tessera.handleClose(attached)
        kernel.tick()
        #expect(!kernel.entered(point) && kernel.attachedCount == 0)
      }
    }
  }

  @Test func observingProbeAttachmentRefusesNetworkAuthorityBeforeTheKernel() throws {
    try onEveryISA { tessera, kernel in
      let point = kernel.point(hook: tracepoint)
      let image = kernel.image(hook: tracepoint, point: point, maps: [])
      let before = kernel.entries
      #expect(
        refusal(
          &tessera, image, resource: kernel.probeResource(), point: point, maps: [],
          network: kernel.networkResource()) == .invalidArgument)
      #expect(kernel.entries == before)
    }
  }

  @Test func attachIsUnsupportedUntilEveryCPUHasAnInstructionMeter() throws {
    try onEveryISA { tessera, kernel in
      let point = kernel.point(hook: tracepoint)
      let image = kernel.image(hook: tracepoint, point: point, maps: [])

      // The machine composition cannot enforce a signed bound while one of
      // its two CPUs has no retired-instruction meter. Even with the
      // signature workspace busy, the refusal is the machine evidence rather
      // than verifier congestion.
      kernel.armedInstructionMeters = 1
      kernel.signatureWorkspaceBusy = true
      #expect(
        refusal(&tessera, image, resource: kernel.probeResource(), point: point, maps: [])
          == .unsupported)
      #expect(kernel.attachedCount == 0 && !kernel.entered(point))

      kernel.armedInstructionMeters = 3
      kernel.signatureWorkspaceBusy = false
      #expect(
        refusal(&tessera, image, resource: kernel.probeResource(), point: point, maps: []) == nil)
      #expect(kernel.entered(point))
    }
  }

  @Test func aProbeWithNoMapsAttaches() throws {
    try onEveryISA { tessera, kernel in
      let point = kernel.point(hook: tracepoint)
      #expect(
        refusal(
          &tessera, kernel.image(hook: tracepoint, point: point, maps: []),
          resource: kernel.probeResource(), point: point, maps: []) == nil)
      #expect(kernel.entered(point))
    }
  }

  @Test func anAttachmentThatDiffersFromTheSignedDeclarationIsRefused() throws {
    try onEveryISA { tessera, kernel in
      let point = kernel.point(hook: tracepoint)
      let other = kernel.point(hook: tracepoint)
      let scheduler = kernel.point(hook: 4)
      let probe = kernel.probeResource()
      let ring = kernel.memory(bytes: 128 + 64 * 32).handle
      let array = kernel.memory(bytes: 16 * 8).handle
      let image = kernel.image(hook: tracepoint, point: point, maps: [ringMap, arrayMap])

      // A point of another family, the family of another point, another
      // point of the same family, a point that does not exist.
      #expect(refusal(&tessera, image, resource: probe, point: scheduler, maps: [ring, array]) == .invalidArgument)
      #expect(
        refusal(&tessera, image, resource: probe, hook: .scheduler, point: point, maps: [ring, array])
          == .invalidArgument)
      #expect(refusal(&tessera, image, resource: probe, point: other, maps: [ring, array]) == .invalidArgument)
      #expect(refusal(&tessera, image, resource: probe, point: 99, maps: [ring, array]) == .invalidArgument)
      // A map too few, and a Memory object too small for the map declared
      // at its position.
      #expect(refusal(&tessera, image, resource: probe, point: point, maps: [ring]) == .invalidArgument)
      #expect(refusal(&tessera, image, resource: probe, point: point, maps: [array, ring]) == .invalidArgument)
      // A handle that is no Memory, and one the caller may not write.
      #expect(refusal(&tessera, image, resource: probe, point: point, maps: [ring, kernel.event()]) == .wrongType)
      let readOnly = kernel.memory(bytes: 4096, writable: false).handle
      #expect(refusal(&tessera, image, resource: probe, point: point, maps: [ring, readOnly]) == .accessDenied)
      // A resource that is not `Probe`, one boot never registered, the
      // resource without `Inspect`, and a handle that is no resource.
      #expect(
        refusal(&tessera, image, resource: kernel.debugResource(), point: point, maps: [ring, array])
          == .accessDenied)
      #expect(
        refusal(&tessera, image, resource: kernel.counterfeitResource(), point: point, maps: [ring, array])
          == .accessDenied)
      #expect(
        refusal(&tessera, image, resource: kernel.probeResource(inspect: false), point: point, maps: [ring, array])
          == .accessDenied)
      #expect(refusal(&tessera, image, resource: kernel.event(), point: point, maps: [ring, array]) == .wrongType)
      // An image the device key did not sign, and a signed image changed
      // afterwards.
      let unsigned = kernel.image(hook: tracepoint, point: point, maps: [ringMap, arrayMap], sign: false)
      #expect(refusal(&tessera, unsigned, resource: probe, point: point, maps: [ring, array]) == .accessDenied)
      #expect(
        refusal(&tessera, kernel.tampered(image), resource: probe, point: point, maps: [ring, array])
          == .accessDenied)
      // An image without its signature is some other bytes with the last
      // of them taken for one.
      let bare = Array(image.dropLast(ProbeLimits.signatureBytes))
      #expect(refusal(&tessera, bare, resource: probe, point: point, maps: [ring, array]) != nil)
      // Another attach holds the signature workspace: nothing is decided.
      kernel.signatureWorkspaceBusy = true
      #expect(refusal(&tessera, image, resource: probe, point: point, maps: [ring, array]) == .busy)
      kernel.signatureWorkspaceBusy = false
      #expect(kernel.attachedCount == 0 && kernel.pinnedMaps == 0 && kernel.sealedImages == 0)
      #expect(!kernel.entered(point))

      #expect(refusal(&tessera, image, resource: probe, point: point, maps: [ring, array]) == nil)
      #expect(kernel.attachedCount == 1 && kernel.entered(point))
    }
  }

  @Test func aHookPointHoldsOneProbeAndThePoolIsBounded() throws {
    try onEveryISA { tessera, kernel in
      let probe = Handle(raw: kernel.probeResource())
      let points = (0...ProbeKernel.probePool).map { _ in kernel.point(hook: tracepoint) }
      func attach(_ tessera: inout LibTessera<ProbeGate>, _ point: UInt64) throws -> Handle {
        let image = kernel.image(hook: tracepoint, point: point, maps: [])
        return try image.withUnsafeBytes { bytes in
          try tessera.probeAttach(
            probe: probe, image: bytes, hook: .tracepoint, point: point,
            maps: UnsafeBufferPointer(start: nil, count: 0))
        }
      }
      var held: [Handle] = []
      for point in points.dropLast() { held.append(try attach(&tessera, point)) }
      // The point already has a probe.
      #expect(throws: TesseraError(.alreadyExists, subsystem: .kernel)) {
        _ = try attach(&tessera, points[0])
      }
      // Every Probe object is in use.
      #expect(throws: TesseraError(.tooManyHandles, subsystem: .kernel)) {
        _ = try attach(&tessera, points[ProbeKernel.probePool])
      }
      // A closed probe's object returns to the pool after the read epoch.
      try tessera.handleClose(held[0])
      kernel.tick()
      kernel.tick()
      _ = try attach(&tessera, points[ProbeKernel.probePool])
      #expect(kernel.attachedCount == ProbeKernel.probePool)
    }
  }

  @Test func anAttachmentThatCanNeverMatchIsRefusedBeforeTheKernel() throws {
    try onEveryISA { tessera, kernel in
      let point = kernel.point(hook: tracepoint)
      let probe = kernel.probeResource()
      let ring = kernel.memory(bytes: 4096).handle
      let image = kernel.image(hook: tracepoint, point: point, maps: [ringMap, ringMap])
      let before = kernel.entries
      #expect(refusal(&tessera, image, resource: probe, point: 0, maps: []) == .invalidArgument)
      #expect(refusal(&tessera, [], resource: probe, point: point, maps: []) == .invalidArgument)
      // A buffer with room for a signature and no image.
      #expect(
        refusal(
          &tessera, Array(image.suffix(ProbeLimits.signatureBytes)), resource: probe, point: point,
          maps: []) == .invalidArgument)
      #expect(refusal(&tessera, image, resource: probe, point: point, maps: [ring, ring]) == .invalidArgument)
      #expect(refusal(&tessera, image, resource: probe, point: point, maps: [ring, 0]) == .invalidHandle)
      let many = (0..<(ProbeLimits.maps + 1)).map { UInt64($0) + 1 }
      #expect(refusal(&tessera, image, resource: probe, point: point, maps: many) == .invalidArgument)
      #expect(kernel.entries == before && kernel.attachedCount == 0)
    }
  }
}

@Suite struct ProbeRingReaderTests {
  private func record(_ seed: UInt64, bytes: Int) -> [UInt8] {
    (0..<bytes).map { UInt8(truncatingIfNeeded: seed &* 31 &+ UInt64($0) &* 7) }
  }

  private func reader(_ ring: KernelRing) -> ProbeRingReader? {
    ProbeRingReader(
      capacity: ring.shape.capacity, recordBytes: Int(ring.shape.elementSize),
      slots: UnsafeRawBufferPointer(ring.slots), head: ring.head, tail: ring.tail)
  }

  @Test func recordsArriveInOrderAndReleasingMakesRoom() throws {
    let ring = try #require(KernelRing(capacity: 64, recordBytes: 24))
    guard var reader = reader(ring) else {
      Issue.record("no reader")
      return
    }
    var out = [UInt8](repeating: 0, count: 24)
    #expect(out.withUnsafeMutableBytes { reader.next(into: $0) } == .empty)

    // Fill it; the kernel drops what does not fit.
    for seed in 0..<64 { #expect(ring.emit(record(UInt64(seed), bytes: 24))) }
    #expect(!ring.emit(record(999, bytes: 24)) && ring.dropped == 1)
    #expect(reader.unread == 64)

    // Many laps: every record is read once, in order, and each one read
    // gives the kernel a slot back.
    var next: UInt64 = 0
    var written: UInt64 = 64
    while next < 5_000 {
      #expect(out.withUnsafeMutableBytes { reader.next(into: $0) } == .record)
      #expect(out == record(next, bytes: 24))
      next += 1
      #expect(ring.released == next)
      #expect(ring.emit(record(written, bytes: 24)))
      written += 1
    }
    #expect(reader.consumed == next && reader.unread == 64 && ring.dropped == 1)
  }

  @Test func theReaderTakesWhatTheKernelsOwnConsumerTakes() throws {
    let mine = try #require(KernelRing(capacity: 128, recordBytes: 40))
    let theirs = try #require(KernelRing(capacity: 128, recordBytes: 40))
    guard var reader = reader(mine) else {
      Issue.record("no reader")
      return
    }
    var out = [UInt8](repeating: 0, count: 40)
    var state: UInt64 = 0x9e37_79b9
    var seed: UInt64 = 0
    var records = 0
    for _ in 0..<4_000 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      if state >> 33 & 3 != 0 {
        let bytes = record(seed, bytes: 40)
        seed += 1
        #expect(mine.emit(bytes) == theirs.emit(bytes))
      } else {
        let step = out.withUnsafeMutableBytes { reader.next(into: $0) }
        let (kind, taken) = theirs.kernelConsume()
        #expect((step == .record) == (kind == "record") && (step == .empty) == (kind == "empty"))
        if step == .record {
          #expect(out == taken)
          records += 1
        }
      }
      #expect(mine.released == theirs.released && mine.dropped == theirs.dropped)
    }
    #expect(records > 500 && mine.dropped > 0)
  }

  @Test func aCountThatContradictsTheRingAbandonsIt() throws {
    for bad in [UInt64(200), 0] {
      let ring = try #require(KernelRing(capacity: 64, recordBytes: 16))
      let twin = try #require(KernelRing(capacity: 64, recordBytes: 16))
      guard var reader = reader(ring) else {
      Issue.record("no reader")
      return
    }
      var out = [UInt8](repeating: 0, count: 16)
      for seed in 0..<3 {
        #expect(ring.emit(record(UInt64(seed), bytes: 16)) && twin.emit(record(UInt64(seed), bytes: 16)))
      }
      #expect(out.withUnsafeMutableBytes { reader.next(into: $0) } == .record)
      #expect(twin.kernelConsume().0 == "record")
      ring.corruptHead(bad)
      twin.corruptHead(bad)
      #expect(out.withUnsafeMutableBytes { reader.next(into: $0) } == .invalid)
      #expect(twin.kernelConsume().0 == "invalid")
      // Nothing is read again, even once the count looks right.
      ring.corruptHead(3)
      twin.corruptHead(3)
      #expect(out.withUnsafeMutableBytes { reader.next(into: $0) } == .invalid)
      #expect(twin.kernelConsume().0 == "invalid")
      #expect(!reader.isValid && reader.unread == 0 && ring.released == 1)
    }
  }

  @Test func aRingTheKernelWouldNotMakeIsNotRead() throws {
    let ring = try #require(KernelRing(capacity: 64, recordBytes: 16))
    func made(_ capacity: UInt64, _ recordBytes: Int, _ byteCount: Int) -> Bool {
      ProbeRingReader(
        capacity: capacity, recordBytes: recordBytes,
        slots: UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(ring.slots)[0..<byteCount]),
        head: ring.head, tail: ring.tail) != nil
    }
    #expect(made(64, 16, 1024))
    for (capacity, bytes) in [(UInt64(32), 16), (48, 16), (64, 0), (64, 8), (128, 8)] {
      // Whatever the kernel's map refuses to be, the reader refuses to read.
      let kernel = KernelRing(capacity: capacity, recordBytes: UInt64(bytes)) != nil
      #expect(made(capacity, bytes, 1024) == (kernel && Int(capacity) * bytes == 1024))
    }
    #expect(!made(64, 16, 1000))
    // A record buffer too small takes nothing.
    guard var reader = reader(ring) else {
      Issue.record("no reader")
      return
    }
    #expect(ring.emit(record(1, bytes: 16)))
    var small = [UInt8](repeating: 0, count: 8)
    #expect(small.withUnsafeMutableBytes { reader.next(into: $0) } == .invalid)
    #expect(ring.released == 0 && reader.isValid)
  }
}
