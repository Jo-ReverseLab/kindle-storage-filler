/* kindle_mtp.h - Shared libmtp helpers for the Kindle tools.
 *
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Jo-ReverseLab
 */
#ifndef KINDLE_MTP_H
#define KINDLE_MTP_H

#include <libmtp.h>
#include <stddef.h>
#include <stdint.h>

static inline void kf_mtp_free_list(LIBMTP_file_t *list)
{
  while (list != NULL) {
    LIBMTP_file_t *next = list->next;
    LIBMTP_destroy_file_t(list);
    list = next;
  }
}

/* Objects in the storage root report parent 0 (some devices use 0xffffffff). */
static inline int kf_mtp_is_root_entry(const LIBMTP_file_t *f)
{
  return (f != NULL && (f->parent_id == 0 || f->parent_id == LIBMTP_FILES_AND_FOLDERS_ROOT)) ? 1 : 0;
}

/* Lists only the objects directly in the storage root.
 *
 * In PTP/MTP, GetObjectHandles with parent 0 means "every object on the
 * storage", not "the root folder". The root is LIBMTP_FILES_AND_FOLDERS_ROOT
 * (0xffffffff). If a device returns nothing for that query, the whole storage
 * is listed instead. In both cases, only entries whose parent is the root are
 * kept, so a FILLER_* or update*.bin file in a subfolder (e.g. documents/) is
 * never counted or deleted.
 */
static inline LIBMTP_file_t *kf_mtp_list_root(LIBMTP_mtpdevice_t *device, uint32_t storage_id)
{
  LIBMTP_file_t *list = LIBMTP_Get_Files_And_Folders(device, storage_id, LIBMTP_FILES_AND_FOLDERS_ROOT);
  if (list == NULL) {
    LIBMTP_Clear_Errorstack(device);
    list = LIBMTP_Get_Files_And_Folders(device, storage_id, 0);
  }

  LIBMTP_file_t *head = NULL;
  LIBMTP_file_t *tail = NULL;
  while (list != NULL) {
    LIBMTP_file_t *next = list->next;
    list->next = NULL;
    if (kf_mtp_is_root_entry(list)) {
      if (tail == NULL) {
        head = list;
      } else {
        tail->next = list;
      }
      tail = list;
    } else {
      LIBMTP_destroy_file_t(list);
    }
    list = next;
  }
  return head;
}

#endif /* KINDLE_MTP_H */
