import TarwinHV
import Testing

// Additional §34.1 hypervisor behavior pins for the cases now executed by
// the freestanding conformance guest. They cover the host-process production
// mechanisms directly; the guest supplies the same behavioral evidence in the
// on-target harness.

@Test func waitingVcpuBlocksOnlyItsCreatorAndWakesOnInterrupt() {
  var cpu = VirtualCpuState(creator: 7)
  let firstEntry = cpu.begin(7)
  let waitExit = cpu.finish(.wait)
  let blocked = cpu.begin(7, interruptPending: false)
  let woke = cpu.interruptArrived()
  let interruptEntry = cpu.begin(7, interruptPending: true)
  let secondWaitExit = cpu.finish(.wait)
  let denied = cpu.begin(8, interruptPending: true)
  #expect(
    firstEntry == .enter && waitExit == .wait && blocked == .block && woke
      && interruptEntry == .enter && secondWaitExit == .wait && denied == .deny)
}

@Test func cancellingBlockedWaitIsConsumedBeforeTheNextEntry() {
  var cpu = VirtualCpuState(creator: 7)
  let firstEntry = cpu.begin(7)
  let waitExit = cpu.finish(.wait)
  let blocked = cpu.begin(7, interruptPending: false)
  let kick = cpu.requestExit()
  let woke = cpu.interruptArrived()
  let canceled = cpu.begin(7, interruptPending: false)
  let reentered = cpu.begin(7, interruptPending: false)
  let exit = cpu.finish(.hypercall)
  #expect(
    firstEntry == .enter && waitExit == .wait && blocked == .block && kick && woke
      && canceled == .cancel && reentered == .enter && exit == .hypercall)
}

@Test func failedAssignmentEnableRollsBackIsolationInReverseOrder() {
  var assignment = Assignment()
  var events: [String] = []
  func record(_ name: String, _ lease: UInt64) -> Bool {
    events.append(name + ":\(lease)")
    return true
  }
  let result = assignment.assign(
    9, 4, true, false, true, true, true,
    { vm, slot in
      events.append("reserve:\(vm):\(slot)")
      return 77
    },
    { record("dma", $0) }, { record("interrupts", $0) }, { record("mmio", $0) },
    { lease in
      events.append("enable:\(lease)")
      return false
    },
    { record("remove-mmio", $0) }, { record("unroute", $0) }, { record("detach-dma", $0) },
    { record("reset", $0) })
  #expect(
    result == .featureUnavailable && assignment.state == .free && assignment.lease == 0
      && events == [
        "reserve:9:4", "dma:77", "interrupts:77", "mmio:77", "enable:77",
        "remove-mmio:77", "unroute:77", "detach-dma:77", "reset:77",
      ])
}
