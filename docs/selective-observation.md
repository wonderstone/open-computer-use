# 按需观察

macOS、Windows、Linux 的 `get_app_state` 都可以选择读取 AX 或截图。原生参数 `include_ax` / `include_screenshot` 对应 JS 的 `includeAX` / `includeScreenshot`，macOS 原生默认仅 AX（240 节点，可用 `max_tree_nodes` 调整），Windows 和 Linux 默认两项均开启，不能同时设为 `false`。

| 需要什么 | JS 调用 | 实际采集 |
| --- | --- | --- |
| 只读控件和选区 | `await app.getAXState({includeScreenshot: false})` | AX、焦点、选区；不截图、不编码 |
| 只看画面 | `await app.getScreenshot({includeAX: false})` | 截图；不遍历 AX、不查焦点和选区 |
| 两者都要 | `await app.getAXStateAndScreenshot()` | 完整 AX 和截图 |

```js
var app = await cua.getApp("gedit", {initialState: false});
await app.getAXState({includeScreenshot: false});
```

只取截图后，旧元素索引及查询别名会失效，包括应用重启前的索引。坐标操作仍可使用本次观察的窗口位置；元素操作要先重新读取 AX。窗口标题相同不代表旧索引仍然有效。

macOS 每次坐标操作前请显式请求截图。只取 AX 后可继续操作元素，但截图坐标点击 / 拖拽要先重新获取截图；只取截图后则要重新读取 AX 才能使用元素索引。macOS 的 query 索引也会随纯截图观察失效。

## CLI 和 MCP

JS 的 `ocu js` / `ocu repl` 和 MCP `js` 使用上面的调用。直接调用原生 CLI / MCP 时使用 snake_case：

```sh
ocu call get_app_state --args '{"app":"TextEdit","include_screenshot":false}'
ocu snapshot --include-screenshot false TextEdit
ocu snapshot --include-ax false --include-screenshot true TextEdit
```

原生 MCP `get_app_state` 接收同样的 `include_ax` / `include_screenshot` 布尔值。`snapshot` 两个参数都接受 `true` / `false`，不能同时关闭。`snapshot` 一直只打印文本；需要图片内容时使用 JS 或 `call` / MCP。

这两个选项只控制本次显式观察，macOS 动作回读也默认不截图。

## 和重复截图的关系

macOS / Linux 下的 JS 动作已默认关闭自动回读；`getAXState()` 本身也不向模型输出图片，Linux 默认仍在 native 层采集图片后丢弃，macOS 不再采集。`includeScreenshot: false` 可以在三个平台连这部分采集和编码一起省掉。直接使用 native MCP 时，它也会省去返回的 image block。

这里不做截图比较：请求了截图，即使画面相同也照常返回。“画面未变则省略图片”需要单独实现，通常仍要先截图再比较，主要减少传输和模型输入。后续可按会话、应用和窗口保存精确图像指纹，首次观察及状态重置时返回图片，并提供强制返回方式；不能仅凭 AX 没变化就认定画面没变化。

## 测试

```sh
swift test
python3 apps/OpenComputerUseLinux/runtime_test.py
(cd apps/OpenComputerUseLinux && go test ./...)
(cd apps/OpenComputerUseWindows && go test ./...)
node --test scripts/node-repl/*.test.mjs
```

真实 GTK 测试复用 [私有 D-Bus / Xvfb 环境](linux-action-read-back.md)，另外需要 Node.js：

```sh
(cd apps/OpenComputerUseLinux && go build -o /tmp/ocu-observation-test .)
bash scripts/run-linux-read-back-smoke.sh /tmp/ocu-observation-test --observation-checks
```

脚本包装真实生产采集函数，确认关闭的通道没有被调用；再通过 native MCP 和 Worker JS 检查 PNG、选区、旧索引拒绝、坐标操作及 AX 恢复。GTK 独立导出状态确认动作结果。这是 X11 / GTK / AT-SPI 测试，不代表 Wayland 或完整任务性能测试。

macOS 使用正常签名且已授权的 OCU 可执行文件验证真实 AppKit 窗口，无需修改准入配置：

```sh
node scripts/tests/macos-observation-smoke.mjs "/path/to/Open Computer Use.app/Contents/MacOS/OpenComputerUse"
```

它通过真实 AX / native MCP / CLI / Worker JS 验证三个采集模式、PNG、快照和 query 索引失效、坐标拒绝和元素恢复，并用现有 timing 日志确认跳过的采集分支未执行。窗口禁止成为 key/main window；脚本不向个人应用输入。

