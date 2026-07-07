**文件清单及代码清单**：

1. `piconpu_SoC文件夹`：系统中大部分模块的rtl代码均位于此，主要文件包括：
   - `SoC_top.v`：本异构系统的顶层文件夹
   - `axi_crossbar_wrap_2×4.v`：系统的2×4 AXI总线互连结构，连接各模块
   - `npu_top.v`：NPU的顶层文件
   - `npu_axi_slave`：接收AXI4信号并转换为对内部buffer的读写逻辑
   - `data_buffer.v`：三类缓冲数据的buffer
   - `PE_array.v`：PE阵列源码，由多个`PE.v`构成行，多个`PE_row.v`组成阵列
2. `firmware文件夹`： 内部包含原picorv32项目内的固件程序，以及用于测试CPU的`irq.c`等程序。现新增部分文件：
   - `main.c`：驱动NPU进行AI推理的C程序。向CPU发送各类CDMA存取信号进行SRAM与NPU之间的数据交换，AI推理完成后进行结果分析并print推理结果。该文件会在编译后通过`section.lds`与其他启动文件链接，最后写入到SRAM里等待CPU读取执行
   - `npu_weights.h`：包含离线pytorch训练出神经网络的两个权重矩阵，以及用于测试NPU功能的测试图像矩阵
   - `im2col.h`：将对图像的卷积操作拉长为对大型矩阵的乘法运算
   - `pool2d.h`：实现对卷积运算后矩阵的池化操作
3. `mnist_test文件夹`：包含pytorch训练神经网络的相关文件以及导出的权重矩阵与测试图像
   - `mnist_train_exoprt.py`：完成两层MLP神经网络训练，并导出切分重组后的权重矩阵及测试图片
   - `mnist_test_*_label_*.png`：各测试图片原图
   - `npu_weight.h`：导出的权重矩阵及测试图片矩阵，将拷贝到`firmware`文件夹内
   - `lenet_export.py`：完成LeNet神经网络的训练，并导出各权重矩阵及测试图片
   - `lenet_weights.h`：lenet神经网络训练后导出的权重矩阵及测试图片矩阵，拷贝到`firmware`文件夹内
4. `axi_rtl文件夹` ：包含许多开源的axi协议通信模块，使用到了其中的部分module如`axi_ram.v,axi_cdma`等