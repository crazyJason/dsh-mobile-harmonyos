# 真机测试计划

本文是 HarmonyOS NEXT 真机手工测试计划，覆盖配对、浏览、证书、网络与生命周期场景，并规定缺陷报告需要采集的信息。

> 🟡 **执行状态：主流程、失败路径与扫码入口已执行（2026-11-24 五轮真机）**
>
> - **L1 已执行**：TC-01（安装/启动/空状态）、TC-02（设备端协议自检）在真机上通过；自检项数随构建增长，2026-11-24 真机为 33 项（首轮 24 项），**当前构建为 54 项**。
> - **模拟器已验证（2026-12-25）**：DevEco 官方无窗口模拟器「Mate 90 Pro」（HarmonyOS 7 / API 26，x86_64 + Hyper-V）可完成签名 HAP 安装、`hdc` 日志/UI 树/点击/截图全流程；42 项协议自检全过；用本地任务桩网关做 CA 固定配对后，15 秒轮询 `GET /mobile-access/tasks` 并成功发布任务进度常驻通知（TC-35）。
> - **模拟器二轮验证（2026-12-25）**：在任务桩网关加上 `/mobile-access/background-events` SSE 后，验证事件驱动实时流、HarmonyOS 实况窗（LiveViewKit 进度模板 + 胶囊 + 系统「是否继续接收实况窗」授权）以及被动桌面卡片 extension 注册与摘要写入；SSE 读取改为消息事件唤醒，避免高频轮询定时器。
> - **模拟器三轮验证（2026-12-25）**：八语言界面切换（简体中文 ↔ 日本語 ↔ 跟随系统）实测生效；原生桥 `files.save.begin/append/cancel` 经 ArkWeb `WebMessagePort` 端到端跑通（页面显示 `BRIDGE_OK:files.save`）；自检扩展至 49 项全过；随后补齐 `files.share` 与返回后台/上次文档 URL/本地崩溃摘要，桩页面显示 `BRIDGE_OK:files.save,files.share`，按返回键后 ability 进入 BACKGROUND 且重开后 WebView 状态保留。
> - **L2 已执行（局域网主流程）**：装好电脑端 `dsh-mobile@0.8.15` 后，局域网配对（`dsh2` 密钥 + CA 固定）、ArkWeb 登录浏览、进程重启后恢复、电脑端设备列表全部通过。
> - **L3 已执行（失败路径）**：错误/重复/过期配对码、撤销设备、来源地址变化、网关不可达、非法输入、证书不匹配、局域网无 `ca.cer` 全部通过；**未执行**：设备上限（TC-13）、受信网段的网关侧策略（TC-15 客户端侧已验证）。
> - **L4 已执行**：Wi-Fi↔移动网络切换、前后台切换、重启恢复、会话丢失后重新续期（不需重新配对）。
> - 三轮共发现并修复 7 个**只有真机才能暴露**的缺陷（见 [§11.3](#113-本轮缺陷已修复)：全角加号字形、底部导航条白条、系统弹窗浅色、启动日志不可见、CA 基本约束误拒、撤销归类与文案、TLS 错误码错判）。
> - **仍未执行**：设备上限、受信网段的网关侧策略、命名隧道与自签 FRP 远程入口（TC-16/17）、ArkWeb Cookie 属性检查（TC-31）。公网证书**快速隧道**入口的 TC-16B 已于 2026-11-24 第四轮通过（手机仅蜂窝、经 Cloudflare 隧道配对并加载 DSH 主页），见 [§11.6](#116-2026-11-24-第四轮cloudflared-快速隧道远程通道tc-16b)。
> - ✅ **扫码配对已端到端验证（2026-11-24 第五轮）**：「扫一扫二维码」拉起**系统 Scan Kit 默认界面**（无相机权限弹窗，带手电筒/图库入口）；扫局域网二维码走 CA 固定、扫远程二维码走系统信任库，两条都直接配对成功并在列表可见；取消路径无错误文案；自检 33 项（含 3 条扫码头）全过。见 [§11.7](#117-2026-11-24-第五轮扫码通道接入tc-32tc-34)。
> - 执行记录、环境与可复用的自动化手法见 [§11](#11-执行记录2026-11-24-第一轮)。

- [0. 测试前置条件](#0-测试前置条件)
- [1. 测试分级与执行顺序](#1-测试分级与执行顺序)
- [2. 用例：基础与协议自检](#2-用例基础与协议自检)
- [3. 用例：局域网配对](#3-用例局域网配对)
- [4. 用例：配对失败与撤销](#4-用例配对失败与撤销)
- [5. 用例：远程与公网证书入口](#5-用例远程与公网证书入口)
- [6. 用例：浏览与证书](#6-用例浏览与证书)
- [7. 用例：网络与生命周期](#7-用例网络与生命周期)
- [8. 用例：安全负向测试](#8-用例安全负向测试)
- [9. 缺陷报告需要采集的信息](#9-缺陷报告需要采集的信息)
- [10. 测试记录模板](#10-测试记录模板)

---

## 0. 测试前置条件

### 0.1 设备与环境

| 项目 | 要求 |
| --- | --- |
| 手机 | 真实 HarmonyOS NEXT 设备（模拟器不能替代：ArkWeb、Asset Store、网络权限行为需真机） |
| 系统 | HarmonyOS NEXT 正式版；记录具体版本与 ArkWeb 版本 |
| 安装包 | 用 DevEco Studio 自动签名后的 HAP；未签名包无法安装 |
| 电脑 | 已安装 DeepSeek Harness 并启用 `dsh-mobile` 插件，移动访问已开启 |
| 网络 | 手机与电脑在同一 Wi-Fi（局域网场景）；远程场景另备自签名 FRP 或公网隧道入口 |
| 电脑端工具 | 能查看插件版本、设备列表、撤销设备、重新生成配对码；能看到网关日志 |
| 手机端工具 | `hdc`（抓日志）、录屏/截图工具 |

### 0.2 版本记录

每轮测试开始前记录以下版本，写入测试报告：

- 手机型号与 HarmonyOS 版本；
- ArkWeb 版本（系统应用信息或浏览器内核信息中可见）；
- DSH 版本；
- `dsh-mobile` 插件版本（电脑端插件页面或 `package.json`）；
- 本仓库构建信息（构建日期、git commit、是否签名）；
- 入口类型（局域网 / 自签名 FRP / 公网隧道）与端口。

### 0.3 每次用例前的准备

1. 用 `hdc install -r` 安装最新签名 HAP；
2. 在电脑端为每个“配对”用例**重新生成**配对链接（token 一次性，不能复用）；
3. 清空日志：`hdc shell hilog -r`；
4. 若用例涉及“已配对状态”，先确认 App 设备列表中的记录状态与预期一致。

## 1. 测试分级与执行顺序

| 级别 | 内容 | 状态 |
| --- | --- | --- |
| L0 构建 | 命令行构建出 HAP | ✅ 已执行（编译 + 签名 + 装机） |
| L1 基础可用性 | 安装、启动、空列表、**协议自检（首个冒烟检查）** | ✅ 已执行（TC-01、TC-02 通过，2026-11-24） |
| L2 主流程 | 局域网配对、浏览、重启恢复 | ✅ 已执行（2026-11-24：配对、ArkWeb 浏览、重启恢复、电脑端设备列表通过） |
| L3 失败路径 | 错误 token、过期、撤销、限流、证书错误 | ✅ 部分执行（2026-11-24：TC-09/10/11/12/18/20B/21/27/28/29 通过；TC-13/14/15 未执行） |
| L4 环境变化 | 网络切换、后台/前台、会话过期 | ✅ 已执行（TC-22/24/25/26 通过） |
| L5 远程与安全 | 公网证书入口、自签名远程入口、负向证书实验 | 🟡 部分执行（2026-11-24：TC-16B 公网证书快速隧道通过；命名隧道 / 自签 FRP / 负向证书实验未执行） |
| L6 扫码入口 | 系统扫码界面、扫到完整链接自动配对、取消与非配对码边界 | ✅ 已执行（2026-11-24 第五轮：TC-32 局域网扫码、TC-33 远程扫码、TC-34 取消/边界全部 PASS，见 [§11.7](#117-2026-11-24-第五轮扫码通道接入tc-32tc-34)） |

建议按 L1 → L2 → L3 → L4 的顺序执行；L5 依赖额外的电脑端入口配置，可单独安排。

> **L1 的第一步固定为：安装/启动后先运行「运行协议自检」，期望全部通过。** 自检失败说明安装的构建与协议规则不一致，应先停下修构建，不要继续配对用例。

## 2. 用例：基础与协议自检

### TC-01 安装与首次启动

| 项 | 内容 |
| --- | --- |
| 前置 | 已签名 HAP；手机无旧版本 |
| 步骤 | 1) `hdc install -r <hap>`；2) 从桌面启动「DSH Mobile」 |
| 预期 | 应用正常启动，显示深色界面与空状态「还没有配对的电脑」；不崩溃、不白屏；状态栏/导航栏为深色；**不弹出相机权限请求**（应用只申请 `INTERNET` / `GET_NETWORK_INFO`） |
| 证据 | 启动截图、`hdc shell hilog -T DshMobile` 日志 |

### TC-02 设备端协议自检（安装后的首个冒烟检查）

| 项 | 内容 |
| --- | --- |
| 前置 | TC-01 通过 |
| 步骤 | 1) 展开空状态；2) 点击「运行协议自检」 |
| 预期 | 弹窗显示「协议自检通过」，并说明 N 项检查全部通过（origin 解析、拒绝 HTTP/路径/query/userinfo、默认端口、同源、`wss:` 固定 authority、`dsh1`/`dsh2` 密钥、配对链接、legacy 片段、ASN.1 证书有效期解析等） |
| 证据 | 弹窗截图 |
| 备注 | 自检项数随构建增长：2026-11-24 首轮真机为 33 项，2026-12-25 追平安卓 Phase 1 后为 **42 项**（含同源 `blob:`、下载文件名、任务快照与通知指纹） |

### TC-36 界面语言（八语言）

| 项 | 内容 |
| --- | --- |
| 前置 | 无配对也可执行 |
| 步骤 | 1) 设备列表 → 设置 → 界面语言；2) 选择「日本語」；3) 返回列表并下拉通知栏；4) 再切回「跟随系统」 |
| 预期 | 列表、设置、提示与任务通知文案随选择切换为日语；跟随系统后恢复系统语言（简体中文）；语言名以各自语言书写 |
| 证据 | 截图、uiLayout 文本、`hilog -T DshMobile` |
| 备注 | 2026-12-25 已在模拟器实测通过（日本語 / 简体中文 / 跟随系统）；同日真机实测发现设备卡片上的「局域网 / 远程」标签原为硬编码中文，已补 `mode_lan` / `mode_remote` 八语言键并改为按当前语言渲染，复测 English 下显示 `LAN` / `Remote` |

### TC-37 `files.save` 原生桥（blob 下载保存）

| 项 | 内容 |
| --- | --- |
| 前置 | 已打开已配对电脑的 DSH 页面 |
| 步骤 | 1) 页面调用 `window.__DSH_MOBILE_NATIVE__.capabilities()`；2) 对 `blob:` 文件依次调用 `files.save.begin`、`files.save.append`（192 KiB 分块）、`files.save.finish`；3) 在系统文件选择器中确认保存位置 |
| 预期 | 能力列表含 `files.save`/`files.share` 等 15 项；按 client 契约 `begin({name,mime,bytes})→{id}`、`append({id,offset,data})→{nextOffset}`、`finish({id})→{ok:true}`；分块按单调 offset 写入，完成后所选文件字节与原文件一致，暂存目录被清理；取消时清理暂存且不弹保存框 |
| 证据 | 页面状态、`hilog -T DshMobile`、保存后的文件校验 |
| 备注 | 2026-12-25 已在模拟器 + 本地桩页面完成 `files.save` 与 `files.share` 的 `begin/append/cancel` 及若干能力的端到端验证；同日晚些时候真机对照 `client.js` 发现并修复了 `files.save`/`files.share` 的字段契约不一致，随后按 client 同款调用序列在真机桩页面完成 save/share **finish**（§11.15），并在真实 DSH 文件预览菜单走通「保存到…」与「分享文件…」（§11.16） |
### TC-37B 原生桥 `files.pick` / `camera.capture` / `clipboard.read`

| 项 | 内容 |
| --- | --- |
| 前置 | 已打开已配对电脑的 DSH 页面，`window.__DSH_MOBILE_NATIVE__.capabilities()` 返回 15 项 |
| 步骤 | 1) `files.pick`（`accept: ['text/plain']`）→ 系统文件选择器选一个 ≤8 MiB 文件；2) `camera.capture` → 系统相机拍照并确认；3) `clipboard.write` 写入已知文本，再 `clipboard.read` → 点授权弹层的系统「粘贴」按钮 |
| 预期 | 三项都 resolve：`files.pick` / `camera.capture` 返回带 `name`、`type`、`base64` 的 `File`（字节与源一致，MIME 按后缀映射；>8 MiB 回 `payload_too_large`）；取消文件/相机选择回 `cancelled`；`clipboard.read` 点粘贴后 resolve `{text}`、点取消回 `cancelled`，再次读取重新弹授权层 |
| 证据 | 页面结果显示（`PICK_OK` / `CAM_OK` / `CLIP_OK`）、系统选择器与相机截图、`hilog -T DshMobile` |
| 备注 | `clipboard.read` 受 HarmonyOS `READ_PASTEBOARD` 受限权限约束，只能经系统 PasteButton 用户手势授权后读取（不静默读）；`camera.capture` 用系统 CameraPicker，不申请 CAMERA 权限 |

### TC-38 根页面返回后台与上次文档 URL

| 项 | 内容 |
| --- | --- |
| 前置 | 已在浏览会话中打开已配对电脑 |
| 步骤 | 1) 在 DSH 页面根路径按返回键；2) 观察任务栈状态；3) 重新打开 App |
| 预期 | Ability 进入 BACKGROUND 而非销毁，WebView 滚动位置与草稿保留；重新打开后沿用上次成功加载的同源根文档 URL（含凭据查询串或登录/配对页的 URL 不恢复） |
| 证据 | `aa dump -a` 状态、重开截图、`hilog -T DshMobile` |
| 备注 | 2026-12-25 已在模拟器实测通过（BACKGROUND + 重开保留页面状态） |

