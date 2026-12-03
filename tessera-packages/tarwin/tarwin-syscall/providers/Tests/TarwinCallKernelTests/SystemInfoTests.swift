import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// LibTessera 20.3 over the kernel's call context: `System.info` answers the
/// machine-wide topics from the page published at boot and Session from the
/// calling process.
final class SystemInfoTests: XCTestCase {
  private static let version = SystemVersionFacts(
    osCalVer: 0x0102_0304, libTesseraAbi: 0x0506_0708, buildId: 0x1112_1314_1516_1718,
    debugImage: true, certified: false)
  private static let machine = SystemMachineFacts(
    arch: 2, pageSize: 0x2122_2324, cpuCount: 0x2526_2728, performanceCpuCount: 0x292A_2B2C,
    memoryTotal: 0x3132_3334_3536_3738, cacheLineSize: 0x393A_3B3C,
    features: 0x4142_4344_4546_4748, model: 0x494A_4B4C_4D4E_4F50)
  private static let device = SystemDeviceFacts(
    deviceClass: 0x5152_5354, dynamicPlatform: 0x5556_5758, formFactor: 0x595A_5B5C,
    certified: true, attested: false)
  private static let limits = SystemLimitFacts(
    maxHandles: 0x6000_0001, maxChannelMessageBytes: 0x6000_0002, maxChannelHandles: 0x6000_0003,
    maxChannelQueueMessages: 0x6000_0004, maxChannelQueueBytes: 0x6000_0005_0000_0006,
    maxPortUserPackets: 0x6000_0007, defaultStackSize: 0x6000_0008, maxPathBytes: 0x6000_0009,
    maxNameBytes: 0x6000_000A, maxFileSize: 0x6000_000B_0000_000C,
    maxMappingBytes: 0x6000_000D_0000_000E, maxThreads: 0x6000_000F,
    maxProcessesInJob: 0x6000_0010, maxStreamBuffers: 0x6000_0011, maxLogMessageBytes: 0x6000_0012)

  private func publish(on host: Host) {
    let page = UnsafeMutableRawBufferPointer.allocate(
      byteCount: PublishedSystemInfo.byteCount, alignment: 8)
    for index in page.indices { page[index] = 0xEE }
    host.publishedInfo = PublishedSystemInfo(
      page: page, version: Self.version, machine: Self.machine, kernelVersion: (7, 8, 9),
      device: Self.device, limits: Self.limits)
    XCTAssertNotNil(host.publishedInfo)
  }

  /// The bytes the call wrote at the start of user memory.
  private func info(
    _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, topic: UInt64
  ) -> [UInt8]? {
    var calls = SystemInfoCalls(context: host.taskContext(process))
    let result = calls.call(TarwinCall.systemInfo, [topic, 1, Host.userBase, 256])
    guard result.status == 0 else { return nil }
    return Array(UnsafeRawBufferPointer(start: host.words, count: Int(result.first)))
  }

