import LibTesseraNative
import LibTesseraTarwin
import Synchronization
import TarwinABI
import Testing

// Probe attachment (Tarwin.md section 27.4) against the kernel's attachment
// authority, image parser and manifest matching, on each instruction set's
// calling convention. See InstrumentKernel.swift for what is the kernel's
// and what stands in for hardware.

private func onEveryISA(
  _ body: (inout LibTessera<InstrumentGate>, InstrumentWorld) throws -> Void
) rethrows {
  for (isa, architecture) in [(CallISA.aarch64, 1), (.x64, 2), (.rv64, 3)] {
    let world = InstrumentWorld(architecture: .init(rawValue: UInt8(architecture))!)
    var tessera = LibTessera(gate: InstrumentGate(isa: isa, world: world))
    try body(&tessera, world)
  }
}

private func refused<T>(_ body: () throws -> T) -> Bool {
  do {
    _ = try body()
    return false
  } catch { return true }
}

private let ringMap: (kind: UInt8, capacity: UInt64, elementSize: UInt64) = (4, 64, 32)
private let arrayMap: (kind: UInt8, capacity: UInt64, elementSize: UInt64) = (1, 16, 8)

@Suite struct ProbeKernelTests {
  @Test func aSignedProbeAttachesToItsDeclaredHookWithItsDeclaredMaps() throws {
    try onEveryISA { tessera, world in
      let probe = Handle(raw: world.resource(.probe))
      let maps = [
        Handle(raw: world.map(kind: ringMap.kind, capacity: ringMap.capacity, elementSize: ringMap.elementSize)),
        Handle(raw: world.map(kind: arrayMap.kind, capacity: arrayMap.capacity, elementSize: arrayMap.elementSize)),
      ]
      let image = world.image(hook: 4, point: 44, maps: [ringMap, arrayMap])
      let attached = try image.withUnsafeBytes { bytes in
        try maps.withUnsafeBufferPointer { maps in
          try tessera.probeAttach(probe: probe, image: bytes, hook: .scheduler, point: 44, maps: maps)
        }
      }
      #expect(world.attachedImage(at: 44) && world.pinnedMaps.count == 2)
      #expect(world.isProbe(attached.raw))

      // It stays attached until the last handle is closed.
      let second = Handle(raw: world.duplicate(attached.raw))
      try tessera.handleClose(attached)
      #expect(world.attachedImage(at: 44))
      try tessera.handleClose(second)
      #expect(world.attachedCount == 0 && world.pinnedMaps.isEmpty && world.pinnedImages.isEmpty)
    }
  }

  @Test func aProbeWithNoMapsAttaches() throws {
    try onEveryISA { tessera, world in
      let probe = Handle(raw: world.resource(.probe))
      let image = world.image(hook: 1, point: 9, maps: [])
      _ = try image.withUnsafeBytes { bytes in
        try tessera.probeAttach(
          probe: probe, image: bytes, hook: .tracepoint, point: 9,
          maps: UnsafeBufferPointer(start: nil, count: 0))
      }
      #expect(world.attachedImage(at: 9))
    }
  }

  @Test func anAttachmentThatDiffersFromTheSignedDeclarationIsRefused() throws {
    try onEveryISA { tessera, world in
      let probe = Handle(raw: world.resource(.probe))
      let ring = Handle(raw: world.map(kind: ringMap.kind, capacity: ringMap.capacity, elementSize: ringMap.elementSize))
      let array = Handle(raw: world.map(kind: arrayMap.kind, capacity: arrayMap.capacity, elementSize: arrayMap.elementSize))
      let image = world.image(hook: 4, point: 44, maps: [ringMap, arrayMap])
      func attach(
        _ tessera: inout LibTessera<InstrumentGate>, _ image: [UInt8], resource: Handle,
        hook: ProbeHook = .scheduler, point: UInt64 = 44, maps: [Handle]
      ) -> Bool {
        image.withUnsafeBytes { bytes in
          maps.withUnsafeBufferPointer { maps in
            (try? tessera.probeAttach(
              probe: resource, image: bytes, hook: hook, point: point, maps: maps)) != nil
          }
        }
      }
      // Another hook family, another point, maps in another order, a map
      // too few, a map of another shape.
      #expect(!attach(&tessera, image, resource: probe, hook: .block, maps: [ring, array]))
      #expect(!attach(&tessera, image, resource: probe, point: 45, maps: [ring, array]))
      #expect(!attach(&tessera, image, resource: probe, maps: [array, ring]))
      #expect(!attach(&tessera, image, resource: probe, maps: [ring]))
      let wider = Handle(raw: world.map(kind: 1, capacity: 32, elementSize: 8))
      #expect(!attach(&tessera, image, resource: probe, maps: [ring, wider]))
      // A handle that is no map, and a resource that is not `Probe`.
      #expect(!attach(&tessera, image, resource: probe, maps: [ring, Handle(raw: world.event())]))
      #expect(!attach(&tessera, image, resource: Handle(raw: world.resource(.debug)), maps: [ring, array]))
      #expect(!attach(&tessera, image, resource: Handle(raw: world.counterfeitResource()), maps: [ring, array]))
      // An image nobody signed, and a signed image changed afterwards.
      let unsigned = world.image(hook: 4, point: 44, maps: [ringMap], sign: false)
      #expect(!attach(&tessera, unsigned, resource: probe, maps: [ring]))
      var changed = image
      changed[0x1004] ^= 1
      #expect(!attach(&tessera, changed, resource: probe, maps: [ring, array]))
      #expect(world.attachedCount == 0 && world.pinnedMaps.isEmpty && world.pinnedImages.isEmpty)

      #expect(attach(&tessera, image, resource: probe, maps: [ring, array]))
      #expect(world.attachedCount == 1)
    }
  }

  @Test func anAttachmentThatCanNeverMatchIsRefusedBeforeTheKernel() throws {
    try onEveryISA { tessera, world in
      let probe = Handle(raw: world.resource(.probe))
      let ring = Handle(raw: world.map(kind: ringMap.kind, capacity: ringMap.capacity, elementSize: ringMap.elementSize))
      let image = world.image(hook: 1, point: 5, maps: [ringMap, ringMap])
      let before = world.entries
      image.withUnsafeBytes { bytes in
        let empty = UnsafeBufferPointer<Handle>(start: nil, count: 0)
        #expect(refused { try tessera.probeAttach(probe: probe, image: bytes, hook: .tracepoint, point: 0, maps: empty) })
        #expect(
          refused {
            try tessera.probeAttach(
              probe: probe, image: UnsafeRawBufferPointer(rebasing: bytes[0..<0]),
              hook: .tracepoint, point: 5, maps: empty)
          })
        [ring, ring].withUnsafeBufferPointer { twice in
          #expect(refused { try tessera.probeAttach(probe: probe, image: bytes, hook: .tracepoint, point: 5, maps: twice) })
        }
        [ring, Handle(raw: 0)].withUnsafeBufferPointer { maps in
          #expect(refused { try tessera.probeAttach(probe: probe, image: bytes, hook: .tracepoint, point: 5, maps: maps) })
        }
        let many = (0..<(ProbeLimits.maps + 1)).map { Handle(raw: UInt64($0) + 1) }
        many.withUnsafeBufferPointer { maps in
          #expect(refused { try tessera.probeAttach(probe: probe, image: bytes, hook: .tracepoint, point: 5, maps: maps) })
        }
      }
      #expect(world.entries == before && world.attachedCount == 0)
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
