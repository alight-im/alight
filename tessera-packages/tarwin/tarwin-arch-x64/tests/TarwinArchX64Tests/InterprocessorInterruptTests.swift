import TarwinArchX64
import Testing

private let all: [X64KernelIPI] = [.reschedule, .remoteCall, .stop]

@Test func fixedKernelIPIsRoundTripThroughTheirVectors() {
  var seen: [UInt8] = []
  for ipi in all {
    guard let vector = ipi.vector else {
      // Only the request that must reach a CPU with interrupts masked has no
      // vector, and it takes no EOI.
      #expect(ipi.deliveredWhileInterruptsMasked && !ipi.needsEndOfInterrupt)
      continue
    }
    #expect(!ipi.deliveredWhileInterruptsMasked && ipi.needsEndOfInterrupt)
    #expect(X64KernelIPI(acknowledgedVector: UInt64(vector)) == ipi)
    #expect(vector >= X64KernelIPI.firstVector && !seen.contains(vector))
    seen.append(vector)
  }
  #expect(seen.count == X64KernelIPI.count - 1)
}

@Test func onlyKernelVectorsClassifyAsKernelIPIs() {
  var classified = 0
  for vector in UInt64(0)...255 where X64KernelIPI(acknowledgedVector: vector) != nil {
    classified += 1
  }
  #expect(classified == X64KernelIPI.count - 1)
  #expect(X64KernelIPI(acknowledgedVector: 2) == nil)
  #expect(X64KernelIPI(acknowledgedVector: UInt64(X64KernelIPI.firstVector) + 256) == nil)
}

@Test func kernelIPICommandsNameTheirTargetAndDeliveryMode() throws {
  for ipi in all {
    let command = try #require(ipi.command(to: 0x1020_3040))
    #expect(command.high == 0x1020_3040)
    // Each command is exactly what the general command constructor forms.
    if let vector = ipi.vector {
      #expect(command == X64InterruptCommand(fixedPhysicalVector: vector, destination: 0x1020_3040))
    } else {
      #expect(command == X64InterruptCommand(vector: 0, deliveryMode: .nmi, destination: 0x1020_3040))
    }
  }
}

@Test func onlyStopIsBroadcastAndItExcludesTheSender() throws {
  #expect(X64KernelIPI.reschedule.broadcastCommand == nil)
  #expect(X64KernelIPI.remoteCall.broadcastCommand == nil)
  let stop = try #require(X64KernelIPI.stop.broadcastCommand)
  #expect(stop == X64InterruptCommand(vector: 0, deliveryMode: .nmi, shorthand: .allExcludingSelf))
  #expect(stop.high == 0)
}

@Test func kernelIPICommandsFormAtScale() {
  let clock = ContinuousClock()
  var sum: UInt64 = 0
  let elapsed = clock.measure {
    for i in 0..<3_000_000 {
      let ipi = all[i % 3]
      if let command = ipi.command(to: UInt32(truncatingIfNeeded: i)) { sum &+= command.value }
      if let back = X64KernelIPI(acknowledgedVector: UInt64(i & 255)) { sum &+= UInt64(back.rawValue) }
    }
  }
  #expect(sum != 0)
  print("x64 kernel IPI: 3000000 commands and classifications in \(elapsed)")
}
