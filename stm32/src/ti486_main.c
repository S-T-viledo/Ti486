// Ti486 host. RW486.IMG selects verified, in-place TF sector access.
// Otherwise preload the original DISK486.IMG into DDR (read-only).
#include "stm32f4xx_hal.h"
#include "fat32_ro.h"
#include "stm32f4xx_hal_hcd.h"
#include "usb_host.h"
#include "usbh_hid.h"
#include <string.h>
#include <stddef.h>
#include <stdint.h>

#define IMG_BASE 0x0C000000u

static UART_HandleTypeDef uart;         // USART3 -> FPGA load link (500 kbaud)
static UART_HandleTypeDef debug_uart;   // USART2 -> debug console (115200)
UART_HandleTypeDef huart2;
static SD_HandleTypeDef   sd;
static SRAM_HandleTypeDef ram;
static fat32_ro fs_bios; static int fs_bios_ok = 0;   // BIOS.BIN
static fat32_ro g_img;   static int g_img_ok  = 0;     // DISK486.IMG
static uint32_t g_img_size = 0;
_Alignas(4) static uint8_t g_buf[4096];


static void dbg_str(const char *s){ HAL_UART_Transmit(&debug_uart,(const uint8_t*)s,(uint16_t)strlen(s),100); }
static void dh(const char*t,uint32_t v){ char s[24]; int n=0; while(*t) s[n++]=*t++; for(int k=28;k>=0;k-=4) s[n++]="0123456789ABCDEF"[(v>>k)&0xF]; s[n++]='\r'; s[n++]='\n'; HAL_UART_Transmit(&debug_uart,(uint8_t*)s,n,60); }
static void halt(int code){ HAL_GPIO_WritePin(GPIOC,GPIO_PIN_1,GPIO_PIN_RESET); HAL_GPIO_WritePin(GPIOG,GPIO_PIN_2,GPIO_PIN_RESET); dh("FAULT=",(uint32_t)(-code)); for(;;)__WFI(); }
void Error_Handler(void){ halt(-1); }

static void gpio(GPIO_TypeDef *port,uint32_t pins,uint32_t mode,uint32_t pull,uint32_t af){GPIO_InitTypeDef g={0};g.Pin=pins;g.Mode=mode;g.Pull=pull;g.Speed=GPIO_SPEED_FREQ_VERY_HIGH;g.Alternate=af;HAL_GPIO_Init(port,&g);}

static void clock_init(void){
 RCC_OscInitTypeDef o={0};RCC_ClkInitTypeDef c={0};
 __HAL_RCC_PWR_CLK_ENABLE();__HAL_PWR_VOLTAGESCALING_CONFIG(PWR_REGULATOR_VOLTAGE_SCALE1);
 o.OscillatorType=RCC_OSCILLATORTYPE_HSE;o.HSEState=RCC_HSE_ON;o.PLL.PLLState=RCC_PLL_ON;o.PLL.PLLSource=RCC_PLLSOURCE_HSE;
 o.PLL.PLLM=8;o.PLL.PLLN=336;o.PLL.PLLP=RCC_PLLP_DIV2;o.PLL.PLLQ=7;
 if(HAL_RCC_OscConfig(&o)!=HAL_OK)halt(-201);
 c.ClockType=RCC_CLOCKTYPE_SYSCLK|RCC_CLOCKTYPE_HCLK|RCC_CLOCKTYPE_PCLK1|RCC_CLOCKTYPE_PCLK2;
 c.SYSCLKSource=RCC_SYSCLKSOURCE_PLLCLK;c.AHBCLKDivider=RCC_SYSCLK_DIV1;c.APB1CLKDivider=RCC_HCLK_DIV4;c.APB2CLKDivider=RCC_HCLK_DIV2;
 if(HAL_RCC_ClockConfig(&c,FLASH_LATENCY_5)!=HAL_OK)halt(-202);
}