### TC-39 本地崩溃摘要脱敏

| 项 | 内容 |
| --- | --- |
| 前置 | 无 |
| 步骤 | 1) 自检中的「崩溃摘要脱敏 URL 与凭据」；2) 触发一次未捕获异常后读取 `hilog -T DshMobile` |
| 预期 | 日志与本地 `last_crash` 摘要不含 URL、本机路径和 `token`/`code`/`key` 凭据，仅保留有界脱敏堆栈；不向网络上传 |
| 证据 | hilog、自检截图 |
| 备注 | 2026-12-25 在模拟器启动时真实触发过一次未捕获异常并验证脱敏日志；不引入 Sentry/第三方 SDK |

> 自检只验证纯解析规则，不访问网络、不做真实 TLS/证书链校验；它用于确认“安装的构建与协议文档一致”。安装后应**先跑这一项**，通过后再进入配对用例。

### TC-03 协议自检的负向验证（破坏性构建，可选）

| 项 | 内容 |
| --- | --- |
| 前置 | 有开发环境，可临时修改代码并构建测试包 |
| 步骤 | 故意破坏一条规则（例如让 `parseOrigin` 接受 http），构建并运行自检 |
| 预期 | 自检失败，弹窗列出失败项；该测试包**不得**用于其余用例 |
| 证据 | 失败弹窗截图、改动 diff |

## 3. 用例：局域网配对

### TC-04 局域网配对（粘贴 legacy 链接）

| 项 | 内容 |
| --- | --- |
| 前置 | 手机与电脑同一 Wi-Fi；插件已开启移动访问；App 无该电脑记录 |
| 步骤 | 1) 电脑端生成配对链接/二维码；2) 把完整链接复制到手机剪贴板（聊天工具发送后复制）；3) App「添加电脑」→「从剪贴板粘贴」；4) 确认 host/port（可再点「扫描局域网」选中同一台电脑）；5) 点击「开始配对」 |
| 预期 | 配对成功提示；列表出现该电脑，显示名称、`host:port`、局域网标签与可达状态；配对过程中不出现证书错误 |
| 证据 | 添加页与列表截图、电脑端设备列表新增记录、hilog（不得包含 token） |
| 备注 | 局域网入口的链接常见为 `#instance=<64hex>&token=<43char>`，也可能是 `dsh2` 自签入口；两种都应按本文预期成功 |

### TC-05 局域网配对（dsh2 自签链接）

| 项 | 内容 |
| --- | --- |
| 前置 | 电脑端使用自签 CA 入口（例如自签名 FRP 或非 discovery 模式），配对链接形如 `#key=dsh2.<64hex>.<43char>` |
| 步骤 | 同 TC-04 |
| 预期 | 成功；App 从 `/mobile-access/ca.cer` 下载 CA，校验证书指纹后固定；后续浏览无证书告警 |
| 证据 | 截图、hilog、电脑端插件日志中的 `ca.cer` 请求 |

### TC-06 局域网扫描发现

| 项 | 内容 |
| --- | --- |
| 前置 | 同一 Wi-Fi；电脑网关运行中 |
| 步骤 | 1) 进入「添加电脑」；2) 点「扫描局域网」；3) 观察结果列表 |
| 预期 | 数秒内列出运行中的电脑（`deviceName` + host:port）；同一台电脑只出现一次；点选后自动填入地址；若网络隔离/防火墙拦截，列表为空并给出“未发现电脑”提示 |
| 证据 | 扫描结果截图、电脑端防火墙设置 |
| 备注 | UDP 3443 与 mDNS 可能被路由器 AP 隔离/防火墙拦截；扫描失败不阻塞“粘贴链接”路径 |

### TC-07 手动填写地址配对（裸密钥）

| 项 | 内容 |
| --- | --- |
| 前置 | 粘贴的输入是裸 `dsh2` 密钥（不含 origin） |
| 步骤 | 1) 粘贴密钥；2) 在「手动填写」里输入 `192.168.x.x:3443`；3) 配对 |
| 预期 | 成功；列表展示手填地址与配对得到的电脑名称（未扫描到时显示 host）。`dsh1` 裸密钥（公网证书入口）走同一路径，见 TC-16 |
| 补充 | 同一字段也验证缺省端口规则：只写 `192.168.x.x` 应补 `3443`；写 `192.168.x.x:443` 应原样保留 443（不回到 3443） |
| 证据 | 截图 |

### TC-07B 裸密钥与所选电脑不匹配

| 项 | 内容 |
| --- | --- |
| 前置 | 电脑 A 与 B 都在局域网可被发现；拿到 A 的裸密钥 |
| 步骤 | 1) 粘贴 A 的裸密钥；2) 扫描局域网并选中电脑 B；3) 点「开始配对」 |
| 预期 | 配对开始前就拒绝，提示“配对密钥与所选电脑不是同一台，请重新在电脑端生成配对链接”；不会把 A 的 token 发给 B |
| 证据 | 截图、B 端网络日志（应无 native-pair 请求） |

### TC-08 无局域网但粘贴完整链接

| 项 | 内容 |
| --- | --- |
| 前置 | 手机使用移动网络，电脑位于公网可达入口（公网证书或自签名均需可达） |
| 步骤 | 粘贴完整配对链接并配对 |
| 预期 | 由链接决定 origin；bootstrap 超时按远程档位（数秒）生效；成功或给出明确的网络/证书错误 |
| 证据 | 截图、hilog、电脑端访问日志 |

### TC-32 扫码配对（局域网二维码）

| 项 | 内容 |
| --- | --- |
| 前置 | 手机与电脑同一 Wi-Fi；电脑端「移动访问」已开启并点开「生成配对二维码」，二维码留在电脑屏幕上；App 内无该电脑记录 |
| 步骤 | 1) App「添加电脑」→ 点「扫一扫二维码」；2) 系统扫码界面出现后，把手机对准电脑屏幕上的二维码；3) 识别成功后不要离开页面，等待配对完成 |
| 预期 | 扫码界面自动关闭回到 App，输入框里出现与二维码一致的链接；**直接开始配对，不需要再点「开始配对」**；成功后回到列表并出现该电脑（名称、`host:port`、局域网标签、可达状态）；全程不出现相机权限弹窗 |
| 证据 | 扫码界面与配对成功截图、电脑端设备列表新增记录、`hilog -T DshMobile`（只应有 `pairing QR scanned`，**不得**出现链接原文或 token） |
| 备注 | 二维码有效期与配对码一致（默认 120 秒），电脑端生成后要尽快扫；扫码界面是**系统**界面，返回键/侧滑返回等于取消；扫到的完整链接与粘贴的完全等价（[ADR-0006](adr/0006-scan-with-system-scankit-ui.md)） |

### TC-33 扫码配对（远程通道二维码）

| 项 | 内容 |
| --- | --- |
| 前置 | 手机只开移动数据、`wlan0` 无地址；电脑端配置公网证书入口（例如 cloudflared 快速隧道），并在**远程通道**生成配对二维码 |
| 步骤 | 同 TC-32，扫的是远程通道的二维码 |
| 预期 | 与 TC-16B 一致：`ca.cer` 404 → 平台信任库 → 配对成功；列表出现远程记录（远程标签）；因为 origin 是隧道主机名，缺省端口必须是 443（不是 3443） |
| 证据 | 截图、电脑端 `mobile-access/remote/devices.json` 新增记录 |
| 备注 | 必须用**远程通道**的二维码：管理接口按通道分开（`/api/mobile-access/remote/pairing/open`），用局域网二维码在公网入口上配对必然 401（见 [§11.6](#116-2026-11-24-第四轮cloudflared-快速隧道远程通道tc-16b)） |

### TC-34 扫码的边界：取消 / 非配对码 / 裸密钥二维码

| 项 | 内容 |
| --- | --- |
| 前置 | 准备三种二维码：① 配对二维码；② 任意无关二维码（例如一条普通网址）；③ 只含裸 `dsh1` 密钥的二维码 |
| 步骤 | 1) 点「扫一扫二维码」后立刻按返回键或侧滑取消；2) 扫 ②；3) 扫 ③；4) （可选）在没有 HMS Scan 服务的设备上重复步骤 1 |
| 预期 | 1) 只回到 App，**不显示错误文案、不弹 toast**，输入框内容不变；2) 提示无法识别（「无法识别的配对信息，请粘贴完整的配对链接」或「链接里没有有效的配对密钥，请在电脑端重新生成配对链接」），不发起任何网络请求；3) 输入框填入密钥并提示「二维码里只有配对密钥，请再选择电脑或填写地址」，补地址后才开始配对；4) 提示「扫码没有成功，请改用「从剪贴板粘贴」」，粘贴路径仍然可用 |
| 证据 | 三次操作截图、hilog（取消只应出现 `scan cancelled by the user`） |

## 4. 用例：配对失败与撤销

### TC-09 错误 token

| 项 | 内容 |
| --- | --- |
| 前置 | 取一条格式合法但被篡改的 token（保持 43 字符） |
| 步骤 | 篡改链接中的 token 后配对 |
| 预期 | 失败并提示“配对码已失效或已被使用，请在电脑上重新生成配对链接”（或等价的配对失效提示）；不产生设备记录；不会重试到锁定 |
| 证据 | 失败截图、电脑端日志中的 401/403 |

