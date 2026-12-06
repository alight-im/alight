import Testing

@testable import TarwinArchX64

private struct SerializationMachine: X64InstructionCacheMachine {
  var serializations = 0
  mutating func serializeInstructionFetch() { serializations += 1 }
}

@Test func instructionPublicationAcceptsExactlyOneCanonicalHalfAtEitherPagingWidth() throws {
  let userBase = UInt64(1) << 32
  let user = try #require(
    X64InstructionPublication(address: userBase, count: 17, la57: false))
  #expect(user.space == .user)
  #expect(user.lastByte == userBase + 16)

  let lastUser = try #require(
    X64InstructionPublication(
      address: (UInt64(1) << 47) - 1, count: 1, la57: false))
  #expect(lastUser.space == .user)
  #expect(lastUser.lastByte == (UInt64(1) << 47) - 1)

  let kernel = try #require(
    X64InstructionPublication(
      address: x64KernelHalfBase(la57: false), count: 4, la57: false))
  #expect(kernel.space == .kernel)

  let top = try #require(
    X64InstructionPublication(address: UInt64.max, count: 1, la57: false))
  #expect(top.space == .kernel)
  #expect(top.lastByte == UInt64.max)

  let la57User = try #require(
    X64InstructionPublication(
      address: (UInt64(1) << 56) - 1, count: 1, la57: true))
  #expect(la57User.space == .user)
  #expect(
    X64InstructionPublication(
      address: (UInt64(1) << 56) - 1, count: 1, la57: false) == nil)
}

@Test func malformedInstructionRangesAreRefusedBeforeSerialization() throws {
  #expect(X64InstructionPublication(address: 0, count: 1, la57: false) == nil)
  #expect(X64InstructionPublication(address: UInt64(1) << 32, count: 0, la57: false) == nil)
  #expect(X64InstructionPublication(address: UInt64.max, count: 2, la57: false) == nil)
  // Crossing from the low canonical half into the non-canonical hole is not
  // one x64 instruction range even where the arithmetic does not overflow.
  #expect(
    X64InstructionPublication(
      address: (UInt64(1) << 47) - 1, count: 2, la57: false) == nil)
  // Nor is a range crossing the kernel base backward into the hole.
  #expect(
    X64InstructionPublication(
      address: x64KernelHalfBase(la57: false) - 1, count: 2, la57: false) == nil)

  var machine = SerializationMachine()
  #expect(
    !x64PublishInstructionRange(
      address: (UInt64(1) << 47) - 1, count: 2, la57: false, machine: &machine))
  #expect(machine.serializations == 0)
}

@Test func publicationSerializesTheExecutingCPUOnceAfterValidatedStores() throws {
  let publication = try #require(
    X64InstructionPublication(address: UInt64(1) << 32, count: 32, la57: false))
  var machine = SerializationMachine()
  x64PublishInstructions(publication, machine: &machine)
  #expect(machine.serializations == 1)

  #expect(
    x64PublishInstructionRange(
      address: x64KernelHalfBase(la57: false), count: 1, la57: false,
      machine: &machine))
  #expect(machine.serializations == 2)
}

@Test func batchValidationIsWholeBeforeWriteAndPublicationSerializesOnce() throws {
  let firstAddress = UInt64(1) << 32
  let secondAddress = x64KernelHalfBase(la57: false)
  var inputs = [
    (address: firstAddress, count: UInt64(8)),
    (address: secondAddress, count: UInt64(8)),
  ]
  var outputStorage = [X64InstructionPublication](
    repeating: try #require(X64InstructionPublication(address: firstAddress, count: 1, la57: false)),
    count: 2)

  inputs.withUnsafeBufferPointer { inputBuffer in
    outputStorage.withUnsafeMutableBufferPointer { outputBuffer in
      #expect(
        x64InstructionPublicationBatch(
          inputs: inputBuffer, la57: false, outputs: outputBuffer))
    }
  }
  #expect(outputStorage[0].space == .user)
  #expect(outputStorage[1].space == .kernel)
  #expect(outputStorage[0].precedes(outputStorage[1]) == false)

  var machine = SerializationMachine()
  outputStorage.withUnsafeBufferPointer { publications in
    #expect(x64PublishInstructionBatch(publications: publications, machine: &machine))
  }
  #expect(machine.serializations == 1)

  // A malformed second element leaves the caller's output storage untouched:
  // an incomplete logical patch never becomes a partially staged publication.
  let replacement = try #require(
    X64InstructionPublication(address: firstAddress + 0x1000, count: 1, la57: false))
  outputStorage[0] = replacement
  outputStorage[1] = replacement
  inputs[1] = (address: (UInt64(1) << 47) - 1, count: 2)
  inputs.withUnsafeBufferPointer { inputBuffer in
    outputStorage.withUnsafeMutableBufferPointer { outputBuffer in
      #expect(
        !x64InstructionPublicationBatch(
          inputs: inputBuffer, la57: false, outputs: outputBuffer))
    }
  }
  #expect(outputStorage[0] == replacement)
  #expect(outputStorage[1] == replacement)
}

@Test func instructionPublicationValidationRunsAtScale() {
  let clock = ContinuousClock()
  var accepted: UInt64 = 0
  let elapsed = clock.measure {
    for i in 0..<100_000 {
      let user = X64InstructionPublication(
        address: (UInt64(1) << 32) + UInt64(i * 16), count: 16, la57: i & 1 == 0)
      let kernel = X64InstructionPublication(
        address: x64KernelHalfBase(la57: i & 1 == 0) + UInt64(i * 16),
        count: 16, la57: i & 1 == 0)
      if user != nil { accepted &+= 1 }
      if kernel != nil { accepted &+= 1 }
    }
  }
  #expect(accepted == 200_000)
  print("x64 instruction publication: 200000 validations in \(elapsed)")
}
