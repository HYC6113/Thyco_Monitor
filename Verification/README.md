# 回归验证

日常检查在 Xcode 的 Thyco MonitorTests 目标里，直接执行 Test 即可。下述两个独立程序用于复核底层音频写入和算术模型。它们均在项目根目录运行，不参与应用构建。

## Swift 属性测试

```sh
TEST_RUNNER_THYCO_PROPERTY_ITERATIONS=2000 TEST_RUNNER_THYCO_PROPERTY_SEED=2026122901 \
xcodebuild -project 'Thyco Monitor.xcodeproj' -scheme 'Thyco Monitor' \
  -destination 'platform=macOS' -derivedDataPath .build/Verification \
  CODE_SIGNING_ALLOWED=NO test
```

复现时给出原始环境种子和失败的迭代编号。每项属性使用独立偏移生成随机序列。固定边界表会完整运行，涉及实际窗口动画的随机测试最多执行 20 组。字形内容由游戏自己生成，测试按当前字符选择正确或错误输入。

要在优化模式下复测，在命令中加上 `-configuration Release ENABLE_TESTABILITY=YES`。该选项用于测试目标的 `@testable import`，发布构建沿用项目默认配置。

## 模拟音频设备

```sh
mkdir -p .build/formal
swiftc -swift-version 5 -O -module-cache-path .build/astra-modules \
  'Thyco Monitor/Services/Audio/AudioOutput.swift' Verification/AudioOutputCheck.swift \
  -o .build/formal/audio
.build/formal/audio
```

独立编译单元用同名 Swift 函数模拟 CoreAudio 的属性读写，只接受未知设备 ID。它把所有整数音量和平衡位置组合成连续操作，核对较响声道、静音、改向、恢复和归中，同时检查设备有原生声像控制时独立声道保持原值。保留 `precondition` 检查，避免使用 `-Ounchecked`。模拟函数仅用于此程序，请勿把这个文件加入应用目标。

## 形式化模型

```sh
python3 -m pip install --only-binary=:all: --target .build/formal/deps z3-solver==5.5.0.0
PYTHONPATH=.build/formal/deps python3 Verification/prove.py
```

每项先检查前提可满足，再寻找违反结论的输入。每行 `UNSAT` 表示在所列假设内不存在反例。前提矛盾、求解超时或出现反例均会以非零状态退出。

| 模型 | 验证内容与范围 |
|---|---|
| CPU | UInt32 单项回绕等价于模差。四项扩大到 UInt64 再相加，空闲量不超过总量，总量在 Double 可精确表示的整数范围内 |
| 内存 | 7 个页计数各处于 UInt32 范围，物理内存处于 UInt64 范围。页大小分别为 4、16、64 KiB。检查无符号运算范围和分支恒等式 |
| 路由消息 | 64 位非负缓冲区长度、UInt16 消息长度以及结构体大小不超过步长。检查读取前缀、游标严格前进和两次结构体读取的边界 |
| 回调 | 单个未完成回调经历 1 到 2⁶⁴−1 次代次变更时，令牌不会再相等。并发调度另由 Swift 测试和线程检查覆盖 |
| 双声道 | 归一化偏移在 [−1, 1]。以 IEEE 754 Float32 检查加减得到的增益。乘法采用最近舍入约束，假设 0 和输入峰值均可表示 |

模型独立于 Swift 源码。修改公式、字长、解析条件或舍入规则时，同步检查模型与 Swift 属性测试。硬件、AppKit 时序和系统服务仍需实机检查。

## 热插拔和资源释放压力测试

在项目根目录运行以下命令。脚本先用模拟设备跑 2,000 轮热插拔，再在另一个进程里只读访问本机服务。它不会切换输出设备、写入音量、重启系统服务或执行外网测速。

```sh
bash Verification/run-stress.sh all 1000
```

首个参数也可以选择 `power`、`audio`、`scheduler`、`network`、`battery`、`hardware`、`storage`。第二个参数控制实机循环次数。复测电源端口时用 `power`，只需单独运行实机程序时可复用编译结果。

```sh
leaks --atExit -- .build/Verification/ResourceStress power 1000
```

模拟器会核对设备编号复用、并发通知、注册失败、设备信息暂时缺失、服务重置和过期回调。所有成功注册最终都应被注销或随服务重置失效。实机程序检查每轮控制对象的弱引用，并每 50 轮打印常驻内存 KiB、编号 0 至 1023 中打开的文件描述符数、Mach 端口总数、主机发送权引用数、接收权数和失效端口名数。第 0 轮用于预热。程序退出时使用 macOS 的 leaks 工具。请同时看资源计数随时间的变化，进程持有的端口持续增加时堆泄漏报告仍可能为零。

日常 Xcode 回归覆盖 `ResourceLifetimeTests`、`AudioOutputTests`、`SMCServiceTests` 和 `SpeedTestLifecycleTests`。可以对这些套件单独开启 Thread Sanitizer 或 Address Sanitizer。两种检测器分开运行。音频模拟还可在脚本的第一条编译命令增加 `-sanitize=thread` 或 `-sanitize=address`。

新增的 Z3 检查使用 arm64 的 AudioBufferList 首项偏移 8 字节、AudioBuffer 步长 16 字节、CoreAudio 返回长度为 UInt32 的前提，核对读取范围和声道总数的 Int64 上界。电源遥测模型只考虑乘积未溢出的正整数，检查毫瓦换算和半瓦取整。乘积溢出由 Swift 的实际输入测试覆盖。
