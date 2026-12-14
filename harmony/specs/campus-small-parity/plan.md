# Implementation Plan: 校园小缺口补齐（天气详情 / 研究生成绩 / 健康打卡入口）

**Input**: Feature specification from `harmony/specs/campus-small-parity/spec.md`

## Summary

在既有 ArkTS 分层（页面 → state/服务 → 网络）内补齐三项 RN 用户可见能力：

1. 扩展 `WeatherService` 提供天气详情数据（Open-Meteo 全字段，3 天预报），新增全屏子组件 `WeatherDetailPage`，首页头部天气副标题可点击进入；演示模式使用内置示例且零请求。
2. 扩展 `CampusDataService.fetchGrades(graduate)`：按学段选择漫游 yyfwid、请求 URL 与表格列位，保持既有 GPA 口径；`GradesPage` 增加本科/研究生分段切换与请求竞态保护。
3. 新增宿舍健康子系统常量与 id-roam 会话能力；`DormitoryPage` 增加「健康打卡 / 报修」入口卡片，经可选 webvpn Cookie 同步的 `WebViewerPage` 打开官方页面；演示模式拦截为零请求。

不新增第三方依赖、不引入路由栈（沿用子视图 + `BackDispatcher` 模式）、不改动认证主链路。

## Technical Context

**Language/Version**: ArkTS（HarmonyOS API 24，DevEco Studio 6.1.1）
**Primary Dependencies**: 既有 `@kit.RemoteCommunicationKit`（rcp）、`@kit.ArkWeb`（WebView/Cookie）、项目内 `I18n` / `Theme` / `Ui` / `BackDispatcher` / `SessionManager` / `CampusDataService` / `TsinghuaAuthService`
**State Management**: 沿用项目既有 V1（`@Component` + `@State` / `@Prop` / `@StorageLink('locale')` + `@Watch`）
**Storage**: 无新增持久化；天气详情为模块级内存缓存（TTL 30 分钟，手动刷新强制）
**Testing**: 实现会话自检 `arkts_check` + `devecocli build`；正式验证由后续 `spec-verify` 会话执行
**Target Platform**: HarmonyOS（ArkTS 原生应用）
**Project Type**: mobile-app（单一 `entry` 模块）
**Performance Goals**: 天气详情首屏命中 30 分钟缓存即时渲染；成绩切换单次请求，旧响应丢弃；健康入口会话建立期间防重复点击
**Constraints**: 演示模式零网络请求；服务层新增能力不返回硬编码中文；i18n 中英成对；`../src`、`../android` 只读不修改
**Scale/Scope**: 新增 1 个页面组件；修改 10 个既有文件（服务 3、页面 4、组件 1、状态 1、i18n 1）

## Project Structure

### Documentation (this feature)

```text
harmony/specs/campus-small-parity/
├── feature.json
├── spec.md              # 需求规格
├── plan.md              # 本文件
└── tasks.md             # 任务拆解
```

### Source Code (repository root)

```text
harmony/entry/src/main/ets/
├── pages/
│   ├── WeatherDetailPage.ets            # 新建：天气详情全屏子视图
│   ├── HomePage.ets                     # 改：天气副标题可点击 + 详情子视图 + 返回分发 + 演示零请求
│   ├── GradesPage.ets                   # 改：本科/研究生分段切换 + 竞态保护 + 演示双学段 mock
│   ├── Index.ets                        # 改：activeBackOwner 首页归属 Home
│   ├── campus/
│   │   └── DormitoryPage.ets            # 改：健康打卡/报修入口 + 会话准备 + WebView 子视图 + 返回
│   └── learning/
│       └── WebViewerPage.ets            # 改：可选 webvpn Cookie 同步开关
├── components/
│   └── Ui.ets                           # 改：ScreenHeader 可选副标题点击回调
├── services/
│   ├── WebvpnConstants.ets              # 改：宿舍健康 URL / yyfwid 常量
│   └── campus/
│       ├── WeatherService.ets           # 改：天气详情模型/请求/派生/演示数据/i18n 键映射
│       └── CampusDataService.ets        # 改：fetchGrades(graduate)、分学段 roam、健康会话、复位
├── state/
│   └── BackDispatcher.ets               # 改：BackOwner 增加 HOME
└── utils/
    └── I18n.ets                         # 改：weather.* / home.weatherDetails / grades 切换 / 宿舍健康词条
```

**Structure Decision**: 沿用现有项目架构（Light/MVVM 混合的单 `entry` 结构：`pages/` 组装 UI、`services/` 承担网络与解析、`state/` 承担会话/返回分发、`utils/I18n.ets` 为唯一词典）。不新建目录层级；天气详情作为 `pages/` 下独立组件文件，遵循既有 "Tab 集线页 + 子视图状态机 + BackDispatcher" 导航范式。

