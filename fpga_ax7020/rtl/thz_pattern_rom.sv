// ============================================================================
// thz_pattern_rom.sv — 板级测试模式 ROM(AX7020 第一阶段,无真实 ADC)
//
// 内容:data/rtl_in/12_moving_target.hex 的原样拷贝(4 帧 × 32 通道 12-bit
// ADC 码,热点轨迹 (0,0)->(1,2)->(2,4)->(3,6)),与 13/13 PASS 仿真链
// 使用完全相同的激励,不新造数据。
//
// 读出方式:异步读(combinational)。128×12bit 规模下综合为 LUT ROM,
// 换取呈现拍与地址严格同拍(配合同步读会有一个"复位释放后首拍重复
// 呈现"的偏斜,曾导致管线内通道标签与数据错位,详见 board README)。
// ============================================================================
module thz_pattern_rom #(
    parameter DEPTH     = 128,                          // 4 帧 × 32 通道
    parameter DATA_W    = 12,
    parameter INIT_FILE = "pattern_moving_target.hex"
)(
    input      [$clog2(DEPTH)-1:0] addr,
    output reg [DATA_W-1:0]        data
);
    reg [DATA_W-1:0] mem [0:DEPTH-1];

    initial begin
        $readmemh(INIT_FILE, mem);
    end

    always @* begin
        data = mem[addr];
    end
endmodule
