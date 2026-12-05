#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import TarwinBoot
import Testing

@testable import TVMM
@testable import TVMMLinux

// The KVM call gate against the HV-015 contract, driven through the same
// call binding and vCPU backend that run on Tarwin. These run only where
// the host has a usable /dev/kvm.

private let kvmAvailable: Bool = KvmCallGate() != nil

private let mmio: UInt64 = 0xe000_0000
private let codeAddress: UInt64 = 0x1000
private let scratch: UInt64 = 0x8000
private let ramLength: UInt64 = 2 << 20

/// One machine with 2 MiB of RAM at zero, `code` at its entry, and a boot
/// vCPU in long mode that belongs to the calling thread.
final class GateGuest<Gate: TvmmHostGate> {
  let gate: Gate
  let hypervisor: TvmmNativeHypervisor<Gate>
  let machine: UInt64
  let memory: UInt64
  let ram: UnsafeMutableRawBufferPointer
  let cpu: TvmmNativeCpu

  init(gate: Gate, code: [UInt8]) throws {
    self.gate = gate
    hypervisor = TvmmNativeHypervisor(gate: gate)
    machine = try hypervisor.createMachine(
      TvmmMachineConfiguration(
        architecture: .x64, addressBits: 48, cpuFeatures: 0, nested: false, confidential: false)
    ).get()
    memory = try #require(gate.createMemory(length: ramLength))
    ram = try #require(gate.bytes(ofMemory: memory))
    try hypervisor.map(
      machine: machine, memory: memory, offset: 0, length: ramLength, guestAddress: 0,
      permissions: [.read, .write, .execute]
    ).get()
    let environment = try #require(
      TvmmX64BootEnvironment.compose(
        tables: GuestAperture(base: 0x1_0000, length: 0x1_0000),
        identity: [
          GuestAperture(base: 0, length: ramLength), GuestAperture(base: mmio, length: 4096),
        ]))
    ram.baseAddress!.advanced(by: 0x1_0000).copyMemory(
      from: environment.tableBytes, byteCount: environment.tableBytes.count)
    ram.baseAddress!.advanced(by: Int(codeAddress)).copyMemory(from: code, byteCount: code.count)
    cpu = TvmmNativeCpu(
      architecture: .x64, handle: try hypervisor.createCpu(machine: machine, index: 0).get(),
      index: 0, port: hypervisor)
    #expect(cpu.prepareInitialBoot(entry: codeAddress, state: .x64(rdi: 0), system: environment.system))
    #expect(cpu.writeIntegerRegister(3, value: mmio))  // RBX
    #expect(cpu.writeIntegerRegister(6, value: scratch))  // RSI
  }

  deinit {
    gate.close(handle: cpu.handle)
    gate.close(handle: machine)
    gate.close(handle: memory)
  }

  func dirty(pages: Int) throws -> [UInt64] {
    var found: [UInt64] = []
    try hypervisor.dirtyLog(
      machine: machine, guestAddress: 0, length: UInt64(pages) * 4096, pageSize: 4096
    ) { first, words in
      for (index, word) in words.enumerated() {
        for bit in 0..<64 where word >> UInt64(bit) & 1 != 0 {
          found.append(first + UInt64(index * 64 + bit) * 4096)
        }
      }
    }.get()
    return found
  }
}

