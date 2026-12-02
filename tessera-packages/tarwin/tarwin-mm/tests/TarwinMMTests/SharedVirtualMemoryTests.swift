@testable import TarwinMM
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
              var sharedIndex = SharedVirtualAddressingIndex()
              let table = SharedVirtualAddressingTable(
                bindings: bindingBuffer, index: &sharedIndex)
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
              guard let binding = table.bind(device: 9, pasid: 4, process: 77),
                let epoch = table.pageTableEpoch(device: 9, pasid: 4, process: 77)
              else {
                Issue.record("bind")
                return
              }
              let duplicateTuple = table.bind(device: 9, pasid: 4, process: 78)
              let duplicateProcess = table.bind(device: 9, pasid: 5, process: 77)
              #expect(duplicateTuple == nil && duplicateProcess == nil)

              let dataRead = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base + 17, write: false, execute: false, pageTableEpoch: epoch),
                space: user)
              let dataWrite = table.service(
                DevicePageRequest(
                  kind: .addressTranslationServices, device: 9, pasid: 4, process: 77,
                  address: base + 17, write: true, execute: false, pageTableEpoch: epoch),
                space: user)
              let dataExecute = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base + 17, write: false, execute: true, pageTableEpoch: epoch),
                space: user)
              #expect(dataRead != nil && dataWrite != nil)
              #expect(dataExecute == nil)

              let codeExecute = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base + 4096, write: false, execute: true, pageTableEpoch: epoch),
                space: user)
              let codeWrite = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base + 4096, write: true, execute: false, pageTableEpoch: epoch),
                space: user)
              #expect(codeExecute != nil)
              #expect(codeWrite == nil)
              let wrongPasid = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 5, process: 77,
                  address: base, write: false, execute: false, pageTableEpoch: epoch),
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
                  address: base, write: false, execute: false, pageTableEpoch: epoch),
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
                  address: base, write: false, execute: false, pageTableEpoch: epoch),
                space: user)
              let staleUnbind = table.unbind(binding) { _, _, _ in true }
              #expect(unbound && afterUnbind == nil && !staleUnbind)
              #expect(invalidations == 2)

              // Rebinding the same tuple is a new translation context. A
              // request stamped with the retired epoch, or one with no
              // snapshot at all, is never serviced for the replacement.
              guard let rebound = table.bind(device: 9, pasid: 4, process: 77),
                let reboundEpoch = table.pageTableEpoch(device: 9, pasid: 4, process: 77)
              else {
                Issue.record("rebind")
                return
              }
              #expect(rebound != binding)
              #expect(reboundEpoch != epoch)
              let retiredEpoch = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base, write: false, execute: false, pageTableEpoch: epoch),
                space: user)
              let unauthenticated = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base, write: false, execute: false),
                space: user)
              let current = table.service(
                DevicePageRequest(
                  kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                  address: base, write: false, execute: false, pageTableEpoch: reboundEpoch),
                space: user)
              #expect(retiredEpoch == nil && unauthenticated == nil)
              #expect(current != nil)
            }
          }
        }
      }
    }
  }
}

