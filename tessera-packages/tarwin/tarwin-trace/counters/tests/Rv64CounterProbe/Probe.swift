// Section 28.3 on an rv64 hart: the performance monitoring extension of
// the machine's firmware and the counter CSRs, driven through
// `RvPmuSupervisor`, count for sessions as `CpuCounters` schedules them.
// The probe is the kernel, in supervisor mode; nothing runs in user mode,
// so a session that counts user mode only must count nothing while one
// that counts the kernel counts everything the probe executes.
//
// A nonzero result of `probe_main` is the step that failed.

import TarwinCounters

@_extern(c, "probe_spin") func spin(_ rounds: UInt64)
@_extern(c, "probe_table_address") func tableAddress() -> UInt64
@_extern(c, "probe_table_bytes") func tableBytes() -> UInt64

@_cdecl("probe_main")
func probeMain() -> UInt64 {
  let capacity: UInt64 = 64
  guard let bytes = CounterSessions.regionBytes(capacity: capacity), bytes <= tableBytes(),
    // Boot.S reserves `probe_table_bytes` zeroed, 64-byte aligned bytes at
    // this address for the probe alone.
    let start = UnsafeMutableRawPointer(bitPattern: UInt(tableAddress())),
    let sessions = CounterSessions(
      region: UnsafeMutableRawBufferPointer(start: start, count: Int(bytes)),
      capacity: capacity)
  else { return 1 }
  // The overflow flags are polled: the probe runs with interrupts masked,
  // and `overflow` does what the interrupt handler would call.
  guard
    var unit = RvPmu(access: RvPmuSupervisor(), overflowInterrupt: true)
  else { return 2 }
  var cpu = CpuCounters(hardware: unit, sessions: sessions)
  cpu.switched(thread: 7, process: 3)

  guard let everything = CounterSelection(event: .cycles, user: true, kernel: true),
    let userOnly = CounterSelection(event: .cycles),
    let instructions = CounterSelection(event: .instructions, user: true, kernel: true),
    let userInstructions = CounterSelection(event: .instructions),
    let sampled = CounterSelection(
      event: .instructions, user: true, kernel: true, period: CounterSelection.minimumPeriod)
  else { return 3 }

  // Cycles: the kernel's are counted for the system session and not for
  // the thread's own.
  let system = cpu.start(.system, target: 0, everything)
  let own = cpu.start(.thread, target: 7, userOnly)
  guard system != 0, own != 0, cpu.scheduledCount == 2 else { return 4 }
  spin(200_000)
  guard let first = cpu.read(system), first != 0 else { return 5 }
  spin(200_000)
  guard let second = cpu.read(system), second > first else { return 6 }
  guard cpu.read(own) == 0 else { return 7 }

  // Instructions retired: a loop of known length is counted to within the
  // few instructions around it, and not at all for user mode.
  let retired = cpu.start(.system, target: 0, instructions)
  let ownRetired = cpu.start(.thread, target: 7, userInstructions)
  guard retired != 0, ownRetired != 0, cpu.scheduledCount == 4 else { return 8 }
  guard let before = cpu.read(retired) else { return 9 }
  let rounds: UInt64 = 300_000
  spin(rounds)
  guard let after = cpu.read(retired) else { return 9 }
  let counted = after - before
  guard counted >= 2 * rounds, counted < 2 * rounds + 20_000 else { return 10 }
  guard cpu.read(ownRetired) == 0 else { return 11 }

  // A thread session stops counting when its thread leaves the CPU and a
  // system session does not.
  cpu.switched(thread: 8, process: 3)
  guard cpu.scheduledCount == 2 else { return 12 }
  cpu.switched(thread: 7, process: 3)
  guard cpu.scheduledCount == 4 else { return 12 }

  // Sampling: the counter overflows once a period, every overflow is one
  // sample, and the total stays every instruction.
  guard cpu.stop(ownRetired, elsewhere: {}) == 0 else { return 13 }
  let sampling = cpu.start(.system, target: 0, sampled)
  guard sampling != 0, cpu.scheduledCount == 4 else { return 14 }
  var samples: UInt64 = 0
  var wrong = false
  var round = 0
  while round < 400 {
    spin(1_000)
    // The hart raises a counter's overflow flag when the counter wraps;
    // read the count as the running system does before checking.
    _ = cpu.read(sampling)
    cpu.overflow { token, _ in
      samples += 1
      if token != sampling { wrong = true }
    }
    round += 1
  }
  guard !wrong, let total = cpu.read(sampling), total >= 400 * 2_000 else { return 15 }
  let periods = total / CounterSelection.minimumPeriod
  // One sample a period; a poll that comes late merges none, because a
  // round is shorter than a period.
  guard samples >= periods - 1, samples <= periods + 1 else { return 16 }
  guard sessions.samples(sampling) == samples else { return 17 }

  // Stopping answers at least what was last read and frees the counters.
  guard let final = cpu.stop(system, elsewhere: {}), final >= second else { return 18 }
  guard cpu.stop(retired, elsewhere: {}) != nil, cpu.stop(sampling, elsewhere: {}) != nil,
    cpu.stop(own, elsewhere: {}) == 0
  else { return 19 }
  guard cpu.scheduledCount == 0, cpu.read(system) == nil, sessions.targeted == 0 else {
    return 20
  }
  // Nothing counts once every session is stopped. The firmware has
  // forgotten every event, so a new unit admitted now claims a counter
  // again; that counter counts while started and does not count once
  // stopped, read back through its CSR.
  guard var again = RvPmu(access: RvPmuSupervisor(), overflowInterrupt: true) else { return 21 }
  guard let empty = CounterSelection(event: .cycles, user: true, kernel: true),
    let slot = again.claim(empty, busy: 0)
  else { return 22 }
  again.start(slot, value: 0, interrupt: false)
  spin(10_000)
  let running = again.read(slot)
  spin(10_000)
  guard again.read(slot) > running else { return 23 }
  again.stop(slot)
  let halted = again.read(slot)
  spin(10_000)
  guard again.read(slot) == halted else { return 24 }
  again.release(slot)
  return 0
}
