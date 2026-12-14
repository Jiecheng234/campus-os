# SDD 规范产物索引

> **约定**：每个 feature 的 `feature.json / spec.md / plan.md / tasks.md` 统一放在
> `harmony/specs/<feature>/`，**不要**写回 `entry/src/main/ets/` 源码树。
> 新增 feature 后请在下面的总览表补一行。
>
> **迁移记录**：2026-10-17 由 `entry/src/main/ets/**` 下迁出
> （17 个目录 / 68 个文件，用 `git mv` 保留历史）；2026-10-19 新增
> `schedule-interaction`（新建，无迁移前目录）、
> `course-registration-service`（新建，无迁移前目录）、
> `learning-detail`（新建，无迁移前目录，2026-10-27）、
> `schedule-personal-events`（新建，无迁移前目录，2026-11-06）、
> `auth-2fa-trust-recovery`（新建，无迁移前目录，2026-11-08）、
> `campus-small-parity`（新建，无迁移前目录，2026-12-14）、
> `mail-attachments`（新建，无迁移前目录，2026-12-14）。

## 进度总览

> **统计口径（2026-10-19 按源码与 tasks.md 重算）**：任务完成度按各 `tasks.md` 中实际任务行
> `- [X]` / `- [ ]` 计数，不含 Notes/Summary 中的示例文本。`✅ 完成` 仅表示该 feature
> 规格内任务闭环，**不代表与原 RN v2.1.1 功能完全等价**；实际能力边界见下方“已知边界”。

