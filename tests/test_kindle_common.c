/* test_kindle_common.c - Unit tests for shared pure-C logic in kindle_common.h.
 *
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Jo-ReverseLab
 */
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "../mtp-core/kindle_common.h"
#include "../mtp-core/kindle_ums.h"

static void test_bytes_to_mb(void)
{
  assert(kf_bytes_to_mb(0) == 0);
  assert(kf_bytes_to_mb(1048576ULL) == 1);
  assert(kf_bytes_to_mb(512ULL * 1048576ULL) == 512);
  assert(kf_bytes_to_mb(84ULL * 1048576ULL + 500000ULL) == 84);
}

static void test_validation(void)
{
  assert(kf_validate_target_mb(80) == 1);
  assert(kf_validate_target_mb(10) == 1);
  assert(kf_validate_target_mb(4096) == 1);
  assert(kf_validate_target_mb(9) == 0);
  assert(kf_validate_target_mb(0) == 0);
  assert(kf_validate_target_mb(-5) == 0);
  assert(kf_validate_target_mb(5000) == 0);

  assert(kf_validate_chunk_mb(512) == 1);
  assert(kf_validate_chunk_mb(16) == 1);
  assert(kf_validate_chunk_mb(2048) == 1);
  assert(kf_validate_chunk_mb(15) == 0);
  assert(kf_validate_chunk_mb(4096) == 0);
}

static void test_filler_parsing(void)
{
  assert(kf_is_filler_file("FILLER_001.dat") == 1);
  assert(kf_is_filler_file("FILLER_022.dat") == 1);
  assert(kf_is_filler_file("filler_001.dat") == 0);
  assert(kf_is_filler_file(NULL) == 0);

  assert(kf_parse_filler_number("FILLER_001.dat") == 1);
  assert(kf_parse_filler_number("FILLER_022.dat") == 22);
  assert(kf_parse_filler_number("FILLER_000.dat") == 0);
  assert(kf_parse_filler_number("FILLER_abc.dat") == -1);
  assert(kf_parse_filler_number("FILLER_-5.dat") == -1);
  assert(kf_parse_filler_number("OTHER_001.dat") == -1);
  assert(kf_parse_filler_number(NULL) == -1);

  /* Only the exact names kindlefill writes count as filler files */
  assert(kf_parse_filler_number("FILLER_notes.txt") == -1);
  assert(kf_parse_filler_number("FILLER_001.dat.bak") == -1);
  assert(kf_parse_filler_number("FILLER_001.txt") == -1);
  assert(kf_parse_filler_number("FILLER_001") == -1);
  assert(kf_is_filler_file("FILLER_notes.txt") == 0);
  assert(kf_is_filler_file("FILLER_") == 0);
}

static void test_update_matching(void)
{
  assert(kf_is_update_artifact("update_kindle_colorsoft_5.18.1.bin") == 1);
  assert(kf_is_update_artifact("update.bin.tmp.partial") == 1);
  assert(kf_is_update_artifact("update.partial") == 1);
  assert(kf_is_update_artifact("update.txt") == 0);
  assert(kf_is_update_artifact("my_update.bin") == 0);
  assert(kf_is_update_artifact("FILLER_001.dat") == 0);
  assert(kf_is_update_artifact(NULL) == 0);
}

static void test_chunk_simulation(void)
{
  /* Real Kindle Colorsoft 16 GB run (2026-11-27): 10908 MB free -> target 80 MB ->
   * 21 x 512 MB + 72 MB = 10824 MB in 22 chunks -> 84 MB free */
  long long free_mb = 10908;
  long long target_mb = 80;
  long long remaining = free_mb - target_mb;
  long long copied = 0;
  int chunks = 0;

  while (1) {
    long long c = kf_next_chunk_mb(remaining, 512);
    if (c == 0) break;
    assert(c <= 512);
    remaining -= c;
    copied += c;
    chunks++;
  }

  assert(chunks == 22);
  assert(copied == 10824);
  assert(free_mb - copied == 84);

  /* Already below stop threshold */
  assert(kf_next_chunk_mb(8, 512) == 0);
  assert(kf_next_chunk_mb(0, 512) == 0);
  assert(kf_next_chunk_mb(-20, 512) == 0);

  /* Just above stop threshold: remaining=9 -> chunk=5 -> remaining=4 -> stop */
  assert(kf_next_chunk_mb(9, 512) == 5);
}