static void board_init(void){
 FMC_NORSRAM_TimingTypeDef t={0};
 __HAL_RCC_GPIOA_CLK_ENABLE();__HAL_RCC_GPIOB_CLK_ENABLE();__HAL_RCC_GPIOC_CLK_ENABLE();__HAL_RCC_GPIOD_CLK_ENABLE();__HAL_RCC_GPIOE_CLK_ENABLE();__HAL_RCC_GPIOF_CLK_ENABLE();__HAL_RCC_GPIOG_CLK_ENABLE();
 HAL_GPIO_WritePin(GPIOC,GPIO_PIN_1,GPIO_PIN_RESET);HAL_GPIO_WritePin(GPIOG,GPIO_PIN_2,GPIO_PIN_RESET);
 gpio(GPIOC,GPIO_PIN_1,GPIO_MODE_OUTPUT_PP,GPIO_NOPULL,0);gpio(GPIOG,GPIO_PIN_2,GPIO_MODE_OUTPUT_PP,GPIO_NOPULL,0);
 gpio(GPIOC,GPIO_PIN_13,GPIO_MODE_INPUT,GPIO_PULLUP,0);gpio(GPIOG,GPIO_PIN_0,GPIO_MODE_INPUT,GPIO_PULLUP,0);
 // FMC bank1 8-bit SRAM as the nibble link to the FPGA loader.
 // ADDSET=6 also preserves a >30 ns high interval for the 100 MHz synchronizer.
 __HAL_RCC_FMC_CLK_ENABLE();
 gpio(GPIOD,GPIO_PIN_0|GPIO_PIN_1|GPIO_PIN_5|GPIO_PIN_14|GPIO_PIN_15,GPIO_MODE_AF_PP,GPIO_NOPULL,GPIO_AF12_FMC);
 gpio(GPIOE,GPIO_PIN_7|GPIO_PIN_8|GPIO_PIN_9|GPIO_PIN_10,GPIO_MODE_AF_PP,GPIO_NOPULL,GPIO_AF12_FMC);
 ram.Instance=FMC_NORSRAM_DEVICE;ram.Extended=FMC_NORSRAM_EXTENDED_DEVICE;
 ram.Init.NSBank=FMC_NORSRAM_BANK1;ram.Init.DataAddressMux=FMC_DATA_ADDRESS_MUX_DISABLE;ram.Init.MemoryType=FMC_MEMORY_TYPE_SRAM;
 ram.Init.MemoryDataWidth=FMC_NORSRAM_MEM_BUS_WIDTH_8;ram.Init.BurstAccessMode=FMC_BURST_ACCESS_MODE_DISABLE;ram.Init.WaitSignalPolarity=FMC_WAIT_SIGNAL_POLARITY_LOW;
 ram.Init.WrapMode=FMC_WRAP_MODE_DISABLE;ram.Init.WaitSignalActive=FMC_WAIT_TIMING_BEFORE_WS;ram.Init.WriteOperation=FMC_WRITE_OPERATION_ENABLE;
 ram.Init.WaitSignal=FMC_WAIT_SIGNAL_DISABLE;ram.Init.ExtendedMode=FMC_EXTENDED_MODE_ENABLE;ram.Init.AsynchronousWait=FMC_ASYNCHRONOUS_WAIT_DISABLE;
 ram.Init.WriteBurst=FMC_WRITE_BURST_DISABLE;ram.Init.ContinuousClock=FMC_CONTINUOUS_CLOCK_SYNC_ONLY;
 t.AddressSetupTime=6;t.AddressHoldTime=1;t.DataSetupTime=44;t.BusTurnAroundDuration=0;t.CLKDivision=2;t.DataLatency=2;t.AccessMode=FMC_ACCESS_MODE_A;
 if(HAL_SRAM_Init(&ram,&t,&t)!=HAL_OK)halt(-203);
 __HAL_RCC_USART3_CLK_ENABLE();gpio(GPIOD,GPIO_PIN_8|GPIO_PIN_9,GPIO_MODE_AF_PP,GPIO_PULLUP,GPIO_AF7_USART3);
 uart.Instance=USART3;uart.Init.BaudRate=500000;uart.Init.WordLength=UART_WORDLENGTH_8B;uart.Init.StopBits=UART_STOPBITS_1;uart.Init.Parity=UART_PARITY_NONE;
 uart.Init.Mode=UART_MODE_TX_RX;uart.Init.HwFlowCtl=UART_HWCONTROL_NONE;uart.Init.OverSampling=UART_OVERSAMPLING_16;
 if(HAL_UART_Init(&uart)!=HAL_OK)halt(-204);
 __HAL_RCC_USART2_CLK_ENABLE();gpio(GPIOA,GPIO_PIN_2|GPIO_PIN_3,GPIO_MODE_AF_PP,GPIO_PULLUP,GPIO_AF7_USART2);
 debug_uart.Instance=USART2;debug_uart.Init=uart.Init;debug_uart.Init.BaudRate=115200;
 if(HAL_UART_Init(&debug_uart)!=HAL_OK)halt(-208);
 __HAL_RCC_SDIO_CLK_ENABLE();gpio(GPIOC,GPIO_PIN_8|GPIO_PIN_9|GPIO_PIN_10|GPIO_PIN_11,GPIO_MODE_AF_PP,GPIO_PULLUP,GPIO_AF12_SDIO);
 gpio(GPIOC,GPIO_PIN_12,GPIO_MODE_AF_PP,GPIO_NOPULL,GPIO_AF12_SDIO);gpio(GPIOD,GPIO_PIN_2,GPIO_MODE_AF_PP,GPIO_PULLUP,GPIO_AF12_SDIO);
 sd.Instance=SDIO;sd.Init.ClockEdge=SDIO_CLOCK_EDGE_RISING;sd.Init.ClockBypass=SDIO_CLOCK_BYPASS_DISABLE;sd.Init.ClockPowerSave=SDIO_CLOCK_POWER_SAVE_DISABLE;
 sd.Init.BusWide=SDIO_BUS_WIDE_1B;sd.Init.HardwareFlowControl=SDIO_HARDWARE_FLOW_CONTROL_DISABLE;sd.Init.ClockDiv=6; // 6 MHz: more FIFO margin while USB IRQs run
 if(HAL_SD_Init(&sd)!=HAL_OK||HAL_SD_ConfigWideBusOperation(&sd,SDIO_BUS_WIDE_1B)!=HAL_OK)halt(-205);
 HAL_GPIO_WritePin(GPIOG,GPIO_PIN_2,GPIO_PIN_SET);
}
static int sector(void *u,uint32_t lba,uint8_t *p){(void)u;return HAL_SD_ReadBlocks(&sd,p,lba,1,1000)==HAL_OK?0:-1;}
static void sd_recover(void){ HAL_SD_Abort(&sd); HAL_SD_DeInit(&sd); HAL_SD_Init(&sd); HAL_SD_ConfigWideBusOperation(&sd,SDIO_BUS_WIDE_1B); }

