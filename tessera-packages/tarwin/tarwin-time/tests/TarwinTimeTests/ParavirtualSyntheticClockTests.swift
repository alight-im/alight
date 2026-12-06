import TarwinTime
import Testing

private let syntheticHostFeatures = ParavirtualHypervisor(
  tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
  stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)

/// Allocate and publish one KVM-compatible scaling record. The test keeps the
/// returned allocation alive for the whole case; production compositions pin
/// the registered record for the life of the virtual CPU.
private func makeClockRecord(
  anchor: UInt64, systemTime: UInt64, multiplier: UInt32, shift: Int8,
  stable: Bool = true
) -> UnsafeMutableRawPointer {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  memory.storeBytes(of: UInt32(1), as: UInt32.self)
  memory.storeBytes(of: anchor, toByteOffset: 8, as: UInt64.self)
  memory.storeBytes(of: systemTime, toByteOffset: 16, as: UInt64.self)
  memory.storeBytes(of: multiplier, toByteOffset: 24, as: UInt32.self)
  memory.storeBytes(of: shift, toByteOffset: 28, as: Int8.self)
  memory.storeBytes(of: stable ? UInt8(1) : UInt8(0), toByteOffset: 29, as: UInt8.self)
  memory.storeBytes(of: UInt32(2), as: UInt32.self)
  return memory
}

@Suite struct ParavirtualSyntheticClockTests {
  @Test func bootstrapUsesExactHostConversionWithoutRoundingTheRationalFrequency() throws {
    // multiplier 0xaaaaaaab and shift zero is approximately, but not exactly,
    // two-thirds of a nanosecond per tick. The synthetic domain must preserve
    // that fixed-point conversion rather than manufacturing an integer hertz.
    let memory = makeClockRecord(
      anchor: 1_000, systemTime: 5_000, multiplier: 0xaaaa_aaab, shift: 0)
    defer { memory.deallocate() }
    var raw = UInt64(1_000)
    let bootstrap = try #require(
      ParavirtualSystemClockBootstrap(
        clockRecord: UnsafeRawPointer(memory), hypervisor: syntheticHostFeatures,
        counter: { raw }, barrier: {}))

    #expect(bootstrap.counter == 5_001)

