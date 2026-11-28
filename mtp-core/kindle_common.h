/* kindle_common.h - Shared pure-C helpers for the Kindle tools (MTP and USB Mass Storage).
 *
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Jo-ReverseLab
 */
#ifndef KINDLE_COMMON_H
#define KINDLE_COMMON_H

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define KINDLEFILL_VERSION "0.1.0"
#define KF_BYTES_PER_MIB   1048576ULL
#define KF_DEFAULT_TARGET_MB 80LL
#define KF_DEFAULT_CHUNK_MB  512LL
#define KF_MIN_TARGET_MB     10LL
#define KF_MAX_TARGET_MB     4096LL
#define KF_MIN_CHUNK_MB      16LL
#define KF_MAX_CHUNK_MB      2048LL
#define KF_STOP_MARGIN_MB    8LL
#define KF_LAST_RESERVE_MB   4LL

static inline long long kf_bytes_to_mb(uint64_t bytes)
{
  return (long long)(bytes / KF_BYTES_PER_MIB);
}

static inline int kf_validate_target_mb(long long target_mb)
{
  return (target_mb >= KF_MIN_TARGET_MB && target_mb <= KF_MAX_TARGET_MB) ? 1 : 0;
}

static inline int kf_validate_chunk_mb(long long chunk_mb)
{
  return (chunk_mb >= KF_MIN_CHUNK_MB && chunk_mb <= KF_MAX_CHUNK_MB) ? 1 : 0;
}

/* Extracts the numeric index from filler filenames written by kindlefill,
 * which are exactly "FILLER_<digits>.dat" (e.g. "FILLER_001.dat").
 * Returns -1 for any other name, so user files such as "FILLER_notes.txt"
 * are never counted or deleted.
 */
static inline int kf_parse_filler_number(const char *filename)
{
  if (filename == NULL || strncmp(filename, "FILLER_", 7) != 0) return -1;
  const char *p = filename + 7;
  if (!isdigit((unsigned char)*p)) return -1;

  errno = 0;
  char *end = NULL;
  long val = strtol(p, &end, 10);
  if (errno != 0 || end == p || val < 0 || val > INT_MAX) return -1;
  if (strcmp(end, ".dat") != 0) return -1;
  return (int)val;
}

/* Returns 1 for filler files written by kindlefill ("FILLER_<digits>.dat"). */
static inline int kf_is_filler_file(const char *filename)
{
  return kf_parse_filler_number(filename) >= 0 ? 1 : 0;
}

/* Matches leftover Kindle OTA update files such as "update.bin.tmp.partial". */
static inline int kf_is_update_artifact(const char *filename)
{
  if (filename == NULL) return 0;
  if (strncmp(filename, "update", 6) != 0) return 0;
  return (strstr(filename, ".bin") != NULL || strstr(filename, ".partial") != NULL) ? 1 : 0;
}

/* Computes the next filler chunk size in MiB.
 * Stops once remaining <= KF_STOP_MARGIN_MB (8 MB) and keeps KF_LAST_RESERVE_MB (4 MB)
 * buffer on the final chunk so filesystem overhead never fills the device to 0 MB.
 */
static inline long long kf_next_chunk_mb(long long remaining_mb, long long max_chunk_mb)
{
  if (remaining_mb <= KF_STOP_MARGIN_MB || max_chunk_mb < 1) return 0;
  long long limit = remaining_mb - KF_LAST_RESERVE_MB;
  long long chunk = (max_chunk_mb < limit) ? max_chunk_mb : limit;
  return (chunk >= 1) ? chunk : 0;
}

/* Total MiB a fill will write, using the same chunk rules as the fill loop. */
static inline long long kf_planned_write_mb(long long remaining_mb, long long max_chunk_mb)
{
  long long total = 0;
  long long chunk;
  while ((chunk = kf_next_chunk_mb(remaining_mb, max_chunk_mb)) > 0) {
    total += chunk;
    remaining_mb -= chunk;
  }
  return total;
}

/* Creates a sparse ("holey") file of the exact byte length without writing
 * actual blocks to the local disk. Uses O_CREAT|O_EXCL with 0600 permissions
 * to avoid symlink races in /tmp.
 */
static inline int kf_make_holey_file(const char *path, uint64_t bytes)
{
  if (path == NULL) return -1;
  int fd = open(path, O_CREAT | O_EXCL | O_WRONLY, 0600);
  if (fd < 0) return -1;

  if (ftruncate(fd, (off_t)bytes) != 0) {
    close(fd);
    unlink(path);
    return -1;
  }

  if (close(fd) != 0) {
    unlink(path);
    return -1;
  }
  return 0;
}

/* Copies src into dst, replacing control chars/tabs/newlines with spaces for
 * single-line machine-readable event output.
 */
static inline void kf_sanitize_field(const char *src, char *dst, size_t dst_size)
{
  if (dst == NULL || dst_size == 0) return;
  if (src == NULL) {
    dst[0] = '\0';
    return;
  }
  size_t i = 0;
  for (; src[i] != '\0' && i + 1 < dst_size; i++) {
    unsigned char c = (unsigned char)src[i];
    if (c < 0x20 || c == 0x7f) {
      dst[i] = ' ';
    } else {
      dst[i] = (char)c;
    }
  }
  dst[i] = '\0';
}

/* Parses a positive base-10 integer string strictly (rejects trailing junk). */
static inline int kf_parse_ll(const char *s, long long *out)
{
  if (s == NULL || *s == '\0' || out == NULL) return 0;
  if (*s == '-' || isspace((unsigned char)*s)) return 0;
  errno = 0;
  char *end = NULL;
  long long val = strtoll(s, &end, 10);
  if (errno != 0 || end == s || *end != '\0') return 0;
  *out = val;
  return 1;
}

#endif /* KINDLE_COMMON_H */