| # | feature | specs 目录 | 任务完成度 | 状态 | 实现边界 / 备注 |
|---|---|---|---|---|---|
| 1 | ai-agent | `specs/ai-agent/` | 21/21 | ✅ 完成 | 35 只读 + 10 可逆写；培养方案/已选课程/校园卡充值/选课退课未注册 |
| 2 | ai-chat | `specs/ai-chat/` | 17/17 | ✅ 完成 | OpenAI 兼容流式；多 provider/多会话 |
| 3 | campus-laundry | `specs/campus-laundry/` | 13/13 | ✅ 完成 | 只读：楼宇/楼层/机台状态 |
| 4 | campus-mail | `specs/campus-mail/` | 29/29 | ✅ 完成 | Coremail HTTP；附件仅元信息，无下载/草稿 |
| 5 | campus-network | `specs/campus-network/` | 23/23 | ✅ 完成 | 余额/账号/设备/验证码登录/注销；无充值/套餐变更 |
| 6 | campus-session-nav | `specs/campus-session-nav/` | 16/16 | ✅ 完成 | 会话自愈 + 冷启动跨页导航 |
| 7 | i18n-batch2 | `specs/i18n-batch2/` | 25/25 | ✅ 完成 | 校园/学习子页 + 顶层页 |
| 8 | i18n-migration | `specs/i18n-migration/` | 18/18 | ✅ 完成 | 清单按源码回填；T011 状态键按页面实际实现，T012 由 batch2 接管 |
| 9 | library-room | `specs/library-room/` | 19/19 | ✅ 完成 | 只读；预约/取消见 library-room-booking |
| 10 | library-room-booking | `specs/library-room-booking/` | 12/12 | ✅ 完成 | 预约/取消/成员搜索 |
| 11 | library-seat | `specs/library-seat/` | 24/24 | ✅ 完成 | 查询/预约/取消/首页直达；T014–T016 并入 T013 |
| 12 | schedule-interaction | `specs/schedule-interaction/` | 26/26 | ✅ 完成 | 课程详情/时间线/16 色 |
| 13 | schedule-visual | `specs/schedule-visual/` | 12/12 | ✅ 完成 | 块状课表/跨节/配色 |
| 14 | secure-credential-store | `specs/secure-credential-store/` | 10/10 | ✅ 完成 | Asset Store Kit + 懒迁移 |
| 15 | session-reset-unification | `specs/session-reset-unification/` | 13/13 | ✅ 完成 | 校园服务瞬态态统一复位 |
| 16 | settings-integration | `specs/settings-integration/` | 16/16 | ✅ 完成 | 偏好/语言/退出/清理/版本；AI 记忆/审计/监控入口仍为禁用态 |
| 17 | sports-booking | `specs/sports-booking/` | 17/17 | ✅ 完成 | 只读；下单/支付/退订未开放（RN 服务层有写能力） |
| 18 | trust-device | `specs/trust-device/` | 17/17 | ✅ 完成 | US5 UI 验证受限；US3 服务端 2FA 场景未构造 |
| 19 | payment-alipay | `specs/payment-alipay/` | 23/23 | 🟡 基础设施已验证（真机 PaymentTest 25/25 + 诊断入口 openLink→回读 elapsedMs=5770）；充值 UI 待 T11–T13 | 共用支付宝链接构建/外跳/回读基础设施；PaymentTest 25/25 |
| 20 | course-registration-service | `specs/course-registration-service/` | 29/29 | 🟡 构建+部署验证通过（build-only）；选课/退课真实增删待开放时段 | 选课系统服务：学期/已选/课余量搜索/选课/退课；写操作 POST 仅一次 + 三态判定；AI 工具注册归 course-registration-agent（T14），真实增删待开放时段受控验证 |
| 21 | ai-governance | `specs/ai-governance/` | 29/29 | ✅ 完成 | build + 模拟器 UI 验证通过（审计持久化/脱敏/清空；28 权限域启停/恢复全部/重启持久化；权限门禁可读拒绝）；审计结果中的姓名类字段未脱敏，列为已知边界 |
| 22 | learning-detail | `specs/learning-detail/` | 56/56 | ✅ 完成（含 T036–T056 评审修复与真机下载/导出走查） | 课程三分组聚合 + 严格拉取/失败重试；通知正文；资料带会话 WebView 预览 + 私有目录下载；下载扩展名按服务端类型修正，已下载可打开/另存为/删除；`ManualDeadlineStore` 学习页/首页/AI 同源 |
| 23 | schedule-personal-events | `specs/schedule-personal-events/` | 35/35 | ✅ 完成（build + 模拟器 UI 验证）：PersonalEventStore 持久化 + ScheduleManager 门面 + 日程页增删改查/详情/删除确认 + 选中日合并列表 + 首页合并展示 + AI 工具委托；四个用户故事 UI 验证通过（US1 首轮失败后修复表单默认时间与选择器即时刷新，复验全通过）；跨进程重启条目保留 | 个人日程 Preferences 持久化（`@campusos/personal_events`）单一数据模型；UI/AI 均经 `ScheduleManager` 门面；演示/真实模式均生效 |
| 24 | auth-2fa-trust-recovery | `specs/auth-2fa-trust-recovery/` | 60/60 | ✅ 完成（T001–T045 首轮实现+验证；T046–T054 评审返修；T055–T059 二次评审小修；T060 三次评审收尾小修：2FA 重挂载错误码恢复开关、AuthManager 状态机不变量、`reset2FAState`、删除硬编码 2FA 提示与死代码；T046–T060 后已重新 build + deploy，Smoke PASS；真实 2FA/名额场景仍需上机走查） | 2FA 信任登记门控（仅勾选信任才 `SAVE_FINGER`；经 2FA 路径落盘=勾选+登记成功，无 2FA 主登录=勾选即落盘）；登记失败/名额满不中断认证、只带警告不落盘；roam/learn 内二轮 2FA 最多续 1 轮（T048 续链语义：验证码本身失败可重试、被接受后的失败不诱导重试）；警告全流程累积不丢（T046）+ 稳定错误码映射 i18n（T047/T053/T060 重挂载按码恢复）+ 2FA 验证失败停留 2FA 视图（T051）+ 日志脱敏（T052）；TOTP 动作区分；2FA 判定收紧为中文「二次认证」标记（`AuthGuards`）；`runAuthGuardTests()` 启动自检 |
| 25 | campus-small-parity | `specs/campus-small-parity/` | 22/22 | ✅ 完成（T001–T022；arkts_check 0 error + build 成功 + reviewer PASS；Mate 80 Pro Max 模拟器实测：天气详情真实/演示与页脚/刷新、成绩本科真实加载+研究生无权限失败态+切回本科恢复+演示双学段、宿舍健康真实官方 WebView 与演示切换拦截；详见 `docs/RN-FEATURE-SYNC.md`） | T07：天气详情页（当前/12 项逐小时/3 天逐日/2×2 出行指标，独立缓存 + 演示零请求）+ 首页副标题「详情」入口；`fetchGrades(graduate)` 本科/研究生分段切换（分学段 yyfwid/URL/列位，GPA 口径不变，演示双学段 mock）；宿舍健康打卡/报修 WebView 入口（id-roam + learn/id/webvpn 三域 Cookie、失败取消/继续进入、演示零请求） |
| 26 | mail-attachments | `specs/mail-attachments/` | 21/21 | ✅ 完成（T001–T021；arkts_check 0 error + build 成功 + reviewer PASS；Mate 80 Pro Max 模拟器实测：真实 7 附件邮件 PDF 375259B 下载并经 PreviewKit 打开（375.26 KB）、PNG 下载、重启保持已下载、演示模式点击零请求；学习资料 FileDetailPage 专项上机待补（learn 回调已于 2026-12-15 修复，课程页已恢复）） | T08：`MailService.downloadAttachment` raw RFC822 MIME part 解析与 base64/QP 原始字节解码（30 MiB 上限、稳定错误码）；`MailAttachmentGuard` 安全清洗/part 白名单/路径拼接；`MailAttachmentStore` 私有 `mail_attachments/` 原子落盘/去重/探测；`LocalFilePreview` 与学习资料共享打开/另存为；`MailDetailView` 附件行「下载/下载中/打开/重试」+ i18n + 演示拦截 |
| — | **合计** | 26 个 feature | **603 / 603** | **100%** | 任务闭环；功能边界见下节 |

