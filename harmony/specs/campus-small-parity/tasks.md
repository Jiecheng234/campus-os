# Tasks: 校园小缺口补齐（天气详情 / 研究生成绩 / 健康打卡入口）

**Input**: Design documents from `harmony/specs/campus-small-parity/`
**Prerequisites**: plan.md (required), spec.md (required for user stories)

**Tests**: 本特性未要求独立测试用例；自检为 `arkts_check` + `devecocli build`。

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

## Path Conventions

- 工程根：`D:\Develop\campus_os\campus-os`
- 代码根：`harmony/entry/src/main/ets/`
- 本特性文档：`harmony/specs/campus-small-parity/`

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: 补齐本特性所需 i18n 中英词条与常量，供后续所有用户故事共用

- [X] T001 [P] 修改 `harmony/entry/src/main/ets/utils/I18n.ets`：新增 `home.weatherDetails`、`weather.*`（标题/地区/加载/错误/更新时间/小时/逐日/指标/降水摘要/页脚/演示提示/星期/条件文案/出行建议）、`campus.grades.tabUndergrad` / `campus.grades.tabGraduate`、`campus.dormitory.health*` 词条（均含 `zh` / `en`），并把 `campus.dormitory.subtitle` 更新为「电费 · 洗衣机 · 健康打卡」/「Power · laundry · health」
- [X] T002 [P] 修改 `harmony/entry/src/main/ets/services/WebvpnConstants.ets`：新增导出常量 `DORM_HEALTH_YYFWID`（`0a993de7e533cd43a594459abdcab27d/0`）与 `DORM_HEALTH_URL`（`https://webvpn.tsinghua.edu.cn/https/77726476706e69737468656265737421fdb94c852f3f6555301c9aa596522b20e7a45e0b22fda391/weixin/weixin_user_authenticate.aspx`）

**Checkpoint**: 词条与常量就绪

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: 服务层与共享组件能力；这些任务完成前，用户故事无法落地

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [X] T003 修改 `harmony/entry/src/main/ets/services/campus/WeatherService.ets`：新增 `WeatherHourPoint` / `WeatherDayPoint` / `WeatherDetailData` 模型，`fetchWeatherDetail(forceRefresh)` 请求 Open-Meteo 完整 `current` / `hourly` / `daily` 字段（`forecast_days=3`、`timezone=Asia/Shanghai`），实现短时降水/今日最高降水/紫外线/风速派生与 30 分钟模块缓存（独立于首页缓存）；新增 `weatherConditionKey` / `buildWeatherAdviceKeys` / `upcomingHourly` / `buildDemoWeatherDetail` / `buildDemoHomeWeather`；既有 `HomeWeather` / `fetchHomeWeather` / `describeWeatherCode` / `buildWeatherSubtitle` 保持不变
- [X] T004 修改 `harmony/entry/src/main/ets/services/campus/CampusDataService.ets`：`fetchGrades(graduate: boolean = false)` 支持研究生——新增 `YJS_REPORT_YYFWID`、分学段 `ensureGradesRoam(graduate)` 与独立标志 `gradesYjsRoamEnsured`（`resetSessionState()` 复位），研究生 URL `m=yjs_cjdcx&cjdlx=zw`、列位 3/5/9/11/13（守卫 `children.length >= 14`），本科 URL/列位/错误判定与 GPA 汇总口径保持不变
- [X] T005 修改 `harmony/entry/src/main/ets/services/campus/CampusDataService.ets`：新增 `dormHealthSessionEnsured` 标志、`ensureDormHealthWebSession(force: boolean = false)`（调用 `roamIdSubsystem(DORM_HEALTH_YYFWID)`，成功置位、失败抛出）并在 `resetSessionState()` 复位；日志不输出 Cookie/凭据
- [X] T006 [P] 修改 `harmony/entry/src/main/ets/pages/learning/WebViewerPage.ets`：新增可选入参 `includeWebvpnCookies: boolean = false` 与私有 `syncCookies()`；首次加载与失败重试前始终同步 learn/id Cookie，开关为真时额外调用 `syncWebvpnCookiesForWebView()`；默认行为与既有学习资料预览一致
- [X] T007 [P] 修改 `harmony/entry/src/main/ets/state/BackDispatcher.ets` 与 `harmony/entry/src/main/ets/pages/Index.ets`：`BackOwner` 增加 `HOME = 'home'`；`Index.activeBackOwner()` 在 `currentIndex === 0`（首页 Tab）返回 `BackOwner.HOME`，其余 Tab 映射不变

**Checkpoint**: 服务层与返回分发基础就绪，用户故事可开始

---

## Phase 3: User Story 1 - 首页进入海淀天气详情页 (Priority: P1) 🎯 MVP

**Goal**: 首页天气副标题可点击进入天气详情页，完整展示当前/逐小时/逐日/出行指标，支持刷新重试与演示零请求

**Independent Test**: 真实模式从首页进入详情核对各区块；失败可重试；演示模式进入详情显示内置示例且零请求；系统返回回到首页

### Implementation for User Story 1

