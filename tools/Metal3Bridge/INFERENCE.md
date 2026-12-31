# 本地推理速度 / Local inference rates

任意机型、CPU、Metal 或其他后端均可参与。在仓库根目录用 Python 3.9+ 离线换算。第一条读取[已有样例](evidence/inference.csv)，后两条演示同一组计时的两种单位。

Any machine and backend can contribute, including CPU and Metal. Run offline from the repository root with Python 3.9+. The first command reads the [bundled examples](evidence/inference.csv). The next two show equivalent timings in different units.

```sh
python3 -B tools/Metal3Bridge/inference_rates.py
python3 -B tools/Metal3Bridge/inference_rates.py 14 103.20 127 1763.75
python3 -B tools/Metal3Bridge/inference_rates.py --seconds 14 0.10320 127 1.76375
```

按顺序填入输入 token 数、预填耗时、实际解码 eval 次数、解码耗时。两段耗时默认都用毫秒。每段速率等于该段计数除以秒数。样例请求生成 128 个 token，实际计时覆盖 127 次解码。每次 eval 处理一个 token 时，eval/s 等于 token/s。批量解码请注明批量大小。

Enter prompt tokens, prefill time, actual decode eval count and decode time in that order. Both durations default to milliseconds. Each rate divides the corresponding count by elapsed seconds. The example requested 128 tokens and timed 127 decode evals. Decode evals/s equals tokens/s when each eval processes one token. Report the batch size for batched decoding.

## 分享结果 / Sharing results

贴出每次运行的结果行，附机型、CPU/GPU、系统构建号、模型版本与量化、运行时版本、后端、线程数、GPU 卸载层数、重复次数和输出是否一致。比较后端时固定输入和生成设置。只需分享这些摘要，模型、提示词、输出内容和日志留在本地。

Share each result line with the machine model, CPU/GPU, OS build, model version and quantization, runtime version, backend, thread count, GPU layers offloaded, repeat count and whether outputs matched. Keep inputs and generation settings fixed across backends. Keep model files, prompts, generated text and logs local.
