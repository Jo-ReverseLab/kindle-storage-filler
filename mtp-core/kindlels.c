/* kindlels.c - Inspects Kindle storage and lists files in the root or a
 * subfolder. Works over MTP (single session) and on mounted USB Mass Storage
 * Kindles.
 *
 * Build:
 *   P="$(brew --prefix)"
 *   cc -O2 -Wall -Wextra kindlels.c -o kindlels \
 *     -I"$P/include" -I"$P/include/libmtp" -L"$P/lib" -lmtp
 *
 * Usage:
 *   ./kindlels [--mount <path> | --mtp] [--machine-output|-m] [folder]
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
#include "kindle_mtp.h"
#include "kindle_ums.h"

static volatile sig_atomic_t g_cancelled = 0;

static void handle_signal(int sig)
{
  (void)sig;
  g_cancelled = 1;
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
    LIBMTP_file_t *fl = kf_mtp_list_root(device, s->id);
    for (LIBMTP_file_t *f = fl; f != NULL; f = f->next) {
      if (f->filename != NULL && f->filetype == LIBMTP_FILETYPE_FOLDER && strcmp(f->filename, folder) == 0) {
        found = f->item_id;
        break;
      }
    }
    kf_mtp_free_list(fl);
  }
  return found;
}

static int run_ums_ls(const char *mount_path, const char *folder, int machine_output)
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

  uint64_t free_bytes = 0, total_bytes = 0;
  if (kf_ums_storage_info(mount_path, &free_bytes, &total_bytes) != 0) {
    emit_error(machine_output, 3, "Could not read storage info for mounted Kindle volume.");
    return 3;
  }

  long long free_mb = kf_bytes_to_mb(free_bytes);
  long long max_mb = kf_bytes_to_mb(total_bytes);
  fprintf(stderr, "Storage %s: %lld MB free / %lld MB total\n", mount_path, free_mb, max_mb);
  if (machine_output) {
    printf("EVENT:STORAGE\tid=ums\tfree_mb=%lld\tmax_mb=%lld\tfree_bytes=%llu\tmax_bytes=%llu\n",
           free_mb, max_mb,
           (unsigned long long)free_bytes,
           (unsigned long long)total_bytes);
    fflush(stdout);
  }

  char target_dir[PATH_MAX];
  if (folder != NULL) {
    if (strchr(folder, '/') != NULL || strcmp(folder, ".") == 0 || strcmp(folder, "..") == 0) {
      emit_error(machine_output, 4, "Invalid folder name.");
      return 4;
    }
    if (kf_join_path(mount_path, folder, target_dir, sizeof(target_dir)) != 0 || !kf_is_dir(target_dir)) {
      emit_error(machine_output, 5, "Requested folder not found in Kindle root.");
      return 5;
    }
    fprintf(stderr, "--- Contents of %s ---\n", folder);
  } else {
    size_t len = strlen(mount_path);
    if (len + 1 > sizeof(target_dir)) {
      emit_error(machine_output, 4, "Mount path too long.");
      return 4;
    }
    memcpy(target_dir, mount_path, len + 1);
  }

  DIR *dp = opendir(target_dir);
  if (dp == NULL) {
    emit_error(machine_output, 3, "Could not open target directory on mounted Kindle volume.");
    return 3;
  }

  int total_count = 0, filler_count = 0, update_count = 0;
  uint64_t filler_bytes = 0;
  uint32_t seq_id = 1;

  struct dirent *de = NULL;
  while ((de = readdir(dp)) != NULL && !g_cancelled) {
    if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0) continue;

    char full_path[PATH_MAX];
    if (kf_join_path(target_dir, de->d_name, full_path, sizeof(full_path)) != 0) continue;

    struct stat st;
    if (lstat(full_path, &st) != 0) continue;

    int is_dir = S_ISDIR(st.st_mode);
    uint64_t fsize = is_dir ? 0ULL : (uint64_t)st.st_size;
    uint32_t item_id = seq_id++;
    total_count++;

    const char *kind = "other";
    if (is_dir) {
      kind = "folder";
    } else if (kf_is_filler_file(de->d_name)) {
      kind = "filler";
      filler_count++;
      filler_bytes += fsize;
    } else if (kf_is_update_artifact(de->d_name)) {
      kind = "update";
      update_count++;
    }

    if (machine_output) {
      char safe_name[256];
      kf_sanitize_field(de->d_name, safe_name, sizeof(safe_name));
      printf("EVENT:ENTRY\tfilename=%s\titem_id=%u\tsize_bytes=%llu\tkind=%s\n",
             safe_name, (unsigned int)item_id, (unsigned long long)fsize, kind);
      fflush(stdout);
    } else {
      printf("%10llu  %s%s\n", (unsigned long long)fsize, de->d_name, is_dir ? "/" : "");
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

  if (machine_output) {
    printf("EVENT:LS_DONE\tcount=%d\tfiller_count=%d\tfiller_mb=%lld\tupdate_count=%d\n",
           total_count, filler_count, kf_bytes_to_mb(filler_bytes), update_count);
    fflush(stdout);
  }
  return 0;
}

static void print_usage(const char *prog)
{
  fprintf(stderr,
          "kindlels %s - Inspect Kindle storage and list files via MTP or USB Mass Storage\n\n"
          "Usage: %s [options] [folder]\n\n"
          "Options:\n"
          "  --mount <path>       Use this mounted Kindle volume (USB Mass Storage), e.g. /Volumes/Kindle\n"
          "  --mtp                Use an MTP Kindle only; never fall back to a mounted volume\n"
          "  -m, --machine-output Emit structured EVENT: lines on stdout (for GUI)\n"
          "  -v, --version        Print version and exit\n"
          "  -h, --help           Show this help message\n\n"
          "Without --mount or --mtp, the tool looks for an MTP Kindle and for a mounted\n"
          "Kindle volume (FAT/exFAT with documents/, system/ and system/version.txt) and uses whichever it finds.\n",
          KINDLEFILL_VERSION, prog);
}

int main(int argc, char **argv)
{
  const char *folder = NULL;
  const char *mount_path = NULL;
  int mtp_only = 0;
  int machine_output = 0;

  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "-m") == 0 || strcmp(argv[i], "--machine-output") == 0) {
      machine_output = 1;
    }
  }

  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "-m") == 0 || strcmp(argv[i], "--machine-output") == 0) {
      machine_output = 1;
    } else if (strcmp(argv[i], "--mtp") == 0) {
      mtp_only = 1;
    } else if (strcmp(argv[i], "--mount") == 0) {
      if (i + 1 >= argc) {
        emit_error(machine_output, 4, "Missing value for --mount.");
        return 4;
      }
      mount_path = argv[++i];
    } else if (strcmp(argv[i], "-v") == 0 || strcmp(argv[i], "--version") == 0) {
      printf("kindlels %s\n", KINDLEFILL_VERSION);
      return 0;
    } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
      print_usage(argv[0]);
      return 0;
    } else if (argv[i][0] == '-') {
      char msg[160];
      snprintf(msg, sizeof(msg), "Unknown option: %.100s (see --help).", argv[i]);
      emit_error(machine_output, 4, msg);
      return 4;
    } else if (folder != NULL) {
      emit_error(machine_output, 4, "Only one folder can be listed at a time.");
      return 4;
    } else {
      folder = argv[i];
    }
  }

  if (mount_path != NULL && mtp_only) {
    emit_error(machine_output, 4, "--mount and --mtp cannot be used together.");
    return 4;
  }

  signal(SIGINT, handle_signal);
  signal(SIGTERM, handle_signal);
  /* If the GUI goes away, writes to stdout must not kill us. */
  signal(SIGPIPE, SIG_IGN);

  if (mount_path != NULL) {
    if (!kf_validate_kindle_mount(mount_path, 1)) {
      emit_error(machine_output, 4,
                 "Invalid --mount path (must be a mounted FAT/exFAT Kindle volume containing documents/ and system/).");
      return 4;
    }
    return run_ums_ls(mount_path, folder, machine_output);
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
    if (!mtp_only && kf_find_kindle_mount(auto_mount, sizeof(auto_mount))) {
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
    fprintf(stderr, "Cancelled by user before a Kindle was found.\n");
    return 130;
  }

  if (found_ums) {
    if (raw != NULL) free(raw);
    return run_ums_ls(auto_mount, folder, machine_output);
  }

  if (nraw == 0) {
    emit_error(machine_output, 1,
               mtp_only ? "No MTP Kindle found. Unlock the Kindle, check that it shows its USB screen, then unplug and replug it."
                        : "No Kindle found (neither MTP nor a mounted Kindle volume). Unlock the Kindle, check that it shows its USB screen, then unplug and replug it.");
    return 1;
  }

  LIBMTP_mtpdevice_t *device = LIBMTP_Open_Raw_Device_Uncached(&raw[0]);
  free(raw);
  raw = NULL;

  if (device == NULL) {
    emit_error(machine_output, 2,
               "Could not open MTP device. Make sure OpenMTP, Android File Transfer, MacDroid, or Image Capture are closed.");
    return 2;
  }

  if (device->storage == NULL) {
    emit_error(machine_output, 3, "No storage info returned by device (is the Kindle unlocked?).");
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
    LIBMTP_file_t *fl = (parent == 0) ? kf_mtp_list_root(device, s->id)
                                      : LIBMTP_Get_Files_And_Folders(device, s->id, parent);
    for (LIBMTP_file_t *f = fl; f != NULL && !g_cancelled; f = f->next) {
      if (f->filename == NULL) continue;
      total_count++;
      const char *kind = "other";
      if (f->filetype == LIBMTP_FILETYPE_FOLDER) {
        kind = "folder";
      } else if (kf_is_filler_file(f->filename)) {
        kind = "filler";
        filler_count++;
        filler_bytes += f->filesize;
      } else if (kf_is_update_artifact(f->filename)) {
        kind = "update";
        update_count++;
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
    kf_mtp_free_list(fl);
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

  if (machine_output) {
    printf("EVENT:LS_DONE\tcount=%d\tfiller_count=%d\tfiller_mb=%lld\tupdate_count=%d\n",
           total_count, filler_count, kf_bytes_to_mb(filler_bytes), update_count);
    fflush(stdout);
  }

  LIBMTP_Release_Device(device);
  return 0;
}