static void test_holey_file(void)
{
  char path[128];
  snprintf(path, sizeof(path), "/tmp/kf_unit_test_%ld.dat", (long)getpid());
  unlink(path);

  const uint64_t expected_size = 16ULL * KF_BYTES_PER_MIB;
  assert(kf_make_holey_file(path, expected_size) == 0);

  /* Must fail with O_EXCL if file already exists */
  assert(kf_make_holey_file(path, expected_size) == -1);

  struct stat st;
  assert(stat(path, &st) == 0);
  assert((uint64_t)st.st_size == expected_size);
  assert((st.st_mode & 0777) == 0600);

  /* Verify first and last bytes read back as zero */
  FILE *f = fopen(path, "rb");
  assert(f != NULL);
  assert(fgetc(f) == 0);
  assert(fseeko(f, (off_t)(expected_size - 1), SEEK_SET) == 0);
  assert(fgetc(f) == 0);
  fclose(f);

  assert(unlink(path) == 0);
}

static void test_sanitize_and_parse(void)
{
  char out[32];
  kf_sanitize_field("Kindle\nColorsoft\tSE\r", out, sizeof(out));
  assert(strcmp(out, "Kindle Colorsoft SE ") == 0);

  kf_sanitize_field(NULL, out, sizeof(out));
  assert(strcmp(out, "") == 0);

  long long v = 0;
  assert(kf_parse_ll("80", &v) == 1 && v == 80);
  assert(kf_parse_ll("512", &v) == 1 && v == 512);
  assert(kf_parse_ll("-10", &v) == 0);
  assert(kf_parse_ll("80mb", &v) == 0);
  assert(kf_parse_ll("", &v) == 0);
}

typedef struct {
  int calls;
  uint64_t last_sent;
  uint64_t last_total;
  int cancel_at_call; /* 0 = never cancel, N = cancel on the Nth progress call */
  volatile sig_atomic_t *cancel_flag;
} ums_test_progress_t;

static int ums_test_progress_cb(uint64_t sent, uint64_t total, const void *data)
{
  ums_test_progress_t *ctx = (ums_test_progress_t *)(uintptr_t)data;
  ctx->calls++;
  ctx->last_sent = sent;
  ctx->last_total = total;
  if (ctx->cancel_at_call > 0 && ctx->calls == ctx->cancel_at_call && ctx->cancel_flag != NULL) {
    *(ctx->cancel_flag) = 1;
    return 1;
  }
  return 0;
}

static void test_ums_validation_and_label(void)
{
  /* Root and system directories must always be rejected */
  assert(kf_validate_kindle_mount("/", 1) == 0);
  assert(kf_validate_kindle_mount("/", 0) == 0);
  assert(kf_validate_kindle_mount("/System", 0) == 0);
  assert(kf_validate_kindle_mount("/tmp", 0) == 0);
  assert(kf_validate_kindle_mount(NULL, 0) == 0);

  char mock_root[256], docs_dir[300], sys_dir[300], ver_file[340];
  snprintf(mock_root, sizeof(mock_root), "/tmp/kf_ums_mock_%ld", (long)getpid());
  snprintf(docs_dir, sizeof(docs_dir), "%s/documents", mock_root);
  snprintf(sys_dir, sizeof(sys_dir), "%s/system", mock_root);
  snprintf(ver_file, sizeof(ver_file), "%s/version.txt", sys_dir);

  assert(mkdir(mock_root, 0700) == 0);
  assert(kf_validate_kindle_mount(mock_root, 0) == 0);

  /* Kindles report "system" or "System": folder names match case-insensitively
   * (on the case-insensitive APFS of /tmp the lowercase lookup finds "System"). */
  char sys_upper[300];
  snprintf(sys_upper, sizeof(sys_upper), "%s/System", mock_root);
  assert(mkdir(docs_dir, 0700) == 0);
  assert(mkdir(sys_upper, 0700) == 0);
  assert(kf_validate_kindle_mount(mock_root, 0) == 1);
  assert(rmdir(sys_upper) == 0);
  assert(rmdir(docs_dir) == 0);

  assert(mkdir(docs_dir, 0700) == 0);
  assert(kf_validate_kindle_mount(mock_root, 0) == 0);
  assert(mkdir(sys_dir, 0700) == 0);

  /* Valid Kindle layout, but same filesystem as / (and not FAT) must fail require_kindle_volume=1 */
  assert(kf_validate_kindle_mount(mock_root, 0) == 1);
  assert(kf_validate_kindle_mount(mock_root, 1) == 0);

  assert(kf_ums_has_kindle_marker(mock_root) == 0);

  /* Label without version.txt */
  char label[256];
  kf_ums_read_device_label(mock_root, label, sizeof(label));
  assert(strcmp(label, "Kindle (USB Mass Storage)") == 0);

  /* Label with version.txt */
  FILE *fp = fopen(ver_file, "w");
  assert(fp != NULL);
  fprintf(fp, "Kindle 5.19.2 (467076 040)\n");
  fclose(fp);

  kf_ums_read_device_label(mock_root, label, sizeof(label));
  assert(strcmp(label, "Kindle 5.19.2 (467076 040) (USB Mass Storage)") == 0);
  assert(kf_ums_has_kindle_marker(mock_root) == 1);

  /* Storage info must report non-zero capacity */
  uint64_t free_b = 0, total_b = 0;
  assert(kf_ums_storage_info(mock_root, &free_b, &total_b) == 0);
  assert(total_b > 0);

  /* Cleanup */
  assert(unlink(ver_file) == 0);
  assert(rmdir(sys_dir) == 0);
  assert(rmdir(docs_dir) == 0);
  assert(rmdir(mock_root) == 0);
}