// ---------------- USART3 RX ring (loader frames + runtime disk requests) ----------
static volatile uint8_t  rx_ring[1024]; static volatile uint16_t rx_head=0, rx_tail=0;
void SysTick_Handler(void){ HAL_IncTick(); }
static void send_buf(const uint8_t *p, uint32_t n){ while(n){ uint16_t c=(n>1024)?1024:(uint16_t)n; HAL_UART_Transmit(&uart,(uint8_t*)p,c,2000); p+=c; n-=c; } }

// ---------------- extension_loader (asset_loader) client ----------------------
static uint32_t crc32_acc(uint32_t c,const void*v,uint32_t n){const uint8_t*p=v;while(n--){c^=*p++;for(int i=0;i<8;i++)c=(c>>1)^((c&1)?0xedb88320u:0);}return c;}
#include "frame_crc.h"
static void wr32(uint8_t*p,uint32_t v){p[0]=(uint8_t)v;p[1]=(uint8_t)(v>>8);p[2]=(uint8_t)(v>>16);p[3]=(uint8_t)(v>>24);}

static int card_ready(uint32_t timeout){
 uint32_t start=HAL_GetTick();
 while(HAL_SD_GetCardState(&sd)!=HAL_SD_CARD_TRANSFER)
  if(HAL_GetTick()-start>timeout) return 0;
 return 1;
}
#define TF_HAL_ERROR() sd.ErrorCode
// Single writer, synchronous. Use the command-first order of the F4
// interrupt/DMA paths instead of starting the TX engine before CMD24.
// Keep SysTick and UART live. Pause USB only for the FIFO burst (~0.7 ms
// at 6 MHz), never for the card's internal programming time.
static int write_sector(uint32_t phys,const uint8_t *src){
 if(sd.State!=HAL_SD_STATE_READY || phys>=sd.SdCard.LogBlockNbr) return -1;
 uint32_t addr=phys;
 if(sd.SdCard.CardType!=CARD_SDHC_SDXC){
  if(phys>UINT32_MAX/512u) return -1;
  addr=phys*512u;
 }
 SDIO->DCTRL=0;
 SDIO->ICR=SDIO_STATIC_FLAGS;
 SDIO->DTIMER=1500000u;
 SDIO->DLEN=512;
 sd.ErrorCode=SDMMC_CmdWriteSingleBlock(SDIO,addr);
 if(sd.ErrorCode!=HAL_SD_ERROR_NONE) return -2;
 const uint32_t fs=NVIC_GetEnableIRQ(OTG_FS_IRQn),hs=NVIC_GetEnableIRQ(OTG_HS_IRQn);
 NVIC_DisableIRQ(OTG_FS_IRQn);
 NVIC_DisableIRQ(OTG_HS_IRQn);
 uint32_t start=HAL_GetTick(),sent=0,status;
 SDIO->DCTRL=SDIO_DATABLOCK_SIZE_512B | SDIO_DPSM_ENABLE;
 for(;;){
  status=SDIO->STA;
  if(status & (SDIO_FLAG_DTIMEOUT|SDIO_FLAG_DCRCFAIL|SDIO_FLAG_TXUNDERR|SDIO_FLAG_DATAEND)) break;
  if(HAL_GetTick()-start>=10u){sd.ErrorCode=HAL_SD_ERROR_DATA_TIMEOUT; break;}
  if((status & SDIO_FLAG_TXFIFOHE) && sent<512){
   for(unsigned i=0;i<8;i++,sent+=4) SDIO->FIFO=rd32(src+sent);
  }
 }
 SDIO->DCTRL=0;
 SDIO->ICR=SDIO_STATIC_FLAGS;
 if(fs) NVIC_EnableIRQ(OTG_FS_IRQn);
 if(hs) NVIC_EnableIRQ(OTG_HS_IRQn);
 if(status & SDIO_FLAG_DTIMEOUT) sd.ErrorCode|=HAL_SD_ERROR_DATA_TIMEOUT;
 if(status & SDIO_FLAG_DCRCFAIL) sd.ErrorCode|=HAL_SD_ERROR_DATA_CRC_FAIL;
 if((status & SDIO_FLAG_TXUNDERR) || sent!=512) sd.ErrorCode|=HAL_SD_ERROR_TX_UNDERRUN;
 return sd.ErrorCode==HAL_SD_ERROR_NONE ? 0 : -2;
}
static int transfer_block(uint32_t phys, const uint8_t *in, uint8_t *out, int writing){
 if(phys<g_img.data || phys>=g_img.device_sectors) return -1;
 // Two attempts must fit the FPGA's two-second watchdog.
 if(!card_ready(100)) return -6;
 if(writing){
  // Windows frequently submits unmodified registry/cache sectors.
  if(HAL_SD_ReadBlocks(&sd,g_buf,phys,1,150)!=HAL_OK) return -4;
  if(!memcmp(in,g_buf,512)) return 1;
  if(!card_ready(100)) return -6;
  // Start CMD24 with an empty host FIFO. The card stays selected and
  // powered. Reset only the idle SDIO peripheral, preserving its clocks.
  uint32_t clock=SDIO->CLKCR;
  __HAL_RCC_SDIO_FORCE_RESET();
  __DSB();
  __HAL_RCC_SDIO_RELEASE_RESET();
  SDIO->POWER=3;
  SDIO->CLKCR=clock;
  if(!card_ready(100)) return -6;
  int rc=write_sector(phys,in);
  if(rc) return rc;
  if(!card_ready(250)) return -3;
 }
 if(HAL_SD_ReadBlocks(&sd,g_buf,phys,1,150)!=HAL_OK) return -4;
 if(writing) return memcmp(in,g_buf,512) ? -5 : 0;
 memcpy(out,g_buf,512);
 return 0;
}
static void nibble(uint8_t n);
static void send_fmc(const uint8_t *p,unsigned n){
 while(n--){
  uint8_t b=*p++;
  nibble(b&15u); nibble(b>>4);
 }
}
#include "tf_image.h"

