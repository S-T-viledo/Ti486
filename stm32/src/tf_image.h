// A fixed-size raw image. Never allocate, grow, or write FAT/directory entries.
// Build the entire cluster chain before allowing any write. Fail closed on
// fragmentation overflow, reserved clusters, short chains or non-EOC tails.
#include "fat32_ro.h"
typedef struct { uint32_t index, base; } extent;
#define MAX_RUNS 2048
static extent runs[MAX_RUNS];
static uint32_t nruns, sectors;
static int map_image(fat32_ro *f){
 uint32_t prev=0, cached=~0u, n=0, c=f->first;
 sectors=nruns=0;
 if(!f->size || (f->size&511) || (f->attributes&1)) return -1;
 uint32_t count=f->size/512;
 for(uint32_t i=0;i<count;i+=f->spc){
  if(c<2 || c>=f->clusters+2 || c==f->root) return -2;
  uint32_t base=f->data+(c-2)*f->spc;
  if(!i || base!=prev+f->spc){
   if(n==MAX_RUNS) return -3;
   runs[n++]=(extent){i,base};
  }
  prev=base;
  uint32_t table=f->fat+c/128;
  if(cached!=table){
   if(f->sector(f->user,table,f->scratch)) return -4;
   cached=table;
  }
  c=rd32(f->scratch+4*(c%128))&0x0fffffff;
 }
 if(c<0xffffff8u) return -5;
 nruns=n; sectors=count;
 return 0;
}
static int translate(uint32_t lba,uint32_t *physical){
 if(lba>=sectors || !nruns) return -1;
 uint32_t lo=0,hi=nruns;
 while(hi-lo>1){
  uint32_t mid=(hi+lo)/2;
  if(lba>=runs[mid].index) lo=mid; else hi=mid;
 }
 *physical=runs[lo].base+(lba-runs[lo].index);
 return 0;
}

// D5 op tag lba24 [payload] crc16. D6 tag status [payload] crc16.
// CRC-16/CCITT starts at FFFF and continues across the two frames,
// excluding sync and CRC bytes. Only one command is outstanding.
static uint32_t at,need,last_ms;
static uint8_t req[519],reply[517];
static volatile struct {
 uint32_t blocks,reads,writes,errors,last_lba,crc_errors,stage;
 uint32_t retries,failed_lba,failed_op,failed_reason,hal_error,write_locked;
 uint32_t unchanged;
 uint32_t overruns,line_errors,ring_full,partial;
} tf_stats;
static void disk_byte(uint8_t b,uint32_t ms){
 if(at && ms-last_ms>100){tf_stats.partial++; at=0;}
 last_ms=ms;
 if(!at){
  if(b==0xd5){at=1;need=0;}
  return;
 }
 if(at==1){
  if(b!=0x46 && b!=0x52 && b!=0x57){at=(b==0xd5);return;}
  need=b==0x57?519:7;
 }
 req[at-1]=b;
 if(at++!=need) return;
 at=0;
 uint16_t crc=crc16_buf(req,need-2);
 if(req[need-2]!=(uint8_t)crc || req[need-1]!=(crc>>8)){
  tf_stats.crc_errors++; return;
 }
 uint32_t phys,lba=rd32(req+2)&0xffffff;
 tf_stats.last_lba=lba;
 int wr=req[0]==0x57;
 // Retry only the same mapped sector and the same payload. Never
 // reinitialize the card or rebuild the FAT map while serving a request.
 int ok=0;
 if(translate(lba,&phys)==0 && !(wr && tf_stats.write_locked)){
  for(unsigned attempt=0;attempt<2;attempt++){
   int rc=transfer_block(phys,req+5,reply+3,wr);
   if(wr && rc==1){tf_stats.unchanged++;ok=1;break;}
   if(!rc){ok=1;break;}
   tf_stats.failed_lba=lba; tf_stats.failed_op=req[0];
   tf_stats.failed_reason=(uint32_t)-rc;
   tf_stats.hal_error=TF_HAL_ERROR();
   if(rc==-1) break;
   if(attempt){
    if(wr) tf_stats.write_locked=1;
    break;
   }
   tf_stats.retries++;
  }
 }
 if(!ok) tf_stats.errors++;
 else if(wr) tf_stats.writes++;
 else tf_stats.reads++;
 reply[0]=0xd6; reply[1]=req[1]; reply[2]=!ok;
 // NAK ends at status. The FPGA enters FAIL immediately on any nonzero
 // status. No trailing CRC bytes may leak into the keyboard receiver.
 if(!ok){
  if(req[0]==0x46) send_fmc(reply,3); else send_buf(reply,3);
  return;
 }
 unsigned n=wr?3:515;
 crc=crc16_update(crc,reply+1,n-1);
 reply[n]=(uint8_t)crc; reply[n+1]=crc>>8;
 if(req[0]==0x46) send_fmc(reply,n+2); else send_buf(reply,n+2);
}
