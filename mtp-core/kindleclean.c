/* kindleclean.c - Deletes FILLER_*.dat and leftover update*.bin/.partial files
 * from a Kindle in a SINGLE MTP session. Counterpart to kindlefill.c.
 *
 * Build:
 *   P="$(brew --prefix)"
 *   cc -O2 -Wall -Wextra kindleclean.c -o kindleclean \
 *     -I"$P/include" -I"$P/include/libmtp" -L"$P/lib" -lmtp
 *
 * Usage:
 *   ./kindleclean [--dry-run|-n] [--machine-output|-m]
 *
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Jo-ReverseLab
 */
#include <libmtp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "kindle_common.h"
#include "kindle_ums.h"

static volatile sig_atomic_t g_cancelled = 0;

static void handle_signal(int sig)
{
  (void)sig;
  g_cancelled = 1;
}

static void free_file_list(LIBMTP_file_t *list)
{
  LIBMTP_file_t *cur = list;
  while (cur != NULL) {
    LIBMTP_file_t *next = cur->next;
    LIBMTP_destroy_file_t(cur);
    cur = next;
  }
}

static void emit_error(int machine_output, int code, const char *msg)
{
  fprintf(stderr, "Error (%d): %s\n", code, msg);
  if (machine_output) {
    char safe[256];
    kf_sanitize_field(msg, safe, sizeof(safe));
    printf("EVENT:ERROR\tcode=%d\tmessage=%s\n", code, safe);
    fflush(stdout);
  }
}

static void report_storage(LIBMTP_mtpdevice_t *device, const char *phase, int machine_output)
{
  int idx = 0;
  for (LIBMTP_devicestorage_t *s = device->storage; s != NULL; s = s->next) {
    long long free_mb = kf_bytes_to_mb(s->FreeSpaceInBytes);
    long long max_mb = kf_bytes_to_mb(s->MaxCapacity);
    fprintf(stderr, "Storage[%d] 0x%08x (%s): %lld MB free / %lld MB total\n",
            idx++, s->id, phase, free_mb, max_mb);
    if (machine_output) {
      printf("EVENT:STORAGE\tphase=%s\tid=0x%08x\tfree_mb=%lld\tmax_mb=%lld\tfree_bytes=%llu\tmax_bytes=%llu\n",
             phase, s->id, free_mb, max_mb,
             (unsigned long long)s->FreeSpaceInBytes,
             (unsigned long long)s->MaxCapacity);
      fflush(stdout);
    }
  }
}

static int report_ums_storage(const char *mount_path, const char *phase, int machine_output)
{
  uint64_t free_bytes = 0, total_bytes = 0;
  if (kf_ums_storage_info(mount_path, &free_bytes, &total_bytes) != 0) {
    return -1;
  }
  long long free_mb = kf_bytes_to_mb(free_bytes);
  long long max_mb = kf_bytes_to_mb(total_bytes);
  fprintf(stderr, "Storage %s (%s): %lld MB free / %lld MB total\n",
          mount_path, phase, free_mb, max_mb);
  if (machine_output) {
    printf("EVENT:STORAGE\tphase=%s\tid=ums\tfree_mb=%lld\tmax_mb=%lld\tfree_bytes=%llu\tmax_bytes=%llu\n",
           phase, free_mb, max_mb,
           (unsigned long long)free_bytes,
           (unsigned long long)total_bytes);
    fflush(stdout);
  }
  return 0;
}