  private func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << UInt32($1 * 8) }
  }

  private func u64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
    (0..<8).reduce(0) { $0 | UInt64(bytes[at + $1]) << UInt64($1 * 8) }
  }

  /// Every published fact reads back at its place in the topic's v1 layout,
  /// and the bytes no field names are zero.
  func testThePublishedFactsReadBackInTheWireLayout() throws {
    let host = Host(events: 4)
    publish(on: host)
    let process = host.process(handles: 2)

    let version = try XCTUnwrap(info(host, process, topic: 0))
    XCTAssertEqual(u32(version, 0), Self.version.osCalVer)
    XCTAssertEqual(u32(version, 4), Self.version.libTesseraAbi)
    XCTAssertEqual(u64(version, 8), Self.version.buildId)
    XCTAssertEqual(u32(version, 16) & 3, 1)
    XCTAssertTrue(version[20...].allSatisfy { $0 == 0 })

    let machine = try XCTUnwrap(info(host, process, topic: 1))
    XCTAssertEqual(u32(machine, 0), Self.machine.arch)
    XCTAssertEqual(u32(machine, 4), Self.machine.pageSize)
    XCTAssertEqual(u32(machine, 8), Self.machine.cpuCount)
    XCTAssertEqual(u32(machine, 12), Self.machine.performanceCpuCount)
    XCTAssertEqual(u64(machine, 16), Self.machine.memoryTotal)
    XCTAssertEqual(u32(machine, 24), Self.machine.cacheLineSize)
    XCTAssertEqual(u32(machine, 28), 0)
    XCTAssertEqual(u64(machine, 32), Self.machine.features)
    XCTAssertEqual(u64(machine, 40), Self.machine.model)
    XCTAssertTrue(machine[48...].allSatisfy { $0 == 0 })

    // A native kernel, whose handle rights the kernel enforces.
    let backend = try XCTUnwrap(info(host, process, topic: 2))
    XCTAssertEqual(u32(backend, 0), 2)
    XCTAssertEqual([u32(backend, 4), u32(backend, 8), u32(backend, 12)], [7, 8, 9])
    XCTAssertEqual(u64(backend, 16) & 1, 1)
    XCTAssertEqual(u64(backend, 24), 0)

    let device = try XCTUnwrap(info(host, process, topic: 3))
    XCTAssertEqual(u32(device, 0), Self.device.deviceClass)
    XCTAssertEqual(u32(device, 4), Self.device.dynamicPlatform)
    XCTAssertEqual(u32(device, 8), Self.device.formFactor)
    XCTAssertEqual(device[12], 1)
    XCTAssertEqual(device[13], 0)
    XCTAssertTrue(device[14...].allSatisfy { $0 == 0 })

    let limits = try XCTUnwrap(info(host, process, topic: 4))
    XCTAssertEqual(
      [0, 4, 8, 12, 24, 28, 32, 36, 56, 60, 64, 68].map { u32(limits, $0) },
      [
        Self.limits.maxHandles, Self.limits.maxChannelMessageBytes, Self.limits.maxChannelHandles,
        Self.limits.maxChannelQueueMessages, Self.limits.maxPortUserPackets,
        Self.limits.defaultStackSize, Self.limits.maxPathBytes, Self.limits.maxNameBytes,
        Self.limits.maxThreads, Self.limits.maxProcessesInJob, Self.limits.maxStreamBuffers,
        Self.limits.maxLogMessageBytes,
      ])
    XCTAssertEqual(
      [16, 40, 48].map { u64(limits, $0) },
      [Self.limits.maxChannelQueueBytes, Self.limits.maxFileSize, Self.limits.maxMappingBytes])
    XCTAssertTrue(limits[72...].allSatisfy { $0 == 0 })
  }

  /// Session is the caller's own: two processes read different identities,
  /// and a process the Launcher made reads the identity it was made with.
  func testSessionIsTheCallingProcess() throws {
    let host = Host(events: 4)
    publish(on: host)
    let fixture = LauncherFixture(host: host)
    var creation = fixture.calls
    let made = creation.call(TarwinCall.processCreate, fixture.arguments(stack: 1 << 21))
    XCTAssertEqual(made.status, 0)
    let child = fixture.child(made.first)

    let mine = try XCTUnwrap(info(host, child, topic: 5))
    XCTAssertEqual(u64(mine, 0), child.pointee.identity.appId)
    XCTAssertNotEqual(u64(mine, 0), 0)
    XCTAssertEqual(u64(mine, 8), child.pointee.koid)
    XCTAssertEqual(u64(mine, 16), child.pointee.job)
    XCTAssertEqual(mine[24], child.pointee.identity.isMain ? 1 : 0)
    XCTAssertTrue(mine[25...].allSatisfy { $0 == 0 })

    let theirs = try XCTUnwrap(info(host, fixture.launcher, topic: 5))
    XCTAssertEqual(u64(theirs, 8), fixture.launcher.pointee.koid)
    XCTAssertNotEqual(u64(theirs, 8), u64(mine, 8))
    XCTAssertEqual(theirs[24], 0)
  }

  /// A buffer too small for the topic is told the size and left untouched;
  /// one the process cannot be written through is refused.
  func testAShortOrUnwritableBufferGetsNothing() {
    let host = Host(events: 4)
    publish(on: host)
    let process = host.process(handles: 2)
    var calls = SystemInfoCalls(context: host.taskContext(process))
    host.words[0] = 0x5A5A_5A5A_5A5A_5A5A

    let short = calls.call(TarwinCall.systemInfo, [1, 1, Host.userBase, 8])
    XCTAssertEqual(short.code, 7)
    XCTAssertEqual(host.words[0], 0x5A5A_5A5A_5A5A_5A5A)
    let whole = calls.call(TarwinCall.systemInfo, [1, 1, Host.userBase, short.detail])
    XCTAssertEqual(whole.status, 0)
    XCTAssertEqual(whole.first, short.detail)

    let outside = host.machine(0).userRange.upperBound
    XCTAssertNotEqual(calls.call(TarwinCall.systemInfo, [1, 1, outside, 256]).status, 0)
  }

  /// A page that cannot hold the topics is refused, not partly written.
  func testAPageTooSmallIsRefused() {
    let page = UnsafeMutableRawBufferPointer.allocate(
      byteCount: PublishedSystemInfo.byteCount - 1, alignment: 8)
    defer { page.deallocate() }
    for index in page.indices { page[index] = 0xEE }
    XCTAssertNil(
      PublishedSystemInfo(
        page: page, version: Self.version, machine: Self.machine, kernelVersion: (1, 0, 0),
        device: Self.device, limits: Self.limits))
    XCTAssertTrue(page.allSatisfy { $0 == 0xEE })
  }
}

