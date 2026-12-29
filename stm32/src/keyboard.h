// USB HID boot reports -> PS/2 Set 2. Include after send_buf.
static uint8_t kprev[6], held_mods;
static uint8_t hid_to_set2(uint8_t u, uint8_t *ext){
 *ext=0;
 static const uint8_t L[26]={0x1C,0x32,0x21,0x23,0x24,0x2B,0x34,0x33,0x43,0x3B,0x42,0x4B,0x3A,0x31,0x44,0x4D,0x15,0x2D,0x1B,0x2C,0x3C,0x2A,0x1D,0x22,0x35,0x1A};
 static const uint8_t D[9]={0x16,0x1E,0x26,0x25,0x2E,0x36,0x3D,0x3E,0x46};
 if(u>=0x04&&u<=0x1D) return L[u-0x04];
 if(u>=0x1E&&u<=0x26) return D[u-0x1E];
 if(u==0x27) return 0x45; if(u==0x28) return 0x5A; if(u==0x29) return 0x76; if(u==0x2A) return 0x66;
 if(u==0x2B) return 0x0D; if(u==0x2C) return 0x29; if(u==0x2D) return 0x4E; if(u==0x2E) return 0x55;
 if(u==0x2F) return 0x54; if(u==0x30) return 0x5B; if(u==0x31) return 0x5D; if(u==0x33) return 0x4C;
 if(u==0x34) return 0x52; if(u==0x36) return 0x41; if(u==0x37) return 0x49; if(u==0x38) return 0x4A;
 if(u==0x35) return 0x0e; // grave
 if(u==0x39) return 0x58; // Caps Lock
 if(u>=0x3a && u<=0x45){
  static const uint8_t fn[]={5,6,4,0x0c,3,0x0b,0x83,0x0a,1,9,0x78,7};
  return fn[u-0x3a];
 }
 if(u>=0x49 && u<=0x4e){
  static const uint8_t nav[]={0x70,0x6c,0x7d,0x71,0x69,0x7a};
  *ext=1; return nav[u-0x49];
 }
 if(u==0x52){*ext=1;return 0x75;} if(u==0x51){*ext=1;return 0x72;} if(u==0x50){*ext=1;return 0x6B;} if(u==0x4F){*ext=1;return 0x74;}
 return 0;
}
static void kbd_send(uint8_t code,uint8_t ext,int make){
 uint8_t h=0x4B;
 if(ext){ send_buf(&h,1); { uint8_t e=0xE0; send_buf(&e,1);} }
 if(!make){ send_buf(&h,1); { uint8_t f=0xF0; send_buf(&f,1);} }
 send_buf(&h,1); send_buf(&code,1);
}

static void send_key(uint8_t usage, int down){
 uint8_t ext;
 uint8_t scan=hid_to_set2(usage,&ext);
 if(scan) kbd_send(scan,ext,down);
}
static int contains_key(const uint8_t *keys,uint8_t key){
 for(int i=0;i<6;i++) if(keys[i]==key) return 1;
 return 0;
}
static void update_keys(const uint8_t *keys,uint8_t mods){
 // Release old keys before changing modifiers. Send Shift make before
 // the associated key even when both arrive in the same HID report.
 static const uint8_t m[8]={0x14,0x12,0x11,0x1f,0x14,0x59,0x11,0x27};
 for(int i=0;i<6;i++) if(keys[i] && keys[i]<=3) return; // rollover
 for(int i=0;i<6;i++) if(kprev[i] && !contains_key(keys,kprev[i])) send_key(kprev[i],0);
 for(int i=0;i<8;i++) if((held_mods^mods)&(1u<<i))
  kbd_send(m[i],(0xd8u>>i)&1u,(mods>>i)&1u);
 for(int i=0;i<6;i++) if(keys[i] && !contains_key(kprev,keys[i])) send_key(keys[i],1);
 memcpy(kprev,keys,6);
 held_mods=mods;
}
