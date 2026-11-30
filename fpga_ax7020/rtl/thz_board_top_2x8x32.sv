// ============================================================================
// thz_board_top_2x8x32.sv — 2×(8×32) Digital Twin 板级顶层(Phase V4.1)
//
// 链路:pattern ROM(TJU 行驻留激励,2048 采样 = 1 幅图像)
//   → thz_row_scanner(V4-Demo 已验证,内含既有 32ch 成像核,零修改)
//   → 512 像素捕获(整幅发布)
//   → thz_axi_regs_rowwin(行窗口:PS 写 ROWSEL 逐行读 32 像素)
//
// GO 单发节拍:PS 写 GO(0x10)→ 捕获一幅 → IMAGE_COUNT++ → PS 轮询计数
// 变化后逐行读取。这消除"PL 连续出帧 vs PS 慢速读出"的撕裂
// (PL 一幅约 40µs,PS+UART 一轮约 100ms)。
//
// ROM 激励/标定表与 demo_2x8x32.py 生成物一致(确定性种子);
// PS UART 侧沿用 72B 协议:frame_id = (image_id<<4)|global_row。
// ============================================================================
module thz_board_top_2x8x32 #(
    parameter ADC_WIDTH   = 12,
    parameter PIXEL_WIDTH = 16,
    parameter GAIN_FRAC   = 8,
    parameter AVG_FRAMES  = 4,
    parameter POLARITY    = 1,
    parameter PATTERN_FILE = "pattern_tju_2x8x32.hex",
    parameter DARK_FILE    = "dark32.hex",
    parameter GAIN_FILE   = "gain32.hex",
    parameter MAP_FILE    = "cmap32.hex",
    parameter AUDIT_ENABLE = 0,
    parameter N_IMAGES     = 1,     // ROM 内图像数(1=静态;4=moving 序列)
    localparam TOTAL_ROWS  = 16,
    localparam COLS        = 32,
    localparam IMG_SAMPLES = TOTAL_ROWS * COLS * AVG_FRAMES   // 2048
)(
    input  wire        ACLK,
    input  wire        ARESETN,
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
    // module reference 要求本文件为 Verilog-2001 兼容($clog2 不可用),
    // 位宽按参数族硬编码:ROM_DEPTH=N_IMAGES*2048(N=1→11bit, N=4→13bit)
    localparam ROM_DEPTH = N_IMAGES * IMG_SAMPLES;
    localparam ADDR_W = (N_IMAGES == 1) ? 11 : ((N_IMAGES <= 4) ? 13 : 15);
    localparam PX_W   = 9;

    wire clk  = ACLK;
    wire rstn = ARESETN;

    // ---------------- GO 单发序列器 ----------------
    reg                 running;
    reg [ADDR_W-1:0]    addr_q;
    reg                 s_valid_q;

    wire [ADC_WIDTH-1:0] s_data;
    wire                 scanner_ready_alias_unused;
    wire                 fire = s_valid_q && scanner_ready;
    wire                 go_pulse;
    wire [3:0]            row_sel;
    wire                 scanner_ready;

    thz_pattern_rom #(.DEPTH(ROM_DEPTH), .DATA_W(ADC_WIDTH),
                      .INIT_FILE(PATTERN_FILE))
    U_ROM (.addr(addr_q), .data(s_data));

    // 图像序列基址:GO 拍直接由 image_count 计算(见捕获段之后的说明)。

    always @(posedge clk) begin
        if (!rstn) begin
            running <= 1'b0; addr_q <= {ADDR_W{1'b0}}; s_valid_q <= 1'b0;
        end else begin
            if (!running && go_pulse) begin
                running   <= 1'b1;
                addr_q    <= (image_count % N_IMAGES) * IMG_SAMPLES;
                s_valid_q <= 1'b1;
            end else if (running && fire
                         && addr_q == (image_count % N_IMAGES) * IMG_SAMPLES
                                     + IMG_SAMPLES-1) begin
                running   <= 1'b0;
                s_valid_q <= 1'b0;
            end else if (fire) begin
                addr_q <= addr_q + 1'b1;
            end
        end
    end

    wire s_last = (addr_q[8:0] == 9'd511);   // 每 512 采样(与 demo TB 一致)

    // ---------------- 行扫描 + 既有 32ch 成像核(V4-Demo 已验证) ---------
    wire                    px_valid;
    wire [PIXEL_WIDTH-1:0]  px_data;
    wire [0:0]              px_bank;
    wire [2:0]              px_row;
    wire                    frame_last;
    wire [95:0] audit_data;
    wire [5:0] audit_fire;
    wire [ADC_WIDTH-1:0] audit_core_data;
    wire audit_core_fire;
    wire [3:0] audit_select;
    wire [10:0] audit_index;
    wire [31:0] audit_read_data, audit_count;

    thz_row_scanner #(
        .ADC_WIDTH(ADC_WIDTH), .PIXEL_WIDTH(PIXEL_WIDTH),
        .GAIN_FRAC(GAIN_FRAC), .AVG_FRAMES(AVG_FRAMES),
        .BANKS(2), .ROWS_PER_BANK(8), .COLS(COLS),
        .DARK_FILE(DARK_FILE), .GAIN_FILE(GAIN_FILE), .MAP_FILE(MAP_FILE))
    U_SCAN (
        .clk(clk), .rstn(rstn),
        .s_valid(s_valid_q), .s_data(s_data), .s_last(s_last),
        .s_ready(scanner_ready),
        .m_pixel_valid(px_valid), .m_pixel(px_data),
        .m_bank(px_bank), .m_row(px_row), .frame_last(frame_last),
        .m_pixel_ready(1'b1),
        .audit_data(audit_data), .audit_fire(audit_fire),
        .audit_core_data(audit_core_data), .audit_core_fire(audit_core_fire));

    // P0/P1: accepted ROM/buffer write; P2/P3: emitted core input;
    // P4: offset; P5: gain; P6: average; P7: mapper; P8: core output/window capture.
    // One selectable, nonintrusive trace RAM. Disable in the release build.
    generate if (AUDIT_ENABLE) begin : g_audit
        reg [15:0] trace_mem [0:2047];
        reg [11:0] trace_count;
        reg [15:0] read_q;
        reg trace_fire;
        reg [15:0] trace_data;
        always @* begin
            trace_fire = 1'b0; trace_data = 16'd0;
            case (audit_select)
                0,1: begin trace_fire=fire; trace_data=s_data; end
                2,3: begin trace_fire=audit_core_fire; trace_data=audit_core_data; end
                4: begin trace_fire=audit_fire[1]; trace_data=audit_data[31:16]; end
                5: begin trace_fire=audit_fire[2]; trace_data=audit_data[47:32]; end
                6: begin trace_fire=audit_fire[3]; trace_data=audit_data[63:48]; end
                7: begin trace_fire=audit_fire[4]; trace_data=audit_data[79:64]; end
                8: begin trace_fire=audit_fire[5]; trace_data=audit_data[95:80]; end
                default: begin trace_fire=1'b0; trace_data=16'd0; end
            endcase
        end
        always @(posedge clk) begin
            read_q <= trace_mem[audit_index];
            if (!rstn || go_pulse) trace_count <= 12'd0;
            else if (trace_fire && trace_count < 2048) begin
                trace_mem[trace_count[10:0]] <= trace_data;
                trace_count <= trace_count + 1'b1;
            end
        end
        assign audit_read_data = {16'd0,read_q};
        assign audit_count = {20'd0,trace_count};
    end else begin : g_no_audit
        assign audit_read_data = 32'd0;
        assign audit_count = 32'd0;
    end endgenerate

    // ---------------- 512 像素捕获 + 整幅发布 ----------------
    integer ci;
    reg [PX_W-1:0]   wr_idx;
    reg [15:0]       shadow [0:TOTAL_ROWS*COLS-1];
    reg [15:0]       pub    [0:TOTAL_ROWS*COLS-1];
    reg [31:0]       image_count;

    always @(posedge clk) begin
        if (!rstn) begin
            wr_idx      <= {PX_W{1'b0}};
            image_count <= 32'd0;
        end else if (px_valid) begin
            shadow[wr_idx] <= px_data;
            if (wr_idx == TOTAL_ROWS*COLS-1) begin
                wr_idx      <= {PX_W{1'b0}};
                image_count <= image_count + 32'd1;
                for (ci = 0; ci < TOTAL_ROWS*COLS; ci = ci + 1)
                    pub[ci] <= (ci == wr_idx) ? px_data : shadow[ci];
            end else begin
                wr_idx <= wr_idx + 1'b1;
            end
        end
    end

    // ---------------- 行窗口(32 像素 = pub[row_sel*32 + i]) ----------------
    wire [32*16-1:0] pixel_bank;
    genvar gi;
    generate
        for (gi = 0; gi < 32; gi = gi + 1) begin : g_win
            assign pixel_bank[gi*16 +: 16] = pub[{row_sel, 5'd0} + gi];
        end
    endgenerate

    // ---------------- PS 读取窗口 ----------------
    thz_axi_regs_rowwin #(.NUM_ROWS(TOTAL_ROWS), .AUDIT_ENABLE(AUDIT_ENABLE))
    U_REGS (
        .ACLK(clk), .ARESETN(rstn),
        .S_AXI_AWADDR(S_AXI_AWADDR),   .S_AXI_AWVALID(S_AXI_AWVALID),
        .S_AXI_AWREADY(S_AXI_AWREADY), .S_AXI_WDATA(S_AXI_WDATA),
        .S_AXI_WSTRB(S_AXI_WSTRB),     .S_AXI_WVALID(S_AXI_WVALID),
        .S_AXI_WREADY(S_AXI_WREADY),   .S_AXI_BRESP(S_AXI_BRESP),
        .S_AXI_BVALID(S_AXI_BVALID),   .S_AXI_BREADY(S_AXI_BREADY),
        .S_AXI_ARADDR(S_AXI_ARADDR),   .S_AXI_ARVALID(S_AXI_ARVALID),
        .S_AXI_ARREADY(S_AXI_ARREADY), .S_AXI_RDATA(S_AXI_RDATA),
        .S_AXI_RRESP(S_AXI_RRESP),     .S_AXI_RVALID(S_AXI_RVALID),
        .S_AXI_RREADY(S_AXI_RREADY),
        .image_count(image_count), .pixel_bank(pixel_bank),
        .row_sel(row_sel), .go_pulse(go_pulse),
        .audit_read_data(audit_read_data), .audit_count(audit_count),
        .audit_select(audit_select), .audit_index(audit_index));
endmodule
