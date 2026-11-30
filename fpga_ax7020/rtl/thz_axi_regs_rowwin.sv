// ============================================================================
// thz_axi_regs_rowwin.sv — AXI4-Lite 从机寄存器组(2×(8×32) 行窗口版)
//
// 寄存器映射(字地址,全 32-bit):
//   0x00 ID          RO  32'h5448_5A32 ("THZ2")
//   0x04 IMAGE_COUNT RO  已发布图像数(GO 单发模式下每写一次 GO 至多 +1)
//   0x08 STATUS      RO  bit0: count!=0;bit[23:16]=像素数 512
//   0x0C ROWSEL      RW  行窗口选择(0..15):0x20.. 的 32 像素 = 该行
//   0x10 GO          WO  写任意值 → 触发一次图像捕获(单发)
//   0x20 + 4*i       RO  PIXEL[i] (i=0..31,所选行,bit15:0 有效)
//
// 协议实现沿用 thz_axi_regs.sv(单笔未决,RESP=OKAY),仅寄存器语义扩展。
// ============================================================================
module thz_axi_regs_rowwin #(
    parameter integer NUM_ROWS = 16,
    parameter integer AUDIT_ENABLE = 0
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
    input  wire        S_AXI_RREADY,
    // 用户侧
    input  wire [31:0]        image_count,
    input  wire [32*16-1:0]   pixel_bank,     // 当前 ROWSEL 行的 32 像素
    output wire [3:0]         row_sel,
    output wire               go_pulse,
    input  wire [31:0]         audit_read_data,
    input  wire [31:0]         audit_count,
    output wire [3:0]          audit_select,
    output wire [10:0]         audit_index
);
    localparam [31:0] HW_ID = 32'h5448_5A32;

    // ---------------- 写通道 ----------------
    reg         aw_pend;
    reg  [31:0] awaddr_q;
    reg         w_pend;
    reg  [31:0] wdata_q;
    reg         b_pend;
    reg  [3:0]  rowsel_q;
    reg         go_q;
    reg [3:0] audit_select_q;
    reg [10:0] audit_index_q;
    assign audit_select = audit_select_q;
    assign audit_index = audit_index_q;

    assign S_AXI_AWREADY = ~aw_pend;
    assign S_AXI_WREADY  = ~w_pend;
    assign S_AXI_BRESP   = 2'b00;
    assign S_AXI_BVALID  = b_pend;
    assign row_sel       = rowsel_q;
    assign go_pulse      = go_q;

    always @(posedge ACLK) begin
        if (!ARESETN) begin
            aw_pend <= 1'b0; w_pend <= 1'b0; b_pend <= 1'b0;
            awaddr_q <= 32'd0; wdata_q <= 32'd0;
            rowsel_q <= 4'd0; go_q <= 1'b0;
            audit_select_q <= 4'd0; audit_index_q <= 11'd0;
        end else begin
            go_q <= 1'b0;                              // GO 为单拍脉冲
            if (S_AXI_AWVALID && S_AXI_AWREADY) begin
                aw_pend  <= 1'b1;
                awaddr_q <= S_AXI_AWADDR;
            end
            if (S_AXI_WVALID && S_AXI_WREADY) begin
                w_pend  <= 1'b1;
                wdata_q <= S_AXI_WDATA;
            end
            if (!b_pend && aw_pend && w_pend) begin
                b_pend <= 1'b1;
                case (awaddr_q[7:2])
                    6'h3: rowsel_q <= wdata_q[3:0];    // 0x0C ROWSEL
                    6'h4: go_q     <= 1'b1;            // 0x10 GO
                    6'h28: if (AUDIT_ENABLE) audit_select_q <= wdata_q[3:0];
                    6'h29: if (AUDIT_ENABLE) audit_index_q <= wdata_q[10:0];
                    default: ;                          // 其余只读
                endcase
                aw_pend <= 1'b0;
                w_pend  <= 1'b0;
            end else if (b_pend && S_AXI_BREADY) begin
                b_pend <= 1'b0;
            end
        end
    end

    // ---------------- 读通道 ----------------
    reg         ar_pend;
    reg         r_out;
    reg  [31:0] araddr_q;
    reg  [31:0] rdata_q;

    assign S_AXI_ARREADY = ~ar_pend & ~r_out;
    assign S_AXI_RVALID  = r_out;
    assign S_AXI_RDATA   = rdata_q;
    assign S_AXI_RRESP   = 2'b00;

    wire [5:0] word = araddr_q[7:2];

    reg [15:0] px_sel;
    integer k;
    always @* begin
        px_sel = 16'd0;
        for (k = 0; k < 32; k = k + 1)
            if (word == 8 + k) px_sel = pixel_bank[k*16 +: 16];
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
                    6'd1:     rdata_q <= image_count;
                    6'd2:     rdata_q <= {8'd0, 8'd16, 15'd0, (image_count != 32'd0)};
                    6'd3:     rdata_q <= {28'd0, rowsel_q};
                    6'd4:     rdata_q <= 32'd0;
                    6'h28:    rdata_q <= AUDIT_ENABLE ? {28'd0,audit_select_q} : 32'd0;
                    6'h29:    rdata_q <= AUDIT_ENABLE ? {21'd0,audit_index_q} : 32'd0;
                    6'h2a:    rdata_q <= AUDIT_ENABLE ? audit_read_data : 32'd0;
                    6'h2b:    rdata_q <= AUDIT_ENABLE ? audit_count : 32'd0;
                    default:  rdata_q <= {16'd0, px_sel};
                endcase
            end else if (r_out && S_AXI_RREADY) begin
                r_out <= 1'b0;
            end
        end
    end
endmodule
