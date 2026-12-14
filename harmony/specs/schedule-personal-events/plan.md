# Implementation Plan: 个人日程（UI 增删改查 + 本地持久化）

**Input**: Feature specification from `D:\Develop\campus_os\campus-os\harmony\specs\schedule-personal-events\spec.md`

## Summary

把个人日程统一为「日期 + 起止时刻」模型，新增 `PersonalEventStore` 作为 UI 与 AI 共用的唯一持久化数据层（沿用 `ManualDeadlineStore` 的缓存 / 串行写队列 / AppStorage tick 模式），`ScheduleManager` 作为领域门面。日程页在既有周网格下方增加「选中日列表」，新增 / 编辑 / 删除走底部弹层与确认框；首页「今日课程」合并当天个人日程。删除 `AgentPersonalEvent` 与 `AgentWriteTools` 的私有缓存，使 AI 写入与手动创建落到同一份数据并在下次页面可见时刷新。

## Technical Context

**Language/Version**: ArkTS（HarmonyOS 6.1.1 / API 24，`targetSdkVersion` 与 `compatibleSdkVersion` 均为 `6.1.1(24)`）
**Primary Dependencies**: ArkUI 声明式 UI（Stage 模型）、`@kit.ArkData` Preferences（经既有 `PreferencesStorage`）、`@kit.BasicServicesKit`（emitter / BusinessError）、既有 `I18n`、`Theme` token
**State Management**: 沿用项目既有 ArkUI 状态管理 V1（`@State` / `@Prop` / `@StorageLink` / `@Watch`）；不引入 V2，不做 MVVM 迁移
**Storage**: 既有 `PreferencesStorage` + `StorageKeys.PERSONAL_EVENTS`（`@campusos/personal_events`），值为 `PersonalEvent[]` 的 JSON 字符串
**Testing**: `devecocli build --modules entry`、`devecocli check arkts`、`devecocli check lint`、启动自检 `Phase4SelfTest`（纯函数断言）、`spec-verify` 的 UI 验证
**Target Platform**: HarmonyOS 手机（真机 / 模拟器）
**Project Type**: mobile-app（既有工程增量开发）
**Performance Goals**: 页面首帧不等待本地 IO；200 条以内个人日程的加载 / 过滤 / 排序在 50ms 量级完成；写操作不阻塞 UI 线程
**Constraints**: 不新增网络请求；不新增三方依赖；演示模式（未登录）必须可用；文案必须中英双语；不得改变教务课表获取链路
**Scale/Scope**: 单设备本地数据，预计 0–200 条个人日程；改动 3 个新文件 + 13 个既有代码文件 + 2 个文档

## Project Structure

### Documentation (this feature)

```text
D:\Develop\campus_os\campus-os\harmony\specs\schedule-personal-events\
├── feature.json         # 特性目录登记
├── spec.md              # 需求规格
└── plan.md              # 本文件
```

### Source Code (repository root)

```text
D:\Develop\campus_os\campus-os\harmony\entry\src\main\ets\
├── domain\
│   ├── ScheduleTypes.ets            # [改] PersonalEvent 改为日期 + 起止时刻
│   └── AIAgentTypes.ets             # [改] 删除 AgentPersonalEvent（并入 PersonalEvent）
├── state\
│   ├── PersonalEventStore.ets       # [新] 唯一持久化数据层 + 变更广播
│   ├── ScheduleManager.ets          # [改] 领域门面：异步 CRUD / 查询 / 订阅
│   └── StateManager.ets             # [改] 移除无观察的 personalEvents 静态字段
├── components\
│   ├── ScheduleGrid.ets             # [改] 块类型 / 选中日 / 日头点击
│   └── ScheduleDayList.ets          # [新] 选中日合并列表（课程 + 个人日程）
├── pages\
│   ├── SchedulePage.ets             # [改] 新增/编辑/删除入口 + 选中日列表 + 周视图合并
│   ├── HomePage.ets                 # [改] 今日课程合并个人日程
│   ├── HomeData.ets                 # [改] CourseItem 扩展 kind / id / startMinute
│   └── Index.ets                    # [改] 向 SchedulePage 传 active
├── services\ai\
│   ├── AgentWriteTools.ets          # [改] 备忘读写改走统一数据层，删除私有缓存
│   └── AgentTools.ets               # [改] 只读工具改用 PersonalEvent
└── utils\
    ├── ScheduleDates.ets            # [新] 日期/时间校验、归一、周映射纯函数
    ├── I18n.ets                     # [改] 新增 schedule.personal.* 词条
    └── Phase4SelfTest.ets           # [改] 以纯函数测试替换异步内存 CRUD 测试
```

