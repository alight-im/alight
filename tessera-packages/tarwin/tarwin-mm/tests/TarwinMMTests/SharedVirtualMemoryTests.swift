import TarwinMM
import Testing

@Test func sharedVirtualAddressingUsesProcessPermissionsAndAcknowledgedUnbind() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 4)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 2)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 8192)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 2, pageSize: 4096),
          let data = memory.create(kind: .anonymous, pages: 1),
          let code = memory.create(kind: .code, pages: 1)
        else {
          Issue.record("objects")
          return
        }
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 3)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
        var bindingSlots = [SharedVirtualBinding](repeating: SharedVirtualBinding(), count: 2)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            bindingSlots.withUnsafeMutableBufferPointer { bindingBuffer in
              var addressIndex = UserAddressSpaceIndex()
              guard let user = UserAddressSpace(
                mappings: mappings, reservations: reservations, index: &addressIndex, architecture: .x64, userBits: 47)
              else {
                Issue.record("address space")
                return
              }
              let table = SharedVirtualAddressingTable(bindings: bindingBuffer)
              let base = UInt64(1) << 42
              let dataMapped = user.map(
                space: memory, object: data, objectOffset: 0, size: 4096,
                fixedBase: nil, dynamicBase: base, protection: .readWrite, writeRight: true, executeRight: false)
              #expect(dataMapped == base)
              let sealed = memory.seal(code)
              let codeMapped = user.map(
                space: memory, object: code, objectOffset: 0, size: 4096,
                fixedBase: nil, dynamicBase: base + 4096, protection: .readExecute,
                writeRight: true, executeRight: true)
              #expect(sealed && codeMapped == base + 4096)

              let invalidProcess = table.bind(device: 9, pasid: 4, process: 0)
              let invalidDevice = table.bind(device: 0, pasid: 4, process: 77)
              #expect(invalidProcess == nil && invalidDevice == nil)
              guard let binding = table.bind(device: 9, pasid: 4, process: 77) else {
                Issue.record("bind")
                return
              }
              let duplicateTuple = table.bind(device: 9, pasid: 4, process: 78)
              let duplicateProcess = table.bind(device: 9, pasid: 5, process: 77)
              #expect(duplicateTuple == nil && duplicateProcess == nil)

              let dataRead = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base + 17, write: false, execute: false),
                space: user)
              let dataWrite = table.service(
                DevicePageRequest(
                  kind: .addressTranslationServices, device: 9, pasid: 4, process: 77,
                  address: base + 17, write: true, execute: false),
                space: user)
              let dataExecute = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base + 17, write: false, execute: true),
                space: user)
              #expect(dataRead != nil && dataWrite != nil)
              #expect(dataExecute == nil)

              let codeExecute = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base + 4096, write: false, execute: true),
                space: user)
              let codeWrite = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base + 4096, write: true, execute: false),
                space: user)
              #expect(codeExecute != nil)
              #expect(codeWrite == nil)
              let wrongPasid = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 5, process: 77,
                  address: base, write: false, execute: false),
                space: user)
              #expect(wrongPasid == nil)

              var invalidations = 0
              let failedUnbind = table.unbind(binding) { device, pasid, process in
                invalidations += 1
                #expect(device == 9 && pasid == 4 && process == 77)
                return false
              }
              let stillBound = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base, write: false, execute: false),
                space: user)
              #expect(!failedUnbind && stillBound != nil)
              let unbound = table.unbind(binding) { device, pasid, process in
                invalidations += 1
                #expect(device == 9 && pasid == 4 && process == 77)
                return true
              }
              let afterUnbind = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base, write: false, execute: false),
                space: user)
              let staleUnbind = table.unbind(binding) { _, _, _ in true }
              #expect(unbound && afterUnbind == nil && !staleUnbind)
              #expect(invalidations == 2)
            }
          }
        }
      }
    }
  }
}
@Test func devicePageRequestsRestoreCompressedBackingLikeCpuFaults() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 2)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 3)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 3 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 3 * 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 2, pageSize: 4096),
          let data = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("objects")
          return
        }
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { inputMemory.deallocate() }
        for i in 0..<4096 { inputMemory[i] = 0x4d }
        let written = memory.write(
          data, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
        #expect(written)

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
        let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
        let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer {
          keyMemory.deallocate()
          nonceMemory.deallocate()
          scratchMemory.deallocate()
          secondScratchMemory.deallocate()
        }
        for i in 0..<32 { keyMemory[i] = UInt8(truncatingIfNeeded: i &* 5 &+ 3) }
        let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
        guard let swapKey = BootSwapKey(key: keyBuffer) else {
          Issue.record("key")
          return
        }
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
            swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 149, storage: poolStorage, slots: slotBuffer)
              else {
                Issue.record("pool")
                return
              }
              var ledger = SwapLedger(slots: swapSlotBuffer)
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
              let compressedScratch = UnsafeMutableBufferPointer(
                start: secondScratchMemory, count: 4096)
              let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
              var table2 = TestTable()
              let compressed = memory.compressPage(
                data, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table2)
              #expect(compressed)

              var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 1)
              var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
              var bindingSlots = [SharedVirtualBinding](repeating: SharedVirtualBinding(), count: 1)
              mappingSlots.withUnsafeMutableBufferPointer { mappings in
                reservationSlots.withUnsafeMutableBufferPointer { reservations in
                  bindingSlots.withUnsafeMutableBufferPointer { bindingBuffer in
                    var addressIndex = UserAddressSpaceIndex()
                    guard let user = UserAddressSpace(
                      mappings: mappings, reservations: reservations, index: &addressIndex, architecture: .x64,
                      userBits: 47)
                    else {
                      Issue.record("user space")
                      return
                    }
                    let table = SharedVirtualAddressingTable(bindings: bindingBuffer)
                    let base = UInt64(1) << 42
                    let mapped = user.map(
                      space: memory, object: data, objectOffset: 0, size: 4096,
                      fixedBase: nil, dynamicBase: base, protection: .readWrite,
                      writeRight: true, executeRight: false)
                    #expect(mapped == base)
                    guard table.bind(device: 9, pasid: 4, process: 77) != nil else {
                      Issue.record("bind")
                      return
                    }
                    let source: SwapFrameSource = { _ in nil }

                    // A device read fault on the compressed page decompresses
                    // it and publishes read-only, exactly like a CPU fault.
                    let deviceRead = table.serviceFault(
                      DevicePageRequest(
                        kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                        address: base + 64, write: false, execute: false),
                      userSpace: user, space: memory,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey, swapInput: source,
                      compressedScratch: compressedScratch, nonceScratch: nonceScratch)
                    let backingNow = memory.faultBacking(data, page: 0)
                    #expect(deviceRead == .mapReadOnly && backingNow == .resident)

                    // A device write fault publishes writable on the
                    // exclusively owned frame.
                    let deviceWrite = table.serviceFault(
                      DevicePageRequest(
                        kind: .addressTranslationServices, device: 9, pasid: 4, process: 77,
                        address: base + 64, write: true, execute: false),
                      userSpace: user, space: memory,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey, swapInput: source,
                      compressedScratch: compressedScratch, nonceScratch: nonceScratch)
                    #expect(deviceWrite == .mapWritable)

                    // Wrong process identity or an unbound device is an
                    // exception and never a translation.
                    let wrongProcess = table.serviceFault(
                      DevicePageRequest(
                        kind: .pageRequestInterface, device: 9, pasid: 4, process: 78,
                        address: base, write: false, execute: false),
                      userSpace: user, space: memory,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey, swapInput: source,
                      compressedScratch: compressedScratch, nonceScratch: nonceScratch)
                    let unbound = table.serviceFault(
                      DevicePageRequest(
                        kind: .pageRequestInterface, device: 3, pasid: 4, process: 77,
                        address: base, write: false, execute: false),
                      userSpace: user, space: memory,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey, swapInput: source,
                      compressedScratch: compressedScratch, nonceScratch: nonceScratch)
                    #expect(wrongProcess == .exception && unbound == .exception)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

@Test func devicePageRequestsRestoreSwappedBackingLikeCpuFaults() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 2)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 3)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 3 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 3 * 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 2, pageSize: 4096),
          let data = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("objects")
          return
        }
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { inputMemory.deallocate() }
        for i in 0..<4096 { inputMemory[i] = UInt8(truncatingIfNeeded: i / 256) }
        let written = memory.write(
          data, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
        #expect(written)

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
        let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
        let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        let storeMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        defer {
          keyMemory.deallocate()
          nonceMemory.deallocate()
          scratchMemory.deallocate()
          secondScratchMemory.deallocate()
          storeMemory.deallocate()
        }
        for i in 0..<32 { keyMemory[i] = UInt8(truncatingIfNeeded: i &* 7 &+ 1) }
        for i in 0..<4224 { storeMemory[i] = 0 }
        let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
        guard let swapKey = BootSwapKey(key: keyBuffer) else {
          Issue.record("key")
          return
        }
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
            swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 151, storage: poolStorage, slots: slotBuffer)
              else {
                Issue.record("pool")
                return
              }
              var ledger = SwapLedger(slots: swapSlotBuffer)
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
              let compressedScratch = UnsafeMutableBufferPointer(
                start: secondScratchMemory, count: 4224)
              let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
              var table2 = TestTable()
              let untaggedCompress = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
              let compressed = memory.compressPage(
                data, page: 0, tagged: false, scratch: untaggedCompress, pool: &pool, table: &table2)
              let sink: SwapFrameSink = { slot in
                slot == 0
                  ? UnsafeMutableBufferPointer(start: storeMemory, count: 4224) : nil
              }
              let source: SwapFrameSource = { slot in
                slot == 0 ? UnsafeRawBufferPointer(start: storeMemory, count: 4224) : nil
              }
              let swapped = compressed
                ? memory.swapOutCompressedPage(
                  data, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
                  compressedScratch: compressedScratch, swapOutput: sink,
                  nonceScratch: nonceScratch) : false
              #expect(compressed && swapped)
              let backingState = memory.faultBacking(data, page: 0)
              #expect(backingState == .swapped)

              var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 1)
              var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
              var bindingSlots = [SharedVirtualBinding](repeating: SharedVirtualBinding(), count: 1)
              mappingSlots.withUnsafeMutableBufferPointer { mappings in
                reservationSlots.withUnsafeMutableBufferPointer { reservations in
                  bindingSlots.withUnsafeMutableBufferPointer { bindingBuffer in
                    var addressIndex = UserAddressSpaceIndex()
                    guard let user = UserAddressSpace(
                      mappings: mappings, reservations: reservations, index: &addressIndex, architecture: .x64,
                      userBits: 47)
                    else {
                      Issue.record("user space")
                      return
                    }
                    let table = SharedVirtualAddressingTable(bindings: bindingBuffer)
                    let base = UInt64(1) << 42
                    let mapped = user.map(
                      space: memory, object: data, objectOffset: 0, size: 4096,
                      fixedBase: nil, dynamicBase: base, protection: .readWrite,
                      writeRight: true, executeRight: false)
                    guard mapped == base, table.bind(device: 9, pasid: 4, process: 77) != nil
                    else {
                      Issue.record("map or bind")
                      return
                    }
                    // A device write fault on the swapped page decrypts,
                    // decompresses and publishes writable with the exact
                    // content, exactly like a CPU fault.
                    let deviceWrite = table.serviceFault(
                      DevicePageRequest(
                        kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                        address: base + 128, write: true, execute: false),
                      userSpace: user, space: memory,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey, swapInput: source,
                      compressedScratch: compressedScratch, nonceScratch: nonceScratch)
                    let backingNow = memory.faultBacking(data, page: 0)
                    var restored = true
                    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                    defer { outputMemory.deallocate() }
                    let readBack = memory.read(
                      data, offset: 0,
                      into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 4096))
                    if readBack {
                      for i in 0..<4096
                      where outputMemory[i] != UInt8(truncatingIfNeeded: i / 256) {
                        restored = false
                      }
                    } else {
                      restored = false
                    }
                    #expect(deviceWrite == .mapWritable && backingNow == .resident)
                    #expect(restored)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
