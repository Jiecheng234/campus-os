# RN → HarmonyOS 功能同步进度

- **RN 基线**：v2.1.1（`src/` + `android/`），上游 `a2dbb9f`（2026-07-11）后冻结。
- **Harmony 代码基线**：`11af855` + 当前工作区未提交改动；26 个 feature，任务 **603 / 603**（mail-attachments/T08：邮件附件下载/打开闭环，T001–T021 完成；campus-small-parity/T07 天气详情、成绩切换、健康入口已完成；auth-2fa-trust-recovery/T03 等此前记录与待办见变更历史）。
- **最后更新**：2026-12-15（learn 会话加载失败修复：上游 ID 登录下发的 learn 回调路径从 `/b/` 改为 `/f/`，旧硬编码 `/b/...` 返回 403 导致 learn 未激活、学习页 `trace=no_csrf`；改为校验并跟随 ID 成功页下发的 learn 回调，新增 `AuthGuards.resolveLearnRoamCallback` 纯函数与启动自测断言；冷启动自动登录实测 `LEARN_ROAM code=200 len=115688` → `LEARN_CSRF ok len=36` → `FETCH_COURSES code=200 len=4458`，学习页恢复显示 5 门课程 / 2 项作业 / 10 通知 / 71 文件，课程详情可打开；非 T07/T08 回归，真机旧版本也受同一上游变更影响；修复版已通过 devecocli 部署真机 183.173.246.185:42803（Smoke PASS，真机冷启动自动登录 LEARN_ROAM 200 → LEARN_CSRF ok → FETCH_COURSES 200，学习页显示 5 门课程 / 2 项作业 / 10 通知 / 71 文件）；T07/T08 其余交付见变更记录）

> 本文件记录**功能层**同步进度；SDD 任务层进度见 `harmony/specs/INDEX.md`，
> 上游仓库同步见 `docs/UPSTREAM-SYNC.md`，实现细节与已知限制见 `harmony/DEVELOPMENT.md`。

---

## 1. 口径

- 原项目是 **React Native Android-only** 应用。`android/` 是 RN 宿主 + 原生模块
  （通知、WorkManager/Headless、IMAP/SMTP 邮件），不是独立的原生 Android UI 工程。
- 鸿蒙版是**纯 ArkTS 原生重写**，不是 RN 运行时；`harmony/` 对 `src/` 的跨端 import 为 0。
- 状态定义：

| 状态 | 含义 |
|---|---|
| ✅ 已对齐 | 主要用户流程与 RN 等价；允许实现方式不同（如邮箱 HTTP vs IMAP） |
| 🟡 部分对齐 | 主流程可用，但缺少 RN 的某些字段、动作或页面 |
| ⛔ 未迁移 | RN 用户可见，Harmony 无对应实现 |
| ➖ 不适用 | RN 本身未暴露、占位，或双方都未完成 |

> **任务完成 ≠ 功能同步。** `328/328` 表示各 feature 的规格内任务已闭环，
> 不代表与原 RN 功能完全等价。本文件以源码行为为准，不以 `tasks.md` 复选框替代功能验收。

---

## 2. 总览

| 指标 | RN v2.1.1 | Harmony `11af855` |
|---|---:|---:|
| 底部 Tab | 6 | 6 |
| 登录后页面 / 子页面 | 6 Tab + 29 Stack 页面 | 6 Tab + 18 feature 目录 |
| AI function-calling 工具 | 49 已注册 / 51 已定义 | 45（35 只读 + 10 可逆写） |
| 校园子系统 | 9 个入口 | 9 个入口，均有页面 |
| 发布状态 | Android debug keystore | `harmony-v0.1.0`，debug 签名 |

**功能同步粗估：约 80%。**
其中核心只读查询链路约 95%；支付/充值、后台监控、高风险写操作约 30–40%。
该比例是人工估算，仅用于排优先级，不作为验收指标。

---

## 3. 功能矩阵

### 3.1 框架 / 认证 / 设置

| 功能 | RN 基线 | Harmony 现状 | 状态 |
|---|---|---|---|
| 6 Tab + 登录门控 + 跨页导航 | Bottom Tabs + Native Stack | `Index.ets` Tabs + `UiEvents` + `BackDispatcher` | ✅ |
| 统一认证 / 2FA / SM2 | WebVPN→OAuth→ID、短信/微信/TOTP | 同链路，`TsinghuaAuthService` + `SessionManager`；2FA 判定只认中文「二次认证」标记（`AuthGuards.isTwoFactorRequiredPage`）；TOTP/普通验证码动作区分；roam/learn 内二轮 2FA 最多续 1 轮（auth-2fa-trust-recovery，2026-11-08） | ✅ |
| 自动登录 / 凭证恢复 | Keychain + Preferences | Asset Store Kit + `SettingsManager` | ✅ |
| 信任设备 | 服务端指纹白名单（`saveFinger`） | 本机凭证落盘门控 + 退出/启动清理；仅勾选信任才发起 `saveFinger` 登记，登记失败（名额满等）不中断认证但提示警告且不落盘（auth-2fa-trust-recovery，2026-11-08） | ✅ |
| Cookie 持久化 | 原生 Cookie Jar + AsyncStorage | 手动 Cookie 池，仅内存态；冷启动靠自动登录恢复 | 🟡 |
| 中英 i18n | 自建 i18n | `I18n.ets` + batch1/batch2，高频页与校园/学习子页已迁移 | ✅ |
| 演示模式 | 有 | 有，零真实请求 | ✅ |
| 设置页 | Provider/语言/信任/监控/审计/缓存/退出 | Provider/语言/信任/清理/退出/版本；AI 权限/操作记录已交付；AI 记忆/监控入口仍为禁用态 | 🟡 |
| 发布签名 | debug keystore，不可上架 | debug 签名，不可上架 | 🟡 |

### 3.2 首页 / 学习 / 日程

