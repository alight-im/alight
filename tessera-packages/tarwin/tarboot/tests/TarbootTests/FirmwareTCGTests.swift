import TarwinBoot
import Testing

@testable import Tarboot

#if arch(arm64) || (arch(x86_64) && TARBOOT_EFI_PE_COFF)
  private typealias Capability = @convention(c) (UnsafeRawPointer, UnsafeMutableRawPointer) -> UInt
  // Only this test uses these pointers, all within the nested table borrows.
  nonisolated(unsafe) private var tcgInstance: UnsafeRawPointer?
  nonisolated(unsafe) private var failAt: UInt8 = 0
  nonisolated(unsafe) private var calls: [UInt8] = []

  @Test func firmwareConfigurationTablesUseCheckedExtents() {
    let count = 4097
    var tables = [UInt64](repeating: 0, count: count * 3)
    tables[(count - 1) * 3] = 0x41a5_f19c_b1b6_21d5
    tables[(count - 1) * 3 + 1] = 0xe0aa_692c_15d9_0b83
    tables[(count - 1) * 3 + 2] = 0x8000
    var system = [UInt64](repeating: 0, count: 15)
    tables.withUnsafeBytes { entries in
      system.withUnsafeMutableBytes { header in
        header.storeBytes(of: entries.baseAddress!, toByteOffset: 112, as: UnsafeRawPointer.self)
        header.storeBytes(of: UInt(count), toByteOffset: 104, as: UInt.self)
        #expect(tableLocations(header.baseAddress!)?.deviceTree == 0x8000)
        header.storeBytes(of: UInt(Int.max / 24) + 1, toByteOffset: 104, as: UInt.self)
        #expect(tableLocations(header.baseAddress!) == nil)
      }
    }
  }

  private struct CaptureFixture {
    let protocolTable: UnsafeRawPointer
    let firmwareLog: UnsafeMutableRawPointer
    let storage: UnsafeMutableRawPointer
    let archive: UnsafeMutableRawPointer
    let kernel: UnsafeMutableRawPointer
    let capture: UnsafeMutableRawPointer
    var maps = 0
    var exits = 0
  }

  // The C callbacks borrow this fixture only for the duration of this test.
  nonisolated(unsafe) private var captureFixture: UnsafeMutablePointer<CaptureFixture>?

  @Test func capturedLogSurvivesRejectedAliasedExit() {
    let log = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    let storage = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
    let archiveMemory = UnsafeMutableRawPointer.allocate(byteCount: 12288, alignment: 4096)
    let kernelMemory = UnsafeMutableRawPointer.allocate(byteCount: 16384, alignment: 4096)
    let captureMemory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      log.deallocate(); storage.deallocate(); archiveMemory.deallocate()
      kernelMemory.deallocate(); captureMemory.deallocate()
    }
    log.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
    storage.initializeMemory(as: UInt8.self, repeating: 0xa5, count: 8192)
    let spec = Array("Spec ID Event03".utf8) + [0] + [0,0,0,0,0,2,0,2,1,0,0,0,11,0,32,0,0]
    let source = UnsafeMutableRawBufferPointer(start: log, count: 4096)
    source[4] = 3
    source[28] = UInt8(spec.count)
    for i in spec.indices { source[32 + i] = spec[i] }
    let event = 32 + spec.count
    source[event] = 8
    source[event + 4] = 13
    source[event + 8] = 1
    source[event + 12] = 11
    log.storeBytes(of: UInt64(1), toByteOffset: 2048, as: UInt64.self)
    let capability: Capability = { _, raw in
      let b = UnsafeMutableRawBufferPointer(start: raw, count: 36)
      for i in 1...4 { b[i] = 1 }
      b[8] = 2; b[12] = 2; b[16] = 1; b[32] = 2
      return 0
    }
    let getLog: FirmwareTCG.GetLog = { _, _, base, last, truncated in
      guard let fixture = captureFixture else { return 1 }
      base.pointee = UInt64(UInt(bitPattern: fixture.pointee.firmwareLog))
      last.pointee = base.pointee + 65
      truncated.pointee = 0
      return 0
    }
    let extend: HashLogExtend = { _, _, _, _, _ in 0 }
    let locate: LocateProtocol = { guid, _, result in
      guard guid.loadUnaligned(as: UInt64.self) == 0x42be_7455_607f_766c,
        guid.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == 0x0f72_b26d_d7e4_0b93,
        let fixture = captureFixture
      else { return 1 }
      result.pointee = fixture.pointee.protocolTable
      return 0
    }
    let allocate: @convention(c) (UInt32, UInt32, UInt, UnsafeMutablePointer<UInt64>) -> UInt = {
      _, _, count, address in
      guard (1...4).contains(count), let fixture = captureFixture else { return 1 }
      let memory: UnsafeMutableRawPointer
      switch count {
      case 1: memory = fixture.pointee.capture
      case 2: memory = fixture.pointee.storage
      case 3: memory = fixture.pointee.archive
      default: memory = fixture.pointee.kernel
      }
      address.pointee = UInt64(UInt(bitPattern: memory))
      return 0
    }
    let release: @convention(c) (UInt64, UInt) -> UInt = { _, _ in 0 }
    let getMap: @convention(c) (
      UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer, UnsafeMutablePointer<UInt>,
      UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt32>
    ) -> UInt = { size, buffer, key, stride, version in
      guard size.pointee >= 40, let fixture = captureFixture else { return 1 }
      fixture.pointee.maps += 1
      buffer.initializeMemory(as: UInt8.self, repeating: 0, count: 40)
      buffer.storeBytes(of: UInt64(4), as: UInt64.self)
      buffer.storeBytes(of: UInt64(UInt(bitPattern: fixture.pointee.firmwareLog)), toByteOffset: 8, as: UInt64.self)
      buffer.storeBytes(of: UInt64(1), toByteOffset: 24, as: UInt64.self)
      buffer.storeBytes(of: UInt64(8), toByteOffset: 32, as: UInt64.self)
      size.pointee = 40; key.pointee = 1; stride.pointee = 40; version.pointee = 1
      return 0
    }
    let exit: @convention(c) (UnsafeRawPointer, UInt) -> UInt = { _, _ in
      guard let fixture = captureFixture else { return 1 }
      fixture.pointee.exits += 1
      return 0
    }
    var tcg = [UInt64](repeating: 0, count: 3)
    var boot = [UInt64](repeating: 0, count: 41)
    var system = [UInt64](repeating: 0, count: 15)
    var tables: [UInt64] = [
      0x41a5_f19c_b1b6_21d5, 0xe0aa_692c_15d9_0b83, 1,
      0x4254_30e2_1e2e_d096, 0x2523_f8be_3b86_89bd, UInt64(UInt(bitPattern: log)) + 2048,
    ]
    tcg.withUnsafeMutableBytes { t in
      boot.withUnsafeMutableBytes { b in
        tables.withUnsafeMutableBytes { entries in
          system.withUnsafeMutableBytes { s in
            t.storeBytes(of: capability, as: Capability.self)
            t.storeBytes(of: getLog, toByteOffset: 8, as: FirmwareTCG.GetLog.self)
            t.storeBytes(of: extend, toByteOffset: 16, as: HashLogExtend.self)
            b.storeBytes(of: allocate, toByteOffset: 40, as: type(of: allocate))
            b.storeBytes(of: release, toByteOffset: 48, as: type(of: release))
            b.storeBytes(of: getMap, toByteOffset: 56, as: type(of: getMap))
            b.storeBytes(of: exit, toByteOffset: 232, as: type(of: exit))
            b.storeBytes(of: locate, toByteOffset: 320, as: LocateProtocol.self)
            header(b, 0x5652_4553_544f_4f42)
            s.storeBytes(of: b.baseAddress!, toByteOffset: 96, as: UnsafeMutableRawPointer.self)
            s.storeBytes(of: UInt(2), toByteOffset: 104, as: UInt.self)
            s.storeBytes(of: entries.baseAddress!, toByteOffset: 112, as: UnsafeMutableRawPointer.self)
            header(s, 0x5453_5953_2049_4249)
            var fixture = CaptureFixture(
              protocolTable: UnsafeRawPointer(t.baseAddress!), firmwareLog: log, storage: storage,
              archive: archiveMemory, kernel: kernelMemory, capture: captureMemory)
            withUnsafeMutablePointer(to: &fixture) { fixturePointer in
              captureFixture = fixturePointer
              defer { captureFixture = nil }
              var map = [UInt64](repeating: 0, count: 8)
              var regions = [FirmwareRegion.empty]
              map.withUnsafeMutableBytes { raw in
                regions.withUnsafeMutableBufferPointer { view in
                  guard var fw = FirmwareBootServices(image: s.baseAddress!, system: s.baseAddress!),
                    let pages = fw.reserveLoaderPages(1),
                    let handoff = fw.reserveLoaderPages(2),
                    let archivePages = fw.reserveLoaderPages(3),
                    let kernelPages = fw.reserveLoaderPages(4) else {
                    Issue.record("invalid firmware fixture")
                    return
                  }
                  let beforeHandoff = Array(UnsafeRawBufferPointer(start: storage, count: 8192))
                  let handedOff = writeHandoff(
                    emptyBootInfo(), regions: UnsafeBufferPointer(view), storage: handoff,
                    archive: handoff, archiveBytes: 1, kernel: kernelPages)
                  #expect(!handedOff)
                  #expect(Array(UnsafeRawBufferPointer(start: storage, count: 8192)) == beforeHandoff)
                  let owned = [
                    FirmwareRegion(base: 4096, length: 4096, type: 0, attributes: 8),
                    FirmwareRegion(base: 8192, length: 4096, type: 6, attributes: 8),
                    FirmwareRegion(base: handoff.base, length: handoff.length, type: 2, attributes: 8),
                    FirmwareRegion(base: archivePages.base, length: archivePages.length, type: 2, attributes: 8),
                    FirmwareRegion(base: kernelPages.base, length: kernelPages.length, type: 2, attributes: 8),
                    FirmwareRegion(base: pages.base, length: pages.length, type: 2, attributes: 8),
                    FirmwareRegion(base: UInt64(UInt(bitPattern: log)), length: 4096, type: 4, attributes: 8),
                  ].sorted { $0.base < $1.base }
                  var info = emptyBootInfo()
                  info.year = 26; info.month = 11; info.week = 1; info.rsdp = 4096
                  info.uefiTable = 8192
                  info.logAddress = UInt64(UInt(bitPattern: log)); info.logSize = 64
                  info.kernelVirtual = 0xffff_8000_0000_0000
                  info.kernelPhysical = kernelPages.base
                  let fixed = DebugQEMUFixedGeneration(low: 1, high: 2)!
                  let handoffBase = handoff.base
                  let archiveBase = archivePages.base
                  let kernelBase = kernelPages.base
                  owned.withUnsafeBufferPointer { regions in
                    let short = writeHandoff(info, regions: regions, storage: handoff,
                      archive: archivePages, archiveBytes: 1, kernel: kernelPages, mapCapacity: 31)
                    #expect(!short)
                    var invalid = info
                    invalid.month = 0
                    let invalidInfo = writeHandoff(invalid, regions: regions, storage: handoff,
                      archive: archivePages, archiveBytes: 1, kernel: kernelPages)
                    let invalidDebug = writeHandoff(info, regions: regions, storage: handoff,
                      archive: archivePages, archiveBytes: 1, kernel: kernelPages, debugFixedGeneration: fixed)
                    #expect(!invalidInfo && !invalidDebug)
                    for address in [handoffBase, archiveBase, kernelBase, UInt64(4096)] {
                      var badLog = info
                      badLog.logAddress = address
                      let result = writeHandoff(badLog, regions: regions, storage: handoff,
                        archive: archivePages, archiveBytes: 1, kernel: kernelPages)
                      #expect(!result)
                    }
                    #expect(Array(UnsafeRawBufferPointer(start: storage, count: 8192)) == beforeHandoff)
                    let normal = writeHandoff(info, regions: regions, storage: handoff,
                      archive: archivePages, archiveBytes: 1, kernel: kernelPages)
                    #expect(normal)
                    let block = UnsafeRawBufferPointer(start: storage, count: 4096)
                    let handoffMap = UnsafeRawBufferPointer(start: storage.advanced(by: 4096), count: 4096)
                    #expect(readHandoff(block: block, at: handoffBase, map: handoffMap,
                      at: handoffBase + 4096) != nil)
                    info.security = 2
                    let debug = writeHandoff(info, regions: regions, storage: handoff,
                      archive: archivePages, archiveBytes: 1, kernel: kernelPages, debugFixedGeneration: fixed)
                    #expect(debug)
                    #expect(readFixedDebugQEMUHandoff(block: block, at: handoffBase, map: handoffMap,
                      at: handoffBase + 4096)?.generation == fixed)
                    #expect(readHandoff(block: block, at: handoffBase, map: handoffMap,
                      at: handoffBase + 4096) == nil)
                  }
                  // Panic evidence through the public composition (BO-081): the
                  // region publishes with the map's panic-record type, offset
                  // 208 names exactly its base or zero, and every refusal is
                  // atomic.
                  let panicMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
                  defer { panicMemory.deallocate() }
                  let panicBase = UInt64(UInt(bitPattern: panicMemory.baseAddress!))
                  var withPanic = owned
                  withPanic.append(FirmwareRegion(base: panicBase, length: 4096, type: 2, attributes: 8))
                  withPanic.sort { $0.base < $1.base }
                  withPanic.withUnsafeBufferPointer { regions in
                    info.security = 1
                    var committed = info
                    committed.panicRecord = panicBase
                    let published = writeHandoff(committed, regions: regions, storage: handoff,
                      archive: archivePages, archiveBytes: 1, kernel: kernelPages,
                      panicRecord: KernelPhysicalAllocation(base: panicBase, length: 4096))
                    #expect(published)
                    let publishedMap = UnsafeRawBufferPointer(start: storage.advanced(by: 4096), count: 4096)
                    var typed = false
                    for index in 0..<128 {
                      let at = index * 32
                      guard at + 32 <= publishedMap.count else { break }
                      let base = publishedMap.loadUnaligned(fromByteOffset: at, as: UInt64.self)
                      let length = publishedMap.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self)
                      if base == panicBase, length == 4096 {
                        #expect(publishedMap[at + 16] == 9)
                        typed = true
                      }
                      if base <= panicBase, panicBase + 4096 <= base + length, length > 4096 {
                        #expect(publishedMap[at + 16] != 0)
                      }
                    }
                    #expect(typed)
                    let readBack = readHandoff(block: UnsafeRawBufferPointer(start: storage, count: 4096),
                      at: handoffBase, map: publishedMap, at: handoffBase + 4096)
                    #expect(readBack?.panicRecord == panicBase)

                    for index in 0..<8192 { storage.storeBytes(of: UInt8(0xa5), toByteOffset: index, as: UInt8.self) }
                    let pristine = Array(UnsafeRawBufferPointer(start: storage, count: 8192))
                    func refused(_ bootInfo: BootInfo, _ panic: KernelPhysicalAllocation?) -> Bool {
                      for index in 0..<8192 { storage.storeBytes(of: UInt8(0xa5), toByteOffset: index, as: UInt8.self) }
                      let result = writeHandoff(bootInfo, regions: regions, storage: handoff,
                        archive: archivePages, archiveBytes: 1, kernel: kernelPages,
                        panicRecord: panic)
                      return !result && Array(UnsafeRawBufferPointer(start: storage, count: 8192)) == pristine
                    }
                    // Offset 208 without the region, or naming memory outside
                    // it, is not panic evidence.
                    #expect(refused(committed, nil))
                    var foreign = info
                    foreign.panicRecord = panicBase + 4096
                    #expect(refused(foreign, KernelPhysicalAllocation(base: panicBase, length: 4096)))
                    // The region never shares a byte with another published object.
                    #expect(refused(committed, KernelPhysicalAllocation(base: kernelBase, length: 4096)))
                    #expect(refused(committed, KernelPhysicalAllocation(base: panicBase - 2048, length: 4096)))
                  }
                  // A region firmware memory does not owe this loader is no
                  // region at all.
                  owned.withUnsafeBufferPointer { regions in
                    var committed = info
                    committed.panicRecord = panicBase
                    let unpublished = writeHandoff(committed, regions: regions, storage: handoff,
                      archive: archivePages, archiveBytes: 1, kernel: kernelPages,
                      panicRecord: KernelPhysicalAllocation(base: panicBase, length: 4096))
                    #expect(!unpublished)
                  }
                  var archive: UInt8 = 1
                  let measured = withUnsafeBytes(of: &archive) { input in
                    fw.measureBootSet(input, configuration: input)
                  }
                  #expect(measured)
                  guard let pending = fw.captureEventLog(storage: pages, map: raw, into: &view) else {
                    Issue.record("firmware log capture failed")
                    return
                  }
                  _ = consume pending
                  let before = Array(UnsafeRawBufferPointer(start: captureMemory, count: 4096))
                  let alias = UnsafeMutableRawBufferPointer(start: captureMemory, count: 80)
                  var seed = [UInt8](repeating: 0xa5, count: 64)
                  let scratchRejected = seed.withUnsafeMutableBytes { fw.readBootSeed(into: $0, scratch: alias) }
                  #expect(!scratchRejected)
                  #expect(seed.allSatisfy { $0 == 0xa5 })
                  let outputRejected = fw.readBootSeed(into: .init(start: storage, count: 64), scratch: raw)
                  #expect(!outputRejected)
                  if let placed = fw.reserveImage(count: 1, alignment: 4096,
                    positions: KernelPositions(
                      region: 0xffff_8000_0000_0000..<0xffff_8000_4000_0000, spacing: 4096)!,
                    map: alias, into: &view) {
                    _ = consume placed
                    Issue.record("aliased RNG map accepted after log capture")
                  }
                  if case .preflightFailure = fw.finish(map: alias, into: &view) {} else {
                    Issue.record("aliased map accepted after log capture")
                  }
                  #expect(Array(UnsafeRawBufferPointer(start: captureMemory, count: 4096)) == before)
                  #expect(fixturePointer.pointee.maps == 1)
                  #expect(fixturePointer.pointee.exits == 0)
                }
              }
            }
          }
        }
      }
    }
  }

  @Test func firmwareLogStorageRejectsScratchAliasingAndOverflow() {
    let pointer = UnsafeRawPointer(bitPattern: 0x2000)
    #expect(disjointFirmwareStorage(0x1000, 0x1000, pointer, 32))
    #expect(!disjointFirmwareStorage(0x1000, 0x1001, pointer, 32))
    #expect(!disjointFirmwareStorage(0x1000, 0x1000, .init(bitPattern: 0x0fff), 2))
    #expect(!disjointFirmwareStorage(UInt64.max - 3, 4, pointer, 32))
    #expect(!disjointFirmwareStorage(0x1000, 0x1000, .init(bitPattern: UInt.max - 3), 4))
    #expect(disjointFirmwareStorage(0x1000, 0x1000, nil, 0))
    var mapBytes = [UInt8](repeating: 0, count: 64)
    let regions = [FirmwareRegion.empty]
    mapBytes.withUnsafeMutableBytes { map in
      regions.withUnsafeBufferPointer { regionView in
        let mapBase = UInt64(UInt(bitPattern: map.baseAddress!))
        let regionBase = UInt64(UInt(bitPattern: regionView.baseAddress!))
        #expect(!disjointFirmwareLogBuffers(base: mapBase, length: 64, map: map, regions: regionView))
        #expect(!disjointFirmwareLogBuffers(
          base: regionBase, length: UInt64(MemoryLayout<FirmwareRegion>.stride),
          map: map, regions: regionView))
        #expect(disjointFirmwareLogBuffers(base: 0x1000, length: 64, map: map, regions: regionView))
      }
    }
  }

  @Test func firmwareLogViewIsBoundedByTheReservedOutput() {
    let length = (16 << 20) + 4096
    let memory = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 4096)
    defer { memory.deallocate() }
    let base = UInt64(UInt(bitPattern: memory))
    var regions = [FirmwareRegion(base: base, length: UInt64(length), type: 4, attributes: 0)]
    regions.withUnsafeBufferPointer { map in
      #expect(logView(base, map: map, maximum: UInt64(length))?.count == length)
      #expect(logView(base, map: map, maximum: 4096)?.count == 4096)
      #expect(logView(base + UInt64(length - 16), map: map, maximum: 4096)?.count == 16)
    }
    regions[0] = FirmwareRegion(base: base, length: UInt64(length), type: 7, attributes: 0)
    regions.withUnsafeBufferPointer { map in
      #expect(logView(base, map: map, maximum: UInt64(length)) == nil)
    }
  }

  @Test func truncatedOrInvalidLogIsRejected() {
    let truncated: FirmwareTCG.GetLog = { _, format, base, last, flag in
      precondition(format == 2)
      base.pointee = 0x4000
      last.pointee = 0x4100
      flag.pointee = 1
      return 0
    }
    let invalid: FirmwareTCG.GetLog = { _, _, base, last, flag in
      base.pointee = 0x8000
      last.pointee = 0x7000
      flag.pointee = 0
      return 0
    }
    let failed: FirmwareTCG.GetLog = { _, _, _, _, _ in 1 }
    let valid: FirmwareTCG.GetLog = { _, _, base, last, flag in
      base.pointee = 0x4000
      last.pointee = 0x4100
      flag.pointee = 0
      return 0
    }
    let extend: HashLogExtend = { _, _, _, _, _ in
      preconditionFailure("readback cannot extend PCRs")
    }
    var table = [UInt64](repeating: 0, count: 3)
    table.withUnsafeMutableBytes { b in
      let tcg = FirmwareTCG(instance: b.baseAddress!, extend: extend)
      for method in [truncated, invalid, failed] {
        b.storeBytes(of: method, toByteOffset: 8, as: FirmwareTCG.GetLog.self)
        #expect(tcg.logExtent() == nil)
      }
      b.storeBytes(of: valid, toByteOffset: 8, as: FirmwareTCG.GetLog.self)
      #expect(tcg.logExtent()?.1 == 0x4100)
    }
  }

  @Test func measuredBootStopsOnAmbiguousStatus() {
    let capability: Capability = { _, raw in
      precondition(raw.load(as: UInt8.self) == 36)
      let b = UnsafeMutableRawBufferPointer(start: raw, count: 36)
      for i in 1...4 { b[i] = 1 }
      b[8] = 2
      b[12] = 2
      b[16] = 1
      b[32] = failAt == 1 ? 0 : 2
      return 0
    }
    let locate: LocateProtocol = { guid, key, out in
      precondition(key == nil && guid.load(as: UInt64.self) == 0x42be_7455_607f_766c)
      out.pointee = tcgInstance
      return 0
    }
    let extend: HashLogExtend = { _, flags, base, size, event in
      let pcr = event.load(fromByteOffset: 10, as: UInt8.self)
      let developerMode = "Tarwin developer mode"
      let label: String
      if size == 1 {
        // The archive and configuration fixtures are one byte holding their PCR.
        precondition(
          flags == 0
            && UnsafeRawPointer(bitPattern: UInt(base))!.load(as: UInt8.self) == pcr)
        label = pcr == 8 ? "Tarwin boot set" : "Tarwin boot configuration"
      } else {
        // The developer-mode statement is its own measured data (BO-077).
        precondition(
          flags == 0 && pcr == 9 && size == UInt64(developerMode.utf8.count)
            && UnsafeRawBufferPointer(
              start: UnsafeRawPointer(bitPattern: UInt(base)), count: developerMode.utf8.count
            ).elementsEqual(developerMode.utf8))
        label = developerMode
      }
      precondition(event.loadUnaligned(as: UInt32.self) == 18 + label.utf8.count)
      precondition(event.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == 14)
      precondition(event.loadUnaligned(fromByteOffset: 8, as: UInt16.self) == 1)
      precondition(event.loadUnaligned(fromByteOffset: 10, as: UInt32.self) == UInt32(pcr))
      precondition(event.loadUnaligned(fromByteOffset: 14, as: UInt32.self) == 13)
      let payload = UnsafeRawBufferPointer(start: event.advanced(by: 18), count: label.utf8.count)
      precondition(payload.elementsEqual(label.utf8))
      calls.append(pcr)
      return pcr == failAt ? (UInt(1) << 63) | 11 : 0  // EFI_VOLUME_FULL: PCR may already have changed
    }
    // Unused firmware calls required to bind a boot services view.
    let map:
      @convention(c) (
        UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer, UnsafeMutablePointer<UInt>,
        UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt32>
      ) -> UInt = { _, _, _, _, _ in
        preconditionFailure("firmware exit attempted after failed measurement")
      }
    let exit: @convention(c) (UnsafeRawPointer, UInt) -> UInt = { _, _ in 1 }
    var table = [UInt64](repeating: 0, count: 3)
    var boot = [UInt64](repeating: 0, count: 41)
    var system = [UInt64](repeating: 0, count: 15)
    table.withUnsafeMutableBytes { t in
      boot.withUnsafeMutableBytes { b in
        system.withUnsafeMutableBytes { s in
          t.storeBytes(of: capability, as: Capability.self)
          t.storeBytes(of: extend, toByteOffset: 16, as: HashLogExtend.self)
          tcgInstance = UnsafeRawPointer(t.baseAddress!)
          defer { tcgInstance = nil }
          b.storeBytes(of: map, toByteOffset: 56, as: type(of: map))
          b.storeBytes(of: exit, toByteOffset: 232, as: type(of: exit))
          b.storeBytes(of: locate, toByteOffset: 320, as: LocateProtocol.self)
          header(b, 0x5652_4553_544f_4f42)
          s.storeBytes(of: b.baseAddress!, toByteOffset: 96, as: UnsafeMutableRawPointer.self)
          header(s, 0x5453_5953_2049_4249)
          for failure: UInt8 in [0, 1, 8, 9] {
            calls = []
            failAt = failure
            guard var fw = FirmwareBootServices(image: s.baseAddress!, system: s.baseAddress!)
            else {
              Issue.record("invalid firmware fixture")
              return
            }
            var archive: UInt8 = 8
            var config: UInt8 = 9
            withUnsafeBytes(of: &archive) { a in
              withUnsafeBytes(of: &config) { c in
                let result = fw.measureBootSet(a, configuration: c)
                #expect(result == (failure == 0))
                let duplicate = fw.measureBootSet(a, configuration: c)
                #expect(!duplicate)
              }
            }
            #expect(calls == (failure == 1 ? [] : (failure == 8 ? [8] : [8, 9])))
            if failure != 0 {
              var regions = UnsafeMutableBufferPointer<FirmwareRegion>(start: nil, count: 0)
              if case .preflightFailure = fw.finish(map: b, into: &regions) {
              } else {
                Issue.record("failed measurement did not prevent handoff")
              }
            }
          }
          // Developer mode is one more extension of PCR 9, behind the
          // configuration (decision BO-077).
          for developerMode in [false, true] {
            calls = []
            failAt = 0
            guard var fw = FirmwareBootServices(image: s.baseAddress!, system: s.baseAddress!)
            else { Issue.record("invalid firmware fixture"); return }
            var archive: UInt8 = 8
            var config: UInt8 = 9
            let measured = withUnsafeBytes(of: &archive) { a in
              withUnsafeBytes(of: &config) { c in
                fw.measureBootSet(a, configuration: c, developerMode: developerMode)
              }
            }
            #expect(measured)
            #expect(calls == (developerMode ? [8, 9, 9] : [8, 9]))
          }
          let wrapping = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 8)
          for invalidArchive in [false, true] {
            calls = []
            failAt = 0
            guard var fw = FirmwareBootServices(image: s.baseAddress!, system: s.baseAddress!)
            else { Issue.record("invalid firmware fixture"); return }
            var value: UInt8 = 8
            let result = withUnsafeBytes(of: &value) { valid in
              fw.measureBootSet(
                invalidArchive ? wrapping : valid, configuration: invalidArchive ? valid : wrapping)
            }
            #expect(!result && calls.isEmpty)
          }
        }
      }
    }
  }
#endif
