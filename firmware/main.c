// This is free and unencumbered software released into the public domain.
//
// Anyone is free to copy, modify, publish, use, compile, sell, or
// distribute this software, either in source code form or as a compiled
// binary, for any purpose, commercial or non-commercial, and by any
// means.

#include "firmware.h"
#include "npu_weights.h" // 包含 W1_PACKED 和 INPUT_PACKED

// ================= NPU 内存与寄存器映射 =================
#define SRAM_WEIGHT_ADDR 0x00010000
#define SRAM_INPUT_ADDR  0x00011000
#define SRAM_OUTPUT_ADDR 0x00012000

#define CDMA_BASE 0x40000000 
#define CDMA_SRC  (*(volatile uint32_t*)(CDMA_BASE + 0x00))
#define CDMA_DST  (*(volatile uint32_t*)(CDMA_BASE + 0x04))
#define CDMA_LEN  (*(volatile uint32_t*)(CDMA_BASE + 0x08))
#define CDMA_CTRL (*(volatile uint32_t*)(CDMA_BASE + 0x0C))

#define NPU_BASE  0x50000000
#define NPU_DIM_M  (*(volatile uint32_t*)(NPU_BASE + 0x00))
#define NPU_DIM_K  (*(volatile uint32_t*)(NPU_BASE + 0x04))
#define NPU_DIM_N  (*(volatile uint32_t*)(NPU_BASE + 0x08))
#define TILE_ABLE  (*(volatile uint32_t*)(NPU_BASE + 0x0C))
#define NPU_CTRL   (*(volatile uint32_t*)(NPU_BASE + 0x10))
#define NPU_STAT   (*(volatile uint32_t*)(NPU_BASE + 0x14))

#define NPU_WEIGHT_BUF 0x50010000
#define NPU_INPUT_BUF  0x50020000
#define NPU_OUTPUT_BUF 0x50030000

// ================= 全局缓存 =================
int32_t final_Y1[5][256] = {0}; // 第一层的高精度累加结果
int8_t  layer1_out_int8[5][256]; // 第一层结果量化后，准备送给第二层

int32_t final_Y2[5][16] = {0};  // 第二层的高精度累加结果
int16_t temp_npu_out[5][16];   // CDMA 临时拉取区