### TC-10 重复使用 token

| 项 | 内容 |
| --- | --- |
| 前置 | 已成功用某 token 配对过一次 |
| 步骤 | 删除本地记录后，再次用同一链接配对 |
| 预期 | 失败（token 一次性）；提示配对码失效；电脑端不新增设备 |
| 证据 | 失败截图、电脑端设备列表 |

### TC-11 过期配对码

| 项 | 内容 |
| --- | --- |
| 前置 | 电脑端生成配对码，等待其 TTL 过期（插件会显示剩余时间） |
| 步骤 | 过期后再配对 |
| 预期 | 失败并提示配对码失效；不出现“网络错误” |
| 证据 | 电脑端配对码状态截图、手机失败截图 |

### TC-12 电脑端撤销设备

| 项 | 内容 |
| --- | --- |
| 前置 | 已成功配对 |
| 步骤 | 1) 在电脑端插件设备列表撤销该设备；2) 回到 App 列表触发一次探活（重新进入列表/点“立即检测”）；3) 尝试打开该设备 |
| 预期 | 列表状态变为“电脑端已移除”（或等价）；打开被拒绝并提示重新配对；不会反复请求 |
| 证据 | 电脑端撤销截图、手机列表截图、hilog |
| 实测（2026-11-24） | 通过，但与本文预期有差异：`dsh-mobile@0.8.15` 撤销时会**删除**设备记录，`native-probe` 返回 `401 authentication_failed`（不是 `device_revoked`），因此列表状态显示为「配对已过期」而不是「电脑端已移除」；点设备卡被本地拒绝，toast「这台电脑已不再信任本设备，请删除记录后重新配对」，不再发请求。客户端把「撤销 / 凭据失效」合并成同一提示是有意为之，详见 [PROTOCOL.md](PROTOCOL.md#105-失败分类) |

### TC-13 设备数量上限（409）

| 项 | 内容 |
| --- | --- |
| 前置 | 电脑端设备数达到插件上限 |
| 步骤 | 用新配对码继续配对 |
| 预期 | 失败并提示“配对设备数量已达上限，请先在电脑端移除不用的设备”；电脑端不新增设备 |
| 证据 | 失败截图、电脑端设备列表 |
| 备注 | 若插件上限较高，可临时在测试环境降低上限；不要在真实用户环境反复触发 |

### TC-14 频率限制（429）

| 项 | 内容 |
| --- | --- |
| 前置 | 同一设备短时间内多次续期/探活（可通过反复进出浏览页触发） |
| 步骤 | 连续快速操作 |
| 预期 | 出现“请求过于频繁，请稍后再试”，随后自动恢复；不产生崩溃或无限重试 |
| 证据 | 截图、hilog 中的 429 |
| 备注 | 触发条件取决于插件限流参数，可能难以稳定复现；记录实际参数 |

### TC-15 来源网络不被信任（403）

| 项 | 内容 |
| --- | --- |
| 前置 | 电脑端配置了受信任网段（`allowedCidrs`），手机使用不在其中的网络 |
| 步骤 | 从非受信网络配对/续期 |
| 预期 | 提示“电脑端的可信网段不允许当前来源访问”；不显示笼统的网络错误 |
| 证据 | 电脑端配置、手机截图、hilog |
| 备注 | 需要电脑端配置可修改；不要在用户环境测试 |

## 5. 用例：远程与公网证书入口

### TC-16 公网证书入口（public-CA entry）

| 项 | 内容 |
| --- | --- |
| 前置 | 电脑端使用公网证书入口（Cloudflare/Cpolar/Tailscale/自有域名 + 有效公共证书），该入口不提供自签配对 CA；插件已生成配对码 |
| 步骤 | 方式 A：粘贴插件生成的完整链接（`#instance=...&token=...`）配对；方式 B：只粘贴 `dsh1.<64hex>.<43char>` 裸密钥，在「扫描局域网」选中该入口或手填 `host:port`，再点「开始配对」 |
| 预期 | `/mobile-access/ca.cer` 返回 404（或该入口无自签 CA）；App 使用**平台信任库**完成 TLS；配对成功；记录不保存固定 CA（`caPem` 为空）；浏览无证书告警。若裸密钥与所选电脑的 `instanceId` 不一致，应在配对前拒绝 |
| 证据 | 手机截图、hilog、电脑端 `ca.cer` 响应 |
| 备注 | 上游不会生成 `#key=dsh1...` 链接；不要用这种格式测试。公网证书入口可以用插件生成的 legacy 完整链接，或 `dsh1` 裸密钥 + 地址（后者正是为这条路径准备的输入方式）。 |

### TC-16B 裸密钥 + 公网地址配对

| 项 | 内容 |
| --- | --- |
| 前置 | 同 TC-16 方式 B；手机在移动网络下能访问该公网入口 |
| 步骤 | 1) 粘贴 `dsh1` 裸密钥；2) 手填公网域名（不带 `https://`；不带端口时按公网入口补 **443**，其他端口显式写出）；3) 配对 |
| 预期 | 解析为远程目标；`ca.cer` 404 → `pairWithSystemTrust()`；配对成功；设备记录标记为远程模式；后续浏览使用平台信任库。**反例**：若手填域名被补成 `3443`，会表现为超时而非证书错误——这属于缺陷，不是网络问题 |
| 证据 | 截图、hilog、电脑端访问日志 |
| 备注 | **2026-11-24 已执行（PASS）**：本次用完整 legacy 链接（面板「复制配对链接」）+ 手机蜂窝网络，未走裸密钥 + 手填地址；手填地址的 443/3443 缺省规则由设备端自检覆盖。证据与两个“码失效”陷阱见 [§11.6](#116-2026-11-24-第四轮cloudflared-快速隧道远程通道tc-16b) |

### TC-17 自签名 FRP 远程入口（dsh2）

| 项 | 内容 |
| --- | --- |
| 前置 | 电脑端配置自签名 FRP/自有入口，证书为插件自签 CA，链接为 `dsh2` |
| 步骤 | 使用移动网络粘贴链接配对，然后浏览 |
| 预期 | CA 下载→指纹校验→固定→配对成功；浏览时 SSL 错误被证书链校验放行，页面可交互 |
| 证据 | 截图、hilog、电脑端日志 |
| 备注 | 没有此类入口时可跳过，并在报告中注明“环境不具备” |

### TC-18 地址变化（ADDRESS_CHANGED）

| 项 | 内容 |
| --- | --- |
| 前置 | 已配对局域网设备；电脑 IP 变化（DHCP 换地址）或入口域名解析变化 |
| 步骤 | 在 App 列表触发探活 |
| 预期 | 当前实现没有自动更新地址的流程：记录显示不可达；用户需删除并重新配对（或手动修改地址功能若后续加入）。测试时记录实际行为，不要假定会自愈 |
| 证据 | 截图、电脑端新地址 |

### TC-18B 远程降级保护（当前未接线，作为回归基线）

| 项 | 内容 |
| --- | --- |
| 前置 | 已用 `dsh2` 链接配对过一台**远程**电脑，记录里保存了固定 CA；准备该入口的**不要求 CA** 的密钥（`dsh1` 裸密钥 + 地址，或该入口的 legacy 完整链接），且该入口的 `/mobile-access/ca.cer` 返回 404 |
| 步骤 | 1) 保留原远程记录；2) 用不要求 CA 的密钥对同一 `instanceId` 重新配对；3) 观察是否仍要求并提供 CA |
| 预期 | **协议要求**（PROTOCOL §3.3）：应仍强制 CA（`requiresCa` 置 true），`ca.cer` 404 即失败，绝不回退平台信任库。**当前实现（2026-11-24）**：`preserveRemotePin` 已接入 `AppService.pair()`，规则本身由设备端自检 4 条覆盖并通过；端到端复现仍需一台公网证书入口的远程电脑（本环境没有域名/隧道） |
| 证据 | 截图、hilog、电脑端 `ca.cer` 响应与 `native-pair` 访问日志 |
| 备注 | 端到端执行后应表现为硬失败；若届时实测确实是硬失败，可把本备注与 AGENTS.md 的“已知安全缺口”描述进一步收敛 |

## 6. 用例：浏览与证书

### TC-19 打开已配对设备并浏览

| 项 | 内容 |
| --- | --- |
| 前置 | 已配对且状态可达 |
| 步骤 | 1) 点击设备卡；2) 等待页面加载；3) 滚动页面、切换会话、发送一条简单消息（如适用） |
| 预期 | 先显示“正在建立安全连接…”，随后加载 DSH 移动端页面；页面可滚动与交互；不出现登录页（会话 Cookie 生效）；顶部栏显示标题与 host:port；返回键回到列表 |
| 证据 | 录屏、截图、hilog |
| 备注 | 页面交互能力取决于上游 DSH 移动端在浏览器模式下的支持程度 |

### TC-20 自签证书的 SSL 续接

| 项 | 内容 |
| --- | --- |
| 前置 | 配对的是自签 CA 入口（无公共证书） |
| 步骤 | 打开设备，观察首屏与资源加载；在页面内进行跳转 |
| 预期 | 页面正常加载，不出现证书拦截页/白屏；hilog 无“证书与配对信息不一致”；页面内同源跳转不触发证书错误 |
| 证据 | 录屏、hilog |

### TC-20B 局域网入口不提供 `ca.cer` 时必须判为身份不匹配

| 项 | 内容 |
| --- | --- |
| 前置 | 一台局域网电脑，其移动访问网关**不提供** `/mobile-access/ca.cer`（例如临时用自建桩服务只回答 404，或改配置使 `pairingCaFile` 缺失）；配对链接使用 legacy 片段或 `dsh2` |
| 步骤 | 1) 扫描/手填该地址；2) 粘贴配对链接或裸密钥；3) 点击“开始配对” |
| 预期 | 在发送配对令牌**之前**失败，提示“证书校验失败：网关证书与配对信息不一致”（`AuthFailureKind.TLS`），**不得**回退到系统信任库、不得发出 `native-pair` 请求 |
| 证据 | 截图、hilog（应能看到 `gateway did not serve the pairing CA`）、桩服务访问日志（不应出现 `POST /mobile-access/auth/native-pair`） |
| 备注 | 对应 ADR-0002 规则 3/4，与上游 `PairingTrust.selectTrustAnchor` 的 LAN 行为一致；仅公网证书远程入口允许 404 → 系统信任库 |

### TC-21 证书不匹配（负向）

| 项 | 内容 |
| --- | --- |
| 前置 | 已配对电脑 A；准备另一台电脑 B，其 `instanceId` 与 A 不同，但让手机访问 B 的地址（改 hosts/DNS 或反向代理；仅测试环境） |
| 步骤 | 1) 保持 A 的记录；2) 让 A 的 origin 解析到 B；3) 打开设备 |
| 预期 | TLS 握手失败或 Web 证书校验失败，App 提示“证书校验失败/网关证书与配对信息不一致”，**不**加载页面、不把 Cookie 发送给 B |
| 证据 | 截图、hilog、B 端访问日志（应看不到 Cookie） |
| 备注 | 属于安全测试，禁止在生产网络或他人设备上进行 |

### TC-22 会话过期后续期

| 项 | 内容 |
| --- | --- |
| 前置 | 已配对；能观察会话到期（可等待 `sessionExpiresAt`，或由电脑端使会话失效） |
| 步骤 | 1) 保持浏览页挂起（应用在前台）；2) 等待超过会话有效期 / 触发一次后台续期；3) 继续操作页面 |
| 预期 | 10 分钟定时续期成功则页面继续可用；若续期失败，下次进入浏览页会重新续期；设备凭据未过期时不需要重新配对 |
| 证据 | hilog、截图、电脑端会话日志 |

