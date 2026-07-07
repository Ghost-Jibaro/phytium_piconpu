`timescale 1ns / 1ps

/*
 * NPU 权重缓存 (Weight Buffer)
 * 容量: 1024 x 32-bit (4KB)
 * 物理映射: 伪双端口 SRAM (Port A: 读写, Port B: 只读)
 */
module npu_weight_buffer #(
    parameter DATA_WIDTH_I = 32,
    parameter DATA_WIDTH_O = 128,
    parameter ADDR_WIDTH = 10
)(
    input  wire                  clk,
    
    // ================= Port A: 对接 npu_axi_slave (外部总线) =================
    input  wire                  we_a,       // 外部写使能
    input  wire [ADDR_WIDTH-1:0] addr_a,     // 外部读/写地址
    input  wire [DATA_WIDTH_I-1:0] din_a,      // 外部写入数据
    output reg  [DATA_WIDTH_I-1:0] dout_a,     // 外部读出数据 (供 CPU Debug)

    // ================= Port B: 对接 NPU 状态机 (脉动阵列) =================
    input  wire                  en_b,       // NPU 读使能
    input  wire [ADDR_WIDTH-1:0] addr_b,     // NPU 读地址
    output reg  [DATA_WIDTH_O-1:0] dout_b      // 吐出给阵列的权重数据
);

    // 声明核心存储器阵列 (综合工具会自动将其推断为 BRAM / SRAM 宏)
    reg [DATA_WIDTH_I-1:0] mem [0:(1<<ADDR_WIDTH)-1];

    integer k;
    initial begin
        for(k=0;k<(1<<ADDR_WIDTH);k=k+1)
            mem[k] = 0;
    end

    // Port A: 外部总线的同步读写逻辑
    always @(posedge clk) begin
        if (we_a) begin
            mem[addr_a] <= din_a;
        end
        // 读操作与写操作在同一个时钟沿完成，默认输出旧值，要输出当前写入的数据需要延迟一个时钟周期
        dout_a <= mem[addr_a]; 
    end

    // Port B: NPU 内部的同步只读逻辑
    always @(posedge clk) begin
        if (en_b) begin
            dout_b <= { mem[{addr_b + 10'b11}], 
                        mem[{addr_b + 10'b10}], 
                        mem[{addr_b + 10'b01}], 
                        mem[{addr_b + 10'b00}] };
        end
        else begin
            dout_b <= {DATA_WIDTH_O{1'b0}}; // 不使能时输出全0，避免悬空
        end
    end

endmodule

/*
 * NPU 特征/输入缓存 (Input Buffer)
 * 容量: 1024 x 32-bit × 16(64KB)
 * 物理映射: 伪双端口 SRAM (Port A: 读写, Port B: 只读)
 */
module npu_input_buffer #(
    parameter DATA_WIDTH_I = 32,
    parameter DATA_WIDTH_O = 128,
    parameter ADDR_WIDTH   = 14
)(
    input  wire                  clk,
    
    // ================= Port A: 对接 npu_axi_slave (外部总线) =================
    input  wire                  we_a,       // 外部写使能
    input  wire [ADDR_WIDTH-1:0] addr_a,     // 外部读/写地址
    input  wire [DATA_WIDTH_I-1:0] din_a,      // 外部写入的特征数据
    output reg  [DATA_WIDTH_I-1:0] dout_a,     // 外部读出数据

    // ================= Port B: 对接 NPU 状态机与倾斜网络 =================
    input  wire                  en_b,       // NPU 读使能
    input  wire [ADDR_WIDTH-3:0] addr_b,     // NPU 读地址
    output reg  [DATA_WIDTH_O-1:0] dout_b      // 吐出给倾斜网络的数据
);

    // 核心存储器阵列
    reg [DATA_WIDTH_O-1:0] mem [0:(1<<(ADDR_WIDTH-2))-1];

    integer k;
    initial begin
        for(k=0;k<(1<<(ADDR_WIDTH-2));k=k+1)
            mem[k] = 0;
    end

    integer i;

    // Port A
    // 倾斜写入，32位特征数据每8位偏移给下一个地址
    wire   [1:0] byte_offset;
    wire   [ADDR_WIDTH-3:0] word_addr;
    assign byte_offset = addr_a[1:0]; // 2-bit byte offset
    assign word_addr   = addr_a[ADDR_WIDTH-1:2]; // 10-bit word address
    always @(posedge clk) begin
        if (we_a) begin
            for (i=0; i<4; i=i+1)begin
            mem[word_addr+i+4*byte_offset][(8*i+32*byte_offset) +: 8] <= din_a[8*i +: 8];
            end
        end
        // dout_a <= mem[addr_a]; 
    end

    // Port B
    always @(posedge clk) begin
        if (en_b) begin
            dout_b <= mem[addr_b];
        end
        else begin
            dout_b <= {DATA_WIDTH_O{1'b0}}; // 不使能时输出全0，避免悬空
        end
    end

endmodule

/*
 * NPU 输出/结果缓存 (Output Buffer)
 * 容量: 1024 x 32-bit (4KB)
 * 物理映射: 伪双端口 SRAM (Port A: 外部只读, Port B: NPU只写)
 */
module npu_output_buffer #(
    parameter DATA_WIDTH_I = 32,
    parameter DATA_WIDTH_O = 128,
    parameter ADDR_WIDTH   = 10
)(
    input  wire                    clk,
    
    // ================= Port A: 对接 npu_axi_slave (外部总线) =================
    input  wire                    we_a,       // 外部读使能
    input  wire [ADDR_WIDTH-1:0]   addr_a,     // 外部读地址
    output reg  [DATA_WIDTH_I-1:0]   dout_a,   // 吐给外部 AXI 的计算结果
    // 注意：外部无权向输出仓写入数据！

    // ================= Port B: 对接 NPU 状态机 (阵列输出) =================
    input  wire                    en_b,       // NPU 写使能
    input  wire [ADDR_WIDTH-3:0]   addr_b,     // NPU 写地址
    input  wire [DATA_WIDTH_O*2-1:0]  din_b    // 阵列计算出的结果
);

    // 核心存储器阵列
    // reg [DATA_WIDTH_O-1:0] mem [0:(1<<(ADDR_WIDTH-2))-1];
    reg [DATA_WIDTH_O*2-1:0] mem [0:(1<<(ADDR_WIDTH-3))-1];

    integer k;
    initial begin
        for(k=0;k<(1<<(ADDR_WIDTH-3));k=k+1)
            mem[k] = 0;
    end

    integer i;

    // Port A: 外部总线读取结果
    wire   [2:0] byte_offset;
    wire   [ADDR_WIDTH-4:0] word_addr;
    assign byte_offset = addr_a[2:0]; // 3-bit byte offset
    assign word_addr   = addr_a[ADDR_WIDTH-1:3]; // 7-bit word address
    always @(posedge clk) begin
        if (we_a) begin
            dout_a <= mem[word_addr][32*byte_offset +: 32]; 
        end
        else begin
            dout_a <= {DATA_WIDTH_I{1'b0}}; // 不使能时输出全0，避免悬空
        end
    end

    // Port B: NPU 内部状态机写入结果
    always @(posedge clk) begin
        if (en_b) begin
            // mem[addr_b] <= din_b;
            for (i=0; i<16; i=i+1)begin
                mem[addr_b-i][16*i +: 16] <= din_b[16*i +: 16];
            end
        end
    end

endmodule