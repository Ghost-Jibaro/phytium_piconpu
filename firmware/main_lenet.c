#include "firmware.h"
#include "lenet_weights.h" 
#include "pool2d.h"
#include "im2col.h"

// ================= NPU 内存与寄存器映射 =================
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

#define NPU_WEIGHT_BUF 0x50010000
#define NPU_INPUT_BUF  0x50020000
#define NPU_OUTPUT_BUF 0x50030000

// ================= Layer 1 & 2 缓存 =================
int32_t final_Y1_batch[72][16] = {0}; 
int8_t  conv1_out_int8[576][16]; 
int8_t  pool1_out_int8[144][16];
int16_t temp_npu_out1[72][16];   

int8_t  im2col2_buffer[64][160];  
int32_t final_Y2_raw[64][16] = {0};
int8_t  conv2_out_int8[64][16];
int8_t  pool2_out_int8[16][16];
int16_t temp_npu_out2[64][16];    

// ================= 全连接层缓存 =================
int32_t fc1_raw[128] = {0};
int8_t  fc1_out[128] = {0};

int32_t fc2_raw[96] = {0};
int8_t  fc2_out[96] = {0};

int32_t fc3_raw[16] = {0}; // 最终的分类 Logits

int16_t temp_fc_out[16]; // FC层 M=1, 只需接 1x16 结果