void USART3_IRQHandler(void){
 uint32_t sr=USART3->SR;
 if(sr&(USART_SR_RXNE|USART_SR_ORE|USART_SR_FE|USART_SR_NE)){
  uint8_t b=(uint8_t)USART3->DR;
  unsigned next=(rx_head+1)&1023u;
  if(sr&USART_SR_ORE) tf_stats.overruns++;
  if(sr&(USART_SR_FE|USART_SR_NE)) tf_stats.line_errors++;
  if(sr&USART_SR_RXNE){
   if(next==rx_tail) tf_stats.ring_full++;
   else { rx_ring[rx_head]=b; rx_head=next; }
  }
 }
}

static uint8_t  fr[20]; static unsigned fr_at=0, fr_need=0;
static int l_ack=0, l_done=0, l_err=0; static uint32_t l_done_crc=0; static uint8_t lseq=0;
static void l_reset_rx(void){ l_ack=0; l_done=0; l_err=0; fr_at=0; }
static void l_receive(uint8_t b){
 if(fr_at==0){ if(b==0xa5) fr[fr_at++]=b; return; }
 if(fr_at==1){ if(b==0x5a) fr[fr_at++]=b; else fr_at=(b==0xa5)?1:0; return; }
 fr[fr_at++]=b;
 if(fr_at==6){ unsigned n=fr[4]|((unsigned)fr[5]<<8); if(n>4){fr_at=0;return;} fr_need=n+8; }
 if(fr_at<6 || fr_at!=fr_need) return;
 unsigned n=fr[4]; uint16_t c=crc16_buf(fr+2,n+4); fr_at=0;
 if(fr[6+n]!=(uint8_t)c || fr[7+n]!=(uint8_t)(c>>8)) return;
 if(fr[2]==0x81 && n==0) l_ack=1;
 else if(fr[2]==0x82 && n==4){ l_done=1; l_done_crc=rd32(fr+6); }
 else if(fr[2]==0xff) l_err=(n==1)?(int)fr[6]:100;
}
static void l_service(void){ while(((rx_head-rx_tail)&1023u)!=0u){ uint8_t b=rx_ring[rx_tail]; rx_tail=(rx_tail+1)&1023u; l_receive(b); } }

