import TarwinObserveHosted
import TarwinTrace
import Testing

@Test func theHostedKernelLogComposesRingStorageAndWireLists() throws {
  let composition = try #require(
    HostedKernelLog(capacity: 64, filter: KernelLogFilter(defaultLevel: .info)))
  defer { _ = composition.setUnattended(false, cpu: 0) }

  // The ring is canonical service memory and begins empty.
  let region = composition.ringRegion
  let view = try #require(KernelLogRingView(mapping: region))
  #expect(view.head() == 0)
  #expect(composition.setUnattended(true, cpu: 0))

  // The boot list is the kernel's threshold policy; a disabled entry performs
  // no timestamp or message evaluation.
  var evaluated = 0
  let filtered = composition.log.log(
    .boot, .trace, cpu: 0,
    at: {
      evaluated += 1
      return 11
    }, "hidden")
  #expect(filtered == .filtered && evaluated == 0)
  #expect(composition.log.log(.boot, .info, cpu: 0, at: { 12 }, "visible") == .stored)
  #expect(view.head() == 1)

  // Canonical log-list bytes install atomically: the new list replaces the
  // boot threshold, while malformed input leaves it unchanged.
  let rule = KernelLogListEntry(category: .probe, level: .warning, action: .enable)
  let bytes = try #require(KernelLogListWireLayout.byteCount(entries: 1))
  var wire = [UInt8](repeating: 0, count: Int(bytes))
  #expect(
    encodeKernelLogListWire(entryCount: 1, entry: { _ in rule }, write: { index, byte in
      wire[Int(index)] = byte
      return true
    }))
  let installed = wire.withUnsafeBytes { composition.installListWire($0, cpu: 0) }
  #expect(installed)
  #expect(composition.log.log(.boot, .fault, cpu: 0, at: { 13 }, "no longer enabled") == .filtered)
  #expect(composition.log.log(.probe, .warning, cpu: 0, at: { 14 }, "listed") == .stored)
  wire[4] ^= 1
  let refused = wire.withUnsafeBytes { composition.installListWire($0, cpu: 0) }
  #expect(!refused)
  #expect(composition.log.log(.probe, .warning, cpu: 0, at: { 15 }, "still listed") == .stored)
  #expect(view.head() == 3)

  // Construction refuses ring geometry the kernel log itself refuses.
  #expect(HostedKernelLog(capacity: 48, filter: KernelLogFilter(defaultLevel: .info)) == nil)
}
