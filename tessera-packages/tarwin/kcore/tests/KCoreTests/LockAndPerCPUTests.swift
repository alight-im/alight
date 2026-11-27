import KCore
import Testing

@Test func rawAndTicketSpinLocksMutuallyExcludeAndUnlock() {
  let raw = RawSpinLock()
  let rawFirst = raw.tryLock()
  let rawSecond = raw.tryLock()
  #expect(rawFirst)
  #expect(!rawSecond)
  raw.unlock()
  let rawValue = raw.withCritical(pause: {}, { 41 + 1 })
  #expect(rawValue == 42)

  let ticket = TicketSpinLock()
  let ticketFirst = ticket.tryLock()
  let ticketSecond = ticket.tryLock()
  #expect(ticketFirst)
  #expect(!ticketSecond)
  ticket.unlock()
  let ticketValue = ticket.withCritical(pause: {}, { 20 + 2 })
  #expect(ticketValue == 22)
}

@Test func perCPUSlotsAreIndependentAndBounded() {
  var raw = [UInt64](repeating: 0, count: 4)
  raw.withUnsafeMutableBufferPointer { storage in
    guard let cpu = PerCPUVariable(storage: storage, cpuCount: 3) else { Issue.record(); return }
    let rejectedZero = PerCPUVariable(storage: storage, cpuCount: 0) == nil
    let rejectedOversize = PerCPUVariable(storage: storage, cpuCount: 5) == nil
    #expect(rejectedZero)
    #expect(rejectedOversize)
    let wroteZero = cpu.withSlot(forCPU: 0) { slot -> Bool in
      slot = 7
      return true
    } ?? false
    let wroteTwo = cpu.withSlot(forCPU: 2) { slot -> Bool in
      slot = 9
      return true
    } ?? false
    let rejectedThree = cpu.withSlot(forCPU: 3) { slot -> Bool in
      slot = 11
      return true
    } == nil
    #expect(wroteZero)
    #expect(wroteTwo)
    #expect(rejectedThree)
    #expect(storage[0] == 7)
    #expect(storage[1] == 0)
    #expect(storage[2] == 9)
  }
}
