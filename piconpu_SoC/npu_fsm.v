`timescale 1ns / 1ps

/*
 * NPU 核心状态机 (NPU FSM)
 * 架构设定: 适配 In-Memory Skewing (内存预倾斜) 的 Input Buffer
 */
module npu_fsm (
    input  wire        clk,
    input  wire        rst_n,

    // ================= 对接 npu_reg_file (配置与状态) =================
    input  wire        start_pulse,
    input  wire [31:0] mat_dim_m,   // 激活矩阵行数 M
    input  wire [31:0] mat_dim_k,   // 内部维度 K (对于 4x4 为 4)
    input  wire [31:0] mat_dim_n,   // 权重维度 N (对于 4x4 为 4)
    input  wire [9:0]  weight_start_addr,
    input  wire [11:0]  input_start_addr,
    // input  wire [9:0]  output_start_addr,
    output reg         fsm_busy,
    output reg         fsm_done,

    // ================= 对接 Weight Buffer (Port B) =================
    output reg         weight_en,
    output reg  [9:0]  weight_addr,
    
    // ================= 对接 Input Buffer (Port B) =================
    output reg         input_en,
    output reg  [11:0]  input_addr,
    
    // ================= 对接 Output Buffer (Port B) =================
    output reg         output_en,
    output reg  [7:0]  output_addr,
    
    // ================= 对接 脉动阵列 (PE_array) =================
    output reg         pe_en,       // 阵列计算使能
    output wire        pe_w_en,     // 权重加载使能
    output reg         pe_selector  // 乒乓缓冲选择器
);

    // ================= 状态机定义 =================
    localparam S_IDLE        = 3'd0;
    localparam S_LOAD_WEIGHT = 3'd1;
    localparam S_CALC        = 3'd2;
    localparam S_DRAIN       = 3'd3;
    localparam S_DONE        = 3'd4;

    reg [2:0] state, next_state;

    // ================= 内部计数器 =================
    reg [31:0] cnt;
    
    // SRAM 读延迟打拍寄存器
    reg weight_en_d1; 
    reg pe_selector_1; // 计算选择器的打拍寄存器
    // reg input_en_d1;

    assign pe_w_en = weight_en_d1; // 权重加载与 SRAM 读使能同步

    // ================= FSM 状态流转逻辑 =================
    always @(posedge clk) begin
        if (!rst_n) begin
            state <= S_IDLE;
        end else begin
            state <= next_state;
        end
    end

    always @(*) begin
        next_state = state;
        case (state)
            S_IDLE: begin
                if (start_pulse) 
                    next_state = S_LOAD_WEIGHT;
            end
            S_LOAD_WEIGHT: begin
                // 加载权重，高度为 K (4x4阵列即为4行)
                if (cnt == mat_dim_k - 1) 
                    next_state = S_CALC;
            end
            S_CALC: begin
                // 关键修改 1：读取地址长度变为 M + K - 1
                if (cnt == (mat_dim_m + mat_dim_k - 2)) 
                    next_state = S_DRAIN;
            end
            S_DRAIN: begin
                // 关键修改 2：排空等待时间仅剩水平宽度 N
                if (cnt == mat_dim_n - 1) 
                    next_state = S_DONE;
            end
            S_DONE: begin
                next_state = S_IDLE;
            end
            default: next_state = S_IDLE;
        endcase
    end

    reg compute_bank;
    // ================= 数据通路与控制信号生成 =================
    always @(posedge clk) begin
        if (!rst_n) begin
            cnt          <= 0;
            fsm_busy     <= 1'b0;
            fsm_done     <= 1'b0;
            
            weight_en    <= 1'b0;
            weight_addr  <= 0;
            
            input_en     <= 1'b0;
            input_addr   <= 0;
            
            pe_en        <= 1'b0;
            pe_selector  <= 1'b0; 
            pe_selector_1  <= 1'b0; 
            compute_bank <= 1'b0; // 初始状态
            
            weight_en_d1 <= 1'b0;
            // input_en_d1  <= 1'b0;
        end else begin
            // 默认信号归位
            fsm_done     <= 1'b0;
            weight_en    <= 1'b0;
            input_en     <= 1'b0;
            output_en    <= 1'b0;
            
            // 延迟打拍对齐 SRAM
            weight_en_d1 <= weight_en;
            pe_selector <= pe_selector_1; // 计算选择器与权重加载同步切换
            
            case (state)
                S_IDLE: begin
                    cnt <= 0;
                    weight_addr <= weight_start_addr;
                    input_addr  <= input_start_addr;
                    output_addr <= 8'd15;
                    pe_en <= 1'b0;
                    if (start_pulse) begin
                        fsm_busy <= 1'b1;
                        compute_bank <= ~compute_bank;
                        weight_en <= 1'b1; 
                        pe_en <= 1'b1;
                    end else begin
                        fsm_busy <= 1'b0;
                    end
                end

                S_LOAD_WEIGHT: begin
                    pe_en <= 1'b1;
                    if (cnt < mat_dim_k - 1) begin
                        cnt <= cnt + 1;
                        weight_addr <= weight_addr + 4;
                        weight_en <= 1'b1; 
                    end else begin
                        cnt <= 0; 
                        pe_selector_1 <= ~pe_selector_1;
                        input_en <= 1'b1; 
                    end
                end

                S_CALC: begin
                    pe_en <= 1'b1;
                    // 读取倾斜后占据了 M + K - 1 个空间的数据
                    if (cnt < (mat_dim_m + mat_dim_k - 2)) begin
                        cnt <= cnt + 1;
                        input_addr <= input_addr + 1;
                        input_en <= 1'b1; 
                        if (cnt > mat_dim_k - 1) begin
                            output_en <= 1'b1; 
                            output_addr <= output_addr + 1;
                        end else begin
                            output_en <= 1'b0;
                        end
                    end else begin
                        cnt <= 0;
                        output_en <= 1'b1; 
                        output_addr <= output_addr + 1;
                    end
                end

                S_DRAIN: begin
                    pe_en <= 1'b1; // 阵列靠惯性计算
                    // 等待 N 拍以排空最后一块数据
                    output_addr <= output_addr + 1;
                    output_en <= 1'b1;
                    if (cnt < mat_dim_n - 1) begin
                        cnt <= cnt + 1;
                    end else begin
                        cnt <= 0;
                    end
                end

                S_DONE: begin
                    pe_en <= 1'b0;
                    fsm_done <= 1'b1; 
                    fsm_busy <= 1'b0;
                end
            endcase
        end
    end

endmodule