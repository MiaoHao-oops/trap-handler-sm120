# RTX 5090 Preemption Trap Handler

根据 [Trapped Handler: A Practical Performance Degradation Attack on NVIDIA vGPU via Preemption Manipulation](https://vgpu.fail/paper.pdf)，在 RTX 5090 上定位抢占 trap handler，分析其保存、退出和恢复流程，并关联已有 GPU context 存储模型。

## 1. 建立可追踪的目标 Context

- [x] `src/minimal.cu` 仅启动一个 block、一个线程，将输入加一写入显存，再复制回 CPU 校验。

- [x] 在本目录执行 `make`，默认使用 `/usr/local/cuda` 工具链，面向 RTX 5090 的 `sm_120` 编译。

## 2. 只读定位 Handler

- [x] 沿目标 context 的页表检查代码映射，寻找 handler 代码。
- [x] 恢复候选代码的完整边界和控制流。

论文提供两个搜索线索：

- handler 包含 `EXIT.PREEMPTED.NO_ATEXIT`。
- 在论文测试配置中，启用 CUDA ASLR 后，handler 与用户代码位于同一个 2 MiB 页面。

### 实验步骤

首先建立 SM120（RTX 5090）的 `EXIT` 指令格式，通过使用 DocumentSASS 从本机 CUDA 13.1 的 `nvdisasm` 提取的描述文件。以下位域来自其中的 `CLASS "exit_"`、`EXIT_MODE` 和 `NO_ATEXIT` 定义。

**EXIT 的位域**

每条指令为 128 bit（16 字节），下表从整条指令的最低位 bit 0 编号。内存按小端序存储：低地址的前 8 字节是 `lo64 = instruction[63:0]`，后 8 字节是 `hi64 = instruction[127:64]`；因此，整条指令的 bit 84 对应 `hi64` 的 bit 20。

| 位位置，从 bit 0 编号 | 字段 |
| --- | --- |
| `[11:0]` 和 `[91]` | 操作码；`EXIT` 的 `[11:0] = 0x94d`，`[91] = 0` |
| `[14:12]`、`[15]` | `Pg` 及其取反标志；默认 `PT = 7`，不取反 |
| `[85:84]` | `mode`：0 无修饰符，1 `KEEPREFCOUNT`，2 `PREEMPTED`，3 无效 |
| `[86]` | `no_atexit`：0 无，1 `NO_ATEXIT` |
| `[89:87]`、`[90]` | `Pp` 及其取反标志；默认 `PT = 7`，不取反 |

`KEEPREFCOUNT` 和 `PREEMPTED` 是同一枚举字段的不同取值，二者互斥；`NO_ATEXIT` 是独立字段，可以与其中任意一个有效取值组合。其余位还包含调度、依赖控制信息及保留位。

**定位 EXIT.PREEMPTED.NO_ATEXIT**

该指令的固定识别字段为：

```text
instruction[91]    = 0
instruction[11:0]  = 0x94d = 0b100101001101
instruction[85:84] = 0b10   // PREEMPTED
instruction[86]    = 1      // NO_ATEXIT
```

将每个候选位置的 16 字节按小端序读取为 `lo64`、`hi64`，可以用下列掩码识别操作码及两个修饰符，允许谓词和调度控制位变化：

```text
(lo64 & 0x0000000000000fff) == 0x000000000000094d
(hi64 & 0x0000000008700000) == 0x0000000000600000
```

完整的 16 字节还再需要满足几个条件才可判定为合法指令：
- 按 GPU 虚拟地址确认 16 字节对齐；
- 用 `nvdisasm -b SM120` 反汇编提取的代码，核对指令合法性。

**恢复边界和逻辑结构**

通过推导的指令编码与字节对齐关系，在 minimal 的 GPU 地址空间中找到了 EXIT.PREEMPTED.NO_ATEXIT，反汇编 [handler.sass](./artifacts/handler/handler.sass)。边界定位到前后包含大量 `0x00` 的字节。

通过反汇编 handler 的调用子过程，还原了它的大致结构和逻辑，核心分析及 C 语言抽象控制流位于 [handler/README.md](./artifacts/handler/README.md)。

## 3. 确认入口和归属

- [ ] 追踪驱动或提交命令中设置 trap 入口的路径，将配置入口与代码地址对应起来。
- [ ] 对比两个独立 context，检查代码内容是否相同、后备物理页是否独立，以及地址如何随生命周期变化。比较虚拟地址时必须带上地址空间身份。

## 4. 分析保存、退出和恢复流程

逐段标注反汇编，回答以下问题：

- 如何判断 trap 原因，如何区分抢占与异常处理？
- 哪些执行状态由软件保存，哪些交给硬件？
- 保存地址如何计算，是否涉及 per-thread、per-warp、per-CTA 区域？
- 保存前后有哪些同步、内存可见性和退出处理？
- 恢复是否使用另一段代码，如何返回被中断的位置？

## 5. 验证参与抢占

使用有界长 kernel 和第二个受控 context，引发正常调度抢占，结合抢占计数与可用的 PC 观测检查 handler 是否执行。验证前先确认观测工具是否改变抢占模式或执行行为，并检查工作负载正确性和实验前后 GPU 健康。

若 PC 观测无法覆盖 handler，明确区分“静态定位已确认”和“运行时入口尚未直接观察”。抢占计数变化只能证明发生了相应事件，不能单独证明执行了某段候选代码。
