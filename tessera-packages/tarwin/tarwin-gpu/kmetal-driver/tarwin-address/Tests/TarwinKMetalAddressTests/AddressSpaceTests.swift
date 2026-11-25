import TarwinKMetal
import TarwinKMetalAddress
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinGPU
import TarwinSyscall
import XCTest

/// The trap in front of a kernel provider.
private struct ProviderGate<P: CallProvider>: NativeGate {
  let isa: CallISA
  var provider: P
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000,
        userRange: 0x1000..<0x1_0000_0000, number: number, registers: registers,
        scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private func devices(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 5)) }

/// The kernel's side of the reservation calls, behind the kernel's own
/// provider for them: the ranges each client holds, which never overlap,
/// placed where the kernel's next word says.
private final class Region: AddressReservationCallContext {
  static let granule: UInt64 = 1 << 16
  let slot: UInt64 = 0x21
  var held: [UInt64: [(base: UInt64, bytes: UInt64)]] = [:]
  /// Words of the kernel's generator; none left answers `Busy`.
  var words: [UInt64] = []
  var refuseRelease = false

  func reserveAddresses(slot: UInt64, client: UInt64, bytes: UInt64) -> CallResult {
    guard slot == self.slot else { return devices(2) }
    guard bytes != 0, bytes % Self.granule == 0 else { return devices(1) }
    guard !words.isEmpty else { return devices(22) }
    var base = (1 << 46) + (words.removeFirst() & 0xffff) * (1 << 28)
    let ranges = (held[client] ?? []).sorted { $0.base < $1.base }
    for range in ranges where base < range.base + range.bytes && range.base < base + bytes {
      base = range.base + range.bytes
    }
    held[client, default: []].append((base, bytes))
    return CallResult(first: base)
  }

  func releaseAddresses(slot: UInt64, client: UInt64, base: UInt64) -> CallResult {
    guard slot == self.slot else { return devices(2) }
    guard !refuseRelease, let index = held[client]?.firstIndex(where: { $0.base == base })
    else { return devices(3) }
    held[client]?.remove(at: index)
    return CallResult()
  }
}

private typealias Tessera = LibTessera<ProviderGate<AddressReservationCalls<Region>>>

private func tessera(_ region: Region, _ isa: CallISA) -> Tessera {
  LibTessera(gate: ProviderGate(isa: isa, provider: AddressReservationCalls(region)))
}

private func withSlots(
  _ count: Int, _ body: (UnsafeMutableBufferPointer<KMetalAddressSlot>) throws -> Void
) rethrows {
  var slots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: count)
  try slots.withUnsafeMutableBufferPointer { try body($0) }
}

final class KMetalTarwinAddressSpaceTests: XCTestCase {
  private let slot = Handle(raw: 0x21)
  private let client = Handle(raw: 0x30)

  func testAllocationsOfTwoSpacesOfOneClientLieInTheKernelsRangesAndNeverMeet() throws {
    for isa in [CallISA.aarch64, .x64, .rv64] {
      let region = Region()
      // The same word twice: the kernel still keeps the two apart.
      region.words = [5, 5]
      try withSlots(8) { first in
        try withSlots(8) { second in
          var one = try KMetalTarwinAddressSpace(
            tessera: tessera(region, isa), slot: slot, client: client, bytes: 1 << 20,
            granuleBytes: 1 << 16, slots: first)
          var two = try KMetalTarwinAddressSpace(
            tessera: tessera(region, isa), slot: slot, client: client, bytes: 1 << 20,
            granuleBytes: 1 << 16, slots: second)
          let ranges = region.held[client.raw] ?? []
          XCTAssertEqual(ranges.count, 2)
          XCTAssertTrue(ranges.contains { $0.base == one.base && $0.bytes == one.bytes })
          XCTAssertTrue(ranges.contains { $0.base == two.base && $0.bytes == two.bytes })
          var addresses: [(UInt64, UInt64)] = []
          for size: UInt64 in [1, 0x1_0000, 0x2_0001] {
            guard let low = one.allocate(bytes: size), let high = two.allocate(bytes: size),
              let lowBytes = one.bytes(at: low), let highBytes = two.bytes(at: high)
            else { return XCTFail() }
            XCTAssertTrue(low >= one.base && low + lowBytes <= one.base + one.bytes)
            XCTAssertTrue(high >= two.base && high + highBytes <= two.base + two.bytes)
            addresses.append((low, lowBytes))
            addresses.append((high, highBytes))
          }
          for (index, range) in addresses.enumerated() {
            for other in addresses[(index + 1)...] {
              XCTAssertTrue(range.0 + range.1 <= other.0 || other.0 + other.1 <= range.0)
            }
          }
        }
      }
    }
  }

