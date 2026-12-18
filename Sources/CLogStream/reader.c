#include "CLogStream.h"
#include <zstd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <fcntl.h>

#define BLOCK (256u * 1024u)
#define MAX_LINE (8u * 1024u * 1024u)
typedef struct {
    uint8_t *line;
    size_t count, capacity;
    int too_large, labels;
    int64_t consumed;
    cs_callback emit;
    void *context;
} Reader;

static int has(const uint8_t *s, size_t n, const char *pattern) {
    return memmem(s, n, pattern, strlen(pattern)) != NULL;
}

// Fast path for compact Codex JSONL. Other layouts are interpreted in Swift.
// Ignore the contents of responses, command outputs and binary attachments.
static int finish_line(Reader *r, int tail) {
    const uint8_t *s = r->line;
    size_t n = r->count, prefix = n < 205 ? n : 205;
    if (!n || (n == 1 && *s == '\r')) return 0;
    if (has(s, prefix, "\"type\":\"response_item\"")) {
        if (r->labels || r->too_large) return 0;
        return r->emit(r->context,s,n,tail ? CS_ACTIVITY_TAIL : CS_ACTIVITY);
    }
    if (has(s,prefix,"\"type\":\"world_state\"") ||
        has(s,prefix,"\"type\":\"inter_agent_communication_metadata\"")) return 0;
    if (has(s,prefix,"\"type\":\"item_completed\"") || has(s,prefix,"\"type\":\"user_message\"")) {
        if (!r->labels) return r->too_large ? 0 : r->emit(r->context,s,n,tail ? CS_ACTIVITY_TAIL : CS_ACTIVITY);
        if (has(s,prefix,"\"type\":\"item_completed\"") && !has(s,n,"\"type\":\"UserMessage\"")) return 0;
    }
    if (r->labels && has(s,prefix,"\"type\":\"token_usage_record\"")) return 0;
    if (r->too_large) return r->emit(r->context, NULL, 0, CS_OVERSIZED);
    return r->emit(r->context, s, n, tail ? CS_TAIL : CS_JSON);
}

static int consume(Reader *r, const uint8_t *b, size_t n, int64_t *committed) {
    while (n) {
        const uint8_t *e = memchr(b, '\n', n);
        size_t length = e ? (size_t)(e-b) : n;
        if (!r->too_large) {
            size_t keep = length > MAX_LINE-r->count ? MAX_LINE-r->count : length;
            if (keep + r->count > r->capacity) {
                size_t alloc = r->capacity ? r->capacity : 8192;
                while (alloc < keep + r->count) alloc *= 2;
                void *p = realloc(r->line, alloc);
                if (!p) return CS_MEMORY;
                r->line = p; r->capacity = alloc;
            }
            if (keep) memcpy(r->line + r->count, b, keep);
            r->count += keep;
            r->too_large = keep < length;
        }
        size_t inc = length + (e != NULL);
        n -= inc; b += inc; r->consumed += inc;
        if (e) {
            if (finish_line(r,0)) return CS_CANCEL;
            r->count = 0; r->too_large = 0;
            *committed = r->consumed;
        }
    }
    return CS_OK;
}

int cs_read(const char *path, int compressed, int64_t offset, int64_t limit, int labels,
            cs_callback callback, void *context, int64_t *committed) {
    int fd = open(path, O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK);
    if (fd == -1) return CS_IO;
    struct stat st;
    if (fstat(fd,&st) || !S_ISREG(st.st_mode) || offset < 0 || offset > st.st_size ||
        (limit >= 0 && (limit < offset || limit > st.st_size)) ||
        (compressed && offset) || lseek(fd,offset,SEEK_SET) == -1) {
        close(fd); return CS_IO;
    }
    Reader r = {.labels=labels,.emit=callback,.context=context,.consumed=offset};
    *committed=offset;
    int status = CS_OK;
    uint8_t *in = malloc(BLOCK), *out = compressed ? malloc(BLOCK) : NULL;
    ZSTD_DStream *z = compressed ? ZSTD_createDStream() : NULL;
    if (!in || (compressed && (!out || !z))) { status=CS_MEMORY; goto done; }
    if (z && (ZSTD_isError(ZSTD_initDStream(z)) ||
        ZSTD_isError(ZSTD_DCtx_setParameter(z, ZSTD_d_windowLogMax, 27)))) {
        status=CS_ZSTD; goto done;
    }
    size_t remaining = 1;
    int64_t bytesLeft = (limit < 0 ? st.st_size : limit) - offset;
    // Read a consistent snapshot even when the current session is appending.
    while (bytesLeft > 0) {
        ssize_t nr=read(fd, in, bytesLeft < BLOCK ? (size_t)bytesLeft : BLOCK);
        if (nr <= 0) { status = CS_IO; goto done; }
        bytesLeft -= nr;
        if (!compressed) {
            status = consume(&r, in, nr, committed);
            if (status) goto done;
        } else {
            ZSTD_inBuffer input = {in, (size_t)nr, 0};
            while (input.pos < input.size) {
                ZSTD_outBuffer output = {out, BLOCK, 0};
                remaining = ZSTD_decompressStream(z, &output, &input);
                if (ZSTD_isError(remaining)) {status = CS_ZSTD; goto done;}
                status = consume(&r,out,output.pos,committed);
                if (status) goto done;
            }
        }
    }
    if (compressed && remaining) {status=CS_ZSTD; goto done;}
    if (r.count && finish_line(&r, 1)) status = CS_CANCEL;
done:
    free(in); free(out); free(r.line);
    if (z) ZSTD_freeDStream(z);
    close(fd); return status;
}

size_t cs_zstd_test_fixture(const void *src, size_t size, void *dst, size_t cap) {
    size_t n = ZSTD_compress(dst,cap,src,size,1);
    return ZSTD_isError(n) ? 0 : n;
}
