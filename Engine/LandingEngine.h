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

/* Use a dedicated temporary path inside the chosen destination folder.
   Offset zero replaces a previous regular part. NULL means open failed.
   Serialize use of each handle. Close exactly once, even on write failure. */
void *ld_open(const char *path, int64_t offset);
int32_t ld_write(void *file, const uint8_t *bytes, size_t size);
int32_t ld_close(void *file);

/* Write, close and publish return 0 on success and 1 on failure.
   Publish after a successful close. A destination conflict returns 2
   and leaves the part intact. Set expected_total = -1 for unknown size. */
int32_t ld_publish(const char *part, const char *dest, int64_t expected_total);

#ifdef __cplusplus
}
#endif
#endif