void main(void) {
    print_str("\n=============================================\n");
    print_str("     LeNet-5 NPU Full Heterogeneous Inference\n");
    print_str("=============================================\n");
    
    // ================== [Layer 1: Conv1 & Pool1] ==================
    print_str("[1/5] Executing Conv1 & Pool1 (576 x 16)...\n");
    NPU_DIM_M = 72; 
    NPU_DIM_K = 16;
    NPU_DIM_N = 16;
    TILE_ABLE = 0x0001; 
    
    for (int b = 0; b < 8; b++) {
        for (int i = 0; i < 72; i++) { for (int j = 0; j < 16; j++) final_Y1_batch[i][j] = 0; }

        for (int k_c = 0; k_c < 2; k_c++) {
            uint32_t src_offset = (k_c * 576 * 16) + (b * 72 * 16);
            CDMA_SRC = (uint32_t)&TEST_IMAGE_IM2COL_576x32[src_offset];
            CDMA_DST = NPU_INPUT_BUF; CDMA_LEN = 1152; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 
            
            CDMA_SRC = (uint32_t)&W_CONV1_32x16[k_c * 256]; 
            CDMA_DST = NPU_WEIGHT_BUF; CDMA_LEN = 256; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 
            
            NPU_CTRL = 1; // trigger
            
            CDMA_SRC = NPU_OUTPUT_BUF + 0x200; 
            CDMA_DST = (uint32_t)&temp_npu_out1[0][0]; 
            CDMA_LEN = 2304; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 
            
            for(int r = 0; r < 72; r++) {
                for(int c = 0; c < 16; c++) final_Y1_batch[r][c] += temp_npu_out1[r][c];
            }
        }
        for (int r = 0; r < 72; r++) {
            int global_row = b * 72 + r; 
            for (int c = 0; c < 6; c++) {
                int32_t scaled_val = final_Y1_batch[r][c] >> 6; 
                if (scaled_val < 0) scaled_val = 0; 
                if (scaled_val > 127) scaled_val = 127; 
                conv1_out_int8[global_row][c] = (int8_t)scaled_val;
            }
        }
    }
    max_pool2d_1(conv1_out_int8, pool1_out_int8);

    // ================== [Layer 2: Conv2 & Pool2] ==================
    print_str("[2/5] Executing CPU Im2Col & NPU Conv2...\n");
    im2col_layer2(pool1_out_int8, im2col2_buffer);

    NPU_DIM_M = 64; 
    TILE_ABLE = 0x0001; 
    
    for (int k_c2 = 0; k_c2 < 10; k_c2++) {
        for (int row = 0; row < 64; row++) {
            CDMA_SRC = (uint32_t)&im2col2_buffer[row][k_c2 * 16];
            CDMA_DST = NPU_INPUT_BUF + (row * 16); 
            CDMA_LEN = 16; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 
        }

        CDMA_SRC = (uint32_t)&W_CONV2_160x16[k_c2 * 256]; 
        CDMA_DST = NPU_WEIGHT_BUF; CDMA_LEN = 256; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 
        
        NPU_CTRL = 1;
        
        CDMA_SRC = NPU_OUTPUT_BUF + 0x200; 
        CDMA_DST = (uint32_t)&temp_npu_out2[0][0]; 
        CDMA_LEN = 2048; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 
        
        for(int r = 0; r < 64; r++) {
            for(int c = 0; c < 16; c++) final_Y2_raw[r][c] += temp_npu_out2[r][c];
        }
    }

    for (int r = 0; r < 64; r++) {
        for (int c = 0; c < 16; c++) {
            int32_t scaled_val = final_Y2_raw[r][c] >> 6; 
            if (scaled_val < 0) scaled_val = 0; 
            if (scaled_val > 127) scaled_val = 127; 
            conv2_out_int8[r][c] = (int8_t)scaled_val;
        }
    }
    max_pool2d_2(conv2_out_int8, pool2_out_int8);

    // ================== [Layer 3: FC 1] ==================
    print_str("[3/5] Executing FC1 (256 -> 120)...\n");
    // CPU 把 Pool2 的 16x16 结果看作 1x256 向量
    int8_t* fc_input = (int8_t*)&pool2_out_int8[0][0];

    NPU_DIM_M = 1; 
    TILE_ABLE = 0x00FF; // 激活 8 个 Tile (8 * 16 = 128 输出)

    for (int k_c = 0; k_c < 16; k_c++) {
        CDMA_SRC = (uint32_t)&fc_input[k_c * 16];
        CDMA_DST = NPU_INPUT_BUF; CDMA_LEN = 16; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 

        for(int t = 0; t < 8; t++) {
            CDMA_SRC = (uint32_t)&W_FC1_256x128[(k_c * 8 + t) * 256];
            CDMA_DST = NPU_WEIGHT_BUF + (t * 0x1000); 
            CDMA_LEN = 256; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 
        }

        NPU_CTRL = 1;

        for(int t = 0; t < 8; t++) {
            CDMA_SRC = NPU_OUTPUT_BUF + (t * 0x1000) + 0x220;
            CDMA_DST = (uint32_t)&temp_fc_out[0]; 
            CDMA_LEN = 32; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 

            for(int i = 0; i < 16; i++) {
                fc1_raw[t * 16 + i] += temp_fc_out[i];
            }
        }
    }
    for (int i = 0; i < 128; i++) {
        int32_t val = fc1_raw[i] >> 6;
        if(val < 0) val = 0;
        if(val > 127) val = 127;
        fc1_out[i] = (int8_t)val;
    }

    // ================== [Layer 4: FC 2] ==================
    print_str("[4/5] Executing FC2 (120 -> 84)...\n");
    TILE_ABLE = 0x003F; // 激活 6 个 Tile (6 * 16 = 96)

    for (int k_c = 0; k_c < 8; k_c++) {
        CDMA_SRC = (uint32_t)&fc1_out[k_c * 16];
        CDMA_DST = NPU_INPUT_BUF; CDMA_LEN = 16; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 

        for(int t = 0; t < 6; t++) {
            CDMA_SRC = (uint32_t)&W_FC2_128x96[(k_c * 6 + t) * 256];
            CDMA_DST = NPU_WEIGHT_BUF + (t * 0x1000); 
            CDMA_LEN = 256; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 
        }

        NPU_CTRL = 1;

        for(int t = 0; t < 6; t++) {
            CDMA_SRC = NPU_OUTPUT_BUF + (t * 0x1000) + 0x220;
            CDMA_DST = (uint32_t)&temp_fc_out[0]; 
            CDMA_LEN = 32; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 

            for(int i = 0; i < 16; i++) {
                fc2_raw[t * 16 + i] += temp_fc_out[i];
            }
        }
    }
    for (int i = 0; i < 96; i++) {
        int32_t val = fc2_raw[i] >> 6;
        if(val < 0) val = 0;
        if(val > 127) val = 127;
        fc2_out[i] = (int8_t)val;
    }

    // ================== [Layer 5: FC 3] ==================
    print_str("[5/5] Executing FC3 (84 -> 10)...\n");
    TILE_ABLE = 0x0001; // 仅 1 个 Tile

    for (int k_c = 0; k_c < 6; k_c++) {
        CDMA_SRC = (uint32_t)&fc2_out[k_c * 16];
        CDMA_DST = NPU_INPUT_BUF; CDMA_LEN = 16; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 

        CDMA_SRC = (uint32_t)&W_FC3_96x16[k_c * 256];
        CDMA_DST = NPU_WEIGHT_BUF; CDMA_LEN = 256; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 

        NPU_CTRL = 1;

        CDMA_SRC = NPU_OUTPUT_BUF + 0x220;
        CDMA_DST = (uint32_t)&temp_fc_out[0]; 
        CDMA_LEN = 32; CDMA_CTRL = 1; while(CDMA_CTRL & 1); 

        for(int i = 0; i < 16; i++) {
            fc3_raw[i] += temp_fc_out[i];
        }
    }

    // ================== [结果解析与归一化打印] ==================
    print_str("\n========= Final LeNet-5 Predictions =========\n");
    int max_idx = 0;
    int32_t max_val = fc3_raw[0];
    int64_t positive_sum = 0;

    for (int d = 0; d < 10; d++) {
        if (fc3_raw[d] > max_val) {
            max_val = fc3_raw[d];
            max_idx = d;
        }
        if (fc3_raw[d] > 0) positive_sum += fc3_raw[d];
    }

    for (int d = 0; d < 10; d++) {
        print_str("Digit "); print_dec(d); print_str(": "); 
        int prob = 0;
        if (positive_sum > 0 && fc3_raw[d] > 0) {
            prob = (int)(((int64_t)fc3_raw[d] * 100) / positive_sum);
        } else if (positive_sum == 0 && d == max_idx) {
            prob = 100;
        }

        if (prob < 10) print_str(" ");
        print_dec(prob); print_str("%  [");
        
        int bars = prob / 5;
        for (int p = 0; p < 20; p++) {
            if (p < bars) print_str("="); else print_str(" ");
        }
        print_str("]  (Raw: ");

        if (fc3_raw[d] < 0) {
            print_str("-"); print_dec((unsigned int)(-fc3_raw[d]));
        } else {
            print_dec((unsigned int)fc3_raw[d]);
        }
        print_str(")\n");
    }

    print_str("\n=============================================\n");
    print_str("      >>>  NPU PREDICTION WINNER: DIGIT "); 
    print_dec((unsigned int)max_idx); 
    print_str("  <<<\n");
    print_str("=============================================\n");
}