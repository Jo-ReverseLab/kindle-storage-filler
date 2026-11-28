/* kindle_ums.h - Pure-C USB Mass Storage (UMS) helpers for Kindle tools.
 *
 * Supports Kindles that mount as a standard FAT32 volume under /Volumes/Kindle
 * (e.g. Kindle Paperwhite 11th Gen / PW5, even on firmware 5.19.2) using the
 * exact same safety rules and chunking logic as the single-session MTP path.
 *
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Jo-ReverseLab
 */
#ifndef KINDLE_UMS_H
#define KINDLE_UMS_H

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>

#include "kindle_common.h"

typedef int (*kf_ums_progress_fn)(uint64_t sent, uint64_t total, const void *data);

static inline int kf_is_dir(const char *path)
{
  struct stat st;
  if (path == NULL || stat(path, &st) != 0) return 0;
  return S_ISDIR(st.st_mode) ? 1 : 0;
}

static inline int kf_join_path(const char *dir, const char *name, char *out, size_t out_size)
{
  if (dir == NULL || name == NULL || out == NULL || out_size == 0) return -1;
  size_t dlen = strlen(dir);
  while (dlen > 1 && dir[dlen - 1] == '/') {
    dlen--;
  }
  int n = snprintf(out, out_size, "%.*s/%s", (int)dlen, dir, name);
  if (n < 0 || (size_t)n >= out_size) return -1;
  return 0;
}

/* Validates that path is a genuine Kindle storage root and never the host root
 * filesystem. Requires both <path>/documents and <path>/system directories.
 * When require_separate_fs != 0, also requires st_dev != root filesystem st_dev.
 */
static inline int kf_validate_kindle_mount(const char *path, int require_separate_fs)
{
  if (path == NULL || path[0] != '/') return 0;
  if (strcmp(path, "/") == 0) return 0;
  if (strncmp(path, "/System", 7) == 0 && (path[7] == '\0' || path[7] == '/')) return 0;

  struct stat st;
  if (stat(path, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;

  if (require_separate_fs) {
    struct stat root_st;
    if (stat("/", &root_st) != 0) return 0;
    if (st.st_dev == root_st.st_dev) return 0;
  }

  char sub[PATH_MAX];
  if (kf_join_path(path, "documents", sub, sizeof(sub)) != 0 || !kf_is_dir(sub)) return 0;
  if (kf_join_path(path, "system", sub, sizeof(sub)) != 0 || !kf_is_dir(sub)) return 0;

  return 1;
}

/* Auto-discovers a mounted Kindle USB Mass Storage volume under /Volumes/.
 * Returns 1 if found (writing the mount path into out_path), 0 otherwise.
 */
static inline int kf_find_kindle_mount(char *out_path, size_t out_size)
{
  if (out_path == NULL || out_size == 0) return 0;
  out_path[0] = '\0';

  int count = getfsstat(NULL, 0, MNT_NOWAIT);
  if (count <= 0) return 0;

  size_t buf_size = (size_t)count * sizeof(struct statfs);
  struct statfs *mounts = (struct statfs *)malloc(buf_size);
  if (mounts == NULL) return 0;

  int n = getfsstat(mounts, (int)buf_size, MNT_NOWAIT);
  if (n <= 0) {
    free(mounts);
    return 0;
  }

  int found = 0;
  /* Pass 1: prefer msdos/exfat volumes under /Volumes/ (standard Kindle UMS) */
  for (int pass = 0; pass < 2 && !found; pass++) {
    for (int i = 0; i < n; i++) {
      const char *mnt = mounts[i].f_mntonname;
      if (strncmp(mnt, "/Volumes/", 9) != 0) continue;
      if (pass == 0) {
        int is_fat = (strcmp(mounts[i].f_fstypename, "msdos") == 0 ||
                      strcmp(mounts[i].f_fstypename, "exfat") == 0);
        int is_kindle_name = (strncmp(mnt + 9, "Kindle", 6) == 0);
        if (!is_fat && !is_kindle_name) continue;
      }
      if (kf_validate_kindle_mount(mnt, 1)) {
        size_t len = strlen(mnt);
        if (len + 1 <= out_size) {
          memcpy(out_path, mnt, len + 1);
          found = 1;
          break;
        }
      }
    }
  }

  free(mounts);
  return found;
}

/* Reads an optional human-readable device label from <mount>/system/version.txt. */
static inline void kf_ums_read_device_label(const char *mount_path, char *out, size_t out_size)
{
  if (out == NULL || out_size == 0) return;

  char vpath[PATH_MAX];
  char line[128] = {0};
  if (mount_path != NULL && kf_join_path(mount_path, "system/version.txt", vpath, sizeof(vpath)) == 0) {
    FILE *fp = fopen(vpath, "r");
    if (fp != NULL) {
      if (fgets(line, (int)sizeof(line), fp) != NULL) {
        size_t len = strlen(line);
        while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r' ||
                           isspace((unsigned char)line[len - 1]))) {
          line[--len] = '\0';
        }
      }
      fclose(fp);
    }
  }

  if (line[0] != '\0') {
    char safe[128];
    kf_sanitize_field(line, safe, sizeof(safe));
    if (strncmp(safe, "Kindle", 6) == 0) {
      snprintf(out, out_size, "%s (USB Mass Storage)", safe);
    } else {
      snprintf(out, out_size, "Kindle %s (USB Mass Storage)", safe);
    }
  } else {
    snprintf(out, out_size, "Kindle (USB Mass Storage)");
  }
}

