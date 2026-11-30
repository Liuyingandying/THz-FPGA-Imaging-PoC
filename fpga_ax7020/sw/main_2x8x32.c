// ============================================================================
// main_2x8x32.c — 2×(8×32) Digital Twin ARM 应用(Phase V4.1 Stage A)
//
// 数据链:PL(thz_board_top_2x8x32)GO 单发捕获 TJU 图像 → 本应用逐行读取
// (ROWSEL 窗口)→ 72B 协议包(frame_id = (image_id<<4)|global_row)→ UART1。
//
// 寄存器(AXI-Lite,基地址 0x4000_0000):
//   0x00 ID | 0x04 IMAGE_COUNT | 0x08 STATUS | 0x0C ROWSEL(W) |
//   0x10 GO(W) | 0x20+4*i PIXEL[i](所选行)
//
// 发送路径:uart_send_all(分块可靠发送,v2.1 修复,禁止忽略返回值)。
// ============================================================================
#include <stdio.h>
#include <stdint.h>
#include "xparameters.h"
#include "xuartps.h"
#include "xil_io.h"
#include "xil_mmu.h"

#define THZ_BASEADDR       0x40000000
#define THZ_REG_ID         0x00
#define THZ_REG_IMAGE_CNT  0x04
#define THZ_REG_ROWSEL     0x0C
#define THZ_REG_GO         0x10
#define THZ_REG_PIXEL_BASE 0x20

#define NUM_ROWS    16
#define NUM_PIXELS  32
#define FRAME_BYTES (2 + 2 + 2 + NUM_PIXELS * 2 + 2)   /* 72 */
#define UART_BAUD   115200
#define UART_TX_CHUNK    32u
#define UART_STALL_GUARD 4000000u
#define TX_LOG_MASK      0x3Fu        /* 每 64 图像一行统计 */

static XUartPs uart;

static uint16_t crc16_ccitt(const uint8_t *data, uint32_t len)
{
    uint16_t crc = 0xFFFF;
    for (uint32_t i = 0; i < len; i++) {
        crc ^= (uint16_t)data[i] << 8;
        for (int b = 0; b < 8; b++)
            crc = (crc & 0x8000) ? (uint16_t)((crc << 1) ^ 0x1021)
                                 : (uint16_t)(crc << 1);
    }
    return crc;
}

static void put_u16le(uint8_t *p, uint16_t v)
{
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)(v >> 8);
}

void _init(void) { }
void _fini(void) { }

static uint32_t tx_pkts, tx_bytes_sent, tx_bytes_req, tx_short, tx_drop;

/* v2.1 可靠分块发送:XUartPs_Send 非阻塞,必须循环至全部写入 */
static uint32_t uart_send_all(const uint8_t *buf, uint32_t len)
{
    uint32_t off = 0;
    while (off < len) {
        uint32_t want = len - off;
        if (want > UART_TX_CHUNK) want = UART_TX_CHUNK;
        uint32_t n = XUartPs_Send(&uart, (u8 *)(buf + off), want);
        tx_bytes_sent += n;
        off += n;
        if (n < want) {
            tx_short++;
            uint32_t guard = 0;
            while (XUartPs_IsTransmitFull(uart.Config.BaseAddress)) {
                if (++guard > UART_STALL_GUARD) { tx_drop++; return 0; }
            }
        }
    }
    return 1;
}

int main(void)
{
    uint8_t  frame[FRAME_BYTES];
    uint16_t pixels[NUM_PIXELS];
    uint32_t id;

    XUartPs_Config *cfg = XUartPs_LookupConfig(XPAR_XUARTPS_0_DEVICE_ID);
    if (cfg == NULL) return 1;
    XUartPs_CfgInitialize(&uart, cfg, cfg->BaseAddress);
    XUartPs_SetBaudRate(&uart, UART_BAUD);
    {
        u32 base = uart.Config.BaseAddress;
        XUartPs_WriteReg(base, XUARTPS_CR_OFFSET,
                         XUARTPS_CR_TX_DIS | XUARTPS_CR_RX_DIS);
        XUartPs_WriteReg(base, XUARTPS_BAUDGEN_OFFSET, 124);
        XUartPs_WriteReg(base, XUARTPS_BAUDDIV_OFFSET, 6);
        XUartPs_WriteReg(base, XUARTPS_CR_OFFSET,
                         XUARTPS_CR_TX_EN | XUARTPS_CR_RX_EN);
    }

    xil_printf("\r\nTHZ-2x8x32 digital twin stream start\r\n");
    /* AXI MMIO must be strongly ordered: Normal Non-cacheable permits pixel
       reads to overtake ROWSEL writes. Same-BIT board A/B reproduced 42 wrong
       pixels/image with NORM_NONCACHE and zero with STRONG_ORDERED. */
    Xil_SetTlbAttributes(THZ_BASEADDR, STRONG_ORDERED);

    id = Xil_In32(THZ_BASEADDR + THZ_REG_ID);
    xil_printf("THZ: PL ID=%08x (expect 54485a32)\r\n", (unsigned)id);
    for (volatile int i = 0; i < 100000; i++) ;

    uint32_t last_cnt = 0;
    for (;;) {
        /* GO:请求 PL 捕获一幅 */
        Xil_Out32(THZ_BASEADDR + THZ_REG_GO, 1);

        /* 等待 IMAGE_COUNT 增加(单发,一次恰 +1) */
        uint32_t guard = 0;
        uint32_t cnt;
        do {
            cnt = Xil_In32(THZ_BASEADDR + THZ_REG_IMAGE_CNT);
        } while (cnt == last_cnt && ++guard < 100000000u);
        if (cnt == last_cnt) { xil_printf("ERR: image timeout\r\n"); continue; }
        last_cnt = cnt;

        uint16_t image_id = (uint16_t)((cnt - 1u) & 0xFFFu);

        /* 逐行读取并发送:frame_id = (image_id<<4)|row */
        for (int row = 0; row < NUM_ROWS; row++) {
            Xil_Out32(THZ_BASEADDR + THZ_REG_ROWSEL, (uint32_t)row);
            for (int i = 0; i < NUM_PIXELS; i++)
                pixels[i] = (uint16_t)Xil_In32(THZ_BASEADDR
                                               + THZ_REG_PIXEL_BASE + 4 * i);

            frame[0] = 0xA5;
            frame[1] = 0x5A;
            put_u16le(&frame[2], (uint16_t)((image_id << 4) | (row & 0xF)));
            put_u16le(&frame[4], NUM_PIXELS);
            for (int i = 0; i < NUM_PIXELS; i++)
                put_u16le(&frame[6 + 2 * i], pixels[i]);
            put_u16le(&frame[6 + NUM_PIXELS * 2],
                      crc16_ccitt(frame, 6 + NUM_PIXELS * 2));

            if (uart_send_all(frame, FRAME_BYTES)) {
                tx_pkts++;
                tx_bytes_req += FRAME_BYTES;
            }
        }

        if ((tx_pkts & (TX_LOG_MASK * NUM_ROWS)) == 0u)
            xil_printf("TXS img=%u pkts=%u bytes=%u/%u short=%u drop=%u\r\n",
                       (unsigned)image_id, (unsigned)tx_pkts,
                       (unsigned)tx_bytes_sent, (unsigned)tx_bytes_req,
                       (unsigned)tx_short, (unsigned)tx_drop);
    }
    return 0;
}