static void nibble(uint8_t n){ *(volatile uint8_t*)0x60000000u = n; __DSB(); }
static int  is_ready(void){ return HAL_GPIO_ReadPin(GPIOC,GPIO_PIN_13)==GPIO_PIN_RESET; }
static void reset_link(int asserted){ __DSB(); HAL_GPIO_WritePin(GPIOC,GPIO_PIN_1, asserted?GPIO_PIN_RESET:GPIO_PIN_SET); }
static int send_control(uint8_t type,const uint8_t*p,unsigned n){
 uint8_t f[24]; f[0]=0xa5;f[1]=0x5a;f[2]=type;f[3]=lseq;f[4]=(uint8_t)n;f[5]=0;
 if(n) memcpy(f+6,p,n);
 uint16_t c=crc16_buf(f+2,n+4); f[6+n]=(uint8_t)c; f[7+n]=(uint8_t)(c>>8);
 return HAL_UART_Transmit(&uart,f,(uint16_t)(n+8),200)==HAL_OK?0:-1;
}

typedef int (*chunk_rd)(uint32_t off, void*p, uint32_t n);
static int read_chunk_img(uint32_t off, void*p, uint32_t n){ for(int t=0;t<4;t++){ if(fat32_read(&g_img,off,p,n)==0) return 0; sd_recover(); } return -1; }
static int configure_tf(void){
 uint8_t p[12];
 wr32(p,sectors); wr32(p+4,(sectors+1007u)/1008u); wr32(p+8,0x54465257);
 for(int i=0;i<100;i++){
  reset_link(1); HAL_Delay(2); reset_link(0); HAL_Delay(5);
  l_reset_rx(); lseq++;
  if(send_control(0x10,p,12)) continue;
  uint32_t start=HAL_GetTick();
  while(!l_ack && HAL_GetTick()-start<1000) l_service();
  if(l_ack) return 0;
 }
 return -1;
}

