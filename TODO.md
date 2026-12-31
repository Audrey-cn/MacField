# MacField · 验证清单 / Validation queue

[实测机型](docs/CASES.md) · [提交结果](CONTRIBUTING.md) · [English](README.en.md)

## 第一阶段 · Intel macOS 26

- [x] **MF-01** SV1、SV9、Z690 已按机型归档。[兼容矩阵](machines/macfield-matrix.json)区分实测、历史对照和空缺。
- [x] **MF-02** [XeControl 开发版](tools/XeControl/)与[本地诊断](docs/TROUBLESHOOTING-PLAYBOOK.md)支持报告对比、EFI 检查与恢复复核。
- [ ] **MF-03** [CF-FV1 内屏](docs/CASES.md)仍黑屏，待同型号 eDP、背光和外屏对照。
- [ ] **MF-04** 第 12、14 代缺实机样本。欢迎提交 CPU、GPU、系统构建和一个可复现现象。
- [ ] **MF-05** 扩展坞、多外屏、不同 EDID、长期驻留和跨日唤醒待独立验证。请注明接线和观察时长。
- [ ] **MF-06** SV9 的 macOS 15 HiDPI 闪烁及唤醒黑边仅收集自然复现，保留 1× 对照。Z690 上曾引发 GPU 重置的路径仍停测。

## 第二阶段 · ARM macOS 27 on Intel

- [ ] **ARM-01** 在独立 Intel 宿主记录宿主架构、系统构建、来宾构建、启动路径和首个用户进程。原生 ARM 对照单列。
- [ ] **ARM-02** 确认图形队列有实际提交、可见画面持续更新、键鼠输入有回显。仅有启动日志不能证明桌面可用。
- [ ] **ARM-03** 复测保存、关机、重新启动和读回。独立测试介质与日用系统隔离。

Reports from other systems are welcome. Record the host and guest separately. A successful ARM reference run does not establish that the Intel host works.