| 功能 | RN 基线 | Harmony 现状 | 状态 |
|---|---|---|---|
| 首页工作台 | 今日课、DDL、未读、天气、同步、AI 建议 | 同结构；`HomePage` + `CampusDataService` + `WeatherService` | ✅ |
| 天气详情 | 独立 `WeatherDetail` 页 | `WeatherDetailPage`（当前天气卡 / 12 项逐小时 / 3 天逐日 / 2×2 出行指标 / 刷新与失败重试）+ 首页天气副标题「详情」入口；服务层 `WeatherService.fetchWeatherDetail`（Open-Meteo 3 天、独立 30 分钟缓存，条件/建议返回 i18n 键）；演示模式首页与详情均内置示例零请求；Mate 80 Pro Max 模拟器实测（真实模式四区块完整、手动刷新可用、页脚单 `%`、返回回到首页；演示模式零请求） | ✅ |
| 课程列表 | 课程/教师/课号 | `LearningPage` 真实列表 | ✅ |
| 课程详情聚合 | 课程下作业/通知/资料 | `CourseDetailPage` 三分组 + 按课程补拉 + 嵌套下钻；真实会话走查 6 作业/2 通知/15 资料 | ✅ |
| 作业列表/详情 | 状态、截止、详情、附件 | 列表 + 详情拉取；作业标签按「未提交 + 手动 DDL」合并；附件下载未接 | 🟡 |
| 通知列表/详情 | 未读、发布人、HTML 正文 | 列表 + 详情正文（内联优先，空则按课程补拉）；纯文本展示、不回写已读；真实正文已走查 | 🟡 |
| 资料列表/详情 | 下载/外部打开/WebView 预览 | 详情 + 带会话 WebView 预览 + 私有目录下载；扩展名按 fileType/Content-Type/Disposition 修正；已下载可打开/另存为/删除；真机 PPTX 预览与导出 PASS | ✅ |
| 手动 DDL | 持久化增删 | `ManualDeadlineStore` 持久化增删；学习页/首页/AI 同源；重启保留与跨页即时一致走查 PASS | ✅ |
| 课表周视图 | 周网格、学期、周切换 | 同能力，真实教务数据 | ✅ |
| 课表交互增强 | 块状课表、课程详情、时间线、配色 | `schedule-visual` + `schedule-interaction` | ✅ |
| 个人日程 | 新增/删除、日程页展示 | `PersonalEventStore` 持久化（`@campusos/personal_events`）；日程页增删改查（表单 + 详情 + 删除二次确认）+ 选中日合并列表 + 首页「今日课程」合并展示；AI 写工具经 `ScheduleManager` 门面；重启保留 | ✅ |
| App 内 WebView | PDF/Office/图片/文本预览 | `WebViewerPage` 已接资料预览（Cookie + 桌面 UA + 进度/失败）；真实会话 PDF 预览 PASS（非登录页） | ✅ |

### 3.3 校园子系统

| 功能 | RN 基线 | Harmony 现状 | 状态 |
|---|---|---|---|
| 新闻列表/搜索/详情 | 7 频道、搜索、分页、HTML 详情 | `NewsPage` 真实列表/详情 | ✅ |
| 新闻收藏/订阅 | 服务层实现，UI 未调用 | 未实现 | ➖ |
| 空教室查询 | 教学楼/周次/节次占用 | `ClassroomPage` 真实查询 | ✅ |
| 成绩/GPA | 本科/研究生切换、学期分组 | 本科/研究生分段切换；`CampusDataService.fetchGrades(graduate)` 分学段漫游 yyfwid/URL/列位（本科 3/5/7/9/11，研究生 3/5/9/11/13），GPA 口径不变（P/F 不计学分绩、allCredit 计入）；演示模式双学段本地示例零请求；Mate 80 Pro Max 模拟器实测：本科真实 67 门 / GPA 3.27，切研究生无权限（服务端「您无权限访问」）显示可读失败态并可重试，切回本科经重漫游恢复 67 门 / GPA 3.27；演示两学段 mock GPA 3.63 / 3.71（P/F 显示 N/A、不计入 GPA）；真实研究生账号取数待有权限会话 | ✅ |
| 体测 | 汇总/单项/参考分 | 真实接口；上游 JSONP 缺陷待复验 | ✅ |
| 电费查询 | 余额/房间/记录 | `DormitoryPage` 真实查询 | ✅ |
| 电费充值 | 支付宝 payCode + 网页兜底 | 明确不迁移，按钮仅提示 | ⛔ |
| 洗衣房 | 洁力/海乐楼宇/楼层/机台 | `LaundryPage` 只读 | ✅ |
| 校园卡余额/流水 | 卡信息、近 7 天流水 | `FinancePage` 真实查询 + AES-ECB 解密 | ✅ |
| 校园卡充值 | 10–200 元 + 支付宝 | 明确不迁移 | ⛔ |
| 校园网 | 余额/账号/设备/验证码登录/注销 | `NetworkPage` 全链路 | ✅ |
| 图书馆座位 | 馆→层→区→座位、预约/取消 | `LibrarySeatPage` 全链路 | ✅ |
| 研读间 | 类型/资源/成员/预约/取消 | `LibraryRoomPage` 全链路 | ✅ |
| 体育场馆 | 场馆/时段/记录浏览（UI 只读） | `SportsBookingPage` 只读 | ✅ |
| 体育预约/支付/退订 | 服务层有，UI/AI 未暴露 | 未实现；Phase 0 决策：本轮纳入（有意超出 RN UI 的扩展） | ⛔ |
| 清华邮箱核心 | Android 原生 IMAP/SMTP | Coremail HTTP：列表/搜索/读信/已读/删除/移动/发送 | ✅ |
| 邮件附件下载 | 原生 IMAP 下载到 cacheDir | `MailService.downloadAttachment(messageId, part)` 从 raw RFC822 的 MIME 路径取原始字节（base64/QP 原始字节解码、30 MiB 上限、HTML/错误 JSON/空内容拒绝）；`MailDetailView` 附件行「下载/下载中/打开/重试」+ 错误码 i18n；`MailAttachmentStore` 私有 `mail_attachments/` 原子落盘/路径清洗/in-flight 去重；打开/另存为复用 `LocalFilePreview`（从 `LearningFileStore` 抽离）。Mate 80 Pro Max 模拟器实测：真实 7 附件邮件中 366.5 KB PDF 下载 375259B 并通过 PreviewKit 打开（375.26 KB）、PNG 下载 285621B、image001 7528B、image002 46148B；重启/重进详情仍显示「打开」；演示模式点击零请求不落盘。限制：附件发送本轮不做（➖）、inline 图片不内嵌、>30 MiB 拒绝、学习资料 FileDetailPage 专项上机待补（learn 回调已于 2026-12-15 修复，课程页恢复加载） | ✅ |
| 邮件附件发送 | 未接系统文件选择器 | 未实现 | ➖ |
| 健康打卡/报修入口 | WebView 入口 | `DormitoryPage` 电费视图新增「健康打卡 / 报修」入口：真实模式先 `ensureDormHealthWebSession`（id-roam `0a993…/0`）再经 `WebViewerPage`（`includeWebvpnCookies` 同步 learn/id/webvpn 三域 Cookie）打开官方宿舍服务系统 URL；激活失败可取消/继续进入（代码评审，未模拟上游失败）；演示模式零请求；Mate 80 Pro Max 模拟器实测：真实模式 `DORM_HEALTH_SESSION ok` 后打开官方「宿舍服务系统」页、系统返回关闭 WebView 回宿舍页；演示开关即时生效后点击仅 toast（`HEALTH_DEMO_BLOCKED`，零请求、不打开 WebView） | ✅ |
| 培养方案 | 服务层占位，返回 0/空数组 | mock 页且入口隐藏 | ➖ |
| 课程评估 | README 明确未完整接入 | 未实现；Phase 0 决策：本轮不做 | ➖ |
| 选课/退课 | AI 工具提供（无独立页面） | 服务层完成（T03 `CourseRegService`：学期 / 已选课程 / 课余量搜索 / 选课 / 退课，写操作 POST 仅一次 + 三态结果判定）；AI 工具待 T14 注册；真实增删待选课开放时段，按受控步骤验证（选课 → 回查已选 → 退课 → 再回查） | 🟡 |
| 邮件门户 WebView | 路由已注册，无导航入口 | 未实现 | ➖ |

