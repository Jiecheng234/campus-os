# Tasks: 个人日程（UI 增删改查 + 本地持久化）

**Input**: Design documents from `harmony/specs/schedule-personal-events/`
**Prerequisites**: plan.md (required), spec.md (required for user stories)

**Tests**: 本特性未要求 TDD；仅保留启动自检中的纯函数断言（Phase 2 的 T011）。

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

## Path Conventions

- 工程根：`D:\Develop\campus_os\campus-os`
- 代码根：`harmony/entry/src/main/ets/`
- 本特性文档：`harmony/specs/schedule-personal-events/`

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: 建立日期/时间纯函数与文案基础，供数据层与页面共用

- [X] T001 [P] 新建 `harmony/entry/src/main/ets/utils/ScheduleDates.ets`，实现并导出纯函数：`isValidDateText`（校验真实 `YYYY-MM-DD`）、`normalizeTimeText`（接受 H:mm/HH:mm 并归一为 HH:mm）、`timeToMinutes`、`dateToWeekdayIndex`（周一=0）、`mondayOfDate`、`addDaysToDate`、`weekDatesOf`、`parseDateText`、`formatDateText`；全部函数不抛异常，非法输入返回空串/`-1`/`undefined`
- [X] T002 [P] 在 `harmony/entry/src/main/ets/utils/I18n.ets` 新增 `schedule.personal.*` 词条（add / edit / delete / save / createTitle / editTitle / deleteTitle / deleteMessage / titleLabel / date / start / end / location / note / badge / titleRequired / timeInvalid / saveFailed / deleteFailed / emptyDay / todayTitle / kindCourse / notFound），每个词条同时提供 `zh` 与 `en`

**Checkpoint**: 纯函数与文案就绪，数据层可开始实现

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: 统一数据模型、共享存储层与 AI 通道；这些任务完成前，任何用户故事都无法独立验收

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [X] T003 修改 `harmony/entry/src/main/ets/domain/ScheduleTypes.ets` 的 `PersonalEvent`：字段改为 `id / date / title / startTime / endTime / location / note / createdAt`，移除 `dayOfWeek / startPeriod / endPeriod`
- [X] T004 新建 `harmony/entry/src/main/ets/state/PersonalEventStore.ets`：实现懒加载（幂等、并发共享 load task）、模块级缓存、串行写队列、`load / list / listAsync / append / update / remove / find / findAsync / listForDate / listInRange / subscribe / unsubscribe`；写成功后广播订阅并 `AppStorage.setOrCreate('personalEventsTick', Date.now())`；读取失败降级空列表并记日志；持久化失败返回 `undefined`/`false`
- [X] T005 修改 `harmony/entry/src/main/ets/state/ScheduleManager.ets`：删除对 `StateManager.personalEvents` 的依赖，改为 `PersonalEventStore` 门面（`loadPersonalEvents / listPersonalEvents / listPersonalEventsAsync / addPersonalEvent / updatePersonalEvent / removePersonalEvent / listPersonalEventsForDate / listPersonalEventsInRange / findPersonalEvent / subscribePersonalEvents / unsubscribePersonalEvents`）；保留 `setCampusSchedules / setSemesterCalendar / getCurrentWeek`
- [X] T006 修改 `harmony/entry/src/main/ets/state/StateManager.ets`：移除 `personalEvents` 静态字段及相关 import（数据源已迁移到 `PersonalEventStore`）
- [X] T007 修改 `harmony/entry/src/main/ets/services/ai/AgentWriteTools.ets`：删除 `personalEventsCache / personalEventsLoaded / loadPersonalEvents / parsePersonalEvent / persistPersonalEvents / appendPersonalEvent / deletePersonalEventById` 的私有实现，改为委托 `ScheduleManager`；`add_personal_event` / `remove_personal_event` 的工具名、参数、风险级别、`dryRun` / `verify` / `summarize` 行为与返回结构保持不变
- [X] T008 修改 `harmony/entry/src/main/ets/services/ai/AgentTools.ets`：把 `list_personal_events` / `get_week_schedule` 中的 `AgentPersonalEvent` 替换为 `PersonalEvent`，字段访问与输出结构保持不变
- [X] T009 修改 `harmony/entry/src/main/ets/domain/AIAgentTypes.ets`：删除 `AgentPersonalEvent` 类（已由 `PersonalEvent` 取代），确认无残留引用
- [X] T010 修改 `harmony/entry/src/main/ets/utils/Phase4SelfTest.ets`：移除对同步 `ScheduleManager.addPersonalEvent / removePersonalEvent / getEventsForDay` 的测试，改为 `ScheduleDates` 纯函数断言（非法日期、日期进位、时间归一、周一映射、周日期数组）与 `ScheduleManager.listPersonalEvents()` 空列表断言；保持 `TestRunner` 同步契约不变
- [X] T011 全量检索并清理 `dayOfWeek / startPeriod / endPeriod / AgentPersonalEvent / StateManager.personalEvents` 的残留引用，确保 `harmony/entry/src/main/ets/` 内仅剩新模型引用

