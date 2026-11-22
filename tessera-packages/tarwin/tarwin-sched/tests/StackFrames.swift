// Compiled only by bootstrap-stack.sh: instantiates the generic scheduler
// heart so the frames of its specializations are measured with the module's
// own.
import TarwinSched

struct FrameMachine: SchedulerMachine {
  var switches: UInt64 = 0
  mutating func save(thread: UInt64) { switches &+= 1 }
  mutating func restore(thread: UInt64) { switches &+= 1 }
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func enterIdle(state: Int?) {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

/// What a per-CPU area is to the kernel: the heart is a stored property, so
/// its initializer writes the queue where it will live.
struct Area: ~Copyable {
  var heart: SchedulerHeart<FrameMachine>
  var started: UInt64

  init(now: UInt64) {
    heart = SchedulerHeart(now: now, identity: 1, machine: FrameMachine())
    started = now
  }

  init(now: UInt64, extending slots: UnsafeMutableBufferPointer<SchedulerQueueSlot>) {
    heart = unsafe SchedulerHeart(now: now, identity: 2, machine: FrameMachine(), extending: slots)
    started = now
  }
}

nonisolated(unsafe) var area = Area(now: 0)
nonisolated(unsafe) var extendedArea = Area(
  now: 0, extending: UnsafeMutableBufferPointer(start: nil, count: 0))

@_cdecl("stack_frames_create")
public func create(_ id: UInt64) -> Bool {
  area.heart.create(id: id, qos: SchedClass.normal)
    && extendedArea.heart.create(id: id, qos: SchedClass.normal)
}
