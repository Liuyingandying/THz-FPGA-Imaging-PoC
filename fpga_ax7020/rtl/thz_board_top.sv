// ============================================================================
// thz_board_top.sv — AX7020 板级顶层(第一阶段:模式 ROM + 完整处理管线 + PS 读取窗口)
//
// 结构:
//   thz_pattern_rom(4 帧移动热点,复用 12_moving_target 激励)
//     -> 序列器(s_valid/s_data/s_last,尊重管线反压)
//     -> thz_imaging_top(暗场->增益->4帧平均->映射->帧缓冲,【原样复用,零修改】)
//     -> 帧捕获(影子行 + m_last 整帧发布)
//     -> thz_axi_regs(PS 通过 AXI-Lite 读 FRAME_COUNT + 32×16bit 像素)
//
// 时钟:单一 clk(接 PS FCLK_CLK0 ≈ 102.222 MHz);rstn 低有效。
// PS(U-Boot 无关,bare-metal)轮询 FRAME_COUNT,把最新完整帧组包后经
// PS UART1 发往 PC(见 fpga_ax7020/sw/)。
//
// 标定/激励文件经参数注入:Vivado 工程将 mem/*.hex 加入 sources;
// iverilog TB 以参数覆盖为 mem/ 路径。处理管线参数与 tools/thz_config.py
// 保持一致(32ch / 4×8 / 12-bit / 16-bit / Q4.8 / AVG_FRAMES=4 / 极性 +1)。
// ============================================================================
module thz_board_top #(
    parameter NUM_CHANNELS = 32,
    parameter ROWS         = 4,
    parameter COLS         = 8,
    parameter ADC_WIDTH    = 12,
    parameter PIXEL_WIDTH  = 16,
    parameter GAIN_FRAC    = 8,
    parameter AVG_FRAMES   = 4,
    parameter POLARITY     = 1,
    parameter PATTERN_FILE = "pattern_moving_target.hex",
    parameter DARK_FILE    = "dark.hex",
    parameter GAIN_FILE    = "gain.hex",
    parameter MAP_FILE     = "channel_map.hex"
)(
    input  wire        ACLK,
    input  wire        ARESETN,
    // AXI4-Lite slave(PS M_AXI_GP0)
    input  wire [31:0] S_AXI_AWADDR,
    input  wire        S_AXI_AWVALID,
    output wire        S_AXI_AWREADY,
    input  wire [31:0] S_AXI_WDATA,
    input  wire [3:0]  S_AXI_WSTRB,
    input  wire        S_AXI_WVALID,
    output wire        S_AXI_WREADY,
    output wire [1:0]  S_AXI_BRESP,
    output wire        S_AXI_BVALID,
    input  wire        S_AXI_BREADY,
    input  wire [31:0] S_AXI_ARADDR,
    input  wire        S_AXI_ARVALID,
    output wire        S_AXI_ARREADY,
    output wire [31:0] S_AXI_RDATA,
    output wire [1:0]  S_AXI_RRESP,
    output wire        S_AXI_RVALID,
    input  wire        S_AXI_RREADY
);
    wire clk = ACLK;
    wire rstn = ARESETN;

    // ---------------- 模式 ROM + 序列器 ----------------
    // 异步读 ROM:呈现拍 = mem[addr_q],s_last 由同一地址组合生成,
    // 数据/帧尾零偏斜;仅在 s_valid&&s_ready 握手后推进地址。
    reg        s_valid_q;
    reg [6:0]  addr_q;

    wire [6:0]  rom_addr = addr_q;
    wire [ADC_WIDTH-1:0] s_data;
    wire                 s_last = (addr_q[4:0] == 5'd31);   // 每帧第 32 个采样
    wire                 s_valid = s_valid_q;
    wire                 s_ready;

    thz_pattern_rom #(.DEPTH(NUM_CHANNELS*AVG_FRAMES), .DATA_W(ADC_WIDTH),
                      .INIT_FILE(PATTERN_FILE))
    U_ROM (.addr(rom_addr), .data(s_data));

    always @(posedge clk) begin
        if (!rstn) begin
            addr_q    <= 7'd0;
            s_valid_q <= 1'b0;
        end else begin
            s_valid_q <= 1'b1;
            if (s_valid && s_ready)
                addr_q <= (addr_q == 7'd127) ? 7'd0 : addr_q + 7'd1;
        end
    end

    // ---------------- 成像管线(原样复用) ----------------
    wire                    m_valid, m_last;
    wire [PIXEL_WIDTH-1:0]  m_data;
    wire [1:0]              m_row;
    wire [2:0]              m_col;

    thz_imaging_top #(
        .NUM_CHANNELS(NUM_CHANNELS), .ROWS(ROWS), .COLS(COLS),
        .ADC_WIDTH(ADC_WIDTH), .PIXEL_WIDTH(PIXEL_WIDTH),
        .GAIN_FRAC(GAIN_FRAC), .AVG_FRAMES(AVG_FRAMES), .POLARITY(POLARITY),
        .DARK_FILE(DARK_FILE), .GAIN_FILE(GAIN_FILE), .MAP_FILE(MAP_FILE))
    U_PIPE (
        .clk(clk), .rstn(rstn),
        .s_valid(s_valid), .s_data(s_data), .s_last(s_last), .s_ready(s_ready),
        .m_valid(m_valid), .m_data(m_data), .m_row(m_row), .m_col(m_col),
        .m_last(m_last),
        .m_ready(1'b1));                            // 捕获侧永不反压

    // ---------------- 帧捕获 + 整帧发布 ----------------
    integer ci;
    reg [4:0]        wr_idx;
    reg [15:0]       shadow [0:NUM_CHANNELS-1];     // 接收中
    reg [15:0]       pub    [0:NUM_CHANNELS-1];     // 已发布(PS 可见)
    reg [31:0]       frame_count;

    always @(posedge clk) begin
        if (!rstn) begin
            wr_idx      <= 5'd0;
            frame_count <= 32'd0;
        end else if (m_valid) begin
            shadow[wr_idx] <= m_data;
            if (m_last) begin
                wr_idx      <= 5'd0;
                frame_count <= frame_count + 32'd1;
                for (ci = 0; ci < NUM_CHANNELS; ci = ci + 1)
                    pub[ci] <= (ci == wr_idx) ? m_data : shadow[ci];
            end else begin
                wr_idx <= wr_idx + 5'd1;
            end
        end
    end

    wire [NUM_CHANNELS*16-1:0] pixel_bank;
    genvar gi;
    generate
        for (gi = 0; gi < NUM_CHANNELS; gi = gi + 1) begin : g_pub
            assign pixel_bank[gi*16 +: 16] = pub[gi];
        end
    endgenerate

    // ---------------- PS 读取窗口 ----------------
    thz_axi_regs #(.NUM_PIXELS(NUM_CHANNELS))
    U_REGS (
        .ACLK(clk), .ARESETN(rstn),
        .S_AXI_AWADDR(S_AXI_AWADDR),   .S_AXI_AWVALID(S_AXI_AWVALID),
        .S_AXI_AWREADY(S_AXI_AWREADY),
        .S_AXI_WDATA(S_AXI_WDATA),     .S_AXI_WSTRB(S_AXI_WSTRB),
        .S_AXI_WVALID(S_AXI_WVALID),   .S_AXI_WREADY(S_AXI_WREADY),
        .S_AXI_BRESP(S_AXI_BRESP),     .S_AXI_BVALID(S_AXI_BVALID),
        .S_AXI_BREADY(S_AXI_BREADY),
        .S_AXI_ARADDR(S_AXI_ARADDR),   .S_AXI_ARVALID(S_AXI_ARVALID),
        .S_AXI_ARREADY(S_AXI_ARREADY),
        .S_AXI_RDATA(S_AXI_RDATA),     .S_AXI_RRESP(S_AXI_RRESP),
        .S_AXI_RVALID(S_AXI_RVALID),   .S_AXI_RREADY(S_AXI_RREADY),
        .frame_count(frame_count),     .pixel_bank(pixel_bank));

endmodule