**Checkpoint**: 数据模型、持久化层、AI 通道与自检全部就绪

---

## Phase 3: User Story 1 - 新建个人日程并跨重启保留 (Priority: P1) 🎯 MVP

**Goal**: 日程页可新增日程，保存后立即出现在周视图与选中日列表，杀进程重启后仍在；演示模式同样可用

**Independent Test**: 新建一条日程 → 切走再切回 → 彻底结束进程重启 → 条目仍显示在原日期与原时间

### Implementation for User Story 1

- [X] T012 [US1] 修改 `harmony/entry/src/main/ets/components/ScheduleGrid.ets`：`ScheduleBlock` 增加 `kind: string`（默认 `'course'`）与 `eventId: string`（默认空串）；`BlockBuilder` 在 `kind === 'personal'` 时使用 `Theme.warning` 系背景/边框/文字，并显示「备忘」标记；课程块渲染保持不变
- [X] T013 [US1] 新建 `harmony/entry/src/main/ets/components/ScheduleDayList.ets`：定义 `ScheduleDayItem`（`kind / refId / title / location / note / startTime / endTime / block / event`），实现列表组件（`@Prop items`、`@Prop selectedDate`、`onItemSelect`、`@StorageLink('locale')`）；行内展示时间、标题、地点/备注、课程或「备忘」徽标；空列表显示 `schedule.personal.emptyDay`
- [X] T014 [US1] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：新增 `@State weekStart`、`selectedDate`、`personalEvents`、`dayItems`；在 `aboutToAppear` 与周数据加载后调用 `ScheduleManager.listPersonalEventsAsync()`，把当周个人日程合成 `ScheduleBlock`（日期匹配当周日列、`startTime/endTime` 映射大节、越界钳制首/末节）后与课程块合并；把既有 `Scroll` 上移为整页内容滚动容器，依次渲染网格、选中日标题与 `ScheduleDayList`
- [X] T015 [US1] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：在周导航行新增「+ 新增日程」入口；实现新增表单底部弹层（标题、日期、开始/结束时间、地点、备注），日期/时间分别调用 `UIContext.showDatePickerDialog` 与 `UIContext.showTimePickerDialog`；保存前校验标题非空、日期合法、时间格式合法、结束晚于开始；保存调用 `ScheduleManager.addPersonalEvent`，失败显示 toast 且不关闭表单
- [X] T016 [US1] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：保存成功后刷新个人日程、周块与选中日列表；若目标日期不在当前显示周，则切换到该日期所在周并选中该日期；演示模式下改为用 `getMockBlocks(目标周一)` 生成当周演示课程（不再调用教务服务），再与本地个人日程合并

**Checkpoint**: User Story 1 可独立验收——新增、跨重启保留、演示模式可用

---

## Phase 4: User Story 2 - 周视图与选中日列表一致展示，AI 新增可见 (Priority: P2)

**Goal**: 选中日可切换，周网格与列表同源；AI 新增/删除后无需重启即可见；首页今日课程合并当天个人日程

**Independent Test**: 同一时刻分别用 UI 与 AI 创建日程，检查周网格、选中日列表、首页今日课程三处一致

### Implementation for User Story 2