### TC-23 删除本地记录后的 Cookie 残留检查

| 项 | 内容 |
| --- | --- |
| 前置 | 已配对并浏览过 |
| 步骤 | 1) 长按设备卡 → 删除本地记录；2) 重新配对同一台电脑；3) 观察浏览是否正常 |
| 预期 | 删除本地记录不影响电脑端授权；删除/重配时调用 `WebCookieManager.clearSessionCookieSync()` 清空 ArkWeb 会话 Cookie（并清 last_document_url），重新配对成功并可浏览；hilog 出现 `session cookie cleanup: empty`（只记空/非空，不记值） |
| 证据 | 截图、hilog |
| 备注 | 2026-12-25 第十轮真机 + 桥接桩验证 PASS（§11.12）：删除后 hilog `session cookie cleanup: empty`；重新配对成功并加载页面。Cookie 仍是 host-only/HTTPS，且由同一台电脑签发 |

### TC-35 任务进度常驻通知（上游 0.8.10–0.8.14 行为）

| 项 | 内容 |
| --- | --- |
| 前置 | 电脑端插件 ≥ 0.9.18（`GET /mobile-access/tasks` 可用）；已配对并打开某台电脑的 DSH 页面 |
| 步骤 | 1) 设备列表右上角「⚙」→ 开启任务通知，允许系统通知权限；2) 打开已配对电脑，在电脑上启动一个耗时任务；3) 等待 15 秒后下拉通知栏 |
| 预期 | 出现「DSH 任务：进行中 N · 等待 N · 失败 N」常驻通知，正文显示根任务标题；同一轮内仅 `step`/`tool` 变化时通知不重复刷新、不唤醒锁屏；关闭页面或退出设备后通知撤回 |
| 扩展预期 | 若开启实况窗，通知栏出现「DSH 任务」进度卡片（首次会询问是否继续接收实况窗）；已添加的桌面卡片同步显示有界摘要；`task-progress` SSE 事件到达时无需等 15 秒轮询即更新 |
| 证据 | 通知栏截图、`hilog -T DshMobile`、电脑端 `/mobile-access/tasks` 访问日志 |
| 备注 | 2026-12-25 已在模拟器 + 本地任务桩网关端到端验证（CA 固定配对、SSE 实时流、短期 Session 复用、实况窗授权与桌面卡片）；真机厂商通知权限与锁屏实况效果待插机复测 |

## 7. 用例：网络与生命周期

### TC-24 应用重启后恢复

| 项 | 内容 |
| --- | --- |
| 前置 | 已配对，未删除记录 |
| 步骤 | 1) 杀掉 App 进程；2) 重新启动；3) 观察列表状态；4) 打开设备 |
| 预期 | 列表从本地恢复记录（名称、地址、状态）；打开时自动 `native-renew`，无需重新配对；若凭据已过期/撤销，给出对应提示 |
| 证据 | 截图、hilog |

### TC-25 Wi-Fi 与移动网络切换

| 项 | 内容 |
| --- | --- |
| 前置 | 局域网配对成功；电脑同时在公网入口可达（若无法同时满足，分别记录） |
| 步骤 | 1) 浏览中关闭 Wi-Fi 切到移动网络；2) 观察页面与状态；3) 切回 Wi-Fi；4) 重新打开设备 |
| 预期 | 切换后现有页面可能报网络错误；返回列表再打开会重新续期；局域网地址在移动网络下不可达时给出不可达提示，不崩溃 |
| 证据 | 录屏、hilog、两台网络环境 |

### TC-26 后台/前台切换

| 项 | 内容 |
| --- | --- |
| 前置 | 浏览中 |
| 步骤 | 1) 按 Home 退到后台，等待数分钟；2) 回到 App |
| 预期 | 页面状态由系统与 ArkWeb 决定；回到前台后不崩溃；若页面失效，可返回列表重新打开；后台不会维持长连接（当前无后台 Service） |
| 证据 | 录屏、hilog |

### TC-27 网关不可达/超时

| 项 | 内容 |
| --- | --- |
| 前置 | 已配对；关闭电脑网关或断开网络 |
| 步骤 | 1) 触发探活；2) 打开设备 |
| 预期 | 列表显示“暂不可达”；打开失败提示连接超时/无法连接；在超时档位内返回（局域网数秒、远程数十秒），不会无限等待 |
| 证据 | 计时录屏、hilog |

## 8. 用例：安全负向测试

> 以下用例只应在**自有测试环境**执行；不要尝试对第三方网络/设备实施中间人或篡改。

### TC-28 公网 HTTP 输入被拒绝

| 项 | 内容 |
| --- | --- |
| 步骤 | 在添加页粘贴 `http://192.168.x.x:3443/mobile-access/pair#...` 或 `http://` 裸地址 |
| 预期 | 拒绝并提示无法识别；不会发起明文请求 |
| 证据 | 截图、电脑端无请求记录 |

### TC-29 携带 userinfo/query/路径的 origin 被拒绝

| 项 | 内容 |
| --- | --- |
| 步骤 | 依次粘贴 `https://user@host:3443/mobile-access/pair#...`、`https://host:3443/mobile-access/pair?x=1#...`、`https://host:3443/admin/mobile-access/pair#...` |
| 预期 | 全部拒绝；提示格式错误/没有有效密钥 |
| 证据 | 截图 |

### TC-30 配对密钥泄漏检查（日志）

| 项 | 内容 |
| --- | --- |
| 步骤 | 完成一次配对与浏览；抓取完整 hilog |
| 预期 | 日志中不出现 `deviceToken`、`sessionToken`、`csrfToken`、配对链接的 fragment；只出现脱敏后的状态描述（如 “paired a DSH Mobile gateway”） |
| 证据 | 脱敏后的日志片段 |

### TC-31 会话 Cookie 属性检查（需调试手段）

| 项 | 内容 |
| --- | --- |
| 步骤 | 通过 ArkWeb 调试或系统工具查看已配对 origin 下的 Cookie |
| 预期 | 4 个 Cookie 均存在；`dsh_ma_session` / `__Host-dsh_ma_session` 为 HttpOnly；全部 Secure、Path=/、SameSite=Strict；无 Domain（host-only）；值不等于 token 明文以外的其他内容 |
| 证据 | Cookie 属性截图（脱敏值） |

## 9. 缺陷报告需要采集的信息

一个可处理的缺陷报告应包含：

| 字段 | 说明 |
| --- | --- |
| 用例编号 | 例如 TC-04、TC-21 |
| 严重级别 | 阻断 / 严重 / 一般 / 轻微 |
| 手机型号 | 完整型号（如 `Pura 70 Pro`） |
| HarmonyOS 版本 | 设置 → 关于手机 → 版本号（示例：`HarmonyOS NEXT x.y.z`） |
| ArkWeb 版本 | 系统应用信息或浏览器内核信息中的版本号 |
| DSH 版本 | 电脑端 DeepSeek Harness 版本 |
| dsh-mobile 插件版本 | 电脑端插件版本（与 `metadata.pluginVersion` 对照） |
| 本仓库构建 | git commit、构建日期、是否签名、构建命令来源 |
| 入口模式 | 局域网 / 自签名 FRP / 公网隧道 / 反向代理 |
| 网络拓扑 | 手机网络、电脑网络、是否有 AP 隔离/代理/VPN |
| 复现步骤 | 逐步操作，含输入类型（不要贴真实 token） |
| 实际结果 | 现象、错误文案、截图/录屏 |
| 预期结果 | 对应本文用例的预期 |
| 发生时间 | 精确到分钟，便于对齐日志 |
| 日志 | `hdc shell hilog -T DshMobile` 的输出，**脱敏后**提供 |
| 电脑端证据 | 插件设备列表、网关日志中的对应请求（状态码） |

### 9.1 必须先脱敏的内容

- 配对链接的 fragment（包含一次性 token）；
- `deviceToken`、`sessionToken`、`csrfToken` 的完整值（保留前 2–4 位与长度即可）；
- 公网域名/IP（如涉及隐私，用 `x.x.x.x`/`example.com` 替代）；
- 用户数据、会话内容、文件路径；
- 签名材料：`*.p7b`、`*.p12`、`*.cer`、`*.pem` 及其密码，**永远不要**附在缺陷里。

### 9.2 日志抓取

```powershell
# 清空旧日志
& 'D:\Programs\Huawei\DevEcoStudio\sdk\default\openharmony\toolchains\hdc.exe' shell hilog -r

# 只抓本项目（tag = DshMobile，domain = 0x0D5B）
& 'D:\Programs\Huawei\DevEcoStudio\sdk\default\openharmony\toolchains\hdc.exe' shell hilog -T DshMobile -x
```

