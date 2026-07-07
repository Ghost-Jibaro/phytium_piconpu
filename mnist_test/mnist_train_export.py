import torch
import torch.nn as nn
import torch.optim as optim
from torchvision import datasets, transforms
import numpy as np
from PIL import Image
import os

# ==========================================
# 1. 定义网络结构 (适配 NPU 16x16 阵列)
# ==========================================
class SimpleMLP(nn.Module):
    def __init__(self):
        super(SimpleMLP, self).__init__()
        # 展平后 784 维，隐藏层 256 维，输出 16 维 (取前 10 维)
        self.fc1 = nn.Linear(28 * 28, 256, bias=False) 
        self.relu = nn.ReLU()
        self.fc2 = nn.Linear(256, 16, bias=False)

    def forward(self, x):
        x = x.view(-1, 28 * 28)
        x = self.fc1(x)
        x = self.relu(x)
        x = self.fc2(x)
        return x[:, :10]

# ==========================================
# 2. 模型训练与评估函数
# ==========================================
def train_and_evaluate(epochs=5):
    transform = transforms.Compose([transforms.ToTensor()])
    
    print("正在下载并加载 MNIST 数据集...")
    train_dataset = datasets.MNIST(root='./data', train=True, download=True, transform=transform)
    test_dataset  = datasets.MNIST(root='./data', train=False, download=True, transform=transform)
    
    train_loader = torch.utils.data.DataLoader(train_dataset, batch_size=64, shuffle=True)
    test_loader  = torch.utils.data.DataLoader(test_dataset, batch_size=1000, shuffle=False)

    model = SimpleMLP()
    criterion = nn.CrossEntropyLoss()
    optimizer = optim.Adam(model.parameters(), lr=0.001)

    print(f"\n开始训练，总计 {epochs} 个 Epoch...")
    for epoch in range(1, epochs + 1):
        model.train()
        total_loss = 0
        for batch_idx, (data, target) in enumerate(train_loader):
            optimizer.zero_grad()
            output = model(data)
            loss = criterion(output, target)
            loss.backward()
            optimizer.step()
            total_loss += loss.item()
            
        avg_loss = total_loss / len(train_loader)
        
        # 测试集准确率评估
        model.eval()
        correct = 0
        with torch.no_grad():
            for data, target in test_loader:
                output = model(data)
                pred = output.argmax(dim=1, keepdim=True)
                correct += pred.eq(target.view_as(pred)).sum().item()
                
        accuracy = 100. * correct / len(test_loader.dataset)
        print(f"Epoch {epoch}/{epochs} | 平均 Loss: {avg_loss:.4f} | 测试集准确率: {accuracy:.2f}%")
        
    return model, test_dataset

# ==========================================
# 3. 硬件对齐核心：NPU 重排函数 (已移除冗余字节交换)
# ==========================================
def pack_matrix_for_npu(matrix, is_weight=True):
    """
    针对 NPU 硬件特性的矩阵重排函数
    """
    # 1. 解决脉动阵列瀑布效应：权重矩阵上下翻转
    if is_weight:
        arr = np.flipud(matrix)
    else:
        arr = matrix

    # 将矩阵拉平为 1 维数组
    flat_arr = arr.flatten()

    # 安全检查：确保总长度是 4 的倍数 (适配 32-bit AXI 总线，防止不对齐)
    remainder = len(flat_arr) % 4
    if remainder != 0:
        flat_arr = np.pad(flat_arr, (0, 4 - remainder), 'constant')

    return flat_arr