// Stream one asset (addr, size) into DDR via the FMC nibble loader. Blocking.
static int stream_asset(uint32_t addr, uint32_t size, chunk_rd rd){
 uint32_t c=~0u, off=0;
 while(off<size){ uint32_t n=size-off; if(n>4096u)n=4096u; if(rd(off,g_buf,n)) return -2; c=crc32_acc(c,g_buf,n); off+=n; }
 uint32_t want=~c;
 dh("ASZ",size); dh("ACRC",want);
 int started=0;
 for(int att=0; att<40 && !started; att++){
  reset_link(1); HAL_Delay(2); reset_link(0); l_reset_rx(); lseq++;
  HAL_Delay(2);
  uint8_t p[12]; wr32(p,addr); wr32(p+4,size); wr32(p+8,want);
  if(send_control(1,p,12)){ HAL_Delay(50); continue; }
  uint32_t t0=HAL_GetTick();
  while(!l_ack && !l_err && (HAL_GetTick()-t0)<2000u) l_service();
  if(l_ack) started=1;
  else if(l_err){ dh("LERR",(uint32_t)l_err); l_err=0; HAL_Delay(50); }
  else { dbg_str("TI486: START timeout, retry\r\n"); HAL_Delay(200); }
 }
 if(!started) return -3;
 off=0; uint32_t tstart=HAL_GetTick();
 while(off<size){
  uint32_t n=size-off; if(n>4096u)n=4096u;
  if(rd(off,g_buf,n)) return -4;
  for(uint32_t i=0;i<n;i++){
   while(!is_ready()){ l_service(); if(l_err){ dh("SERR",(uint32_t)l_err); return -5; } }
   nibble((uint8_t)(g_buf[i]&0x0Fu));                 // asset_loader wants LOW nibble first
   while(!is_ready()){ l_service(); if(l_err){ dh("SERR",(uint32_t)l_err); return -5; } }
   nibble((uint8_t)(g_buf[i]>>4));                    // then HIGH nibble
  }
  off+=n;
 }
 l_done=0; send_control(2,0,0);
 uint32_t t0=HAL_GetTick();
 while(!l_done && !l_err && (HAL_GetTick()-t0)<8000u) l_service();
 if(l_err){ dh("EERR",(uint32_t)l_err); return -6; }
 if(!l_done) return -7;
 if(l_done_crc!=want){ dh("CRCM",l_done_crc); dh("CRCW",want); return -8; }
 dh("LOAD_MS",HAL_GetTick()-tstart);
 return 0;
}

