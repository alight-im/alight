import TarwinArchX64
import Testing

@Test func guestSpillLayoutIsTheAssemblyOrder() {
  // The bank is exactly the fourteen registers neither the VMCB nor the
  // VMCS holds, in the order the entry assembly loads and stores them.
  #expect(X64GuestSpill.rbx.rawValue == 0)
  #expect(X64GuestSpill.rcx.rawValue == 1)
  #expect(X64GuestSpill.rdx.rawValue == 2)
  #expect(X64GuestSpill.rsi.rawValue == 3)
  #expect(X64GuestSpill.rdi.rawValue == 4)
  #expect(X64GuestSpill.rbp.rawValue == 5)
  #expect(X64GuestSpill.r8.rawValue == 6)
  #expect(X64GuestSpill.r15.rawValue == 13)
  #expect(X64GuestSpill.count == 14)
}

@Test func guestSpeculationControlNoneIsTheEmptyWord() {
  let control = X64GuestSpeculationControl.none
  #expect(control.rawValue == 0)
  #expect(!control.clearsBuffersBeforeEntry)
  #expect(control.branchHistory == .none)
  #expect(!control.fillsReturnStack)
  #expect(control.barrier == nil)
  #expect(control.kernelControl == nil)
  // The defaulted constructor is exactly the empty word.
  #expect(X64GuestSpeculationControl() == .none)
}

@Test func guestSpeculationControlRoundTripsEveryFieldIndependently() {
  let buffers = X64GuestSpeculationControl(clearBuffersBeforeEntry: true)
  #expect(buffers.clearsBuffersBeforeEntry)
  #expect(buffers.branchHistory == .none)
  #expect(!buffers.fillsReturnStack)
  #expect(buffers.barrier == nil)
  #expect(buffers.kernelControl == nil)

  for clearing in [X64BranchHistoryClearing.none, .short, .long] {
    let control = X64GuestSpeculationControl(branchHistory: clearing)
    #expect(control.branchHistory == clearing)
    #expect(!control.clearsBuffersBeforeEntry)
    #expect(!control.fillsReturnStack)
    // The short and long sequences never alias one another's bits.
    if clearing == .short {
      #expect(X64GuestSpeculationControl(branchHistory: .long).branchHistory == .long)
    }
  }

  let filled = X64GuestSpeculationControl(fillReturnStack: true)
  #expect(filled.fillsReturnStack)
  #expect(filled.branchHistory == .none)
  #expect(filled.barrier == nil)

  for barrier in [X64PredictorBarrier.indirect, .selective] {
    let control = X64GuestSpeculationControl(barrier: barrier)
    #expect(control.barrier == barrier)
    #expect(!control.fillsReturnStack)
    #expect(control.kernelControl == nil)
  }

  let kernelControl = X64GuestSpeculationControl(kernelControl: 0x49)
  #expect(kernelControl.kernelControl == 0x49)
  #expect(kernelControl.barrier == nil)
  #expect(!kernelControl.clearsBuffersBeforeEntry)
}

@Test func guestSpeculationControlComposedWordKeepsEveryField() {
  let control = X64GuestSpeculationControl(
    clearBuffersBeforeEntry: true, branchHistory: .long, fillReturnStack: true,
    barrier: .indirect, kernelControl: 0x8049)
  #expect(control.clearsBuffersBeforeEntry)
  #expect(control.branchHistory == .long)
  #expect(control.fillsReturnStack)
  #expect(control.barrier == .indirect)
  #expect(control.kernelControl == 0x8049)
  // Equal inputs are the same word; no field is lost or reordered.
  #expect(
    control
      == X64GuestSpeculationControl(
        clearBuffersBeforeEntry: true, branchHistory: .long, fillReturnStack: true,
        barrier: .indirect, kernelControl: 0x8049))
  #expect(
    control
      != X64GuestSpeculationControl(
        clearBuffersBeforeEntry: true, branchHistory: .long, fillReturnStack: true,
        barrier: .selective, kernelControl: 0x8049))
  // The kernel control word carries every bit of the sixteen-bit input.
  let wide = X64GuestSpeculationControl(kernelControl: 0xffff)
  #expect(wide.kernelControl == 0xffff)
  #expect(X64GuestSpeculationControl(kernelControl: 0).kernelControl == 0)
}

@Test func vmxRunResultValuesAreTheAssemblyContract() {
  // The entry assembly returns exactly these words: zero is a real VM exit,
  // nonzero the two failure classes whose evidence lives in the VMCS.
  #expect(X64VMXRunResult.exited.rawValue == 0)
  #expect(X64VMXRunResult.noCurrentVMCS.rawValue == 1)
  #expect(X64VMXRunResult.entryFailed.rawValue == 2)
  #expect(X64VMXRunResult(rawValue: 0) == .exited)
  #expect(X64VMXRunResult(rawValue: 1) == .noCurrentVMCS)
  #expect(X64VMXRunResult(rawValue: 2) == .entryFailed)
  // Any other word is outside the contract and must not decode.
  #expect(X64VMXRunResult(rawValue: 3) == nil)
  #expect(X64VMXRunResult(rawValue: UInt64.max) == nil)
}
