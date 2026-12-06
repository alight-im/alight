# Stream destroy ownership rule

`compression_stream_destroy` releases state memory allocated by `compression_stream_init` and
returns COMPRESSION_STATUS_OK. For streams initialized with a caller-provided state buffer
(`compression_stream_init_with_state_buffer`), KCompression leaves the buffer in the caller's
ownership and never releases it. The reference implementation releases the memory
unconditionally, so a caller there must not free it; KCompression's ownership split is a
deliberate deviation so that caller-allocated memory is never released behind the caller's
back. Every other aspect of initialization, reinitialization and processing is unchanged.
