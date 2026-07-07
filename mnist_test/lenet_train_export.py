import torch
import torch.nn as nn
import torch.optim as optim
from torchvision import datasets, transforms
import numpy as np

# --- 自定义量化极限 ---
WEIGHT_LIMIT = 31
IMG_LIMIT = 127
RIGHT_SHIFT = 8  # 对应 C 语言中的右移位数

class LeNet5(nn.Module):
    def __init__(self):
        super(LeNet5, self).__init__()
        self.conv1 = nn.Conv2d(1, 6, kernel_size=5, bias=False)
        self.pool1 = nn.MaxPool2d(kernel_size=2, stride=2)
        self.conv2 = nn.Conv2d(6, 16, kernel_size=5, bias=False)
        self.pool2 = nn.MaxPool2d(kernel_size=2, stride=2)
        self.fc1 = nn.Linear(16 * 4 * 4, 120, bias=False)
        self.fc2 = nn.Linear(120, 84, bias=False)
        self.fc3 = nn.Linear(84, 10, bias=False)
        self.relu = nn.ReLU()

    def forward(self, x):
        x = self.pool1(self.relu(self.conv1(x)))
        x = self.pool2(self.relu(self.conv2(x)))
        x = x.view(-1, 16 * 4 * 4)
        x = self.relu(self.fc1(x))
        x = self.relu(self.fc2(x))
        x = self.fc3(x)
        return x

def quantize_int8(tensor_fp32, limit):
    max_val = np.max(np.abs(tensor_fp32))
    scale = limit / max_val if max_val != 0 else 1.0
    return np.round(tensor_fp32 * scale).astype(np.int8)

def pack_matrix_for_npu(matrix, is_weight=True):
    if is_weight: return np.flipud(matrix).flatten()
    return matrix.flatten()