- [X] T017 [US2] 修改 `harmony/entry/src/main/ets/components/ScheduleGrid.ets`：新增 `@Prop selectedIndex: number` 与 `onDaySelect: (index: number) => void`；日头可点击并有选中态背景；点击回调不得影响课程块点击
- [X] T018 [US2] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：实现选中日状态（默认今天）、日头点击切换、选中日标题（日期 + 星期）与列表内容重算；切周时若选中日不在目标周，落到目标周的今天或周一
- [X] T019 [US2] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：保证周网格与列表同源一致——非当周个人日程不渲染到网格、越界时刻按首/末节钳制但列表显示真实时刻、同日开始时间排序稳定、重叠条目不丢失
- [X] T020 [US2] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets` 与 `harmony/entry/src/main/ets/pages/Index.ets`：`SchedulePage` 增加 `@Prop @Watch('onActiveChange') active: boolean`，`Index` 传入 `this.currentIndex === 2`；增加 `@StorageLink('personalEventsTick') @Watch(...)` 订阅，tick 或激活时异步重载个人日程
- [X] T021 [US2] 修改 `harmony/entry/src/main/ets/pages/HomeData.ets` 与 `harmony/entry/src/main/ets/pages/HomePage.ets`：`CourseItem` 增加 `kind / id / startMinute`；`getDisplayTodayCourses()` 合并当天个人日程并按开始时间升序；`CourseRow` 对个人日程使用警示色竖条与「备忘」徽标；首页在 `aboutToAppear`、`onActiveChange` 与 tick 变化时重载（演示模式同样生效），`metricClasses` 仍只统计课程

**Checkpoint**: User Stories 1 AND 2 均可独立验收——三处展示一致，AI 写入即时可见

---

## Phase 5: User Story 3 - 编辑已有个人日程 (Priority: P3)

**Goal**: 详情内可进入编辑，预填全部字段；保存后同一 id 更新，视图与排序同步

**Independent Test**: 修改一条日程的日期与时间，检查原日期消失、新日期出现、列表按新时间排序，重启后保持

### Implementation for User Story 3

- [X] T022 [US3] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：个人日程块/列表行点击打开详情，展示标题、日期、起止时间、地点、备注，并提供「编辑」「删除」按钮；课程块详情保持只读且字段不变
- [X] T023 [US3] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：编辑模式复用新增表单并预填原值；保存调用 `ScheduleManager.updatePersonalEvent(id, input)`，成功后关闭表单、刷新周块与列表；校验失败或持久化失败时保留表单并提示
- [X] T024 [US3] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：编辑后按新日期重新定位视图（同周内直接选中，跨周则切换周次并选中），确保「原日期消失、新日期出现」可被直接观察

**Checkpoint**: User Story 3 可独立验收——编辑、重排、重启保留

---

## Phase 6: User Story 4 - 删除个人日程需二次确认 (Priority: P4)

**Goal**: 删除前弹出含标题的确认框；确认后两处视图移除且重启不恢复，取消不改变数据

**Independent Test**: 删除并取消 → 数据不变；再次删除并确认 → 重启后不恢复

### Implementation for User Story 4

- [X] T025 [US4] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：详情内「删除」弹出确认对话框（标题 `schedule.personal.deleteTitle`，正文 `schedule.personal.deleteMessage` 含日程标题，取消复用 `common.cancel`），取消时不调用任何写操作
- [X] T026 [US4] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：确认后调用 `ScheduleManager.removePersonalEvent(id)`，成功则关闭详情/表单并刷新周块与列表，失败提示 `schedule.personal.deleteFailed`
- [X] T027 [US4] 修改 `harmony/entry/src/main/ets/pages/SchedulePage.ets`：删除当天最后一条个人日程后，列表保留课程或显示 `schedule.personal.emptyDay`，不出现空白行；周网格同步移除该块

**Checkpoint**: All user stories should now be independently functional

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: 文档同步、文案审计与高危文件回归自检

- [X] T028 [P] 更新 `docs/RN-FEATURE-SYNC.md`：把「个人日程」行状态改为 ✅，并写明 Harmony 侧已具备增删改查 / 持久化 / 首页合并；同步更新顶部「最后更新」与变更记录
- [X] T029 [P] 更新 `harmony/specs/INDEX.md`：新增 `schedule-personal-events` 行（任务计数、状态、一句话摘要）
- [X] T030 文案审计：检索 `harmony/entry/src/main/ets/pages/SchedulePage.ets`、`harmony/entry/src/main/ets/components/ScheduleDayList.ets`、`harmony/entry/src/main/ets/components/ScheduleGrid.ets`、`harmony/entry/src/main/ets/pages/HomePage.ets`，移除新增的中文字面量（服务层与页面均走 `I18n`），补齐缺失的中英词条
- [X] T031 静态检查与死代码清理：运行 `devecocli check arkts`，修复本次改动引入的 error/warning；删除 `ScheduleManager` / `AgentWriteTools` / `StateManager` 中不再使用的导入与常量
- [X] T032 高危文件回归自检：针对 `harmony/entry/src/main/ets/pages/Index.ets` 与 `harmony/entry/src/main/ets/pages/SchedulePage.ets`，按 `tsinghua-auth` / 项目契约清单确认登录门控、Tab 切换、课程详情、当前时间线、演示课程、错误提示行为未被破坏，并在实现报告中记录检查结果

---

## Phase 8: Verification

<!-- verification_scope: build+ui -->

**Purpose**: Build, deploy, and UI-verify the implemented feature

- [X] T033 Build project and fix any compilation errors (invoke `devecocli build`; iterate fix → build until success)
- [X] T034 Deploy application to device/emulator (invoke `devecocli run --skip-build`)
- [X] T035 Run UI verification against deployed application (invoke `verify_ui`)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: 无依赖，可立即开始（T001、T002 并行）
- **Foundational (Phase 2)**: 依赖 Setup 完成；T003 完成后才能开始 T004；T004 完成后才能开始 T005；T005 完成后才能开始 T007；T008 完成后才能开始 T009；全部完成后才能进入用户故事
- **User Stories (Phase 3–6)**: 全部依赖 Foundational 完成；按 P1 → P2 → P3 → P4 顺序执行
- **Polish (Phase 7)**: 依赖所有用户故事完成
- **Verification (Phase 8)**: 依赖 Polish 完成

### User Story Dependencies

- **User Story 1 (P1)**: 依赖 Foundational（T003–T011）；无其它故事依赖，构成 MVP
- **User Story 2 (P2)**: 依赖 US1 的页面与组件骨架（T012–T016）；复用同一数据层，可与 US1 合并验收
- **User Story 3 (P3)**: 依赖 US1 的表单与 US2 的详情入口（T015、T022）
- **User Story 4 (P4)**: 依赖 US3 的详情入口（T022）；删除确认与列表刷新相互独立

### Within Each User Story

- 数据层（T004–T005）先于页面接入（T014）
- 组件（T012–T013）先于页面组装（T014）
- 新增（T015）先于编辑（T023）与删除（T025）
- 每个故事完成后先自测，再进入下一条

### Parallel Opportunities

- T001 与 T002 可并行（不同文件）
- T028 与 T029 可并行（不同文档）
- 其余用户故事任务均按顺序执行，避免同文件冲突

---

## 📊 Dependency Graph

```mermaid
graph TD
  T001[T001 ScheduleDates] --> T004[T004 PersonalEventStore]
  T002[T002 I18n keys] --> T014[T014 SchedulePage fetch/render]
  T003[T003 PersonalEvent model] --> T004
  T004 --> T005[T005 ScheduleManager facade]
  T005 --> T007[T007 AgentWriteTools]
  T007 --> T008[T008 AgentTools]
  T003 --> T009[T009 remove AgentPersonalEvent]
  T005 --> T006[T006 StateManager cleanup]
  T001 --> T010[T010 Phase4SelfTest]
  T005 --> T010
  T003 --> T011[T011 residual references]
  T004 --> T011
  T009 --> T011
  T012[T012 ScheduleGrid personal blocks] --> T014
  T013[T013 ScheduleDayList] --> T014
  T014 --> T015[T015 create form]
  T015 --> T016[T016 post-save refresh/demo]
  T016 --> T017[T017 day select]
  T017 --> T018[T018 selected-day rules]
  T018 --> T019[T019 grid/list consistency]
  T019 --> T020[T020 tick/active refresh + Index]
  T020 --> T021[T021 Home merge]
  T021 --> T022[T022 personal detail sheet]
  T022 --> T023[T023 edit form]
  T023 --> T024[T024 edit reposition]
  T024 --> T025[T025 delete confirm]
  T025 --> T026[T026 delete refresh]
  T026 --> T027[T027 empty state]
  T027 --> T028[T028 RN sync doc]
  T027 --> T029[T029 INDEX update]
  T028 --> T030[T030 i18n audit]
  T029 --> T030
  T030 --> T031[T031 static checks]
  T031 --> T032[T032 high-risk regression]
  T032 --> T033[T033 build]
  T033 --> T034[T034 deploy]
  T034 --> T035[T035 verify_ui]