- [X] T008 [P] [US1] 新建 `harmony/entry/src/main/ets/pages/WeatherDetailPage.ets`：实现 `@Component WeatherDetailPage`（入参 `onBack`），含 `DetailHeader`（标题 `weather.detail.title` + 刷新/加载中右操作）、首屏 loading 与错误 `StateBlock`（重试）、当前天气卡（地区/更新时间/条件胶囊/当前温度/今日最低最高/短时降水摘要/至多 2 条建议）、横向滚动逐小时（最多 12 项，首项「现在」）、逐日列表（今天/明天/周几、温度范围、最高降水概率、解释提示）、2×2 出行指标、页脚来源；请求序号防竞态、已有数据刷新失败不清空、演示模式装载 `buildDemoWeatherDetail()` 零请求；全部文案走 `I18n`
- [X] T009 [P] [US1] 修改 `harmony/entry/src/main/ets/components/Ui.ets`：`ScreenHeader` 新增可选回调 `onSubtitleClick: () => void = () => {}`，副标题 `Text` 绑定点击；未传入时行为不变
- [X] T010 [US1] 修改 `harmony/entry/src/main/ets/pages/HomePage.ets`：`loadWeather()` 在演示模式改用 `buildDemoHomeWeather()` 零请求、真实模式保持 `fetchHomeWeather(false)`；天气副标题追加 `· {home.weatherDetails}` 并为 `ScreenHeader` 传入 `onSubtitleClick` 打开天气详情；`build()` 根分支渲染 `WeatherDetailPage` 全屏子视图，`@Watch` 在详情打开时向 `BackDispatcher`（`BackOwner.HOME`）注册返回处理器并在关闭/`aboutToDisappear` 时移除

**Checkpoint**: User Story 1 可独立验收——天气详情四区块完整、刷新/失败态、演示零请求、返回逐级

---

## Phase 4: User Story 2 - 成绩查询切换本科生 / 研究生 (Priority: P2)

**Goal**: 成绩页可切换本科生/研究生，服务层按学段请求与解析，GPA 口径正确，切换竞态安全，演示零请求

**Independent Test**: 演示模式两学段示例切换与 GPA 正确；真实模式/服务层检查研究生 URL、yyfwid 与列位；快速切换只显示最后一次选择的数据

### Implementation for User Story 2

- [X] T011 [US2] 修改 `harmony/entry/src/main/ets/pages/GradesPage.ets`：新增 `@State graduate: boolean = false` 与分段切换控件（`campus.grades.tabUndergrad` / `campus.grades.tabGraduate`，样式与宿舍页分段 pill 一致）；`loadGrades()` 调用 `fetchGrades(this.graduate)`；错误重试沿用当前学段
- [X] T012 [US2] 修改 `harmony/entry/src/main/ets/pages/GradesPage.ets`：新增 `requestSeq` 竞态保护（响应返回时序号不匹配则丢弃），加载中重复切换/重复触发受控；演示模式按学段切换本地 mock（新增研究生示例课程，含一门 P/F 无绩点课程以验证 GPA 口径），零网络请求；`aboutToAppear` 演示分支与 `applyItems` 行为保持

**Checkpoint**: User Story 2 可独立验收——两学段切换、GPA 口径、竞态与演示零请求

---

## Phase 5: User Story 3 - 宿舍页打开健康打卡 / 报修入口 (Priority: P3)

**Goal**: 宿舍页提供健康打卡/报修入口，真实模式先建 id-roam 会话再带 Cookie 打开 WebView；失败可取消/继续；演示零请求

**Independent Test**: 演示模式点击提示不可用且无请求；真实模式点击先 roam 再打开 WebViewerPage 并同步三域 Cookie；失败弹取消/继续进入；返回键先关 WebView

### Implementation for User Story 3

- [X] T013 [US3] 修改 `harmony/entry/src/main/ets/pages/campus/DormitoryPage.ets`：电费视图新增「健康打卡 / 报修」可点击入口卡片（标题/副标题/右箭头，`healthOpening` 时显示加载转圈）；点击逻辑：演示模式 toast `campus.dormitory.healthDemo` 零请求；进行中忽略重复点击；真实模式等待 `ensureDormHealthWebSession()`，成功置 `showHealthWeb = true`，失败用 `getUIContext().showAlertDialog` 提供取消/继续进入（继续进入仍打开 WebView）
- [X] T014 [US3] 修改 `harmony/entry/src/main/ets/pages/campus/DormitoryPage.ets`：`build()` 根分支在 `showHealthWeb` 时渲染 `WebViewerPage({ url: DORM_HEALTH_URL, title: tr('campus.dormitory.healthTitle'), includeWebvpnCookies: true, onBack })`（避免与 SafeTop 重复）；`@Watch` 管理 `BackDispatcher.push(BackOwner.CAMPUS, ...)` 返回处理器（先关 WebView）、`aboutToDisappear` 移除

**Checkpoint**: All user stories should now be independently functional

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: 文档同步、文案与日志审计、静态检查与高危文件回归自检