// ---------------- USB HID keyboard -> PS/2 set-2 scancodes (0x4B frames) --------
extern USBH_HandleTypeDef hUsbHostFS;
extern USBH_HandleTypeDef *USB_HOST_HS(void);
#include "keyboard.h"
#include "mouse.h"
// For hotplug diagnostics: port types, counts and modifier state only.
static volatile struct {
 uint32_t fs,hs,keys,mods,gui,packets,buttons;
} input_stats;
static unsigned hid_type(USBH_HandleTypeDef *h){
 if(!h || h->gState!=HOST_CLASS || !h->pActiveClass || !h->pActiveClass->pData) return 0;
 return USBH_HID_GetDeviceType(h)==HID_KEYBOARD ? 1 :
        USBH_HID_GetDeviceType(h)==HID_MOUSE ? 2 : 3;
}
static void mouse_poll(USBH_HandleTypeDef *h){
 static USBH_HandleTypeDef *active;
 static mouse_accumulator m;
 if(active!=h){
  active=h; m.dx=m.dy=0; m.buttons=0;
 }
 // Leave following reports in the USB FIFO until this edge is sent.
 if(h && m.sent==m.buttons){
  HID_HandleTypeDef *hid=h->pActiveClass->pData;
  uint8_t report[64];
  unsigned n=hid->length;
  if(n>=3 && n<=sizeof(report) && hid->fifo.buf &&
     USBH_HID_FifoRead(&hid->fifo,report,n)==n)
   mouse_add(&m,report[0],(int8_t)report[1],(int8_t)report[2]);
 }
 if(mouse_flush(&m,HAL_GetTick())){
  input_stats.buttons=m.sent; input_stats.packets++;
 }
}
static void input_poll(void){
 static USBH_HandleTypeDef *active;
 USBH_HandleTypeDef *fs=&hUsbHostFS,*hs=USB_HOST_HS();
 unsigned f=hid_type(fs),s=hid_type(hs);
 input_stats.fs=f; input_stats.hs=s;
 mouse_poll(f==2?fs:s==2?hs:NULL);
 USBH_HandleTypeDef *h=f==1?fs:s==1?hs:NULL;
 if(active!=h){
  static const uint8_t none[6]={0};
  update_keys(none,0); input_stats.mods=0;
  active=h;
 }
 if(!h) return;
 HID_KEYBD_Info_TypeDef *k=USBH_HID_GetKeybdInfo(h);
 if(!k) return;
 uint8_t mods=k->lctrl | k->lshift<<1 | k->lalt<<2 | k->lgui<<3 |
              k->rctrl<<4 | k->rshift<<5 | k->ralt<<6 | k->rgui<<7;
 input_stats.keys++;
 if((mods & ~held_mods) & 0x88) input_stats.gui++;
 input_stats.mods=mods;
 update_keys(k->keys,mods);
}

static const uint8_t klt[26]={0x1C,0x32,0x21,0x23,0x24,0x2B,0x34,0x33,0x43,0x3B,0x42,0x4B,0x3A,0x31,0x44,0x4D,0x15,0x2D,0x1B,0x2C,0x3C,0x2A,0x1D,0x22,0x35,0x1A};
static void inject_ascii(uint8_t ch){
 uint8_t code=0,shift=0;
 if(ch>='a'&&ch<='z') code=klt[ch-'a'];
 else if(ch>='A'&&ch<='Z'){ code=klt[ch-'A']; shift=1; }
 else if(ch>='1'&&ch<='9'){ const uint8_t d2[9]={0x16,0x1E,0x26,0x25,0x2E,0x36,0x3D,0x3E,0x46}; code=d2[ch-'1']; }
 else if(ch=='0') code=0x45; else if(ch==' ') code=0x29; else if(ch=='\r'||ch=='\n') code=0x5A;
 else if(ch==8||ch==127) code=0x66; else if(ch=='.') code=0x49; else if(ch=='/') code=0x4A;
 else if(ch=='-') code=0x4E; else if(ch=='=') code=0x55; else if(ch==',') code=0x41;
 else if(ch==';') code=0x4C; else if(ch=='\\') code=0x5D; else if(ch=='[') code=0x54; else if(ch==']') code=0x5B;
 else return;
 if(shift) kbd_send(0x12,0,1);
 kbd_send(code,0,1); kbd_send(code,0,0);
 if(shift) kbd_send(0x12,0,0);
}