@Test func sharedVirtualBindingEpochsDoNotRepeatAcrossRecordReuse() {
  var bindingSlots = [SharedVirtualBinding](repeating: SharedVirtualBinding(), count: 2)
  bindingSlots.withUnsafeMutableBufferPointer { bindings in
    var sharedIndex = SharedVirtualAddressingIndex()
    let table = SharedVirtualAddressingTable(bindings: bindings, index: &sharedIndex)
    guard let first = table.bind(device: 9, pasid: 4, process: 77),
      let firstEpoch = table.pageTableEpoch(device: 9, pasid: 4, process: 77),
      let second = table.bind(device: 9, pasid: 5, process: 78)
    else {
      Issue.record("initial bindings")
      return
    }
    #expect(table.unbind(first) { _, _, _ in true })
    #expect(table.unbind(second) { _, _, _ in true })
    // The rebind takes the most recently freed record, not the first
    // binding's own record. Its epoch must still never repeat.
    guard table.bind(device: 9, pasid: 4, process: 77) != nil,
      let replacementEpoch = table.pageTableEpoch(device: 9, pasid: 4, process: 77)
    else {
      Issue.record("replacement binding")
      return
    }
    #expect(replacementEpoch != firstEpoch)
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
                    var sharedIndex = SharedVirtualAddressingIndex()
                    let table = SharedVirtualAddressingTable(
                      bindings: bindingBuffer, index: &sharedIndex)
                    let base = UInt64(1) << 42
                    let mapped = user.map(
                      space: memory, object: data, objectOffset: 0, size: 4096,
                      fixedBase: nil, dynamicBase: base, protection: .readWrite,
                      writeRight: true, executeRight: false)
                    #expect(mapped == base)
                    guard table.bind(device: 9, pasid: 4, process: 77) != nil,
                      let epoch = table.pageTableEpoch(device: 9, pasid: 4, process: 77)
                    else {
                      Issue.record("bind")
                      return
                    }
                    let source: SwapFrameSource = { _ in nil }

                    // A device read fault on the compressed page decompresses
                    // it and publishes read-only, exactly like a CPU fault.
                    let deviceRead = table.serviceFault(
                      DevicePageRequest(
                        kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
                        address: base + 64, write: false, execute: false, pageTableEpoch: epoch),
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
                        address: base + 64, write: true, execute: false, pageTableEpoch: epoch),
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
                        address: base, write: false, execute: false, pageTableEpoch: epoch),
                      userSpace: user, space: memory,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey, swapInput: source,
                      compressedScratch: compressedScratch, nonceScratch: nonceScratch)
                    let unbound = table.serviceFault(
                      DevicePageRequest(
                        kind: .pageRequestInterface, device: 3, pasid: 4, process: 77,
                        address: base, write: false, execute: false, pageTableEpoch: epoch),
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
                    var sharedIndex = SharedVirtualAddressingIndex()
                    let table = SharedVirtualAddressingTable(
                      bindings: bindingBuffer, index: &sharedIndex)
                    let base = UInt64(1) << 42
                    let mapped = user.map(
                      space: memory, object: data, objectOffset: 0, size: 4096,
                      fixedBase: nil, dynamicBase: base, protection: .readWrite,
                      writeRight: true, executeRight: false)
                    guard mapped == base, table.bind(device: 9, pasid: 4, process: 77) != nil,
                      let epoch = table.pageTableEpoch(device: 9, pasid: 4, process: 77)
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
                        address: base + 128, write: true, execute: false, pageTableEpoch: epoch),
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

