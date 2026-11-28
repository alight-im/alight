import TarwinHV
import Testing

// Tarwin §34 massive-scale conformance over §23/§32's virtual-machine
// populations: the full per-process virtual-machine population admitted
// exactly, and the full 512-vCPU machine population carrying independent run,
// cancellation, wait and wake state at once. Host component evidence; the
// on-target acceptance keys still require execution on Tarwin.

private func scaleHostCapabilities() -> GuestCapabilities {
  GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: true, confidential: true, attestation: true, nestedConfidential: true,
    addressBits: 48, cpuFeatures: 0xffff_ffff)
}

@Test func fullVirtualMachinePopulationAdmitsExactlyEveryLiveGuest() {
  let host = scaleHostCapabilities()
  guard
    let configuration = VirtualMachineConfiguration(
      architecture: .x64, interruptController: .localApic, addressBits: 48,
      cpuFeatures: 3, nested: false, confidential: false)
  else {
    Issue.record("valid scale guest configuration refused")
    return
  }

  // Walk the live count through the entire population rather than probing
  // only the endpoints: every admission below the full count succeeds, the
  // count really is live state, and the admission at the full count is the
  // sole refusal in the sweep.
  var live: UInt64 = 0
  var failures = 0
  while live < 64 {
    if admitGuest(host, configuration, true, false, live) != .ok { failures += 1 }
    live += 1
  }
  #expect(failures == 0)
  #expect(live == 64)
  #expect(admitGuest(host, configuration, true, false, live) == .limit)

  // Releasing one member makes exactly one further admission possible; the
  // count is population accounting, not a one-way creation counter.
  live -= 1
  #expect(admitGuest(host, configuration, true, false, live) == .ok)
  live += 1
  #expect(admitGuest(host, configuration, true, false, live) == .limit)
}

@Test func maximumVcpuPopulationKeepsEveryRunStateIndependent() {
  // Admit all 512 slots of one machine. Presence and count both matter on
  // every step: a fresh slot succeeds until the population is full, while a
  // present slot and a full machine are distinct refusals.
  var present = [Bool](repeating: false, count: 512)
  var states = (0..<512).map { VirtualCpuState(creator: UInt64(20_000 + $0)) }
  var count: UInt64 = 0
  var admissionFailures = 0
  for index in 0..<512 {
    if admitVcpu(UInt64(index), present[index], count) != .ok {
      admissionFailures += 1
      continue
    }
    present[index] = true
    count += 1
  }
  #expect(admissionFailures == 0)
  #expect(count == 512)
  #expect(admitVcpu(0, true, 1) == .busy)
  #expect(admitVcpu(0, true, count) == .limit)
  #expect(admitVcpu(511, false, count) == .limit)
  #expect(admitVcpu(512, false, count) == .limit)

  // Every one of the 512 vCPUs is tied to its own creator. A wrong-thread
  // entry is denied without publishing the vCPU as running; the creator can
  // enter, reentry is busy, and normal completion clears the run state.
  var runFailures = 0
  for index in 0..<512 {
    let creator = UInt64(20_000 + index)
    let denied = states[index].begin(creator + 100_000)
    if denied != .deny || states[index].running { runFailures += 1 }
    let entered = states[index].begin(creator)
    if entered != .enter || !states[index].running { runFailures += 1 }
    let reentered = states[index].begin(creator)
    if reentered != .busy { runFailures += 1 }
    let finished = states[index].finish(.hypercall)
    if finished != .hypercall || states[index].running || states[index].waiting {
      runFailures += 1
    }
  }
  #expect(runFailures == 0)

  // Now exercise cancellation across the entire population: a latched exit
  // request is consumed by the creator's next begin, does not enter the
  // guest, and leaves no cancellation state behind for the following entry.
  var cancellationFailures = 0
  for index in 0..<512 {
    let creator = UInt64(20_000 + index)
    _ = states[index].requestExit()
    let canceled = states[index].begin(creator)
    if canceled != .cancel || states[index].running { cancellationFailures += 1 }
    let cleanEntry = states[index].begin(creator)
    if cleanEntry != .enter { cancellationFailures += 1 }
    _ = states[index].finish(.shutdown)
  }
  #expect(cancellationFailures == 0)

  // Idle waiting is a population-wide state machine, not a flag checked for
  // one vCPU: each waits, blocks on reentry with no interrupt, is woken when
  // one arrives, enters with it deliverable, and finishes with wait state
  // cleared.
  var idleFailures = 0
  for index in 0..<512 {
    let creator = UInt64(20_000 + index)
    let firstEntry = states[index].begin(creator)
    if firstEntry != .enter { idleFailures += 1 }
    let waitExit = states[index].finish(.wait)
    if waitExit != .wait || !states[index].waiting { idleFailures += 1 }
    let blocked = states[index].begin(creator, interruptPending: false)
    if blocked != .block || !states[index].blocked || states[index].running {
      idleFailures += 1
    }
    if !states[index].interruptArrived() || states[index].blocked { idleFailures += 1 }
    let entered = states[index].begin(creator, interruptPending: true)
    if entered != .enter || states[index].waiting || !states[index].running {
      idleFailures += 1
    }
    let finalExit = states[index].finish(.wait)
    if finalExit != .wait || states[index].running || !states[index].waiting {
      idleFailures += 1
    }
  }
  #expect(idleFailures == 0)

  // A final cross-population view: no vCPU is running, all are still idle in
  // wait-for-interrupt, and a cancellation while none is blocked is latched
  // rather than kicking or waking a thread that does not exist.
  var finalFailures = 0
  for index in 0..<512 {
    if states[index].running || !states[index].waiting || states[index].blocked {
      finalFailures += 1
    }
    let effect = states[index].requestExitEffect()
    if effect != .latched { finalFailures += 1 }
  }
  #expect(finalFailures == 0)
}