static int run_ums_clean(const char *mount_path, int dry_run, int machine_output)
{
  char label[256];
  kf_ums_read_device_label(mount_path, label, sizeof(label));
  if (machine_output) {
    char safe_model[256];
    kf_sanitize_field(label, safe_model, sizeof(safe_model));
    printf("EVENT:DEVICE\tmodel=%s\n", safe_model);
    fflush(stdout);
  } else {
    fprintf(stderr, "Connected device: %s (%s)\n", label, mount_path);
  }

  uint64_t before_free = 0, before_total = 0;
  (void)kf_ums_storage_info(mount_path, &before_free, &before_total);

  if (report_ums_storage(mount_path, "before", machine_output) != 0) {
    emit_error(machine_output, 3, "Could not read storage info for mounted Kindle volume.");
    return 3;
  }

  DIR *dp = opendir(mount_path);
  if (dp == NULL) {
    emit_error(machine_output, 3, "Could not open mounted Kindle root directory.");
    return 3;
  }

  int matched = 0, deleted = 0, failed = 0;
  uint64_t matched_bytes = 0, freed_bytes = 0;
  uint32_t seq_id = 1;

  struct dirent *de = NULL;
  while ((de = readdir(dp)) != NULL && !g_cancelled) {
    if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0) continue;
    int is_filler = kf_is_filler_file(de->d_name);
    int is_update = kf_is_update_artifact(de->d_name);
    if (!is_filler && !is_update) continue;

    char full_path[PATH_MAX];
    if (kf_join_path(mount_path, de->d_name, full_path, sizeof(full_path)) != 0) continue;

    struct stat st;
    if (lstat(full_path, &st) != 0 || !S_ISREG(st.st_mode)) continue;

    uint64_t fsize = (uint64_t)st.st_size;
    uint32_t item_id = seq_id++;
    const char *kind = is_filler ? "filler" : "update";
    matched++;
    matched_bytes += fsize;

    char safe_name[256];
    kf_sanitize_field(de->d_name, safe_name, sizeof(safe_name));
    if (machine_output) {
      printf("EVENT:FILE_FOUND\tfilename=%s\titem_id=%u\tsize_bytes=%llu\tkind=%s\n",
             safe_name, (unsigned int)item_id, (unsigned long long)fsize, kind);
      fflush(stdout);
    }

    if (dry_run) {
      fprintf(stderr, "[dry-run] would delete: %s (%lld MB)\n",
              de->d_name, kf_bytes_to_mb(fsize));
      continue;
    }

    fprintf(stderr, "Deleting %s ... ", de->d_name);
    fflush(stderr);
    if (unlink(full_path) == 0) {
      fprintf(stderr, "OK\n");
      deleted++;
      freed_bytes += fsize;
      if (machine_output) {
        printf("EVENT:FILE_DELETED\tfilename=%s\titem_id=%u\tok=1\tsize_bytes=%llu\n",
               safe_name, (unsigned int)item_id, (unsigned long long)fsize);
        fflush(stdout);
      }
    } else {
      fprintf(stderr, "FAILED (%s)\n", strerror(errno));
      failed++;
      if (machine_output) {
        printf("EVENT:FILE_DELETED\tfilename=%s\titem_id=%u\tok=0\tsize_bytes=%llu\n",
               safe_name, (unsigned int)item_id, (unsigned long long)fsize);
        fflush(stdout);
      }
    }
  }
  closedir(dp);

  if (g_cancelled) {
    if (machine_output) {
      printf("EVENT:CANCELLED\ttemp_cleaned=1\n");
      fflush(stdout);
    }
    fprintf(stderr, "Cancelled by user.\n");
    return 130;
  }

  if (!dry_run && deleted > 0) {
    sync();
    /* macOS FSKit msdos may update statvfs free-cluster counts asynchronously. */
    struct timespec pause_ts = {0, 100000000L}; /* 100 ms */
    for (int retry = 0; retry < 10; retry++) {
      uint64_t cur_free = 0, cur_total = 0;
      if (kf_ums_storage_info(mount_path, &cur_free, &cur_total) == 0 && cur_free > before_free) {
        break;
      }
      nanosleep(&pause_ts, NULL);
    }
  }
  (void)report_ums_storage(mount_path, "after", machine_output);

  fprintf(stderr, "%s: %d matched (%lld MB), %d deleted (%lld MB), %d failed.\n",
          dry_run ? "DRY RUN" : "DONE",
          matched, kf_bytes_to_mb(matched_bytes),
          deleted, kf_bytes_to_mb(freed_bytes), failed);

  if (machine_output) {
    printf("EVENT:CLEAN_DONE\tdry_run=%d\tmatched=%d\tdeleted=%d\tfailed=%d\tmatched_mb=%lld\tfreed_mb=%lld\n",
           dry_run, matched, deleted, failed,
           kf_bytes_to_mb(matched_bytes), kf_bytes_to_mb(freed_bytes));
    fflush(stdout);
  }

  return failed ? 5 : 0;
}