@Test func sharedVirtualBindingIndexesStayBoundedAtScale() {
  var bindingSlots = [SharedVirtualBinding](repeating: SharedVirtualBinding(), count: 192)
  bindingSlots.withUnsafeMutableBufferPointer { bindings in
    var sharedIndex = SharedVirtualAddressingIndex()
    let table = SharedVirtualAddressingTable(
      bindings: bindings, index: &sharedIndex)
    let zeroPasid = table.bind(device: 7, pasid: 0, process: 1000)
    #expect(zeroPasid == nil)
    var handles: [SharedVirtualBindingHandle] = []
    for value in 1..<160 {
      let handle = table.bind(
        device: 7, pasid: UInt32(value), process: UInt64(1000 + value))
      #expect(handle != nil)
      if let handle { handles.append(handle) }
    }
    #expect(sharedIndex.activeCount == 159)
    let tupleProbes = table.tupleLookupProbeCount(device: 7, pasid: 80)
    let processProbes = table.processLookupProbeCount(device: 7, process: 1080)
    #expect(table.pageTableEpoch(device: 7, pasid: 80, process: 1080) != nil)
    #expect(table.pageTableEpoch(device: 7, pasid: 80, process: 9999) == nil)
    // A table scan would inspect most of the 159 live bindings. Exact-match
    // mixed buckets keep even these deterministic sequential identities in
    // short chains; the bound is intentionally loose enough to avoid baking in
    // one hash outcome while still proving the index is used.
    #expect(tupleProbes > 0 && tupleProbes <= 12)
    #expect(processProbes > 0 && processProbes <= 12)
    let duplicateTuple = table.bind(device: 7, pasid: 80, process: 2000)
    let duplicateProcess = table.bind(device: 7, pasid: 180, process: 1080)
    #expect(duplicateTuple == nil && duplicateProcess == nil)

    var invalidations = 0
    let unbound = table.unbind(handles[79]) { device, pasid, process in
      invalidations += 1
      return device == 7 && pasid == 80 && process == 1080
    }
    #expect(unbound && invalidations == 1)
    #expect(sharedIndex.activeCount == 158)
    let tupleAfterUnbind = table.tupleLookupProbeCount(device: 7, pasid: 80)
    #expect(tupleAfterUnbind >= 0 && tupleAfterUnbind <= 12)
    let reused = table.bind(device: 7, pasid: 180, process: 2000)
    #expect(reused != nil)
    #expect(sharedIndex.activeCount == 159)
  }
}

@Test func processWideEnumerationListsEveryBindingOfOneProcessAcrossDevices() {
  var bindingSlots = [SharedVirtualBinding](repeating: SharedVirtualBinding(), count: 16)
  bindingSlots.withUnsafeMutableBufferPointer { bindingBuffer in
    var sharedIndex = SharedVirtualAddressingIndex()
    let table = SharedVirtualAddressingTable(bindings: bindingBuffer, index: &sharedIndex)
    // One process bound to three devices, other processes interleaved.
    var handles: [SharedVirtualBindingHandle] = []
    for triple: (UInt64, UInt32, UInt64) in [
      (9, 4, 77), (10, 1, 77), (11, 9, 77),
      (9, 5, 78), (10, 2, 79), (12, 1, 80),
    ] {
      guard let handle = table.bind(device: triple.0, pasid: triple.1, process: triple.2) else {
        Issue.record("bind")
        return
      }
      handles.append(handle)
    }
    var seen: [(UInt64, UInt32)] = []
    let count = table.forEachActiveBinding(process: 77) { device, pasid in
      seen.append((device, pasid))
    }
    #expect(count == 3)
    #expect(seen.count == 3)
    #expect(seen.contains { $0 == (9, 4) })
    #expect(seen.contains { $0 == (10, 1) })
    #expect(seen.contains { $0 == (11, 9) })
    // Another process sees only its own one binding, an unbound process none.
    var other: [(UInt64, UInt32)] = []
    let otherCount = table.forEachActiveBinding(process: 78) { device, pasid in
      other.append((device, pasid))
    }
    #expect(otherCount == 1 && other.count == 1)
    #expect(other.first?.0 == 9 && other.first?.1 == 5)
    #expect(table.forEachActiveBinding(process: 999) { _, _ in } == 0)
    // An unbound binding leaves the enumeration at once.
    let unbound = table.unbind(handles[0]) { _, _, _ in true }
    #expect(unbound)
    var after: [(UInt64, UInt32)] = []
    let afterCount = table.forEachActiveBinding(process: 77) { device, pasid in
      after.append((device, pasid))
    }
    #expect(afterCount == 2)
    #expect(!after.contains { $0 == (9, 4) })
    // A rebound slot joins the enumeration of its new process only.
    guard let rebound = table.bind(device: 9, pasid: 4, process: 81) else {
      Issue.record("rebind")
      return
    }
    _ = rebound
    var final: [(UInt64, UInt32)] = []
    _ = table.forEachActiveBinding(process: 77) { device, pasid in
      final.append((device, pasid))
    }
    #expect(final.count == 2)
    var newProcess: [(UInt64, UInt32)] = []
    _ = table.forEachActiveBinding(process: 81) { device, pasid in
      newProcess.append((device, pasid))
    }
    #expect(newProcess.count == 1)
    #expect(newProcess.first?.0 == 9 && newProcess.first?.1 == 4)
  }
}