```

---

## ⚡ Parallel Execution Guide

| Phase | Tasks | Required Files | Execution Notes |
|---|---|---|---|
| Setup | T001, T002 | `utils/ScheduleDates.ets`, `utils/I18n.ets` | 不同文件，可同时开始 |
| Foundational | T003 → T004 → T005 → T007 → T008 | `domain/ScheduleTypes.ets`, `state/PersonalEventStore.ets`, `state/ScheduleManager.ets`, `services/ai/AgentWriteTools.ets`, `services/ai/AgentTools.ets` | 严格串行；T004 依赖 T003，T005 依赖 T004 |
| Foundational cleanup | T006, T009, T010, T011 | `state/StateManager.ets`, `domain/AIAgentTypes.ets`, `utils/Phase4SelfTest.ets` | T006/T009 可在 T005/T008 后并行；T010 依赖 T001+T005；T011 最后执行 |
| US1 | T012, T013 → T014 → T015 → T016 | `components/ScheduleGrid.ets`, `components/ScheduleDayList.ets`, `pages/SchedulePage.ets` | T012/T013 可并行；T014 起同文件串行 |
| US2 | T017 → T018 → T019 → T020 → T021 | `components/ScheduleGrid.ets`, `pages/SchedulePage.ets`, `pages/Index.ets`, `pages/HomeData.ets`, `pages/HomePage.ets` | T017 与 T018 有先后依赖；T021 与 T020 可分文件并行但需先完成 T019 |
| US3 | T022 → T023 → T024 | `pages/SchedulePage.ets` | 同文件串行 |
| US4 | T025 → T026 → T027 | `pages/SchedulePage.ets` | 同文件串行 |
| Polish | T028, T029 并行 → T030 → T031 → T032 | `docs/RN-FEATURE-SYNC.md`, `harmony/specs/INDEX.md`, 页面与组件 | 文档可并行；静态检查在文案审计后 |
| Verification | T033 → T034 → T035 | 全工程 | 构建成功后部署，再执行 UI 验证 |

---

## Parallel Example

```text
# Setup 阶段可同时启动：
Task: "T001 新建 utils/ScheduleDates.ets 纯函数"
Task: "T002 在 utils/I18n.ets 新增 schedule.personal.* 词条"

