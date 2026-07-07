`timescale 1ns / 1ps

/*
 * NPU 控制寄存器堆 (RegFile)
 * 作用: 接收 CPU 配置参数，向 NPU_FSM 输出启动脉冲与维度参数，并反馈执行状态。
 */
module npu_reg_file (
    input  wire        clk,
    input  wire        rst_n,

    // ================= 对接 npu_axi_slave =================
    input  wire        we,         // 寄存器写使能
    input  wire [9:0]  addr,       // 寄存器字地址 (0, 1, 2...)
    input  wire [31:0] wdata,      // CPU 写入的数据
    output reg  [31:0] rdata,      // 供 CPU 读取的数据

    // ================= 对接 npu_fsm (控制核心) =================
    output reg         start_pulse, // 发给 FSM 的启动脉冲 (单周期高电平)
    output reg  [31:0] mat_dim_m,   // 矩阵维度 M
    output reg  [31:0] mat_dim_k,   // 矩阵维度 K
    output reg  [31:0] mat_dim_n,   // 矩阵维度 N

    output reg  [15:0] tile_enable_mask, // 16-bit 掩码，控制 16 个 Tile 的启用状态
    
    input  wire        fsm_busy,    // FSM 反馈：正在计算中
    input  wire        fsm_done     // FSM 反馈：计算刚刚完成 (单周期脉冲)
);

    // 内部状态寄存器
    reg reg_done; // 锁存的完成标志

    // ----------------------------------------------------
    // 1. 写操作逻辑 & 启动脉冲生成
    // ----------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n) begin
            start_pulse <= 1'b0;
            mat_dim_m   <= 32'd4; // 默认 4x4
            mat_dim_k   <= 32'd4;
            mat_dim_n   <= 32'd4;
            tile_enable_mask <= 16'h0000; // 默认全不启用
            reg_done    <= 1'b0;
        end else begin
            // 默认单拍脉冲，拉高一拍后自动回落
            start_pulse <= 1'b0; 

            // 捕获 FSM 发来的硬件完成信号
            if (fsm_done) begin
                reg_done <= 1'b1;
            end

            // 处理 CPU 的写操作
            if (we) begin
                case (addr)
                    10'd0: mat_dim_m <= wdata;
                    10'd1: mat_dim_k <= wdata;
                    10'd2: mat_dim_n <= wdata;
                    10'd3: tile_enable_mask <= wdata[15:0]; // 只取低 16 位作为 Tile 掩码
                    10'd4: begin // CTRL_REG
                        if (wdata[0] == 1'b1) begin
                            start_pulse <= 1'b1; // 产生启动脉冲
                        end
                    end
                    10'd5: begin // STATUS_REG (写 1 清零 W1C)
                        if (wdata[1] == 1'b1) begin
                            reg_done <= 1'b0; // CPU 清除 DONE 标志
                        end
                    end
                    default: ; // 其他地址保留
                endcase
            end
        end
    end

    // ----------------------------------------------------
    // 2. 读操作逻辑 (多路选择器)
    // ----------------------------------------------------
    always @(*) begin
        case (addr)
            10'd4: rdata = 32'd0;
            10'd5: rdata = {30'd0, reg_done, fsm_busy}; // 拼接状态：Bit[1]=DONE, Bit[0]=BUSY
            10'd0: rdata = mat_dim_m;
            10'd1: rdata = mat_dim_k;
            10'd2: rdata = mat_dim_n;
            10'd3: rdata = {16'd0, tile_enable_mask};
            default: rdata = 32'hDEADBEEF;
        endcase
    end

endmodule