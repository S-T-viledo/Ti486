#include "fat32_ro.h"
#include <string.h>
static uint32_t u32(const uint8_t *p){return (uint32_t)p[0]|(uint32_t)p[1]<<8|(uint32_t)p[2]<<16|(uint32_t)p[3]<<24;}
static uint32_t u16(const uint8_t *p){return p[0]|(uint32_t)p[1]<<8;}
static int valid(fat32_ro *f,uint32_t c){return c>=2&&c<f->clusters+2;}
static int read_sector(fat32_ro *f,uint32_t s){return s>=f->device_sectors?-1:f->sector(f->user,s,f->scratch);}
static uint32_t next(fat32_ro *f,uint32_t c){if(!valid(f,c)||read_sector(f,f->fat+c/128))return 0;return u32(f->scratch+4*(c%128))&0x0fffffff;}
int fat32_mount(fat32_ro *f,void *user,int (*read)(void *,uint32_t,uint8_t *),uint32_t sectors){
 uint32_t start=0,part=sectors,reserved,nfat,fatsz,total,over,flags;uint8_t *b;
 memset(f,0,sizeof(*f));f->user=user;f->sector=read;f->device_sectors=sectors;
 if(read_sector(f,0))return -1;b=f->scratch;
 if(b[510]!=0x55||b[511]!=0xaa)return -2;
 if(u16(b+11)!=512){ // MBR: accept only FAT32 partition types in entry 1
  if(b[450]!=0x0b&&b[450]!=0x0c)return -3;
  start=u32(b+454);part=u32(b+458);
  if(!start||start>=sectors||part>sectors-start||read_sector(f,start))return -4;
 }
 b=f->scratch;f->spc=b[13];reserved=u16(b+14);nfat=b[16];fatsz=u32(b+36);total=u32(b+32);flags=u16(b+40);
 if(b[510]!=0x55||b[511]!=0xaa||u16(b+11)!=512||!f->spc||(f->spc&(f->spc-1))||f->spc>128||!reserved||!nfat||nfat>2||!fatsz||u16(b+17)||u16(b+19)||u16(b+22)||u16(b+42)||!total||total>part)return -5;
 if(fatsz>(total-reserved)/nfat||reserved>=total)return -6;
 over=reserved+nfat*fatsz;if(over>=total)return -7;
 f->clusters=(total-over)/f->spc;
 if(f->clusters<65525||f->clusters>0x0fffffed||((uint64_t)fatsz*128)<f->clusters+2)return -8;
 f->volume=start;f->fat=start+reserved;f->data=start+over;f->root=u32(b+44)&0x0fffffff;
 if(flags&0x80){if((flags&15)>=nfat)return -9;f->fat+=(flags&15)*fatsz;}
 return valid(f,f->root)?0:-10;
}
int fat32_open(fat32_ro *f,const char name[11]){
 uint32_t c=f->root,walk,s,i;uint8_t *e;
 for(walk=0;walk<f->clusters&&valid(f,c);walk++){
  for(s=0;s<f->spc;s++){
   if(read_sector(f,f->data+(c-2)*f->spc+s))return -1;
   for(i=0;i<512;i+=32){e=f->scratch+i;if(e[0]==0)return -2;if(e[0]==0xe5||(e[11]&0x18)||e[11]==0x0f)continue;
    if(!memcmp(e,name,11)){f->attributes=e[11];f->first=(u16(e+20)<<16)|u16(e+26);f->size=u32(e+28);f->cached_cluster=f->first;f->cached_index=0;
     return valid(f,f->first)&&f->size&&(uint64_t)f->size<=(uint64_t)f->clusters*f->spc*512?0:-3;}
   }
  }
  c=next(f,c);if(c>=0x0ffffff8)return -2;
 }
 return -4;
}
int fat32_read(fat32_ro *f,uint32_t off,void *dst,uint32_t count){
 uint8_t *out=dst;uint32_t bytes=f->spc*512,idx,within,n,sector;
 if(!f->size||off>f->size||count>f->size-off)return -1;
 while(count){
  idx=off/bytes;if(idx>=f->clusters)return -2;
  if(idx<f->cached_index){f->cached_cluster=f->first;f->cached_index=0;}
  while(f->cached_index<idx){f->cached_cluster=next(f,f->cached_cluster);f->cached_index++;if(!valid(f,f->cached_cluster))return -3;}
  within=off%bytes;sector=f->data+(f->cached_cluster-2)*f->spc+within/512;
  if(read_sector(f,sector))return -4;n=512-(within%512);if(n>count)n=count;
  memcpy(out,f->scratch+(within%512),n);off+=n;out+=n;count-=n;
 }
 return 0;
}

int fat32_build_map(fat32_ro *f,uint32_t *lbas,uint32_t max){
  uint32_t c=f->first,n=0;
  if(!valid(f,c)) return 0;
  while(n<max){
    lbas[n++]=f->data+(c-2)*f->spc;
    if((uint64_t)n*f->spc*512u >= (uint64_t)f->size) break;
    c=next(f,c);
    if(!valid(f,c)||c>=0x0ffffff8) break;
  }
  return (int)n;
}