### 3.4 AI

| 功能 | RN 基线 | Harmony 现状 | 状态 |
|---|---|---|---|
| AI 对话 | 多会话、流式、失败重试 | `AIChatPage` + `AIChatManager` + `LLMService` | ✅ |
| 多 Provider | OpenAI/DeepSeek/Qwen/Moonshot/自定义 | OpenAI 兼容协议 + 预设 | ✅ |
| Agent 工具 | 49 已注册 | 45（35 只读 + 10 可逆写） | 🟡 |
| 写操作治理 | dry-run→确认→执行→验证→审计 | 同链路；审计持久化（200 条上限 + 写入前脱敏），设置页可回看/清空 | ✅ |
| AI 长期记忆 | 常用图书馆/默认金额/关注课程/备注 | `AIMemoryStore` 已持久化 | ✅ |
| AI 记忆管理入口 | 设置页可查看/清除 | 设置页仍显示“暂不支持” | ⛔ |
| AI 操作记录 | 按风险/结果展开、可清空 | 已对齐（ai-governance，2026-10-22）：审计持久化跨重启（`storage/ActionAuditStore.ets`，200 条上限 + 写入前脱敏 + 串行写队列）；设置页 AI 治理区回看最近 6 条 + 展开详情 + 二次确认清空（`pages/settings/AIAuditPanel.ets`）；写入点在 `services/ai/AgentService.ets` `appendAuditRecord` 双写；build + 模拟器 UI 验证 PASS（清空取消/确认、重启后仍为空） | ✅ |
| AI 权限 | 按能力类别禁用 | 已对齐（ai-governance，2026-10-22）：28 权限域开关持久化（`storage/AIPermissionStore.ets`）；设置页权限页按域分组启停 + 工具名 + 恢复全部（`pages/settings/AIPermissionsPage.ets`）；`AgentService.runAgent` 按禁用清单过滤工具下发，`executeToolCall` 门禁兜底点名调用（可读拒绝 + 审计）；build + 模拟器 UI 验证 PASS（关闭/重开、恢复全部、重启后仍为 27/28） | ✅ |
| 智能监控 / Workflow | 8 类预设，4 类可执行 | `WorkflowEngine` 仅 3 个预设、无调用方 | ⛔ |
| 后台监控 | WorkManager + Headless JS | 无等价调度链路 | ⛔ |
| Agent UI 简报 | briefing/task_plan/weather 三类块 | 首页有 task plan 风格建议；完整块未确认 | 🟡 |
| 缓存新鲜度 | 独立页面，6h/48h 分级 | 无对应页面 | ⛔ |

### 3.5 平台 / 发布

| 功能 | RN 基线 | Harmony 现状 | 状态 |
|---|---|---|---|
| 安全存储 | react-native-keychain | Asset Store Kit | ✅ |
| 本地通知 | Android 通知渠道 + 权限 | `NotificationService` 存在但无业务调用方 | ⛔ |
| 后台任务 | WorkManager + Headless JS | 未实现；Phase 0 决策：本轮仅通知+手动检查，后台周期调度后置 | ➖ |
| 支付宝外跳 | 财务/电费/体育 | 基础设施构建/自检已验证（T02；真机 PaymentTest 25/25 + 诊断入口 openLink→回读 elapsedMs=5770，模拟器覆盖未安装路径）；充值 UI 待 T11–T13 | 🟡 |
| 文件打开/预览 | Linking + WebView | 基础 WebView 容器 | 🟡 |
| 推送 / Widget / 深链 | 原项目未实现 | 未实现 | ➖ |
| RN TurboModule 运行时 | RN 原生桥 | 仅桩与模块计数，初始化仍是 TODO | ⛔ |

---

## 4. 未同步清单（按优先级）

### Phase 0 决策（2026-10-19）

| 决策 | 结论 | 对范围的影响 |
|---|---|---|
| 功能同步口径 | **RN 用户可见对齐**（RN UI + AI 工具用户可触达流程） | RN 服务层未暴露能力默认 ➖；体育写操作为本轮有意扩展 |
| 电费/校园卡充值 | **两者都纳入** | Phase 3；支付宝外跳 + 回读验证 |
| 体育预约/支付/退订 | **全部纳入** | Phase 3；RN 服务层已有，超出 RN UI 的有意扩展 |
| 选课/退课 | **完整 AI 强确认** | Phase 3；前置 CourseRegService + 审计/权限 |
| 课程评估 | **本轮不做** | 标 ➖；RN 也未完整接入 |
| 后台监控/通知 | **通知 + 手动检查；后台周期调度后置** | Phase 2；后台调度标 ➖ |
| 里程碑 | `harmony-v0.2.0` | Phase 4 |
| 发布目标 | 侧载 / debug 签名（默认） | 如需应用市场上架另行决策 |

> 详细任务拆解与交接提示词见 `docs/RN-FEATURE-SYNC-PLAN.md`。

### P1：用户感知最强 / 主流程缺口