    raw = 1_750
    let snapshot = try #require(
      ParavirtualCounterSnapshot.read(
        clockRecord: UnsafeRawPointer(memory), hypervisor: syntheticHostFeatures,
        counter: { raw }, barrier: {}))
    let current = ParavirtualSyntheticClock.syntheticCounter(at: snapshot)
    let elapsedNS = snapshot.systemTime - bootstrap.snapshot.systemTime
    let reading = try #require(bootstrap.clocks.read(counter: current))
    #expect(reading.monotonic == elapsedNS)
    #expect(reading.boot == elapsedNS)
    #expect(
      ParavirtualCounterFrequency(snapshot.scale)?.hz == nil,
      "this parity case requires a frequency that integer hertz cannot represent")
  }

  @Test func clockReadsTrackExactForwardConversionAcrossScaleSpace() throws {
    // Sweep irregular counter deltas through the same non-integral rational.
    // Each host sample is converted independently, then compared with the
    // SystemClocks nanosecond result bit for bit: a rounded frequency would
    // accumulate visible divergence over the sweep.
    let memory = makeClockRecord(
      anchor: 40_000, systemTime: 90_000, multiplier: 0xaaaa_aaab, shift: 0)
    defer { memory.deallocate() }
    var raw = UInt64(40_000)
    let bootstrap = try #require(
      ParavirtualSystemClockBootstrap(
        clockRecord: UnsafeRawPointer(memory), hypervisor: syntheticHostFeatures,
        counter: { raw }, barrier: {}))
    var state = UInt64(0x243f_6a88_85a3_08d3)
    for _ in 0..<512 {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      raw += 1 + (state >> 32) % 251
      let snapshot = try #require(
        ParavirtualCounterSnapshot.read(
          clockRecord: UnsafeRawPointer(memory), hypervisor: syntheticHostFeatures,
          counter: { raw }, barrier: {}))
      let synthetic = ParavirtualSyntheticClock.syntheticCounter(at: snapshot)
      #expect(synthetic != ParavirtualSyntheticClock.unreadableCounter)
      #expect(
        ParavirtualSyntheticClock.systemTime(forSyntheticCounter: synthetic)
          == snapshot.systemTime)
      let reading = try #require(bootstrap.clocks.read(counter: synthetic))
      #expect(reading.monotonic == snapshot.systemTime - bootstrap.snapshot.systemTime)
      #expect(reading.boot == reading.monotonic)
    }
  }

  @Test func bootstrapRefusesClockEvidenceThatIsNotMachineStable() throws {
    let memory = makeClockRecord(
      anchor: 0, systemTime: 100, multiplier: 0x8000_0000, shift: 1, stable: false)
    defer { memory.deallocate() }
    let snapshot = try #require(
      ParavirtualCounterSnapshot.read(
        clockRecord: UnsafeRawPointer(memory), hypervisor: syntheticHostFeatures,
        counter: { 0 }, barrier: {}))
    #expect(!snapshot.machineStable)
    #expect(ParavirtualSystemClockBootstrap(snapshot: snapshot) == nil)

    let unstableFeature = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      stableClock: false, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    let stableMemory = makeClockRecord(
      anchor: 0, systemTime: 100, multiplier: 0x8000_0000, shift: 1, stable: true)
    defer { stableMemory.deallocate() }
    #expect(
      ParavirtualSystemClockBootstrap(
        clockRecord: UnsafeRawPointer(stableMemory), hypervisor: unstableFeature,
        counter: { 0 }, barrier: {}) == nil)
  }

  @Test func utcSeedPairsOnlyWithTheSameSnapshotAndStepsTheSyntheticClock() throws {
    let memory = makeClockRecord(
      anchor: 10_000, systemTime: 70_000, multiplier: 0x8000_0000, shift: 1)
    defer { memory.deallocate() }
    let snapshot = try #require(
      ParavirtualCounterSnapshot.read(
        clockRecord: UnsafeRawPointer(memory), hypervisor: syntheticHostFeatures,
        counter: { 10_000 }, barrier: {}))
    let seed = ParavirtualUTCSeed(
      counter: snapshot.counter, systemTime: snapshot.systemTime,
      utc: 1_700_000_000_000_000_000, machineStable: true)
    let wallBase = seed.utc - snapshot.systemTime
    let wallSample = try #require(
      ParavirtualWallClockSample(
        seconds: UInt32(wallBase / 1_000_000_000),
        nanoseconds: UInt32(wallBase % 1_000_000_000)))
    #expect(ParavirtualUTCSeed(wallClock: wallSample, snapshot: snapshot) == seed)

    let wallMemory = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 8)
    wallMemory.initializeMemory(as: UInt8.self, repeating: 0, count: 16)
    defer { wallMemory.deallocate() }
    wallMemory.storeBytes(of: UInt32(2), as: UInt32.self)
    wallMemory.storeBytes(of: wallSample.seconds, toByteOffset: 4, as: UInt32.self)
    wallMemory.storeBytes(of: wallSample.nanoseconds, toByteOffset: 8, as: UInt32.self)
    #expect(
      ParavirtualUTCSeed.read(
        wallClockRecord: UnsafeRawPointer(wallMemory), snapshot: snapshot, barrier: {})
        == seed)
    let composed = try #require(
      ParavirtualSystemClockBootstrap(
        clockRecord: UnsafeRawPointer(memory),
        wallClockRecord: UnsafeRawPointer(wallMemory), hypervisor: syntheticHostFeatures,
        counter: { 10_000 }, barrier: {}))
    #expect(composed.snapshot == snapshot)
    #expect(try #require(composed.clocks.read(counter: composed.counter)).utc == seed.utc)

    let bootstrap = try #require(
      ParavirtualSystemClockBootstrap(snapshot: snapshot, utcSeed: seed))
    let initial = try #require(bootstrap.clocks.read(counter: bootstrap.counter))
    #expect(initial.utc == seed.utc)

    var stepped = try #require(SystemClocks(
      frequency: ParavirtualSyntheticClock.frequency, counter: bootstrap.counter))
    #expect(seed.stepUTCIntoSyntheticClock(into: &stepped))
    let steppedReading = try #require(stepped.read(counter: bootstrap.counter))
    #expect(steppedReading.utc == seed.utc)
    let unstableSeed = ParavirtualUTCSeed(
      counter: seed.counter, systemTime: seed.systemTime, utc: seed.utc + 1,
      machineStable: false)
    #expect(!unstableSeed.stepUTCIntoSyntheticClock(into: &stepped))
    #expect(try #require(stepped.read(counter: bootstrap.counter)).utc == seed.utc)

    let mismatchedCounter = ParavirtualUTCSeed(
      counter: snapshot.counter + 1, systemTime: snapshot.systemTime,
      utc: seed.utc, machineStable: true)
    #expect(ParavirtualSystemClockBootstrap(snapshot: snapshot, utcSeed: mismatchedCounter) == nil)
    let mismatchedTime = ParavirtualUTCSeed(
      counter: snapshot.counter, systemTime: snapshot.systemTime + 1,
      utc: seed.utc, machineStable: true)
    #expect(ParavirtualSystemClockBootstrap(snapshot: snapshot, utcSeed: mismatchedTime) == nil)
  }

  @Test func unrepresentableSystemTimeLeavesZeroAsNoEvidence() throws {
    #expect(ParavirtualSyntheticClock.syntheticCounter(forSystemTime: UInt64.max) == nil)
    let scale = ParavirtualClockSample(
      tscTimestamp: 0, systemTime: UInt64.max, multiplier: 0x8000_0000,
      shift: 1, stable: true)
    let snapshot = ParavirtualCounterSnapshot(
      scale: scale, counter: 0, systemTime: UInt64.max, machineStable: true)
    #expect(
      ParavirtualSyntheticClock.syntheticCounter(at: snapshot)
        == ParavirtualSyntheticClock.unreadableCounter)
    #expect(ParavirtualSystemClockBootstrap(snapshot: snapshot) == nil)
  }
}
