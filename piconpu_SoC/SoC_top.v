// This is free and unencumbered software released into the public domain.
//
// Anyone is free to copy, modify, publish, use, compile, sell, or
// distribute this software, either in source code form or as a compiled
// binary, for any purpose, commercial or non-commercial, and by any
// means.

`timescale 1 ns / 100 ps
// `include "../axi_rtl/axi_ram.v"

`ifndef VERILATOR
module testbench #(
	parameter AXI_TEST = 0,
	parameter VERBOSE = 0
);
	reg clk = 1;
	reg resetn = 0;
	wire trap;

	always #2.5 clk = ~clk;

	initial begin
		repeat (100) @(posedge clk);
		resetn <= 1;
	end

	initial begin
		if ($test$plusargs("vcd")) begin
			$dumpfile("testbench.vcd");
			$dumpvars(0, testbench);
		end
		repeat (20000000) @(posedge clk);
		$display("TIMEOUT");
		$finish;
	end

	wire trace_valid;
	wire [35:0] trace_data;
	integer trace_file;

	initial begin
		if ($test$plusargs("trace")) begin
			trace_file = $fopen("testbench.trace", "w");
			repeat (10) @(posedge clk);
			while (!trap) begin
				@(posedge clk);
				if (trace_valid)
					$fwrite(trace_file, "%x\n", trace_data);
			end
			$fclose(trace_file);
			$display("Finished writing testbench.trace.");
		end
	end

	SoC_wrapper #(
		.AXI_TEST (AXI_TEST),
		.VERBOSE  (VERBOSE)
	) top (
		.clk(clk),
		.resetn(resetn),
		.trap(trap),
		.trace_valid(trace_valid),
		.trace_data(trace_data)
	);
endmodule
`endif

module SoC_wrapper #(
	parameter AXI_TEST = 0,
	parameter VERBOSE = 0
) (
	input clk,
	input resetn,
	output trap,
	output trace_valid,
	output [35:0] trace_data
);
	wire tests_passed;
	reg [31:0] irq = 0;

	reg [15:0] count_cycle = 0;
	always @(posedge clk) count_cycle <= resetn ? count_cycle + 1 : 0;

	always @* begin
		irq = 0;
		irq[4] = &count_cycle[12:0];
		irq[5] = &count_cycle[15:0];
	end

	wire        mem_axi_awvalid;
	wire        mem_axi_awready;
	wire [31:0] mem_axi_awaddr;
	wire [ 2:0] mem_axi_awprot;

	wire        mem_axi_wvalid;
	wire        mem_axi_wready;
	wire [31:0] mem_axi_wdata;
	wire [ 3:0] mem_axi_wstrb;

	wire        mem_axi_bvalid;
	wire        mem_axi_bready;

	wire        mem_axi_arvalid;
	wire        mem_axi_arready;
	wire [31:0] mem_axi_araddr;
	wire [ 2:0] mem_axi_arprot;

	wire        mem_axi_rvalid;
	wire        mem_axi_rready;
	wire [31:0] mem_axi_rdata;

	picorv32_axi #(
`ifndef SYNTH_TEST
`ifdef SP_TEST
		.ENABLE_REGS_DUALPORT(0),
`endif
`ifdef COMPRESSED_ISA
		.COMPRESSED_ISA(1),
`endif
		.ENABLE_MUL(1),
		.ENABLE_DIV(1),
		.ENABLE_IRQ(1),
		.ENABLE_TRACE(1)
`endif
	) uut (
		.clk            (clk            ),
		.resetn         (resetn         ),
		.trap           (trap           ),
		.mem_axi_awvalid(mem_axi_awvalid),
		.mem_axi_awready(mem_axi_awready),
		.mem_axi_awaddr (mem_axi_awaddr ),
		.mem_axi_awprot (mem_axi_awprot ),
		.mem_axi_wvalid (mem_axi_wvalid ),
		.mem_axi_wready (mem_axi_wready ),
		.mem_axi_wdata  (mem_axi_wdata  ),
		.mem_axi_wstrb  (mem_axi_wstrb  ),
		.mem_axi_bvalid (mem_axi_bvalid ),
		.mem_axi_bready (mem_axi_bready ),
		.mem_axi_arvalid(mem_axi_arvalid),
		.mem_axi_arready(mem_axi_arready),
		.mem_axi_araddr (mem_axi_araddr ),
		.mem_axi_arprot (mem_axi_arprot ),
		.mem_axi_rvalid (mem_axi_rvalid ),
		.mem_axi_rready (mem_axi_rready ),
		.mem_axi_rdata  (mem_axi_rdata  ),
		.irq            (irq            ),
`ifdef RISCV_FORMAL
		.rvfi_valid     (rvfi_valid     ),
		.rvfi_order     (rvfi_order     ),
		.rvfi_insn      (rvfi_insn      ),
		.rvfi_trap      (rvfi_trap      ),
		.rvfi_halt      (rvfi_halt      ),
		.rvfi_intr      (rvfi_intr      ),
		.rvfi_rs1_addr  (rvfi_rs1_addr  ),
		.rvfi_rs2_addr  (rvfi_rs2_addr  ),
		.rvfi_rs1_rdata (rvfi_rs1_rdata ),
		.rvfi_rs2_rdata (rvfi_rs2_rdata ),
		.rvfi_rd_addr   (rvfi_rd_addr   ),
		.rvfi_rd_wdata  (rvfi_rd_wdata  ),
		.rvfi_pc_rdata  (rvfi_pc_rdata  ),
		.rvfi_pc_wdata  (rvfi_pc_wdata  ),
		.rvfi_mem_addr  (rvfi_mem_addr  ),
		.rvfi_mem_rmask (rvfi_mem_rmask ),
		.rvfi_mem_wmask (rvfi_mem_wmask ),
		.rvfi_mem_rdata (rvfi_mem_rdata ),
		.rvfi_mem_wdata (rvfi_mem_wdata ),
`endif
		.trace_valid    (trace_valid    ),
		.trace_data     (trace_data     )
	);

