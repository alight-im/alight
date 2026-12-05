import TarwinArchHostedMachine
import TarwinMM
import Testing

@testable import TarwinMMHosted

@Test func hostedTaggedMemoryRunsTheTarwinKernelHeapTagContract() throws {
  let machine = try #require(HostedMachine(cpuCount: 1))
  let tagging = try #require(HostedMemoryTagging(machine: machine, pageCount: 1))
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  slabs.withUnsafeMutableBufferPointer { metadata in
    let storage = UnsafeMutableRawBufferPointer(start: tagging.memory.base, count: 1024)
    guard var heap = HeapArena(
      storage: storage, metadata: metadata, policy: .synchronousMTE,
      tags: tagging.kernelHeapPlatform())
    else {
      Issue.record("tagged heap construction")
      return
    }
    let outcome = machine.run(cpu: 0) {
      #expect(machine.setKernelTagChecking(true))
      guard heap.provision(typeID: 19, sizeClass: 32, slots: 2),
        let first = heap.allocate(size: 20, alignment: 16, typeID: 19)
      else {
        Issue.record("tagged heap allocation")
        return false
      }
      let presented = UInt64(UInt(bitPattern: first))
      guard tagging.checkedKernelAccess(presented, byteCount: 20, access: .read) != nil else {
        Issue.record("live tagged pointer did not pass the machine check")
        return false
      }
      guard heap.free(first) else {
        Issue.record("tagged heap free")
        return false
      }
      // Free retags the memory, so the processor-model access through the
      // old logical tag is refused before it reaches memory.
      return tagging.checkedKernelAccess(presented, byteCount: 1, access: .read) == nil
    }
    #expect(outcome == true)
  }
}

@Test func hostedUserCopyValidationAndProcessPolicyUseTheSameMachineTags() throws {
  let machine = try #require(HostedMachine(cpuCount: 1))
  let tagging = try #require(HostedMemoryTagging(machine: machine, pageCount: 1))
  #expect(tagging.memory.setTags(5, at: 16, byteCount: 32))
  let base = UInt(bitPattern: tagging.memory.base) + 16
  let tagged = HeapTags.tag(base, tag: 5, mode: .synchronousMTE)
  let wrong = HeapTags.tag(base, tag: 6, mode: .synchronousMTE)
  #expect(tagging.userCopyTagsValid(pointer: tagged, length: 32))
  #expect(!tagging.userCopyTagsValid(pointer: wrong, length: 1))
  #expect(tagging.userCopyTagsValid(pointer: tagged, length: 0))

  let outcome = machine.run(cpu: 0) {
    guard tagging.applyUserTagPolicy(
      mte: true, systemProcess: false, driver: false, developmentBuild: false)
    else { return false }
    let application = machine.userTagChecking
    guard tagging.applyUserTagPolicy(
      mte: true, systemProcess: true, driver: false, developmentBuild: false)
    else { return false }
    let system = machine.userTagChecking
    guard tagging.applyUserTagPolicy(
      mte: false, systemProcess: false, driver: false, developmentBuild: false)
    else { return false }
    return application == .asymmetric && system == .synchronous
      && machine.userTagChecking == .disabled
  }
  #expect(outcome == true)
}