def pad_and_pack_weight(w_transposed, k_pad, n_pad):
    k_orig, n_orig = w_transposed.shape
    w_padded = np.zeros((k_pad, n_pad), dtype=np.int8)
    w_padded[:k_orig, :n_orig] = w_transposed
    packed_data = []
    for k_c in range(k_pad // 16):
        for t_idx in range(n_pad // 16):
            block = w_padded[k_c*16:(k_c+1)*16, t_idx*16:(t_idx+1)*16]
            packed_data.extend(pack_matrix_for_npu(block, is_weight=True).tolist())
    return packed_data

def train_model(epochs=3):
    transform = transforms.Compose([transforms.ToTensor()])
    print("加载 MNIST 并训练...")
    train_dataset = datasets.MNIST(root='./data', train=True, download=True, transform=transform)
    test_dataset  = datasets.MNIST(root='./data', train=False, download=True, transform=transform)
    
    train_loader = torch.utils.data.DataLoader(train_dataset, batch_size=64, shuffle=True)
    model = LeNet5()
    optimizer = optim.Adam(model.parameters(), lr=0.002)

    for epoch in range(1, epochs + 1):
        model.train()
        for data, target in train_loader:
            optimizer.zero_grad()
            loss = nn.CrossEntropyLoss()(model(data), target)
            loss.backward()
            optimizer.step()
        print(f"Epoch {epoch}/{epochs} 完成.")
    return model, test_dataset

def export_and_verify(model, test_dataset):
    print(f"\n提取参数 (Weight Limit = {WEIGHT_LIMIT}, Image Limit = {IMG_LIMIT})...")
    
    # 提取并填充所有权重
    w_c1 = quantize_int8(model.conv1.weight.data.numpy(), limit=WEIGHT_LIMIT).reshape(6, 25).T
    w_c1_pad = np.zeros((32, 16), dtype=np.int8); w_c1_pad[:25, :6] = w_c1
    packed_c1 = pad_and_pack_weight(w_c1, 32, 16)
    
    w_c2 = quantize_int8(model.conv2.weight.data.numpy(), limit=WEIGHT_LIMIT).reshape(16, 150).T
    w_c2_pad = np.zeros((160, 16), dtype=np.int8); w_c2_pad[:150, :] = w_c2
    packed_c2 = pad_and_pack_weight(w_c2, 160, 16)
    
    packed_fc1 = pad_and_pack_weight(quantize_int8(model.fc1.weight.data.numpy(), WEIGHT_LIMIT).T, 256, 128) 
    packed_fc2 = pad_and_pack_weight(quantize_int8(model.fc2.weight.data.numpy(), WEIGHT_LIMIT).T, 128, 96)  
    packed_fc3 = pad_and_pack_weight(quantize_int8(model.fc3.weight.data.numpy(), WEIGHT_LIMIT).T, 96, 16)   

    # 输入图像预处理
    img, label = test_dataset[0]
    img_int8 = quantize_int8(img.squeeze().numpy(), limit=IMG_LIMIT)
    
    im1_col = np.zeros((576, 25), dtype=np.int8)
    idx = 0
    for i in range(24):
        for j in range(24):
            im1_col[idx, :] = img_int8[i:i+5, j:j+5].flatten()
            idx += 1
            
    im1_col_pad = np.zeros((576, 32), dtype=np.int8); im1_col_pad[:, :25] = im1_col
    packed_img1 = np.concatenate([im1_col_pad[:, 0:16].flatten(), im1_col_pad[:, 16:32].flatten()])

    # ================= 模拟硬件计算 (黄金对照) =================
    # Layer 1
    Y1_raw = np.dot(im1_col_pad.astype(np.int32), w_c1_pad.astype(np.int32))
    Y1_quant = np.clip(Y1_raw >> RIGHT_SHIFT, 0, 127).astype(np.int8)
    
    pool1_out = np.zeros((12*12, 16), dtype=np.int8)
    for h in range(12):
        for w in range(12):
            for c in range(6):
                max_v = 0
                for i in range(2):
                    for j in range(2):
                        val = Y1_quant[(h*2+i)*24 + (w*2+j), c]
                        if val > max_v: max_v = val
                pool1_out[h*12+w, c] = max_v

    # Layer 2
    im2_col = np.zeros((64, 150), dtype=np.int8)
    idx = 0
    for i in range(8):
        for j in range(8):
            patch = np.zeros((6, 5, 5), dtype=np.int8)
            for c in range(6):
                for kh in range(5):
                    for kw in range(5):
                        patch[c, kh, kw] = pool1_out[(i+kh)*12 + (j+kw), c]
            im2_col[idx, :] = patch.flatten()
            idx += 1
            
    im2_col_pad = np.zeros((64, 160), dtype=np.int8); im2_col_pad[:, :150] = im2_col
    Y2_raw = np.dot(im2_col_pad.astype(np.int32), w_c2_pad.astype(np.int32))
    Y2_quant = np.clip(Y2_raw >> RIGHT_SHIFT, 0, 127).astype(np.int8)

    pool2_out = np.zeros((16, 16), dtype=np.int8)
    for h in range(4):
        for w in range(4):
            for c in range(16):
                max_v = 0
                for i in range(2):
                    for j in range(2):
                        val = Y2_quant[(h*2+i)*8 + (w*2+j), c]
                        if val > max_v: max_v = val
                pool2_out[h*4+w, c] = max_v

    # 写入 Debug
    with open("debug_matrices.txt", "w") as f:
        f.write(f"=== 测试图像 Label: {label} | Weight Limit: {WEIGHT_LIMIT} | Shift: {RIGHT_SHIFT} ===\n\n")
        f.write("【1】Conv1 纯数学累加 FP32等效 (Rows 300~309, Ch 0-5):\n")
        f.write("注：如果 C 语言打印的数据与此不符，出现巨大负数，说明硬件底层的 16-bit 加法器被撑爆了溢出了！\n")
        f.write(np.array2string(Y1_raw[346:356, :6]) + "\n\n")
        
        f.write("【2】Conv1 右移量化并 ReLU (Rows 300~309, Ch 0-5):\n")
        f.write(np.array2string(Y1_quant[346:356, :6]) + "\n\n")
        
        f.write("【3】Pool1 输出 (Rows 78~87, Ch 0-5):\n")
        f.write(np.array2string(pool1_out[72:82, :6]) + "\n\n")

        f.write("【4】Pool2 最终输出 (All 16 Rows, All 16 Ch):\n")
        f.write(np.array2string(pool2_out) + "\n\n")

    # 导出头文件
    def to_c_array(data, name):
        hex_list = [f"0x{int(x) & 0xFF:02X}" for x in data]
        return f"const uint8_t {name}[{len(hex_list)}] = {{{', '.join(hex_list)}}};\n"

    with open("lenet_weights.h", "w") as f:
        f.write("#include <stdint.h>\n\n")
        f.write(to_c_array(packed_c1, "W_CONV1_32x16"))
        f.write(to_c_array(packed_c2, "W_CONV2_160x16"))
        f.write(to_c_array(packed_fc1, "W_FC1_256x128"))
        f.write(to_c_array(packed_fc2, "W_FC2_128x96"))
        f.write(to_c_array(packed_fc3, "W_FC3_96x16"))
        f.write(to_c_array(packed_img1.tolist(), "TEST_IMAGE_IM2COL_576x32"))
    print("对照表 debug_matrices.txt 生成完毕！")

if __name__ == "__main__":
    trained_model, dataset = train_model(epochs=3)
    export_and_verify(trained_model, dataset)