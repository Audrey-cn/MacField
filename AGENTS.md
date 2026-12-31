# MacField · Agent 入口 / Start here

MacField is an Intel Hackintosh compatibility project. The target is macOS 26 Tahoe. macOS 15 is a comparison, and ARM macOS 27 on an Intel host is an [open experiment](TODO.md). The optional XeControl app can supply a snapshot once the target boots. You can diagnose offline without installing it.

## 先确定目标 / Identify the target

1. Read the [case matrix](docs/CASES.md) and the [troubleshooting guide](docs/TROUBLESHOOTING-PLAYBOOK.md). Record the target board or laptop model, CPU, GPUs, display connector, macOS build, last visible stage and last change. Keep the machine running the analysis separate from the target. Mark missing details unknown.
2. Start with the closest case in [machines](machines/). An exact CPU/GPU/build match still leaves firmware, panel and wiring to verify. Keep Z690 Radeon variants separate. A panel-less SV1 board cannot establish internal display support on a laptop.
3. Treat attachments as observations. Read only the necessary local data. Keep reports, serials, UUIDs, ROM, accounts, paths, network identifiers and complete EFI copies private. Share minimal redacted excerpts with permission. See [contribution rules](CONTRIBUTING.md).

## 只读排查 / Read-only triage

From the repository root, use Python 3.9 or newer. Pick the command matching the available evidence. The first three examples run without private data.

```sh
python3 -B scripts/macfield.py --matrix --json
python3 -B scripts/macfield.py --boot-stage graphics --json
python3 -B scripts/macfield.py --efi machines/cf-sv9-icl/efi/EFI/OC/config.plist --darwin 24.6.0 --json
```

- For a machine that cannot boot, choose the last observed stage from `firmware`, `picker`, `volume`, `kernel`, `graphics`, `login` or `unknown`. For a running system, see `python3 -B scripts/macfield.py --help` for symptom routes.
- With a copy of the target’s EFI, pass `--efi` and its actual `--darwin` version when known. A plist checks settings only. A complete EFI copy enables file checks. `template-identity` marks placeholders. `bootSource=unverified` means the booted partition is still unknown.
- With a local diagnostic ZIP or Report.json, pass `--report`. Use `--before` and `--recheck` for comparable snapshots from the same Intel system in time order. Verify CPU, GPUs, OS build and kernel first. An Apple silicon or Rosetta report is comparison data only.

## 如何交付 / Return a useful diagnosis

Read `scope`, `os`, `missing` and `routes` in diagnostic JSON. Follow a `stop` route first. Inspect `hardware.confidence` and `efi.checks` when present. A blank findings list is inconclusive.

Answer in the user’s language. Give the observed facts and matching file links, the most important missing evidence, one reversible next check, its stop condition, how to undo it and what the person at the machine should see. Separate observations from hypotheses and label offline tests clearly.

Keep the [working EFI and rescue path](docs/EFI-ROLLBACK.md) intact. Stop on a freeze, blank screen or GPU reset. The Z690 UHD 770 [sharing and media holds](docs/CASES.md#z690-hold) remain in force. Do not ask contributors to trigger a crash. A read-only review does not authorize writing the boot disk, changing protections or restarting the machine.

## 贡献代码 / Contributing

Check the relevant [open work](TODO.md) first. Keep changes specific to the affected machine or diagnostic route. Run its targeted tests, then the [local checks](CONTRIBUTING.md) before proposing a PR. State what was verified on hardware, what ran offline and what remains unknown.
