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
git add / commit / pull --rebase / push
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

## 日常结果怎么判定

| 情况 | 记录 |
| --- | --- |
| 日志出现 `指令[ 一条龙 ] 执行成功` | 这个实例 `ok: true` |
| 开始了但一直没等到「执行成功」（关掉、崩溃、报错） | `ok: false` |
| 当天还没跑完 | 当天先不写，等跑完再生成 |
| 同一天同一实例跑了多次（补跑） | 只留最后一次 |
| 日志里根本没有一条龙 | 跳过那一天，不写 0/0 的假记录 |

实例编号来自一条龙的配置目录（`config\01`、`config\02`……），按顺序显示为「实例 01」「实例 02」。

## 隐私

- 不读取、不写入账号、密码、UID、原始日志。
- 公开的只有实例编号、开始时间和耗时。
- `.token`、`.tools`、`.local` 都在 `.gitignore` 里，不会进仓库。

---

## 目录

```
index.html            页面
assets/style.css      样式
assets/app.js         渲染逻辑
favicon.svg
404.html
daily-log.json        数据（脚本生成）
daily-log.js          同一份数据，给 file:// 预览用（脚本生成）
tools/build-daily.ps1 解析日志 → 生成数据
tools/publish.ps1     生成 + 提交 + 推送
tools/publish.cmd     双击运行的入口
tools/install-task.ps1    注册每 15 分钟检查一次的计划任务
tools/uninstall-task.ps1  删除计划任务
.tools/mingit/        便携版 git（不在仓库里）
.token                GitHub 令牌（不在仓库里）
```

## 第一次部署

1. **放令牌**：在仓库根目录建 `.token`，内容是一行 GitHub 令牌。
   建议用 fine-grained token，只勾这个仓库的 `Contents: Read and write`（要开 Pages 的话再勾 `Pages: Read and write`）。

2. **确认远端**：

   ```powershell
   .\.tools\mingit\cmd\git.exe remote -v
   ```

   应该是 `https://github.com/ygsts2024/ygsts2024.github.io.git`。

3. **开启 Pages**：仓库 Settings → Pages → Source 选 `Deploy from a branch`，分支 `main`、目录 `/ (root)`。
   当前仓库还要在 Pages 页面点一次 `Enable`。

4. **注册计划任务**：

   ```powershell
   powershell -ExecutionPolicy Bypass -File tools\install-task.ps1
   ```

   之后每 15 分钟检查一次日志，有新结果才提交和推送。

## 常用命令

```powershell
# 只生成数据（不推送）
powershell -ExecutionPolicy Bypass -File tools\build-daily.ps1

# 重新生成某一天
powershell -ExecutionPolicy Bypass -File tools\build-daily.ps1 -Date 2026-12-04

# 生成 + 提交 + 推送
powershell -ExecutionPolicy Bypass -File tools\publish.ps1

# 只提交不推送
powershell -ExecutionPolicy Bypass -File tools\publish.ps1 -NoPush

# 查看计划任务
Get-ScheduledTask -TaskName ygsts2024-daily-publish
```

日志在 `.local\publish.log`。

## 本地预览

直接双击 `index.html` 就能看：页面读不到 `daily-log.json` 时会自动改用 `daily-log.js`，数据是一样的。

## 排障

| 现象 | 先查 |
| --- | --- |
| 页面显示「还没有任何记录」 | 打开 `daily-log.json` 看 `logs` 是不是空；再跑一次 `build-daily.ps1` 看输出 |
| 今天的数据一直不出现 | 一条龙是不是还没跑完；`.local\publish.log` 里有没有 `[skip]` |
| `push 失败` | `.token` 是否有效、是否过期；仓库是不是被改名 |
| 拉取冲突 | 脚本会自动 `rebase --abort` 并保留本地提交，手动 `git pull --rebase` 处理一次 |
| 提交历史里出现无关文件 | 把文件加进 `.gitignore`；发布脚本只 add 两个数据文件 |

## 参考

- 发布链路思路：`C:\Users\Administrator\Desktop\PUBLISH-GUIDE.md`
- 参考站点：<https://hanburger-xlh.github.io/#daily>
