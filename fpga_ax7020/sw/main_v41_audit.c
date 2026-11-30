/* Isolated one-shot audit ELF. Reuses the proven UART packet/send code.
 * Does not alter the release application. Globals expose P10/P11 through JTAG.
 */
#define main release_stream_main
#include "main_2x8x32.c"
#undef main

#ifndef AUDIT_CHECKPOINT
#define AUDIT_CHECKPOINT 5
#endif
volatile uint16_t audit_arm_image[512];
volatile uint16_t audit_trace[2048];
volatile uint8_t audit_packets[16][72];
volatile uint32_t audit_trace_count;
volatile uint32_t audit_done;
volatile uint32_t audit_image_count;

int main(void)
{
    XUartPs_Config *cfg = XUartPs_LookupConfig(XPAR_XUARTPS_0_DEVICE_ID);
    if (!cfg || XUartPs_CfgInitialize(&uart, cfg, cfg->BaseAddress) != XST_SUCCESS)
        return 1;
    if (XUartPs_SetBaudRate(&uart, UART_BAUD) != XST_SUCCESS) return 2;
    XUartPs_WriteReg(uart.Config.BaseAddress, XUARTPS_CR_OFFSET,
                    XUARTPS_CR_TX_DIS | XUARTPS_CR_RX_DIS);
    XUartPs_WriteReg(uart.Config.BaseAddress, XUARTPS_BAUDGEN_OFFSET, 124);
    XUartPs_WriteReg(uart.Config.BaseAddress, XUARTPS_BAUDDIV_OFFSET, 6);
    XUartPs_WriteReg(uart.Config.BaseAddress, XUARTPS_CR_OFFSET,
                    XUARTPS_CR_TX_EN | XUARTPS_CR_RX_EN);
    Xil_SetTlbAttributes(THZ_BASEADDR, NORM_NONCACHE);
    if (Xil_In32(THZ_BASEADDR) != 0x54485a32) return 3;
    uint32_t before = Xil_In32(THZ_BASEADDR + THZ_REG_IMAGE_CNT);
    Xil_Out32(THZ_BASEADDR + 0xa0, AUDIT_CHECKPOINT);
    (void)Xil_In32(THZ_BASEADDR + 0xa0);
    Xil_Out32(THZ_BASEADDR + THZ_REG_GO, 1);
    uint32_t guard=0, count;
    do { count=Xil_In32(THZ_BASEADDR+THZ_REG_IMAGE_CNT); }
    while (count==before && ++guard < 100000000u);
    if (count!=before+1u) return 4;
    audit_image_count=count;
    audit_trace_count=Xil_In32(THZ_BASEADDR+0xac);
    if (audit_trace_count > 2048) return 5;
    for (uint32_t i=0; i<audit_trace_count; ++i) {
        Xil_Out32(THZ_BASEADDR+0xa4,i);
        (void)Xil_In32(THZ_BASEADDR+0xa4);
        audit_trace[i]=(uint16_t)Xil_In32(THZ_BASEADDR+0xa8);
    }
    for (int row=0; row<16; ++row) {
        Xil_Out32(THZ_BASEADDR+THZ_REG_ROWSEL,row);
        if (Xil_In32(THZ_BASEADDR+THZ_REG_ROWSEL)!=(uint32_t)row) return 6;
        uint8_t *packet=(uint8_t *)audit_packets[row];
        packet[0]=0xa5; packet[1]=0x5a;
        put_u16le(packet+2,(uint16_t)(((count-1u)&0xfffu)<<4)|row);
        put_u16le(packet+4,32);
        for (int col=0; col<32; ++col) {
            uint16_t px=(uint16_t)Xil_In32(THZ_BASEADDR+THZ_REG_PIXEL_BASE+4*col);
            audit_arm_image[row*32+col]=px;
            put_u16le(packet+6+2*col,px);
        }
        put_u16le(packet+70,crc16_ccitt(packet,70));
    }
    if (Xil_In32(THZ_BASEADDR+THZ_REG_IMAGE_CNT)!=count) return 7;
    for (int row=0; row<16; ++row)
        if (!uart_send_all((const uint8_t *)audit_packets[row],72)) return 8;
    audit_done=1;
    for (;;) { __asm__ volatile("nop"); }
}
