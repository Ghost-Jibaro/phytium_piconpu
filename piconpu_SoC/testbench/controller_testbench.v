`timescale 1ns / 1ps

`include "../data_buffer.v"
`include "../npu_axi_slave.v"
`include "../npu_fsm.v"
`include "../npu_reg_file.v"
`include "../PE_array.v"

module controller_testbench ();

    parameter ADDR_WIDTH = 32;
    parameter AXI_DATA_WIDTH = 32;
    parameter AXI_STRB_WIDTH = (AXI_DATA_WIDTH/8);
    parameter AXI_ID_WIDTH = 8;//连接到axi_crossbar中的从设备id位宽需修改为8+$clog2(S_COUNT)

    reg        clk;
    reg        rst;
    reg        reg_we;
    reg [9:0]  reg_addr;
    reg [31:0] reg_wdata;
    wire [31:0] reg_rdata;
    reg        weight_we;
    reg [9:0]  weight_addr;
    reg [31:0] weight_wdata;
    wire [31:0] weight_rdata;
    reg        input_we;
    reg [9:0]  input_addr; 
    reg [31:0] input_wdata;
    wire [31:0] input_rdata;
    reg        output_we;
    reg [9:0]  output_addr;
    wire [31:0] output_wdata;
    wire [31:0] output_rdata;

    wire       weight_en;
    wire [9:0] weight_raddr;
    wire       input_en;
    wire [9:0] input_raddr;
    wire       output_en;
    wire [9:0] output_raddr;
    wire       start_pulse;
    wire [31:0] mat_dim_m;
    wire [31:0] mat_dim_k;
    wire [31:0] mat_dim_n;
    wire       fsm_busy;
    wire       fsm_done;
    wire       pe_en;
    wire       pe_w_en;
    wire       pe_selector;
    wire [31:0] active_left;
    wire [31:0] in_weight_above;
    wire [63:0] out_sum_final;
    reg  [9:0]  weight_start_addr;
    reg  [9:0]  input_start_addr;
    reg  [9:0]  output_start_addr;

    npu_weight_buffer#(
        .DATA_WIDTH_I ( 32 ),
        .DATA_WIDTH_O ( 32 ),
        .ADDR_WIDTH   ( 10 )
    )u_npu_weight_buffer(
        .clk        ( clk        ),
        .we_a       ( weight_we  ),
        .addr_a     ( weight_addr ),
        .din_a      ( weight_wdata ),
        .dout_a     ( weight_rdata ),
        .en_b       ( weight_en       ),
        .addr_b     ( weight_raddr     ),
        .dout_b     ( in_weight_above     )
    );

    npu_input_buffer#(
        .DATA_WIDTH_I ( 32 ),
        .DATA_WIDTH_O ( 32 ),
        .ADDR_WIDTH   ( 10 )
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

    npu_output_buffer#(
        .DATA_WIDTH_I ( 32 ),
        .DATA_WIDTH_O ( 32 ),
        .ADDR_WIDTH   ( 10 )
    )u_npu_output_buffer(
        .clk        ( clk           ),
        .we_a       ( output_we     ),
        .addr_a     ( output_addr   ),
        .dout_a     ( output_rdata  ),
        .en_b       ( output_en     ),
        .addr_b     ( output_raddr  ),
        .din_b      ( out_sum_final )
    );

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

    wire    [31:0]out_weight_final;
    PE_array#(
        .num1             ( 4 ),
        .num2             ( 4 )
    )u_PE_array(
        .CLK              ( clk              ),
        .RESET            ( rst              ),
        .EN               ( pe_en            ),
        .SELECTOR         ( pe_selector      ),
        .W_EN             ( pe_w_en          ),
        .active_left      ( active_left      ),
        .in_weight_above  ( in_weight_above  ),
        .out_weight_final ( out_weight_final ),
        .out_sum_final    ( out_sum_final    )
    );

    // ========================================================
    reg [31:0] r_awaddr;
    reg [31:0] input_data[0:7];
    reg [31:0] weight_data[0:7];
    reg [31:0] reg_data[0:4];
    reg [31:0] output_data[0:7];

    //仿真中手动控制四个buffer的we开关，并匹配对应的地址和数据

    //先后向权重和激活buffer写入数据，手动启we开关，控制写地址，写入四个周期的32bit数据后关闭。

    //等权重与激活矩阵均写入buffer后，向regfile中写入启动数据，每个周期（假设每个周期都axi握手成功）axi地址+4，字地址+1
    //每个周期更换输入的数据，从而操控状态机开始，同时控制矩阵维度

    initial begin
        clk = 0;
        rst = 1;
        $readmemb("input_data.txt", input_data);
        $readmemb("weight_data.txt", weight_data);
        $readmemb("reg_data.txt", reg_data);
        #500 rst = 0;

        #500 
        weight_start_addr = 10'd0;
        input_start_addr = 10'd0;
        output_start_addr = 10'd3;
        weight_we = 1;
        weight_addr = 0;
        weight_wdata = weight_data[0];
        for (integer i = 1; i < 4; i = i + 1) begin
            #200;
            weight_wdata = weight_data[i];
            weight_addr = weight_addr + 1;
        end
        #200 weight_we = 0;

        #500 
        input_we = 1;
        input_addr = 0;
        input_wdata = input_data[0];
        for (integer i = 1; i < 4; i = i + 1) begin
            #200;
            input_wdata = input_data[i];
            input_addr = input_addr + 1;
        end
        #200 input_we = 0;

        #500 
        reg_we = 1;
        reg_addr = 0;
        reg_wdata = reg_data[0];
        for (integer j = 1; j < 5; j = j + 1) begin
            #200;
            reg_wdata = reg_data[j];
            reg_addr = reg_addr + 1;
        end
        #200 reg_we = 0;

        #5000
        output_we = 1;
        output_addr = 10'd3;
        output_data[0] = output_rdata;
        for (integer k = 1; k < 7; k = k + 1) begin
            #200;
            output_data[k] = output_rdata;
            output_addr = output_addr + 1;
        end
        #200 output_we = 0;

        #500 
        weight_start_addr = 10'd7;
        input_start_addr = 10'd7;
        output_start_addr = 10'd3;
        weight_we = 1;
        weight_addr = 7;
        weight_wdata = weight_data[4];
        for (integer i = 5; i < 8; i = i + 1) begin
            #200;
            weight_wdata = weight_data[i];
            weight_addr = weight_addr + 1;
        end
        #200 weight_we = 0;

        #500 
        input_we = 1;
        input_addr = 7;
        input_wdata = input_data[4];
        for (integer i = 5; i < 8; i = i + 1) begin
            #200;
            input_wdata = input_data[i];
            input_addr = input_addr + 1;
        end
        #200 input_we = 0;

        #500 
        reg_we = 1;
        reg_addr = 0;
        reg_wdata = reg_data[0];
        for (integer j = 1; j < 5; j = j + 1) begin
            #200;
            reg_wdata = reg_data[j];
            reg_addr = reg_addr + 1;
        end
        #200 reg_we = 0;

        #5000
        output_we = 1;
        output_addr = 10'd3;
        output_data[0] = output_rdata;
        for (integer k = 1; k < 8; k = k + 1) begin
            #200;
            output_data[k] = output_rdata;
            output_addr = output_addr + 1;
        end
        #200 output_we = 0;

        #2000
        $stop;
    end

    always #100 clk = ~clk;

    initial begin            
        $dumpfile("wave.vcd"); 
        $dumpvars(0, controller_testbench); 
    end

endmodule