## Complexity Tracking

无宪法违规项。

## Research & Decisions

### D-001 天气详情服务：独立详情请求与缓存，不改首页既有请求
`WeatherService` 现有 `fetchHomeWeather` 仅请求首页精简字段并带 30 分钟缓存，为不改变首页行为与缓存语义，新增 `fetchWeatherDetail(forceRefresh)` 使用 RN 对齐的完整 Open-Meteo 参数（`current` / `hourly` / `daily` 全字段、`forecast_days=3`、`timezone=Asia/Shanghai`），带独立 30 分钟模块缓存。派生计算对齐 RN：`currentHourlyIndex` 按 `hourly.time` 与 `current.time` 前 13 位匹配；短时降水概率取当前小时起 3 小时最大值，若当前降水 > 0 则并入 100；`precipitationProbability = shortTerm ?? dailyMax`；`uvIndex = daily.uv_index_max[0]`；`windSpeed = current.wind_speed_10m ?? daily.wind_speed_10m_max[0]`。

### D-002 天气条件与建议：服务层返回 i18n 键，页面本地化
服务层禁止硬编码中文。新增 `weatherConditionKey(code)` 返回 `weather.cond.*` 键（12 档映射，未知回退 `weather.cond.unknown`）；新增 `buildWeatherAdviceKeys(data)` 按 RN 规则顺序（降雨 → 热 → 冷 → 强 UV → 大风 → 兜底）生成至多 3 个 `weather.advice.*` 键。既有 `describeWeatherCode` / `buildWeatherSubtitle`（首页历史实现）保持不变，避免影响首页既有文案与调用方。

### D-003 天气详情页展示与状态
`WeatherDetailPage`（`@Component`，入参 `onBack`）按 RN `WeatherDetailScreen` 结构实现：头部（标题 + 刷新/加载中转圈）、首屏 loading / 错误 StateBlock + 重试、当前天气卡、横向滚动逐小时（当前小时起最多 12 项）、逐日列表（今天/明天/周几 + 温度范围 + 当日最高降水概率，附解释提示）、2×2 出行指标、页脚来源。已有数据时刷新失败保留旧内容（仅日志）。请求用递增序号防竞态；加载中忽略重复刷新。时间格式化改为字符串解析（`updatedAt` 取 `HH:mm`，解析失败回退「刚刚更新」；小时取 `HH:mm` 且首项显示「现在」；日标签用 `new Date(y, m-1, d).getDay()` 避开 UTC 跨日）。

### D-004 天气入口与返回分发
首页 `ScreenHeader` 增加可选 `onSubtitleClick` 回调（默认空操作，不影响其它页面）；`HomePage` 将副标题设为 `buildWeatherSubtitle(w) + ' · ' + tr('home.weatherDetails')` 并绑定打开详情。`HomePage.build()` 根部分支切换 `WeatherDetailPage` 全屏子视图（与 `LearningPage` 一致）。`BackDispatcher.BackOwner` 增加 `HOME`，`Index.activeBackOwner()` 在 `currentIndex === 0` 返回 `BackOwner.HOME`；`HomePage` 用 `@Watch` 在详情打开时 push 返回处理器、关闭/销毁时 remove。

### D-005 演示模式零请求
- 首页：`loadWeather()` 在 `!isRealMode()` 时直接使用内置示例 `HomeWeather` 生成副标题，不调用 `fetchHomeWeather`。
- 天气详情：`WeatherDetailPage` 在演示模式直接装载 `buildDemoWeatherDetail()`，不请求网络；刷新按钮在演示模式仅重装示例。
- 成绩：既有演示模式 mock 扩展为本科生/研究生两套本地示例，切换不请求。
- 宿舍健康入口：演示模式点击仅 toast `campus.dormitory.healthDemo`，不 roam、不进入 WebView。

### D-006 研究生成绩：分学段漫游、URL 与列位
`fetchGrades(graduate: boolean = false)`（默认参数保持 `AgentTools.get_grades` 等既有调用方不变）：
- 漫游：本科 `B7EF0ADF9406335AD7905B30CD7B49B1`；研究生 `E35232808C08C8C5F199F13BF6B7F5D0`；`gradesRoamEnsured` 拆分为 `gradesRoamEnsured` 与 `gradesYjsRoamEnsured` 两个标志，`resetSessionState()` 同时复位。
- URL：本科 `SCHEDULE_BASE + '/cj.cjCjbAll.do?m=bks_cjdcx&cjdlx=zw&flag=di1'`；研究生 `SCHEDULE_BASE + '/cj.cjCjbAll.do?m=yjs_cjdcx&cjdlx=zw'`。
- 解析：课名 3 / 学分 5；成绩与绩点、学期：本科 7/9/11（行长度守卫 >= 12），研究生 9/11/13（守卫 >= 14）；绩点空串 → NaN 语义不变；GPA 汇总循环与错误判定保持不变。
- 日志：`GRADES` 行增加 `graduate` 标记，不记录任何凭据。

