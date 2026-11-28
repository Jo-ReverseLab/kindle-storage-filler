/* kindle_ums.h - Pure-C USB Mass Storage (UMS) helpers for Kindle tools.
 *
 * Supports Kindles that mount as a FAT volume under /Volumes/Kindle (e.g. Kindle
 * Paperwhite 11th gen and Kindle 11th gen 2022 on firmware 5.19.2) using the same
 * chunking rules as the MTP path, plus strict checks that the target really is a
 * Kindle volume and never a disk of the Mac.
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

/* Returns 1 if path lives on a FAT or exFAT volume, the formats Kindles use in
 * USB Mass Storage mode. APFS/HFS+ disks of the Mac never qualify.
 */
static inline int kf_is_fat_volume(const char *path)
{
  struct statfs sfs;
  if (path == NULL || statfs(path, &sfs) != 0) return 0;
  return (strcmp(sfs.f_fstypename, "msdos") == 0 || strcmp(sfs.f_fstypename, "exfat") == 0) ? 1 : 0;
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
 * filesystem. Requires <path>/documents and <path>/system directories. Folder
 * names are matched case-insensitively (as FAT does): Kindles report "system"
 * or "System" depending on model and firmware.
 * When require_kindle_volume != 0, the path must also be a separate filesystem
 * (st_dev differs from /) formatted as FAT or exFAT. Unit tests pass 0 to check
 * the folder rules on a temporary directory.
 */
static inline int kf_validate_kindle_mount(const char *path, int require_kindle_volume)
{
  if (path == NULL || path[0] != '/') return 0;
  if (strcmp(path, "/") == 0) return 0;
  if (strncmp(path, "/System", 7) == 0 && (path[7] == '\0' || path[7] == '/')) return 0;

  struct stat st;
  if (stat(path, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;

  if (require_kindle_volume) {
    struct stat root_st;
    if (stat("/", &root_st) != 0) return 0;
    if (st.st_dev == root_st.st_dev) return 0;
    if (!kf_is_fat_volume(path)) return 0;
  }

  char sub[PATH_MAX];
  if (kf_join_path(path, "documents", sub, sizeof(sub)) != 0 || !kf_is_dir(sub)) return 0;
  if (kf_join_path(path, "system", sub, sizeof(sub)) != 0 || !kf_is_dir(sub)) return 0;

  return 1;
}

/* Returns 1 if <mount>/system/version.txt starts with "Kindle", the marker that
 * Kindle firmware writes. Used by automatic detection so an ordinary FAT USB
 * stick with "documents" and "system" folders is never picked.
 */
static inline int kf_ums_has_kindle_marker(const char *mount_path)
{
  char vpath[PATH_MAX];
  if (kf_join_path(mount_path, "system/version.txt", vpath, sizeof(vpath)) != 0) return 0;
  FILE *fp = fopen(vpath, "r");
  if (fp == NULL) return 0;
  char head[8] = {0};
  size_t n = fread(head, 1, 6, fp);
  fclose(fp);
  return (n == 6 && strncmp(head, "Kindle", 6) == 0) ? 1 : 0;
}

/* Auto-discovers a mounted Kindle USB Mass Storage volume under /Volumes/.
 * Accepts only FAT/exFAT volumes that pass kf_validate_kindle_mount() and carry
 * the Kindle firmware marker in system/version.txt. A Kindle without that file
 * can still be used explicitly with --mount.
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
  for (int i = 0; i < n && !found; i++) {
    const char *mnt = mounts[i].f_mntonname;
    if (strncmp(mnt, "/Volumes/", 9) != 0) continue;
    int is_fat = (strcmp(mounts[i].f_fstypename, "msdos") == 0 ||
                  strcmp(mounts[i].f_fstypename, "exfat") == 0);
    if (!is_fat) continue;
    if (kf_validate_kindle_mount(mnt, 1) && kf_ums_has_kindle_marker(mnt)) {
      size_t len = strlen(mnt);
      if (len + 1 <= out_size) {
        memcpy(out_path, mnt, len + 1);
        found = 1;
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

/* Writes a real zero-filled file of exact length `total_bytes` in 1 MiB blocks.
 * FAT volumes have no sparse files, so every byte is written. The page cache is
 * bypassed (F_NOCACHE) and the file is synced every KF_UMS_SYNC_BYTES, and
 * progress is only reported after a sync, so the progress bar follows data that
 * really reached the Kindle and Stop never waits for one long final flush.
 *
 * Returns:
 *   0  on success (complete file kept, even if a cancel arrived after the last block)
 *  -2  if cancelled (incomplete file is unlinked)
 *  -1  on error (incomplete file is unlinked, errno preserved)
 */
#define KF_UMS_SYNC_BYTES (16ULL * KF_BYTES_PER_MIB)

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
#ifdef F_NOCACHE
  (void)fcntl(fd, F_NOCACHE, 1); /* best effort; not all filesystems support it */
#endif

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
    if (written % KF_UMS_SYNC_BYTES == 0 || written == total_bytes) {
      if (fsync(fd) != 0 && errno != EINVAL && errno != ENOTSUP) {
        saved_errno = errno;
        rc = -1;
        break;
      }
      if (progress_fn != NULL && progress_fn(written, total_bytes, cb_data) != 0 &&
          written < total_bytes) {
        rc = -2;
        break;
      }
    }
  }

  free(zero_buf);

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