1. ~~**学习详情深链**~~：已完成（learning-detail，2026-10-28）：课程聚合/通知正文/资料预览下载/手动 DDL 持久化；演示链路与真实会话走查（课程/通知/PDF 预览/下载/DDL）通过。
2. ~~**邮件附件下载**~~：已完成（mail-attachments/T08，2026-12-14）：`MailService.downloadAttachment` 按 raw RFC822 MIME part 取原始字节（base64/QP、30 MiB 上限、HTML/错误拒绝、会话失效清缓存重试 1 次），`MailAttachmentStore` 私有 `mail_attachments/` 原子落盘/清洗路径，`LocalFilePreview` 与学习资料共用打开/另存为；`MailDetailView` 附件行「下载/下载中/打开/重试」+ i18n 错误；模拟器实测 PDF 375259B PreviewKit 打开成功、重启保持、演示零请求。
3. **个人日程 UI**：日程页新增/编辑/删除，展示 AI 写入的个人事件。
4. ~~**成绩研究生切换**~~：已完成（campus-small-parity/T07，2026-12-14）：`fetchGrades(graduate)` + 分学段 yyfwid/URL/列位 + `GradesPage` 本科/研究生切换（演示双学段 mock）；arkts_check + build 通过，Mate 80 Pro Max 模拟器实测通过（本科真实加载、研究生失败态/重试、切回恢复、演示双学段）。
5. ~~**天气详情页**~~：已完成（campus-small-parity/T07，2026-12-14）：`WeatherDetailPage` + `WeatherService.fetchWeatherDetail` + 首页副标题入口；arkts_check + build 通过，Mate 80 Pro Max 模拟器实测通过（真实/演示模式、刷新与返回）。
6. ~~**健康打卡/报修入口**~~：已完成（campus-small-parity/T07，2026-12-14）：宿舍页入口卡片 + 健康子系统 id-roam + 三域 Cookie WebView；arkts_check + build 通过，Mate 80 Pro Max 模拟器实测通过（真实页打开、演示拦截、返回）。

### P2：平台与 AI 治理

1. **本地通知 + 手动检查**：Phase 0 决策本轮交付通知与设置页手动检查；后台周期调度后置并标 ➖。
2. ~~**AI 权限 UI**~~：已完成（ai-governance，2026-10-22）：`AIPermissionsPage` + `AIPermissionStore` + AgentService 过滤/门禁。
3. ~~**AI 操作记录页**~~：已完成（ai-governance，2026-10-22）：`ActionAuditStore` 持久化脱敏 + `AIAuditPanel` 回看/展开/清空。
4. **AI 记忆管理页**：查看/清除 `AIMemoryStore`。
5. **智能监控 UI**：Workflow 预设、启停、立即检查、免打扰。
6. **缓存新鲜度页**：学习快照/课表缓存分级展示。

### P3：高风险写操作（Phase 0 已决策：支付/体育/选课纳入，课程评估不做）

1. **电费充值、校园卡充值**：两者都纳入；涉及支付宝外跳与支付后回读。
2. **体育预约/支付/退订**：全部纳入；RN 服务层已有，属超出 RN UI 的有意扩展。
3. **选课/退课**：完整 AI 强确认；前置 CourseRegService + 审计/权限。
4. **课程评估**：本轮不做；标 ➖，RN 也未完整接入。

### 双方均未完成

- 培养方案、课程评估、邮件附件发送、邮件门户 WebView。

---

## 5. 维护流程

> 维护规则同时写入 `harmony/AGENTS.md` 的“RN 功能同步进度”小节；本文件是执行记录。

1. **RN 侧冻结**：`src/`、`android/` 默认不改；确需改动时先按 `docs/UPSTREAM-SYNC.md` 的 `[shared]` 流程处理。
2. **上游新增功能**：先在 `docs/UPSTREAM-SYNC.md` 登记，再在本文件新增/更新对应行，最后在 `harmony/specs/INDEX.md` 建 spec。
3. **Harmony 功能完成**：以源码行为为准更新本文件；不要只凭 `tasks.md` 复选框把状态改成 ✅。
4. **每次更新**：修改顶部“最后更新”，并在第 8 节追加一行变更记录。
5. **证据要求**：每行状态应能指向页面/服务/Manager 路径；无法指向源码的能力按“未迁移/未确认”处理。

---

## 6. 证据索引

| 主题 | 路径 |
|---|---|
| Harmony 导航/门控 | `harmony/entry/src/main/ets/pages/Index.ets` |
| 认证/会话 | `harmony/entry/src/main/ets/services/auth/`、`state/AuthManager.ets` |
| 校园数据总服务 | `harmony/entry/src/main/ets/services/campus/CampusDataService.ets` |
| 校园各子系统 | `harmony/entry/src/main/ets/services/campus/*.ets` |
| AI Agent | `harmony/entry/src/main/ets/services/ai/AgentService.ets`、`AgentTools.ets`、`AgentWriteTools.ets` |
| 设置页未支持项 | `harmony/entry/src/main/ets/pages/SettingsPage.ets` |
| SDD 任务进度 | `harmony/specs/INDEX.md` |
| 开发进展/限制 | `harmony/DEVELOPMENT.md` |
| 维护约定 | `harmony/AGENTS.md`（“RN 功能同步进度”小节） |
| 上游同步 | `docs/UPSTREAM-SYNC.md` |
| RN 基线 | `src/app/navigation/AppNavigator.tsx`、`src/services/ai/tools.ts`、`android/app/src/main/java/com/campusos/` |

---

## 7. 达成功能同步的实施顺序

> 目标：把本文件中的 ⛔/🟡 行清零；确实不做的能力（支付/选课等）由产品决策后标为 ➖，
> 并在本节记录理由。每个阶段完成后更新第 3 节矩阵与第 8 节变更记录。
> 工期为单人粗估，仅用于排期，不含需求评审与真机等待时间。

### Phase 0：范围决策与验收口径（已完成，2026-10-19）

- 已决策：支付/体育/选课纳入；课程评估不做；后台周期调度后置。
- 已确定功能同步口径：RN 用户可见对齐。
- 详细任务与交接提示词见 `docs/RN-FEATURE-SYNC-PLAN.md`。

### Phase 1：低风险只读/详情补齐（约 9–14 人日）

