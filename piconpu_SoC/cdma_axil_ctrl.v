/*
 * AXI-Lite 控制器 for AXI CDMA
 * 寄存器映射:
 * 0x00: 源地址 (SRC_ADDR)
 * 0x04: 目的地址 (DST_ADDR)
 * 0x08: 传输字节长度 (TRANSFER_LEN)
 * 0x0C: 启动触发器 (START_CTRL) - 写入任意非零值触发 DMA 搬运
 * C语言执行操作时，需要先写入源地址、目的地址和传输长度，最后写入任意非零值到 0x0C 以触发 DMA 操作。
 */

`timescale 1ns / 1ps

module cdma_axil_ctrl #
(
    parameter AXI_ADDR_WIDTH = 32,
    parameter LEN_WIDTH = 20
)
(
    input  wire                       clk,
    input  wire                       rst,

    // AXI-Lite Slave Interface (连接到 CPU / Crossbar)
    input  wire [31:0]                s_axil_awaddr,
    input  wire [2:0]                 s_axil_awprot,
    input  wire                       s_axil_awvalid,
    output wire                       s_axil_awready,
    input  wire [31:0]                s_axil_wdata,
    input  wire [3:0]                 s_axil_wstrb,
    input  wire                       s_axil_wvalid,
    output wire                       s_axil_wready,
    output wire [1:0]                 s_axil_bresp,
    output wire                       s_axil_bvalid,
    input  wire                       s_axil_bready,
    input  wire [31:0]                s_axil_araddr,
    input  wire [2:0]                 s_axil_arprot,
    input  wire                       s_axil_arvalid,
    output wire                       s_axil_arready,
    output wire [31:0]                s_axil_rdata,
    output wire [1:0]                 s_axil_rresp,
    output wire                       s_axil_rvalid,
    input  wire                       s_axil_rready,

    // AXI Stream Descriptor Master Interface (连接到 axi_cdma.v)
    output wire [AXI_ADDR_WIDTH-1:0]  m_axis_desc_read_addr,
    output wire [AXI_ADDR_WIDTH-1:0]  m_axis_desc_write_addr,
    output wire [LEN_WIDTH-1:0]       m_axis_desc_len,
    output wire [7:0]                 m_axis_desc_tag, // Tag 默认置0即可
    output wire                       m_axis_desc_valid,
    input  wire                       m_axis_desc_ready,

    // AXI Stream descriptor status output
    input  wire [7:0]                 s_axis_desc_status_tag,
    input  wire [3:0]                 s_axis_desc_status_error,
    input  wire                       s_axis_desc_status_valid
);

    // --- 内部寄存器定义 ---
    reg [31:0] reg_src_addr;
    reg [31:0] reg_dst_addr;
    reg [31:0] reg_len;

    reg [31:0] pending_awaddr;
    reg [31:0] pending_wdata;
    reg        aw_hs_reg;
    reg        w_hs_reg;
    
    // --- 握手状态控制 ---
    reg bvalid_reg;
    reg arready_reg;
    reg rvalid_reg;
    reg [31:0] rdata_reg;

    reg desc_valid_reg;

    // --- 输出引脚连线 ---
    assign s_axil_awready = !aw_hs_reg && !bvalid_reg;
    assign s_axil_wready  = !w_hs_reg && !bvalid_reg;
    assign s_axil_bresp   = 2'b00; // OKAY
    assign s_axil_bvalid  = bvalid_reg;

    assign s_axil_arready = arready_reg;
    assign s_axil_rdata   = rdata_reg;
    assign s_axil_rresp   = 2'b00; // OKAY
    assign s_axil_rvalid  = rvalid_reg;

    assign m_axis_desc_read_addr  = reg_src_addr[AXI_ADDR_WIDTH-1:0];
    assign m_axis_desc_write_addr = reg_dst_addr[AXI_ADDR_WIDTH-1:0];
    assign m_axis_desc_len        = reg_len[LEN_WIDTH-1:0];
    assign m_axis_desc_tag        = 8'd0;
    assign m_axis_desc_valid      = desc_valid_reg;

    // --- 核心写操作逻辑 ---
    always @(posedge clk) begin
        if (rst) begin
            bvalid_reg     <= 1'b0;
            desc_valid_reg <= 1'b0;
            reg_src_addr   <= 32'd0;
            reg_dst_addr   <= 32'd0;
            reg_len        <= 32'd0;
            pending_awaddr <= 32'd0;
            pending_wdata  <= 32'd0;
            aw_hs_reg      <= 1'b0;
            w_hs_reg       <= 1'b0;
        end else begin
            // 收集 AW 地址
            if (s_axil_awvalid && !aw_hs_reg && !bvalid_reg) begin
                aw_hs_reg      <= 1'b1;
                pending_awaddr <= s_axil_awaddr;
            end

            // 收集 W 数据
            if (s_axil_wvalid && !w_hs_reg && !bvalid_reg) begin
                w_hs_reg      <= 1'b1;
                pending_wdata <= s_axil_wdata;
            end

            // 如果 AW/W 均已经完成握手，则执行写操作并给出 BVALID
            if (aw_hs_reg && w_hs_reg && !bvalid_reg) begin
                case (pending_awaddr[7:0])
                    8'h00: reg_src_addr <= pending_wdata;
                    8'h04: reg_dst_addr <= pending_wdata;
                    8'h08: reg_len      <= pending_wdata;
                    8'h0C: begin
                        if (pending_wdata != 32'd0) begin
                            desc_valid_reg <= 1'b1;
                        end
                    end
                    default: ;
                endcase

                bvalid_reg <= 1'b1;
                aw_hs_reg  <= 1'b0;
                w_hs_reg   <= 1'b0;
            end

            // CDMA 描述符被接受后清除 desc_valid，避免重复发射
            if (desc_valid_reg && m_axis_desc_ready) begin
                desc_valid_reg <= 1'b0;
            end

            // B 通道完成后释放 bvalid
            if (bvalid_reg && s_axil_bready) begin
                bvalid_reg <= 1'b0;
            end
        end
    end

    // --- 核心读操作逻辑 (支持 CPU 读回配置以供 Debug) ---
    always @(posedge clk) begin
        if (rst) begin
            arready_reg <= 1'b0;
            rvalid_reg  <= 1'b0;
            rdata_reg   <= 32'd0;
        end else begin
            if (s_axil_arvalid && !arready_reg && !rvalid_reg) begin
                arready_reg <= 1'b1;
                rvalid_reg  <= 1'b1;
                case (s_axil_araddr[7:0])
                    8'h00: rdata_reg <= reg_src_addr;
                    8'h04: rdata_reg <= reg_dst_addr;
                    8'h08: rdata_reg <= reg_len;
                    8'h0C: rdata_reg <= {31'd0, desc_valid_reg}; // 读取状态：1表示正在等待发射
                    default: rdata_reg <= 32'hDEADBEEF;
                endcase
            end else begin
                arready_reg <= 1'b0;
                if (s_axil_rready && rvalid_reg) begin
                    rvalid_reg <= 1'b0;
                end
            end
        end
    end

endmodule