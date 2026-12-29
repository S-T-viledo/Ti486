#ifndef EL_FAT32_H
#define EL_FAT32_H
#include <stdint.h>
/* Read-only FAT32, 512-byte sectors, MBR partition 1 or superfloppy, 8.3 root names.
 * No SD writes, exFAT, GPT, LFN lookup, directories or executable loading. */
typedef struct {
 void *user;int (*sector)(void *,uint32_t,uint8_t *);
 uint32_t device_sectors,volume,fat,data,clusters,root,spc;
 uint32_t first,size,cached_cluster,cached_index;
 uint8_t scratch[512];
 uint8_t attributes;
} fat32_ro;
int fat32_mount(fat32_ro *,void *,int (*)(void *,uint32_t,uint8_t *),uint32_t);
int fat32_open(fat32_ro *,const char name[11]);
int fat32_read(fat32_ro *,uint32_t offset,void *,uint32_t count);
int fat32_build_map(fat32_ro *,uint32_t *lbas,uint32_t max);
#endif