static void test_ums_write_filler_and_cancel(void)
{
  char path[256];
  snprintf(path, sizeof(path), "/tmp/kf_ums_filler_%ld.dat", (long)getpid());
  unlink(path);

  /* 32 MiB = two sync points (16 MiB each); progress is reported after each sync */
  const uint64_t size_32mb = 32ULL * KF_BYTES_PER_MIB;
  volatile sig_atomic_t cancelled = 0;
  ums_test_progress_t pctx = {0, 0, 0, 0, &cancelled};

  assert(kf_ums_write_filler_file(path, size_32mb, &cancelled, ums_test_progress_cb, &pctx) == 0);
  assert(pctx.calls == 2);
  assert(pctx.last_sent == size_32mb);
  assert(pctx.last_total == size_32mb);

  /* O_EXCL must refuse overwriting existing file */
  assert(kf_ums_write_filler_file(path, size_32mb, &cancelled, NULL, NULL) == -1);

  struct stat st;
  assert(stat(path, &st) == 0);
  assert((uint64_t)st.st_size == size_32mb);
  assert(unlink(path) == 0);

  /* Cancellation mid-write must return -2 and delete the incomplete file */
  cancelled = 0;
  ums_test_progress_t cctx = {0, 0, 0, 1, &cancelled};
  assert(kf_ums_write_filler_file(path, size_32mb, &cancelled, ums_test_progress_cb, &cctx) == -2);
  assert(cctx.calls == 1);
  assert(stat(path, &st) != 0);

  /* A cancel that arrives with the last block keeps the complete file */
  cancelled = 0;
  ums_test_progress_t lctx = {0, 0, 0, 2, &cancelled};
  assert(kf_ums_write_filler_file(path, size_32mb, &cancelled, ums_test_progress_cb, &lctx) == 0);
  assert(stat(path, &st) == 0);
  assert((uint64_t)st.st_size == size_32mb);
  assert(unlink(path) == 0);

  /* Planned total matches the fill loop (Colorsoft run: 10908 free, target 80) */
  assert(kf_planned_write_mb(10908 - 80, 512) == 10824);
  assert(kf_planned_write_mb(8, 512) == 0);
  assert(kf_planned_write_mb(13468 - 80, 512) == 13384);
}

int main(void)
{
  test_bytes_to_mb();
  test_validation();
  test_filler_parsing();
  test_update_matching();
  test_chunk_simulation();
  test_holey_file();
  test_sanitize_and_parse();
  test_ums_validation_and_label();
  test_ums_write_filler_and_cancel();
  printf("All kindle_common & kindle_ums unit tests passed.\n");
  return 0;
}
