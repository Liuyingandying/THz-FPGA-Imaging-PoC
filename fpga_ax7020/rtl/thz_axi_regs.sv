// ============================================================================
// thz_axi_regs.sv — 极简 AXI4-Lite 从机寄存器组(PS 读取 PL 成像帧的窗口)
//
// 寄存器映射(字地址,全 32-bit):
//   0x00 ID          RO  32'h5448_5A31 ("THZ1"),固件版本识别
//   0x04 FRAME_COUNT RO  已完成的输出帧计数(复位后从 0 递增)
//   0x08 STATUS      RO  bit0: frame_count!=0;bit16..23: NUM_PIXELS
//   0x0C SCRATCH     RW  读写自检用
//   0x10 + 4*i       RO  PIXEL[i](i=0..31,行主序,bit15:0 有效)
//
// 协议实现:AXI4-Lite,写通道 AW/W 互不阻塞、单笔未决;读通道严格单笔未决
// (上一笔 R 未被接受前拒收新 AR),读数据一级寄存,RESP 恒为 OKAY。
// 端口命名遵循 IP Integrator module reference 的接口推断约定
// (ACLK / ARESETN / S_AXI_*)。
//
// 本模块仅服务第一阶段"PS 搬运"数据通道,不触碰 thz_imaging_top 处理管线。
// ============================================================================
module thz_axi_regs #(
    parameter integer NUM_PIXELS = 32
)(
    input  wire        ACLK,
    input  wire        ARESETN,
    // 写地址通道
    input  wire [31:0] S_AXI_AWADDR,
    input  wire        S_AXI_AWVALID,
    output wire        S_AXI_AWREADY,
    // 写数据通道
    input  wire [31:0] S_AXI_WDATA,
    input  wire [3:0]  S_AXI_WSTRB,
    input  wire        S_AXI_WVALID,
    output wire        S_AXI_WREADY,
    // 写响应通道
    output wire [1:0]  S_AXI_BRESP,
    output wire        S_AXI_BVALID,
    input  wire        S_AXI_BREADY,
    // 读地址通道
    input  wire [31:0] S_AXI_ARADDR,
    input  wire        S_AXI_ARVALID,
    output wire        S_AXI_ARREADY,
    // 读数据通道
    output wire [31:0] S_AXI_RDATA,
    output wire [1:0]  S_AXI_RRESP,
    output wire        S_AXI_RVALID,
    input  wire        S_AXI_RREADY,
    // 用户侧(来自 thz_board_top 捕获/发布逻辑)
    input  wire [31:0]               frame_count,
    input  wire [NUM_PIXELS*16-1:0]  pixel_bank
);
    localparam [31:0] HW_ID = 32'h5448_5A31;

    // ---------------- 写通道 ----------------
    reg         aw_pend;
    reg  [31:0] awaddr_q;
    reg         w_pend;
    reg  [31:0] wdata_q;
    reg         b_pend;
    reg  [31:0] scratch;

    assign S_AXI_AWREADY = ~aw_pend;
    assign S_AXI_WREADY  = ~w_pend;
    assign S_AXI_BRESP   = 2'b00;
    assign S_AXI_BVALID  = b_pend;

    always @(posedge ACLK) begin
        if (!ARESETN) begin
            aw_pend <= 1'b0; w_pend <= 1'b0; b_pend <= 1'b0;
            awaddr_q <= 32'd0; wdata_q <= 32'd0; scratch <= 32'd0;
        end else begin
            if (S_AXI_AWVALID && S_AXI_AWREADY) begin
                aw_pend  <= 1'b1;
                awaddr_q <= S_AXI_AWADDR;
            end
            if (S_AXI_WVALID && S_AXI_WREADY) begin
                w_pend  <= 1'b1;
                wdata_q <= S_AXI_WDATA;
            end
            if (!b_pend && aw_pend && w_pend) begin
                b_pend <= 1'b1;                       // 两笔齐 -> 组帧写响应
                if (awaddr_q[7:2] == 6'h3)            // 0x0C SCRATCH
                    scratch <= wdata_q;
                aw_pend <= 1'b0;                      // 其余寄存器只读,忽略
                w_pend  <= 1'b0;
            end else if (b_pend && S_AXI_BREADY) begin
                b_pend <= 1'b0;
            end
        end
    end

    // ---------------- 读通道(单笔未决) ----------------
    reg         ar_pend;      // AR 已锁存,待发出 R
    reg         r_out;        // R 正在总线上,等待 RREADY
    reg  [31:0] araddr_q;
    reg  [31:0] rdata_q;

    assign S_AXI_ARREADY = ~ar_pend & ~r_out;
    assign S_AXI_RVALID  = r_out;
    assign S_AXI_RDATA   = rdata_q;
    assign S_AXI_RRESP   = 2'b00;

    wire [5:0] word = araddr_q[7:2];

    // 32:1 像素选择(16-bit,综合为普通 mux)
    reg [15:0] px_sel;
    integer k;
    always @* begin
        px_sel = 16'd0;
        for (k = 0; k < NUM_PIXELS; k = k + 1)
            if (word == 4 + k) px_sel = pixel_bank[k*16 +: 16];
    end

    always @(posedge ACLK) begin
        if (!ARESETN) begin
            ar_pend <= 1'b0; r_out <= 1'b0;
            araddr_q <= 32'd0; rdata_q <= 32'd0;
        end else begin
            if (S_AXI_ARVALID && S_AXI_ARREADY) begin
                ar_pend  <= 1'b1;
                araddr_q <= S_AXI_ARADDR;
            end else if (ar_pend) begin
                ar_pend <= 1'b0;
                r_out   <= 1'b1;
                case (word)
                    6'd0:     rdata_q <= HW_ID;
                    6'd1:     rdata_q <= frame_count;
                    6'd2:     rdata_q <= {8'd0, 8'd32, 15'd0, (frame_count != 32'd0)};
                    6'd3:     rdata_q <= scratch;
                    default:  rdata_q <= {16'd0, px_sel};
                endcase
            end else if (r_out && S_AXI_RREADY) begin
                r_out <= 1'b0;
            end
        end
    end
endmodule
