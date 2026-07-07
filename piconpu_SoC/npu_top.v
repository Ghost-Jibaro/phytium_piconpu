`timescale 1ns / 1ps

`include "piconpu_SoC/data_buffer.v"
// `include "piconpu_SoC/npu_axi_slave.v"
// `include "piconpu_SoC/npu_fsm.v"
// `include "piconpu_SoC/npu_reg_file.v"
// `include "piconpu_SoC/PE_array.v"

module npu_top #(
    parameter ADDR_WIDTH = 32,
    parameter AXI_DATA_WIDTH = 32,
    parameter AXI_STRB_WIDTH = (AXI_DATA_WIDTH/8),
    parameter AXI_ID_WIDTH = 8//连接到axi_crossbar中的从设备id位宽需修改为8+$clog2(S_COUNT)
)
(
    input  wire                        clk,
    input  wire                        rst,
    input  wire [AXI_ID_WIDTH-1:0]     s_axi_awid,
    input  wire [ADDR_WIDTH-1:0]       s_axi_awaddr,
    input  wire [7:0]                  s_axi_awlen,
    input  wire [2:0]                  s_axi_awsize,
    input  wire [1:0]                  s_axi_awburst,
    input  wire                        s_axi_awlock,
    input  wire [3:0]                  s_axi_awcache,
    input  wire [2:0]                  s_axi_awprot,
    input  wire                        s_axi_awvalid,
    output wire                        s_axi_awready,
    input  wire [AXI_DATA_WIDTH-1:0]   s_axi_wdata,
    input  wire [AXI_STRB_WIDTH-1:0]   s_axi_wstrb,
    input  wire                        s_axi_wlast,
    input  wire                        s_axi_wvalid,
    output wire                        s_axi_wready,
    output wire [AXI_ID_WIDTH-1:0]     s_axi_bid,
    output wire [1:0]                  s_axi_bresp,
    output wire                        s_axi_bvalid,
    input  wire                        s_axi_bready,
    input  wire [AXI_ID_WIDTH-1:0]     s_axi_arid,
    input  wire [ADDR_WIDTH-1:0]       s_axi_araddr,
    input  wire [7:0]                  s_axi_arlen,
    input  wire [2:0]                  s_axi_arsize,
    input  wire [1:0]                  s_axi_arburst,
    input  wire                        s_axi_arlock,
    input  wire [3:0]                  s_axi_arcache,
    input  wire [2:0]                  s_axi_arprot,
    input  wire                        s_axi_arvalid,
    output wire                        s_axi_arready,
    output wire [AXI_ID_WIDTH-1:0]     s_axi_rid,
    output wire [AXI_DATA_WIDTH-1:0]   s_axi_rdata,
    output wire [1:0]                  s_axi_rresp,
    output wire                        s_axi_rlast,
    output wire                        s_axi_rvalid,
    input  wire                        s_axi_rready
);

    wire        reg_we;
    wire [9:0]  reg_addr;
    wire [31:0] reg_wdata;
    wire [31:0] reg_rdata;
    wire [15:0] weight_we_bus;
    wire [9:0]  weight_addr;
    wire [31:0] weight_wdata;
    wire [31:0] weight_rdata;
    wire        input_we;
    wire [13:0]  input_addr; 
    wire [31:0] input_wdata;
    wire [31:0] input_rdata;
    wire [15:0] output_we_bus;
    wire [9:0]  output_addr;
    // wire [31:0] output_wdata;
    // AXI expects a flattened 16-entry read-data bus instead of unpacked arrays
    wire [16*32-1:0] output_rdata_flat;
    wire [9:0]  weight_start_addr;
    wire [11:0]  input_start_addr;
    // wire [11:0]  output_start_addr;

    npu_axi_slave#(
        .C_S_AXI_ID_WIDTH   ( AXI_ID_WIDTH ),
        .C_S_AXI_DATA_WIDTH ( AXI_DATA_WIDTH ),
        .C_S_AXI_ADDR_WIDTH ( ADDR_WIDTH ),
        .C_S_AXI_STRB_WIDTH ( (AXI_DATA_WIDTH/8) )
    )u_npu_axi_slave(
        .clk                ( clk                ),
        .rst                ( rst                ),
        .s_axi_awid         ( s_axi_awid         ),
        .s_axi_awaddr       ( s_axi_awaddr       ),
        .s_axi_awlen        ( s_axi_awlen        ),
        .s_axi_awsize       ( s_axi_awsize       ),
        .s_axi_awburst      ( s_axi_awburst      ),
        .s_axi_awvalid      ( s_axi_awvalid      ),
        .s_axi_awready      ( s_axi_awready      ),
        .s_axi_wdata        ( s_axi_wdata        ),
        .s_axi_wstrb        ( s_axi_wstrb        ),
        .s_axi_wlast        ( s_axi_wlast        ),
        .s_axi_wvalid       ( s_axi_wvalid       ),
        .s_axi_wready       ( s_axi_wready       ),
        .s_axi_bid          ( s_axi_bid          ),
        .s_axi_bresp        ( s_axi_bresp        ),
        .s_axi_bvalid       ( s_axi_bvalid       ),
        .s_axi_bready       ( s_axi_bready       ),
        .s_axi_arid         ( s_axi_arid         ),
        .s_axi_araddr       ( s_axi_araddr       ),
        .s_axi_arlen        ( s_axi_arlen        ),
        .s_axi_arsize       ( s_axi_arsize       ),
        .s_axi_arburst      ( s_axi_arburst      ),
        .s_axi_arvalid      ( s_axi_arvalid      ),
        .s_axi_arready      ( s_axi_arready      ),
        .s_axi_rid          ( s_axi_rid          ),
        .s_axi_rdata        ( s_axi_rdata        ),
        .s_axi_rresp        ( s_axi_rresp        ),
        .s_axi_rlast        ( s_axi_rlast        ),
        .s_axi_rvalid       ( s_axi_rvalid       ),
        .s_axi_rready       ( s_axi_rready       ),
        .reg_we             ( reg_we             ),
        .reg_addr           ( reg_addr           ),
        .reg_wdata          ( reg_wdata          ),
        .reg_rdata          ( reg_rdata          ),
        .weight_we_bus      ( weight_we_bus      ),
        .weight_addr        ( weight_addr        ),
        .weight_wdata       ( weight_wdata       ),
        .weight_rdata       ( weight_rdata       ),
        .input_we           ( input_we           ),
        .input_addr         ( input_addr         ),
        .input_wdata        ( input_wdata        ),
        .input_rdata        ( input_rdata        ),
        .output_we_bus      ( output_we_bus      ),
        .output_addr        ( output_addr        ),
        // .output_wdata       ( output_wdata       ),
        .output_rdata_flat  ( output_rdata_flat  ),
        .weight_start_addr  (weight_start_addr   ),
        .input_start_addr   (input_start_addr    )
        // .output_start_addr  (output_start_addr   )
    );

    wire       weight_en;
    wire [9:0] weight_raddr;
    wire       input_en;
    wire [11:0] input_raddr;
    wire       output_en;
    wire [7:0] output_raddr;
    wire       start_pulse;
    wire [31:0] mat_dim_m;
    wire [31:0] mat_dim_k;
    wire [31:0] mat_dim_n;
    wire [15:0] tile_enable_mask;
    wire       fsm_busy;
    wire       fsm_done;
    wire       pe_en;
    wire       pe_w_en;
    wire       pe_selector;
    wire [127:0] active_left;
    wire [16*128-1:0] in_weight_above_flat;
    wire [16*256-1:0] out_sum_final_flat;


    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1)
        begin : weight_buffer_gen
            npu_weight_buffer#(
                .DATA_WIDTH_I ( 32 ),
                .DATA_WIDTH_O ( 128 ),
                .ADDR_WIDTH   ( 10 )
            )u_npu_weight_buffer(
                .clk        ( clk        ),
                .we_a       ( weight_we_bus[i]  ),
                .addr_a     ( weight_addr ),
                .din_a      ( weight_wdata ),
                .dout_a     (              ),
                .en_b       ( weight_en       ),
                .addr_b     ( weight_raddr     ),
                .dout_b     ( in_weight_above_flat[(i*128+127):(i*128)])
            );
        end
    endgenerate

    npu_input_buffer#(
        .DATA_WIDTH_I ( 32 ),
        .DATA_WIDTH_O ( 128 ),
        .ADDR_WIDTH   ( 14 )
    )u_npu_input_buffer(
        .clk        ( clk         ),
        .we_a       ( input_we    ),
        .addr_a     ( input_addr  ),
        .din_a      ( input_wdata ),
        .dout_a     ( input_rdata ),
        .en_b       ( input_en    ),
        .addr_b     ( input_raddr ),
        .dout_b     ( active_left )
    );


    genvar j;
    generate
        for (j = 0; j < 16; j = j + 1)
        begin : output_buffer_gen
            npu_output_buffer#(
                .DATA_WIDTH_I ( 32 ),
                .DATA_WIDTH_O ( 128 ),
                .ADDR_WIDTH   ( 10 )
            )u_npu_output_buffer(
                .clk        ( clk           ),
                .we_a       ( output_we_bus[j]     ),
                .addr_a     ( output_addr   ),
                .dout_a     ( output_rdata_flat[(j*32+31):(j*32)] ),
                .en_b       ( output_en     ),
                .addr_b     ( output_raddr  ),
                .din_b      ( out_sum_final_flat[(j*256+255):(j*256)])
            );
        end
    endgenerate

    npu_reg_file u_npu_reg_file(
        .clk         ( clk         ),
        .rst_n       ( ~rst        ),
        .we          ( reg_we      ),
        .addr        ( reg_addr    ),
        .wdata       ( reg_wdata   ),
        .rdata       ( reg_rdata   ),
        .start_pulse ( start_pulse ),
        .mat_dim_m   ( mat_dim_m   ),
        .mat_dim_k   ( mat_dim_k   ),
        .mat_dim_n   ( mat_dim_n   ),
        .tile_enable_mask ( tile_enable_mask ),
        .fsm_busy    ( fsm_busy    ),
        .fsm_done    ( fsm_done    )
    );

    npu_fsm u_npu_fsm(
        .clk         ( clk         ),
        .rst_n       ( ~rst        ),
        .start_pulse ( start_pulse ),
        .mat_dim_m   ( mat_dim_m   ),
        .mat_dim_k   ( mat_dim_k   ),
        .mat_dim_n   ( mat_dim_n   ),
        .weight_start_addr  (weight_start_addr   ),
        .input_start_addr   (input_start_addr    ),
        // .output_start_addr  (output_start_addr   ),
        .fsm_busy    ( fsm_busy    ),
        .fsm_done    ( fsm_done    ),
        .weight_en   ( weight_en   ),
        .weight_addr ( weight_raddr ),
        .input_en    ( input_en    ),
        .input_addr  ( input_raddr  ),
        .output_en   ( output_en   ),
        .output_addr ( output_raddr ),
        .pe_en       ( pe_en       ),
        .pe_w_en     ( pe_w_en     ),
        .pe_selector ( pe_selector )
    );

    npu_multi_tile_core u_npu_multi_tile_core(
        .clk                ( clk                ),
        .rst_n              ( ~rst               ),
        .tile_enable_mask   ( tile_enable_mask   ),
        .global_pe_en       ( pe_en              ),
        .global_pe_w_en     ( pe_w_en            ),
        .global_pe_selector ( pe_selector        ),
        .shared_active_left ( active_left        ),
        .weight_above_flat  ( in_weight_above_flat ),
        .out_sum_flat       ( out_sum_final_flat )
    );

endmodule