extern HCD_HandleTypeDef hhcd_USB_OTG_FS,hhcd_USB_OTG_HS;
void OTG_FS_IRQHandler(void){ HAL_HCD_IRQHandler(&hhcd_USB_OTG_FS); }
void OTG_HS_IRQHandler(void){ HAL_HCD_IRQHandler(&hhcd_USB_OTG_HS); }

int main(void){
 HAL_Init(); clock_init(); board_init(); MX_USB_HOST_Init();
 // USART3 has only 20 us per byte at 500 kbaud. Both USB host drivers
 // set priority zero during init, so restore priorities after USB init.
 HAL_NVIC_SetPriority(OTG_FS_IRQn,2,0);
 HAL_NVIC_SetPriority(OTG_HS_IRQn,2,0);
 HAL_NVIC_SetPriority(USART3_IRQn,0,0); HAL_NVIC_EnableIRQ(USART3_IRQn); __HAL_UART_ENABLE_IT(&uart,UART_IT_RXNE);
 dbg_str("TI486: FSMC image load\r\n");

 HAL_SD_CardInfoTypeDef card;
 if(HAL_SD_GetCardInfo(&sd,&card)!=HAL_OK) halt(-206);
 if(fat32_mount(&fs_bios,0,sector,card.LogBlockNbr)==0 && fat32_open(&fs_bios,"BIOS    BIN")==0) fs_bios_ok=1;
 if(!fs_bios_ok){ dbg_str("TI486: BIOS.BIN not found\r\n"); halt(-207); }
 tf_stats.stage=1;
 if(fat32_mount(&g_img,0,sector,card.LogBlockNbr)) halt(-208);
 int found=fat32_open(&g_img,"RW486   IMG");
 if(found==0){
  if(map_image(&g_img)) halt(-209);
  tf_stats.blocks=sectors;
 } else if(found!=-2 || fat32_open(&g_img,"DISK486 IMG") || g_img.size>0x4000000u) halt(-210);
 g_img_ok=1; g_img_size=g_img.size;
 dbg_str(g_img_ok? "TI486: DISK486 ok\r\n":"TI486: DISK486 missing\r\n");

 // Phase 1: configure TF geometry or preload the legacy DDR image.
 tf_stats.stage=2;
 int rc=sectors ? configure_tf()
                : stream_asset(IMG_BASE,g_img_size,read_chunk_img);
 if(rc!=0){ dbg_str("TI486: image load FAILED\r\n"); halt(-210+rc); }
 dbg_str("TI486: image loaded, streaming BIOS\r\n");

 tf_stats.stage=3;
 // ---- phase 2: BIOS/VGA/config over USART3 (now routed to driver_sd) ----
 HAL_Delay(50);
 for(uint32_t off=0; off<98304u; off+=512u){ if(fat32_read(&fs_bios,off,g_buf,512)!=0) memset(g_buf,0,512); send_buf(g_buf,512); }
 // BIOS copies CMOS 14h into the equipment byte at 0040:0010.
 // Config sector 192 carries management address/value pairs, then zero.
 // Keep the existing diskette bit and advertise the PS/2 pointing device.
 memset(g_buf,0,1536);
 wr32(g_buf,0xf414); wr32(g_buf+4,0x05);
 send_buf(g_buf,1536);
 dbg_str("TI486: BIOS streamed\r\n");

 tf_stats.stage=4;
 for(;;){
  MX_USB_HOST_Process(); input_poll();
  if(USART2->SR & USART_SR_RXNE){ inject_ascii((uint8_t)USART2->DR); }
  while(rx_head!=rx_tail){
   uint8_t b=rx_ring[rx_tail];
   rx_tail=(rx_tail+1)&1023u;
   if(sectors) disk_byte(b,HAL_GetTick());
  }
 }
}