static inline int kf_ums_storage_info(const char *mount_path, uint64_t *free_bytes, uint64_t *total_bytes)
{
  if (mount_path == NULL || free_bytes == NULL || total_bytes == NULL) return -1;
  struct statvfs vfs;
  if (statvfs(mount_path, &vfs) != 0) return -1;
  *free_bytes = (uint64_t)vfs.f_bavail * (uint64_t)vfs.f_frsize;
  *total_bytes = (uint64_t)vfs.f_blocks * (uint64_t)vfs.f_frsize;
  return 0;
}

/* Writes a real zero-filled file of exact length `total_bytes` in 1 MiB blocks
 * so FAT32 volumes report smooth live progress and cancel cleanly on SIGTERM.
 *
 * Returns:
 *   0  on success
 *  -2  if cancelled (incomplete file is unlinked)
 *  -1  on error (incomplete file is unlinked, errno preserved)
 */
static inline int kf_ums_write_filler_file(const char *full_path,
                                           uint64_t total_bytes,
                                           volatile sig_atomic_t *cancelled,
                                           kf_ums_progress_fn progress_fn,
                                           const void *cb_data)
{
  if (full_path == NULL) {
    errno = EINVAL;
    return -1;
  }

  int fd = open(full_path, O_CREAT | O_EXCL | O_WRONLY, 0600);
  if (fd < 0) return -1;

  const size_t buf_size = (size_t)KF_BYTES_PER_MIB;
  unsigned char *zero_buf = (unsigned char *)calloc(1, buf_size);
  if (zero_buf == NULL) {
    close(fd);
    unlink(full_path);
    errno = ENOMEM;
    return -1;
  }

  uint64_t written = 0;
  int rc = 0;
  int saved_errno = 0;

  while (written < total_bytes) {
    if (cancelled != NULL && *cancelled) {
      rc = -2;
      break;
    }

    uint64_t rem = total_bytes - written;
    size_t step = (rem < (uint64_t)buf_size) ? (size_t)rem : buf_size;
    size_t off = 0;

    while (off < step) {
      if (cancelled != NULL && *cancelled) {
        rc = -2;
        break;
      }
      ssize_t n = write(fd, zero_buf + off, step - off);
      if (n < 0) {
        if (errno == EINTR) continue;
        saved_errno = errno;
        rc = -1;
        break;
      }
      off += (size_t)n;
    }
    if (rc != 0) break;

    written += step;
    if (progress_fn != NULL) {
      if (progress_fn(written, total_bytes, cb_data) != 0) {
        rc = -2;
        break;
      }
    }
  }

  free(zero_buf);

  if (rc == 0) {
    if (fsync(fd) != 0 && errno != EINVAL && errno != ENOTSUP) {
      saved_errno = errno;
      rc = -1;
    }
  }

  if (close(fd) != 0 && rc == 0) {
    saved_errno = errno;
    rc = -1;
  }

  if (rc != 0) {
    unlink(full_path);
    if (rc == -1 && saved_errno != 0) {
      errno = saved_errno;
    }
  }
  return rc;
}

#endif /* KINDLE_UMS_H */