@Test func processWideEnumerationCostsTheBucketChainNotTheTable() {
  var bindingSlots = [SharedVirtualBinding](repeating: SharedVirtualBinding(), count: 256)
  bindingSlots.withUnsafeMutableBufferPointer { bindingBuffer in
    var sharedIndex = SharedVirtualAddressingIndex()
    let table = SharedVirtualAddressingTable(bindings: bindingBuffer, index: &sharedIndex)
    // Fill most of the table with bindings of distinct processes on one
    // device; process 1005 holds exactly one of them.
    var victim: SharedVirtualBindingHandle?
    for value in 1..<240 {
      let process = UInt64(1000 + value)
      guard let handle = table.bind(device: 7, pasid: UInt32(value), process: process) else {
        Issue.record("bind \(value)")
        return
      }
      if value == 5 { victim = handle }
    }
    // The enumeration's chain walk is bounded even with 239 live bindings in
    // a 256-slot table: the same loose bound the tuple and process indexes
    // hold, far below a scan of the table.
    let probes = table.processWideChainProbeCount(process: 1005)
    #expect(probes > 0 && probes <= 12)
    var count = 0
    let enumerated = table.forEachActiveBinding(process: 1005) { _, _ in count += 1 }
    #expect(enumerated == 1 && count == 1)
    // Unbinding that one binding empties the process's enumeration while
    // the table stays nearly full.
    if let victim {
      #expect(table.unbind(victim) { _, _, _ in true })
    }
    #expect(table.processWideChainProbeCount(process: 1005) <= 12)
    #expect(table.forEachActiveBinding(process: 1005) { _, _ in } == 0)
  }
}

@Test func dropAllRemovesEveryBindingOfAProcessInOneWalk() {
  var bindingSlots = [SharedVirtualBinding](repeating: SharedVirtualBinding(), count: 8)
  bindingSlots.withUnsafeMutableBufferPointer { bindingBuffer in
    var sharedIndex = SharedVirtualAddressingIndex()
    let table = SharedVirtualAddressingTable(bindings: bindingBuffer, index: &sharedIndex)
    for triple: (UInt64, UInt32, UInt64) in [
      (9, 4, 77), (10, 1, 77), (11, 9, 77), (9, 5, 78),
    ] {
      guard table.bind(device: triple.0, pasid: triple.1, process: triple.2) != nil else {
        Issue.record("bind")
        return
      }
    }
    #expect(sharedIndex.activeCount == 4)
    var invalidated: [(UInt64, UInt32, UInt64)] = []
    let dropped = table.dropAll(process: 77) { device, pasid, process in
      invalidated.append((device, pasid, process))
      return true
    }
    #expect(dropped == 3)
    #expect(sharedIndex.activeCount == 1)
    #expect(invalidated.count == 3)
    for entry in invalidated { #expect(entry.2 == 77) }
    // Nothing of process 77 is enumerated or bound again as a duplicate;
    // process 78's binding is untouched.
    #expect(table.forEachActiveBinding(process: 77) { _, _ in } == 0)
    #expect(table.forEachActiveBinding(process: 78) { _, _ in } == 1)
    // A failing invalidation drops the record all the same: the memory is
    // being reused either way.
    let again = table.dropAll(process: 78) { _, _, _ in false }
    #expect(again == 1)
    #expect(sharedIndex.activeCount == 0)
    // Freed slots bind again.
    #expect(table.bind(device: 9, pasid: 4, process: 77) != nil)
  }
}
