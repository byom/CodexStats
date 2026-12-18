#ifndef LOG_STREAM_H
#define LOG_STREAM_H
#include <stddef.h>
#include <stdint.h>
/* Lines are borrowed until the callback returns. Return nonzero to cancel. */
typedef int (*cs_callback)(void *context, const uint8_t *line, size_t count, int kind);
enum { CS_JSON = 0, CS_ACTIVITY = 1, CS_OVERSIZED = 2, CS_TAIL = 3, CS_ACTIVITY_TAIL = 4 };
enum { CS_OK = 0, CS_IO = 1, CS_ZSTD = 2, CS_CANCEL = 3, CS_MEMORY = 4 };
int cs_read(const char *path, int compressed, int64_t offset, int64_t limit, int labels,
            cs_callback callback, void *context, int64_t *committed);
size_t cs_zstd_test_fixture(const void *src, size_t size, void *dst, size_t cap);
#endif
