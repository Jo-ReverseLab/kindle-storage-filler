/* kindlefill.c - Fills a Kindle's storage until ~target_free_mb (default 80 MB)
 * remains free, preventing automatic OTA updates before jailbreaking.
 * MTP Kindles are filled in a single MTP session; USB Mass Storage Kindles are
 * filled directly on the mounted volume.
 *
 * Build:
 *   P="$(brew --prefix)"
 *   cc -O2 -Wall -Wextra kindlefill.c -o kindlefill \
 *     -I"$P/include" -I"$P/include/libmtp" -L"$P/lib" -lmtp
 *
 * Usage:
 *   caffeinate -is ./kindlefill [--target-mb 80] [--chunk-mb 512] [--mount <path> | --mtp]
 *                               [--machine-output]
 *
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Jo-ReverseLab
 */
#include <libmtp.h>
#include <signal.h>
#include <stdint.h>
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

typedef struct {
  int chunk_index;
  int machine_output;
  long last_pct;
} progress_ctx_t;

static int progress_cb(const uint64_t sent, const uint64_t total, void const *const data)
{
  if (g_cancelled) {
    return 1; /* Tells libmtp to cancel the current transfer */
  }
  progress_ctx_t *ctx = (progress_ctx_t *)(uintptr_t)data;
  if (total == 0 || ctx == NULL) return 0;

  long pct = (long)((100ULL * sent) / total);
  if (pct > 100) pct = 100;

  if (pct != ctx->last_pct) {
    ctx->last_pct = pct;
    if (ctx->machine_output) {
      printf("EVENT:CHUNK_PROGRESS\tindex=%d\tpct=%ld\tsent_bytes=%llu\ttotal_bytes=%llu\n",
             ctx->chunk_index, pct, (unsigned long long)sent, (unsigned long long)total);
      fflush(stdout);
    } else {
      fprintf(stderr, "%ld%% ", pct);
      fflush(stderr);
    }
  }
  if (!ctx->machine_output && sent >= total) {
    fprintf(stderr, "\n");
  }
  return 0;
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

static int run_ums_fill(const char *mount_path,
                        long long target_free_mb,
                        long long chunk_mb,
                        int machine_output)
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

  int highest_filler = 0;
  int existing_fillers = 0;
  int update_files = 0;

  DIR *dp = opendir(mount_path);
  if (dp == NULL) {
    emit_error(machine_output, 3, "Could not open mounted Kindle root directory.");
    return 3;
  }
  struct dirent *de = NULL;
  while ((de = readdir(dp)) != NULL) {
    if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0) continue;
    int k = kf_parse_filler_number(de->d_name);
    if (k >= 0) {
      existing_fillers++;
      if (k > highest_filler) highest_filler = k;
    } else if (kf_is_update_artifact(de->d_name)) {
      update_files++;
    }
  }
  closedir(dp);

  if (machine_output) {
    printf("EVENT:SCAN_RESULT\texisting_fillers=%d\tmax_filler_num=%d\tupdate_files=%d\n",
           existing_fillers, highest_filler, update_files);
    fflush(stdout);
  }
  if (update_files > 0) {
    fprintf(stderr, "Warning: %d leftover update*.bin/.partial file(s) found in Kindle root.\n",
            update_files);
  }

  long long remaining = free_mb - target_free_mb;
  long long copied_mb = 0;
  int chunks_written = 0;

  if (machine_output) {
    printf("EVENT:PLAN\ttarget_mb=%lld\tchunk_mb=%lld\tto_write_mb=%lld\n",
           target_free_mb, chunk_mb, kf_planned_write_mb(remaining, chunk_mb));
    fflush(stdout);
  }

  if (remaining <= KF_STOP_MARGIN_MB) {
    fprintf(stderr, "Nothing to do - storage is already full enough (%lld MB free, target ~%lld MB).\n",
            free_mb, target_free_mb);
    if (machine_output) {
      printf("EVENT:DONE\tfinal_free_mb=%lld\ttarget_mb=%lld\tcopied_mb=0\tchunks_written=0\n",
             free_mb, target_free_mb);
      fflush(stdout);
    } else {
      printf("DONE\n");
    }
    return 0;
  }

  int n = highest_filler;
  char name[64];
  char dest_path[PATH_MAX];

  while (!g_cancelled) {
    long long chunk = kf_next_chunk_mb(remaining, chunk_mb);
    if (chunk < 1) break;

    n++;
    snprintf(name, sizeof(name), "FILLER_%03d.dat", n);
    if (kf_join_path(mount_path, name, dest_path, sizeof(dest_path)) != 0) {
      emit_error(machine_output, 4, "Destination path too long.");
      return 4;
    }

    uint64_t chunk_bytes = (uint64_t)chunk * KF_BYTES_PER_MIB;
    fprintf(stderr, "[%d] %s (%lld MB) -> %s ... ", n, name, chunk, mount_path);
    fflush(stderr);
    if (machine_output) {
      printf("EVENT:CHUNK_START\tindex=%d\tfilename=%s\tsize_mb=%lld\n", n, name, chunk);
      fflush(stdout);
    }

    progress_ctx_t pctx = { .chunk_index = n, .machine_output = machine_output, .last_pct = -1 };
    int rc = kf_ums_write_filler_file(dest_path, chunk_bytes, &g_cancelled, progress_cb, &pctx);

    /* rc == 0 means the file is complete, even if Stop arrived during the last block:
     * it is counted below and the loop then stops. */
    if (rc == -2) {
      fprintf(stderr, "\nTransfer cancelled by user. Incomplete file removed.\n");
      if (machine_output) {
        printf("EVENT:CANCELLED\ttemp_cleaned=1\n");
        fflush(stdout);
      }
      return 130;
    }

    if (rc != 0) {
      char err_msg[256];
      snprintf(err_msg, sizeof(err_msg),
               "Write failed for %s (%s). Make sure the Kindle volume is still mounted and retry.",
               name, strerror(errno));
      fprintf(stderr, "\n%s\n", err_msg);
      emit_error(machine_output, 5, err_msg);
      return 5;
    }

    remaining -= chunk;
    copied_mb += chunk;
    chunks_written++;

    fprintf(stderr, "OK, remaining: %lld MB\n", remaining);
    if (machine_output) {
      printf("EVENT:CHUNK_DONE\tindex=%d\tfilename=%s\titem_id=%u\tsize_mb=%lld\tremaining_mb=%lld\tcopied_mb=%lld\n",
             n, name, (unsigned int)n, chunk, remaining, copied_mb);
      fflush(stdout);
    }
  }

  if (g_cancelled) {
    if (machine_output) {
      printf("EVENT:CANCELLED\ttemp_cleaned=1\n");
      fflush(stdout);
    }
    fprintf(stderr, "Cancelled by user after %d complete file(s) (%lld MB).\n", chunks_written, copied_mb);
    return 130;
  }

  sync();

  long long final_free_mb = free_mb - copied_mb;
  uint64_t post_free = 0, post_total = 0;
  if (kf_ums_storage_info(mount_path, &post_free, &post_total) == 0) {
    final_free_mb = kf_bytes_to_mb(post_free);
  }

  fprintf(stderr, "DONE. Free space: %lld MB (target ~%lld MB, written: %lld MB in %d file(s)).\n",
          final_free_mb, target_free_mb, copied_mb, chunks_written);
  fprintf(stderr, "Eject the Kindle volume in Finder before unplugging, and keep the FILLER files until the jailbreak is complete.\n");

  if (machine_output) {
    printf("EVENT:DONE\tfinal_free_mb=%lld\ttarget_mb=%lld\tcopied_mb=%lld\tchunks_written=%d\n",
           final_free_mb, target_free_mb, copied_mb, chunks_written);
    fflush(stdout);
  } else {
    printf("DONE\n");
  }
  return 0;
}

