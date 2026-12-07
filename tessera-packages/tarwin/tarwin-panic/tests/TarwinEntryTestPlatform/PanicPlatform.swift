import Foundation
import KCore
import XCTest

import TarwinPanic
import TarwinPanicEntry

/// The machine behind the `tarwin_panic_platform_*` symbols: threads stand in
/// for CPUs, and a journal records what the entries asked of the platform.
public final class World: @unchecked Sendable {
  private let lock = NSLock()
  public let cpuCount: UInt32
  private let storage: UnsafeMutableRawBufferPointer?

  private var offline = Set<UInt32>()
  /// CPUs that ignore the maskable stop interrupt.
  private var masked = Set<UInt32>()
  private var pending: [UInt32: UInt8] = [:]
  private var contexts: [UInt32: UInt] = [:]
  private var finished = false
  private var running = 0
  private var clock: UInt64 = 1_000

  public private(set) var journal: [String] = []
  public private(set) var halted = Set<UInt32>()
  public private(set) var returned = Set<UInt32>()
  public private(set) var published: [[UInt8]] = []
  public private(set) var recorded: [[UInt8]] = []
  public private(set) var statuses: [PanicCaptureStatus] = []
  public private(set) var registers: [[UInt8]] = []
  public private(set) var frames: [[UInt64]] = []
  public private(set) var captureContexts: [UInt32: UInt] = [:]
  public var recordAnswer: UInt8 = 2

