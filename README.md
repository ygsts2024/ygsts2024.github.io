# ygsts2024.github.io

个人静态站：把「绝区零一条龙」每天的日常结果记下来并公开。

线上地址：<https://ygsts2024.github.io/>

页面只有两块：

- **日常**：今天跑没跑、每个实例的开始时间和耗时、连续全勤天数、成功率、最近 14 天耗时图。
- **关于**：这些数字是怎么来的、隐私边界。

数据完全由本机脚本生成，站点本身没有任何后端。

---

## 数据怎么流动

```
绝区零一条龙日志
  D:\zenlesszonezero\.log\log.txt.YYYY-MM-DD   （历史）
  D:\zenlesszonezero\.log\log.txt              （当天，正在写）
        │
        │  tools\build-daily.ps1
        ▼
daily-log.json   （页面读这个）
daily-log.js     （直接双击 index.html 时的本地预览用）
        │
        │  tools\publish.ps1
        ▼
git add / commit / fetch + rebase / push
        │
        ▼
GitHub Pages（main 分支根目录）
```

`daily-log.json` 的结构：

```json
{
  "updatedAt": "2026-12-05T03:20:23.000Z",
  "keepDays": 30,
  "source": "zenless-zone-zero-onedragon",
  "logs": [
    {
      "date": "2026-12-04",
      "success": 1,
      "fail": 0,
      "accounts": [
        { "name": "实例 01", "ok": true, "start": "2026-12-04T06:00:26.000Z", "durSec": 926 }
      ]
    }
  ]
}
```

- `date`：记录属于哪一天（本机时间）。
- `success` / `fail`：当天成功、失败的实例数。
- `accounts[].name`：实例编号，不是账号。
- `start`：开始处理这个实例的时间（UTC，页面会转成本机时间显示）。
- `durSec`：耗时秒数。
- `accounts[].failedApps`：失败实例里没跑成功的应用名（可能多个）。

## 日常结果怎么判定

按本机时间合并相邻的日志文件，归档看文件名，活动文件看最后写入日期。跨午夜归到整轮开始日。保留最近 30 个有记录的日期，排除 daily-log-config.json 中的 excludeDates。

每天的 runs 保存各次尝试。accounts 按实例取有明确成功或失败标记的最后一次，优先取执行过应用的记录。noApps 表示没找到应用执行标记。整轮失败或任一应用失败都算失败，失败实例带上失败的应用名（failedApps）。成功率只计算 accounts。旧日志已轮转时只能保留已有摘要。

未结束就重启或开始新一轮，记为中断。文件末尾未结束且最近 30 分钟写过日志、有相关进程，记为运行中。超过 30 分钟且未检测到进程，推断为中断。其余情况待确认。状态只反映采集时刻。

## 发布和排障

用 Windows PowerShell 5.1 运行 tools/install-task.ps1，注册 ygsts2024-independent-publish。用户登录后每 15 分钟检查一次，失败每隔 3 分钟重试，最多两次。卸载用 tools/uninstall-task.ps1。

Git Credential Manager 使用 Windows 当前用户的凭据，按仓库路径区分。为 GitHub HTTPS 远端设置 credential.provider=generic、credential.useHttpPath=true 和 credential.helper=manager 后，使用 git credential approve 从标准输入保存仅具有本站内容读写权限的令牌。不要把令牌写入命令行、仓库或日志。

- tools/build-daily.ps1 只生成数据，支持 -Date yyyy-MM-dd 和 -Full。按文件大小和修改时间复用本地事件缓存，每日首次扫描全部文件。
- tools/publish.ps1 只提交三份 daily-log 数据和配置文件，-NoPush 只提交到本地。下次即使数据没变，也会检查未推送提交。存在其他文件的本地提交时请单独审核和推送。拉取冲突时保留本地提交并停止推送。
- .local/publish-status.json 记录检查、解析、推送时间、已发布版本、待推送标志、连续失败次数和最近错误。详细记录见 .local/publish.log。两者均不公开。页面只显示摘要变化时间和最近结束时间。
- 返回码 0 表示完成，10 表示解析异常，11 表示未来时间，20 表示提交失败，21 表示拉取或合并失败，22 表示推送失败，30 表示配置或认证异常，31 表示无法取得锁。
- tools/test-daily.ps1 在临时仓库中验证统计和本地提交。双击 index.html 可通过 daily-log.js 预览。