static void print_usage(const char *prog)
{
  fprintf(stderr,
          "kindlefill %s - Fill Kindle storage via MTP or USB Mass Storage\n\n"
          "Usage: %s [options]\n\n"
          "Options:\n"
          "  --target-mb <N>     Target free space to leave in MiB (default: %lld, range: %lld-%lld)\n"
          "  --chunk-mb <N>      Max filler file size in MiB (default: %lld, range: %lld-%lld)\n"
          "  --mount <path>      Use this mounted Kindle volume (USB Mass Storage), e.g. /Volumes/Kindle\n"
          "  --mtp               Use an MTP Kindle only; never fall back to a mounted volume\n"
          "  -m, --machine-output Emit structured EVENT: lines on stdout (for GUI)\n"
          "  -v, --version       Print version and exit\n"
          "  -h, --help          Show this help message\n\n"
          "Without --mount or --mtp, the tool looks for an MTP Kindle and for a mounted\n"
          "Kindle volume (FAT/exFAT with documents/, system/ and system/version.txt) and uses whichever it finds.\n\n"
          "Tip: For MTP Kindles, quit OpenMTP/Android File Transfer, replug fresh, and run:\n"
          "  caffeinate -is %s\n",
          KINDLEFILL_VERSION, prog,
          KF_DEFAULT_TARGET_MB, KF_MIN_TARGET_MB, KF_MAX_TARGET_MB,
          KF_DEFAULT_CHUNK_MB, KF_MIN_CHUNK_MB, KF_MAX_CHUNK_MB, prog);
}

