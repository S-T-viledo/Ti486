// Two independent HID host instances. Keep the gamepad demo and its logging
// out of the board's 32 KiB application area.
#include "usb_host.h"
#include "usbh_core.h"
#include "usbh_hid.h"

extern void Error_Handler(void);
USBH_HandleTypeDef hUsbHostFS;
static USBH_HandleTypeDef hUsbHostHS;
static USBH_ClassTypeDef hs_class;
USBH_HandleTypeDef *USB_HOST_HS(void){return &hUsbHostHS;}

static void changed(USBH_HandleTypeDef *h, uint8_t event){
 (void)h; (void)event;
}
static void start_port(USBH_HandleTypeDef *h,USBH_ClassTypeDef *hid,uint8_t id){
 if(USBH_Init(h,changed,id)!=USBH_OK || USBH_RegisterClass(h,hid)!=USBH_OK ||
    USBH_Start(h)!=USBH_OK) Error_Handler();
}
void MX_USB_HOST_Init(void){
 hs_class=*USBH_HID_CLASS;
 hs_class.pData=NULL;
 start_port(&hUsbHostFS,USBH_HID_CLASS,HOST_FS);
 start_port(&hUsbHostHS,&hs_class,HOST_HS);
}
void MX_USB_HOST_Process(void){
 USBH_Process(&hUsbHostFS);
 USBH_Process(&hUsbHostHS);
}
// Hook used by the locally supplied HID library for optional debug logging.
void USBH_HID_TraceDescriptor(const uint8_t *data,uint16_t length){
 (void)data; (void)length;
}