**Structure Decision**: 沿用既有工程架构（`pages` / `components` / `state` / `services` / `storage` / `domain` / `utils`），不新增 `viewmodel/`，不做 MVVM 迁移。该特性属于既有工程的增量改造：UI 仍由页面组件持有状态，业务编排集中在 `ScheduleManager`，持久化集中在 `PersonalEventStore`。仅新增 3 个文件（数据层、选中日列表组件、日期工具），避免把一个文件撑到难以维护，也不过度拆分。

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| 无 | — | — |

## Research & Decisions

### D-001 数据模型统一为「日期 + 起止时刻」
- **Decision**: `PersonalEvent` 采用 `id / date / title / startTime / endTime / location / note / createdAt`；删除 `AgentPersonalEvent`，AI 工具与页面共用同一类型。
- **Rationale**: 现有 AI 持久化数据已是该形态；RN 基线也是该形态；「周几 + 节次」模型无法表达任意时刻，且从未落盘，统一无迁移成本。
- **Alternatives considered**: 保留周几+节次作为主模型（任意时刻需取整，信息丢失）；双模型 + 转换层（长期双写风险，违反 FR-001）。

### D-002 持久化与共享数据层沿用 `ManualDeadlineStore` 模式
- **Decision**: 新建 `PersonalEventStore`，实现懒加载（幂等、并发共享同一 load task）、串行写队列、模块级缓存、订阅列表与 AppStorage 变更信号 `personalEventsTick`。`ScheduleManager` 仅做门面转发，不持有第二份缓存。
- **Rationale**: 该模式已在 `ManualDeadlineStore` 验证，可同时解决「AI 与页面双数据源」「Tabs 常驻页面收不到可见性回调」「并发写丢更新」三类问题。
- **Alternatives considered**: 页面各自 `PreferencesStorage` 读写（双数据源回归）；仅靠 `aboutToAppear` 刷新（隐藏 Tab 不触发）；使用 emitter 事件总线（已有 `UiEvents` 只服务导航，语义不符）。

### D-003 变更刷新采用 AppStorage tick + 页面激活兜底
- **Decision**: 写成功后 `AppStorage.setOrCreate('personalEventsTick', Date.now())`；`SchedulePage` / `HomePage` 用 `@StorageLink('personalEventsTick') @Watch(...)` 接收并异步重载。`SchedulePage` 新增 `active` 属性，在 Tab 切回时再主动 reload 一次。
- **Rationale**: 覆盖「AI 页面写入 → 切回日程页」与「隐藏 Tab 常驻」两种路径；激活兜底可抵御 tick 丢失或时序竞争。
- **Alternatives considered**: 仅订阅回调（组件卸载后需重订阅，易漏）；仅激活刷新（同页写入需手动调用）。

### D-004 周视图映射与越界时刻处理
- **Decision**: 先由 `weekStart`（周一 `YYYY-MM-DD`）生成 7 个日期；个人日程按 `date` 精确匹配 `indexOf` 得到日列，匹配不到（非同周）则不渲染。`startTime/endTime` 经既有 `startPeriodIndex/endPeriodIndex` 映射为大节；早于 08:00 钳制到第 1 节，晚于 21:45 钳制到第 6 节，仍在选中日列表中显示真实时刻。
- **Rationale**: 与 RN 的「非本周不渲染」一致；钳制保证午休/晚间条目不在网格中凭空消失，同时详情与列表保留真实时间。
- **Alternatives considered**: 扩展网格到 24 小时（改动大、影响既有时间线）；直接丢弃越界条目（周视图与列表不一致）。