- [X] T015 [P] 更新 `docs/RN-FEATURE-SYNC.md`：更新「天气详情」「成绩/GPA」「健康打卡/报修入口」三行状态与证据（源码路径），同步顶部「最后更新」与第 8 节变更记录
- [X] T016 [P] 更新 `harmony/specs/INDEX.md`（新增 `campus-small-parity` 行、总计任务计数）与 `harmony/DEVELOPMENT.md`（补充 T07 实现说明与已知边界）
- [X] T017 文案与日志审计：检查本次新增/修改的 `WeatherDetailPage.ets`、`WeatherService.ets`、`GradesPage.ets`、`DormitoryPage.ets`、`CampusDataService.ets`、`WebvpnConstants.ets`，确认新代码无硬编码中文用户文案、i18n 中英成对、日志无 Cookie/凭据明文
- [X] T018 静态检查与构建自检：运行 `arkts_check`（本次改动文件）与 `devecocli build`（timeout ≥ 600000ms，同一时刻仅一条构建流水线），修复本次改动引入的 error
- [X] T019 高危文件回归自检：针对 `CampusDataService.ets` 与 `Index.ets`，按 `tsinghua-auth` 清单核对会话复位（含新标志）、登录门控/Tab 分发、既有 `fetchGrades()` 调用方（AgentTools）与学习资料 WebView 预览 Cookie 行为未被破坏
- [X] T020 评审：派发 `reviewer` 子 Agent 对本次改动做只读评审，逐条处理「阻断」级问题并重新自检

---

## Phase 7: Verification

<!-- verification_scope: build-only -->

**Purpose**: Build, deploy, and (optionally) UI-verify the implemented feature

- [ ] T021 Build project and fix any compilation errors (invoke `devecocli build`; iterate fix → build until success)
- [ ] T022 Deploy application to device/emulator (invoke `devecocli run --skip-build`)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: 无依赖，可立即开始（T001、T002 并行）
- **Foundational (Phase 2)**: 依赖 Setup；T003–T005 互相独立可并行；T006、T007 可与 T003–T005 并行；全部完成后才能进入用户故事
- **User Stories (Phase 3–5)**: 全部依赖 Foundational；US1 → US2 → US3 顺序执行（彼此独立，可按优先级逐个交付）
- **Polish (Phase 6)**: 依赖所有用户故事完成
- **Verification (Phase 7)**: 依赖 Polish 完成（由独立验证会话执行；实现会话仅做 T018 自检）

### User Story Dependencies

- **User Story 1 (P1)**: 依赖 T001（weather 词条）、T003（WeatherService 详情）、T007（BackOwner.HOME）；无其它故事依赖
- **User Story 2 (P2)**: 依赖 T001（grades 切换词条）、T004（fetchGrades(graduate)）；与 US1 独立
- **User Story 3 (P3)**: 依赖 T001（dormitory 词条）、T002（健康常量）、T005（会话方法）、T006（WebViewer Cookie 开关）；与 US1/US2 独立

### Within Each User Story

- 服务层能力（Phase 2）先于页面接入
- US1：T008/T009 可并行 → T010 汇总
- US2：T011 → T012 同文件串行
- US3：T013 → T014 同文件串行

### Parallel Opportunities

- T001 与 T002 并行（不同文件）
- T003 / T004 / T005 / T006 / T007（T004 与 T005 同文件 `CampusDataService.ets`，须串行）可在 Phase 2 并行
- T008 与 T009 并行（不同文件）
- T015 与 T016 并行（不同文档）

---

## Parallel Example: User Story 1

```text
# Setup 可并行：
Task: "T001 在 utils/I18n.ets 新增 weather/grades/dormitory 词条"
Task: "T002 在 services/WebvpnConstants.ets 新增宿舍健康常量"

# US1 可并行：
Task: "T008 新建 pages/WeatherDetailPage.ets"
Task: "T009 修改 components/Ui.ets ScreenHeader 副标题点击回调"

# Polish 文档可并行：
Task: "T015 更新 docs/RN-FEATURE-SYNC.md"
Task: "T016 更新 harmony/specs/INDEX.md 与 harmony/DEVELOPMENT.md"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. 完成 Phase 1 Setup 与 Phase 2 Foundational
2. 完成 Phase 3 User Story 1（WeatherDetailPage + 首页入口）
3. **STOP and VALIDATE**：真实/演示模式天气详情与返回链路自测
4. 再进入 US2、US3

### Incremental Delivery

1. Setup + Foundational → 服务层与返回分发就绪
2. US1 → 天气详情可用（MVP）
3. US2 → 研究生成绩切换可用
4. US3 → 健康打卡/报修入口可用
5. Polish → 文档、审计、静态检查、构建自检、回归自检、评审
6. Verification → 由独立验证会话执行构建/部署/验收

---

## Notes

- [P] 任务 = 不同文件且无未完成依赖
- [Story] 标签用于追溯用户故事
- `CampusDataService.ets` 的 T004 与 T005 同文件，必须串行；`GradesPage.ets`（T011–T012）与 `DormitoryPage.ets`（T013–T014）同文件串行
- 实现会话不执行 Phase 7 Verification；完成 Phase 6 自检后汇报，正式验证交独立验证会话
- `CampusDataService.ets` 与 `Index.ets` 为高危文件，改动后必须完成 T019 回归自检
