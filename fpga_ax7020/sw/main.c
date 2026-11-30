// ============================================================================
// main.c — THz_FPGA_AX7020 ARM 应用 v2.1(bare-metal, PS UART1 -> PC)
// v2.1: 可靠分块发送 + 发送计数日志(修复 72 字节帧仅送出 65 字节的截断缺陷)
//
// 功能:轮询 PL 内 thz_board_top 的 AXI-Lite 寄存器,发现新完成帧后读取
// 32×16bit 处理后像素,按 docs/UART_FRAME_PROTOCOL.md 组帧,经 PS UART1
// (板上 USB-UART -> PC COM 口,115200 8N1)发出:
//
//   A5 5A | FRAME_ID u16LE | PIXEL_COUNT u16LE | 32×u16LE | CRC16-CCITT u16LE
//   共 72 字节;CRC 多项式 0x1021 初值 0xFFFF,覆盖 HEADER..PIXELS(70 字节)。
//
// FRAME_ID = PL 帧计数低 16 位(与像素同一快照,回绕自然)。
// 丢弃式最新帧语义:PL 持续出帧,PS 以 UART 带宽发送,只发最新完整帧。
//
// 寄存器映射见 fpga_ax7020/rtl/thz_axi_regs.sv:
//   0x00 ID | 0x04 FRAME_COUNT | 0x08 STATUS | 0x0C SCRATCH | 0x10+4*i PIXEL[i]
// ============================================================================
#include <stdio.h>
#include <stdint.h>
#include "xparameters.h"
#include "xuartps.h"
#include "xil_io.h"
#include "xil_mmu.h"

#ifndef THZ_BASEADDR
#define THZ_BASEADDR XPAR_THZ_BOARD_TOP_0_BASEADDR   /* 第一阶段 = 0x4000_0000 */
#endif

#define THZ_REG_ID          0x00
#define THZ_REG_FRAME_COUNT 0x04
#define THZ_REG_PIXEL_BASE  0x10
#define NUM_PIXELS          32
#define FRAME_BYTES         (2 + 2 + 2 + NUM_PIXELS * 2 + 2)   /* 72 */
#define UART_BAUD           115200
#define UART_TX_CHUNK       32u      /* 分块大小 = FIFO 深度(64)的一半 */
#define UART_STALL_GUARD    4000000u /* FIFO 持续满时的等待上限(防永久卡死) */
#define TX_LOG_MASK         0x3FFu   /* 每 1024 帧输出一行发送统计 */
#define POLL_TIMEOUT_LOOPS  100000000u   /* 约数秒:无新帧则重发上一帧 */

static XUartPs uart;

/* CRC16-CCITT(逐位实现,无查表,70 字节/帧开销可忽略) */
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

/* ---- v2.1 可靠发送:XUartPs_Send 为非阻塞,只接收 FIFO 当前可容纳的字节,
 * 必须循环调用直至收满,否则 72 字节帧在 64 深的 TX FIFO 处被截断为 65 字节。
 * 返回 1=全部字节已写入 FIFO;0=等待超时放弃(计入 tx_drop)。---- */
static uint32_t tx_frames, tx_bytes_req, tx_bytes_sent, tx_short, tx_drop;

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

static void put_u16le(uint8_t *p, uint16_t v)
{
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)(v >> 8);
}

/* -nostartfiles 链接下 newlib 的 __libc_init_array 需要 _init/_fini 桩 */
void _init(void) { }
void _fini(void) { }

int main(void)
{
    uint8_t frame[FRAME_BYTES];
    uint16_t pixels[NUM_PIXELS];
    uint32_t last_count = 0xFFFFFFFFu;
    uint32_t idle = 0;

    /* UART1 = 板上 USB-UART(COM 口),与触觉识别工程 COM14 链路相同 */
    XUartPs_Config *cfg = XUartPs_LookupConfig(XPAR_XUARTPS_0_DEVICE_ID);
    if (cfg == NULL) return 1;
    XUartPs_CfgInitialize(&uart, cfg, cfg->BaseAddress);
    XUartPs_SetBaudRate(&uart, UART_BAUD);

    /* 兜底:强制重写波特率寄存器(115200 @100MHz -> BAUDGEN=124, BAUDDIV=6),
       确保与驱动计算的值一致(TX 应已激活,此处仅消除任何寄存器层面的疑点) */
    {
        u32 base = uart.Config.BaseAddress;
        XUartPs_WriteReg(base, XUARTPS_CR_OFFSET,
                         XUARTPS_CR_TX_DIS | XUARTPS_CR_RX_DIS);
        XUartPs_WriteReg(base, XUARTPS_BAUDGEN_OFFSET, 124);
        XUartPs_WriteReg(base, XUARTPS_BAUDDIV_OFFSET, 6);
        XUartPs_WriteReg(base, XUARTPS_CR_OFFSET,
                         XUARTPS_CR_TX_EN | XUARTPS_CR_RX_EN);
    }

    /* 横幅先于第一次 PL 访问:若 PC 端能看到本行而看不到数据流,
       则问题隔离在 PL/FCLK/GP0 路径;若连横幅都没有,则问题在 PS/UART 侧 */
    xil_printf("\r\nTHZ-AX7020 stream start (uart ok)\r\n");

    /* standalone 默认 MMU 表不覆盖 0x40000000(PL 空间),首次访问会触发
       翻译故障进异常死循环;访问前显式映射(非缓存,共享) */
    Xil_SetTlbAttributes(THZ_BASEADDR, NORM_NONCACHE);

    uint32_t id = Xil_In32(THZ_BASEADDR + THZ_REG_ID);
    xil_printf("THZ: PL ID=%08x base=%08x\r\n",
               (unsigned)id, (unsigned)THZ_BASEADDR);

    /* 二进制流开始标记(解析器按 A5 5A 重同步,可穿透该文本) */
    for (volatile int i = 0; i < 100000; i++) ;

    for (;;) {
        uint32_t count = Xil_In32(THZ_BASEADDR + THZ_REG_FRAME_COUNT);

        if (count == last_count) {
            if (++idle > 20000000u) {   /* 约1s:链路心跳(便于PC端确认应用存活) */
                idle = 0;
                xil_printf("HB fc=%u\r\n", (unsigned)count);
            }
            continue;
        }
        idle = 0;
        last_count = count;

        for (int i = 0; i < NUM_PIXELS; i++)
            pixels[i] = (uint16_t)Xil_In32(THZ_BASEADDR + THZ_REG_PIXEL_BASE
                                           + 4 * i);

        frame[0] = 0xA5;
        frame[1] = 0x5A;
        put_u16le(&frame[2], (uint16_t)(count & 0xFFFF));
        put_u16le(&frame[4], NUM_PIXELS);
        for (int i = 0; i < NUM_PIXELS; i++)
            put_u16le(&frame[6 + 2 * i], pixels[i]);
        put_u16le(&frame[6 + NUM_PIXELS * 2],
                  crc16_ccitt(frame, 6 + NUM_PIXELS * 2));

        if (uart_send_all(frame, FRAME_BYTES)) {
            tx_frames++;
            tx_bytes_req += FRAME_BYTES;
            if ((tx_frames & TX_LOG_MASK) == 0u)
                xil_printf("TXS fc=%u frames=%u bytes=%u/%u short=%u drop=%u\r\n",
                           (unsigned)(count & 0xFFFF), (unsigned)tx_frames,
                           (unsigned)tx_bytes_sent, (unsigned)tx_bytes_req,
                           (unsigned)tx_short, (unsigned)tx_drop);
        }
    }
    return 0;
}
