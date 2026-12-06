# Round 4 documentation notes

This file records the evidence boundary used by the round-4 KCompression documentation pages.

LZVN opcode classification, checked and unchecked distance rules, wide-copy overshoot, stream window sizes, rollback and resume behavior, end-of-stream pointer movement, encoder hash widths, candidate gain decisions, literal run limits and LZFSE `bvxn` embedding are specified in `SPEC.md`. Round-4 documentation reorganizes those byte-level contracts for developers and adds no codec behavior.

Malformed-input behavior is compatibility behavior, not permission to trust invalid streams. Output beyond the valid returned length remains unspecified scratch. Stream errors expose no richer error domain than the stream status and pointer positions.

The caller-state destruction deviation remains the one documented ownership difference: memory supplied through `compression_stream_init_with_state_buffer` stays caller-owned in KCompression. See `Specs/Documentation/StreamDestroyOwnership.md`.
