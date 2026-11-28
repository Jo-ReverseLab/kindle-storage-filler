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

int main(void)
{
  test_bytes_to_mb();
  test_validation();
  test_filler_parsing();
  test_update_matching();
  test_chunk_simulation();
  test_holey_file();
  test_sanitize_and_parse();
  printf("All kindle_common unit tests passed.\n");
  return 0;
}