### D-005 新增 / 编辑表单与系统选择器
- **Decision**: 新增与编辑共用同一底部表单弹层（`sheetMode = 'form'`，`editingId` 区分）；日期使用 `UIContext.showDatePickerDialog`，时间使用 `UIContext.showTimePickerDialog`（全局 `DatePickerDialog.show` / `TimePickerDialog.show` 自 API 18 起废弃）。
- **Rationale**: 系统选择器避免手输格式错误；UIContext 入口是 API 24 的推荐形态。
- **Alternatives considered**: 纯文本输入（对齐 RN，但校验负担与误输入高）；内嵌 `DatePicker`/`TimePicker` 组件（弹层高度不可控）。

### D-006 页面布局改为「外层滚动 + 网格 + 选中日列表」
- **Decision**: `SchedulePage` 的 `Scroll` 上移为整页内容滚动容器，内部依次放 `ScheduleGrid`、选中日标题与 `ScheduleDayList`；移除网格容器的 `layoutWeight(1)`。
- **Rationale**: 网格固有高度约 476vp，与列表共存必须整页滚动；避免嵌套纵向滚动冲突。
- **Alternatives considered**: 网格固定高度 + 列表独立滚动（小屏出现双滚动条）；列表改为独立页面（增加导航成本，偏离 RN）。

### D-007 演示模式：课程 mock 与本地日程分离
- **Decision**: 个人日程始终读写本地存储；演示模式仅替换课程数据源。`loadWeek` 在演示模式下改用 `getMockBlocks(targetMonday)` 生成对应周的演示课程，再与本地日程合并；不再调用教务服务。
- **Rationale**: 满足「演示模式可用本地数据」，并修复现状中演示模式切周会走真实服务的问题；不改变真实模式路径。
- **Alternatives considered**: 演示模式禁用周切换（降低可用性）；演示模式只显示本周（无法验证跨周持久化）。

### D-008 首页合并今日个人日程
- **Decision**: 扩展首页 `CourseItem` 为 `time / title / location / kind / id / startMinute`；`getDisplayTodayCourses()` 合并当天课程与个人日程，按 `startMinute` 升序；`CourseRow` 对 `kind === 'personal'` 使用警示色竖条与「备忘」徽标。首页在 `aboutToAppear`、`onActiveChange` 与 tick 变化时重载个人日程（演示模式同样生效）。
- **Rationale**: 与日程页选中日列表同源同序，满足「首页今日课程合并」要求；`metricClasses` 仍只统计课程，不被日程污染。
- **Alternatives considered**: 首页独立请求个人日程并自行解析 JSON（双数据源）；首页不展示（用户已确认要展示）。

### D-009 AI 写工具改造
- **Decision**: `AgentWriteTools` 的 `appendPersonalEvent / deletePersonalEventById / findPersonalEvent / listPersonalEventsInRange` 改为委托 `ScheduleManager`（内部 `PersonalEventStore`）；删除模块级 `personalEventsCache / personalEventsLoaded / parsePersonalEvent`。工具名、参数、风险级别、确认文案与返回结构保持不变。
- **Rationale**: 消除双缓存；写后自动广播 tick，页面无需重启即可见；AI 行为对上层透明。
- **Alternatives considered**: 保留 AI 私有缓存并在写后同时更新 store（两处状态需手工同步，易回归）。

### D-010 自检策略调整
- **Decision**: `TestRunner` 仅支持同步断言，因此把原「ScheduleManager 内存增删」测试替换为 `ScheduleDates` 纯函数测试（日期合法性、时间归一、周映射、时间段比较），并保留 `ScheduleManager` 的空列表断言。异步存储路径由构建后人工/UI 验证覆盖。
- **Rationale**: 不为一处测试改造测试框架；纯函数测试可覆盖本次最容易回归的解析逻辑。
- **Alternatives considered**: 扩展 `TestRunner` 支持 Promise（影响全部自检时序，超出范围）。

