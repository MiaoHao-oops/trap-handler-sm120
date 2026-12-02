# Handler 核心功能分析

[handler.sass](./handler.sass) 中最有依据的核心入口候选是 `0x751f5f5f6d00`。它是一个 **trap 入口/分发器**：保护被打断的执行现场，根据动作掩码执行 context 恢复、异常记录、停驻同步或抢占保存，最后通过 `RTT` 返回，或通过 `EXIT.PREEMPTED.NO_ATEXIT` 抢占退出。

## C 语言抽象控制流

下面的代码表达了 handler 的逻辑控制流。其中 `actions` 是查询函数 `query_actions()` 合成的软件动作掩码，handler 的主循环根据 `actions` 取值分发对应子过程。值得关注的是 `actions & 0x01` 和 `actions & 0x10`，它们分别进行 thread 级上下文（即通用寄存器）的保存和恢复过程。

```c
void trap_handler(void)
{
    BPT_DRAIN();
    MACTIVE = 0xffffffff;

    // 保存 R0–R13、PR、trap 返回 PC/掩码及线程控制状态。
    save_trap_scratch();

    // 清理 Rpc、OPT_STACK 等状态，建立 handler 使用的执行环境。
    prepare_handler_state();

    if (GLOBALERRORSTATUS & 0x4)
        SETLMEMBASE(warp_record.lmem_base);

    scratch_sp = 0xffff80;

    for (;;) {
        unsigned actions = query_actions();
        unsigned aux = 0;

        // 各分支按下列顺序检查。
        if (actions & 0x01)
            restore_context();

        if (actions & 0x02)
            aux = hook_9c00(actions);

        if (actions & 0x04)
            mark_warp(aux);

        if (actions & 0x08) {
            record_and_stop();
            continue;
        }

        if (actions & 0x10) {
            save_context();
            EXIT_PREEMPTED_NO_ATEXIT(); // 不执行 RTT，这是一个出口指令
        }

        if (actions & 0x20) {
            stop_and_sync_caches();
            continue;
        }

        if (actions & 0x40)
            aux = unmark_warp();

        if (actions & 0x80)
            hook_e400(aux);

        break;
    }

    restore_trap_scratch();

    // `0x751f5f5f7510` 处的原始编码为 `lo64 = 0x000000000000794f`、`hi64 =
    // 0x000fc00000000000`。它匹配 `CLASS "rtt_"` 的操作码 `0x94f` 和默认 PT 谓词；
    // 结合前方恢复序列，可以高置信度识别为 `RTT`
    RTT();
}
```

## 现场保护、context 保存与两个出口

入口在 local 窗口 `0xffff90–0xffffff` 暂存 R0–R13、PR、TRAP_RETURN_PC、TRAP_RETURN_MASK、Rpc、OPT_STACK、B0 和五个 THREAD_STATE_ENUM，对应 `save_trap_scratch`。正常出口成对恢复这些状态，对应 `restore_trap_scratch`。

`save_context()` / `restore_context()` 则处理更大范围的通用寄存器、统一寄存器、控制状态和共享内存。二者与入口的临时现场保存/恢复分属不同层次。

- **返回路径：** 完成动作处理 -> 恢复临时现场 -> `RTT`。如果执行了 `restore_context()`，trap 返回 PC 等状态可能已经替换为保存的 context 状态。
- **抢占路径：** `actions & 0x10` -> `save_context()` → `EXIT.PREEMPTED.NO_ATEXIT`。它跳过临时现场恢复和 `RTT`。

## 上下文切换推断

很可能存在两级上下文结构。对于任何 engine，外层的 command 供给都通过 channel 实现，这一部分是跨 engine 同构的 engine context。其中包括了比如 PBDMA 的寄存器（GPFIFO 游标，method 等），地址空间（页表基地址 PDB）等。engine context 是由 engine scheduler（esched）来进行调度和切换的。这个过程用 open-gpu-doc 中的术语来描述就是 esched 调度 runlist 中的 TSG。

engine 内部还有一层私有上下文（此处称为 private context），在 compute engine 中，这一层上下文就是 SM 中的通用寄存器，上面的 handler 处理的就是这一层上下文。

compute engine 中上下文切换的过程推测为：

- esched 检测到时间片耗尽，开始进行 engine context 切换并向 SM 发送中断。在这个过程中，esched 已经写好 `actions` 为 `0x10`。
- SM 陷入例外，查询 `actions & 0x10` 为真，保存当前 private context，并执行 `EXIT.PREEMPTED.NO_ATEXIT` 指令。
- `EXIT.PREEMPTED.NO_ATEXIT` 指令执行的硬件副作用未知，但是可以通过普通的 `EXIT` 指令推测。所有 kernel 都由 `EXIT` 结束，当 SM 执行该指令时，SM 之外的一层控制结构就知道“该 kernel 已经执行结束了”。因此可以推测 `EXIT.PREEMPTED.NO_ATEXIT` 也是一条通知外层控制结构的指令，当该指令被执行后，外层控制结构，不妨就假设是 esched，就知道当前 thread 的 private context 已经保存完毕了。
- 接下来，esched 可以在外层直接干预 engine 的上下文切换，它可以修改 private context 的指针，将其改为下一个的。然后，esched 又让 SM 再次陷入例外，进入 handler，这次它将 `actions` 写为 `0x01`。
- SM 第二次下入例外后，进行 `restore_context()` 过程，将下一个 private context 换入，完成上下文切换，而后执行 `RTT`，返回到计算指令流中。

以上过程均根据已知的文档、代码信息推断，仅构成逻辑过程，具体的时序没有经过验证（比如 esched 在什么时候选择下一个 context）。