  /// A machine whose panic entries are installed, or one still in early boot.
  public init(cpus: UInt32, installed: Bool = true, image: KernelImageKind = .release) {
    cpuCount = cpus
    guard installed else {
      storage = nil
      return
    }
    let bytes = panicEntryBytesRequired(cpuCount: cpus, registerCapacity: 16, frameCapacity: 4)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
    storage = memory
    let budget = PanicStopBudget(
      interruptNanoseconds: 500_000_000, forcedNanoseconds: 500_000_000, pollLimit: 1 << 40)!
    precondition(
      installPanicEntry(
        storage: memory, cpuCount: cpus, registerCapacity: 16, frameCapacity: 4, image: image,
        budget: budget))
  }

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }

  public func setOffline(_ cpu: UInt32) { locked { _ = offline.insert(cpu) } }
  public func setMasked(_ cpu: UInt32) { locked { _ = masked.insert(cpu) } }
  public func note(_ entry: String) { locked { journal.append(entry) } }

  // MARK: CPUs

  public static var currentCPU: UInt32 {
    (Thread.current.threadDictionary["tarwin.cpu"] as? UInt32) ?? 0
  }

  /// Run `body` as `cpu`. It is expected to end in a halt; a return is noted.
  public func run(on cpu: UInt32, _ body: @escaping @Sendable () -> Void) {
    locked { running += 1 }
    Thread.detachNewThread { [self] in
      Thread.current.threadDictionary["tarwin.cpu"] = cpu
      body()
      locked {
        _ = returned.insert(cpu)
        running -= 1
      }
    }
  }

  /// A CPU doing ordinary work: it takes a stop interrupt when one is sent,
  /// with `context` as its interrupted context.
  public func idle(_ cpu: UInt32, context: UInt = 0) {
    locked { contexts[cpu] = context }
    run(on: cpu) { [self] in
      while true {
        let (source, done) = locked { (pending.removeValue(forKey: cpu), finished) }
        if done { return }
        if let source {
          tarwin_panic_stop_entry(source, UnsafeRawPointer(bitPattern: context))
        }
        Thread.sleep(forTimeInterval: 0.0005)
      }
    }
  }

  /// Wait until `cpus` have halted.
  public func waitForHalt(of cpus: Set<UInt32>, file: StaticString = #filePath, line: UInt = #line) {
    let deadline = Date().addingTimeInterval(60)
    while Date() < deadline {
      if locked({ cpus.isSubset(of: halted) }) { return }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTFail("CPUs \(cpus.subtracting(locked { halted })) never halted", file: file, line: line)
  }

  /// Wait until the platform has been asked for `entry`.
  public func waitForJournal(_ entry: String, file: StaticString = #filePath, line: UInt = #line) {
    let deadline = Date().addingTimeInterval(60)
    while Date() < deadline {
      if locked({ journal.contains(entry) }) { return }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTFail("the platform was never asked for \(entry)", file: file, line: line)
  }

  /// End the test: CPUs that did not halt leave their loops.
  public func finish() {
    locked { finished = true }
    let deadline = Date().addingTimeInterval(60)
    while Date() < deadline {
      if locked({ running - halted.count <= 0 }) { break }
      Thread.sleep(forTimeInterval: 0.001)
    }
    // Halted threads never touch the storage again.
    storage?.deallocate()
  }

  // MARK: Behind the platform symbols

  public func now() -> UInt64 {
    locked {
      // Time passes only once every CPU that can answer a pending stop has:
      // the budgets then run out for exactly the CPUs that cannot.
      if pending.isEmpty { clock += 100_000_000 }
      return clock
    }
  }
  public func isOnline(_ cpu: UInt32) -> Bool { locked { !offline.contains(cpu) } }
  public func capture(_ cpu: UInt32, _ context: UnsafeRawPointer?) {
    locked {
      journal.append("capture \(cpu)")
      captureContexts[cpu] = UInt(bitPattern: context)
    }
    for offset in 0..<8 as Range<UInt32> {
      _ = tarwin_panic_capture_register_byte_entry(cpu, offset, UInt8(cpu * 16 + offset))
    }
    _ = tarwin_panic_capture_frame_entry(cpu, 0x1000 + UInt64(cpu))
  }
  public func publish(_ bytes: [UInt8]) {
    locked {
      journal.append("publish")
      published.append(bytes)
    }
  }
  public func requestStop(excluding cpu: UInt32) {
    locked {
      journal.append("stop-all")
      for other in 0..<cpuCount
      where other != cpu && !offline.contains(other) && !masked.contains(other)
        && !halted.contains(other)
      {
        pending[other] = 1
      }
    }
  }
  public func forceStop(_ cpu: UInt32) {
    locked {
      journal.append("force \(cpu)")
      pending[cpu] = 2
    }
  }
  public func writeRecord(_ bytes: [UInt8]) -> UInt8 {
    var seen: [PanicCaptureStatus] = []
    var saved: [[UInt8]] = []
    var traces: [[UInt64]] = []
    let found: Void? = withPanicState { _, area in
      for cpu in 0..<cpuCount {
        seen.append(area.status(cpu: cpu))
        saved.append(
          (0..<area.registerByteCount(cpu: cpu)).map { area.registerByte(cpu: cpu, offset: $0) })
        traces.append((0..<area.frameCount(cpu: cpu)).map { area.frame(cpu: cpu, index: $0) })
      }
    }
    return locked {
      journal.append("record")
      recorded.append(bytes)
      statuses = seen
      registers = saved
      frames = traces
      return found == nil ? 0 : recordAnswer
    }
  }
  public func halt(_ cpu: UInt32) -> Never {
    locked {
      if halted.insert(cpu).inserted { journal.append("halt \(cpu)") }
    }
    while true { Thread.sleep(forTimeInterval: 3600) }
  }
}

nonisolated(unsafe) public var world: World!

// The entries, called through their linked symbols as the kernel's assembly
// and other packages call them.
@_extern(c, "tarwin_stack_check_failed") public func tarwin_stack_check_failed_entry()
@_extern(c, "tarwin_panic_stop")
public func tarwin_panic_stop_entry(_ source: UInt8, _ context: UnsafeRawPointer?)
@_extern(c, "tarwin_panic_in_progress") public func tarwin_panic_in_progress_entry() -> Bool
@_extern(c, "tarwin_panic_capture_register_byte")
public func tarwin_panic_capture_register_byte_entry(_ cpu: UInt32, _ offset: UInt32, _ value: UInt8)
  -> Bool
@_extern(c, "tarwin_panic_capture_frame")
public func tarwin_panic_capture_frame_entry(_ cpu: UInt32, _ pc: UInt64) -> Bool
@_extern(c, "tarwin_assertion_failed")
public func tarwin_assertion_failed_entry(_ site: UInt64, _ pc: UInt64)
@_extern(c, "tarwin_assert")
public func tarwin_assert_entry(_ condition: UInt8, _ site: UInt64, _ pc: UInt64)
@_extern(c, "tarwin_allocator_corruption")
public func tarwin_allocator_corruption_entry(
  _ address: UInt64, _ type: UInt64, _ check: UInt64, _ pc: UInt64)
@_extern(c, "tarwin_lock_order_cycle")
public func tarwin_lock_order_cycle_entry(_ held: UInt64, _ acquiring: UInt64, _ pc: UInt64)

// MARK: The composition's symbols

@_cdecl("tarwin_panic_platform_cpu") func mockCPU() -> UInt32 { World.currentCPU }
@_cdecl("tarwin_panic_platform_mask_interrupts") func mockMask() {}
@_cdecl("tarwin_panic_platform_monotonic_now") func mockNow() -> UInt64 { world.now() }
@_cdecl("tarwin_panic_platform_relax") func mockRelax() { Thread.sleep(forTimeInterval: 0.0002) }
@_cdecl("tarwin_panic_platform_is_online") func mockOnline(_ cpu: UInt32) -> Bool {
  world.isOnline(cpu)
}
@_cdecl("tarwin_panic_platform_capture")
func mockCapture(_ cpu: UInt32, _ context: UnsafeRawPointer?) { world.capture(cpu, context) }
@_cdecl("tarwin_panic_platform_extend_watchdog") func mockWatchdog() { world.note("watchdog") }
@_cdecl("tarwin_panic_platform_publish")
func mockPublish(_ bytes: UnsafePointer<UInt8>, _ count: Int) {
  world.publish(Array(UnsafeBufferPointer(start: bytes, count: count)))
}
@_cdecl("tarwin_panic_platform_request_stop") func mockRequestStop(_ cpu: UInt32) {
  world.requestStop(excluding: cpu)
}
@_cdecl("tarwin_panic_platform_force_stop") func mockForceStop(_ cpu: UInt32) {
  world.forceStop(cpu)
}
@_cdecl("tarwin_panic_platform_write_record")
func mockWriteRecord(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt8 {
  world.writeRecord(Array(UnsafeBufferPointer(start: bytes, count: count)))
}
@_cdecl("tarwin_panic_platform_write_kernel_dump") func mockDump() -> Bool {
  world.note("dump")
  return true
}
@_cdecl("tarwin_panic_platform_reset") func mockReset() { world.note("reset") }
@_cdecl("tarwin_panic_platform_halt") func mockHalt() { world.halt(World.currentCPU) }
