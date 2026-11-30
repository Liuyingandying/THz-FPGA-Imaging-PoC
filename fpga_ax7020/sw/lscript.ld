/****************************************************************************
 lscript.ld — THz_FPGA_AX7020 ARM 应用链接脚本(Zynq-7000 standalone, DDR)
 布局与 Vitis standalone 默认一致:代码/数据在 DDR 0x100000 起,
 栈区按 ARM 模式分段(undef/svc/abort/irq/fiq),主栈 __stack 顶。
****************************************************************************/
_STACK_SIZE = 0x2000;
_HEAP_SIZE  = 0x4000;
_ABORT_STACK_SIZE  = 0x400;
_SUPERVISOR_STACK_SIZE = 0x400;
_IRQ_STACK_SIZE    = 0x400;
_FIQ_STACK_SIZE    = 0x400;
_UNDEF_STACK_SIZE  = 0x400;

ENTRY(_boot)

MEMORY
{
    ps7_ddr_0 : ORIGIN = 0x100000, LENGTH = 0x1FF00000
}

SECTIONS
{
.text : {
    KEEP (*(.vectors))
    *(.boot)
    *(.text)
    *(.text.*)
    *(.gnu.linkonce.t.*)
    *(.plt)
    *(.gnu_warning)
    *(.gcc_except_table)
    *(.glue_7)
    *(.glue_7t)
    *(.vfp11_veneer)
    *(.ARM.extab)
    *(.gnu.linkonce.armextab)
} > ps7_ddr_0

.trodata : {
    *(.gnu.linkonce.r.*)
    *(.rodata)
    *(.rodata.*)
} > ps7_ddr_0

.data : {
    __data_start = .;
    *(.jcr)
    *(.data)
    *(.data.*)
    *(.gnu.linkonce.d.)
    *(.got)
    *(.got.*)
    . = ALIGN(8);
    __data_end = .;
} > ps7_ddr_0

__bss_start = .;
.bss : {
    *(.bss)
    *(.bss.*)
    *(.gnu.linkonce.b.*)
    *(COMMON)
    . = ALIGN(8);
} > ps7_ddr_0
__bss_end = .;
__sbss_start = __bss_start;
__sbss_end   = __bss_end;

/* MMUTable(libxil .mmu_tbl 输入区)必须 16KB 物理对齐,否则 MMU
   开启后 TLB 走查表错乱,CPU 进取指异常向量卡死。 */
.mmu_tbl ALIGN(16384) : {
    __mmu_table_start = .;
    *(.mmu_tbl)
    *(.mmu_tbl.*)
    . = ALIGN(8);
    __mmu_table_end = .;
} > ps7_ddr_0

.heap (NOLOAD) : {
    . = ALIGN(8);
    _heap_start = .;
    . += _HEAP_SIZE;
    _heap_end = .;
} > ps7_ddr_0

.stack (NOLOAD) : {
    . = ALIGN(8);
    __undef_stack = .;
    . += _UNDEF_STACK_SIZE;
    __undef_stack_top = .;
    __supervisor_stack = .;
    . += _SUPERVISOR_STACK_SIZE;
    __supervisor_stack_top = .;
    __abort_stack = .;
    . += _ABORT_STACK_SIZE;
    __abort_stack_top = .;
    __fiq_stack = .;
    . += _FIQ_STACK_SIZE;
    __fiq_stack_top = .;
    __irq_stack = .;
    . += _IRQ_STACK_SIZE;
    __irq_stack_top = .;
    __stack = .;
    . += _STACK_SIZE;
    __stack_top = .;
    _stack = .;
    _stack_end = .;
} > ps7_ddr_0

_end = .;
}