private typealias Guest = GateGuest<KvmCallGate>
extension GateGuest where Gate == KvmCallGate {
  convenience init(code: [UInt8]) throws {
    try self.init(gate: try #require(KvmCallGate()), code: code)
  }
}

@Test(.enabled(if: kvmAvailable))
func kvmGateReportsEachExitAndCompletesLoadsThroughTheCompletionSet() throws {
  let guest = try Guest(code: [
    0x8b, 0x03,  // mov eax, [rbx]
    0xe6, 0x80,  // out 0x80, al
    0x89, 0x43, 0x08,  // mov [rbx + 8], eax
    0xe4, 0x71,  // in al, 0x71
    0x88, 0x06,  // mov [rsi], al
    0x0f, 0x0b,  // ud2: no handler, so the machine shuts down
  ])
  let cpu = guest.cpu

  let load = try #require(cpu.run())
  #expect(load.reason == .mmio)
  #expect(load.address == mmio)
  #expect(load.width == 4)
  #expect(!load.write)
  // A load must be completed before the vCPU runs again.
  #expect(cpu.run() == nil)
  #expect(cpu.completeMmioRead(register: Int(load.registerIndex), width: 4, value: 0x1234_5678))

  let out = try #require(cpu.run())
  #expect(out.reason == .portIo)
  #expect(out.portIO?.port == 0x80)
  #expect(out.portIO?.input == false)
  #expect(out.data == 0x78)
  #expect(cpu.completePortOutput(port: 0x80, width: 1, data: out.data))

  let store = try #require(cpu.run())
  #expect(store.reason == .mmio)
  #expect(store.address == mmio + 8)
  #expect(store.write)
  #expect(store.data == 0x1234_5678)
  #expect(cpu.completeMmioWrite(width: 4, data: store.data))

  let input = try #require(cpu.run())
  #expect(input.portIO?.port == 0x71)
  #expect(input.portIO?.input == true)

  // Dirty state is consumed by reading it; the guest's next store is the
  // only page a later read reports.
  _ = try guest.dirty(pages: 512)
  #expect(try guest.dirty(pages: 512).isEmpty)
  #expect(cpu.completePortInput(port: 0x71, width: 1, value: 0xab))

  let end = try #require(cpu.run())
  #expect(end.reason == .shutdown)
  #expect(guest.ram[Int(scratch)] == 0xab)
  // The store's page is reported (alongside whatever the processor itself
  // wrote, such as accessed bits in the page tables), once.
  #expect(try guest.dirty(pages: 512).contains(scratch))
  #expect(try guest.dirty(pages: 512).isEmpty)
}

/// KVM reports one repeated string instruction as one exit with packed
/// elements. The gate exposes each element as a scalar port transaction and
/// lets KVM perform the architectural memory and register iteration only
/// after the last element has been serviced.
@Test(.enabled(if: kvmAvailable))
func kvmGateSplitsRepeatedStringPortIOIntoScalarDeviceTransactions() throws {
  let guest = try Guest(code: [
    0xba, 0x80, 0, 0, 0,  // mov edx, 0x80
    0xb9, 3, 0, 0, 0,  // mov ecx, 3
    0xf3, 0x6e,  // rep outsb
    0xba, 0x71, 0, 0, 0,  // mov edx, 0x71
    0xb9, 3, 0, 0, 0,  // mov ecx, 3
    0xf3, 0x6c,  // rep insb
    0x0f, 0x0b,  // ud2
  ])
  guest.ram[Int(scratch)] = 0xaa
  guest.ram[Int(scratch) + 1] = 0xbb
  guest.ram[Int(scratch) + 2] = 0xcc
  let cpu = guest.cpu
  #expect(cpu.writeIntegerRegister(7, value: scratch + 16))  // RDI

  for byte in [UInt64(0xaa), 0xbb, 0xcc] {
    let out = try #require(cpu.run())
    #expect(out.reason == .portIo)
    #expect(out.portIO?.port == 0x80)
    #expect(out.portIO?.input == false)
    #expect(out.portIO?.string == false)
    #expect(out.portIO?.count == 1)
    #expect(out.data == byte)
    #expect(cpu.completePortOutput(port: 0x80, width: 1, data: out.data))
  }
  for byte in [UInt64(0x31), 0x32, 0x33] {
    let input = try #require(cpu.run())
    #expect(input.reason == .portIo)
    #expect(input.portIO?.port == 0x71)
    #expect(input.portIO?.input == true)
    #expect(input.portIO?.string == false)
    #expect(input.portIO?.count == 1)
    #expect(cpu.completePortInput(port: 0x71, width: 1, value: byte))
  }
  #expect(try #require(cpu.run()).reason == .shutdown)
  #expect(guest.ram[Int(scratch) + 16] == 0x31)
  #expect(guest.ram[Int(scratch) + 17] == 0x32)
  #expect(guest.ram[Int(scratch) + 18] == 0x33)
  #expect(cpu.integerRegister(1) == 0)  // RCX
  #expect(cpu.integerRegister(6) == scratch + 3)  // RSI
  #expect(cpu.integerRegister(7) == scratch + 19)  // RDI
}

@Test(.enabled(if: kvmAvailable))
func kvmGateExitRequestIsLatchedAndWakesAnIdleCpu() throws {
  let guest = try Guest(code: [0xe6, 0x80, 0xf4])  // out 0x80, al; hlt
  let cpu = guest.cpu

  // Requested before the vCPU is entered: the next run returns canceled
  // without running the guest, and only that run.
  #expect(cpu.requestExit())
  #expect(try #require(cpu.run()).reason == .canceled)
  #expect(try #require(cpu.run()).portIO?.port == 0x80)
  #expect(cpu.completePortOutput(port: 0x80, width: 1, data: 0))

  // The guest idles with interrupts off: the run blocks in the kernel
  // until another thread requests the exit. While execution owns the vCPU,
  // closing its handle is refused: the machine and its memory may be closed
  // only after that execution has left the kernel.
  final class CloseAnswer: @unchecked Sendable { var closeWhileRunning = true }
  let answer = CloseAnswer()
  let hypervisor = guest.hypervisor
  let gate = guest.gate
  let handle = cpu.handle
  let waker = try #require(
    HostThread {
      usleep(50_000)
      answer.closeWhileRunning = gate.close(handle: handle)
      _ = hypervisor.requestExit(cpu: handle)
    })
  #expect(try #require(cpu.run()).reason == .canceled)
  waker.join()
  #expect(!answer.closeWhileRunning)
  #expect(gate.close(handle: handle))
}