> 旧口径（`376/385`、各 feature 的 `30/30` 等）与当前 `tasks.md` 不一致，已废弃。
> `schedule-interaction` 已于 2026-10-19 提交（`11af855`），其任务计数已纳入本表。

## 已知边界（与 RN v2.1.1 基线对照）

> 以下为“任务已完成、但功能未完全对齐”的实际边界；不等同于任务未完成。

### 1. 鸿蒙侧未迁移、RN 用户可见

- **支付/充值**：充值 UI 未迁移；支付外跳基础设施已就绪（T02）。查询与流水已接。
- **选课/退课**：服务层已完成（`CourseRegService`，T03：学期/已选/课余量搜索/选课/退课）；AI 工具未注册（RN 通过 AI 工具触达，鸿蒙待 T14 `course-registration-agent`）；真实增删待选课开放时段按受控步骤验证。
- **邮件附件**：仅展示附件元信息，无下载/预览（RN Android 原生 IMAP 支持下载）。
- **后台监控/通知**：无 WorkManager/Headless 等价链路；`WorkflowEngine` 仅预设、`NotificationService` 无调用方。
- **AI 治理 UI**：AI 权限页、AI 操作记录（审计）页已交付（ai-governance，2026-10-22）；智能监控页、AI 记忆管理入口未交付。
- **AI 治理存储异常**：审计/权限仓库读取失败时不覆盖历史（审计只读不写、可重试）；权限仓库按 fail-open 处理（工具仍可用，页面提示不可用），需清除应用数据恢复；权限页在失败态仍显示 28/28，属已知 UX 边界。
- **学习详情**：课程详情无聚合、通知正文不单独抓取、资料下载按钮无动作、手动 DDL 不持久化。
- **其他**：缓存新鲜度页、本地通知接入未迁移；邮件附件下载已实现并通过模拟器实测（真实 PDF 预览打开成功、重启保留、演示零请求；附件发送本轮不做、inline 图片不内嵌、>30 MiB 拒绝；learn 会话回调问题已于 2026-12-15 修复，课程页与课程详情恢复加载；学习资料详情 FileDetailPage 的打开/另存/删除专项上机待补）；真实研究生成绩取数待有权限账号。

### 2. RN 服务层已有、但 UI/AI 未暴露（鸿蒙未跟进）

- 体育预约/支付/退订、新闻收藏/订阅（RN 服务层有写能力，但 UI/AI 未暴露）。

### 3. 双方均未完成

- 培养方案（RN 为占位，鸿蒙为 mock 且入口隐藏）、课程评估、邮件附件发送、邮件门户 WebView。

> 逐项实现位置见 `harmony/DEVELOPMENT.md` 与对应 feature 的 `spec.md` / 源码。

## 原始位置对照（仅追溯用）

`feature.json` 里的 `feature_directory` 是**迁移前的历史记录**，尚未回改：

| feature | 原 feature_directory |
|---|---|
| ai-agent | `entry/src/main/ets/pages/ai/ai-agent` |
| ai-chat | `entry/src/main/ets/pages/ai-chat` |
| campus-laundry | `entry/src/main/ets/pages/campus/campus-laundry` |
| campus-mail | `entry/src/main/ets/pages/campus/campus-mail` |
| campus-network | `entry/src/main/ets/pages/campus/campus-network` |
| campus-session-nav | `entry/src/main/ets/pages/campus/campus-session-nav` |
| i18n-batch2 | `entry/src/main/ets/utils/i18n-batch2` |
| i18n-migration | `entry/src/main/ets/utils/i18n-migration` |
| library-room | `entry/src/main/ets/pages/campus/library-room` |
| library-room-booking | `entry/src/main/ets/pages/campus/library-room-booking` |
| library-seat | `entry/src/main/ets/pages/campus/library-seat` |
| payment-alipay | —（2026-10-19 新增，无迁移前目录） |
| schedule-visual | `entry/src/main/ets/pages/schedule-visual` |
| schedule-interaction | —（2026-10-19 新增，无迁移前目录） |
| secure-credential-store | `entry/src/main/ets/storage/secure-credential-store` |
| session-reset-unification | `entry/src/main/ets/services/auth/session-reset-unification` |
| settings-integration | `entry/src/main/ets/pages/settings-integration` |
| sports-booking | `entry/src/main/ets/pages/campus/sports-booking` |
| trust-device | `entry/src/main/ets/pages/trust-device` |

## 相关文档

- 项目契约（工作纪律 / 工具踩坑 / i18n / verify_ui 边界）：`harmony/AGENTS.md`
- 开发进展与已知限制：`harmony/DEVELOPMENT.md`
- RN → HarmonyOS 功能同步进度：`docs/RN-FEATURE-SYNC.md`
- 移植方案与实测数据：`harmony/docs/MULTI_MODEL_PLAYBOOK.md`（本地，未入库）
- 开发手册与回滚：`harmony/docs/DEVECO-USAGE.md`（本地，未入库）
- 上游同步记录：`docs/UPSTREAM-SYNC.md`
- 上游代码参考与许可证：`docs/SOURCE-REUSE-LOG.md`