1. ~~学习详情深链：课程聚合、通知正文、资料下载/预览、手动 DDL 持久化。~~ 已完成（learning-detail，2026-10-28）；真实会话链路已走查。
2. 个人日程 UI：新增/编辑/删除，展示 AI 写入 Preferences 的个人事件。
3. ~~天气详情页、成绩研究生切换、健康打卡/报修入口~~：已完成（campus-small-parity/T07，2026-12-14），模拟器验证通过。
4. ~~邮件附件下载（复用 `MailService` 的 MIME 解析结果）~~：已完成（mail-attachments/T08，2026-12-14）；详见 P1 与 3.3 矩阵。
5. App 内文件预览/打开补全。

### Phase 2：AI 治理与平台能力（约 5–8 人日）

1. ~~AI 权限 UI（复用 `disabledPermissions`）~~：已完成（ai-governance）。
2. ~~AI 操作记录持久化 + 设置页入口~~：已完成（ai-governance）。
3. AI 记忆管理页。
4. `WorkflowEngine` 执行器 + 监控 UI（预设/启停/立即检查/免打扰）。
5. 本地通知接入；后台周期调度后置，标 ➖ 并记录系统限制。
6. 缓存新鲜度页。

### Phase 3：高风险写操作（Phase 0 已决策，约 16–26 人日）

1. 电费/校园卡充值：支付宝外跳 + 回执/验证 + 失败兜底。
2. 体育预约/支付/退订：全流程实现（含支付校验与退订确认）。
3. 选课/退课：先补 `CourseRegService`，再接入 AI 强确认链；不可逆操作必须有 verify。
4. 课程评估：本轮不做，标 ➖。

### Phase 4：验证与发布（约 3–5 人日）

1. 每个 feature 走 SDD：spec → plan → tasks → implementation → `spec-verify`。
2. 逐故事 UI 验证；对 `verify_ui` 不可靠的动态行为改用日志 + 人工确认。
3. 全量 `build` + `arkts` + `lint`；必要时 clean build。
4. 更新本文件状态与证据，打 `harmony-v0.2.0` tag（附注 tag）。

> 按 Phase 0 决策（支付 + 体育 + 选课全部纳入），总工期约 **34–55 人日**；
> 任务级估算见 `docs/RN-FEATURE-SYNC-PLAN.md`。

### 验收口径

- 本文件第 3 节 in-scope 项不再有 ⛔；🟡 要么升级为 ✅，要么有明确的产品决策/上游限制说明。
- 每个 ✅ 行都能指向页面/服务/Manager 路径，并通过至少一次构建 + 对应 UI 验证。
- `harmony/specs/INDEX.md` 的任务计数与 `tasks.md` 一致；本文件与 INDEX 不矛盾。

## 8. 变更记录

