import KCore
import XCTest

@testable import TarwinArchHostedMachine

final class ExecutionProtectionTests: XCTestCase {
  private let codeAt: UInt = 0x2000_0000
  private let dataAt: UInt = 0x3000_0000

  /// One executable user page and one writable one, on a single CPU.
  private func withUserProgram(
    _ body: (HostedMachine, HostedAddressSpace, _ code: UnsafeMutableRawPointer) throws -> Void
  ) throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let page = hostPageBytes()
    let memory = try XCTUnwrap(hostAllocatePages(bytes: 2 * page))
    defer { hostReleasePages(memory, bytes: 2 * page) }
    let space = HostedAddressSpace(machine: machine)
    XCTAssertTrue(space.map(codeAt, host: memory, pageCount: 1, access: [.read, .execute]))
    XCTAssertTrue(space.map(dataAt, host: memory + page, pageCount: 1, access: [.read, .write]))
    try machine.run(cpu: 0) {
      machine.activate(space)
      try body(machine, space, memory)
    }!
  }

  func testUserCodeRunsOnlyFromExecutablePages() throws {
    try withUserProgram { machine, space, _ in
      XCTAssertNil(machine.userFetch(at: UInt64(codeAt)))
      XCTAssertEqual(
        machine.userFetch(at: UInt64(dataAt)), .access(address: UInt64(dataAt), access: .execute))
      XCTAssertEqual(
        machine.userFetch(at: 0x5000_0000), .access(address: 0x5000_0000, access: .execute))
      // Data can be written but what is written there cannot be run, and
      // code cannot be written through the user copies.
      let copy = HostedUserCopy(machine: machine)
      XCTAssertTrue(copy.storeUserByte(1, to: UInt64(dataAt)))
      XCTAssertFalse(copy.storeUserByte(1, to: UInt64(codeAt)))
      // Dropping the permission stops execution once it returns.
      XCTAssertTrue(space.protect(codeAt, pageCount: 1, access: .read))
      XCTAssertNotNil(machine.userFetch(at: UInt64(codeAt)))
    }
  }

  func testExecuteOnlyCodeIsNotReadableThroughUserCopies() throws {
    try withUserProgram { machine, space, _ in
      XCTAssertTrue(space.protect(codeAt, pageCount: 1, access: .execute))
      XCTAssertNil(machine.userFetch(at: UInt64(codeAt)))
      XCTAssertNil(HostedUserCopy(machine: machine).loadUserByte(from: UInt64(codeAt)))
    }
  }

  func testWritableExecutablePagesAreCounted() throws {
    try withUserProgram { _, space, code in
      XCTAssertEqual(space.writableExecutablePageCount, 0)
      XCTAssertTrue(space.protect(dataAt, pageCount: 1, access: [.read, .write, .execute]))
      XCTAssertEqual(space.writableExecutablePageCount, 1)
      XCTAssertTrue(space.protect(dataAt, pageCount: 1, access: [.read, .execute]))
      XCTAssertEqual(space.writableExecutablePageCount, 0)
      let other: UInt = 0x6000_0000
      XCTAssertTrue(space.map(other, host: code, pageCount: 1, access: [.write, .execute]))
      XCTAssertEqual(space.writableExecutablePageCount, 1)
      XCTAssertEqual(space.unmap(other, pageCount: 1), 1)
      XCTAssertEqual(space.writableExecutablePageCount, 0)
      // A shadow stack is never code.
      XCTAssertFalse(space.map(other, host: code, pageCount: 1, access: [.shadowStack, .execute]))
    }
  }

  func testACPUComesOnlineWithNoControlsAndKeepsItsOwn() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertEqual(machine.executionControls(ofCPU: 0), [])
    XCTAssertNil(machine.executionControls(ofCPU: 2))
    XCTAssertFalse(machine.setExecutionControls(.all))
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.executionControls, [])
      XCTAssertTrue(machine.setExecutionControls(.all))
      XCTAssertEqual(machine.executionControls(ofCPU: 0), .all)
      let other = machine.start(cpu: 1) {
        // The first CPU's controls are not this one's.
        XCTAssertEqual(machine.executionControls, [])
        machine.setExecutionControls([.neverAccessUser])
        XCTAssertEqual(machine.executionControls(ofCPU: 0), .all)
      }
      other?.join()
      XCTAssertEqual(machine.executionControls, .all)
    }
    // Offline, and online again: the controls did not survive.
    XCTAssertEqual(machine.executionControls(ofCPU: 0), [])
    machine.run(cpu: 0) { XCTAssertEqual(machine.executionControls, []) }
  }

  func testTheKernelExecutesUserMemoryOnlyWhileNothingForbidsIt() throws {
    try withUserProgram { machine, _, _ in
      // Without the control the hardware runs user code as the kernel.
      XCTAssertNil(machine.kernelFetch(at: UInt64(codeAt)))
      XCTAssertEqual(machine.kernelUserExecutionCount, 1)
      XCTAssertEqual(
        machine.kernelFetch(at: UInt64(dataAt)), .access(address: UInt64(dataAt), access: .execute))
      machine.setExecutionControls(.neverExecuteUser)
      let fault = try XCTUnwrap(machine.kernelFetch(at: UInt64(codeAt)))
      XCTAssertEqual(fault, .privileged(address: UInt64(codeAt), access: .execute))
      XCTAssertEqual(machine.kernelUserExecutionCount, 1)
      // User code itself still runs.
      XCTAssertNil(machine.userFetch(at: UInt64(codeAt)))
      // The kernel's own fault is a panic.
      var frame = HostedTrapFrame(origin: .kernel)
      machine.setExceptionHandler { _, _, _ in }
      XCTAssertEqual(machine.takeExecutionFault(fault, frame: &frame), .kernelPanic)
    }
  }

  func testTheKernelTouchesUserMemoryOnlyThroughItsCopyRoutines() throws {
    try withUserProgram { machine, _, _ in
      let copy = HostedUserCopy(machine: machine)
      XCTAssertTrue(copy.storeUserByte(7, to: UInt64(dataAt)))
      XCTAssertEqual(try machine.kernelDirectLoad(from: UInt64(dataAt)).get(), 7)
      XCTAssertNil(machine.kernelDirectStore(9, to: UInt64(dataAt)))
      XCTAssertEqual(machine.kernelUserAccessCount, 2)
      // Permissions still hold for a direct access.
      XCTAssertEqual(
        machine.kernelDirectStore(1, to: UInt64(codeAt)),
        .access(address: UInt64(codeAt), access: .write))

      machine.setExecutionControls(.neverAccessUser)
      XCTAssertEqual(
        machine.kernelDirectLoad(from: UInt64(dataAt)),
        .failure(.privileged(address: UInt64(dataAt), access: .read)))
      XCTAssertEqual(
        machine.kernelDirectStore(1, to: UInt64(dataAt)),
        .privileged(address: UInt64(dataAt), access: .write))
      XCTAssertEqual(machine.kernelUserAccessCount, 2)
      // The copy routines are unaffected and see the earlier store.
      XCTAssertEqual(copy.loadUserByte(from: UInt64(dataAt)), 9)
      XCTAssertTrue(copy.storeUserByte(3, to: UInt64(dataAt)))
    }
  }

  func testKernelIndirectBranchesMustReachALandingPad() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let code = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 16)
    defer { code.deallocate() }
    code.initializeMemory(as: UInt8.self, repeating: 0)
    HostedBranchTarget.write(to: code.baseAddress! + 16)
    HostedBranchTarget.write(to: code.baseAddress! + 60)
    let base = UInt64(UInt(bitPattern: code.baseAddress!))
    let data = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    defer { data.deallocate() }
    HostedBranchTarget.write(to: data.baseAddress!)
    let dataAddress = UInt64(UInt(bitPattern: data.baseAddress!))

    XCTAssertTrue(machine.declareKernelCode(UnsafeRawBufferPointer(code)))
    // Overlapping declarations are refused.
    XCTAssertFalse(machine.declareKernelCode(UnsafeRawBufferPointer(rebasing: code[8..<24])))
    machine.run(cpu: 0) {
      // Unchecked, a branch into the middle of a function is taken.
      XCTAssertNil(machine.kernelIndirectBranch(to: base + 32))
      XCTAssertEqual(machine.untrackedKernelBranchCount, 1)
      XCTAssertNil(machine.kernelIndirectBranch(to: base + 16))
      XCTAssertEqual(machine.untrackedKernelBranchCount, 1)

      machine.setExecutionControls(.branchTargets)
      XCTAssertNil(machine.kernelIndirectBranch(to: base + 16))
      XCTAssertNil(machine.kernelIndirectBranch(to: base + 60))
      XCTAssertEqual(machine.kernelIndirectBranch(to: base + 32), .branchTarget(address: base + 32))
      // A pad's bytes at an address that is not an instruction's.
      XCTAssertEqual(machine.kernelIndirectBranch(to: base + 17), .branchTarget(address: base + 17))
      // Direct branches and falling through are not checked.
      XCTAssertNil(machine.kernelFetch(at: base + 32))
      // Kernel data is never executed, whatever its bytes are.
      XCTAssertEqual(
        machine.kernelIndirectBranch(to: dataAddress),
        .access(address: dataAddress, access: .execute))
      XCTAssertEqual(machine.untrackedKernelBranchCount, 1)
    }
    XCTAssertTrue(machine.removeKernelCode(UnsafeRawBufferPointer(code)))
    XCTAssertFalse(machine.removeKernelCode(UnsafeRawBufferPointer(code)))
    machine.run(cpu: 0) {
      XCTAssertNotNil(machine.kernelFetch(at: base + 16))
    }
  }

  func testUserIndirectBranchesFollowTheThreadsTracking() throws {
    try withUserProgram { machine, _, code in
      HostedBranchTarget.write(to: code + 64)
      let pad = UInt64(codeAt) + 64
      let middle = UInt64(codeAt) + 128
      XCTAssertNil(machine.userIndirectBranch(to: middle))
      XCTAssertTrue(machine.setUserBranchTracking(true))
      XCTAssertEqual(machine.userIndirectBranch(to: middle), .branchTarget(address: middle))
      XCTAssertNil(machine.userIndirectBranch(to: pad))
      XCTAssertNil(machine.userFetch(at: middle))
      // A user control-flow fault goes to the process, section 11.4.
      var frame = HostedTrapFrame(origin: .user)
      machine.setExceptionHandler { _, _, _ in }
      XCTAssertEqual(
        machine.takeExecutionFault(.branchTarget(address: middle), frame: &frame),
        .userFault(.controlFlow))
      // The next thread does not track.
      machine.setUserBranchTracking(false)
      XCTAssertNil(machine.userIndirectBranch(to: middle))
    }
  }

  func testSignedPointersAuthenticateOnlyAsTheyWereSigned() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertNil(machine.signPointer(0x1000, modifier: 0, key: .instructionA))
    machine.run(cpu: 0) {
      let pointer: UInt64 = 0x7fff_1234_5678
      // With signing off both instructions do nothing.
      XCTAssertEqual(machine.signPointer(pointer, modifier: 5, key: .instructionA), pointer)
      XCTAssertEqual(machine.authenticatePointer(pointer, modifier: 6, key: .dataB), .success(pointer))

      machine.setExecutionControls(.pointerSigning)
      var keys = HostedPointerKeys()
      keys.instructionA = HostedPointerKeyValue(low: 0x1111, high: 0x2222)
      keys.instructionB = HostedPointerKeyValue(low: 0x3333, high: 0x4444)
      keys[.dataA] = HostedPointerKeyValue(low: 0x5555, high: 0x6666)
      XCTAssertTrue(machine.installPointerKeys(keys))
      XCTAssertEqual(machine.pointerKeys, keys)

      let slot: UInt64 = 0xffff_8000_0000_1000
      let signed = machine.signPointer(pointer, modifier: slot, key: .instructionA)!
      XCTAssertNotEqual(signed, pointer)
      XCTAssertEqual(HostedSignedPointer.strip(signed), pointer)
      XCTAssertEqual(
        machine.authenticatePointer(signed, modifier: slot, key: .instructionA), .success(pointer))
      // Moved to another slot, another key, another target, or unsigned.
      XCTAssertEqual(
        machine.authenticatePointer(signed, modifier: slot + 8, key: .instructionA),
        .failure(.authentication(pointer: signed)))
      XCTAssertEqual(
        machine.authenticatePointer(signed, modifier: slot, key: .instructionB),
        .failure(.authentication(pointer: signed)))
      XCTAssertEqual(
        machine.authenticatePointer(signed ^ 0x10, modifier: slot, key: .instructionA),
        .failure(.authentication(pointer: signed ^ 0x10)))
      XCTAssertEqual(
        machine.authenticatePointer(pointer, modifier: slot, key: .instructionA),
        .failure(.authentication(pointer: pointer)))
      // Another thread's keys do not authenticate it.
      var other = keys
      other.instructionA.low ^= 1
      machine.installPointerKeys(other)
      XCTAssertEqual(
        machine.authenticatePointer(signed, modifier: slot, key: .instructionA),
        .failure(.authentication(pointer: signed)))
      machine.installPointerKeys(keys)
      XCTAssertEqual(
        machine.authenticatePointer(signed, modifier: slot, key: .instructionA), .success(pointer))
      // There is no room for a signature in a pointer that uses its top bits.
      XCTAssertNil(machine.signPointer(signed, modifier: slot, key: .instructionA))
      XCTAssertEqual(HostedExecutionFault.authentication(pointer: signed).cause, .controlFlow)
    }
  }

  func testKernelMaintainedTablesCheckTheSameWay() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let unit = try XCTUnwrap(
      HostedTranslationUnit(machine: machine, largePageOrders: [4]))
    let page = unit.pageBytes
    let memory = try XCTUnwrap(hostAllocatePages(bytes: 64 * page))
    defer { hostReleasePages(memory, bytes: 64 * page) }
    let table = unit.makeTable()
    let code = UInt64(codeAt)
    let data = UInt64(dataAt)
    XCTAssertTrue(table.map(code, host: memory, pageCount: 1, access: [.read, .execute]))
    XCTAssertTrue(table.map(data, host: memory + page, pageCount: 1, access: [.read, .write]))
    HostedBranchTarget.write(to: memory + 8)
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1, flushLocal: true))
      XCTAssertNil(unit.userFetch(at: code))
      XCTAssertEqual(unit.userFetch(at: data), .access(address: data, access: .execute))
      machine.setUserBranchTracking(true)
      XCTAssertNil(unit.userIndirectBranch(to: code + 8))
      XCTAssertEqual(unit.userIndirectBranch(to: code + 16), .branchTarget(address: code + 16))

      XCTAssertNil(unit.kernelFetch(at: code))
      XCTAssertNil(unit.kernelDirectStore(4, to: data))
      XCTAssertEqual(unit.kernelDirectLoad(from: data), .success(4))
      machine.setExecutionControls([.neverExecuteUser, .neverAccessUser, .branchTargets])
      XCTAssertEqual(unit.kernelFetch(at: code), .privileged(address: code, access: .execute))
      XCTAssertEqual(
        unit.kernelIndirectBranch(to: code + 8), .privileged(address: code + 8, access: .execute))
      XCTAssertEqual(
        unit.kernelDirectLoad(from: data), .failure(.privileged(address: data, access: .read)))

      // The permission is cached like any other: code made non-executable
      // still runs on a CPU that ran it until the kernel invalidates.
      XCTAssertNil(unit.userFetch(at: code))
      XCTAssertTrue(table.protect(code, pageCount: 1, access: .read))
      XCTAssertNil(unit.userFetch(at: code))
      XCTAssertTrue(unit.invalidateLocal(identifier: 1, address: code, pageCount: 1))
      XCTAssertNotNil(unit.userFetch(at: code))
    }

    // What the tables hold writable and executable, by the page.
    XCTAssertEqual(table.writableExecutablePageCount, 0)
    XCTAssertTrue(table.protect(data, pageCount: 1, access: [.read, .write, .execute]))
    XCTAssertEqual(table.writableExecutablePageCount, 1)
    let large = UInt64(16 * page) * 1024
    let aligned = UnsafeMutableRawPointer(
      bitPattern: (UInt(bitPattern: memory) + UInt(16 * page) - 1) & ~(UInt(16 * page) - 1))!
    XCTAssertTrue(table.mapLarge(large, host: aligned, order: 4, access: [.read, .write, .execute]))
    XCTAssertEqual(table.writableExecutablePageCount, 17)
    XCTAssertTrue(table.split(large, order: 4))
    XCTAssertEqual(table.writableExecutablePageCount, 17)
    XCTAssertTrue(table.protect(large, pageCount: 4, access: [.read, .execute]))
    XCTAssertEqual(table.writableExecutablePageCount, 13)
    XCTAssertFalse(table.protectLarge(large, order: 4, access: .read))
    XCTAssertEqual(table.unmap(large, pageCount: 16), 16)
    XCTAssertEqual(table.writableExecutablePageCount, 1)
    table.removeAll()
    XCTAssertEqual(table.writableExecutablePageCount, 0)
  }
}