int main(int argc, char **argv)
{
  long long target_free_mb = KF_DEFAULT_TARGET_MB;
  long long chunk_mb = KF_DEFAULT_CHUNK_MB;
  const char *mount_path = NULL;
  int mtp_only = 0;
  int machine_output = 0;

  /* Pre-scan for machine-output so argument validation errors are also structured */
  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "--machine-output") == 0 || strcmp(argv[i], "-m") == 0) {
      machine_output = 1;
    }
  }

  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
      print_usage(argv[0]);
      return 0;
    } else if (strcmp(argv[i], "--version") == 0 || strcmp(argv[i], "-v") == 0) {
      printf("kindlefill %s\n", KINDLEFILL_VERSION);
      return 0;
    } else if (strcmp(argv[i], "--machine-output") == 0 || strcmp(argv[i], "-m") == 0) {
      machine_output = 1;
    } else if (strcmp(argv[i], "--mtp") == 0) {
      mtp_only = 1;
    } else if (strcmp(argv[i], "--target-mb") == 0 || strcmp(argv[i], "--chunk-mb") == 0 ||
               strcmp(argv[i], "--mount") == 0) {
      if (i + 1 >= argc) {
        char msg[128];
        snprintf(msg, sizeof(msg), "Missing value for %s.", argv[i]);
        emit_error(machine_output, 4, msg);
        return 4;
      }
      const char *opt = argv[i];
      const char *val = argv[++i];
      if (strcmp(opt, "--target-mb") == 0) {
        if (!kf_parse_ll(val, &target_free_mb) || !kf_validate_target_mb(target_free_mb)) {
          emit_error(machine_output, 4, "Invalid --target-mb value (allowed: 10-4096).");
          return 4;
        }
      } else if (strcmp(opt, "--chunk-mb") == 0) {
        if (!kf_parse_ll(val, &chunk_mb) || !kf_validate_chunk_mb(chunk_mb)) {
          emit_error(machine_output, 4, "Invalid --chunk-mb value (allowed: 16-2048).");
          return 4;
        }
      } else {
        mount_path = val;
      }
    } else {
      char msg[160];
      snprintf(msg, sizeof(msg), "Unknown option: %.100s (see --help).", argv[i]);
      emit_error(machine_output, 4, msg);
      return 4;
    }
  }

  if (mount_path != NULL && mtp_only) {
    emit_error(machine_output, 4, "--mount and --mtp cannot be used together.");
    return 4;
  }

  signal(SIGINT, handle_signal);
  signal(SIGTERM, handle_signal);
  /* If the GUI goes away, writes to stdout must not kill us mid-file. */
  signal(SIGPIPE, SIG_IGN);

  if (mount_path != NULL) {
    if (!kf_validate_kindle_mount(mount_path, 1)) {
      emit_error(machine_output, 4,
                 "Invalid --mount path (must be a mounted FAT/exFAT Kindle volume containing documents/ and system/).");
      return 4;
    }
    return run_ums_fill(mount_path, target_free_mb, chunk_mb, machine_output);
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
    fprintf(stderr, "Cancelled by user.\n");
    return 130;
  }

  if (found_ums) {
    if (raw != NULL) free(raw);
    return run_ums_fill(auto_mount, target_free_mb, chunk_mb, machine_output);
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

  LIBMTP_devicestorage_t *storage = device->storage;
  if (storage == NULL) {
    emit_error(machine_output, 3, "No storage info returned by device (is the Kindle unlocked?).");
    LIBMTP_Release_Device(device);
    return 3;
  }

  unsigned int storage_id = storage->id;
  long long free_mb = kf_bytes_to_mb(storage->FreeSpaceInBytes);
  long long max_mb = kf_bytes_to_mb(storage->MaxCapacity);

  fprintf(stderr, "Storage 0x%08x: %lld MB free / %lld MB total\n", storage_id, free_mb, max_mb);
  if (machine_output) {
    printf("EVENT:STORAGE\tid=0x%08x\tfree_mb=%lld\tmax_mb=%lld\tfree_bytes=%llu\tmax_bytes=%llu\n",
           storage_id, free_mb, max_mb,
           (unsigned long long)storage->FreeSpaceInBytes,
           (unsigned long long)storage->MaxCapacity);
    fflush(stdout);
  }

  int highest_filler = 0;
  int existing_fillers = 0;
  int update_files = 0;

  LIBMTP_file_t *fl = kf_mtp_list_root(device, storage_id);
  for (LIBMTP_file_t *f = fl; f != NULL; f = f->next) {
    if (f->filename == NULL) continue;
    int k = kf_parse_filler_number(f->filename);
    if (k >= 0) {
      existing_fillers++;
      if (k > highest_filler) highest_filler = k;
    } else if (kf_is_update_artifact(f->filename)) {
      update_files++;
    }
  }
  kf_mtp_free_list(fl);

  if (machine_output) {
    printf("EVENT:SCAN_RESULT\texisting_fillers=%d\tmax_filler_num=%d\tupdate_files=%d\n",
           existing_fillers, highest_filler, update_files);
    fflush(stdout);
  }
  if (update_files > 0) {
    fprintf(stderr, "Warning: %d leftover update*.bin/.partial file(s) found in Kindle root.\n",
            update_files);
  }

  long long remaining = free_mb - target_free_mb;
  long long copied_mb = 0;
  int chunks_written = 0;

  if (machine_output) {
    printf("EVENT:PLAN\ttarget_mb=%lld\tchunk_mb=%lld\tto_write_mb=%lld\n",
           target_free_mb, chunk_mb, kf_planned_write_mb(remaining, chunk_mb));
    fflush(stdout);
  }

  if (remaining <= KF_STOP_MARGIN_MB) {
    fprintf(stderr, "Nothing to do - storage is already full enough (%lld MB free, target ~%lld MB).\n",
            free_mb, target_free_mb);
    LIBMTP_Release_Device(device);
    if (machine_output) {
      printf("EVENT:DONE\tfinal_free_mb=%lld\ttarget_mb=%lld\tcopied_mb=0\tchunks_written=0\n",
             free_mb, target_free_mb);
      fflush(stdout);
    } else {
      printf("DONE\n");
    }
    return 0;
  }

  int n = highest_filler;
  char path[512], name[64];
  pid_t pid = getpid();

  while (!g_cancelled) {
    long long chunk = kf_next_chunk_mb(remaining, chunk_mb);
    if (chunk < 1) break;

    n++;
    snprintf(name, sizeof(name), "FILLER_%03d.dat", n);
    snprintf(path, sizeof(path), "/tmp/kindlefill_%ld_%s", (long)pid, name);

    uint64_t chunk_bytes = (uint64_t)chunk * KF_BYTES_PER_MIB;
    if (kf_make_holey_file(path, chunk_bytes) != 0) {
      emit_error(machine_output, 4, "Failed to create temporary sparse file in /tmp.");
      LIBMTP_Release_Device(device);
      return 4;
    }

    LIBMTP_file_t *gf = LIBMTP_new_file_t();
    if (gf == NULL) {
      unlink(path);
      emit_error(machine_output, 4, "Out of memory allocating LIBMTP_file_t.");
      LIBMTP_Release_Device(device);
      return 4;
    }
    gf->filesize = chunk_bytes;
    gf->filename = strdup(name);
    if (gf->filename == NULL) {
      LIBMTP_destroy_file_t(gf);
      unlink(path);
      emit_error(machine_output, 4, "Out of memory duplicating filename.");
      LIBMTP_Release_Device(device);
      return 4;
    }
    gf->filetype = LIBMTP_FILETYPE_UNKNOWN;
    gf->parent_id = 0;
    gf->storage_id = storage_id;

    fprintf(stderr, "[%d] %s (%lld MB) -> Kindle ... ", n, name, chunk);
    fflush(stderr);
    if (machine_output) {
      printf("EVENT:CHUNK_START\tindex=%d\tfilename=%s\tsize_mb=%lld\n", n, name, chunk);
      fflush(stdout);
    }

    progress_ctx_t pctx = { .chunk_index = n, .machine_output = machine_output, .last_pct = -1 };
    int ret = LIBMTP_Send_File_From_File(device, path, gf, progress_cb, &pctx);

    unlink(path);

    /* ret == 0 means the file arrived completely, even if Stop came during the last
     * block: it is counted below and the loop then stops. */
    if (ret != 0 && g_cancelled) {
      LIBMTP_Clear_Errorstack(device);
      /* Best effort: remove the partially sent object so no truncated filler stays behind. */
      if (gf->item_id != 0 && LIBMTP_Delete_Object(device, gf->item_id) != 0) {
        LIBMTP_Clear_Errorstack(device);
      }
      LIBMTP_destroy_file_t(gf);
      LIBMTP_Release_Device(device);
      fprintf(stderr, "\nTransfer cancelled by user. Temporary file removed.\n");
      if (machine_output) {
        printf("EVENT:CANCELLED\ttemp_cleaned=1\n");
        fflush(stdout);
      }
      return 130;
    }

    if (ret != 0) {
      fprintf(stderr, "\nTransfer failed for %s\n", name);
      LIBMTP_Dump_Errorstack(device);
      LIBMTP_Clear_Errorstack(device);
      LIBMTP_destroy_file_t(gf);
      LIBMTP_Release_Device(device);
      emit_error(machine_output, 5,
                 "Transfer failed. Unplug and replug the Kindle, then restart immediately - numbering continues automatically.");
      return 5;
    }

    unsigned int item_id = (unsigned int)gf->item_id;
    LIBMTP_destroy_file_t(gf);

    remaining -= chunk;
    copied_mb += chunk;
    chunks_written++;

    fprintf(stderr, "OK (ID %u), remaining: %lld MB\n", item_id, remaining);
    if (machine_output) {
      printf("EVENT:CHUNK_DONE\tindex=%d\tfilename=%s\titem_id=%u\tsize_mb=%lld\tremaining_mb=%lld\tcopied_mb=%lld\n",
             n, name, item_id, chunk, remaining, copied_mb);
      fflush(stdout);
    }
  }

  if (g_cancelled) {
    LIBMTP_Release_Device(device);
    if (machine_output) {
      printf("EVENT:CANCELLED\ttemp_cleaned=1\n");
      fflush(stdout);
    }
    fprintf(stderr, "Cancelled by user after %d complete file(s) (%lld MB).\n", chunks_written, copied_mb);
    return 130;
  }

  long long final_free_mb = free_mb - copied_mb;
  fprintf(stderr, "DONE. Estimated free space: %lld MB (target ~%lld MB, written: %lld MB in %d file(s)).\n",
          final_free_mb, target_free_mb, copied_mb, chunks_written);
  fprintf(stderr, "Unplug the Kindle and keep the FILLER files until the jailbreak is complete.\n");
  LIBMTP_Release_Device(device);

  if (machine_output) {
    printf("EVENT:DONE\tfinal_free_mb=%lld\ttarget_mb=%lld\tcopied_mb=%lld\tchunks_written=%d\n",
           final_free_mb, target_free_mb, copied_mb, chunks_written);
    fflush(stdout);
  } else {
    printf("DONE\n");
  }
  return 0;
}