| 日期 | 变更 |
|---|---|
| 2026-10-19 | 初版：基于 `11af855` 与源码审计，记录 18 个 feature / 328 任务的同步状态与缺口 |
| 2026-10-19 | 补充“达成功能同步的实施顺序”与 AGENTS.md 维护约定 |
| 2026-10-19 | Phase 0 决策：支付/体育/选课纳入，课程评估不做，后台周期调度后置；任务拆解见 `docs/RN-FEATURE-SYNC-PLAN.md` |
| 2026-10-19 | T02：新增支付基础设施（payCode → 支付宝 Deep Link、scheme 探测/外跳、30 分钟内存回读事件、debug 自检入口）；“支付宝外跳”由 ⛔ 更新为 🟡，充值 UI 待 T11–T13 |
| 2026-10-19 | T02 验证：build+ui PASS（PaymentTest 25/25，US1–US4 通过；真机离线改用模拟器，覆盖未安装支付宝可读路径）；任务 351/351，状态保持 🟡（充值 UI 待 T11–T13） |
| 2026-10-19 | T02 真机自检：真机日志 `PaymentTest 25/25 passed, 0 failed`（含链接构建/提取、回读一次性、TTL、最新覆盖、payload 四字段、取消订阅）；日志标签为 `PaymentTest`，未污染生产 `Payment` 标签 |
| 2026-10-19 | T02 真机外跳/回读：真机诊断入口 `PAYMENT launch requested subsystem=diagnostics status=launched` → `PAYMENT return delivered subsystem=diagnostics elapsedMs=5770`；证明生产 openLink→返回事件链路可用；未用真实 payCode 发起支付，充值 UI 待 T11–T13 |
| 2026-10-19 | 评审后修正：自检隔离测试事件 ID、BUILD_READY 语义、RN 链接逐字符对齐；真机 openLink 待验证 |
| 2026-10-19 | T03：新增选课系统服务 `CourseRegService`（学期 / 已选课程 / 课余量搜索 / 选课 / 退课；会话激活 + `crRequest` 三标记归一 + 写操作 POST 仅一次、成功/拒绝/未确认三态判定）；"选课/退课"由 ⛔ 更新为 🟡：AI 工具待 T14，真实增删待开放时段（受控步骤：选课 → 回查已选 → 退课 → 再回查） |
| 2026-10-19 | T03 验证（build-only）：`devecocli build` 成功（exit 0）；Mate 80 Pro Max 模拟器安装启动 + Smoke PASS；设备日志 `CourseReg Self-Test 70/70 passed`；Phase4 仍为既有 20/21（Base64 empty 基线失败，与本特性无关） |
| 2026-10-22 | ai-governance：新增审计持久化（`ActionAuditStore`：200 条上限 + 串行写队列 + 敏感键/文本递归脱敏 + auditTick 信号）、权限开关仓库（`AIPermissionStore`，串行写队列 + 失败回滚）、设置页 AI 治理区（`AIAuditPanel` 回看/展开/二次确认清空 + `AIPermissionsPage` 28 权限域启停/工具名/恢复全部/失败回滚）、AgentService 工具清单按禁用过滤 + executeToolCall 权限门禁（可读拒绝 + 审计）+ 审计双写/日志治理；3.4 节「AI 操作记录」「AI 权限」由 🟡/⛔ 更新为 ✅；验证：`devecocli build` 成功 + Mate 80 Pro Max 模拟器 UI 验证 PASS（审计跨重启、清空取消/确认、权限关闭/重开、恢复全部、重启后 27/28 持久化、邮件审计结果邮箱已打码） |
| 2026-10-27 | learning-detail（T05）：课程详情聚合作业/通知/资料并按课程补拉、通知正文（内联优先 + 空正文补拉）、资料带会话 WebView 预览 + 私有目录下载/再次打开、`ManualDeadlineStore` 手动 DDL 持久化与学习页/首页/AI 同源；3.2 节「课程详情聚合/通知/资料/App 内 WebView」更新为 🟡（实现完成，真实登录链路待验证），「手动 DDL」更新为 ✅；验证：`devecocli build` 0 error + Mate 80 Pro Max 模拟器演示模式 US1–US5 UI PASS（含 DDL 重启保留），真实网络链路因无凭证未验证 |
| 2026-10-28 | learning-detail 二次评审修复（T036–T052）：WebViewer Cookie 改为 `onControllerAttached` 后注入并 `loadUrl`、主框架 HTTP 错误进失败态；学习列表严格拉取区分失败/空数据，标签增加独立失败提示与重试；课程详情 `@Prop` + 父数据晚到清失败标记；下载增加状态码校验、in-flight 去重、唯一临时文件与备份替换、Want 读权限；DDL store 串行写队列 + 日期/时间校验 + 跨页实时一致（AppStorage tick + 建议内容指纹 key）；3.2 节「课程详情聚合」「App 内 WebView」更新为 ✅，「资料」「通知」保持 🟡（系统打开未验证/纯文本）；验证：`arkts_check` 0 error、`devecocli build` 成功、真实会话走查课程 6 作业/2 通知/15 资料、通知正文、PDF 预览（非登录页）、下载 1,059,123B、DDL 新增/删除/重启/首页即时一致 |
| 2026-11-05 | learning-detail 下载文件修复（T053–T056）：`CampusFile` 增 `fileType`（wjlx）；下载响应携带 headers，扩展名按 fileType→Content-Disposition→标题→Content-Type→URL 解析；旧 `.bin` 兼容扫描与清理；已下载态新增「另存为」（DocumentViewPicker + copyFile）与「删除已下载」（二次确认，含沙箱清理）；HTML 登录页嗅探改为仅服务端声明 html 才豁免；3.2 节「资料列表/详情」更新为 ✅；验证：`arkts_check` 0 error、`devecocli build` 成功、Mate 80 真机下载 13,946,942B PPTX 文件名为 `.pptx`、WPS/PreviewKit 正常渲染 3 张幻灯片、系统保存页文件名带 `.pptx` 并可写入选定目录、删除后沙箱为空 |
| 2026-11-06 | schedule-personal-events：个人日程升级为 Preferences 持久化单一数据模型（`PersonalEventStore`，键 `@campusos/personal_events`，`PersonalEvent` 域模型 + tick 广播）；`ScheduleManager` 重写为门面（UI/AI 唯一入口），`StateManager` 移除内存态，AI 写工具改委托门面并删除 `AgentPersonalEvent` 旧模型；日程页个人日程与教务课程合并周网格（警示色 + 备忘徽标）+ 选中日合并列表 + 新增/编辑表单（日期时间弹窗录入）+ 详情（编辑/删除，删除二次确认）+ 日头选中切换；首页「今日课程」合并当天个人日程（按开始时间升序、备忘徽标、metricClasses 仍只统计课程）；Phase4 自检补 `ScheduleDates` 6 断言；3.2 节「个人日程」由 ⛔ 更新为 ✅；验证：`arkts_check` 0 error、`devecocli build` 成功（T001–T032，UI 验证归 spec-verify 会话） |
| 2026-11-08 | auth-2fa-trust-recovery：2FA/信任设备/校园数据静默失败修复——①信任登记门控：仅勾选「信任此设备」才发起 `SAVE_FINGER`（`trust_device_skipped_untrusted`），凭证落盘条件 = 勾选信任且登记成功（`classifyTrustDeviceResponse` 四分类，失败/名额满不中断认证、只带 `trust_device_quota_full`/`trust_device_failed` 警告且跳过落盘）；②roam/learn/card 内二轮 2FA：`SecondaryTwoFactorError` + `pendingStage` 续链，登录页复用同一 2FA 视图最多续 1 轮（`secondaryRoundUsed` 不变式，超限 `two_factor_reappeared` 警告返回 SUCCESS）；③验证动作区分 TOTP（`VERITY_TOTP_CODE`）与普通验证码（`VERITY_CODE`，`resolveTwoFactorAction`），响应解析改 `parseTwoFactorVerifyResponse`；④2FA 判定收紧为只认中文「二次认证」标记（`AuthGuards.isTwoFactorRequiredPage`，移除 URL 路径条件）；新增纯函数模块 `services/auth/AuthGuards.ets` + Phase4 自检 `runAuthGuardTests()`；3.1 节「统一认证/2FA」「信任设备」行描述更新（维持 ✅，修复的是实现缺陷而非功能边界） |
| 2026-11-08 | auth-2fa-trust-recovery 评审返修（T046–T054）：①警告跨阶段累积不丢（`loginWarnings` 全流程累积 + `addWarning` 去重 + `withLoginState` 统一带出，二轮 2FA/续链新建结果不再丢主阶段警告）；②稳定错误码取代硬编码文案（`LoginResult.errorCode`：`secondary_no_credentials`/`secondary_redirect_missing`/`two_factor_redirect_missing`/`two_factor_rejected`，`LoginPage.errorText()` 按码映射 i18n、未知/空码回退 `login.verifyFailed`，服务层不新增硬编码中文用户文案）；③续链语义重写（`resumeRoamStage`/`resumeLearnStage`：仅验证码本身失败返回可重试 ERROR；被服务端接受后缺重定向/完成失败 → SUCCESS + 子系统不可用警告，不诱导重试已消费的验证码）；④2FA 验证失败停留 2FA 视图（`AuthManager.require2FAFailed()` 保持 TWO_FACTOR 状态，`SessionManager.verify2FACode` ERROR 分支不再 `loginFailed` 打成全局 ERROR）；⑤日志脱敏（主登录/2FA callback 只输出长度、`LEARN_BODY` 移除、SM2 加密结果只输出长度）；⑥未知非空警告码兜底 `login.warnGeneric`（不静默丢弃）；功能边界不变（维持 ✅）；验证：`arkts_check` 0 error（返修后 build/复验归 spec-verify 会话） |
| 2026-11-08 | auth-2fa-trust-recovery 二次评审返修（T055–T059）：①自动登录成功警告不丢弃（Index `tryAutoLogin()` SUCCESS 且有警告时按码映射 i18n Toast ≥3000ms；警告码表抽到 `pages/AuthState.ets` `authWarningText`/`authWarningToastText` 供 LoginPage/Index 共用；自动登录 2FA 入口 `hintCode` 经 `AuthManager.require2FA([], hintCode)` 存入全局认证状态）；②2FA 失败错误码持久化（`domain/AuthTypes.ets` `AuthState.errorCode` + `AuthManager.getLastErrorCode()`，重挂载按码映射 i18n、不展示服务端原始 message；`startLogin`/`require2FA`/`loginSuccess` 清 stale error/errorCode）；③主 2FA 重试不重复 saveFinger（`cachedTrustOutcome`/`credentialsPersisted` 复用缓存与防重写，同一登录流程至多一次登记/落盘）；④2FA 视图增加「返回登录」出口（`login.backToLogin`，清本地验证码与登录态、不清已保存凭证）；⑤剩余日志脱敏（`AJAX` 脚本片段与 `CSRF=` 上下文移除、`LEARN_FP`/`CAB_AUTH_ADDRESS` 只输出长度、`resumeRoamStage` 缺重定向补 `WARN_LEARN_UNAVAILABLE`）；功能边界不变（维持 ✅）；验证：`arkts_check` 0 error（build/复验归 spec-verify 会话） |
| 2026-11-08 | auth-2fa-trust-recovery 三次评审收尾（T060）：①`LoginPage.aboutToAppear` 2FA 重挂载恢复开关由「`getLastError()` 非空」改为「`getLastErrorCode()`/`getLastError()` 任一非空」——`two_factor_redirect_missing`/`secondary_no_credentials` 等 errorCode 已设置但 message 为空的失败不再静默无提示（有码按码映射、无码回退 `login.verifyFailed`，不展示原始 message）；②`AuthManager` 状态机不变量收敛（`loginFailed` 清 `errorCode`；`startLogin`/`loginSuccess` 顺带清 `twoFactorHintCode`/`twoFactorApproaches`）；③主登录 2FA 分支删除硬编码 `twoFactorHint='请选择验证方式'`（回退 i18n `login.twoFactorRequired`）；④新增 `SessionManager.reset2FAState()`（「返回登录」时复位认证服务 2FA 瞬态/警告/trace，不动 Cookie/凭证；不入 `login()`/`verify2FACode()` 成功路径）+ 删除 `LoginPage.warningText()` 死代码；功能边界不变（维持 ✅）；验证：`arkts_check` 0 error（build/复验归 spec-verify 会话） |
| 2026-12-14 | campus-small-parity（T07）：①天气详情——新增 `pages/WeatherDetailPage.ets`（当前/12 项逐小时/3 天逐日/2×2 出行指标/刷新/失败重试/演示零请求），`WeatherService` 新增 `fetchWeatherDetail`（Open-Meteo 完整字段 + 30 分钟缓存 + 派生口径）与条件/建议 i18n 键映射/演示数据，首页天气副标题追加「详情」并可点击（`ScreenHeader.onSubtitleClick`），首页全屏切换详情子视图 + `BackOwner.HOME` 返回分发，首页演示模式天气改内置示例零请求；②研究生成绩——`CampusDataService.fetchGrades(graduate = false)` 分学段漫游 yyfwid（本科 `B7EF0ADF…` / 研究生 `E3523280…`）、URL（bks 带 `flag=di1` / yjs 无 flag）与列位（研究生 3/5/9/11/13、守卫 ≥14），分学段漫游标志并在 `resetSessionState()` 复位，GPA 口径不变；`GradesPage` 增设本科生/研究生分段切换（请求序号防竞态、错误重试沿用当前学段、演示双学段本地 mock 含 P/F 课程）；③健康打卡/报修——`WebvpnConstants` 新增 `DORM_HEALTH_URL`（`/https/<宿舍 token>/weixin/weixin_user_authenticate.aspx`）与 `DORM_HEALTH_YYFWID`（`0a993…/0`），`CampusDataService.ensureDormHealthWebSession`（id-roam）及复位，`WebViewerPage` 新增 `includeWebvpnCookies` 可选开关（learn/id/webvpn 三域 Cookie 先于首请求同步，默认不影响资料预览），`DormitoryPage` 新增入口卡片（演示模式 toast 零请求）、会话激活失败弹取消/继续进入、返回键先关 WebView；验证：`devecocli check arkts` 0 error、`devecocli build` 成功、`devecocli check lint` 0 Error（T001–T020 完成，Phase 7 构建/部署验证待独立验证会话）；reviewer 首轮阻断（GradesPage/WeatherDetailPage ForEach 键复用）及警告/建议（DormitoryPage 异步卸载防护、GradesPage 失败清空旧学段数据、FR-007 首页历史副标题口径、研究生 mock 学期排序、详情日志改用 Log、WebViewerPage.title @Prop）均已修复，复核 PASS |
| 2026-12-14 | campus-small-parity（T07）模拟器实测修复（Mate 80 Pro Max）：①天气页脚双百分号——`WeatherDetailPage.footerText()` 改传纯数值（词典模板自带 `%`），缺失时用新增 `weather.footerNoData`（不再出现 `--%`）；核查 `rainMax`/`rainShortTerm` 均传纯数值无同类问题；②演示模式陈旧状态——`SettingsManager.setDemoMode` 广播 AppStorage `demoModeTick`（启动初始化为 0），`DormitoryPage`/`GradesPage`/`WeatherDetailPage` 将 `isReal` 改 `@State` 并 `@StorageLink('demoModeTick') @Watch` 即时切换 mock/真实（进入演示零请求、作废在途请求、关闭健康 WebView、`HEALTH_DEMO_BLOCKED` 仅 toast 不 roam；退出演示按当前学段/真实模式重载）；住宿房间信息行改 `DormitoryInfoRow`（@Component+@Prop）、天气指标卡改 `WeatherMetricCard`（@Component+@Prop），修复 @Builder 按值传参在切换/刷新时不更新；天气逐小时/逐日 ForEach key 加入 locale；③真实成绩恢复——`CampusDataService.forceSessionRefreshOnce()` 结束后统一失效全部子系统 ensured 标志（`invalidateSubsystemRoamFlags`：registrar/grades/gradesYjs/classroom/petest/ele/dormHealth），修复后台完整重登后旧 `gradesRoamEnsured=true` 导致切回本科直连 timeout.jsp；④`DetailHeader` 左右侧栏由 40 放宽为等宽 72（左侧返回保持原位）+ 标题省略号，标题保持居中，「刷新/Refresh」单行显示；验证：`devecocli check arkts` 0 error、`devecocli build` 成功、模拟器复测通过（天气页脚单 `%`；真实→演示切换后宿舍显示 mock 42.50/王小明/紫荆公寓6号楼/302B 且点击健康入口日志 `HEALTH_DEMO_BLOCKED`、无 LearnAct 请求；成绩本科→研究生无权限触发重登后切回本科日志 `REG_ROAM success` + `GRADES graduate=0` 恢复 67 门 GPA 3.27）；补充：健康会话在途守卫 `disposed || !isReal`（切演示后绝不打开 WebView/弹窗）、宿舍缴费记录请求前再次校验 `requestSeq`、`resetSessionState()` 复用 `invalidateSubsystemRoamFlags()`；reviewer 复核 PASS |
| 2026-12-14 | campus-small-parity（T07）模拟器验收闭环：T021/T022 完成（`devecocli build` 成功、`check arkts` 0 error、`check lint` 0 Error，Mate 80 Pro Max 安装启动 Smoke PASS）；模拟器实测——天气详情真实模式四区块完整 + 手动刷新 + 页脚单 `%`、演示零请求、真实↔演示切换即时生效，成绩本科真实 67 门 / GPA 3.27、研究生无权限可读失败态/重试、切回本科重新漫游恢复、演示双学段 mock GPA 3.63 / 3.71，宿舍健康真实模式 `DORM_HEALTH_SESSION ok` + 官方 WebView 页面加载、系统返回关闭、演示切换后 `HEALTH_DEMO_BLOCKED` 仅 toast 零请求；T07 三行状态由 🟡 升级 ✅，任务 582/582；真实研究生账号取数与宿舍健康会话激活失败弹窗的上游故障分支留待有权限/受控环境复验 |

