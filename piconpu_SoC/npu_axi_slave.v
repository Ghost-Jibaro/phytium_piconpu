`timescale 1ns / 1ps

/*
 * NPU AXI4 Slave 接口路由器
 * 作用: 接收 AXI4 Full 协议请求，根据地址将数据路由至内部三大 Buffer 及控制寄存器
 * 地址映射:
 * [15:12] == 4'h0 : RegFile      (0x5000_0000)
 * [15:12] == 4'h1 : Weight Buffer(0x5001_0000)
 * [15:12] == 4'h2 : Input Buffer (0x5002_0000)
 * [15:12] == 4'h3 : Output Buffer(0x5003_0000)
 */

module npu_axi_slave #(
    parameter C_S_AXI_ID_WIDTH   = 8,
    parameter C_S_AXI_DATA_WIDTH = 32,
    parameter C_S_AXI_ADDR_WIDTH = 32,
    parameter C_S_AXI_STRB_WIDTH = (C_S_AXI_DATA_WIDTH/8)
)(
    input  wire                               clk,
    input  wire                               rst,

    // ================= AXI4 Slave 接口 =================
    //未使用*_size,*_len,*_burst信号
    // 写地址通道 (AW)
    input  wire [C_S_AXI_ID_WIDTH-1:0]        s_axi_awid,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]      s_axi_awaddr,
    input  wire [7:0]                         s_axi_awlen,
    input  wire [2:0]                         s_axi_awsize,
    input  wire [1:0]                         s_axi_awburst,//默认2'b01递增突发模式
    input  wire                               s_axi_awvalid,
    output wire                               s_axi_awready,
    // 写数据通道 (W)
    input  wire [C_S_AXI_DATA_WIDTH-1:0]      s_axi_wdata,
    input  wire [C_S_AXI_STRB_WIDTH-1:0]      s_axi_wstrb,//默认写掩码为4'b1111，即全部写入
    input  wire                               s_axi_wlast,
    input  wire                               s_axi_wvalid,
    output wire                               s_axi_wready,
    // 写响应通道 (B)
    output wire [C_S_AXI_ID_WIDTH-1:0]        s_axi_bid,
    output wire [1:0]                         s_axi_bresp,
    output wire                               s_axi_bvalid,
    input  wire                               s_axi_bready,
    // 读地址通道 (AR)
    input  wire [C_S_AXI_ID_WIDTH-1:0]        s_axi_arid,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]      s_axi_araddr,
    input  wire [7:0]                         s_axi_arlen,
    input  wire [2:0]                         s_axi_arsize,
    input  wire [1:0]                         s_axi_arburst,//默认2'b01递增突发模式
    input  wire                               s_axi_arvalid,
    output wire                               s_axi_arready,
    // 读数据通道 (R)
    output wire [C_S_AXI_ID_WIDTH-1:0]        s_axi_rid,
    output wire [C_S_AXI_DATA_WIDTH-1:0]      s_axi_rdata,
    output wire [1:0]                         s_axi_rresp,
    output wire                               s_axi_rlast,
    output wire                               s_axi_rvalid,
    input  wire                               s_axi_rready,

    // ================= 内部 SRAM/寄存器 接口 =================
    // 1. RegFile (控制寄存器 4KB)
    output wire                               reg_we,
    output wire [9:0]                         reg_addr,  // Word address (10-bit for 4KB)
    output wire [31:0]                        reg_wdata,
    input  wire [31:0]                        reg_rdata,
    
    // 2. Weight Buffer (权重仓 4KB)
    output wire [15:0]                        weight_we_bus,
    output wire [9:0]                         weight_addr,
    output wire [31:0]                        weight_wdata,
    input  wire [31:0]                        weight_rdata,
    
    // 3. Input Buffer (特征仓 4KB)
    output wire                               input_we,
    output wire [13:0]                        input_addr,
    output wire [31:0]                        input_wdata,
    input  wire [31:0]                        input_rdata,
    
    // 4. Output Buffer (输出仓 4KB)
    output wire [15:0]                        output_we_bus, // AXI 通常不写输出仓，但预留端口
    output wire [9:0]                         output_addr,
    // output wire [31:0]                        output_wdata,
    input  wire [16*32-1:0]                   output_rdata_flat,

    output reg  [9:0]                         weight_start_addr,
    output reg  [11:0]                         input_start_addr
    // output reg  [9:0]                         output_start_addr
);

    // ========================================================
    // 写通道状态机 (Write FSM)
    // ========================================================
    localparam W_IDLE  = 2'd0;
    localparam W_BURST = 2'd1;
    localparam W_RESP  = 2'd2;

    reg [1:0] w_state, w_next;
    reg [C_S_AXI_ADDR_WIDTH-1:0] r_awaddr;
    reg [C_S_AXI_ID_WIDTH-1:0]   r_awid;
    reg [C_S_AXI_ADDR_WIDTH-1:0] start_addr;

    assign s_axi_awready = (w_state == W_IDLE);
    assign s_axi_wready  = (w_state == W_BURST);
    assign s_axi_bvalid  = (w_state == W_RESP);
    assign s_axi_bresp   = 2'b00; // OKAY
    assign s_axi_bid     = r_awid;

    always @(posedge clk) begin
        if (rst) begin
            w_state <= W_IDLE;
            r_awaddr <= 0;
            r_awid <= 0;
        end else begin
            case (w_state)
                W_IDLE: begin
                    if (s_axi_awvalid) begin
                        r_awaddr <= s_axi_awaddr;
                        start_addr <= s_axi_awaddr;
                        r_awid   <= s_axi_awid;
                        w_state  <= W_BURST;
                    end
                end
                W_BURST: begin
                    if (s_axi_wvalid && s_axi_wready) begin
                        // 每次握手成功，地址自动加 4 (INCR 突发模式)
                        r_awaddr <= r_awaddr + 4;
                        if (s_axi_wlast) begin
                            w_state <= W_RESP;
                        end
                    end
                end
                W_RESP: begin
                    if (s_axi_bready && s_axi_bvalid) begin
                        w_state <= W_IDLE;
                    end
                end
            endcase
        end
    end

    // ================= 写数据地址路由译码 =================
    wire [3:0] w_region = r_awaddr[19:16]; // 提取地址区块
    wire [3:0] w_tile_id = r_awaddr[15:12]; // 提取子区: 0~15 对应 16 个 Tile
    wire [13:0] w_word_addr = r_awaddr[15:2]; // 提取 4 字节对齐的字地址，可以修改，将input与output地址扩大

    // 只有在 W_BURST 状态且握手成功时，才产生写使能
    wire w_handshake = (w_state == W_BURST) && s_axi_wvalid && s_axi_wready;

    assign reg_we       = w_handshake && (w_region == 4'h0);
    // 只有当大区是 4'h1 时，对应的 w_tile_id 那一位才会拉高
    assign weight_we_bus = (w_handshake && (w_region == 4'h1)) ? (16'h0001 << w_tile_id) : 16'h0000;
    assign input_we     = w_handshake && (w_region == 4'h2);

    assign reg_wdata    = s_axi_wdata;
    assign weight_wdata = s_axi_wdata;
    assign input_wdata  = s_axi_wdata;
    // assign output_wdata = s_axi_wdata;

    assign reg_addr     = w_word_addr[9:0];
    assign weight_addr  = w_word_addr[9:0];
    assign input_addr   = w_word_addr;
    // assign output_addr  = w_word_addr;

    always @(posedge clk) begin
        if (rst) begin
            
        end
        else begin
            case (w_region)
                // 4'h0:reg_start_addr <= start_addr[11:2];
                4'h1:weight_start_addr <= start_addr[11:2];
                4'h2:input_start_addr <= start_addr[13:2];
                // 4'h3:output_start_addr <= start_addr[11:2];
                default:begin
                    // reg_start_addr <= 10'b0;
                    weight_start_addr <= 10'b0;
                    input_start_addr <= 12'b0;
                    // output_start_addr <= 10'b0;
                end
            endcase
        end
    end

    // ========================================================
    // 读通道状态机 (Read FSM)
    // 对于output，C程序读地址需要比初始写地址大5位，即12'd16×16=12'd515=12'h200
    // ========================================================
    localparam R_IDLE  = 2'd0;
    localparam R_WAIT  = 2'd1;
    localparam R_PREFETCH = 2'd2;
    localparam R_VALID = 2'd3;

    reg [1:0] r_state;
    reg [C_S_AXI_ADDR_WIDTH-1:0] r_araddr;
    reg [C_S_AXI_ID_WIDTH-1:0]   r_arid;
    reg [7:0]                    r_arlen;
    reg [7:0]                    r_beat_cnt;
    reg [31:0]                   prefetch_rdata; // 预取数据寄存器

    assign s_axi_arready = (r_state == R_IDLE);
    assign s_axi_rvalid  = (r_state == R_VALID);
    assign s_axi_rresp   = 2'b00; // OKAY
    assign s_axi_rid     = r_arid;
    assign s_axi_rlast   = (r_state == R_VALID) && (r_beat_cnt == r_arlen);

    always @(posedge clk) begin
        if (rst) begin
            r_state    <= R_IDLE;
            r_araddr   <= 0;
            r_arid     <= 0;
            r_arlen    <= 0;
            r_beat_cnt <= 0;
            prefetch_rdata <= 32'b0;
        end else begin
            case (r_state)
                R_IDLE: begin
                    prefetch_rdata <= 32'b0;
                    if (s_axi_arvalid) begin
                        r_araddr   <= s_axi_araddr;
                        r_arid     <= s_axi_arid;
                        r_arlen    <= s_axi_arlen;
                        r_beat_cnt <= 0;
                        r_state    <= R_WAIT;
                    end
                end
                R_WAIT: begin
                    // 等待 1 个时钟周期，让 SRAM 把数据读出来
                    r_state <= R_PREFETCH;
                end
                R_PREFETCH: begin
                    prefetch_rdata <= read_data_mux; // 预取数据，准备在 R_VALID 状态输出
                    r_araddr   <= r_araddr + 4; // 地址加4，准备读下一个
                    r_state <= R_VALID;
                end
                R_VALID: begin
                    if (s_axi_rready && s_axi_rvalid) begin
                        if (r_beat_cnt == r_arlen) begin
                            r_state <= R_IDLE; // 突发结束
                        end else begin
                            r_beat_cnt <= r_beat_cnt + 1;
                            r_araddr   <= r_araddr + 4; // 地址加4，准备读下一个
                            // r_state    <= R_WAIT;       // 回到等待状态取数据
                        end
                    end
                end
            endcase
        end
    end

    // ================= 读数据地址路由与多路选择 =================
    wire [3:0] r_region    = r_araddr[19:16];
    wire [3:0] r_tile_id   = r_araddr[15:12];
    wire [9:0] r_word_addr = r_araddr[11:2];

    wire r_handshake = (r_state == R_VALID) && s_axi_rvalid && s_axi_rready;
    
    assign output_we_bus = ((r_handshake && (r_region == 4'h3)) || r_state == R_WAIT) ? (16'h0001 << r_tile_id) : 16'h0000;

    assign output_addr  = r_word_addr;

    // SRAM 读地址可以直接使用当前锁存的读地址
    // 写端口和读端口在简单的 Dual-Port RAM 中可以共用同一根 addr 线（这里为简洁做了复用，外部例化需根据 WE 区分）
    // 为了物理上的绝对隔离， Buffer A 端口需要用 Mux 处理读写地址：
    
    reg [31:0] read_data_mux;
    always @(*) begin
        case (r_region)
            4'h0: read_data_mux = reg_rdata;
            4'h1: read_data_mux = weight_rdata;
            4'h2: read_data_mux = input_rdata;
            4'h3: begin
                case (r_tile_id)
                    4'd0:  read_data_mux = output_rdata_flat[31:0];
                    4'd1:  read_data_mux = output_rdata_flat[63:32];
                    4'd2:  read_data_mux = output_rdata_flat[95:64];
                    4'd3:  read_data_mux = output_rdata_flat[127:96];
                    4'd4:  read_data_mux = output_rdata_flat[159:128];
                    4'd5:  read_data_mux = output_rdata_flat[191:160];
                    4'd6:  read_data_mux = output_rdata_flat[223:192];
                    4'd7:  read_data_mux = output_rdata_flat[255:224];
                    4'd8:  read_data_mux = output_rdata_flat[287:256];
                    4'd9:  read_data_mux = output_rdata_flat[319:288];
                    4'd10: read_data_mux = output_rdata_flat[351:320];
                    4'd11: read_data_mux = output_rdata_flat[383:352];
                    4'd12: read_data_mux = output_rdata_flat[415:384];
                    4'd13: read_data_mux = output_rdata_flat[447:416];
                    4'd14: read_data_mux = output_rdata_flat[479:448];
                    4'd15: read_data_mux = output_rdata_flat[511:480];
                    default: read_data_mux = 32'hDEADBEEF;
                endcase
            end
            default: read_data_mux = 32'hDEADBEEF; // 防错标志
        endcase
    end

    assign s_axi_rdata = (r_beat_cnt == 0) ? prefetch_rdata : read_data_mux;

    // ========================================================
    // AXI 事务带宽利用率监测 (Transaction PerfMon)
    // ========================================================
    reg        in_transaction;
    reg [31:0] tx_total_cycles; // 事务总周期数
    reg [31:0] tx_valid_beats;  // 有效数据周期数

    always @(posedge clk) begin
        if (rst) begin
            in_transaction  <= 1'b0;
            tx_total_cycles <= 32'd0;
            tx_valid_beats  <= 32'd0;
        end else begin
            // 事务起点：写地址握手成功
            if (s_axi_awvalid && s_axi_awready) begin
                in_transaction <= 1'b1;
            end
            // 事务终点：写响应握手成功
            else if (s_axi_bvalid && s_axi_bready) begin
                in_transaction <= 1'b0;
            end

            // 只要在事务中，或者正在发起事务，总周期就开始累加
            if (in_transaction || (s_axi_awvalid && s_axi_awready)) begin
                tx_total_cycles <= tx_total_cycles + 1;
                
                // 只有在 WVALID 和 WREADY 都为 1 时，才是有效数据传输
                if (s_axi_wvalid && s_axi_wready) begin
                    tx_valid_beats <= tx_valid_beats + 1;
                end
            end            
        end
    end

endmodule