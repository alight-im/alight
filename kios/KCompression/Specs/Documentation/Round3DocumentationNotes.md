# Round 3 documentation notes

This file records the evidence boundary used by the round-3 KCompression documentation pages.

Algorithm numbers, decode-family acceptance, LZ4 frame structure, zlib/DEFLATE distinctions, XZ/LZMA behavior, LZVN and LZFSE chunking sensitivity, private codec families, stream state layout, exact state sizes, no-progress finalization and algorithm identification are specified in `SPEC.md`. Round-3 documentation is a developer-facing map of those contracts and does not add codec behavior.

The caller-state destruction rule is a deliberate KCompression ownership deviation: memory supplied through `compression_stream_init_with_state_buffer` remains caller-owned in KCompression. The platform releases state unconditionally. The deviation exists because silently releasing caller memory is unsafe in portable code and is documented in `Specs/Documentation/StreamDestroyOwnership.md`.

Buffer decode failure returns zero. Bytes beyond the valid returned prefix are unspecified scratch. Stream errors have no richer error domain; pointer movement is the only partial-progress evidence available to the caller.
