import TarwinMM
import Testing

@Test func sharedVirtualAddressingUsesProcessPermissionsAndAcknowledgedUnbind() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 4)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 2)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 8192)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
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
              guard let user = UserAddressSpace(
                mappings: mappings, reservations: reservations, architecture: .x64, userBits: 47)
              else {
                Issue.record("address space")
                return
              }
              let table = SharedVirtualAddressingTable(bindings: bindingBuffer)
              let base = UInt64(1) << 42
              let dataMapped = user.map(
                space: memory, object: data, objectOffset: 0, size: 4096,
                fixedBase: nil, dynamicBase: base, protection: .readWrite, executeRight: false)
              #expect(dataMapped == base)
              let sealed = memory.seal(code)
              let codeMapped = user.map(
                space: memory, object: code, objectOffset: 0, size: 4096,
                fixedBase: nil, dynamicBase: base + 4096, protection: .readExecute,
                executeRight: true)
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