### D-007 成绩页本科/研究生切换
`GradesPage` 在 `DetailHeader` 下方渲染分段控件（样式对齐既有 `SegmentTabs` pill）：`campus.grades.tabUndergrad` / `campus.grades.tabGraduate`。新增 `@State graduate: boolean = false`；切换即重载（真实模式调用 `fetchGrades(this.graduate)`，演示模式切换对应当前学段的 mock 列表并重算分组/GPA）。`requestSeq` 递增，响应返回时序号不匹配则丢弃；loading 中禁用重复切换请求（或允许切换但由序号兜底）；错误重试沿用当前学段；GPA 总览继续使用服务端 `report.gpa`，副标题统计沿用 `report.allCredit/totalCredit`。

### D-008 宿舍健康入口：常量、会话与 WebView Cookie
- 常量集中在 `WebvpnConstants.ets`：`DORM_HEALTH_YYFWID = '0a993de7e533cd43a594459abdcab27d/0'`；`DORM_HEALTH_URL = 'https://webvpn.tsinghua.edu.cn/https/77726476706e69737468656265737421fdb94c852f3f6555301c9aa596522b20e7a45e0b22fda391/weixin/weixin_user_authenticate.aspx'`（注意 `/https/`）。
- `CampusDataService.ensureDormHealthWebSession(force: boolean = false)`：若 `dormHealthSessionEnsured && !force` 直接返回；否则 `SessionManager.getAuthService().roamIdSubsystem(DORM_HEALTH_YYFWID)` 成功后置位；失败抛出由页面处理。`resetSessionState()` 复位该标志。
- `WebViewerPage` 增加 `includeWebvpnCookies: boolean = false`；`onControllerAttached` 与 `retryLoad` 中统一调用私有 `syncCookies()`：始终 `syncLearnCookiesForWebView()`，当开关为真时额外 `syncWebvpnCookiesForWebView()`。默认 false 保持学习资料预览行为不变。

### D-009 宿舍页入口形态与失败降级
`DormitoryPage` 电费视图在缴费记录后、去充值按钮前新增可点击卡片入口（标题 `campus.dormitory.healthEntry`、副标题 `campus.dormitory.healthEntrySub`、右侧 `›`；`healthOpening` 时显示加载转圈）。点击逻辑：`!isReal` → toast `campus.dormitory.healthDemo`；`healthOpening` → 忽略；否则置位并 `await ensureDormHealthWebSession()`；成功 → `showHealthWeb = true`；失败 → `this.getUIContext().showAlertDialog`（标题 `campus.dormitory.healthSessionFailed`、正文 `campus.dormitory.healthSessionFailedMsg`、`primaryButton` 取消、`secondaryButton` 继续进入并打开 WebView）。`build()` 根部分支在 `showHealthWeb` 时渲染 `WebViewerPage({ url: DORM_HEALTH_URL, title, includeWebvpnCookies: true, onBack })`（其自带 SafeTop）；`@Watch` 在打开期间向 `BackDispatcher`（`BackOwner.CAMPUS`）push 返回处理器，返回即关闭 WebView，`aboutToDisappear` 移除。`campus.dormitory.subtitle` 同步更新为「电费 · 洗衣机 · 健康打卡」。

## Data Model

### WeatherService 新增类型（`services/campus/WeatherService.ets`）

| 类型 | 字段（`= 默认值`，数值缺失用 `NaN`） |
|---|---|
| `WeatherHourPoint` | `time: string`；`temperature / apparent / weatherCode / precipProbability / precipitation / uvIndex / windSpeed / humidity: number = NaN` |
| `WeatherDayPoint` | `date: string`；`weatherCode / tempMin / tempMax / precipProbabilityMax / uvIndexMax / windSpeedMax: number = NaN` |
| `WeatherDetailData` | `updatedAt: string`；`temperature / apparent / tempMin / tempMax / weatherCode / shortTermPrecipProbability / dailyPrecipProbabilityMax / precipProbability / precipitation / uvIndex / windSpeed / windGusts / humidity: number = NaN`；`conditionKey: string`；`hourly: WeatherHourPoint[]`；`daily: WeatherDayPoint[]`；`adviceKeys: string[]` |

`weatherConditionKey(code: number): string` 返回 i18n 键；`buildWeatherAdviceKeys(d: WeatherDetailData): string[]` 返回至多 3 个 i18n 键；`upcomingHourly(items: WeatherHourPoint[]): WeatherHourPoint[]` 返回从当前小时起最多 12 项；`fetchWeatherDetail(forceRefresh: boolean): Promise<WeatherDetailData>`；`buildDemoWeatherDetail(): WeatherDetailData`；`buildDemoHomeWeather(): HomeWeather`。

