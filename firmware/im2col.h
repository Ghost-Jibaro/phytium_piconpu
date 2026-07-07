#ifndef IM2COL_H
#define IM2COL_H

#include <stdint.h>

/**
 * CPU 执行 Im2Col (专为 Layer 2 打造)
 * 输入形状: Pool1 的输出 12x12 图像，展平为 144 行，每行 16 元素 (仅前 6 个有效通道)
 * 输出形状: Conv2 的输入，8x8 次滑动，每次包含 6x5x5=150 个特征，补齐为 64x160 矩阵
 */
void im2col_layer2(int8_t pool_in[144][16], int8_t col_out[64][160]) {
    
    // 初始化输出全为 0 (自动补齐后面剩余的 10 列)
    for (int r = 0; r < 64; r++) {
        for (int c = 0; c < 160; c++) {
            col_out[r][c] = 0;
        }
    }

    // 遍历输出的 8x8 特征图 (滑动步长为 1)
    for (int out_h = 0; out_h < 8; out_h++) {
        for (int out_w = 0; out_w < 8; out_w++) {
            
            int out_row_idx = out_h * 8 + out_w; // 对应 64 行中的哪一行
            
            // 遍历 6 个通道
            for (int c = 0; c < 6; c++) {
                // 遍历 5x5 的卷积核窗口
                for (int kh = 0; kh < 5; kh++) {
                    for (int kw = 0; kw < 5; kw++) {
                        
                        // 1. 寻找在输入 12x12 特征图中的原始行列
                        int in_h = out_h + kh;
                        int in_w = out_w + kw;
                        int in_flat_row = in_h * 12 + in_w;
                        
                        // 2. 获取特征值
                        int8_t val = pool_in[in_flat_row][c];
                        
                        // 3. 计算在 Im2Col 矩阵中的列偏移 (匹配 PyTorch 的 Flatten 顺序)
                        int out_col_idx = c * 25 + kh * 5 + kw;
                        
                        // 4. 写入
                        col_out[out_row_idx][out_col_idx] = val;
                    }
                }
            }
        }
    }
}

#endif