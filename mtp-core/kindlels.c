/* kindlels.c - Inspects Kindle storage and lists files in the root or a
 * subfolder in a SINGLE MTP session.
 *
 * Build:
 *   P="$(brew --prefix)"
 *   cc -O2 -Wall -Wextra kindlels.c -o kindlels \
 *     -I"$P/include" -I"$P/include/libmtp" -L"$P/lib" -lmtp
 *
 * Usage:
 *   ./kindlels [--machine-output|-m] [folder]
 *
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Jo-ReverseLab
 */
#include <libmtp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "kindle_common.h"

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

static uint32_t find_folder(LIBMTP_mtpdevice_t *device, const char *folder)
{
  uint32_t found = 0;
  for (LIBMTP_devicestorage_t *s = device->storage; s != NULL && found == 0; s = s->next) {
    LIBMTP_file_t *fl = LIBMTP_Get_Files_And_Folders(device, s->id, 0);
    for (LIBMTP_file_t *f = fl; f != NULL; f = f->next) {
      if (f->filename != NULL && f->filesize == 0 && strcmp(f->filename, folder) == 0) {
        found = f->item_id;
        break;
      }
    }
    free_file_list(fl);
  }
  return found;
}

static void print_usage(const char *prog)
{
  fprintf(stderr,
          "kindlels %s - Inspect Kindle storage and list files via MTP\n\n"
          "Usage: %s [options] [folder]\n\n"
          "Options:\n"
          "  -m, --machine-output Emit structured EVENT: lines on stdout (for GUI)\n"
          "  -v, --version        Print version and exit\n"
          "  -h, --help           Show this help message\n",
          KINDLEFILL_VERSION, prog);
}

int main(int argc, char **argv)
{
  const char *folder = NULL;
  int machine_output = 0;

  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "-m") == 0 || strcmp(argv[i], "--machine-output") == 0) {
      machine_output = 1;
    }
  }

  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "-m") == 0 || strcmp(argv[i], "--machine-output") == 0) {
      machine_output = 1;
    } else if (strcmp(argv[i], "-v") == 0 || strcmp(argv[i], "--version") == 0) {
      printf("kindlels %s\n", KINDLEFILL_VERSION);
      return 0;
    } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
      print_usage(argv[0]);
      return 0;
    } else if (argv[i][0] == '-') {
      fprintf(stderr, "Unknown option: %s\n", argv[i]);
      print_usage(argv[0]);
      return 4;
    } else {
      folder = argv[i];
    }
  }

  signal(SIGINT, handle_signal);
  signal(SIGTERM, handle_signal);

  LIBMTP_raw_device_t *raw = NULL;
  int nraw = 0;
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

  if (nraw == 0) {
    emit_error(machine_output, 1,
               "No MTP device found. Unplug and replug the Kindle, then try again.");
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

  for (LIBMTP_devicestorage_t *s = device->storage; s != NULL; s = s->next) {
    long long free_mb = kf_bytes_to_mb(s->FreeSpaceInBytes);
    long long max_mb = kf_bytes_to_mb(s->MaxCapacity);
    fprintf(stderr, "Storage 0x%08x: %lld MB free / %lld MB total\n", s->id, free_mb, max_mb);
    if (machine_output) {
      printf("EVENT:STORAGE\tid=0x%08x\tfree_mb=%lld\tmax_mb=%lld\tfree_bytes=%llu\tmax_bytes=%llu\n",
             s->id, free_mb, max_mb,
             (unsigned long long)s->FreeSpaceInBytes,
             (unsigned long long)s->MaxCapacity);
      fflush(stdout);
    }
  }

  uint32_t parent = 0;
  if (folder != NULL) {
    parent = find_folder(device, folder);
    if (parent == 0) {
      emit_error(machine_output, 5, "Requested folder not found in Kindle root.");
      LIBMTP_Release_Device(device);
      return 5;
    }
    fprintf(stderr, "--- Contents of %s (ID %u) ---\n", folder, (unsigned int)parent);
  }

  int total_count = 0, filler_count = 0, update_count = 0;
  uint64_t filler_bytes = 0;

  for (LIBMTP_devicestorage_t *s = device->storage; s != NULL && !g_cancelled; s = s->next) {
    LIBMTP_file_t *fl = LIBMTP_Get_Files_And_Folders(device, s->id, parent);
    for (LIBMTP_file_t *f = fl; f != NULL; f = f->next) {
      if (f->filename == NULL) continue;
      total_count++;
      const char *kind = "other";
      if (kf_is_filler_file(f->filename)) {
        kind = "filler";
        filler_count++;
        filler_bytes += f->filesize;
      } else if (kf_is_update_artifact(f->filename)) {
        kind = "update";
        update_count++;
      } else if (f->filetype == LIBMTP_FILETYPE_FOLDER || f->filesize == 0) {
        kind = "folder";
      }

      if (machine_output) {
        char safe_name[256];
        kf_sanitize_field(f->filename, safe_name, sizeof(safe_name));
        printf("EVENT:ENTRY\tfilename=%s\titem_id=%u\tsize_bytes=%llu\tkind=%s\n",
               safe_name, (unsigned int)f->item_id, (unsigned long long)f->filesize, kind);
        fflush(stdout);
      } else {
        printf("%10llu  %s\n", (unsigned long long)f->filesize, f->filename);
      }
    }
    free_file_list(fl);
  }

  if (machine_output) {
    printf("EVENT:LS_DONE\tcount=%d\tfiller_count=%d\tfiller_mb=%lld\tupdate_count=%d\n",
           total_count, filler_count, kf_bytes_to_mb(filler_bytes), update_count);
    fflush(stdout);
  }

  LIBMTP_Release_Device(device);
  return 0;
}