| 2026-12-14 | mail-attachments（T08）：①`MailService` 的 `collectAttachments` 递归增加 MIME 路径（根 1、子 `.${i+1}`），回填 `MailAttachment.part/id/mimeType`；新增 `downloadAttachment(messageId, part): Uint8Array`：校验 part 白名单、重取 raw RFC822（Coremail 会话错误/HTML/非 2xx 清缓存重试 1 次）、按同一路径定位部件、base64（`util.Base64Helper.decodeSync`，仅去空白并拒绝非法字符）/quoted-printable 原始字节解码、7/8bit 文本转 UTF-8、30 MiB 上限、空/登录 HTML/错误 JSON/解码失败返回稳定错误码；②新增纯函数 `MailAttachmentGuard`（part/文件名清洗/扩展名/错误码到 i18n key/私有目录路径拼接，messageId hash+token 与 part token）并接入 `Phase4SelfTest`（7 条断言）；③新增 `MailAttachmentStore`（`filesDir/mail_attachments` 确定性路径/目录前缀校验/唯一 tmp+短写校验+备份替换+in-flight 去重/已下载探测/打开/另存为）与 `utils/LocalFilePreview`（从 `LearningFileStore` 抽离 open/exportTo/guessMimeType，`LearningFileStore` 委托、`FileDetailPage` 行为不变）；④`MailDetailView` 新增 `MailAttachmentRow`（独立 @State：下载/下载中/打开/重试+错误码在 build 时本地化，不改 detail 避免 WebView 重载），ForEach key 用 detail.id+part+name+index；`MailPage` 传 demoMode，演示点击仅 toast 零请求；⑤新增 17 个中英 `mail.attachment.*` 词条；验证：arkts_check 0 error（102 warnings）、check lint 0 Error/47 warnings/1 suggestion、build 成功、Phase4 38/39（仅既有 Base64 empty 失败）；Mate 80 Pro Max 真实邮件（7 附件）实测 PDF 375259B 下载并 PreviewKit 打开成功（375.26 KB）、landing slip PNG 285621B、image001 7528B（part=1.1.2）、image002 46148B（part=1.1.3）、重启后仍显示打开、演示模式点击无请求且界面保持下载；reviewer 复核 PASS。已知边界：附件发送不迁移（➖）、inline 图片不内嵌、>30 MiB 拒绝、学习资料 FileDetailPage 仅静态/类型回归（当时 learn 会话加载失败；该上游回调故障已于 2026-12-15 修复，见下一行记录；未上机重跑打开/另存/删除） |
| 2026-12-15 | learn 会话加载失败修复（上游回调路径变更，非 T07/T08 回归）：现象为学习页「加载失败，请重试」、`LearnAct UI_FETCH_COURSES count=0 trace=no_csrf`；冷启动自动登录日志显示 `LEARN_POST has_success=true`、`LEARN_TICKET len=36` 后 `LEARN_ROAM code=403 len=2628`（learn 错误页），两次尝试后 `LEARN_ACTIVATE final_fail`，csrf 始终为空。根因：ID 登录成功页下发的 learn 回调已从 `/b/j_spring_security_thauth_roaming_entry` 改为 `/f/j_spring_security_thauth_roaming_entry`，旧实现丢弃 callback URL、硬编码 `/b/...` 拼接 ticket → 403；真机安装的本次修改前版本（versionCode 20101 / versionName 2.1.1，安装于更早）也受上游同一变更影响；修复版已通过 devecocli 部署真机（App installed / Smoke PASS），真机冷启动自动登录实测 LEARN_ROAM code=200 len=115688 → LEARN_CSRF ok len=36 → FETCH_COURSES code=200 len=4458 → UI_FETCH_COURSES count=5 trace=ok:5，学习页显示 5 门课程 / 2 项作业 / 10 通知 / 71 文件（首次部署时屏幕锁定启动失败，解锁后重试成功）。修复：新增纯函数 `AuthGuards.resolveLearnRoamCallback(loginHtml)`（识别首锚点 `/i`、解码 `&amp;`、只接受 `https://learn.tsinghua.edu.cn/` 且含非空 `ticket` 的回调）并加入 Phase4 自测；`TsinghuaAuthService.finishLearnActivation` 改为直接跟随 ID 成功页下发的 learn callback（正常登录与二轮 2FA 续链共用；不再拼 `LEARN_AUTH_ROAM`），日志仍只记 ticket 长度/状态/长度。验证：`check arkts` 0 error（102 warnings）、`build` 成功；冷启动自动登录 `LEARN_ROAM code=200 len=115688` → `LEARN_CSRF ok len=36` → `FETCH_COURSES code=200 len=4458`；学习页恢复显示 5 门课程 / 2 项作业 / 10 通知 / 71 文件，课程详情正常打开；启动自测 39/40（新增 AuthGuards learn callback 断言，唯一失败仍为既有 Base64 empty string）。RN 侧同类硬编码未改（RN 冻结）。 |