// 严格按照标准定义 main(void)
void main(void) {
    print_str("\n--- MNIST NPU Inference Starting (Batch Size = 5) ---\n");

    NPU_DIM_M = 5;
    NPU_DIM_K = 16;
    NPU_DIM_N = 16;
    TILE_ABLE = 0xffff; // 启用全部 16 个阵列
    
    int K_CHUNKS = 49; // 784 / 16
    int NUM_TILES = 16;
    int BLOCK_BYTES = 256; // 16x16 bytes
    
    // ================== [Layer 1 调度循环] ==================
    for (int k_c = 0; k_c < K_CHUNKS; k_c++) {
        
        // 1. 搬运特征矩阵 Input
        for (int m = 0; m < 5; m++) {
            // 每张图片间隔 784 个字节
            CDMA_SRC  = (uint32_t)&TEST_IMAGES_5x784[m * 784 + k_c * 16];
            // 在 Input Buffer 中形成 5x16 的连续物理存放 (每行相隔 16 字节)
            CDMA_DST  = NPU_INPUT_BUF + (m * 16); 
            CDMA_LEN  = 16;
            CDMA_CTRL = 1;
            while(CDMA_CTRL & 1); 
        }
        
        // 2. 搬运 16 个 Tile 的权重 
        for (int t = 0; t < NUM_TILES; t++) {
            uint32_t w_offset = (k_c * NUM_TILES + t) * BLOCK_BYTES;
            CDMA_SRC  = (uint32_t)&W1_784x256[w_offset]; 
            CDMA_DST  = NPU_WEIGHT_BUF + (t * 0x1000); 
            CDMA_LEN  = BLOCK_BYTES;
            CDMA_CTRL = 1;
            while(CDMA_CTRL & 1); 
        }
        
        // 3. 启动并行计算
        NPU_CTRL = 1;
        
        // 4. 将 16 个 Tile 的结果搬回 CPU 并累加
        for (int t = 0; t < NUM_TILES; t++) {
            CDMA_SRC  = NPU_OUTPUT_BUF + (t * 0x1000) + 0x200; //NPU_DIM_M = 1时偏置为0x220
            CDMA_DST  = (uint32_t)&temp_npu_out[0][0]; 
            
            // M=5时，输出产生5行。每行16个INT16(32字节)，5 * 32 = 160 字节
            CDMA_LEN  = 160; 
            CDMA_CTRL = 1;
            while(CDMA_CTRL & 1); 
            
            // 在 CPU 侧为 5 张图片分别累加自己的部分和 (带符号累加)
            for (int m = 0; m < 5; m++) {
                for(int i = 0; i < 16; i++) {
                    final_Y1[m][t * 16 + i] += temp_npu_out[m][i];
                }
            }
        }
    }

    // ================== 激活与量化 ==================
    for (int m = 0; m < 5; m++) {
        for (int idx = 0; idx < 256; idx++) {
            int32_t scaled_val = final_Y1[m][idx];
            
            scaled_val = scaled_val >> 9; // 右移 9 位以降维
            
            if (scaled_val < 0) scaled_val = 0; // ReLU
            if (scaled_val > 127) scaled_val = 127; // 饱和截断
            
            layer1_out_int8[m][idx] = (int8_t)scaled_val;
        }
    }

    // ================== [Layer 2 调度循环] ==================
    print_str("Executing Layer 2...\n");
    NPU_DIM_M = 5;
    NPU_DIM_K = 16;
    NPU_DIM_N = 16;
    TILE_ABLE = 0x0001; // 仅启用 Tile 0

    for (int k_c2 = 0; k_c2 < 16; k_c2++) {
        
        // 1. 搬运 layer1_out_int8 的片段
        for (int m = 0; m < 5; m++) {
            CDMA_SRC  = (uint32_t)&layer1_out_int8[m][k_c2 * 16];
            CDMA_DST  = NPU_INPUT_BUF + (m * 16);
            CDMA_LEN  = 16;
            CDMA_CTRL = 1;
            while(CDMA_CTRL & 1); 
        }
        
        // 2. 搬运 W2 到 NPU_WEIGHT_BUF
        CDMA_SRC  = (uint32_t)&W2_256x16[k_c2 * 256];
        CDMA_DST  = NPU_WEIGHT_BUF; 
        CDMA_LEN  = 256;
        CDMA_CTRL = 1;
        while(CDMA_CTRL & 1); 

        // 3. 启动计算
        NPU_CTRL = 1;
        
        // 4. 搬回 Tile 0 结果并累加
        CDMA_SRC  = NPU_OUTPUT_BUF + 0x200;
        CDMA_DST  = (uint32_t)&temp_npu_out[0][0]; 
        CDMA_LEN  = 160; // 同样抓取 160 字节
        CDMA_CTRL = 1;
        while(CDMA_CTRL & 1);
        
        for (int m = 0; m < 5; m++) {
            for(int j = 0; j < 16; j++) {
                final_Y2[m][j] += temp_npu_out[m][j];
            }
        }
    }

    // ================== [结果解析] ==================
    print_str("\n========= Batch Inference Results =========\n");

    for (int m = 0; m < 5; m++) {
        print_str("\n--- Image "); print_dec((unsigned int)m); 
        print_str(" (True Label: "); print_dec((unsigned int)TEST_LABELS[m]); print_str(") ---\n");

        int max_idx = 0;
        int32_t max_val = final_Y2[m][0];
        int64_t positive_sum = 0;

        // 1. 寻找本图片的最高得分与正数总和
        for (int d = 0; d < 10; d++) {
            if (final_Y2[m][d] > max_val) {
                max_val = final_Y2[m][d];
                max_idx = d;
            }
            if (final_Y2[m][d] > 0) {
                positive_sum += final_Y2[m][d];
            }
        }

        // 2. 仅第一张图片 (m == 0) 详细打印概率与进度条
        if (m == 0) {
            for (int d = 0; d < 10; d++) {
                print_str("Digit "); print_dec(d); print_str(": "); 
                
                int prob = 0;
                if (positive_sum > 0 && final_Y2[m][d] > 0) {
                    prob = (int)(((int64_t)final_Y2[m][d] * 100) / positive_sum);
                } else if (positive_sum == 0 && d == max_idx) {
                    prob = 100;
                }

                if (prob < 10) print_str(" ");
                print_dec(prob); print_str("%  [");
                
                int bars = prob / 5;
                for (int p = 0; p < 20; p++) {
                    if (p < bars) print_str("=");
                    else print_str(" ");
                }
                print_str("]  (Raw: ");

                if (final_Y2[m][d] < 0) {
                    print_str("-"); print_dec((unsigned int)(-final_Y2[m][d]));
                } else {
                    print_dec((unsigned int)final_Y2[m][d]);
                }
                print_str(")\n");
            }
        } 
        // 3. 其余 4 张图片简略打印 Logits 数组
        else {
            print_str("Logits: [");
            for (int d = 0; d < 10; d++) {
                if (final_Y2[m][d] < 0) {
                    print_str("-"); print_dec((unsigned int)(-final_Y2[m][d]));
                } else {
                    print_dec((unsigned int)final_Y2[m][d]);
                }
                if (d < 9) print_str(", ");
            }
            print_str("]\n");
        }

        // 统一输出最终预测结果
        print_str(">>> PREDICTION WINNER: DIGIT "); 
        print_dec((unsigned int)max_idx); 
        print_str(" <<<\n");
    }
}