@Test(.enabled(if: kvmAvailable))
func kvmGateCpuBelongsToTheThreadThatCreatedIt() throws {
  let guest = try Guest(code: [0xf4])
  let hypervisor = guest.hypervisor
  let handle = guest.cpu.handle
  final class Answer: @unchecked Sendable { var ran = true }
  let answer = Answer()
  let other = try #require(
    HostThread {
      var words = [UInt64](repeating: 0, count: TvmmExitWire.wordCount)
      answer.ran = words.withUnsafeMutableBufferPointer { hypervisor.run(cpu: handle, exit: $0) }
    })
  other.join()
  #expect(!answer.ran)
}

@Test(.enabled(if: kvmAvailable))
func kvmGateMapsAreExactAndHandlesAreTyped() throws {
  let guest = try Guest(code: [0xf4])
  let hypervisor = guest.hypervisor
  func map(_ memory: UInt64, at address: UInt64, length: UInt64 = 4096) -> Bool {
    if case .success = hypervisor.map(
      machine: guest.machine, memory: memory, offset: 0, length: length, guestAddress: address,
      permissions: [.read, .write])
    {
      return true
    }
    return false
  }
  func unmap(_ address: UInt64, _ length: UInt64) -> Bool {
    if case .success = hypervisor.unmap(machine: guest.machine, guestAddress: address, length: length) {
      return true
    }
    return false
  }
  // Over existing guest memory, unaligned, past the object, or not a
  // memory object at all.
  #expect(!map(guest.memory, at: 0x1000))
  #expect(!map(guest.memory, at: 0x40_0800))
  #expect(!map(guest.memory, at: 0x40_0000, length: ramLength + 4096))
  #expect(!map(guest.machine, at: 0x40_0000))
  #expect(map(guest.memory, at: 0x40_0000, length: 8192))
  // A second vCPU with the same index, or on a handle that is no machine.
  #expect((try? hypervisor.createCpu(machine: guest.machine, index: 0).get()) == nil)
  #expect((try? hypervisor.createCpu(machine: guest.memory, index: 1).get()) == nil)
  // Unmapping removes whole mappings, once.
  #expect(!unmap(0x40_0000, 4096))
  #expect(unmap(0x40_0000, 8192))
  #expect(!unmap(0x40_0000, 8192))
  #expect(map(guest.memory, at: 0x40_0000, length: 8192))
}