### D-011 保存后的视图定位
- **Decision**: 新增或编辑保存成功后，若目标日期不在当前显示周，则切换到该日期所在周并选中该日期；否则直接选中该日期。随后重载周数据与列表。
- **Rationale**: 保证用户保存后立刻看到结果，避免「保存成功但页面无变化」的错觉。
- **Alternatives considered**: 仅提示保存成功（US3 的可见性验收无法成立）。

### D-012 并发与失败处理
- **Decision**: 所有写操作进入串行队列；持久化失败返回 `undefined` / `false`，页面以 toast 提示且不关闭表单；读取失败降级为空列表并记日志。
- **Rationale**: 与 `ManualDeadlineStore` 保持一致，避免 AI 与页面同时写导致丢更新；失败不静默。
- **Alternatives considered**: 乐观更新 + 失败回滚（实现复杂，收益低）。

## Data Model

### PersonalEvent（`D:\Develop\campus_os\campus-os\harmony\entry\src\main\ets\domain\ScheduleTypes.ets`）

| 字段 | 类型 | 默认 | 约束 |
|---|---|---|---|
| `id` | string | `''` | 非空；新建时 `pe-<时间戳>-<随机串>` |
| `date` | string | `''` | `YYYY-MM-DD`，真实日期（拒绝 2026-02-31） |
| `title` | string | `''` | 去空白后非空 |
| `startTime` | string | `''` | `HH:mm`（24 小时制，00:00–23:59） |
| `endTime` | string | `''` | `HH:mm`，且严格晚于 `startTime` |
| `location` | string | `''` | 可空 |
| `note` | string | `''` | 可空 |
| `createdAt` | string | `''` | ISO 8601；旧数据缺失时保持空串 |

**持久化形状**：`PersonalEvent[]` 的 JSON 数组，键 `@campusos/personal_events`；读取时逐条解析，缺 `id/date/title` 或字段类型不符的条目跳过。

**状态与派生**：
- 数据源唯一：`PersonalEventStore` 模块缓存（加载后与磁盘一致）。
- 派生视图：当周块列表（`ScheduleBlock`）、选中日合并列表（`ScheduleDayItem`）、首页今日列表（`CourseItem`）。
- 变更信号：`personalEventsTick`（AppStorage number，时间戳），不承载数据内容。

### ScheduleBlock 扩展（`components/ScheduleGrid.ets`）

在既有字段（`dayIndex / startPeriod / endPeriod / title / location / colorIndex / date / startTime / endTime`）上新增：
- `kind: string`：`'course'`（默认）或 `'personal'`
- `eventId: string`：个人日程 id；课程为空串

### CourseItem 扩展（`pages/HomeData.ets`）

在 `time / title / location` 上新增：
- `kind: string`：`'course'`（默认）或 `'personal'`
- `id: string`：个人日程 id
- `startMinute: number`：当天开始分钟数，`-1` 表示未提供（由时间文本解析兜底）

## Contracts & Interfaces

### PersonalEventStore（新建，`state/PersonalEventStore.ets`）

| 方法 | 签名 | 语义 |
|---|---|---|
| `load` | `static async load(): Promise<void>` | 幂等懒加载；并发共享同一任务；失败回退空列表 |
| `list` | `static list(): PersonalEvent[]` | 已加载缓存的副本（按日期 + 开始时间升序） |
| `listAsync` | `static async listAsync(): Promise<PersonalEvent[]>` | 先 `load` 再返回副本 |
| `append` | `static async append(input: PersonalEventInput): Promise<PersonalEvent \| undefined>` | 校验 → 串行队列 → 持久化 → 广播；失败返回 `undefined` |
| `update` | `static async update(id: string, input: PersonalEventInput): Promise<boolean>` | 保持 id，替换字段 → 持久化 → 广播 |
| `remove` | `static async remove(id: string): Promise<boolean>` | 存在才删除；持久化后广播 |
| `find` | `static find(key: string): PersonalEvent \| undefined` | id 全等 → 标题全等 → 标题包含 |
| `findAsync` | `static async findAsync(key: string): Promise<PersonalEvent \| undefined>` | 先 `load` 再 `find` |
| `listForDate` | `static async listForDate(date: string): Promise<PersonalEvent[]>` | 单日精确匹配，按开始时间升序 |
| `listInRange` | `static async listInRange(startDate: string, endDate: string): Promise<PersonalEvent[]>` | 闭区间；空串表示不设边界 |
| `subscribe` | `static subscribe(listener: () => void): number` | 返回订阅 id |
| `unsubscribe` | `static unsubscribe(id: number): void` | 取消订阅 |