/// `System.info` at scale: a read must not cost more as the number of
/// processes grows.
final class SystemInfoBenchmarks: XCTestCase {
  func testInfoBesideManyProcessesBenchmark() {
    var costs: [Double] = []
    for live in [100, 20_000] {
      let host = Host(events: 4, threads: 2, processes: live + 16)
      let page = UnsafeMutableRawBufferPointer.allocate(
        byteCount: PublishedSystemInfo.byteCount, alignment: 8)
      host.publishedInfo = PublishedSystemInfo(
        page: page,
        version: SystemVersionFacts(
          osCalVer: 1, libTesseraAbi: 1, buildId: 1, debugImage: false, certified: false),
        machine: SystemMachineFacts(
          arch: 0, pageSize: 16384, cpuCount: 8, performanceCpuCount: 4, memoryTotal: 1 << 33,
          cacheLineSize: 64, features: 0, model: 1),
        kernelVersion: (1, 0, 0),
        device: SystemDeviceFacts(
          deviceClass: 0, dynamicPlatform: 0, formFactor: 0, certified: false, attested: false),
        limits: SystemLimitFacts(
          maxHandles: 1, maxChannelMessageBytes: 1, maxChannelHandles: 1,
          maxChannelQueueMessages: 1, maxChannelQueueBytes: 1, maxPortUserPackets: 1,
          defaultStackSize: 1, maxPathBytes: 1, maxNameBytes: 1, maxFileSize: 1,
          maxMappingBytes: 1, maxThreads: 1, maxProcessesInJob: 1, maxStreamBuffers: 1,
          maxLogMessageBytes: 1))
      for _ in 0..<live { _ = host.process(handles: 1, threads: 1) }
      let process = host.process(handles: 1, threads: 1)
      var calls = SystemInfoCalls(context: host.taskContext(process))
      let rounds = 20_000
      var best = UInt64.max
      for _ in 0..<5 {
        var start = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &start)
        for round in 0..<rounds {
          _ = calls.call(TarwinCall.systemInfo, [UInt64(round % 6), 1, Host.userBase, 96])
        }
        var end = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &end)
        best = min(
          best,
          UInt64(end.tv_sec - start.tv_sec) &* 1_000_000_000
            &+ UInt64(bitPattern: Int64(end.tv_nsec - start.tv_nsec)))
      }
      costs.append(Double(best) / Double(rounds))
      print("SystemInfoBenchmarks beside \(live) processes: info \(costs.last!) ns")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