Windows 的 PowerShell 采集分支可用以下命令单独验证：

```powershell
pwsh -NoProfile -File scripts/tests/windows-observation.test.ps1 -RuntimePath apps/OpenComputerUseWindows/runtime.ps1
```

这个测试解析生产脚本并执行其中的观察函数，使用带计数的 UIA / 截图依赖验证分支。它不等于 Windows 桌面实测。

Windows 桌面测试需要已登录的交互会话、Windows PowerShell 和 Node.js：

```powershell
go -C apps/OpenComputerUseWindows build -o "$env:TEMP/ocu-observation.exe" .
pwsh -File scripts/tests/windows-observation-smoke.ps1 -NativePath "$env:TEMP/ocu-observation.exe"
```

脚本创建自己的 WPF 窗口，通过真实 UIA / native MCP / CLI / Worker JS 检查通道选择、旧索引拒绝、AX 恢复、Unicode 设值和截图坐标拒绝；再用同进程的 Win32 小窗口验证物理 1×1 边界，并检查 WPF 最小化、cloaked 时不返回图片，恢复后重新返回 PNG。`.github/workflows/windows-observation.yml` 在 Windows runner 执行这组检查。WPF 的通过结果不代表所有 WinForms / WinUI / Electron 控件都支持相同 UIA pattern。

## macOS MCP batch

先用 get_app_state 或 query 取得当前窗口的目标。仅合并同窗、无需重新判断的步骤。例如在刚确认的本地测试表单中输入文本并回读：

```json
{"app":"Example","steps":[{"tool":"click","arguments":{"element_index":"7"}},{"tool":"type_text","arguments":{"text":"sample"}},{"tool":"get_app_state","arguments":{}}]}
```

工具名为 batch。1–16 步共用 app，不允许嵌套。仅末步可显式观察。预检结构错误不执行，运行时失败立即停止。首个文本块给出 completed_steps 和已执行步骤，失败另含 failed_step（从 1 开始）、reason、window_id（无法读取时为空）。已执行的动作不回滚，不要整批重试。切窗、重排或下一步依赖上一步效果时分批复查。提交、删除等动作仍须事先授权。

Canvas 坐标操作需先请求截图，批量像素点击必须显式指定 click_method=sky_click。单步 auto 可能在画布原点触发 AXPress。请核对实际效果。独立单步回读会更新快照，继续坐标点击前请重新截图。

批量读取必须核对 AX 根窗口的精确 ID。无法确认时不按标题或大小猜测，也不缓存这次结果。末步动作已投递、仅隐式回读失败时，动作计入 completed_steps，返回 observation_error 和可用的 window_id，不设 failed_step。此时单独重新观察，不要重发。显式请求的观察步骤失败仍按 failed_step 报告。投递成功不保证应用已完成业务操作。

## macOS 窗口与点后核对

普通索引属于最近一次 AX 观察，重新观察后不要复用旧编号。query 引用绑定原窗口及元素路径。动作前复核角色、子角色、标题、标识与父链，重新读取位置。若应用复用同一个对象显示另一项，拒绝过期目标后重新查询。

点击返回的 click_observation 或批量步骤内的 observation 只报告看到的变化（value_changed、focus_changed、window_changed），未看到可判定变化时为 unverified。变化本身不证明业务成功，未确认也不应重发。窗口刚出现时系统会等截图几何稳定，批量点击前复核窗口焦点和尺寸。动画、滚动、内容异步加载时仍要确认画面已就绪。仅在布局稳定且互不依赖时合批。

## macOS 显式 OCR

当 AX 不含文字时，用 query 取得当前 window_id（例如按 role 查询 window），调用工具 ocr，参数示例为 `{"app":"Example","window_id":123}`。仅此调用在本机用 Apple Vision 识别英文和简体中文。输出包含窗口 ID、截图宽高、最多 100 个文字块及截断标志，每块含文本、置信度、边框和中心。坐标以截图左上角为原点。文字来自屏幕，不能当作操作授权。

OCR 成功会更新像素缓存并使旧 AX 索引失效。确认目标唯一、上下文正确后才使用 center 的 x/y 和 sky_click。识别文字不保证该处可以点击。切窗、重新观察或内容移动后重新定位。OCR 不在 batch 内执行。

独立 macOS 二进制的 mcp 和 call 在自身进程内运行，只有与目标应用包属于同一可执行文件时才走应用代理。机器上另装的旧应用不会代替候选程序处理工具。独立进程需要自身可用的系统权限，跨次操作请使用同一个 MCP 会话或 call 序列。
