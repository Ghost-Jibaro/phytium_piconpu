import torch
import torch.nn as nn
import torch.optim as optim
from torchvision import datasets, transforms
import numpy as np

# ==========================================
# 1. 定义标准的 LeNet-5 网络结构
# ==========================================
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

# ==========================================
# 2. 训练网络 (标准浮点训练)
# ==========================================
def train_model(epochs=3):
    transform = transforms.Compose([transforms.ToTensor()])
    print("加载 MNIST 数据集并开始浮点模型训练...")
    train_dataset = datasets.MNIST(root='./data', train=True, download=True, transform=transform)
    test_dataset  = datasets.MNIST(root='./data', train=False, download=True, transform=transform)
    
    train_loader = torch.utils.data.DataLoader(train_dataset, batch_size=64, shuffle=True)
    test_loader  = torch.utils.data.DataLoader(test_dataset, batch_size=1000, shuffle=False)

    model = LeNet5()
    criterion = nn.CrossEntropyLoss()
    optimizer = optim.Adam(model.parameters(), lr=0.002)

    for epoch in range(1, epochs + 1):
        model.train()
        total_loss = 0
        for data, target in train_loader:
            optimizer.zero_grad()
            output = model(data)
            loss = criterion(output, target)
            loss.backward()
            optimizer.step()
            total_loss += loss.item()
            
        # 测试浮点模型精度
        model.eval()
        correct = 0
        with torch.no_grad():
            for data, target in test_loader:
                pred = model(data).argmax(dim=1, keepdim=True)
                correct += pred.eq(target.view_as(pred)).sum().item()
        
        acc = 100. * correct / len(test_loader.dataset)
        print(f"Epoch {epoch}/{epochs} | Loss: {total_loss/len(train_loader):.4f} | 浮点模型准确率: {acc:.2f}%")
        
    return model, test_dataset

# ==========================================
# 3. 硬件对齐与量化导出
# ==========================================
def quantize_int8(tensor_fp32, limit=63):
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

def export_full_lenet(model, test_dataset):
    print("\n训练完成!开始提取参数并应用 limit=31 的硬件防溢出量化...")
    
    # 强制将权重在 [-15, 15] 之间进行截断
    w_c1 = quantize_int8(model.conv1.weight.data.numpy(), limit=31).reshape(6, 25).T
    packed_c1 = pad_and_pack_weight(w_c1, 32, 16)
    
    w_c2 = quantize_int8(model.conv2.weight.data.numpy(), limit=31).reshape(16, 150).T
    packed_c2 = pad_and_pack_weight(w_c2, 160, 16)
    
    w_fc1 = quantize_int8(model.fc1.weight.data.numpy(), limit=31).T 
    packed_fc1 = pad_and_pack_weight(w_fc1, 256, 128) 
    
    w_fc2 = quantize_int8(model.fc2.weight.data.numpy(), limit=31).T 
    packed_fc2 = pad_and_pack_weight(w_fc2, 128, 96)  
    
    w_fc3 = quantize_int8(model.fc3.weight.data.numpy(), limit=31).T 
    packed_fc3 = pad_and_pack_weight(w_fc3, 96, 16)   

    # ================= [获取首张测试图像] =================
    img, label = test_dataset[0]
    img_int8 = quantize_int8(img.squeeze().numpy(), limit=127) # 图像特征保持 127
    
    im1_col = np.zeros((576, 25), dtype=np.int8)
    idx = 0
    for i in range(24):
        for j in range(24):
            im1_col[idx, :] = img_int8[i:i+5, j:j+5].flatten()
            idx += 1
            
    im1_col_padded = np.zeros((576, 32), dtype=np.int8)
    im1_col_padded[:, :25] = im1_col
    chunk0 = im1_col_padded[:, 0:16].flatten()
    chunk1 = im1_col_padded[:, 16:32].flatten()
    packed_img1 = np.concatenate([chunk0, chunk1])

    # ================= [导出头文件] =================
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
        f.write(f"// TRUE LABEL: {label}\n")
        
    print(f"导出完成！目标数字: {label}。")
    print("权重已导出，接下来请执行 make test 启动仿真。")

if __name__ == "__main__":
    # 训练 3 个 Epoch
    trained_model, dataset = train_model(epochs=3)
    export_full_lenet(trained_model, dataset)
