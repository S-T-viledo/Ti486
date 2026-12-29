static uint16_t crc16_update(uint16_t c,const void*v,uint32_t n){const uint8_t*p=(const uint8_t *)v;while(n--){c^=(uint16_t)*p++<<8;for(int i=0;i<8;i++)c=(uint16_t)((c<<1)^((c&0x8000)?0x1021:0));}return c;}
static uint16_t crc16_buf(const void*v,uint32_t n){return crc16_update(0xffff,v,n);}
static uint32_t rd32(const uint8_t*p){return (uint32_t)p[0]|((uint32_t)p[1]<<8)|((uint32_t)p[2]<<16)|((uint32_t)p[3]<<24);}