> `-x`（非阻塞读，打印完缓冲区即退出）**必须带**。不带 `-x` 时 `hilog -T DshMobile` 会一直流式输出不退出，
> 在脚本或 CI 里会把命令挂死；要实时看日志再手动去掉 `-x`。
>
> 另外：日志 domain 必须是 `0x0D5B`。用 `0x0000` 打日志在 HarmonyOS 7 上**看不到**（第一轮真机踩过，
> 见 [§11.3](#113-本轮缺陷已修复) D-04），所以 ability 层也必须走 `common/Log.ets` 而不是直接调 `hilog`。

如需同时观察 ArkWeb/系统错误，可抓取全部日志后自行裁剪，但**提交前必须脱敏**。

## 10. 测试记录模板

复制下表为每一轮测试填写：

| 用例 | 结果（PASS / FAIL / BLOCKED / SKIPPED） | 实际现象摘要 | 证据链接 | 备注 |
| --- | --- | --- | --- | --- |
| TC-01 | | | | |
| TC-02 | | | | |
| TC-03 | | | | |
| TC-04 | | | | |
| TC-05 | | | | |
| TC-06 | | | | |
| TC-07 | | | | |
| TC-07B | | | | |
| TC-08 | | | | |
| TC-09 | | | | |
| TC-10 | | | | |
| TC-11 | | | | |
| TC-12 | | | | |
| TC-13 | | | | |
| TC-14 | | | | |
| TC-15 | | | | |
| TC-16 | | | | |
| TC-16B | | | | |
| TC-17 | | | | |
| TC-18 | | | | |
| TC-19 | | | | |
| TC-20 | | | | |
| TC-20B | | | | |
| TC-21 | | | | |
| TC-22 | | | | |
| TC-23 | | | | |
| TC-24 | | | | |
| TC-25 | | | | |
| TC-26 | | | | |
| TC-27 | | | | |
| TC-28 | | | | |
| TC-29 | | | | |
| TC-30 | | | | |
| TC-31 | | | | |
| TC-32 | | | | |
| TC-33 | | | | |
| TC-34 | | | | |

汇总要求：

- 至少一台真机完整执行 L1–L3；
- L4 需要至少两种网络环境；
- L5 需要额外的入口配置，若环境不具备必须在报告中注明；
- 每次构建变更后至少重跑 L1、L2 的冒烟用例（TC-01、TC-02、TC-04、TC-19、TC-24）；
- 报告开头必须写明“**本轮测试是否在真机执行**”，避免把构建成功误当成功能验收。

---

## 11. 执行记录（2026-11-24 第一轮）

### 11.1 环境与版本

| 项 | 值 |
| --- | --- |
| 执行时间 | 2026-11-24 20:41–21:00（Asia/Shanghai） |
| 手机 | HUAWEI Mate 60 Pro+，型号 `ALN-AL10` |
| 系统 | HarmonyOS `7.0.0.111(SP10C00E111R4P3)`，`const.ohos.apiversion = 26` |
| 设备 UDID | `DDA880E5…0E21`（已在该机调试 Profile 的 `debug-info.device-ids` 白名单内） |
| hdc | `3.2.0f`（DevEco Studio 26.0.0 自带 SDK） |
| 构建 | `pwsh -File scripts/build.ps1` → `entry-default-signed.hap`（423,005 B） |
| 签名 | DevEco Studio 自动签名：调试证书 + `type = debug` 的 Profile，`bundle-name = io.github.crazyjason.dshmobile.hmos`，有效期 2026-11-24 → 2027-11-24 |
| 安装 | `pwsh -File scripts/install.ps1` → `msg:install bundle successfully` |
| 网络 | 手机 `wlan0 = 192.168.100.34/24`，电脑 WLAN `192.168.100.30/24`（同网段） |
| 电脑端（第一轮 L1） | 本机 DSH 的 profile **未安装** `dsh-mobile` 插件，没有配对链接可生成 |
| 电脑端（第二轮 L2） | 已装 `dsh-mobile@0.8.15`（npm，Apache-2.0），局域网入口 `https://192.168.100.30:3443`，私有 CA 指纹 `5499beae…d0bd`（= 配对链接里的 `instance`），Windows 防火墙已加 `DSH Mobile HTTPS` / `DSH Mobile Discovery` 两条入站规则 |
| 电脑端（第三轮 L3/L4） | 用管理 API 驱动故障注入：撤销设备、停/启网关、网卡 rebind、`pairing/open` 生成一次性码；另起两个本地桩（`.notes/stub.mjs` 只回 404 测 TC-20B、`.notes/impostor.mjs` 换证书测 TC-21） |
| 手机侧网络切换 | `hdc shell svc wifi disable|enable`（关闭后走蜂窝 `100.101.193.225`，开启后恢复 `192.168.100.34`） |
| 取证方式 | `hdc shell snapshot_display` 截图、`uitest uiInput click` 注入点击、`uitest dumpLayout` 读控件树、`hilog -T DshMobile -x` 抓日志 |

### 11.2 本轮执行结果

| 用例 | 结果 | 实际现象 |
| --- | --- | --- |
| TC-01 安装与首次启动 | **PASS** | 安装成功；启动显示深色界面与空状态「还没有配对的电脑」＋「添加电脑」＋「运行协议自检」；无白屏、无崩溃；**未出现任何权限授权弹窗**（只声明 `INTERNET` / `GET_NETWORK_INFO`，均为安装即授予） |
| TC-02 设备端协议自检 | **PASS** | 点「运行协议自检」弹出：标题「协议自检通过」，正文「24 项检查全部通过，当前安装的构建与桌面插件协议一致。」（第三轮从 20 项增加到 24 项：新增 4 条远程降级保护规则） |
| 局域网扫描（TC-06 前半段） | **PASS**（无插件环境） | 点「扫描局域网」后按钮变「扫描中…」并显示「正在搜索运行 DSH Mobile 插件的电脑…」；约 7 秒后回到空闲，toast「未发现电脑，请确认两者在同一网络」；无崩溃 |
| TC-04 局域网配对（legacy 链接） | **PASS**（用 `dsh2` 密钥 + 手动地址） | 电脑端 `pairing/open` 返回 `https://192.168.100.30:3443/mobile-access/pair#instance=5499…&token=…`；手机端填入 `dsh2.<instance>.<token>` + 地址后配对成功，列表出现「192.168.100.30 / 局域网 / :3443 / 可达 · 刚刚」。日志序列：`pair: pairing CA fetched` → `pairing CA: basicConstraints=-1 … withinValidity=true` → `pair: served CA matches the pairing key` → `paired a DSH Mobile gateway` |
| TC-05 `dsh2` 自签入口（CA 固定路径） | **PASS** | 配对走的就是 `dsh2` 分支：手机用 `SKIP` 取 `/mobile-access/ca.cer`，`SHA-256(CA) == instance`，再用该 CA 做 `PINNED` 请求完成 `native-pair`（自签证书场景） |
| TC-19 浏览（ArkWeb 会话） | **PASS** | 点设备卡片进入 ArkWeb，顶部显示 `DeepSeek Harness / 192.168.100.30:3443`，页面加载出真实的 DSH 界面：预览版说明弹窗 →「继续」→ 主页（「探索未至之境」、工作区 `dsh-hmos-mobile`、标准模式、输入框）。说明会话 Cookie 注入与自签 TLS 续接都生效 |
| 重启恢复（进程被杀后） | **PASS** | `aa force-stop` 后重新启动，设备列表仍显示该电脑且状态「可达」，说明设备记录、CA、探活路径都在重启后恢复 |
| 电脑端设备列表 | **PASS** | `GET /api/mobile-access/lan/devices` 返回 1 台设备：`label = DeepSeek Harness HarmonyOS`，`createdAt`/`lastSeenAt` 与配对时刻一致，凭据有效期约 90 天 |
| TC-06 起的其余用例 | **未执行** | 撤销、限流、会话过期、网络切换、远程入口、负向证书实验等仍未执行（第三轮补齐，见下文） |
| TC-09 错误 token | **PASS** | 篡改 token 末位后配对：`pair failed: PAIRING_EXPIRED gateway answered HTTP 401`，UI「配对码已失效或已被使用，请在电脑上重新生成配对链接」；不产生设备记录 |
| TC-10 重复使用 token | **PASS** | 同一 key 连续配对两次，第二次 401、同样提示，电脑端设备数不因重复失败增加 |
| TC-11 过期配对码 | **PASS** | 生成码后等 2 分钟（TTL 120 s）再配对 → 401 → 同上提示 |
| TC-12 撤销设备 | **PASS（有差异）** | 撤销后重启：卡片「配对已过期」；点卡片被本地拒绝，toast「这台电脑已不再信任本设备，请删除记录后重新配对」，不再发请求。差异原因见 [PROTOCOL.md](PROTOCOL.md#105-失败分类)（插件撤销即删除设备，只回 `authentication_failed`） |
| TC-18 地址变化 | **PASS** | rebind 到「以太网 4」（10.30.206.6）后卡片「暂不可达」；rebind 回 WLAN 后恢复「可达」，直接打开仍可浏览（CA 未变，pin 仍匹配） |
| TC-20B 局域网无 `ca.cer` | **PASS** | 404 桩（`:3444`）：`pair: gateway served no pairing CA` →「证书校验失败：网关证书与配对信息不一致」；桩日志只有 `GET /mobile-access/ca.cer`，**没有** `native-pair`（在发 token 前失败） |
| TC-21 证书不匹配 | **PASS** | 停真网关，用另一张自签证书占同一 `192.168.100.30:3443`：服务端 `TLS-REJECT ERR_SSL_TLSV1_ALERT_UNKNOWN_CA`，App `2303505` →「证书校验失败：网关证书与配对信息不一致」；桩未收到任何 HTTP 请求（未泄 Cookie） |
| TC-27 网关不可达 | **PASS** | 关网关后重启：约 8 秒内探活失败 →「暂不可达」；打开设备 →「无法连接电脑，请检查网络与移动访问开关」；重开网关后恢复可达 |
| TC-28 明文 http 输入 | **PASS** | `http://…` 本地拒绝：「无法识别的配对信息，请粘贴完整的配对链接」，无网络请求 |
| TC-29 userinfo/query/path | **PASS** | 三种 origin 变体全部本地拒绝（同上文案） |
| TC-30 日志泄漏检查 | **PASS** | `hilog -T DshMobile -x` 中匹配 `dsh[12].<64hex>.<43char>` 与 `deviceToken/sessionToken/csrfToken/token=` 均为 0 条 |
| TC-22 会话丢失后续期 | **PASS** | 重启网关使会话失效 → 页面显示插件自带「重新连接此设备」；返回列表重开设备 → `native-renew` 成功直接恢复，无需重新配对 |
| TC-24 重启恢复 | **PASS** | 多轮 `aa force-stop` + 重启，记录、CA 与状态均恢复 |
| TC-25 Wi-Fi ↔ 移动网络 | **PASS** | 关 Wi-Fi（走蜂窝）：卡片「暂不可达」，打开 →「连接超时…」；开 Wi-Fi 后恢复「可达」并可浏览 |
| TC-26 前后台切换 | **PASS** | 浏览中 Home 后台 75 秒再回前台：页面仍在、会话内容完好、无崩溃 |
| TC-15 来源网段不受信（客户端侧） | **PASS（客户端侧）** | 用真 CA 签名的桩在 `:3443` 回 `403 {"error":"source_network_untrusted"}`：探活归类 `SOURCE_NETWORK_UNTRUSTED`，打开设备提示「电脑端的可信网段不允许当前来源访问」。网关侧的网段策略未单独验证（插件的 trusted-networks 只追加网段） |
| TC-14 频率限制（429） | **PASS** | 用格式合法但已失效的密钥在 28 秒内连点 11 次（每次重新定位按钮）：第 9 次起网关回 `429 rate_limited`，归类 `RATE_LIMITED`（UI「请求过于频繁，请稍后再试」）；窗口过后恢复 401，无崩溃、无无限重试。插件默认 `maxPairingAttempts = 8 / 60 s` |
| TC-13/16/17/31 | **未执行** | TC-13 设备上限默认 32 台，手工会话内不现实；TC-16/17 需要公网证书或 FRP 入口；TC-31 需要 ArkWeb Cookie 调试手段 |

### 11.3 本轮缺陷（已修复）

七个缺陷都是**只有真机才能暴露**的，模拟器和编译期都发现不了：

| 编号 | 现象 | 根因 | 修复 |
| --- | --- | --- | --- |
| D-01 | 右上角「添加」按钮里的加号显示成一个白色小方块 | 源码用的是全角加号 `U+FF0B`，设备字体栈里没有该字形，回退渲染成小方块 | 改用 ASCII `+`，字号 20 → 24（`pages/Index.ets`） |
| D-02 | 底部导航条区域是一条**白条**，与深色界面割裂 | 该区域实际绘制的是**窗口背景**，只设 `setWindowSystemBarProperties({ navigationBarColor })` 不够（该调用本身成功、无报错） | `loadContent` 后补 `setWindowBackgroundColor('#0B0E14')`（`entryability/EntryAbility.ets`） |
| D-03 | 协议自检弹窗、toast 是浅色主题，浮在深色界面上很突兀 | 应用界面固定深色，但没有声明色彩模式，系统组件仍按设备主题（浅色）绘制 | `onCreate` 中 `setColorMode(COLOR_MODE_DARK)`（`entryability/EntryAbility.ets`） |
| D-04 | `hilog -T DshMobile` 一条应用日志都收不到 | ability 层直接调用 `hilog.info(0x0000, ...)`；domain `0x0000` 的日志在 HarmonyOS 7 上被丢弃，启动/窗口错误日志全部丢失（`system bar styling unavailable` 这类告警也看不到） | 改走 `common/Log.ets`（domain `0x0D5B` + 脱敏），并给 `Log` 增加 ability 层用法（`entryability/EntryAbility.ets`） |
| D-05 | **所有**局域网配对失败，提示「证书校验失败：网关证书与配对信息不一致」 | `X509Cert.getBasicConstraints()` 返回的是**路径长度**，HarmonyOS 对「CA:TRUE 且省略 pathLenConstraint」的证书返回 `-1`；代码把 `< 0` 当作“不是 CA”直接拒绝，而 `dsh-mobile` 生成的配对 CA 恰好没有该可选字段。真机日志：`pairing CA: basicConstraints=-1 … withinValidity=true` → `basic constraints do not allow the CA role` | 不再拿基本约束当门禁：保留「指纹 == instanceId + 有效期 + 自签名验签」，仅记录该值供排障（`protocol/CertPin.ets`，说明见 [ARCHITECTURE §9.2](ARCHITECTURE.md#92-bootstrap-链路)） |
| D-06 | 撤销设备后卡片显示「配对已过期」，打开时提示「配对码已失效或已被使用」——用户明明没在用配对码 | 插件撤销设备时**删除**记录，`native-probe` 只回 `401 authentication_failed`，客户端无法区分“被撤销”和“凭据失效”；同时打开设备仍先发网络请求 | 会话场景改用专门文案「这台电脑已不再信任本设备（可能已在电脑端移除），请重新配对」；`openDevice` 对 `REVOKED`/`EXPIRED` 直接本地拒绝（`service/AppService.ets`、`pages/Index.ets`、`pages/BrowserView.ets`），[PROTOCOL](PROTOCOL.md#105-失败分类) 记录该插件行为 |
| D-07 | 网关关掉时提示「证书校验失败：网关证书与配对信息不一致」，把“连不上”说成“证书不对” | 归类表把 `2303501`（SSL is null，端口不可达时代码）当成握手失败，却漏掉真正的证书校验失败 `2303504` | 按 SDK 语义重分类：`2303504`/`2303505` → TLS，`2303501`/`2303502`/`2303503` → NETWORK（`protocol/TlsHttp.ets`），真机复验关网关后显示「无法连接电脑，请检查网络与移动访问开关」 |

**由此顺带补的可诊断性**：TLS 失败原先只折叠成一句用户提示，没有任何设备端日志。现在 `TlsHttp.ets` 会记录 socket 错误码，
`AppService.pair` 会记录「CA 是否取到 / 是否匹配 / 最终失败类别」，`CertPin.validatePairingCa` 会记录基本约束与有效期判定——
D-05 就是靠这三条日志在真机上一轮定位的。

复验方式（本轮已执行）：改完重新 `build.ps1` → `install.ps1` → `aa start` → 截图比对；D-04 复验后日志出现 `I A00D5B/…/DshMobile: EntryAbility onCreate`，D-05 复验后出现 `paired a DSH Mobile gateway`。

### 11.4 本轮未覆盖

- **已覆盖（五轮累计）**：安装/启动/空状态、协议自检（33 项）、局域网配对（`dsh2` + CA 固定）、ArkWeb 浏览、重启恢复、电脑端设备列表；L3 的错误/重复/过期配对码、撤销、地址变化、网关不可达、非法输入、证书不匹配、无 `ca.cer` 硬失败、日志泄漏检查；L4 的 Wi-Fi↔蜂窝切换、前后台、会话丢失后续期；L5 的公网证书**快速隧道**远程配对与浏览（TC-16B，见 §11.6）；L6 的扫码配对（局域网 CA 固定、远程系统信任库、取消与非配对码边界，TC-32/33/34，见 §11.7）。
- **仍未执行**：TC-13 设备上限（默认 32 台）、TC-15 的网关侧网段策略（客户端侧已用桩验证）、TC-16 命名隧道 / TC-17 自签 FRP 远程入口、TC-18B 端到端远程降级（规则已由自检覆盖）、TC-31 ArkWeb Cookie 属性检查（需调试手段）。
- 继续执行前，电脑端需要保持 `dsh-mobile` 的局域网入口开启；每次配对应重新生成配对码（有效期约 2 分钟，`pairing/open` 生成新码会使旧码失效）。
- 按 §10 的约定，**下次任何构建变更后先重跑 TC-01、TC-02、TC-04、TC-19**，再继续后面的用例。

### 11.5 本轮新增的自动化测试手法（可复用）

真机用例不一定要手点，以下组合可以脚本化执行（本轮配对/浏览就是这么跑完的）：

| 能力 | 命令 |
| --- | --- |
| 截图取证 | `hdc shell snapshot_display -f /data/local/tmp/x.jpeg` + `hdc file recv` |
| 点击/长按/按键 | `hdc shell uitest uiInput click <x> <y>`、`longClick`、`keyEvent Back/Home` |
| 输入文本 | `hdc shell uitest uiInput inputText <x> <y> <text>` |
| 读控件树 | `hdc shell uitest dumpLayout -p /data/local/tmp/l.json` + `hdc file recv`（含 `text`/`bounds`，能精确定位坐标） |
| 启停应用 | `hdc shell aa start -a EntryAbility -b io.github.crazyjason.dshmobile.hmos`、`aa force-stop` |
| 抓日志 | `hdc shell hilog -T DshMobile -x`（必须带 `-x`，否则永久阻塞） |

两个坑：

- `uitest uiInput inputText <x> <y> <text>` **单次最多注入约 120 字符**；但**字段已聚焦**时改用 `uitest uiInput text <text>` 可以一次注入整条约 170 字符的配对链接（2026-11-24 第四轮实测），无需退化成 `dsh2` 密钥 + 手动地址。
- 点击前先 `dumpLayout` 拿真实 bounds。软键盘弹出会顶起布局，直接点固定坐标容易点空（本轮就点空过一次）；输入完成后用 `keyEvent Back` 收起键盘再点按钮。

### 11.6 2026-11-24 第四轮：cloudflared 快速隧道远程通道（TC-16B）

> 目标：验证「不在家 / 不在公司」时手机能否经**公网证书入口**配对并浏览。环境：`dsh-mobile@0.8.15` 的 cloudflared 组件（2026.10.7，快速隧道），公网入口 `https://basin-…trycloudflare.com`（临时地址，仅本次会话有效），电脑端公网入口网关 `127.0.0.1:64088`；手机**仅蜂窝**（`wlan0` 无地址，`rmnet0 10.37.47.72/32`）。

| 项 | 结果 | 证据 |
| --- | --- | --- |
| 服务端预检 | **PASS** | `GET /mobile-access/ca.cer` → **404**；`GET /mobile-access/discovery` → 200（`instanceId=f1e6987c…` = 电脑端 `installation-id`，`origin` 自洽）；`GET /mobile-access/pair` → 200 |
| 入口身份 | **PASS** | 公网入口 `instanceId` 与配对链接 `instance=` 一致（`f1e6987c…`）；与局域网自签入口的 `5499beae…` 不同——公网证书入口用插件的安装身份，而不是 CA 指纹 |
| 错误令牌 | **PASS** | `POST /mobile-access/auth/native-pair` 用 43 位假令牌 → `401 {"error":"authentication_failed"}`，客户端按 `401/403 → PAIRING_EXPIRED` 归类 |
| TC-16B 配对 | **PASS** | 手机粘贴 legacy 链接（`#instance=…&token=…`）→ `ca.cer` 404 → `pairWithSystemTrust()` → 配对成功；列表出现「basin-feelings-barriers-… / **远程** / 可达 · 刚刚」，局域网记录同时保留 |
| 浏览 | **PASS** | 点开远程设备 → ArkWeb 顶部显示隧道域名 → 加载出 DSH 主页（「探索未至之境」、工作区 `dsh-hmos-mobile`、标准模式、输入框）；服务端日志 `upstream auth … outcome=accepted status=303` |
| 设备注册表 | **PASS** | 远程设备写入独立文件 `mobile-access/remote/devices.json`（label `DeepSeek Harness HarmonyOS`，created 22:04:56，lastSeen 22:05:17）；局域网 `devices.json` 不变（仍 1 台） |

**本轮新增的两个坑（都表现为「配对码已失效或已被使用」）**：

1. **配对码默认只活 120 秒**（插件 `pairingTtlMs`，可配 10–600 秒）。远程场景要先关 Wi-Fi、切 App、粘贴，很容易超出窗口；码一过期网关回 401，客户端把它映射成「配对码已失效或已被使用」，看起来像客户端缺陷。**面板显示的有效期必须当真：生成后立刻粘贴。**
2. **管理接口按通道分开**：`POST /api/mobile-access/pairing/open` 作用于**当前活动**网关（本次是局域网入口），它生成的码在公网入口一定 401；远程通道要用 `POST /api/mobile-access/remote/pairing/open`（局域网对应 `/api/mobile-access/lan/...`）。自动化脚本拿错通道会稳定复现“码失效”。

**复现最短路径**（本轮已脚本化）：`/api/mobile-access/remote/pairing/open` 取响应里的 `appPairUrl` → 手机 `uitest uiInput text` 填链接 → 点「开始配对」→ 服务端 `remote/devices.json` 计数 +1 即成功。

**结论**：客户端远程路径（公网证书 → 系统信任库 → 远程记录 → ArkWeb 浏览）**首次端到端跑通**；`preserveRemotePin`（TC-18B 的端到端部分）仍需要一次“远程已固定 CA 后再用 dsh1 密钥配对”的实验，本轮未做。

### 11.7 2026-11-24 第五轮：扫码通道接入（TC-32…TC-34）

> 目标：把「复制链接 → 聊天工具发到手机 → 粘贴」换成「电脑显示二维码 → 手机扫」。实现走**系统 Scan Kit 默认界面**（[ADR-0006](adr/0006-scan-with-system-scankit-ui.md)），因此客户端不申请相机权限，也没有自绘取景器。环境同上（Mate 60 Pro+ / HarmonyOS 7.0.0.111 / API 26，`dsh-mobile@0.8.15`，局域网入口 `192.168.100.30:3443` + cloudflared 快速隧道远程入口）。

| 项 | 结果 | 证据 |
| --- | --- | --- |
| 构建与安装 | **PASS** | `build.ps1`（本地自动签名配置）→ `entry-default-signed.hap`（453,481 B）→ `install.ps1` → `msg:install bundle successfully` |
| TC-02 复验（33 项） | **PASS** | `bm clean -n … -d` 清数据回到空列表 →「运行协议自检」→「协议自检通过，33 项检查全部通过」，含本轮新增的 3 条扫码头（完整链接可直接配对 / 隧道链接判为远程 / 裸密钥仍要求地址） |
| 扫码界面（TC-32 前半） | **PASS** | 点「扫一扫二维码」→ 系统界面拉起，标题「扫描二维码」，含「安全访问相机」说明、手电筒开关、**图库入口**；全程**没有相机权限弹窗**（`module.json5` 仍只有 `INTERNET` / `GET_NETWORK_INFO`） |
| TC-34 取消路径 | **PASS** | 系统界面按返回 → 回到添加页，按钮复位为「扫一扫二维码」，**没有错误文案、没有 toast**，输入框内容不变；hilog 只有 `scan cancelled by the user` |
| TC-32 局域网扫码 | **PASS** | 22:23:16 卡片对准电脑屏幕上的局域网二维码 → `pairing QR scanned` → `pair: pairing CA fetched` → `pairing CA: basicConstraints=-1 … withinValidity=true` → `pair: served CA matches the pairing key` → `paired a DSH Mobile gateway`；服务端 `mobile-access/devices.json` 新增设备（created 22:23:16）；列表出现 `192.168.100.30:3443` / 局域网 / 可达 |
| TC-33 远程扫码 | **PASS** | 22:25:18 扫远程通道二维码 → `pairing QR scanned` → `pair: gateway served no pairing CA`（公网证书入口，按设计回退系统信任库）→ `paired a DSH Mobile gateway`；服务端 `remote/devices.json` 新增设备（created 22:25:19，probe 22:25:21）；列表出现 `pregnancy-conventional-…` / 远程 / 可达 |
| 记录持久化（重启） | **PASS** | 两次 `aa force-stop` + `aa start` 后，局域网与远程两条记录都还在、状态「可达」（截图见本轮取证） |
| 粘贴路径回归 | **PASS** | 清数据后分别用新远程码、新局域网码粘贴配对：远程 → `pregnancy-…` / 远程 / 可达；局域网 → `192.168.100.30:3443` / 局域网 / 可达，hilog `pair: pairing CA fetched` → `served CA matches the pairing key` → `paired a DSH Mobile gateway`。证明扫码改动没有破坏原有入口 |

**本轮新增的两个坑**：

1. **`uitest uiInput text` 传整条链接必须给设备端 shell 加单引号。** 链接里的 `&token=…` 会被 `/bin/sh` 当成后台操作符：`hdc shell uitest uiInput text $url` 只把 `#instance=…` 送进输入框，配对必然失败（表现为「无法识别的配对信息」）。正确写法是 `hdc shell "uitest uiInput text '$url'"`。
2. **配对码「一次性 + 120 秒」在扫码场景下更容易踩。** 同一个二维码扫第二次必定 401；面板重新生成二维码会立刻让旧码失效。所以「先生成码、再折腾 UI、最后扫」的顺序很容易超时，自动化取证时要么先扫后取证，要么把 `pairingTtlMs` 调大（属电脑端配置）。

**取证命令（新增）**：`hdc shell bm clean -n <bundle> -d` 清应用数据回到空列表（跑 TC-02 用，会让本地记录全丢）；`hdc shell uitest uiInput keyEvent Back` 取消系统扫码界面；`hdc shell hilog -T DshMobile -x` 确认只出现 `pairing QR scanned` / `scan cancelled by the user`，**没有链接原文或 token**。

**相机这一步是怎么自动化掉的**：扫码界面本身可以用 `uitest uiInput click` 拉起，剩下的只是「让取景框里有二维码」。做法是把插件 `pairing/open` 返回的 `qrSvg` 写进一个本地 HTML（白底、64vmin、顶部留白避开任务栏悬浮窗），用默认浏览器打开，然后从 hdc 注入点击「扫一扫二维码」；只要手机仍对着屏幕，9 秒内就会自动解码、自动配对、回到列表。这条路径比手点更稳，因为省掉了「人看一眼再按」的时间，配对码 120 秒的窗口不再紧张。

**一个未解释的现象**：22:23 那次局域网扫码之后，列表里只剩局域网记录，先前 22:19 配对的远程记录不见了；随后两次「force-stop + start」都稳定保留两条记录，重配远程后再重启也正常，未能复现。当时手机正被人工操作，最可能是手动删除了该卡片；若后续再出现「记录无故消失」，按「`bm clean` / 手动删除 / `DeviceStore.save` 未 flush」三个方向查，本条留作线索。

**结论**：扫码通道端到端跑通——局域网（CA 固定）与远程（系统信任库）两条入口都能从二维码直接完成配对，取消与非配对码路径也有覆盖；TC-32、TC-33、TC-34 均为 PASS。

### TC-40 任务通知点击直达会话

| 项 | 内容 |
| --- | --- |
| 前置 | 已开启任务通知且电脑端有运行中的任务 |
| 步骤 | 1) 下拉通知栏点击「DSH 任务」通知；2) 观察打开的页面与电脑端访问日志 |
| 预期 | 打开已配对电脑上的对应会话（同源 `/?dsh-session=<base64url>` 路由）；未知设备键或伪造 navigate 参数被拒绝；配置变更或重开不会重复跳回旧通知路由 |
| 证据 | 通知栏截图、页面截图、网关访问日志、`hilog -T DshMobile` |
| 备注 | 2026-12-25 已在模拟器 + 任务桩网关端到端验证（`GET /?dsh-session=dGFzay1ydW5uaW5nLTE`） |

### 11.8 2026-12-25 第六轮：0.8.14 parity 真机验收（Mate 60 Pro+）

| TC | 结果 | 证据与说明 |
| --- | --- | --- |
| TC-01 | PASS | 新签名 debug HAP 安装/启动正常，深色主题、无相机权限弹窗 |
| TC-04 / 19 / 20 | PASS | 远程通道 `https://dsh.mcqx.pet:8443` 重新配对后「公司」显示 `Reachable · 刚刚`；ArkWeb 加载真实 DSH 会话页，Cookie 注入生效；首次打开撞上 HTTP 429 `rate_limited`（TC-14 预期限流），等待窗口后点「Retry」正常加载 |
| TC-35 | PASS（实况窗按权限降级） | SSE `task progress stream connected` + 常驻通知「Running 1 · Waiting 0 · Failed 0」真实发布；`live view unavailable: 1003500005 The right of liveView is not enabled` 为未获华为 PROGRESS 场景权限时的预期降级，普通通知仍正常 |
| TC-36 | PASS（修复 2 处） | 日本語 / English / 跟随系统切换生效；真机暴露设备卡片「局域网 / 远程」为硬编码中文，已补 `mode_lan` / `mode_remote` 八语言键；`⚙` 与 `⟳` 在本机字体下显示异常，分别改为 `≡` 与 `↻` |
| TC-38 | PASS | 根页面按返回键后 ability 进入 `BACKGROUND`，重开后沿用同一 `/?dsh-session=...` WebView 状态 |
| TC-40 | PASS | 点击任务通知直达 `https://dsh.mcqx.pet:8443/?dsh-session=<base64url>`，打开对应会话 |

**签名与凭据的重要结论**：`devecocli signature generate` 每次都会重新生成 p12/csr/证书；HarmonyOS Asset Store 的凭据与签名证书绑定，换签名重装后旧 `deviceToken` 不可读，设备列表元数据仍在但 `isConnectable()` 为 false、状态停在「未检测」。两轮对照（重新配对 → Reachable；再换签名重装 → Not checked）已证实该因果。因此**不要在同一台真机上反复重新生成签名**；确需重签时必须重新配对。

### 11.9 2026-12-25 第七轮：重装后的真机回归与体验修复（Mate 60 Pro+）

为验证干净安装路径，本轮先卸载旧构建（签名指纹 `5AC760…`），再安装用 11-24 签名材料构建的新 HAP（`BF8EC0…`）；本机配对清空后，用新的「家」远程入口链接（`https://dsh-home.mcqx.pet:8443/mobile-access/pair#...`，不记录 token）重新配对，再逐项验证本轮修复：

| 项 | 结果 | 证据与说明 |
| --- | --- | --- |
| TC-02 | PASS | 空列表「运行协议自检」弹窗「协议自检通过 · 52 项检查全部通过」 |
| 重配对（家 / 远程） | PASS | 粘贴完整配对链接 → 列表出现 `dsh-home.mcqx.pet`，`远程` / `可达 · 刚刚`；点开后 DSH 首页正常加载（`Loading plugins…` 后进入「探索未至之境」） |
| 同签名覆盖安装 | PASS | 后续 `hdc install -r` 同一签名的新构建，凭据保持有效：仍可达，可打开并加载 DSH 页面 |
| TC-36 补充 | PASS | 切 English 后卡片显示 `Remote / Reachable / · 4 min ago`（相对时间已本地化）；副标题过长改为单行省略号，右上 `≡` / `+` 不再被挤出屏幕；设置页的 `Run protocol self-check` 弹窗为英文 |
| 复制链接 | PASS | 长按设备 → 新增「复制链接」→ toast「已复制链接」→ 用系统粘贴控件回填 `https://dsh-home.mcqx.pet:8443/`（链接不含凭据） |
| 剪贴板粘贴 | PASS（修复） | 原自定义「从剪贴板粘贴」在 HarmonyOS 7 报 `clipboard read unavailable`（`READ_PASTEBOARD permission denied`，system_basic 受限权限）。改用系统 `PasteButton` 安全控件：点击后临时授权读取，回填链接并 toast「已从剪贴板粘贴」 |
| 设置 → 协议自检 | PASS | 新增常驻入口（设置列表底部，无需空列表）；中英文下均可运行并 52 项全过；设置页改为可滚动，小屏不会截掉入口 |
| 凭据缺失状态 | 代码完成，未单独复现 | `deviceToken` 为空（重装或换签名后）与电脑端撤销分开显示：卡片「需重新配对」、点击提示与「电脑端已移除」区分。本轮重新配对后已没有缺凭据记录可测 |

附带改动：i18n 新增相对时间 5 键（`time_never` / `time_just_now` / `time_minutes_ago` / `time_hours_ago` / `time_days_ago`）、`copy_link` / `link_copied` / `link_copy_failed`、`status_needs_pairing` / `pair_credential_lost`，八语言补齐（52 项自检中的「八种界面语言字典完整」通过）；LiveView 标题与计数文本改用 `AppService.tr` / `trFormat` 与新键 `task_live_ended`（设备无 PROGRESS 权限，仅编译验证）。旧的 `家（局域网）` / `家` / `公司` 记录随重装清空，公司待去公司后重新配对。

### 11.10 2026-12-25 第八轮：原生桥补齐至 15 项（Mate 60 Pro+）

本轮用本地桥接桩（沿用原 CA，instanceId `46ca62de…`）配对真机验证：Windows 防火墙未放行 13443，先用 `hdc rport tcp:13443 tcp:13443` 把手机 `127.0.0.1:13443` 反向转到电脑；桩必须监听 `0.0.0.0`（rport 转到电脑的 127.0.0.1）。页面经 `/control` 轮询接受 `caps` / `clip` / `pick` / `camera` 指令，结果回传 `/lastresult`。

| 项 | 结果 | 证据 |
| --- | --- | --- |
| capabilities = 15 | PASS | `CAPS:15:files.pick,camera.capture,share,files.share,files.save,clipboard.read,clipboard.write,auth.renew,notification.notify,notification.settings,notification.background.get,notification.background.set,mobile.switch-computer,mobile.display-scale.get,mobile.display-scale.set`（顺序与 Android 清单一致） |
| TC-37B `clipboard.read`（PasteButton） | PASS | 页面 `clipboard.write` 写 `clip-read-ok-123` 后 `clipboard.read` → App 弹「网页请求读取剪贴板」授权层（系统 PasteButton）；点「粘贴」后页面收到 `CLIP_OK:"clip-read-ok-123"` |
| TC-37B `files.pick` | PASS | 系统 DocumentViewPicker（`accept:['text/plain']` → 后缀筛选）→ 选下载目录的 28 B 文本 → `PICK_OK:dsh-pick-test.txt|text/plain|28|dsh pick file 2026-12-25 OK` |
| TC-37B `camera.capture` | PASS | 系统 CameraPicker（模块未申请 CAMERA 权限）→ 拍照 → 确认 → `CAM_OK:dsh-camera-…jpg|image/jpeg|2940015|JPEG` |
| TC-37B 取消路径 | PASS | `files.pick` 选择器按返回 → 页面 `ERR:pick:cancelled` |
| TC-32 前半 / TC-34 复验 | PASS | 同构建点「扫一扫二维码」→ 系统「扫描二维码」界面（安全访问相机 / 轻触照亮 / 图库）；按返回回添加页，无错误文案，hilog 仅 `scan cancelled by the user` |
| TC-32 自签 dsh2 二维码扫码（当晚补验） | PASS | 把 `https://127.0.0.1:13443/mobile-access/pair#key=dsh2.<64hex>.<43>` 生成 900×900 PNG 并在电脑 Chrome 窗口最大化显示 → 手机扫码界面摄像头识别 → Toast「已识别配对二维码」→「正在验证电脑身份并配对…」→ 桩收到 `GET /mobile-access/ca.cer` → `POST /mobile-access/auth/native-pair` → `native-probe` → 列表出现「127.0.0.1 · 局域网 · 可达 · 刚刚」；验证后删记录、清二维码图片、移除 rport 并停桩 |

验证后已删除桩设备记录（原有 `dsh-home` / `WIN-BKEH04GKOHB` 两条配对保留）、删掉推送的测试文件、移除 hdc rport 并停桩。

补验时也试过扫码界面的「图库」入口：把二维码 PNG 推到 `Pictures` / `DCIM/Camera`，但媒体库未索引（`mediatool query` find 0，重启后仍未入），最终改用摄像头识别电脑屏幕上的二维码；重启后 hdc 一度 Offline，重新插线并重新允许 USB 调试后恢复。


### 11.11 2026-12-25 第九轮：TC-22 续期失败后恢复（桥接桩）

用桥接桩新增的 `/stub/renew?reject=1` 让 `POST /mobile-access/auth/native-renew` 返回 401，再恢复 200：

| 步骤 | 结果 |
| --- | --- |
| 1 | 重新配对桩并打开设备：页面加载 `API_READY`，桩 `renewCount` 3 |
| 2 | 返回列表 → 设 reject=1 → 点开设备：`native-renew` 401 → 界面「无法打开电脑端页面 / 这台电脑已不再信任本设备，请删除记录后重新配对」+「重试」「返回列表」 |
| 3 | 设 reject=0 → 点「重试」：自动再次 `native-renew` 成功 → 页面恢复 `API_READY`；没有重新配对，设备记录未变（`renewCount` 6→8，`RENEW_OK #7/#8`） |
| 4 | 页面保持打开不动约 10 分钟：桩 `renewCount` 8→9（`RENEW_OK #9`），无任何点击 → 10 分钟定时 `renewSession` 生效，页面仍为 `API_READY` |

说明：401 会被客户端归类为凭据失效并直接提示（既有分类，由桩人为 401 造成）；本用例证明「续期失败后重试/重进可以再次续期成功，无需重新配对」以及「10 分钟周期自动续期」。验证后删除了桩设备记录、停桩并移除 rport。

### 11.12 2026-12-25 第十轮：TC-23 删除记录后 Cookie 清理（桥接桩）

为取证，`AppService.clearSessionCookies(origin?)` 清理后用 `WebCookieManager.fetchCookieSync(origin)` 检查是否剩余 Cookie，只写 `session cookie cleanup: empty` / `remaining`（不输出值）；`remove()` 传被删记录的 origin，`pair()` 传目标 origin。

| 步骤 | 结果 |
| --- | --- |
| 1 | 配对桩并打开页面：`API_READY`（会话 Cookie 已装入） |
| 2 | 返回列表 → 长按「删除本机记录」→ 确认 → hilog `session cookie cleanup: empty`（22:46:37） |
| 3 | 重新粘贴配对同一桩（`pair()` 清 Cookie → hilog 22:46:58 `session cookie cleanup: empty`）→ 打开设备 → `API_READY`，浏览正常；无需电脑端额外操作 |

验证后已删除桩记录、停桩并移除 rport。

### 11.13 2026-12-25 第十一轮：TC-13 设备数量上限（409，桥接桩）

桩 `GET /stub/pair-limit?on=1` 让 `POST /mobile-access/auth/native-pair` 返回 409 `{"error":"device_limit"}`。

| 步骤 | 结果 |
| --- | --- |
| 1 | 添加电脑页填 dsh2 key + `127.0.0.1:13443` → 开始配对 → `ca.cer` 成功 → `native-pair` 409 → 界面「配对设备数量已达上限，请先在电脑端移除不用的设备」 |
| 2 | 返回列表：仍只有原两条设备记录，没有新增 `127.0.0.1` 记录；桩日志 `PAIR_REJECTED_LIMIT` |
| 3 | 恢复开关 on=0，停桩并移除 rport |

说明：这是对客户端 409 分类与提示的桩验证；真实「电脑端设备数达到插件上限」没有在用户环境故意触发（按 TC 备注不要反复触发）。

### 11.14 2026-12-25 第十二轮：TC-39 崩溃摘要脱敏（真机）

为验证 `errorManager` 的未捕获异常路径，临时在 `EntryAbility.onCreate` 的 `installCrashGuard()` 之后注入一次 `throw new Error('TC-39 synthetic crash https://…?token=… at E:\…\EntryAbility.ets')` 的调试构建（验证后 revert，正常构建已重装）。

| 步骤 | 结果 |
| --- | --- |
| 1 | 临时构建启动 → hilog `uncaught exception: Error name:Error / Error message:TC-39 synthetic crash <url> at E:\aicode\…\EntryAbility.ets` —— URL 已脱敏，但 **Windows 反斜杠路径没有被脱敏** |
| 2 | 修复 `sanitizeCrashText` 的路径正则末段 `\/` → `[\\/]`；新增自检「崩溃摘要脱敏 Windows 反斜杠路径」；自检 53→54 项 |
| 3 | 再注入同一 throw 构建 → hilog `… <url> at EntryAbility.ets`（无 `aicode`）；读取 `dsh_mobile_settings` 的 `last_crash`：`aicode` 不存在、`EntryAbility.ets` 在、token 字符串不存在 |
| 4 | revert 临时 throw，重装正常构建，App 启动回列表正常；自检 54 项全过 |

### 11.15 2026-12-25 第十三轮：files.save / files.share 字段契约修复（TC-37）

对照 dsh-mobile `client.js` 与 Android `NativeBridge.kt` 发现此前实现字段不匹配（真实 DSH 页面会失败）：
- client `begin` 传 `{name, mime, bytes}`，期望 `{id}`；我们读 `byteLength/totalBytes`、回 `transferId`
- client `append` 传 `{id, offset, data}`，要求 `{nextOffset}`；我们读 `transferId` 且不回 nextOffset
- client `finish` 传 `{id}`，要求 `{ok:true}`；我们的 finish 无 value；mime 要到 finish 才读 input.mime

修复：`SaveTransfer` 记 mime；begin 接受 `bytes`（保留旧别名）并回 `{id}`；append 接受 `id`、回 `{nextOffset}`；finish 回 `{ok:true}` 且 share 使用 `transfer.mime`；cancel 接受 `id`。另：DocumentViewPicker 的 URI 上 `fileIo.copyFileSync(source, uri)` 失败（生成 0 字节目标、页面收到 `storage`），改为 `fileIo.openSync(uri, READ_WRITE|TRUNC)` 循环 read/write（`copyToPickedUri`）后成功。

真机桩页面（调用序列与 client.js 一致）：

| 步骤 | 结果 |
| --- | --- |
| `files.save` begin/append/finish → 系统保存选择器 → 选择 Download → 确认 | 页面 `SAVE_OK:28`；`Download/com.huawei.hmos.browser/dsh-save-ok.txt` 28 字节，内容 `dsh save content 2026-12-25` 与源一致 |
| `files.share` begin/append/finish → 系统「选择打开方式」分享面板（信息 / 哔哩哔哩 / 小红书 / 极空间 / 更多打开方式…） | 页面 `SHARE_OK:29` |
| 取消/清理 | 返回取消后页面 `ERR:save:cancelled`；已删测试文件、停桩、移除 rport |

备注：尚未在真实 DSH 文件预览菜单走完（需要带可预览文件的会话）；协议层已按 client.js 字段契约与 Android 实现对齐。

### 11.16 2026-12-25 第十四轮：TC-37 真实 DSH 文件预览菜单（真机）

在 `dsh-home.mcqx.pet:8443`（远程已配对）的会话「安卓模拟器安装 MoonSoil 应用」里打开图片附件 `white_screen.png` 的文件预览，点路径文本 `E:\aicode\rea_learning\moonsoil_emulator_check\white_screen.png`：

| 步骤 | 结果 |
| --- | --- |
| 路径点击 | 弹出 dsh-mobile viewerMenu：「复制路径」「分享文件…」「保存到…」 |
| 点「保存到…」 | 状态「正在分享…」→ 系统「选择路径」→ Download → 文件名 `white_screen.png` → 确认 → 保存成功：`/storage/media/100/local/files/Docs/Download/white_screen.png`，22944 字节，PNG 魔数 `89 50 4E 47 0D 0A 1A 0A` |
| 再点路径 →「分享文件…」 | 系统「选择打开方式」分享面板（信息 / 哔哩哔哩 / 小红书 / 极空间 / 更多打开方式…） |
| 清理 | 已删除保存副本；退出分享面板后前台一度是微信「发现」页，用 `aa start` 把 DSH 拉回前台（没有选择分享目标） |

## 12. 真机待复测清单（协议/安全改动）

本轮追平安卓 0.8.14 涉及协议、TLS、通知、权限与原生桥改动。模拟器已完成构建、安装、自检与桩网关端到端验证；插上真机后按以下顺序复测，并在提交信息中列出实际执行的 TC 编号：

| 顺序 | TC | 真机侧重点 | 2026-12-25 状态 |
| --- | --- | --- | --- |
| 1 | TC-01、TC-02 | 首次安装/启动、空列表「运行协议自检」应为 **54 项全过** | TC-01 PASS；TC-02 PASS（§11.9 重装后 52 项全过） |
| 2 | TC-04、TC-32、TC-33、TC-34 | 真实局域网/远程配对、系统 Scan Kit 扫码 UI（无相机权限弹窗）、取消路径；确认日志无链接原文或 token | TC-04 远程粘贴 PASS；扫码三项待复测 |
| 3 | TC-19、TC-20、TC-22、TC-23 | 真实 DSH 页面浏览、自签 CA 的 SSL 续接、会话续期、删除记录后 Cookie 清理 | TC-19/20 PASS；TC-22/23 待复测 |
| 4 | TC-35 | 厂商通知权限、锁屏/状态栏实况窗（LiveViewKit 授权）与桌面卡片更新 | 常驻通知 PASS；实况窗因无 PROGRESS 权限按设计降级 |
| 5 | TC-36、TC-37 | 界面语言切换（简体中文 ↔ 日本語 ↔ 跟随系统）；真实 DSH 页面 `files.save.finish` 文件选择器与 `files.share.finish` 分享面板 | TC-36 PASS（另修相对时间本地化、英文顶栏溢出 §11.9）；TC-37 待复测 |
| 6 | TC-38、TC-39、TC-40 | 返回后台保留 WebView 状态、崩溃摘要脱敏、点击任务通知直达对应会话 | TC-38/40 PASS；TC-39 待复测 |
| 7 | TC-16B、TC-18B | 远程公网证书入口与已固定 CA 的远程降级保护（如有对应测试环境） | 待复测 |

**第八轮补充（§11.10）**：原生桥扩至 15 项并真机桥接桩验证 PASS（`CAPS:15`、`clipboard.read`、`files.pick`、`camera.capture`、取消路径）；同构建再次确认 TC-32 前半（扫码界面可拉起）与 TC-34（取消无错误文案）；当晚补验 TC-32 自签 dsh2 二维码扫码配对 PASS（§11.10）；第九轮验证 TC-22 续期失败恢复与 10 分钟定时续期 PASS（§11.11）；第十轮验证 TC-23 删除记录后 Cookie 清理 PASS（§11.12）；第十一轮用桩验证 TC-13 的 409 客户端提示（§11.13）；第十二轮真机验证 TC-39 崩溃摘要脱敏（并修复 Windows 反斜杠路径未脱敏，§11.14）；第十三轮修复 `files.save`/`files.share` 字段契约并用桩页面走通 finish（§11.15）；第十四轮在真实 DSH 文件预览菜单走通保存到…与分享文件…（§11.16）。仍未覆盖：TC-33（远程通道扫码）、TC-15 网关侧策略、TC-16/17、TC-18B。

**2026-12-25 第七轮盘点 · §12 剩余项的外部条件**（客户端侧可验证项均已通过）：
- TC-33（远程通道二维码）：需要远端电脑管理接口（仅 loopback）生成新 pairing QR；旧码已过期。
- TC-15 网关侧：`extraAllowedCidrs` 保存后 `trustedNetworksRestartRequired=true`，需重启网关/DSH（会中断本会话），未操作。
- TC-16 命名隧道、TC-17 自签 FRP：无对应基础设施。
- TC-18B：需要一台「远程 + 固定 CA」的自签入口；`preserveRemotePin` 规则由自检覆盖。