@Test(.enabled(if: kvmAvailable))
func kvmGateRefusesWhatThisHostCannotProvide() throws {
  let gate = try #require(KvmCallGate())
  let hypervisor = TvmmNativeHypervisor(gate: gate)
  for (architecture, nested, confidential) in [
    (MachineCpuArchitecture.aarch64, false, false), (.x64, true, false), (.x64, false, true),
  ] {
    let made = hypervisor.createMachine(
      TvmmMachineConfiguration(
        architecture: architecture, addressBits: 48, cpuFeatures: 0, nested: nested,
        confidential: confidential))
    #expect((try? made.get()) == nil)
  }
}

/// The cost of one exit round trip through the whole native path: the
/// call binding, the gate, KVM, and the exit record decode.
@Test(.enabled(if: kvmAvailable))
func kvmGateExitRoundTripBenchmark() throws {
  let exits = 200_000
  var code: [UInt8] = [0xb9]  // mov ecx, exits
  code += (0..<4).map { UInt8(truncatingIfNeeded: exits >> (8 * $0)) }
  code += [0xe6, 0x80, 0xe2, 0xfc, 0x0f, 0x0b]  // out 0x80, al; loop; ud2
  let guest = try Guest(code: code)
  let start = ContinuousClock.now
  var seen = 0
  while let exit = guest.cpu.run(), exit.reason == .portIo {
    seen += 1
    guard guest.cpu.completePortOutput(port: 0x80, width: 1, data: exit.data) else { break }
  }
  let elapsed = ContinuousClock.now - start
  #expect(seen == exits)
  func each(_ time: Duration) -> Int64 {
    (time.components.seconds * 1_000_000_000 + time.components.attoseconds / 1_000_000_000)
      / Int64(exits)
  }
  // The same path without entering the guest (a latched exit request), to
  // tell the gate's own cost from the processor's world switch.
  let idle = try Guest(code: [0xf4])
  let idleStart = ContinuousClock.now
  for _ in 0..<exits {
    guard idle.cpu.requestExit(), idle.cpu.run()?.reason == .canceled else {
      Issue.record("a latched exit request did not cancel the run")
      break
    }
  }
  let idleElapsed = ContinuousClock.now - idleStart
  print(
    "kvm gate: \(exits) port exits, \(each(elapsed)) ns per round trip; "
      + "\(each(idleElapsed)) ns per canceled run")
}

// MARK: Complete vCPU context (HV-028, VM-046)

/// A guest that leaves a value in CR2 and in a register, stops at a port
/// write, and afterwards stores both to memory.
private let contextCode: [UInt8] = [
  0x48, 0xb8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,  // mov rax, imm64
  0x0f, 0x22, 0xd0,  // mov cr2, rax
  0x48, 0xc7, 0xc2, 0x21, 0x43, 0x65, 0x07,  // mov rdx, 0x07654321
  0xe6, 0x80,  // out 0x80, al
  0x0f, 0x20, 0xd1,  // mov rcx, cr2
  0x48, 0x89, 0x0e,  // mov [rsi], rcx
  0x48, 0x89, 0x56, 0x08,  // mov [rsi + 8], rdx
  0x0f, 0x0b,  // ud2
]

