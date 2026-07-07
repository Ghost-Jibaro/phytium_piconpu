`timescale 1ns / 1ps

// 标准无毛刺门控时钟单元 (Glitch-Free ICG)
module npu_icg (
    input  wire clk,
    input  wire en,      // 来自寄存器的使能信号
    output wire gclk     // 门控后的时钟
);
    reg latch_en;
    // 采样于 negedge clk 保证 latch_en 仅在 clk 为低电平时更新，从而维持无毛刺门控
    always @(negedge clk) begin
        latch_en <= en;
    end
    assign gclk = clk & latch_en;
endmodule

/*
 * NPU 多核处理核心 (Multi-Tile Core)
 * 规格: 4 个 16x16 脉动阵列 (峰值 1024 MACs)
 * 特性: 数据广播复用 + 动态时钟门控 (Clock Gating)
 */
module npu_multi_tile_core (
    input  wire clk,
    input  wire rst_n,

    // CPU 传入的动态配置掩码 (控制开启几个 Tile，来自 RegFile)
    input  wire [15:0] tile_enable_mask,

    // NPU FSM 传入的全局控制信号
    input  wire global_pe_en,
    input  wire global_pe_w_en,
    input  wire global_pe_selector,

    // ================= 128-bit 内部宽总线 =================
    // 假设 Buffer 内部读出已经是 128-bit (16 个 8-bit 数据)
    input  wire [127:0] shared_active_left, // 广播给所有启用的 Tile

    // 每个 tile 的 weight_above 宽度为 128 位，共 16 个 tile --> 总宽度 16*128
    // 每个 tile 的 out_sum 宽度为 256 位，共 16 个 tile --> 总宽度 16*256
    input  wire [16*128-1:0] weight_above_flat,
    output wire [16*256-1:0] out_sum_flat
);

    // ================= 1. 实例化独立的门控时钟 (ICG) =================
    wire [15:0] gclk;
    
    // 只有当全局允许计算 (global_pe_en) 且 对应的 Tile 被掩码选中时，才开启时钟
    genvar n;
    generate
        for (n = 0; n < 16; n = n + 1)
        begin : icg_gen
            npu_icg icg(
                .clk        (clk),
                .en         (global_pe_en & tile_enable_mask[n]),
                .gclk       (gclk[n])
            );
        end
    endgenerate

    // ================= 2. 实例化 16 个 16x16 阵列 =================

    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1)
        begin : tile_gen
            // 为每个 tile 创建局部切片线束并连接
            wire [127:0] in_weight_above_i;
            wire [255:0] out_sum_i;

            // 从平坦总线中提取第 i 路权重
            assign in_weight_above_i = weight_above_flat[(i*128+127):(i*128)];
            // 将每个 tile 的输出连接回平坦输出总线
            assign out_sum_flat[(i*256+255):(i*256)] = out_sum_i;

            PE_array #(.num1(16), .num2(16)) tile (
                .CLK             (gclk[i]),
                .RESET           (~rst_n),
                .EN              (global_pe_en),
                .SELECTOR        (global_pe_selector),
                .W_EN            (global_pe_w_en),
                .active_left     (shared_active_left),
                .in_weight_above (in_weight_above_i),
                .out_weight_final(),          // 悬空
                .out_sum_final   (out_sum_i)
            );
        end
    endgenerate

endmodule