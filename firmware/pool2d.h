#ifndef POOL2D_H
#define POOL2D_H

#include <stdint.h>

// Layer 1: 24x24 -> 12x12 (输出 144 行, 处理 6 通道)
void max_pool2d_1(int8_t conv_in[576][16], int8_t pool_out[144][16]) {
    for (int h = 0; h < 12; h++) {
        for (int w = 0; w < 12; w++) {
            for (int c = 0; c < 6; c++) {
                int8_t max_val = 0;
                for (int i = 0; i < 2; i++) {
                    for (int j = 0; j < 2; j++) {
                        int row_in = h * 2 + i;
                        int col_in = w * 2 + j;
                        int8_t val = conv_in[row_in * 24 + col_in][c];
                        if (val > max_val) max_val = val;
                    }
                }
                pool_out[h * 12 + w][c] = max_val;
            }
        }
    }
}

// Layer 2: 8x8 -> 4x4 (输出 16 行, 处理 16 通道)
void max_pool2d_2(int8_t conv_in[64][16], int8_t pool_out[16][16]) {
    for (int h = 0; h < 4; h++) {
        for (int w = 0; w < 4; w++) {
            for (int c = 0; c < 16; c++) { // Layer 2 是满 16 通道
                int8_t max_val = 0;
                for (int i = 0; i < 2; i++) {
                    for (int j = 0; j < 2; j++) {
                        int row_in = h * 2 + i;
                        int col_in = w * 2 + j;
                        int8_t val = conv_in[row_in * 8 + col_in][c];
                        if (val > max_val) max_val = val;
                    }
                }
                pool_out[h * 4 + w][c] = max_val;
            }
        }
    }
}

#endif