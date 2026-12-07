#ifndef CAIRN_LZFSE_H
#define CAIRN_LZFSE_H

#include <stddef.h>
#include <stdint.h>

typedef enum {
    cairn_lzfse_decoded,
    cairn_lzfse_needs_output,
    cairn_lzfse_truncated,
    cairn_lzfse_invalid,
    cairn_lzfse_trailing,
    cairn_lzfse_unavailable
} cairn_lzfse_status;

size_t cairn_lzfse_encode(uint8_t *output, size_t output_size,
                         const uint8_t *input, size_t input_size);

cairn_lzfse_status cairn_lzfse_decode(uint8_t *output, size_t output_size,
                                     const uint8_t *input, size_t input_size,
                                     size_t *written);

/// A decoder that writes into one output buffer a stretch at a time, so a
/// caller can release the pages behind it (they stay readable through a
/// file mapping) and never holds the whole output resident.
typedef struct cairn_lzfse_stream cairn_lzfse_stream;

cairn_lzfse_stream *cairn_lzfse_stream_create(const uint8_t *input, size_t input_size,
                                              uint8_t *output);

/// Decodes until `output_limit` bytes of output exist in total
/// (`cairn_lzfse_needs_output`: call again with a larger limit) or the
/// stream ends; `written` and `consumed` say how far each side got.
cairn_lzfse_status cairn_lzfse_stream_decode(cairn_lzfse_stream *stream, size_t output_limit,
                                             size_t *written, size_t *consumed);

void cairn_lzfse_stream_destroy(cairn_lzfse_stream *stream);

#endif