`PersonalEventInput` 为新建/编辑入参的类（`date / title / startTime / endTime / location / note`）。常量：`PERSONAL_EVENTS_TICK_KEY = 'personalEventsTick'`。

### ScheduleManager（改，`state/ScheduleManager.ets`）

保留 `setCampusSchedules / setSemesterCalendar / getCurrentWeek`；移除同步 `addPersonalEvent/removePersonalEvent/getEventsForDay` 与对 `StateManager.personalEvents` 的依赖，新增：

- `static async loadPersonalEvents(): Promise<void>`
- `static listPersonalEvents(): PersonalEvent[]`
- `static async listPersonalEventsAsync(): Promise<PersonalEvent[]>`
- `static async addPersonalEvent(input: PersonalEventInput): Promise<PersonalEvent | undefined>`
- `static async updatePersonalEvent(id: string, input: PersonalEventInput): Promise<boolean>`
- `static async removePersonalEvent(id: string): Promise<boolean>`
- `static async listPersonalEventsForDate(date: string): Promise<PersonalEvent[]>`
- `static async listPersonalEventsInRange(startDate: string, endDate: string): Promise<PersonalEvent[]>`
- `static async findPersonalEvent(key: string): Promise<PersonalEvent | undefined>`
- `static subscribePersonalEvents(listener: () => void): number`
- `static unsubscribePersonalEvents(id: number): void`

### ScheduleGrid（改，`components/ScheduleGrid.ets`）

新增 `@Prop selectedIndex: number = -1` 与回调 `onDaySelect: (index: number) => void = () => {}`；`DayHeaderBuilder` 增加点击与选中态背景。`BlockBuilder` 在 `kind === 'personal'` 时使用 `Theme.warning` 系配色，并在块内显示「备忘」标记。

### ScheduleDayList（新建，`components/ScheduleDayList.ets`）

- 数据类 `ScheduleDayItem`：`kind / refId / title / location / note / startTime / endTime / block / event`（`block`/`event` 可为 `null`，用于回传详情）
- `@Prop items: ScheduleDayItem[]`
- `@Prop selectedDate: string`
- `onItemSelect: (item: ScheduleDayItem) => void`
- 组件内部 `@StorageLink('locale')`，文案全部走 `I18n`

### SchedulePage（改，`pages/SchedulePage.ets`）

新增对外契约：`@Prop active: boolean = false`（`Index.ets` 传 `currentIndex === 2`）。

新增内部状态：`weekStart`（周一日期）、`selectedDate`、`selectedIndex`、`personalEvents`、`dayItems`、`sheetMode`、`editingId`、表单字段、`detailBlock`、`detailEvent`。

新增交互：`+ 新增日程` 按钮、日头点击切换选中日、个人块/行点击打开详情、详情内编辑/删除、删除确认。

### Fire-and-forget 约定

`PersonalEventStore` 广播 tick 后，订阅页面在 watcher 内触发异步重载；页面不得在 `build()` 内执行异步调用或写状态。

### I18n 词条（`utils/I18n.ets`，前缀 `schedule.personal.`）

`add / edit / delete / save / createTitle / editTitle / deleteTitle / deleteMessage / titleLabel / date / start / end / location / note / badge / titleRequired / timeInvalid / saveFailed / deleteFailed / emptyDay / todayTitle / kindCourse / notFound`，全部提供 `zh` 与 `en`。删除确认标题复用 `schedule.personal.deleteTitle`，取消复用 `common.cancel`。

### Storage / AppStorage 键

| 键 | 类型 | 用途 |
|---|---|---|
| `@campusos/personal_events` | Preferences string | `PersonalEvent[]` JSON |
| `personalEventsTick` | AppStorage number | 数据变更广播信号 |
