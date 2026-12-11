// The wide-ring probe whose native execution is part of the conformance
// guest's `probes.maps-and-rings` case. Its first ring record is nine bytes,
// so the second emission word carries one payload byte and seven bytes
// beyond the record; those bits must be ignored. Its second ring record is
// the format's whole 256-byte maximum, which exercises the wide helper's
// complete word vector and the target ABI's outgoing-argument stack evidence.
//
// Maps, in manifest order: a ring of 9-byte records and a ring of 256-byte
// records, each at the format's minimum capacity of sixty-four.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  let partial = ProbeRing(0)
  let maximum = ProbeRing(1)
  _ = partial.emitWide(
    words: 2,
    context[1], 0xffff_ffff_ffff_ff5a,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  _ = maximum.emitWide(
    words: 32,
    context[0], context[1], context[2], context[3], context[4],
    0x6463_6261_5958_5705, 0x6463_6261_5958_5706,
    0x6463_6261_5958_5707, 0x6463_6261_5958_5708,
    0x6463_6261_5958_5709, 0x6463_6261_5958_570a,
    0x6463_6261_5958_570b, 0x6463_6261_5958_570c,
    0x6463_6261_5958_570d, 0x6463_6261_5958_570e,
    0x6463_6261_5958_570f, 0x6463_6261_5958_5710,
    0x6463_6261_5958_5711, 0x6463_6261_5958_5712,
    0x6463_6261_5958_5713, 0x6463_6261_5958_5714,
    0x6463_6261_5958_5715, 0x6463_6261_5958_5716,
    0x6463_6261_5958_5717, 0x6463_6261_5958_5718,
    0x6463_6261_5958_5719, 0x6463_6261_5958_571a,
    0x6463_6261_5958_571b, 0x6463_6261_5958_571c,
    0x6463_6261_5958_571d, 0x6463_6261_5958_571e,
    0x6463_6261_5958_571f)
  return .none
}
