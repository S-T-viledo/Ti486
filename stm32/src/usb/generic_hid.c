// Independent non-Boot HID buffers. Known profiles are decoded in gamepad_hid.c.
#include "usbh_hid.h"
static uint8_t report[2][64];
USBH_StatusTypeDef USBH_HID_GenericInit(USBH_HandleTypeDef *host){
 HID_HandleTypeDef *h=host->pActiveClass->pData;
 if(!h->length||h->length>sizeof(report[0]))return USBH_FAIL;
 h->pData=report[host->id==HOST_FS?0:1];
 USBH_HID_FifoInit(&h->fifo,host->device.Data,sizeof(host->device.Data));
 return USBH_OK;
}