static void print_usage(const char *prog)
{
  fprintf(stderr,
          "kindleclean %s - Remove FILLER_* and leftover update*.bin files via MTP or USB Mass Storage\n\n"
          "Usage: %s [options]\n\n"
          "Options:\n"
          "  --mount <path>       Target mounted Kindle volume directly (e.g. /Volumes/Kindle)\n"
          "  -n, --dry-run        List matching files without deleting anything\n"
          "  -m, --machine-output Emit structured EVENT: lines on stdout (for GUI)\n"
          "  -v, --version        Print version and exit\n"
          "  -h, --help           Show this help message\n",
          KINDLEFILL_VERSION, prog);
}

int main(int argc, char **argv)
{
  int dry_run = 0;
  int machine_output = 0;
  const char *mount_path = NULL;

  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "-m") == 0 || strcmp(argv[i], "--machine-output") == 0) {
      machine_output = 1;
    }
  }

  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "-n") == 0 || strcmp(argv[i], "--dry-run") == 0) {
      dry_run = 1;
    } else if (strcmp(argv[i], "-m") == 0 || strcmp(argv[i], "--machine-output") == 0) {
      machine_output = 1;
    } else if (strcmp(argv[i], "--mount") == 0 && i + 1 < argc) {
      mount_path = argv[++i];
    } else if (strcmp(argv[i], "-v") == 0 || strcmp(argv[i], "--version") == 0) {
      printf("kindleclean %s\n", KINDLEFILL_VERSION);
      return 0;
    } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
      print_usage(argv[0]);
      return 0;
    } else {
      fprintf(stderr, "Unknown option: %s\n", argv[i]);
      print_usage(argv[0]);
      return 4;
    }
  }

  signal(SIGINT, handle_signal);
  signal(SIGTERM, handle_signal);

  if (mount_path != NULL) {
    if (!kf_validate_kindle_mount(mount_path, 1)) {
      emit_error(machine_output, 4,
                 "Invalid --mount path (must be a mounted Kindle volume containing documents/ and system/).");
      return 4;
    }
    return run_ums_clean(mount_path, dry_run, machine_output);
  }

  LIBMTP_raw_device_t *raw = NULL;
  int nraw = 0;
  char auto_mount[PATH_MAX] = {0};
  int found_ums = 0;
  LIBMTP_Init();

  const int max_attempts = 8;
  int attempts = 0;
  while (attempts < max_attempts && !g_cancelled) {
    attempts++;
    if (machine_output) {
      printf("EVENT:DETECTING\tattempt=%d\tmax=%d\n", attempts, max_attempts);
      fflush(stdout);
    }
    if (LIBMTP_Detect_Raw_Devices(&raw, &nraw) == 0 && nraw > 0) {
      break;
    }
    if (kf_find_kindle_mount(auto_mount, sizeof(auto_mount))) {
      found_ums = 1;
      break;
    }
    if (attempts < max_attempts && !g_cancelled) {
      sleep(2);
    }
  }

  if (g_cancelled) {
    if (raw != NULL) free(raw);
    if (machine_output) {
      printf("EVENT:CANCELLED\ttemp_cleaned=1\n");
      fflush(stdout);
    }
    return 130;
  }

  if (found_ums) {
    if (raw != NULL) free(raw);
    return run_ums_clean(auto_mount, dry_run, machine_output);
  }

  if (nraw == 0) {
    emit_error(machine_output, 1,
               "No Kindle found (neither MTP nor mounted USB Mass Storage volume). Unplug and replug the Kindle, then try again.");
    return 1;
  }

  LIBMTP_mtpdevice_t *device = LIBMTP_Open_Raw_Device_Uncached(&raw[0]);
  free(raw);
  raw = NULL;

  if (device == NULL) {
    emit_error(machine_output, 2,
               "Could not open MTP device (is OpenMTP or Android File Transfer running?).");
    return 2;
  }

  if (device->storage == NULL) {
    emit_error(machine_output, 3, "No storage info returned by device.");
    LIBMTP_Release_Device(device);
    return 3;
  }

  char *model = LIBMTP_Get_Modelname(device);
  if (model != NULL) {
    if (machine_output) {
      char safe_model[128];
      kf_sanitize_field(model, safe_model, sizeof(safe_model));
      printf("EVENT:DEVICE\tmodel=%s\n", safe_model);
      fflush(stdout);
    } else {
      fprintf(stderr, "Connected device: %s\n", model);
    }
    free(model);
  }

  report_storage(device, "before", machine_output);

  int matched = 0, deleted = 0, failed = 0;
  uint64_t matched_bytes = 0, freed_bytes = 0;

  for (LIBMTP_devicestorage_t *s = device->storage; s != NULL && !g_cancelled; s = s->next) {
    LIBMTP_file_t *fl = LIBMTP_Get_Files_And_Folders(device, s->id, 0);
    for (LIBMTP_file_t *f = fl; f != NULL && !g_cancelled; f = f->next) {
      if (f->filename == NULL) continue;
      int is_filler = kf_is_filler_file(f->filename);
      int is_update = kf_is_update_artifact(f->filename);
      if (!is_filler && !is_update) continue;

      const char *kind = is_filler ? "filler" : "update";
      matched++;
      matched_bytes += f->filesize;

      char safe_name[256];
      kf_sanitize_field(f->filename, safe_name, sizeof(safe_name));
      if (machine_output) {
        printf("EVENT:FILE_FOUND\tfilename=%s\titem_id=%u\tsize_bytes=%llu\tkind=%s\n",
               safe_name, (unsigned int)f->item_id, (unsigned long long)f->filesize, kind);
        fflush(stdout);
      }

      if (dry_run) {
        fprintf(stderr, "[dry-run] would delete: %s (%lld MB, ID %u)\n",
                f->filename, kf_bytes_to_mb(f->filesize), (unsigned int)f->item_id);
        continue;
      }

      fprintf(stderr, "Deleting %s (ID %u) ... ", f->filename, (unsigned int)f->item_id);
      fflush(stderr);
      if (LIBMTP_Delete_Object(device, f->item_id) == 0) {
        fprintf(stderr, "OK\n");
        deleted++;
        freed_bytes += f->filesize;
        if (machine_output) {
          printf("EVENT:FILE_DELETED\tfilename=%s\titem_id=%u\tok=1\tsize_bytes=%llu\n",
                 safe_name, (unsigned int)f->item_id, (unsigned long long)f->filesize);
          fflush(stdout);
        }
      } else {
        fprintf(stderr, "FAILED\n");
        LIBMTP_Dump_Errorstack(device);
        LIBMTP_Clear_Errorstack(device);
        failed++;
        if (machine_output) {
          printf("EVENT:FILE_DELETED\tfilename=%s\titem_id=%u\tok=0\tsize_bytes=%llu\n",
                 safe_name, (unsigned int)f->item_id, (unsigned long long)f->filesize);
          fflush(stdout);
        }
      }
    }
    free_file_list(fl);
  }

  if (g_cancelled) {
    LIBMTP_Release_Device(device);
    if (machine_output) {
      printf("EVENT:CANCELLED\ttemp_cleaned=1\n");
      fflush(stdout);
    }
    fprintf(stderr, "Cancelled by user.\n");
    return 130;
  }

  if (!dry_run && deleted > 0) {
    (void)LIBMTP_Get_Storage(device, LIBMTP_STORAGE_SORTBY_NOTSORTED);
  }
  report_storage(device, "after", machine_output);

  fprintf(stderr, "%s: %d matched (%lld MB), %d deleted (%lld MB), %d failed.\n",
          dry_run ? "DRY RUN" : "DONE",
          matched, kf_bytes_to_mb(matched_bytes),
          deleted, kf_bytes_to_mb(freed_bytes), failed);

  if (machine_output) {
    printf("EVENT:CLEAN_DONE\tdry_run=%d\tmatched=%d\tdeleted=%d\tfailed=%d\tmatched_mb=%lld\tfreed_mb=%lld\n",
           dry_run, matched, deleted, failed,
           kf_bytes_to_mb(matched_bytes), kf_bytes_to_mb(freed_bytes));
    fflush(stdout);
  }

  LIBMTP_Release_Device(device);
  return failed ? 5 : 0;
}
