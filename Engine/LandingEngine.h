#ifndef LANDING_ENGINE_H
#define LANDING_ENGINE_H
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Optional headers can be NULL. Use the original quoted ETag or Last-Modified.
   0 rejects, 1 restarts, 2 appends. Unknown content_length / total = -1.
   Use identity encoding so offsets refer to the bytes written to disk. */
int32_t ld_plan(int32_t status, int64_t offset, int64_t content_length,
                const char *content_range, const char *expected_validator,
                const char *response_validator, int64_t *total);

/* Validate a bounded 206 response for [start, end), including the known total.
   The caller separately verifies the strong ETag and identity encoding. */
int32_t ld_match_range(const char *content_range, int64_t start, int64_t end,
                       int64_t total, int64_t content_length);

/* Use a dedicated temporary path inside the chosen destination folder.
   Offset zero replaces a previous regular part. NULL means open failed.
   Serialize use of each handle. Close exactly once, even on write failure. */
void *ld_open(const char *path, int64_t offset);
int32_t ld_write(void *file, const uint8_t *bytes, size_t size);
/* A zero input inode creates a fresh sparse file and returns its identity.
   A nonzero input must identify an existing file of exactly the same size. */
void *ld_open_ranges(const char *path, int64_t total, uint64_t *inode);
int32_t ld_write_at(void *file, int64_t offset, const uint8_t *bytes, size_t size);
/* Duplicate the open part for a checkpoint. The caller owns the returned
   descriptor and must close it. Returns -1 on failure. */
int32_t ld_checkpoint_fd(void *file);
int32_t ld_close(void *file);

/* Write, close and publish return 0 on success and 1 on failure.
   Publish after a successful close. A destination conflict returns 2
   and leaves the part intact. Set expected_total = -1 for unknown size. */
int32_t ld_publish(const char *part, const char *dest, int64_t expected_total);

#ifdef __cplusplus
}
#endif
#endif