# US1 展示层可同时启动：
Task: "T012 扩展 components/ScheduleGrid.ets 个人日程块"
Task: "T013 新建 components/ScheduleDayList.ets 合并列表"

# Polish 文档可同时启动：
Task: "T028 更新 docs/RN-FEATURE-SYNC.md"
Task: "T029 更新 harmony/specs/INDEX.md"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. 完成 Phase 1 Setup
2. 完成 Phase 2 Foundational（阻塞所有故事）
3. 完成 Phase 3 User Story 1
4. **STOP and VALIDATE**：新建日程 → 重启 App → 条目仍在
5. 再进入 US2/US3/US4

### Incremental Delivery

1. Setup + Foundational → 数据层与 AI 通道就绪
2. US1 → 新建与持久化可用（MVP）
3. US2 → 三处展示一致、AI 写入可见
4. US3 → 编辑可用
5. US4 → 删除确认可用
6. Polish → 文档、i18n、静态检查、回归自检
7. Verification → 构建、部署、UI 验证

---

## Notes

- [P] 任务 = 不同文件且无未完成依赖
- [Story] 标签用于追溯用户故事
- 同一文件（尤其 `pages/SchedulePage.ets`）的任务必须串行执行
- 每完成一个逻辑组后运行 `devecocli build` 自检，避免错误累积
- `SchedulePage.ets`、`Index.ets` 为项目高危文件，改动后必须执行 T032 的回归自检
- 不得为 UI 验证修改业务逻辑；UI 验证失败时先判断是工具限制还是功能缺陷