// =====================================================================
    // 仿真助手 (Simulation Snooper/Monitor)
    // 作用：旁路监听 CPU 发向 Crossbar 的 AXI 信号，实现虚拟串口打印和测试判定
    // =====================================================================
    reg tests_passed_reg = 0;
    assign tests_passed = tests_passed_reg;

    reg [31:0] latched_awaddr;
    reg        latched_addr_valid;

    // 组合逻辑：判断当前使用刚握手的地址，还是之前暂存的地址
    wire [31:0] check_addr = (mem_axi_awvalid && mem_axi_awready) ? mem_axi_awaddr : latched_awaddr;

    always @(posedge clk) begin
        if (!resetn) begin
            tests_passed_reg <= 0;
            latched_addr_valid <= 0;
            latched_awaddr <= 0;
        end else begin
            // 1. 抓取地址：当地址通道握手成功时，将地址暂存下来
            if (mem_axi_awvalid && mem_axi_awready) begin
                latched_awaddr <= mem_axi_awaddr;
                latched_addr_valid <= 1'b1;
            end
            // 2. 抓取数据：当数据通道握手成功时，进行地址判断
            if (mem_axi_wvalid && mem_axi_wready) begin
                // (虚拟串口打印机)
                if (check_addr == 32'h1000_0000) begin
                    $write("%c", mem_axi_wdata[7:0]); 
                end
                // (测试状态寄存器)
                if (check_addr == 32'h1000_1000) begin
                    if (mem_axi_wdata == 123456789) begin
                        tests_passed_reg <= 1'b1; // 触发 testbench 的 $finish
                    end
                end
                latched_addr_valid <= 1'b0; 
            end
        end
    end

// =====================================================================
    wire [7:0]  s00_axi_bid;
    wire [1:0]  s00_axi_bresp;
    wire        s00_axi_buser;
    wire [7:0]  s00_axi_rid;
    wire [1:0]  s00_axi_rresp;
    wire        s00_axi_rlast;
    wire        s00_axi_ruser;

    wire [7:0]  s01_axi_awid;
    wire [31:0] s01_axi_awaddr;
    wire [7:0]  s01_axi_awlen;
    wire [2:0]  s01_axi_awsize;
    wire [1:0]  s01_axi_awburst;
    wire        s01_axi_awlock;
    wire [3:0]  s01_axi_awcache;
    wire [2:0]  s01_axi_awprot;
    wire [3:0]  s01_axi_awqos;
    wire        s01_axi_awvalid;
    wire        s01_axi_awready;
    wire [31:0] s01_axi_wdata;
    wire [3:0]  s01_axi_wstrb;
    wire        s01_axi_wlast;
    wire        s01_axi_wvalid;
    wire        s01_axi_wready;
    wire [7:0]  s01_axi_bid;
    wire [1:0]  s01_axi_bresp;
    wire        s01_axi_buser;
    wire        s01_axi_bvalid;
    wire        s01_axi_bready;
    wire [7:0]  s01_axi_arid;
    wire [31:0] s01_axi_araddr;
    wire [7:0]  s01_axi_arlen;
    wire [2:0]  s01_axi_arsize;
    wire [1:0]  s01_axi_arburst;
    wire        s01_axi_arlock;
    wire [3:0]  s01_axi_arcache;
    wire [2:0]  s01_axi_arprot;
    wire [3:0]  s01_axi_arqos;
    wire        s01_axi_arvalid;
    wire        s01_axi_arready;
    wire [7:0]  s01_axi_rid;
    wire [31:0] s01_axi_rdata;
    wire [1:0]  s01_axi_rresp;
    wire        s01_axi_rlast;
    wire        s01_axi_ruser;
    wire        s01_axi_rvalid;
    wire        s01_axi_rready;

    wire [8:0]  m00_axi_awid;
    wire [31:0] m00_axi_awaddr;
    wire [7:0]  m00_axi_awlen;
    wire [2:0]  m00_axi_awsize;
    wire [1:0]  m00_axi_awburst;
    wire        m00_axi_awlock;
    wire [3:0]  m00_axi_awcache;
    wire [2:0]  m00_axi_awprot;
    wire [3:0]  m00_axi_awqos;
    wire [3:0]  m00_axi_awregion;
    wire        m00_axi_awuser;
    wire        m00_axi_awvalid;
    wire        m00_axi_awready;
    wire [31:0] m00_axi_wdata;
    wire [3:0]  m00_axi_wstrb;
    wire        m00_axi_wlast;
    wire        m00_axi_wuser;
    wire        m00_axi_wvalid;
    wire        m00_axi_wready;
    wire [8:0]  m00_axi_bid;
    wire [1:0]  m00_axi_bresp;
    wire        m00_axi_bvalid;
    wire        m00_axi_bready;
    wire [8:0]  m00_axi_arid;
    wire [31:0] m00_axi_araddr;
    wire [7:0]  m00_axi_arlen;
    wire [2:0]  m00_axi_arsize;
    wire [1:0]  m00_axi_arburst;
    wire        m00_axi_arlock;
    wire [3:0]  m00_axi_arcache;
    wire [2:0]  m00_axi_arprot;
    wire [3:0]  m00_axi_arqos;
    wire [3:0]  m00_axi_arregion;
    wire        m00_axi_aruser;
    wire        m00_axi_arvalid;
    wire        m00_axi_arready;
    wire [8:0]  m00_axi_rid;
    wire [31:0] m00_axi_rdata;
    wire [1:0]  m00_axi_rresp;
    wire        m00_axi_rlast;
    wire        m00_axi_rvalid;
    wire        m00_axi_rready;

    wire [8:0]  m01_axi_awid;
    wire [31:0] m01_axi_awaddr;
    wire [7:0]  m01_axi_awlen;
    wire [2:0]  m01_axi_awsize;
    wire [1:0]  m01_axi_awburst;
    wire        m01_axi_awlock;
    wire [3:0]  m01_axi_awcache;
    wire [2:0]  m01_axi_awprot;
    wire [3:0]  m01_axi_awqos;
    wire [3:0]  m01_axi_awregion;
    wire        m01_axi_awuser;
    wire        m01_axi_awvalid;
    wire        m01_axi_awready;
    wire [31:0] m01_axi_wdata;
    wire [3:0]  m01_axi_wstrb;
    wire        m01_axi_wlast;
    wire        m01_axi_wuser;
    wire        m01_axi_wvalid;
    wire        m01_axi_wready;
    wire [8:0]  m01_axi_bid;
    wire [1:0]  m01_axi_bresp;
    wire        m01_axi_bvalid;
    wire        m01_axi_bready;
    wire [8:0]  m01_axi_arid;
    wire [31:0] m01_axi_araddr;
    wire [7:0]  m01_axi_arlen;
    wire [2:0]  m01_axi_arsize;
    wire [1:0]  m01_axi_arburst;
    wire        m01_axi_arlock;
    wire [3:0]  m01_axi_arcache;
    wire [2:0]  m01_axi_arprot;
    wire [3:0]  m01_axi_arqos;
    wire [3:0]  m01_axi_arregion;
    wire        m01_axi_aruser;
    wire        m01_axi_arvalid;
    wire        m01_axi_arready;
    wire [8:0]  m01_axi_rid;
    wire [31:0] m01_axi_rdata;
    wire [1:0]  m01_axi_rresp;
    wire        m01_axi_rlast;
    wire        m01_axi_rvalid;
    wire        m01_axi_rready;

    wire [8:0]  m02_axi_awid;
    wire [31:0] m02_axi_awaddr;
    wire [7:0]  m02_axi_awlen;
    wire [2:0]  m02_axi_awsize;
    wire [1:0]  m02_axi_awburst;
    wire        m02_axi_awlock;
    wire [3:0]  m02_axi_awcache;
    wire [2:0]  m02_axi_awprot;
    wire [3:0]  m02_axi_awqos;
    wire [3:0]  m02_axi_awregion;
    wire        m02_axi_awuser;
    wire        m02_axi_awvalid;
    wire        m02_axi_awready;
    wire [31:0] m02_axi_wdata;
    wire [3:0]  m02_axi_wstrb;
    wire        m02_axi_wlast;
    wire        m02_axi_wuser;
    wire        m02_axi_wvalid;
    wire        m02_axi_wready;
    wire [8:0]  m02_axi_bid;
    wire [1:0]  m02_axi_bresp;
    wire        m02_axi_bvalid;
    wire        m02_axi_bready;
    wire [8:0]  m02_axi_arid;
    wire [31:0] m02_axi_araddr;
    wire [7:0]  m02_axi_arlen;
    wire [2:0]  m02_axi_arsize;
    wire [1:0]  m02_axi_arburst;
    wire        m02_axi_arlock;
    wire [3:0]  m02_axi_arcache;
    wire [2:0]  m02_axi_arprot;
    wire [3:0]  m02_axi_arqos;
    wire [3:0]  m02_axi_arregion;
    wire        m02_axi_aruser;
    wire        m02_axi_arvalid;
    wire        m02_axi_arready;
    wire [8:0]  m02_axi_rid;
    wire [31:0] m02_axi_rdata;
    wire [1:0]  m02_axi_rresp;
    wire        m02_axi_rlast;
    wire        m02_axi_rvalid;
    wire        m02_axi_rready;

    wire [8:0]  m03_axi_awid;
    wire [31:0] m03_axi_awaddr;
    wire [7:0]  m03_axi_awlen;
    wire [2:0]  m03_axi_awsize;
    wire [1:0]  m03_axi_awburst;
    wire        m03_axi_awlock;
    wire [3:0]  m03_axi_awcache;
    wire [2:0]  m03_axi_awprot;
    wire [3:0]  m03_axi_awqos;
    wire [3:0]  m03_axi_awregion;
    wire        m03_axi_awuser;
    wire        m03_axi_awvalid;
    wire        m03_axi_awready;
    wire [31:0] m03_axi_wdata;
    wire [3:0]  m03_axi_wstrb;
    wire        m03_axi_wlast;
    wire        m03_axi_wuser;
    wire        m03_axi_wvalid;
    wire        m03_axi_wready;
    wire [8:0]  m03_axi_bid;
    wire [1:0]  m03_axi_bresp;
    wire        m03_axi_bvalid;
    wire        m03_axi_bready;
    wire [8:0]  m03_axi_arid;
    wire [31:0] m03_axi_araddr;
    wire [7:0]  m03_axi_arlen;
    wire [2:0]  m03_axi_arsize;
    wire [1:0]  m03_axi_arburst;
    wire        m03_axi_arlock;
    wire [3:0]  m03_axi_arcache;
    wire [2:0]  m03_axi_arprot;
    wire [3:0]  m03_axi_arqos;
    wire [3:0]  m03_axi_arregion;
    wire        m03_axi_aruser;
    wire        m03_axi_arvalid;
    wire        m03_axi_arready;
    wire [8:0]  m03_axi_rid;
    wire [31:0] m03_axi_rdata;
    wire [1:0]  m03_axi_rresp;
    wire        m03_axi_rlast;
    wire        m03_axi_rvalid;
    wire        m03_axi_rready;

// =====================================================================
    // 标准 AXI 虚拟响应器 (针对 M01 端口)
    // 作用：提供合规的 BVALID 和 RVALID 保持与释放逻辑，防止 CPU 死锁
    // =====================================================================

    // ------------- M01 (虚拟打印机 0x1000_0000,测试状态 0x1000_1000) 握手逻辑 -------------
    reg m01_bvalid_reg = 1'b0;
    reg m01_rvalid_reg = 1'b0;
    reg m01_aw_hs = 1'b0;
    reg m01_w_hs = 1'b0;
    reg m01_ar_hs = 1'b0;

    assign m01_axi_awready = 1'b1; // 永远准备好接收地址
    assign m01_axi_wready  = 1'b1; // 永远准备好接收数据
    assign m01_axi_arready = 1'b1;
    assign m01_axi_bid      = 9'd0;
    assign m01_axi_rid      = 9'd0;
    assign m01_axi_bvalid   = m01_bvalid_reg;
    assign m01_axi_bresp    = 2'b00; // OKAY
    assign m01_axi_rvalid   = m01_rvalid_reg;
    assign m01_axi_rdata    = 32'h0;
    assign m01_axi_rresp    = 2'b00; // OKAY
    assign m01_axi_rlast    = 1'b1;  // 单拍传输必定是 Last

    always @(posedge clk) begin
        if (!resetn) begin
            m01_bvalid_reg <= 1'b0;
            m01_rvalid_reg <= 1'b0;
            m01_aw_hs <= 1'b0;
            m01_w_hs <= 1'b0;
            m01_ar_hs <= 1'b0;
        end else begin
            if (m01_axi_awvalid && m01_axi_awready) m01_aw_hs <= 1'b1;
            if (m01_axi_wvalid  && m01_axi_wready)  m01_w_hs <= 1'b1;
            if (m01_axi_arvalid && m01_axi_arready) m01_ar_hs <= 1'b1;

            if (!m01_bvalid_reg && m01_aw_hs && m01_w_hs) m01_bvalid_reg <= 1'b1;
            if (m01_bvalid_reg && m01_axi_bready) begin
                m01_bvalid_reg <= 1'b0;
                m01_aw_hs <= 1'b0;
                m01_w_hs <= 1'b0;
            end

            if (!m01_rvalid_reg && m01_ar_hs) m01_rvalid_reg <= 1'b1;
            if (m01_rvalid_reg && m01_axi_rready) begin
                m01_rvalid_reg <= 1'b0;
                m01_ar_hs <= 1'b0;
            end
        end
    end

    // =====================================================================

    axi_crossbar_wrap_2x4 #(
        .DATA_WIDTH                                   ( 32 ),
        .ADDR_WIDTH                                   ( 32 ),
        .STRB_WIDTH                                   ( (32/8) ),
        .S_ID_WIDTH                                   ( 8 ),
        .M_ID_WIDTH                                   ( 8+$clog2(2) ),
        .AWUSER_ENABLE                                ( 0 ),
        .AWUSER_WIDTH                                 ( 1 ),
        .WUSER_ENABLE                                 ( 0 ),
        .WUSER_WIDTH                                  ( 1 ),
        .BUSER_ENABLE                                 ( 0 ),
        .BUSER_WIDTH                                  ( 1 ),
        .ARUSER_ENABLE                                ( 0 ),
        .ARUSER_WIDTH                                 ( 1 ),
        .RUSER_ENABLE                                 ( 0 ),
        .RUSER_WIDTH                                  ( 1 ),
        .S00_THREADS                                  ( 2 ),
        .S00_ACCEPT                                   ( 16 ),
        .S01_THREADS                                  ( 2 ),
        .S01_ACCEPT                                   ( 16 ),
        .M_REGIONS                                    ( 1 ),
        .M00_BASE_ADDR                                ( 32'h0000_0000 ),
        .M00_ADDR_WIDTH                               ( 24 ),
        .M00_CONNECT_READ                             ( 2'b11 ),
        .M00_CONNECT_WRITE                            ( 2'b11 ),
        .M00_ISSUE                                    ( 4 ),
        .M00_SECURE                                   ( 0 ),
        .M01_BASE_ADDR                                ( 32'h1000_0000 ),
        .M01_ADDR_WIDTH                               ( 16 ),
        .M01_CONNECT_READ                             ( 2'b11 ),
        .M01_CONNECT_WRITE                            ( 2'b11 ),
        .M01_ISSUE                                    ( 4 ),
        .M01_SECURE                                   ( 0 ),
        .M02_BASE_ADDR                                ( 32'h4000_0000 ),
        .M02_ADDR_WIDTH                               ( 24 ),
        .M02_CONNECT_READ                             ( 2'b11 ),
        .M02_CONNECT_WRITE                            ( 2'b11 ),
        .M02_ISSUE                                    ( 4 ),
        .M02_SECURE                                   ( 0 ),
        .M03_BASE_ADDR                                ( 32'h5000_0000 ),
        .M03_ADDR_WIDTH                               ( 24 ),
        .M03_CONNECT_READ                             ( 2'b11 ),
        .M03_CONNECT_WRITE                            ( 2'b11 ),
        .M03_ISSUE                                    ( 4 ),
        .M03_SECURE                                   ( 0 ),
        .S00_AW_REG_TYPE                              ( 0 ),
        .S00_W_REG_TYPE                               ( 0 ),
        .S00_B_REG_TYPE                               ( 1 ),
        .S00_AR_REG_TYPE                              ( 0 ),
        .S00_R_REG_TYPE                               ( 2 ),
        .S01_AW_REG_TYPE                              ( 0 ),
        .S01_W_REG_TYPE                               ( 0 ),
        .S01_B_REG_TYPE                               ( 1 ),
        .S01_AR_REG_TYPE                              ( 0 ),
        .S01_R_REG_TYPE                               ( 2 ),
        .M00_AW_REG_TYPE                              ( 1 ),
        .M00_W_REG_TYPE                               ( 2 ),
        .M00_B_REG_TYPE                               ( 0 ),
        .M00_AR_REG_TYPE                              ( 1 ),
        .M00_R_REG_TYPE                               ( 0 ),
        .M01_AW_REG_TYPE                              ( 1 ),
        .M01_W_REG_TYPE                               ( 2 ),
        .M01_B_REG_TYPE                               ( 0 ),
        .M01_AR_REG_TYPE                              ( 1 ),
        .M01_R_REG_TYPE                               ( 0 ),
        .M02_AW_REG_TYPE                              ( 1 ),
        .M02_W_REG_TYPE                               ( 2 ),
        .M02_B_REG_TYPE                               ( 0 ),
        .M02_AR_REG_TYPE                              ( 1 ),
        .M02_R_REG_TYPE                               ( 0 ),
        .M03_AW_REG_TYPE                              ( 1 ),
        .M03_W_REG_TYPE                               ( 2 ),
        .M03_B_REG_TYPE                               ( 0 ),
        .M03_AR_REG_TYPE                              ( 1 ),
        .M03_R_REG_TYPE                               ( 0 )
    ) u_axi_crossbar_wrap_2x4 (
        .clk                                          ( clk                                          ),
        .rst                                          ( !resetn                                          ),
        /*
        * AXI slave interface
        */
        .s00_axi_awid                                 ( 8'd0                                 ),
        .s00_axi_awaddr                               ( mem_axi_awaddr                               ),
        .s00_axi_awlen                                ( 8'b0                                ),
        .s00_axi_awsize                               ( 3'b010                               ),
        .s00_axi_awburst                              ( 2'b01                              ),
        .s00_axi_awlock                               ( 1'b0                               ),
        .s00_axi_awcache                              ( 4'd0                              ),
        .s00_axi_awprot                               ( mem_axi_awprot                               ),
        .s00_axi_awqos                                ( 4'd0                                ),
        .s00_axi_awuser                               ( 1'b0                               ),
        .s00_axi_awvalid                              ( mem_axi_awvalid                           ),
        .s00_axi_awready                              ( mem_axi_awready                        ),
        .s00_axi_wdata                                ( mem_axi_wdata                                ),
        .s00_axi_wstrb                                ( mem_axi_wstrb                                ),
        .s00_axi_wlast                                ( 1'b1                                ),
        .s00_axi_wuser                                ( 1'b0                               ),
        .s00_axi_wvalid                               ( mem_axi_wvalid                               ),
        .s00_axi_wready                               ( mem_axi_wready                               ),
        .s00_axi_bid                                  ( s00_axi_bid                                   ),
        .s00_axi_bresp                                ( s00_axi_bresp                                 ),
        .s00_axi_buser                                ( s00_axi_buser                                ),
        .s00_axi_bvalid                               ( mem_axi_bvalid                               ),
        .s00_axi_bready                               ( mem_axi_bready                               ),
        .s00_axi_arid                                 ( 8'd0                                 ),
        .s00_axi_araddr                               ( mem_axi_araddr                               ),
        .s00_axi_arlen                                ( 8'b0                                ),
        .s00_axi_arsize                               ( 3'd2                               ),
        .s00_axi_arburst                              ( 2'b01                              ),
        .s00_axi_arlock                               ( 1'b0                               ),
        .s00_axi_arcache                              ( 4'd0                              ),
        .s00_axi_arprot                               ( mem_axi_arprot                               ),
        .s00_axi_arqos                                ( 4'd0                                ),
        .s00_axi_aruser                               ( 1'b0                               ),
        .s00_axi_arvalid                              ( mem_axi_arvalid                              ),
        .s00_axi_arready                              ( mem_axi_arready                              ),
        .s00_axi_rid                                  ( s00_axi_rid                                   ),
        .s00_axi_rdata                                ( mem_axi_rdata                                ),
        .s00_axi_rresp                                ( s00_axi_rresp                                 ),
        .s00_axi_rlast                                ( s00_axi_rlast                                ),
        .s00_axi_ruser                                ( s00_axi_ruser                                ),
        .s00_axi_rvalid                               ( mem_axi_rvalid                               ),
        .s00_axi_rready                               ( mem_axi_rready                               ),
        .s01_axi_awid                                 ( s01_axi_awid                                 ),
        .s01_axi_awaddr                               ( s01_axi_awaddr                               ),
        .s01_axi_awlen                                ( s01_axi_awlen                                ),
        .s01_axi_awsize                               ( s01_axi_awsize                               ),
        .s01_axi_awburst                              ( s01_axi_awburst                              ),
        .s01_axi_awlock                               ( s01_axi_awlock                               ),
        .s01_axi_awcache                              ( s01_axi_awcache                              ),
        .s01_axi_awprot                               ( s01_axi_awprot                               ),
        .s01_axi_awqos                                ( s01_axi_awqos                                ),
        .s01_axi_awuser                               ( 1'b0                               ),
        .s01_axi_awvalid                              ( s01_axi_awvalid                              ),
        .s01_axi_awready                              ( s01_axi_awready                              ),
        .s01_axi_wdata                                ( s01_axi_wdata                                ),
        .s01_axi_wstrb                                ( s01_axi_wstrb                                ),
        .s01_axi_wlast                                ( s01_axi_wlast                                ),
        .s01_axi_wuser                                ( 1'b0                                ),
        .s01_axi_wvalid                               ( s01_axi_wvalid                               ),
        .s01_axi_wready                               ( s01_axi_wready                               ),
        .s01_axi_bid                                  ( s01_axi_bid                                  ),
        .s01_axi_bresp                                ( s01_axi_bresp                                ),
        .s01_axi_buser                                ( s01_axi_buser                                ),
        .s01_axi_bvalid                               ( s01_axi_bvalid                               ),
        .s01_axi_bready                               ( s01_axi_bready                               ),
        .s01_axi_arid                                 ( s01_axi_arid                                 ),
        .s01_axi_araddr                               ( s01_axi_araddr                               ),
        .s01_axi_arlen                                ( s01_axi_arlen                                ),
        .s01_axi_arsize                               ( s01_axi_arsize                               ),
        .s01_axi_arburst                              ( s01_axi_arburst                              ),
        .s01_axi_arlock                               ( s01_axi_arlock                               ),
        .s01_axi_arcache                              ( s01_axi_arcache                              ),
        .s01_axi_arprot                               ( s01_axi_arprot                               ),
        .s01_axi_arqos                                ( s01_axi_arqos                                ),
        .s01_axi_aruser                               ( 1'b0                               ),
        .s01_axi_arvalid                              ( s01_axi_arvalid                              ),
        .s01_axi_arready                              ( s01_axi_arready                              ),
        .s01_axi_rid                                  ( s01_axi_rid                                  ),
        .s01_axi_rdata                                ( s01_axi_rdata                                ),
        .s01_axi_rresp                                ( s01_axi_rresp                                ),
        .s01_axi_rlast                                ( s01_axi_rlast                                ),
        .s01_axi_ruser                                ( s01_axi_ruser                                ),
        .s01_axi_rvalid                               ( s01_axi_rvalid                               ),
        .s01_axi_rready                               ( s01_axi_rready                               ),
        /*
        * AXI master interface
        */	
        .m00_axi_awid                                 ( m00_axi_awid                                 ),
        .m00_axi_awaddr                               ( m00_axi_awaddr                               ),
        .m00_axi_awlen                                ( m00_axi_awlen                                ),
        .m00_axi_awsize                               ( m00_axi_awsize                               ),
        .m00_axi_awburst                              ( m00_axi_awburst                              ),
        .m00_axi_awlock                               ( m00_axi_awlock                               ),
        .m00_axi_awcache                              ( m00_axi_awcache                              ),
        .m00_axi_awprot                               ( m00_axi_awprot                               ),
        .m00_axi_awqos                                ( m00_axi_awqos                                ),
        .m00_axi_awregion                             ( m00_axi_awregion                             ),
        .m00_axi_awuser                               ( m00_axi_awuser                               ),
        .m00_axi_awvalid                              ( m00_axi_awvalid                              ),
        .m00_axi_awready                              ( m00_axi_awready                              ),
        .m00_axi_wdata                                ( m00_axi_wdata                                ),
        .m00_axi_wstrb                                ( m00_axi_wstrb                                ),
        .m00_axi_wlast                                ( m00_axi_wlast                                ),
        .m00_axi_wuser                                ( m00_axi_wuser                                ),
        .m00_axi_wvalid                               ( m00_axi_wvalid                               ),
        .m00_axi_wready                               ( m00_axi_wready                               ),
        .m00_axi_bid                                  ( m00_axi_bid                                  ),
        .m00_axi_bresp                                ( m00_axi_bresp                                ),
        .m00_axi_buser                                ( 1'b0                               ),
        .m00_axi_bvalid                               ( m00_axi_bvalid                               ),
        .m00_axi_bready                               ( m00_axi_bready                               ),
        .m00_axi_arid                                 ( m00_axi_arid                                 ),
        .m00_axi_araddr                               ( m00_axi_araddr                               ),
        .m00_axi_arlen                                ( m00_axi_arlen                                ),
        .m00_axi_arsize                               ( m00_axi_arsize                               ),
        .m00_axi_arburst                              ( m00_axi_arburst                              ),
        .m00_axi_arlock                               ( m00_axi_arlock                               ),
        .m00_axi_arcache                              ( m00_axi_arcache                              ),
        .m00_axi_arprot                               ( m00_axi_arprot                               ),
        .m00_axi_arqos                                ( m00_axi_arqos                                ),
        .m00_axi_arregion                             ( m00_axi_arregion                             ),
        .m00_axi_aruser                               ( m00_axi_aruser                               ),
        .m00_axi_arvalid                              ( m00_axi_arvalid                              ),
        .m00_axi_arready                              ( m00_axi_arready                              ),
        .m00_axi_rid                                  ( m00_axi_rid                                  ),
        .m00_axi_rdata                                ( m00_axi_rdata                                ),
        .m00_axi_rresp                                ( m00_axi_rresp                                ),
        .m00_axi_rlast                                ( m00_axi_rlast                                ),
        .m00_axi_ruser                                ( 1'b0                               ),
        .m00_axi_rvalid                               ( m00_axi_rvalid                               ),
        .m00_axi_rready                               ( m00_axi_rready                               ),
        .m01_axi_awid                                 ( m01_axi_awid                                 ),
        .m01_axi_awaddr                               ( m01_axi_awaddr                               ),
        .m01_axi_awlen                                ( m01_axi_awlen                                ),
        .m01_axi_awsize                               ( m01_axi_awsize                               ),
        .m01_axi_awburst                              ( m01_axi_awburst                              ),
        .m01_axi_awlock                               ( m01_axi_awlock                               ),
        .m01_axi_awcache                              ( m01_axi_awcache                              ),
        .m01_axi_awprot                               ( m01_axi_awprot                               ),
        .m01_axi_awqos                                ( m01_axi_awqos                                ),
        .m01_axi_awregion                             ( m01_axi_awregion                             ),
        .m01_axi_awuser                               ( m01_axi_awuser                               ),
        .m01_axi_awvalid                              ( m01_axi_awvalid                              ),
        .m01_axi_awready                              ( m01_axi_awready                              ),
        .m01_axi_wdata                                ( m01_axi_wdata                                ),
        .m01_axi_wstrb                                ( m01_axi_wstrb                                ),
        .m01_axi_wlast                                ( m01_axi_wlast                                ),
        .m01_axi_wuser                                ( m01_axi_wuser                                ),
        .m01_axi_wvalid                               ( m01_axi_wvalid                               ),
        .m01_axi_wready                               ( m01_axi_wready                               ),
        .m01_axi_bid                                  ( m01_axi_bid                                  ),
        .m01_axi_bresp                                ( m01_axi_bresp                                ),
        .m01_axi_buser                                ( 1'b0                               ),
        .m01_axi_bvalid                               ( m01_axi_bvalid                               ),
        .m01_axi_bready                               ( m01_axi_bready                               ),
        .m01_axi_arid                                 ( m01_axi_arid                                 ),
        .m01_axi_araddr                               ( m01_axi_araddr                               ),
        .m01_axi_arlen                                ( m01_axi_arlen                                ),
        .m01_axi_arsize                               ( m01_axi_arsize                               ),
        .m01_axi_arburst                              ( m01_axi_arburst                              ),
        .m01_axi_arlock                               ( m01_axi_arlock                               ),
        .m01_axi_arcache                              ( m01_axi_arcache                              ),
        .m01_axi_arprot                               ( m01_axi_arprot                               ),
        .m01_axi_arqos                                ( m01_axi_arqos                                ),
        .m01_axi_arregion                             ( m01_axi_arregion                             ),
        .m01_axi_aruser                               ( m01_axi_aruser                               ),
        .m01_axi_arvalid                              ( m01_axi_arvalid                              ),
        .m01_axi_arready                              ( m01_axi_arready                              ),
        .m01_axi_rid                                  ( m01_axi_rid                                  ),
        .m01_axi_rdata                                ( m01_axi_rdata                                ),
        .m01_axi_rresp                                ( m01_axi_rresp                                ),
        .m01_axi_rlast                                ( m01_axi_rlast                                ),
        .m01_axi_ruser                                ( 1'b0                                ),
        .m01_axi_rvalid                               ( m01_axi_rvalid                               ),
        .m01_axi_rready                               ( m01_axi_rready                               ),
        .m02_axi_awid                                 ( m02_axi_awid                                 ),
        .m02_axi_awaddr                               ( m02_axi_awaddr                               ),
        .m02_axi_awlen                                ( m02_axi_awlen                                ),
        .m02_axi_awsize                               ( m02_axi_awsize                               ),
        .m02_axi_awburst                              ( m02_axi_awburst                              ),
        .m02_axi_awlock                               ( m02_axi_awlock                               ),
        .m02_axi_awcache                              ( m02_axi_awcache                              ),
        .m02_axi_awprot                               ( m02_axi_awprot                               ),
        .m02_axi_awqos                                ( m02_axi_awqos                                ),
        .m02_axi_awregion                             ( m02_axi_awregion                             ),
        .m02_axi_awuser                               ( m02_axi_awuser                               ),
        .m02_axi_awvalid                              ( m02_axi_awvalid                              ),
        .m02_axi_awready                              ( m02_axi_awready                              ),
        .m02_axi_wdata                                ( m02_axi_wdata                                ),
        .m02_axi_wstrb                                ( m02_axi_wstrb                                ),
        .m02_axi_wlast                                ( m02_axi_wlast                                ),
        .m02_axi_wuser                                ( m02_axi_wuser                                ),
        .m02_axi_wvalid                               ( m02_axi_wvalid                               ),
        .m02_axi_wready                               ( m02_axi_wready                               ),
        .m02_axi_bid                                  ( m02_axi_bid                                  ),
        .m02_axi_bresp                                ( m02_axi_bresp                                ),
        .m02_axi_buser                                ( 1'b0                                ),
        .m02_axi_bvalid                               ( m02_axi_bvalid                               ),
        .m02_axi_bready                               ( m02_axi_bready                               ),
        .m02_axi_arid                                 ( m02_axi_arid                                 ),
        .m02_axi_araddr                               ( m02_axi_araddr                               ),
        .m02_axi_arlen                                ( m02_axi_arlen                                ),
        .m02_axi_arsize                               ( m02_axi_arsize                               ),
        .m02_axi_arburst                              ( m02_axi_arburst                              ),
        .m02_axi_arlock                               ( m02_axi_arlock                               ),
        .m02_axi_arcache                              ( m02_axi_arcache                              ),
        .m02_axi_arprot                               ( m02_axi_arprot                               ),
        .m02_axi_arqos                                ( m02_axi_arqos                                ),
        .m02_axi_arregion                             ( m02_axi_arregion                             ),
        .m02_axi_aruser                               ( m02_axi_aruser                               ),
        .m02_axi_arvalid                              ( m02_axi_arvalid                              ),
        .m02_axi_arready                              ( m02_axi_arready                              ),
        .m02_axi_rid                                  ( m02_axi_rid                                  ),
        .m02_axi_rdata                                ( m02_axi_rdata                                ),
        .m02_axi_rresp                                ( m02_axi_rresp                                ),
        .m02_axi_rlast                                ( m02_axi_rlast                                ),
        .m02_axi_ruser                                ( 1'b0                                ),
        .m02_axi_rvalid                               ( m02_axi_rvalid                               ),
        .m02_axi_rready                               ( m02_axi_rready                               ),
        .m03_axi_awid                                 ( m03_axi_awid                                 ),
        .m03_axi_awaddr                               ( m03_axi_awaddr                               ),
        .m03_axi_awlen                                ( m03_axi_awlen                                ),
        .m03_axi_awsize                               ( m03_axi_awsize                               ),
        .m03_axi_awburst                              ( m03_axi_awburst                              ),
        .m03_axi_awlock                               ( m03_axi_awlock                               ),
        .m03_axi_awcache                              ( m03_axi_awcache                              ),
        .m03_axi_awprot                               ( m03_axi_awprot                               ),
        .m03_axi_awqos                                ( m03_axi_awqos                                ),
        .m03_axi_awregion                             ( m03_axi_awregion                             ),
        .m03_axi_awuser                               ( m03_axi_awuser                               ),
        .m03_axi_awvalid                              ( m03_axi_awvalid                              ),
        .m03_axi_awready                              ( m03_axi_awready                              ),
        .m03_axi_wdata                                ( m03_axi_wdata                                ),
        .m03_axi_wstrb                                ( m03_axi_wstrb                                ),
        .m03_axi_wlast                                ( m03_axi_wlast                                ),
        .m03_axi_wuser                                ( m03_axi_wuser                                ),
        .m03_axi_wvalid                               ( m03_axi_wvalid                               ),
        .m03_axi_wready                               ( m03_axi_wready                               ),
        .m03_axi_bid                                  ( m03_axi_bid                                  ),
        .m03_axi_bresp                                ( m03_axi_bresp                                ),
        .m03_axi_buser                                ( 1'b0                                ),
        .m03_axi_bvalid                               ( m03_axi_bvalid                               ),
        .m03_axi_bready                               ( m03_axi_bready                               ),
        .m03_axi_arid                                 ( m03_axi_arid                                 ),
        .m03_axi_araddr                               ( m03_axi_araddr                               ),
        .m03_axi_arlen                                ( m03_axi_arlen                                ),
        .m03_axi_arsize                               ( m03_axi_arsize                               ),
        .m03_axi_arburst                              ( m03_axi_arburst                              ),
        .m03_axi_arlock                               ( m03_axi_arlock                               ),
        .m03_axi_arcache                              ( m03_axi_arcache                              ),
        .m03_axi_arprot                               ( m03_axi_arprot                               ),
        .m03_axi_arqos                                ( m03_axi_arqos                                ),
        .m03_axi_arregion                             ( m03_axi_arregion                             ),
        .m03_axi_aruser                               ( m03_axi_aruser                               ),
        .m03_axi_arvalid                              ( m03_axi_arvalid                              ),
        .m03_axi_arready                              ( m03_axi_arready                              ),
        .m03_axi_rid                                  ( m03_axi_rid                                  ),
        .m03_axi_rdata                                ( m03_axi_rdata                                ),
        .m03_axi_rresp                                ( m03_axi_rresp                                ),
        .m03_axi_rlast                                ( m03_axi_rlast                                ),
        .m03_axi_ruser                                ( 1'b0                                ),
        .m03_axi_rvalid                               ( m03_axi_rvalid                               ),
        .m03_axi_rready                               ( m03_axi_rready                               )
    );

    axi_ram #(
        .DATA_WIDTH    ( 32 ),
        .ADDR_WIDTH    ( 24 ),
        .STRB_WIDTH    ( (32/8) ),
        .ID_WIDTH      ( 9 ),
        .PIPELINE_OUTPUT ( 0 )
    )u_axi_ram(
        .clk           ( clk           ),
        .rst           ( !resetn           ),
        .s_axi_awid    ( m00_axi_awid    ),
        .s_axi_awaddr  ( m00_axi_awaddr[23:0]  ),
        .s_axi_awlen   ( m00_axi_awlen   ),
        .s_axi_awsize  ( m00_axi_awsize  ),
        .s_axi_awburst ( m00_axi_awburst ),
        .s_axi_awlock  ( m00_axi_awlock  ),
        .s_axi_awcache ( m00_axi_awcache ),
        .s_axi_awprot  ( m00_axi_awprot  ),
        .s_axi_awvalid ( m00_axi_awvalid ),
        .s_axi_awready ( m00_axi_awready ),
        .s_axi_wdata   ( m00_axi_wdata   ),
        .s_axi_wstrb   ( m00_axi_wstrb   ),
        .s_axi_wlast   ( m00_axi_wlast   ),
        .s_axi_wvalid  ( m00_axi_wvalid  ),
        .s_axi_wready  ( m00_axi_wready  ),
        .s_axi_bid     ( m00_axi_bid     ),
        .s_axi_bresp   ( m00_axi_bresp   ),
        .s_axi_bvalid  ( m00_axi_bvalid  ),
        .s_axi_bready  ( m00_axi_bready  ),
        .s_axi_arid    ( m00_axi_arid    ),
        .s_axi_araddr  ( m00_axi_araddr[23:0]  ),
        .s_axi_arlen   ( m00_axi_arlen   ),
        .s_axi_arsize  ( m00_axi_arsize  ),
        .s_axi_arburst ( m00_axi_arburst ),
        .s_axi_arlock  ( m00_axi_arlock  ),
        .s_axi_arcache ( m00_axi_arcache ),
        .s_axi_arprot  ( m00_axi_arprot  ),
        .s_axi_arvalid ( m00_axi_arvalid ),
        .s_axi_arready ( m00_axi_arready ),
        .s_axi_rid     ( m00_axi_rid     ),
        .s_axi_rdata   ( m00_axi_rdata   ),
        .s_axi_rresp   ( m00_axi_rresp   ),
        .s_axi_rlast   ( m00_axi_rlast   ),
        .s_axi_rvalid  ( m00_axi_rvalid  ),
        .s_axi_rready  ( m00_axi_rready  )
    );

    wire [31:0] cdma_axil_awaddr;
    wire [2:0]  cdma_axil_awprot;
    wire        cdma_axil_awvalid;
    wire        cdma_axil_awready;
    wire [31:0] cdma_axil_wdata;
    wire [3:0]  cdma_axil_wstrb;
    wire        cdma_axil_wvalid;
    wire        cdma_axil_wready;
    wire [1:0]  cdma_axil_bresp;
    wire        cdma_axil_bvalid;
    wire        cdma_axil_bready;
    wire [31:0] cdma_axil_araddr;
    wire [2:0]  cdma_axil_arprot;
    wire        cdma_axil_arvalid;
    wire        cdma_axil_arready;
    wire [31:0] cdma_axil_rdata;
    wire [1:0]  cdma_axil_rresp;
    wire        cdma_axil_rvalid;
    wire        cdma_axil_rready;
    wire [31:0] desc_read_addr;
    wire [31:0] desc_write_addr;
    wire [19:0] desc_len;
    wire [7:0]  desc_tag;
    wire        desc_valid;
    wire        desc_ready;
    wire [7:0]  desc_status_tag;
    wire [3:0]  desc_status_error;
    wire        desc_status_valid;

    cdma_axil_ctrl #(
        .AXI_ADDR_WIDTH         ( 32 ),
        .LEN_WIDTH              ( 20 )
    )u_cdma_axil_ctrl(
        .clk                    ( clk                    ),
        .rst                    ( !resetn                     ),
        .s_axil_awaddr          ( cdma_axil_awaddr          ),
        .s_axil_awprot          ( cdma_axil_awprot          ),
        .s_axil_awvalid         ( cdma_axil_awvalid         ),
        .s_axil_awready         ( cdma_axil_awready         ),
        .s_axil_wdata           ( cdma_axil_wdata           ),
        .s_axil_wstrb           ( cdma_axil_wstrb           ),
        .s_axil_wvalid          ( cdma_axil_wvalid          ),
        .s_axil_wready          ( cdma_axil_wready          ),
        .s_axil_bresp           ( cdma_axil_bresp           ),
        .s_axil_bvalid          ( cdma_axil_bvalid          ),
        .s_axil_bready          ( cdma_axil_bready          ),
        .s_axil_araddr          ( cdma_axil_araddr          ),
        .s_axil_arprot          ( cdma_axil_arprot          ),
        .s_axil_arvalid         ( cdma_axil_arvalid         ),
        .s_axil_arready         ( cdma_axil_arready         ),
        .s_axil_rdata           ( cdma_axil_rdata           ),
        .s_axil_rresp           ( cdma_axil_rresp           ),
        .s_axil_rvalid          ( cdma_axil_rvalid          ),
        .s_axil_rready          ( cdma_axil_rready          ),
        .m_axis_desc_read_addr  ( desc_read_addr  ),
        .m_axis_desc_write_addr ( desc_write_addr ),
        .m_axis_desc_len        ( desc_len        ),
        .m_axis_desc_tag        ( desc_tag        ),
        .m_axis_desc_valid      ( desc_valid      ),
        .m_axis_desc_ready      ( desc_ready      ),
        .s_axis_desc_status_tag   ( desc_status_tag   ),
        .s_axis_desc_status_error ( desc_status_error ),
        .s_axis_desc_status_valid ( desc_status_valid )
    );

    axi_axil_adapter #(
        .ADDR_WIDTH                                         ( 32 ),
        .AXI_DATA_WIDTH                                     ( 32 ),
        .AXI_STRB_WIDTH                                     ( (32/8) ),
        .AXI_ID_WIDTH                                       ( 9 ),
        .AXIL_DATA_WIDTH                                    ( 32 ),
        .AXIL_STRB_WIDTH                                    ( (32/8) ),
        .CONVERT_BURST                                      ( 1 ),
        .CONVERT_NARROW_BURST                               ( 0 )
    )u_axi_axil_adapter(
        .clk                                                ( clk                                                ),
        .rst                                                ( !resetn                                            ),
        /* * AXI slave interface */   
        .s_axi_awid                                         ( m02_axi_awid                                       ),
        .s_axi_awaddr                                       ( m02_axi_awaddr                                       ),
        .s_axi_awlen                                        ( m02_axi_awlen                                        ),
        .s_axi_awsize                                       ( m02_axi_awsize                                       ),
        .s_axi_awburst                                      ( m02_axi_awburst                                      ),
        .s_axi_awlock                                       ( m02_axi_awlock                                       ),
        .s_axi_awcache                                      ( m02_axi_awcache                                      ),
        .s_axi_awprot                                       ( m02_axi_awprot                                       ),
        .s_axi_awvalid                                      ( m02_axi_awvalid                                      ),
        .s_axi_awready                                      ( m02_axi_awready                                      ),
        .s_axi_wdata                                        ( m02_axi_wdata                                        ),
        .s_axi_wstrb                                        ( m02_axi_wstrb                                        ),
        .s_axi_wlast                                        ( m02_axi_wlast                                        ),
        .s_axi_wvalid                                       ( m02_axi_wvalid                                       ),
        .s_axi_wready                                       ( m02_axi_wready                                       ),
        .s_axi_bid                                          ( m02_axi_bid                                          ),
        .s_axi_bresp                                        ( m02_axi_bresp                                        ),
        .s_axi_bvalid                                       ( m02_axi_bvalid                                       ),
        .s_axi_bready                                       ( m02_axi_bready                                       ),
        .s_axi_arid                                         ( m02_axi_arid                                         ),
        .s_axi_araddr                                       ( m02_axi_araddr                                       ),
        .s_axi_arlen                                        ( m02_axi_arlen                                        ),
        .s_axi_arsize                                       ( m02_axi_arsize                                       ),
        .s_axi_arburst                                      ( m02_axi_arburst                                      ),
        .s_axi_arlock                                       ( m02_axi_arlock                                       ),
        .s_axi_arcache                                      ( m02_axi_arcache                                      ),
        .s_axi_arprot                                       ( m02_axi_arprot                                       ),
        .s_axi_arvalid                                      ( m02_axi_arvalid                                      ),
        .s_axi_arready                                      ( m02_axi_arready                                      ),
        .s_axi_rid                                          ( m02_axi_rid                                          ),
        .s_axi_rdata                                        ( m02_axi_rdata                                        ),
        .s_axi_rresp                                        ( m02_axi_rresp                                        ),
        .s_axi_rlast                                        ( m02_axi_rlast                                        ),
        .s_axi_rvalid                                       ( m02_axi_rvalid                                       ),
        .s_axi_rready                                       ( m02_axi_rready                                       ),
        /* * AXI lite master interface */    
        .m_axil_awaddr                                      ( cdma_axil_awaddr                                      ),
        .m_axil_awprot                                      ( cdma_axil_awprot                                      ),
        .m_axil_awvalid                                     ( cdma_axil_awvalid                                     ),
        .m_axil_awready                                     ( cdma_axil_awready                                     ),
        .m_axil_wdata                                       ( cdma_axil_wdata                                       ),
        .m_axil_wstrb                                       ( cdma_axil_wstrb                                       ),
        .m_axil_wvalid                                      ( cdma_axil_wvalid                                      ),
        .m_axil_wready                                      ( cdma_axil_wready                                      ),
        .m_axil_bresp                                       ( cdma_axil_bresp                                       ),
        .m_axil_bvalid                                      ( cdma_axil_bvalid                                      ),
        .m_axil_bready                                      ( cdma_axil_bready                                      ),
        .m_axil_araddr                                      ( cdma_axil_araddr                                      ),
        .m_axil_arprot                                      ( cdma_axil_arprot                                      ),
        .m_axil_arvalid                                     ( cdma_axil_arvalid                                     ),
        .m_axil_arready                                     ( cdma_axil_arready                                     ),
        .m_axil_rdata                                       ( cdma_axil_rdata                                       ),
        .m_axil_rresp                                       ( cdma_axil_rresp                                       ),
        .m_axil_rvalid                                      ( cdma_axil_rvalid                                      ),
        .m_axil_rready                                      ( cdma_axil_rready                                      )
    );

    axi_cdma #(
        .AXI_DATA_WIDTH           ( 32 ),
        .AXI_ADDR_WIDTH           ( 32 ),
        .AXI_STRB_WIDTH           ( (32/8) ),
        .AXI_ID_WIDTH             ( 8 ),
        .AXI_MAX_BURST_LEN        ( 16 ),
        .LEN_WIDTH                ( 20 ),
        .TAG_WIDTH                ( 8 ),
        .ENABLE_UNALIGNED         ( 0 )
    )u_axi_cdma(
        .clk                      ( clk                      ),
        .rst                      ( !resetn                      ),
        /* * AXI descriptor input */
        .s_axis_desc_read_addr    ( desc_read_addr    ),
        .s_axis_desc_write_addr   ( desc_write_addr   ),
        .s_axis_desc_len          ( desc_len          ),
        .s_axis_desc_tag          ( desc_tag          ),
        .s_axis_desc_valid        ( desc_valid        ),
        .s_axis_desc_ready        ( desc_ready        ),
        /* * AXI descriptor status output */
        .m_axis_desc_status_tag   ( desc_status_tag   ),
        .m_axis_desc_status_error ( desc_status_error ),
        .m_axis_desc_status_valid ( desc_status_valid ),

        .m_axi_awid               ( s01_axi_awid               ),
        .m_axi_awaddr             ( s01_axi_awaddr             ),
        .m_axi_awlen              ( s01_axi_awlen              ),
        .m_axi_awsize             ( s01_axi_awsize             ),
        .m_axi_awburst            ( s01_axi_awburst            ),
        .m_axi_awlock             ( s01_axi_awlock             ),
        .m_axi_awcache            ( s01_axi_awcache            ),
        .m_axi_awprot             ( s01_axi_awprot             ),
        .m_axi_awvalid            ( s01_axi_awvalid            ),
        .m_axi_awready            ( s01_axi_awready            ),
        .m_axi_wdata              ( s01_axi_wdata              ),
        .m_axi_wstrb              ( s01_axi_wstrb              ),
        .m_axi_wlast              ( s01_axi_wlast              ),
        .m_axi_wvalid             ( s01_axi_wvalid             ),
        .m_axi_wready             ( s01_axi_wready             ),
        .m_axi_bid                ( s01_axi_bid                ),
        .m_axi_bresp              ( s01_axi_bresp              ),
        .m_axi_bvalid             ( s01_axi_bvalid             ),
        .m_axi_bready             ( s01_axi_bready             ),
        .m_axi_arid               ( s01_axi_arid               ),
        .m_axi_araddr             ( s01_axi_araddr             ),
        .m_axi_arlen              ( s01_axi_arlen              ),
        .m_axi_arsize             ( s01_axi_arsize             ),
        .m_axi_arburst            ( s01_axi_arburst            ),
        .m_axi_arlock             ( s01_axi_arlock             ),
        .m_axi_arcache            ( s01_axi_arcache            ),
        .m_axi_arprot             ( s01_axi_arprot             ),
        .m_axi_arvalid            ( s01_axi_arvalid            ),
        .m_axi_arready            ( s01_axi_arready            ),
        .m_axi_rid                ( s01_axi_rid                ),
        .m_axi_rdata              ( s01_axi_rdata              ),
        .m_axi_rresp              ( s01_axi_rresp              ),
        .m_axi_rlast              ( s01_axi_rlast              ),
        .m_axi_rvalid             ( s01_axi_rvalid             ),
        .m_axi_rready             ( s01_axi_rready             ),
        .enable                   ( 1'b1                   )
    );

    //删除了axi_crossbar中输出的*_qos,*_region,*_user三类信号
    npu_top #(
        .ADDR_WIDTH     ( 32 ),
        .AXI_DATA_WIDTH ( 32 ),
        .AXI_STRB_WIDTH ( (32/8) ),
        .AXI_ID_WIDTH   ( 9 )
    )u_npu_top(
        .clk            ( clk            ),
        .rst            ( !resetn        ),
        .s_axi_awid     ( m03_axi_awid     ),
        .s_axi_awaddr   ( m03_axi_awaddr   ),
        .s_axi_awlen    ( m03_axi_awlen    ),
        .s_axi_awsize   ( m03_axi_awsize   ),
        .s_axi_awburst  ( m03_axi_awburst  ),
        .s_axi_awlock   ( m03_axi_awlock   ),
        .s_axi_awcache  ( m03_axi_awcache  ),
        .s_axi_awprot   ( m03_axi_awprot   ),
        .s_axi_awvalid  ( m03_axi_awvalid  ),
        .s_axi_awready  ( m03_axi_awready  ),
        .s_axi_wdata    ( m03_axi_wdata    ),
        .s_axi_wstrb    ( m03_axi_wstrb    ),
        .s_axi_wlast    ( m03_axi_wlast    ),
        .s_axi_wvalid   ( m03_axi_wvalid   ),
        .s_axi_wready   ( m03_axi_wready   ),
        .s_axi_bid      ( m03_axi_bid      ),
        .s_axi_bresp    ( m03_axi_bresp    ),
        .s_axi_bvalid   ( m03_axi_bvalid   ),
        .s_axi_bready   ( m03_axi_bready   ),
        .s_axi_arid     ( m03_axi_arid     ),
        .s_axi_araddr   ( m03_axi_araddr   ),
        .s_axi_arlen    ( m03_axi_arlen    ),
        .s_axi_arsize   ( m03_axi_arsize   ),
        .s_axi_arburst  ( m03_axi_arburst  ),
        .s_axi_arlock   ( m03_axi_arlock   ),
        .s_axi_arcache  ( m03_axi_arcache  ),
        .s_axi_arprot   ( m03_axi_arprot   ),
        .s_axi_arvalid  ( m03_axi_arvalid  ),
        .s_axi_arready  ( m03_axi_arready  ),
        .s_axi_rid      ( m03_axi_rid      ),
        .s_axi_rdata    ( m03_axi_rdata    ),
        .s_axi_rresp    ( m03_axi_rresp    ),
        .s_axi_rlast    ( m03_axi_rlast    ),
        .s_axi_rvalid   ( m03_axi_rvalid   ),
        .s_axi_rready   ( m03_axi_rready   )
    );



`ifdef RISCV_FORMAL
	picorv32_rvfimon rvfi_monitor (
		.clock          (clk           ),
		.reset          (!resetn       ),
		.rvfi_valid     (rvfi_valid    ),
		.rvfi_order     (rvfi_order    ),
		.rvfi_insn      (rvfi_insn     ),
		.rvfi_trap      (rvfi_trap     ),
		.rvfi_halt      (rvfi_halt     ),
		.rvfi_intr      (rvfi_intr     ),
		.rvfi_rs1_addr  (rvfi_rs1_addr ),
		.rvfi_rs2_addr  (rvfi_rs2_addr ),
		.rvfi_rs1_rdata (rvfi_rs1_rdata),
		.rvfi_rs2_rdata (rvfi_rs2_rdata),
		.rvfi_rd_addr   (rvfi_rd_addr  ),
		.rvfi_rd_wdata  (rvfi_rd_wdata ),
		.rvfi_pc_rdata  (rvfi_pc_rdata ),
		.rvfi_pc_wdata  (rvfi_pc_wdata ),
		.rvfi_mem_addr  (rvfi_mem_addr ),
		.rvfi_mem_rmask (rvfi_mem_rmask),
		.rvfi_mem_wmask (rvfi_mem_wmask),
		.rvfi_mem_rdata (rvfi_mem_rdata),
		.rvfi_mem_wdata (rvfi_mem_wdata)
	);
`endif

	reg [1023:0] firmware_file;
	initial begin
		if (!$value$plusargs("firmware=%s", firmware_file))
			firmware_file = "firmware/firmware.hex";
		$readmemh(firmware_file, u_axi_ram.mem, 0, 262143);
	end

	integer cycle_counter;
	always @(posedge clk) begin
		cycle_counter <= resetn ? cycle_counter + 1 : 0;
		if (resetn && trap) begin
`ifndef VERILATOR
			repeat (10) @(posedge clk);
`endif
			$display("TRAP after %1d clock cycles", cycle_counter);
			if (tests_passed) begin
				$display("ALL TESTS PASSED.");
				$finish;
			end else begin
				$display("ERROR!");
				if ($test$plusargs("noerror"))
					$finish;
				$stop;
			end
		end
	end
endmodule
