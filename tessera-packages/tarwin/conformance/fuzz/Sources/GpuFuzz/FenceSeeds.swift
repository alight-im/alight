/// Starting inputs for `GpuFenceFuzz`: valid interleavings of waits, signals,
/// cancels and disconnects beside deliberately hostile ones, so mutation
/// starts inside the state machine rather than at its first check.
enum FenceSeeds {
  /// One operation chunk: kind, handle selector, value selector, the value's
  /// four bytes and a priority.
  private static func op(
    _ kind: UInt8, _ handle: UInt8, _ valueSel: UInt8, _ value: UInt32, _ priority: UInt8 = 0
  ) -> [UInt8] {
    [
      kind, handle, valueSel,
      UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
      UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24),
      priority,
    ]
  }

  private static func script(_ shape: UInt8, _ operations: [[UInt8]]) -> [UInt8] {
    [shape] + operations.flatMap { $0 }
  }

  static func all() -> [[UInt8]] {
    let wait = UInt8(0), signal = UInt8(3), cancel = UInt8(5), disconnect = UInt8(7)
    return [
      // Park two waiters, advance past both in order, finish empty.
      script(1, [
        op(wait, 0, 2, 0, 4),  // target current + 2
        op(wait, 0, 5, 0, 6),  // target current + 5 (above the first)
        op(signal, 0, 2, 0),  // advance to the first
        op(signal, 0, 5, 0),  // advance to the second
      ]),
      // The same with the second signal first: monotonicity refusal.
      script(1, [
        op(wait, 0, 2, 0, 4),
        op(signal, 0, 5, 0),
        op(signal, 0, 3, 0),  // below the value now: invalid
        op(signal, 0, 0x70, 0),  // exactly the value: a successful no-op
      ]),
      // Every handle class on both calls.
      script(1, [
        op(wait, 0, 9, 0, 3), op(wait, 1, 9, 0, 3), op(wait, 2, 9, 0, 3), op(wait, 3, 9, 0, 3),
        op(wait, 4, 9, 0, 3), op(wait, 5, 9, 0, 3), op(wait, 6, 9, 0, 3), op(wait, 7, 9, 0, 3),
        op(signal, 0, 9, 0), op(signal, 1, 9, 0), op(signal, 2, 9, 0), op(signal, 3, 9, 0),
        op(signal, 4, 9, 0), op(signal, 5, 9, 0), op(signal, 6, 9, 0), op(signal, 7, 9, 0),
      ]),
      // Fill the capacity of two, see full, cancel one, park again, cancel a
      // dead ticket.
      script(0, [
        op(wait, 0, 4, 0, 5),
        op(wait, 0, 6, 0, 2),
        op(wait, 0, 8, 0, 9),  // full
        op(cancel, 3, 0, 0),  // the last parked ticket
        op(wait, 0, 8, 0, 7),  // room again
        op(cancel, 3, 0, 0),  // the new last
        op(cancel, 3, 0, 0),  // already dead
      ]),
      // Disconnect with waiters parked, then exercise the removed fence.
      script(1, [
        op(wait, 0, 3, 0, 4),
        op(wait, 0, 7, 0, 8),
        op(disconnect, 0, 0, 0),
        op(wait, 0, 9, 0, 1),
        op(signal, 0, 9, 0),
        op(disconnect, 0, 0, 0),
      ]),
      // Boundary timeline values, including the top of the range.
      script(1, [
        op(wait, 0, 0x90, 0xffff_ffff, 1),
        op(signal, 0, 0x90, 1),
        op(wait, 0, 0x95, 2, 1),
        op(signal, 0, 0x95, 0xffff_ffff),
        op(signal, 0, 0x90, 0),
      ]),
      // Cancel a ticket a signal already retired, and one still waiting.
      script(1, [
        op(wait, 0, 2, 0, 4),
        op(wait, 0, 5, 0, 6),
        op(signal, 0, 2, 0),  // retires the first
        op(cancel, 0, 0, 0),  // the first ticket: dead
        op(cancel, 1, 0, 1),  // the second ticket: live
        op(cancel, 1, 0, 1),  // again: dead now
      ]),
      // The unsound shapes: a short index and a dirty one.
      script(8, [op(wait, 0, 2, 0, 1)]),
      script(16, [op(wait, 0, 2, 0, 1)]),
      script(8 | 16, [op(signal, 0, 2, 0)]),
      // A large initial value: waits behind it are ready at once.
      script(32 | 1, [
        op(wait, 0, 0x70, 0, 2),  // exactly the value: ready
        op(wait, 0, 0x41, 0, 2),  // below it: ready
        op(wait, 0, 2, 0, 5),  // above it: parked
        op(signal, 0, 2, 0),
      ]),
      // The wide index shape is sound and must construct.
      script(4 | 1, [
        op(wait, 0, 3, 0, 3),
        op(signal, 0, 3, 0),
      ]),
    ]
  }
}