@Test(.enabled(if: kvmAvailable))
func kvmStoppedCpuStateMovesAGuestToAFreshMachineOnceSettled() throws {
  let first = try Guest(code: contextCode)
  let out = try #require(first.cpu.run())
  #expect(out.reason == .portIo)
  // The port write is still owed its completion: not a settled vCPU.
  #expect(first.cpu.stoppedState() == nil)
  #expect(first.cpu.completePortOutput(port: 0x80, width: 1, data: out.data))
  #expect(first.cpu.requestExit())
  #expect(first.cpu.run()?.reason == .canceled)
  let record = try #require(first.cpu.stoppedState())

  // A machine that never ran: same memory, a vCPU in its reset state.
  let second = try Guest(code: contextCode)
  second.ram.copyMemory(from: UnsafeRawBufferPointer(first.ram))
  // A record that is not whole is refused, and the vCPU does not run.
  #expect(!second.cpu.restoreStoppedState(Array(record.dropLast())))
  #expect(second.cpu.run() == nil)
  try #require(second.cpu.restoreStoppedState(record))
  #expect(second.cpu.run()?.reason == .shutdown)
  #expect(second.ram.load(fromByteOffset: Int(scratch), as: UInt64.self) == 0x1122_3344_5566_7788)
  #expect(second.ram.load(fromByteOffset: Int(scratch) + 8, as: UInt64.self) == 0x0765_4321)
  // The first machine was not disturbed by having its state taken.
  #expect(first.cpu.run()?.reason == .shutdown)
  #expect(first.ram.load(fromByteOffset: Int(scratch), as: UInt64.self) == 0x1122_3344_5566_7788)
}

/// Taking and installing a whole vCPU context through the gate.
@Test(.enabled(if: kvmAvailable))
func kvmStoppedCpuStateBenchmark() throws {
  let guest = try Guest(code: contextCode)
  let record = try #require(guest.cpu.stoppedState())
  let rounds = 2_000
  let start = ContinuousClock.now
  for _ in 0..<rounds {
    guard guest.cpu.restoreStoppedState(record), guest.cpu.stoppedState() != nil else {
      Issue.record("the context did not round trip")
      break
    }
  }
  let elapsed = ContinuousClock.now - start
  let each =
    (elapsed.components.seconds * 1_000_000_000 + elapsed.components.attoseconds / 1_000_000_000)
    / Int64(rounds)
  print("kvm gate: \(each) ns per vCPU context capture + restore (\(record.count) bytes)")
}

// MARK: A Linux guest

let linuxKernel = ProcessInfo.processInfo.environment["TVMM_LINUX_KERNEL"]
let linuxInitrd = ProcessInfo.processInfo.environment["TVMM_LINUX_INITRD"]

/// Boots Linux to user space on tvmm's machine: the kernel finds the
/// virtio devices through ACPI and ECAM, the guest's init copies the disk's
/// first block to its second, answers a line typed on the console, and
/// powers off; with more than one processor the guest starts the others
/// itself and reports them all online. Needs a kernel image and the initramfs of
/// `tests/linux-guest` (see make-initrd.sh).
@Test(
  .enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil), arguments: [1, 4])
func linuxGuestBootsToUserSpaceUsesItsDevicesAndPowersOff(cpus: Int) throws {
  try expectLinuxGuestBoots(cpus: cpus) { LinuxGuest.run($0) }
}

/// The guest scenario of `tests/linux-guest`, over whichever hypervisor
/// `run` boots the configuration on.
func expectLinuxGuestBoots(
  cpus: Int, run: (LinuxGuestConfiguration) -> Result<TvmmMachineEnd, LinuxGuestError>
) throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))

  let token = (0..<4096).map { _ in UInt8.random(in: 0...255) }
  let disk = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-linux-\(UUID().uuidString).img")
  try Data(token + [UInt8](repeating: 0, count: 3 * 4096)).write(to: disk)
  defer { try? FileManager.default.removeItem(at: disk) }

  var toGuest: [Int32] = [0, 0]
  var fromGuest: [Int32] = [0, 0]
  #expect(pipe(&toGuest) == 0 && pipe(&fromGuest) == 0)
  let word = "typed-\(UInt32.random(in: 0...UInt32.max))"

  // The console's reader: types the word once the guest says it is ready.
  final class Seen: @unchecked Sendable { var text = "" }
  let seen = Seen()
  let (output, input) = (fromGuest[0], toGuest[1])
  let reader = try #require(
    HostThread {
      var typed = false
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        seen.text += String(decoding: buffer[..<count], as: UTF8.self)
        if !typed, seen.text.contains("tvmm-guest-ready") {
          typed = true
          let line = Array((word + "\n").utf8)
          _ = write(input, line, line.count)
        }
      }
    })

  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 256 << 20)
  configuration.cpus = cpus
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1"
  configuration.disks = [disk.path]
  configuration.consoleOutput = fromGuest[1]
  configuration.consoleInput = toGuest[0]
  let end = run(configuration)
  close(fromGuest[1])
  reader.join()
  for descriptor in [fromGuest[0], toGuest[0], toGuest[1]] { close(descriptor) }

  #expect(end == .success(.shutdown))
  #expect(seen.text.contains("tvmm-guest-cpus:\(cpus):"))
  #expect(seen.text.contains("tvmm-guest-heard:\(word):"))
  let after = [UInt8](try Data(contentsOf: disk))
  #expect(Array(after[4096..<8192]) == token)
}
#endif

