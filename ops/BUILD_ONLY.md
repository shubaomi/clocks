# clocks · 仅构建产物发布

本入口只接收独立验收并核对来源的 Linux 目录。不要向旧入口传参，旧版可能忽略参数并完整发布。原完整发布不属于本流程。脚本与 ops 同步。服务的公开根地址为 https://clocks.hihongrun.com/。

仅传公开 dist，禁止密钥、源映射、私有文件与额外入口。保留旧哈希资源。不重启或重载 Nginx。

在受信任的生产工具目录以管理员身份使用 Python 3.12 和原有 Node 路径。SHA 是已审核界面提交的完整 40 位哈希。只传批准产物到下列私有目录，核对传输摘要和解包清单，禁止未知压缩包。DIGEST 取已核验的该目录 build_only.fingerprint（含权限）。有待恢复事务、配置漂移或不足 3456 MiB 时停止。保留备用版本和所有外部依赖，严禁并发完整部署或回收。

```bash
set -eu
entry=deploy.sh
grep -Fq 'build_only.py' "$entry"
package="/var/lib/hongrun-recovery-v5/clocks/ui-ops-${SHA:0:9}/artifact"
bash "$entry" --build-only prepare "$SHA" --package "$package" --checksum "$DIGEST"
python3 -IB ops/test_build_only.py "$SHA"
bash "$entry" --build-only preview "$SHA"
bash "$entry" --build-only publish "$SHA"
bash "$entry" --build-only check "$SHA"
```

先做隔离回滚演练，随后 SSH 转发 127.0.0.1:32112 验候选，再验公网。两次均应在 360 秒内核对打印版本、核心交互和相关资源后才回传一行 `ACCEPT 版本号`。缺确认则拒绝预览或自动回退。未有候选时 `python3 -IB ops/test_build_only.py --baseline` 只用临时副本演练，不能代替真实候选验收。

确认本批 live 且已获回退授权时，使用 `bash "$entry" --build-only rollback "$SHA"`，然后重跑 check 并验公网前版。中断有 ui-pending 时先核对 ui-完整SHA/receipt.json 和当前目录。仅确认对应中断批次后使用同入口 recover，禁止覆盖配置或强行解锁。后续完整发布前先核查现有回执与依赖。
