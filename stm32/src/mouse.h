// Standard USB boot mouse report: buttons, signed dx and signed dy.
// UART bytes must never contain keyboard prefix 4B or TF response D6.
static void mouse_send(uint8_t buttons, uint8_t x, uint8_t y){
 uint8_t msg[5]={ (uint8_t)(0xa0|(buttons&7)),(uint8_t)(0x90|(x>>4)),
                  (uint8_t)(0x90|(x&15)),(uint8_t)(0x90|(y>>4)),
                  (uint8_t)(0x90|(y&15)) };
 send_buf(msg,sizeof(msg));
}

// Keep motion proportional when a modern USB device polls much faster
// than the guest can service IRQ12. Never coalesce across button edges.
typedef struct {
 int16_t dx,dy;
 uint32_t last;
 uint8_t sent,buttons;
} mouse_accumulator;
static int16_t mouse_limit(int v,int max){
 return v>max ? max : v < -max ? -max : v;
}
static void mouse_add(mouse_accumulator *m,uint8_t b,int8_t x,int8_t y){
 m->buttons=b&7;
 m->dx=mouse_limit(m->dx+x,254);
 m->dy=mouse_limit(m->dy+y,254);
}
static int mouse_flush(mouse_accumulator *m,uint32_t now){
 if(now-m->last<40u || (!m->dx && !m->dy && m->buttons==m->sent)) return 0;
 int x=mouse_limit(m->dx,127),y=mouse_limit(m->dy,127);
 mouse_send(m->buttons,(uint8_t)x,(uint8_t)y);
 m->sent=m->buttons;
 m->dx-=x; m->dy-=y; m->last=now;
 return 1;
}