#if os(Linux) && arch(x86_64)
/// A memory object shows a file's range in place of its own memory
/// (VM-060): the bytes there are the file's, also past what the file held
/// when it was shown; what is written through a writable showing is in
/// the file, what is written through another is not; and a range shown
/// nothing is zero-filled memory again, the ranges beside it untouched.
@Test(.enabled(if: KvmCallGate() != nil))
func kvmMemoryObjectShowsFileRanges() throws {
  let gate = try #require(KvmCallGate())
  #expect(gate.showsFiles)
  let path = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-show-\(UInt32.random(in: 0...UInt32.max))")
  defer { try? FileManager.default.removeItem(at: path) }
  let contents = Data((0..<12_288).map { UInt8(truncatingIfNeeded: $0 / 7) })
  try contents.write(to: path)
  let descriptor = open(path.path, O_RDWR)
  try #require(descriptor >= 0)
  defer { close(descriptor) }

  let memory = try #require(gate.createMemory(length: 8 * 4096))
  defer { gate.close(handle: memory) }
  let bytes = try #require(gate.bytes(ofMemory: memory))
  bytes[4096] = 0x11
  bytes[5 * 4096] = 0x77
  // The file's second and third pages and one past its end, at the
  // object's second page on.
  #expect(
    gate.show(
      file: descriptor, fileOffset: 4096, writable: true, inMemory: memory, offset: 4096,
      length: 3 * 4096))
  #expect(Data(bytes[4096..<3 * 4096]) == contents[4096...])
  #expect(bytes[5 * 4096] == 0x77 && bytes[0] == 0)
  bytes[4096 + 5] = 0xee
  var byte: UInt8 = 0
  #expect(pread(descriptor, &byte, 1, 4096 + 5) == 1 && byte == 0xee)
  // The file grows under the range shown.
  byte = 0x42
  #expect(pwrite(descriptor, &byte, 1, 3 * 4096 + 9) == 1)
  #expect(bytes[3 * 4096 + 9] == 0x42)

  // Not writable: what is written stays in the object.
  #expect(
    gate.show(
      file: descriptor, fileOffset: 0, writable: false, inMemory: memory, offset: 6 * 4096,
      length: 4096))
  #expect(bytes[6 * 4096 + 70] == contents[70])
  bytes[6 * 4096 + 70] = 0x99
  #expect(pread(descriptor, &byte, 1, 70) == 1 && byte == contents[70])

  #expect(gate.showNothing(inMemory: memory, offset: 4096, length: 4096))
  #expect(bytes[4096 + 5] == 0 && bytes[2 * 4096] == contents[2 * 4096])
  #expect(pread(descriptor, &byte, 1, 4096 + 5) == 1 && byte == 0xee)

  // Ranges that are not whole pages inside the object are refused.
  #expect(!gate.show(file: descriptor, fileOffset: 0, writable: true, inMemory: memory, offset: 7 * 4096, length: 2 * 4096))
  #expect(!gate.show(file: descriptor, fileOffset: 100, writable: true, inMemory: memory, offset: 0, length: 4096))
  #expect(!gate.showNothing(inMemory: memory, offset: 100, length: 4096))
  #expect(!gate.show(file: descriptor, fileOffset: 0, writable: true, inMemory: memory + 1000, offset: 0, length: 4096))
}
#endif