### 成绩（沿用 `GradeReport` / `CampusGrade`，`services/campus/CampusDataService.ets`）

- `CampusGrade`：`name / credit / grade / point / semester` 不变；`GradeReport`：`courses / gpa / totalCredit / allCredit` 不变。
- `fetchGrades(graduate: boolean = false): Promise<GradeReport>`。

### 宿舍健康常量（`services/WebvpnConstants.ets`）

- `DORM_HEALTH_YYFWID: string`
- `DORM_HEALTH_URL: string`

## Contracts & Interfaces

### WeatherService（改）

- `fetchWeatherDetail(forceRefresh: boolean): Promise<WeatherDetailData>` —— 真实天气详情（Open-Meteo，30 分钟缓存；force 时强制请求；非 2xx 抛错）
- `weatherConditionKey(code: number): string` —— WMO 码 → `weather.cond.*`
- `buildWeatherAdviceKeys(data: WeatherDetailData): string[]` —— 出行建议键（最多 3 条）
- `upcomingHourly(items: WeatherHourPoint[]): WeatherHourPoint[]` —— 逐小时切片（最多 12 项）
- `buildDemoWeatherDetail(): WeatherDetailData` / `buildDemoHomeWeather(): HomeWeather` —— 演示数据（零请求）
- 既有 `HomeWeather` / `describeWeatherCode` / `fetchHomeWeather` / `buildWeatherSubtitle` 签名与语义保持不变

### CampusDataService（改）

- `fetchGrades(graduate: boolean = false): Promise<GradeReport>` —— 默认本科，兼容既有调用方
- `ensureDormHealthWebSession(force: boolean = false): Promise<void>` —— 宿舍健康 id-roam 会话，成功缓存标志，失败抛出
- 私有 `ensureGradesRoam(graduate: boolean)`、`gradesRoamEnsured`、`gradesYjsRoamEnsured`、`dormHealthSessionEnsured`；`resetSessionState()` 复位三者

### WebViewerPage（改）

- 新增入参 `includeWebvpnCookies: boolean = false`；`syncCookies()` 私有方法在首次加载与失败重试前同步 learn/id（始终）与 webvpn（开关为真）

### DormitoryPage（改）

- 新增状态 `showHealthWeb`（`@Watch` 管理 `BackDispatcher` 处理器）、`healthOpening`；入口点击 → `openHealthEntry()`；`build()` 根分支渲染 `WebViewerPage`

### GradesPage（改）

- 新增状态 `graduate: boolean`、`requestSeq`；分段切换控件；`loadGrades()` 传入学段；演示 mock 按学段切换

### BackDispatcher / Index（改）

- `BackOwner` 枚举增加 `HOME = 'home'`；`Index.activeBackOwner()` 在 `currentIndex === 0` 返回 `BackOwner.HOME`

### ScreenHeader（改）

- 新增可选回调 `onSubtitleClick: () => void = () => {}`，副标题 Text 绑定点击；未传入时行为不变

### I18n 新增键（`utils/I18n.ets`，zh/en 成对）

- `home.weatherDetails`（详情 / Details）
- `weather.detail.title`、`weather.location`、`weather.loading`、`weather.unavailable`、`weather.loadFailedMessage`、`weather.updatedAt`、`weather.updatedJustNow`、`weather.now`、`weather.hourly`、`weather.nextDays`、`weather.dailyHint`、`weather.metrics`、`weather.uv`、`weather.humidity`、`weather.feelsLike`、`weather.wind`、`weather.uvStrong`、`weather.uvModerate`、`weather.rainMax`、`weather.rainPending`、`weather.rainNone`、`weather.rainShortTerm`、`weather.footer`、`weather.demoHint`、`weather.weekday0..6`、`weather.cond.*`（unknown/clear/partlyCloudy/overcast/fog/drizzle/rain/heavyRain/freezingRain/snow/thunderstorm/variable）、`weather.advice.*`（rain/hot/cold/uv/wind/normal）
- `campus.grades.tabUndergrad`、`campus.grades.tabGraduate`
- `campus.dormitory.healthEntry`、`campus.dormitory.healthEntrySub`、`campus.dormitory.healthTitle`、`campus.dormitory.healthDemo`、`campus.dormitory.healthOpening`、`campus.dormitory.healthSessionFailed`、`campus.dormitory.healthSessionFailedMsg`、`campus.dormitory.healthContinue`；更新 `campus.dormitory.subtitle`
- 复用既有：`common.refresh`、`common.retry`、`status.retry`、`common.cancel`、`webviewer.*`