# ==========================================
# 4. INT8 量化与 C 头文件/Debug文本导出
# ==========================================
def export_to_c_header_batch(model, test_dataset, filename="npu_weights.h"):
    print(f"\n开始导出量化权重与测试图片至 {filename} ...")
    
    w1_fp32 = model.fc1.weight.data.numpy()
    w2_fp32 = model.fc2.weight.data.numpy()

    def quantize_int8(tensor_fp32):
        max_val = np.max(np.abs(tensor_fp32))
        scale = 127.0 / max_val if max_val != 0 else 1.0
        return np.round(tensor_fp32 * scale).astype(np.int8)

    w1_int8 = quantize_int8(w1_fp32)
    w2_int8 = quantize_int8(w2_fp32)

    w1_transposed = w1_int8.T 
    w2_transposed = w2_int8.T 

    # ------------------ 处理 5 张测试图片 ------------------
    print("\n提取并导出 5 张测试图片的原图 (PNG)...")
    img_int8_list = []
    label_list = []
    
    for i in range(5):
        img, label = test_dataset[i]
        
        # 1. 导出原图为 PNG
        img_pixels = (img.squeeze().numpy() * 255).astype(np.uint8)
        img_filename = f"mnist_test_img_{i}_label_{label}.png"
        Image.fromarray(img_pixels).save(img_filename)
        print(f"  -> 已保存原图: {img_filename}")
        
        # 2. 量化并暂存
        img_int8 = quantize_int8(img.numpy()).flatten()
        img_int8_list.append(img_int8)
        label_list.append(label)

    # 将 5 张图片拼接为一个 5x784 的一维长数组
    all_imgs_int8 = np.concatenate(img_int8_list)
    img_packed = pack_matrix_for_npu(all_imgs_int8, is_weight=False)

    # ------------------ W1 / W2 切分与重排 ------------------
    w1_packed_data = []
    for k_c in range(784 // 16):
        for t_idx in range(16):
            block_16x16 = w1_transposed[k_c*16:(k_c+1)*16, t_idx*16:(t_idx+1)*16]
            w1_packed_data.extend(pack_matrix_for_npu(block_16x16, is_weight=True).tolist())

    w2_packed_data = []
    for k_c in range(256 // 16):
        block_16x16 = w2_transposed[k_c*16:(k_c+1)*16, 0:16]
        w2_packed_data.extend(pack_matrix_for_npu(block_16x16, is_weight=True).tolist())

    def to_c_array_string(data_list, array_name):
        hex_list = [f"0x{int(x) & 0xFF:02X}" for x in data_list]
        return f"const uint8_t {array_name}[{len(hex_list)}] = {{{', '.join(hex_list)}}};\n"

    with open(filename, "w") as f:
        f.write("#include <stdint.h>\n\n")
        f.write(to_c_array_string(w1_packed_data, "W1_784x256"))
        f.write(to_c_array_string(w2_packed_data, "W2_256x16"))
        
        f.write(f"// Ground Truth Labels for the 5 images: {label_list}\n")
        f.write(f"const uint8_t TEST_LABELS[5] = {{{', '.join(map(str, label_list))}}};\n\n")
        
        f.write(f"// Batch Test Images Data (5 x 784)\n")
        f.write(to_c_array_string(img_packed.tolist(), "TEST_IMAGES_5x784"))

    print("\n导出完成! 你可以去编译执行 Batch 推理了。")

if __name__ == "__main__":
    trained_model, test_dataset = train_and_evaluate(epochs=5)
    export_to_c_header_batch(trained_model, test_dataset)
# def export_to_c_header_and_debug(model, test_dataset, filename="npu_weights.h", debug_file="debug_matrices.txt"):
#     print(f"\n开始导出量化权重至 {filename} 并生成验证模型 {debug_file} ...")
    
#     w1_fp32 = model.fc1.weight.data.numpy()
#     w2_fp32 = model.fc2.weight.data.numpy()

#     def quantize_int8(tensor_fp32):
#         max_val = np.max(np.abs(tensor_fp32))
#         scale = 127.0 / max_val if max_val != 0 else 1.0
#         return np.round(tensor_fp32 * scale).astype(np.int8)

#     w1_int8 = quantize_int8(w1_fp32)
#     w2_int8 = quantize_int8(w2_fp32)

#     w1_transposed = w1_int8.T # 形状: (784, 256)
#     w2_transposed = w2_int8.T # 形状: (256, 16)

#     img, label = test_dataset[0] 
#     img_int8 = quantize_int8(img.numpy()).flatten()

#     # 将 [1, 28, 28] 的张量转换回 0-255 的灰度像素矩阵
#     img_pixels = (img.squeeze().numpy() * 255).astype(np.uint8)
#     # 保存为本地图片
#     Image.fromarray(img_pixels).save(f"mnist_test_image_label_{label}.png")

    # =========================================================
    # [核心新增]：导出非零的 16x16 矩阵块，供 GTKWave 黄金比对
    # =========================================================
    # with open(debug_file, "w") as f:
    #     # 取第 12 个 Chunk (大概对应第 192~207 列，因为第 203 列左右开始有非零笔迹输入)
    #     debug_chunk_idx = 12
    #     start_col = debug_chunk_idx * 16
    #     end_col = (debug_chunk_idx + 1) * 16
        
    #     raw_input_1x16 = img_int8[start_col:end_col]
        
    #     # 提取 Tile 0 和 Tile 1 对应的该 Chunk 权重块
    #     raw_w1_16x16_tile0 = w1_transposed[start_col:end_col, 0:16]
    #     raw_w1_16x16_tile1 = w1_transposed[start_col:end_col, 16:32]
        
    #     f.write("=== NPU 黄金参考模型 (Golden Reference) ===\n")
    #     f.write("本文件展示了未经任何硬件翻转处理的最原始 INT8 矩阵数据。\n")
    #     f.write(f"当前选取的特征分块为 Chunk {debug_chunk_idx} (对应原图第 {start_col}~{end_col-1} 个像素)。\n")
    #     f.write("请在 GTKWave 中抓取 NPU 在此时钟周期的计算过程，并与以下数值进行精确比对。\n\n")
        
    #     f.write(f"1. 原始特征输入矩阵 (X) - Layer 1, Chunk {debug_chunk_idx} (1行 x 16列):\n")
    #     f.write(np.array2string(raw_input_1x16, separator=', ') + "\n\n")
        
    #     f.write(f"2. 原始权重矩阵 (W1) - Layer 1, Chunk {debug_chunk_idx}, Tile 0 (16行 x 16列):\n")
    #     f.write(np.array2string(raw_w1_16x16_tile0, separator=', ') + "\n\n")
        
    #     f.write(f"3. 原始权重矩阵 (W1) - Layer 1, Chunk {debug_chunk_idx}, Tile 1 (16行 x 16列):\n")
    #     f.write(np.array2string(raw_w1_16x16_tile1, separator=', ') + "\n\n")
        
    #     # 强制转换为 int32 以防止 Numpy 乘加溢出
    #     expected_mac_tile0 = np.dot(raw_input_1x16.astype(np.int32), raw_w1_16x16_tile0.astype(np.int32))
    #     expected_mac_tile1 = np.dot(raw_input_1x16.astype(np.int32), raw_w1_16x16_tile1.astype(np.int32))
        
    #     f.write(f"4. 预期计算结果 (Y = X * W1_Tile0) - 仅这 16x16 块的乘加和 (1行 x 16列):\n")
    #     f.write("这些数值是该周期 PE 阵列 Tile 0 底端应该吐出的绝对正确的 16-bit 累加结果！\n")
    #     f.write(np.array2string(expected_mac_tile0, separator=', ') + "\n\n")

    #     f.write(f"5. 预期计算结果 (Y = X * W1_Tile1) - 仅这 16x16 块的乘加和 (1行 x 16列):\n")
    #     f.write("这些数值是该周期 PE 阵列 Tile 1 底端应该吐出的绝对正确的 16-bit 累加结果！\n")
    #     f.write(np.array2string(expected_mac_tile1, separator=', ') + "\n\n")

#     # =========================================================
#     # 正常 C 语言数组导出
#     # =========================================================
#     w1_packed_data = []
#     for k_c in range(784 // 16):
#         for t_idx in range(16):
#             block_16x16 = w1_transposed[k_c*16:(k_c+1)*16, t_idx*16:(t_idx+1)*16]
#             w1_packed_data.extend(pack_matrix_for_npu(block_16x16, is_weight=True).tolist())

#     w2_packed_data = []
#     for k_c in range(256 // 16):
#         block_16x16 = w2_transposed[k_c*16:(k_c+1)*16, 0:16]
#         w2_packed_data.extend(pack_matrix_for_npu(block_16x16, is_weight=True).tolist())

#     img_packed = pack_matrix_for_npu(img_int8, is_weight=False)

#     def to_c_array_string(data_list, array_name):
#         hex_list = [f"0x{int(x) & 0xFF:02X}" for x in data_list]
#         return f"const uint8_t {array_name}[{len(hex_list)}] = {{{', '.join(hex_list)}}};\n"

#     with open(filename, "w") as f:
#         f.write("#include <stdint.h>\n\n")
#         f.write(to_c_array_string(w1_packed_data, "W1_784x256"))
#         f.write(to_c_array_string(w2_packed_data, "W2_256x16"))
#         f.write(f"// Ground Truth: {label}\n")
#         f.write(to_c_array_string(img_packed.tolist(), "TEST_IMAGE_1x784"))

#     print("导出成功！")

# if __name__ == "__main__":
#     trained_model, test_dataset = train_and_evaluate(epochs=2)
#     export_to_c_header_and_debug(trained_model, test_dataset)

# # ==========================================
# # 4. INT8 量化与 C 头文件导出
# # ==========================================
# def export_to_c_header(model, test_dataset, filename="npu_weights.h"):
#     print(f"\n开始进行 INT8 量化与物理内存重排，导出至 {filename} ...")
    
#     # 提取浮点权重并转为 Numpy
#     w1_fp32 = model.fc1.weight.data.numpy() # 形状: (256, 784)
#     w2_fp32 = model.fc2.weight.data.numpy() # 形状: (16, 256)

#     # 简单对称量化
#     def quantize_int8(tensor_fp32):
#         max_val = np.max(np.abs(tensor_fp32))
#         scale = 127.0 / max_val if max_val != 0 else 1.0
#         return np.round(tensor_fp32 * scale).astype(np.int8)

#     w1_int8 = quantize_int8(w1_fp32)
#     w2_int8 = quantize_int8(w2_fp32)

#     # 线性代数：NPU 期望 W 矩阵被右乘 (X * W)，所以必须转置
#     w1_transposed = w1_int8.T # 形状: (784, 256)
#     w2_transposed = w2_int8.T # 形状: (256, 16)

#     # ------------------ W1 切分与重排 (16 个 Tile 并行) ------------------
#     w1_packed_data = []
#     for k_c in range(784 // 16):
#         for t_idx in range(16):
#             block_16x16 = w1_transposed[k_c*16:(k_c+1)*16, t_idx*16:(t_idx+1)*16]
#             block_packed = pack_matrix_for_npu(block_16x16, is_weight=True)
#             w1_packed_data.extend(block_packed.tolist())

#     # ------------------ W2 切分与重排 (仅 1 个 Tile 运行) ------------------
#     w2_packed_data = []
#     for k_c in range(256 // 16):
#         block_16x16 = w2_transposed[k_c*16:(k_c+1)*16, 0:16] # 只有前16列
#         block_packed = pack_matrix_for_npu(block_16x16, is_weight=True)
#         w2_packed_data.extend(block_packed.tolist())

#     # ------------------ 测试图片量化与重排 ------------------
#     img, label = test_dataset[0] # 取测试集第一张图片
#     img_int8 = quantize_int8(img.numpy())
#     # 特征矩阵不需要上下翻转，is_weight=False
#     img_packed = pack_matrix_for_npu(img_int8, is_weight=False)

#     # 格式化导出为 C 语言十六进制数组
#     def to_c_array_string(data_list, array_name):
#         hex_list = [f"0x{int(x) & 0xFF:02X}" for x in data_list]
#         array_content = ", ".join(hex_list)
#         return f"const uint8_t {array_name}[{len(hex_list)}] = {{{array_content}}};\n"

#     with open(filename, "w") as f:
#         f.write("// Auto-generated INT8 Weights for Custom NPU\n")
#         f.write("#include <stdint.h>\n\n")
        
#         f.write(to_c_array_string(w1_packed_data, "W1_784x256"))
#         f.write(to_c_array_string(w2_packed_data, "W2_256x16"))
        
#         f.write(f"// Test Image Ground Truth Label: {label}\n")
#         f.write(to_c_array_string(img_packed.tolist(), "TEST_IMAGE_1x784"))

#     print("导出成功！你可以去重新编译 C 代码进行仿真了。")

# if __name__ == "__main__":
#     trained_model, test_dataset = train_and_evaluate(epochs=5)
#     export_to_c_header(trained_model, test_dataset)