  func testTheRangeGoesBackOnlyOnceNothingIsAllocatedInIt() throws {
    let region = Region()
    region.words = [9]
    try withSlots(4) { slots in
      var space = try KMetalTarwinAddressSpace(
        tessera: tessera(region, .aarch64), slot: slot, client: client, bytes: 1 << 20,
        granuleBytes: 1 << 16, slots: slots)
      guard let address = space.allocate(bytes: 0x8000) else { return XCTFail() }
      XCTAssertThrowsError(try space.release())
      XCTAssertEqual(region.held[client.raw]?.count, 1)
      // The device still translates the range: it is neither freed nor is
      // the space given back.
      XCTAssertFalse(space.free(address) { false })
      XCTAssertThrowsError(try space.release())
      XCTAssertTrue(space.free(address) { true })
      // A kernel refusal leaves the space standing, to be released again.
      region.refuseRelease = true
      XCTAssertThrowsError(try space.release())
      XCTAssertFalse(space.released)
      XCTAssertNotNil(space.allocate(bytes: 1).map { space.free($0) { true } })
      region.refuseRelease = false
      try space.release()
      XCTAssertTrue(space.released)
      XCTAssertEqual(region.held[client.raw]?.count, 0)
      XCTAssertNil(space.allocate(bytes: 1))
      // Released once: the kernel is not asked again.
      region.refuseRelease = true
      try space.release()
    }
  }

  func testBuffersStandInTheKernelsRangeWhichGoesBackOnlyAfterTheirTranslations() throws {
    let region = Region()
    region.words = [12]
    var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 4)
    try bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
      try withSlots(4) { slots in
        var space = try KMetalTarwinAddressSpace(
          tessera: tessera(region, .rv64), slot: slot, client: client, bytes: 1 << 20,
          granuleBytes: 1 << 16, slots: slots)
        guard var buffers = KMetalBufferTable(slots: bufferSlots),
          let context = KMetalContext(
            process: 0x30, adapter: 2, id: 8, epoch: 1, operations: KMetalOperation.render),
          let made = space.withAllocator({
            buffers.create(
              context: context, space: &$0, binding: 6, bytes: 0x2_8000,
              access: KMetalBufferAccess.deviceRead)
          }), let buffer = made,
          let address = buffers.resolve(buffer, context: context)?.address
        else { return XCTFail() }
        // The buffer's addresses are inside the one range the kernel holds
        // for this client.
        let range = region.held[client.raw]?.first
        XCTAssertEqual(range?.base, space.base)
        XCTAssertTrue(address >= space.base && address + 0x2_8000 <= space.base + space.bytes)
        XCTAssertEqual(space.allocation(holding: address + 0x2_0000, bytes: 0x8000), address)

        // While the device may still translate the buffer, the range stays
        // the client's in the kernel.
        XCTAssertEqual(
          space.withAllocator {
            buffers.close(buffer, space: &$0, drained: { true }, invalidated: { false })
          }, .draining)
        XCTAssertThrowsError(try space.release())
        XCTAssertEqual(region.held[client.raw]?.count, 1)
        XCTAssertEqual(
          space.withAllocator {
            buffers.close(buffer, space: &$0, drained: { true }, invalidated: { true })
          }, .released)
        try space.release()
        XCTAssertEqual(region.held[client.raw]?.count, 0)
        // A released space places nothing.
        var asked = false
        XCTAssertNil(space.withAllocator { _ in asked = true })
        XCTAssertFalse(asked)
      }
    }
  }

  func testNothingIsReservedForASpaceThatCannotStandOrWhenTheKernelRefuses() throws {
    let region = Region()
    region.words = [1, 2, 3]
    try withSlots(4) { slots in
      func refused(_ bytes: UInt64, _ granule: UInt64, slot: Handle) -> Bool {
        do {
          _ = try KMetalTarwinAddressSpace(
            tessera: tessera(region, .x64), slot: slot, client: client, bytes: bytes,
            granuleBytes: granule, slots: slots)
          return false
        } catch { return true }
      }
      // Decided before the kernel is asked: no word is drawn.
      XCTAssertTrue(refused(0, 1 << 16, slot: slot))
      XCTAssertTrue(refused(1 << 20, 3 << 15, slot: slot))
      XCTAssertTrue(refused((1 << 20) + 1, 1 << 16, slot: slot))
      XCTAssertEqual(region.words.count, 3)
      // The kernel's refusals: a size that is not its granule's, another
      // device's slot.
      XCTAssertTrue(refused(1 << 12, 1 << 12, slot: slot))
      XCTAssertTrue(refused(1 << 20, 1 << 16, slot: Handle(raw: 0x99)))
      XCTAssertNil(region.held[client.raw])
      // No word ready: Busy, and the same request is served once one is.
      region.words = []
      do {
        _ = try KMetalTarwinAddressSpace(
          tessera: tessera(region, .x64), slot: slot, client: client, bytes: 1 << 20,
          granuleBytes: 1 << 16, slots: slots)
        XCTFail()
      } catch let error as TesseraError {
        XCTAssertEqual(error.code, .busy)
      }
      region.words = [4]
      XCTAssertFalse(refused(1 << 20, 1 << 16, slot: slot))
    }
  }
}
