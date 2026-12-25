# ygsts2024.github.io

个人静态站：把「绝区零一条龙」每天的日常结果记下来并公开。

线上地址：<https://ygsts2024.github.io/>

页面有三块：

- **日常**：运行健康状态、最近一次运行、统计、每日总耗时、实例趋势、日期/实例/失败筛选、失败详情、运行时间线、CSV/JSON 导出、手动刷新。
- **快捷方式**：按搜索、游戏、工具分组的快捷卡片，配置在独立的 `shortcuts.json` 中。
- **关于**：这些数字是怎么来的、状态与失败分类说明、隐私边界。

数据完全由本机脚本生成，站点本身没有任何后端。页面带简单的 PWA 离线缓存。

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

`daily-log.json` 的结构（schemaVersion 2）：

```json
{
  "schemaVersion": 2,
  "updatedAt": "2026-12-25T04:33:30.226Z",
  "keepDays": 30,
  "source": "zenless-zone-zero-onedragon",
  "health": {
    "checkedAt": "2026-12-25T04:26:14.335Z",
    "lastSuccessAt": "2026-12-25T04:33:30.226Z",
    "lastError": null,
    "failures": 0,
    "pending": false,
    "stage": "synced",
    "exitCode": 0
  },
  "logs": [
    {
      "date": "2026-12-25",
      "success": 3,
      "fail": 0,
      "accounts": [
        { "name": "实例 01", "ok": true, "start": "2026-12-25T00:00:59.000Z", "durSec": 574 }
      ],
      "runs": [
        { "name": "实例 02", "start": "2026-12-25T00:10:33.000Z", "end": "2026-12-25T00:16:18.245Z",
          "status": "fail", "durSec": 344, "failedApps": ["咖啡店"], "failureTypes": ["app"] }
      ]
    }
  ]
}
```

- `date`：记录属于哪一天（本机运行日）。
- `success` / `fail`：当天成功、失败的实例数。
- `accounts[].name`：实例编号，不是账号。
- `start`：开始处理这个实例的时间（UTC，页面会转成本机时间显示）。
- `end`：结束时间（新记录才有；旧记录可能缺失，页面会用 `start + durSec` 推算）。
- `durSec`：耗时秒数。
- `accounts[].failedApps`：失败实例里没跑成功的应用名（可能多个）。
- `failureTypes`：从日志状态推导出的公开粗分类数组，可能同时有多个标签：
  - `login`：登录/切换账号/协议弹窗阶段失败
  - `unknown_screen`：未识别当前画面/目标文本/未到达大世界等
  - `interrupted`：运行中断
  - `app`：应用本身失败
  - `incomplete`：未完成/未进入应用阶段
  - `other`：其他失败
- `noApps`：没找到应用执行标记。
- `health`：生成数据时的本机发布状态快照；`lastSuccessAt` 是最近成功推送时间，`lastError` 是最近失败原因。

`failureTypes` 不包含原始错误堆栈、本机路径或日志正文。

## 日常结果怎么判定

按本机时间合并相邻的日志文件，归档看文件名，活动文件看最后写入日期。跨午夜归到整轮开始日。保留最近 30 个有记录的日期，排除 daily-log-config.json 中的 excludeDates。

每天的 runs 保存各次尝试。accounts 按实例取有明确成功或失败标记的最后一次，优先取执行过应用的记录。noApps 表示没找到应用执行标记。整轮失败或任一应用失败都算失败，失败实例带上失败的应用名（failedApps）。成功率只计算 accounts。

未结束就重启或开始新一轮，记为中断。文件末尾未结束且最近 30 分钟写过日志、有相关进程，记为运行中。超过 30 分钟且未检测到进程，推断为中断。其余情况待确认（页面显示“未完成”）。状态只反映采集时刻。

## 页面上的健康状态

- 最后一次采集时间：`updatedAt`。
- 最后一次成功推送时间：`health.lastSuccessAt`。
- 当前自动发布是否正常：`health.exitCode === 0`、`failures === 0`、`pending === false`、`stage === "synced"` 且没有 `lastError`。
- 最近失败原因：`health.lastError`。
- 数据过期：前端按 `updatedAt` 判断，30 分钟内绿色，30–120 分钟黄色，超过 120 分钟红色并提示检查本机任务。
- 数据只在有新的运行记录时更新，长时间没有新数据不一定是故障。

时间按浏览器本地时区显示；日志所属日期、数据生成时间和成功推送时间在页面顶部和“关于”中分别标明。

## 快捷方式

编辑 `shortcuts.json` 即可新增分组或网站，不需要改前端代码。每项包含 `name`、`url`、`icon`、`description`、`color`。`shortcuts.js` 是本地双击打开时的回退副本；线上优先读取 `shortcuts.json`。

## 发布和排障

用 Windows PowerShell 5.1 运行 tools/install-task.ps1，注册 ygsts2024-independent-publish。用户登录后每 15 分钟检查一次，失败每隔 3 分钟重试，最多两次。卸载用 tools/uninstall-task.ps1。

Git Credential Manager 使用 Windows 当前用户的凭据，按仓库路径区分。为 GitHub HTTPS 远端设置 credential.provider=generic、credential.useHttpPath=true 和 credential.helper=manager 后，使用 git credential approve 从标准输入保存仅具有本站内容读写权限的令牌。不要把令牌写入命令行、仓库或日志。

- tools/build-daily.ps1 只生成数据，支持 -Date yyyy-MM-dd 和 -Full。按文件大小和修改时间复用本地事件缓存，每日首次扫描全部文件。
- tools/publish.ps1 只提交 daily-log 数据和配置文件，-NoPush 只提交到本地。下次即使数据没变，也会检查未推送提交。存在其他文件的本地提交时请单独审核和推送。拉取冲突时保留本地提交并停止推送。
- .local/publish-status.json 记录检查、解析、推送时间、已发布版本、待推送标志、连续失败次数和最近错误。详细记录见 .local/publish.log。两者均不公开。页面只显示摘要变化时间、成功推送时间、最近失败原因和健康状态。
- 返回码 0 表示完成，10 表示解析异常，11 表示未来时间，20 表示提交失败，21 表示拉取或合并失败，22 表示推送失败，30 表示配置或认证异常，31 表示无法取得锁。
- tools/test-daily.ps1 在临时仓库中验证统计和本地提交。双击 index.html 可通过 daily-log.js 预览。
- 本地浏览器测试脚本：`.local/check-v2.mjs`（需要先在本机启动静态服务器，如 `python -m http.server 8765`）。

## PWA

- `manifest.webmanifest` 提供站点名称、主题色和图标。
- `sw.js` 对同源 GET 请求使用网络优先，失败时回退缓存；离线时仍可查看上次数据。
- 只有 HTTPS 或 localhost 才注册 Service Worker；直接双击 `index.html` 时走 `daily-log.js` / `shortcuts.js` 回退。
