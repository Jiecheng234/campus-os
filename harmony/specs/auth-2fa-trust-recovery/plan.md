# Implementation Plan: 认证 2FA / 信任设备 / 校园数据加载静默失败修复

**Input**: Feature specification from `harmony/specs/auth-2fa-trust-recovery/spec.md`

## Summary

在现有认证分层（`LoginPage → SessionManager → TsinghuaAuthService → HttpClient/CookieManager → SecureStorage`）内做增量修复，不引入 MVVM 迁移、不改 RN 侧、不改存储 schema。核心是四件事：把信任设备登记改为"仅勾选信任才调用 + 解析结果 + 失败不落盘"；把校园门户/学习系统内的二次认证从"直接失败被吞掉"改为"复用登录页 2FA 视图续最多 1 轮"；把 TOTP 与普通验证码的请求动作分开并按 UI 当前方式显式传入；把 2FA 判定收敛为唯一中文标记。新增一个纯函数模块承载判定、动作选择与响应分类，并接入启动自测。

## Technical Context

**Language/Version**: ArkTS（HarmonyOS SDK，沿用工程现有 compileSdk / targetSdk 配置）  
**Primary Dependencies**: ArkUI、`@kit.NetworkKit`（RCP）、`@kit.AssetStoreKit`、`@kit.PerformanceAnalysisKit`（hilog）  
**State Management**: 沿用工程现有状态管理（V1 `@State`/`@StorageLink` 与全局 `StateManager`/`AuthManager`），不迁移 V2  
**Storage**: `SecureStorage`（Asset Store Kit，凭证序列化格式不变）、`PreferencesStorage`（自动登录标记不变）；本期不新增指纹独立存储  
**Testing**: `Phase4SelfTest` 启动期纯函数断言 + `devecocli build` + 真机日志/截图走查；瞬时 2FA 不作为 `verify_ui` 判据  
**Target Platform**: HarmonyOS 手机（HUAWEI Mate 80 Pro Max，bundleName `com.campusos.app`）  
**Project Type**: 移动应用（现有单工程结构）  
**Performance Goals**: 不新增认证网络请求；仅在服务端确实要求时增加最多 1 轮 2FA；登录主链无额外轮询  
**Constraints**: 认证步骤严格串行；callback/SSO ticket 只消费一次；saveFinger 必须在 follow redirectUrl 之前；服务端信任名额为外部限制；日志不得含密码/密文/Cookie/ticket/完整 callback；ArkTS 严格模式  
**Scale/Scope**: 单用户认证流程；改动集中在认证服务、会话门面、登录页、i18n 与启动自测

## Project Structure

### Documentation (this feature)

```text
harmony/specs/auth-2fa-trust-recovery/
├── feature.json
├── spec.md
├── plan.md
└── tasks.md
```

### Source Code (repository root)

```text
entry/src/main/ets/
├── pages/
│   ├── LoginPage.ets                 # 修改：二轮 2FA 视图复用、验证错误留在 2FA 视图、警告 Toast、显式传递方法
│   └── AuthState.ets                 # 不修改：现有 2FA 视图状态字段已够用
├── services/auth/
│   ├── TsinghuaAuthService.ets       # 修改：信任门控/结果解析/二轮 2FA/动作选择/判定收敛
│   ├── SessionManager.ets            # 修改：verify2FACode 透传方法、TWO_FACTOR 分支不判失败
│   └── AuthGuards.ets                # 新增：纯函数（2FA 判定、动作选择、响应分类、验证响应解析）
├── state/
│   └── AuthManager.ets               # 不修改：沿用 require2FA/loginSuccess/loginFailed
├── storage/
│   └── SecureStorage.ets             # 不修改：沿用 saveCredentials/getCredentials
├── utils/
│   ├── I18n.ets                      # 修改：新增警告与二轮 2FA 提示文案（zh/en）
│   └── Phase4SelfTest.ets            # 修改：接入 AuthGuards 纯函数断言
└── domain/
    └── AuthTypes.ets                 # 不修改：凭证模型不变
```

**Structure Decision**: 沿用现有工程架构（`pages/` + `services/` + `state/` + `storage/` + `utils/`），不新增 `viewmodel/`、不迁移 MVVM。新增文件仅 `services/auth/AuthGuards.ets` 一个，用于把可测试的纯逻辑从高危认证服务中隔离出来；其余均为既有文件内聚修改。

## Complexity Tracking

无架构级违规。沿用既有分层与单例模式；新增 1 个纯函数文件换取可测试性，未引入额外服务、页面或存储层。

## Research & Decisions

### R1 信任设备登记必须门控并解析结果

- **Decision**: 信任设备登记只在用户勾选"信任此设备"时发起；响应按 JSON 解析，只有服务端明确成功才记成功。失败分为"名额上限"与"其他失败"，失败不中断认证。
- **Rationale**: 事故中服务端返回 `result=error`（名额上限），客户端仍记成功并继续，导致重进仍要 2FA。门控同时避免不勾选用户白白消耗名额。
- **Alternatives considered**: 保持"始终调用"只加日志；被否，因为违背产品语义且继续消耗名额。把登记失败当登录失败；被否，因为违反既有文档"saveFinger 失败不中断认证"。

### R2 信任登记失败时不落盘凭证

- **Decision**: 勾选信任且登记成功才持久化凭证；勾选信任但登记失败、或未勾选信任，均不写 ASSET。未勾选信任的既有行为保持不变。
- **Rationale**: 用户勾选"信任此设备"的预期是"下次免 2FA"。服务端未登记成功时仍落盘，会让用户误以为已信任，并产生"自动登录仍要 2FA"的隐性缺陷。用户已明确选择"名额满时不落盘"。
- **Alternatives considered**: 先落盘再提示；被否，与用户确认的产品语义冲突。

### R3 二轮 2FA 复用现有登录页视图，不引入弹窗

- **Decision**: 校园门户漫游或学习系统激活内出现 2FA 时，认证服务返回 `TWO_FACTOR` 结果并携带阶段提示码；`LoginPage` 继续停留在现有 2FA 视图，用户再次输入验证码后调用同一验证入口续链。最多续 1 轮。该规则同时覆盖两条入口：主登录本身未触发 2FA、但后半段首次遇到 2FA；以及主 2FA 通过后后半段再次遇到 2FA。
- **Rationale**: 现有登录页已有完整 2FA 视图与方式选择，复用可最小化 UI 改动并保持交互一致；用户已确认此方案。两条入口共用同一状态机，避免只修其中一条而留下同类静默失败。
- **Alternatives considered**: 使用 `TwoFactorHandler` 注入弹窗；被否，当前处理器只有空壳签名，改造成本高且新增 UI 形态。放弃二轮只给警告（A 方案）；被否，用户选择对齐 RN 的续链能力。

### R4 二轮 2FA 的续链采用"完成后半段"而非重跑完整登录

- **Decision**: 把"从登录成功页提取 callback 并完成漫游"与"从登录成功页提取 ticket 并完成学习系统激活"拆成可复用的完成步骤；二轮验证码通过后，从验证响应提供的重定向页直接完成后半段，不重新执行完整登录。
- **Rationale**: 认证链中的 callback/SSO ticket 只能消费一次；重跑完整登录会清会话并重复消费 ticket，风险高。RN 的 `performTwoFactor` 也是返回重定向页后由漫游逻辑继续后半段。
- **Alternatives considered**: 二轮验证后重新调用完整登录；被否，会清 Cookie、重复消费一次性 ticket，且可能再次触发 2FA。

### R5 二轮 2FA 上限为 1 轮，超限转为可读警告

- **Decision**: 同一登录流程记录已续轮次；第二次再次出现 2FA 时不再返回 `TWO_FACTOR`，而是返回认证成功 + 警告码，提示校园数据未加载及处理建议。
- **Rationale**: 避免服务端持续要求 2FA 时形成弹窗死循环；同时满足"不得静默无数据"。
- **Alternatives considered**: 无限续链；被否，存在死循环与用户体验风险。直接判登录失败；被否，用户已完成主认证，失败会让用户重走全链。

### R6 用户可见警告采用稳定警告码 + UI 本地化

- **Decision**: 服务层只返回稳定警告码（如 `trust_device_quota_full`、`trust_device_failed`、`info_roam_unavailable`、`learn_unavailable`、`two_factor_reappeared`）与二轮提示码；`LoginPage` 通过 i18n 映射为中文/英文 Toast。服务层不新增硬编码中文文案。
- **Rationale**: 遵守项目 i18n 规范；避免服务层文案与页面语言不一致；便于日志与验证按码断言。
- **Alternatives considered**: 直接返回中文消息；被否，违反"服务层禁止硬编码中文字面量"的项目纪律。

### R7 TOTP 动作与验证方法显式绑定

- **Decision**: 验证动作由所选方式决定（TOTP 用 `VERITY_TOTP_CODE`，微信/短信用 `VERITY_CODE`）；`verify2FACode` 增加可选方式参数，登录页每次验证显式传入当前选择；发送验证码仍会记录方式，但不再作为唯一来源。
- **Rationale**: 修复"UI 默认微信、服务层默认短信、未点发送就验证"导致的方式错配；TOTP 动作与 RN 对齐。
- **Alternatives considered**: 仅把服务层默认值从 `mobile` 改为 `wechat`；被否，仍无法覆盖用户切换方式后直接验证的场景。

### R8 2FA 判定只用中文标记

- **Decision**: 抽出统一的"是否二次认证页"纯函数，只检查中文标记"二次认证"；登录主流程、漫游、学习激活、校园卡漫游全部使用该函数，移除 URL 字符串判定。
- **Rationale**: 项目文档明确要求只用中文标记；成功页脚本可能包含二次认证地址字符串，URL 判定会误弹 2FA。
- **Alternatives considered**: 保留 URL 判定但加白名单；被否，规则复杂且无必要。

### R9 纯函数自测接入启动自检

- **Decision**: 新增 `AuthGuards.ets` 承载 2FA 判定、动作选择、信任登记响应分类、验证响应解析；`Phase4SelfTest` 增加对应断言。自测不发起网络请求。
- **Rationale**: 工程无独立测试框架，启动自测是既有可执行验证通道；纯函数可在无账号/无网络环境下稳定回归。
- **Alternatives considered**: 引入单元测试框架；被否，超出本期范围且改动工程配置。仅靠真机日志回放；被否，用户选择纯函数自测。

### R10 不使用 TwoFactorHandler，不纳入指纹单独持久化

- **Decision**: 保留现有 `TwoFactorHandler` 定义但不注入、不使用（二轮 2FA 由登录页视图承载）；本期不新增指纹独立存储。
- **Rationale**: 用户选择复用现有视图；指纹独立持久化会影响存储 schema 与迁移，风险高于本期收益，用户已确认暂不纳入。
- **Alternatives considered**: 删除 `TwoFactorHandler`；被否，属于无关清理，增加评审面。本期实现 P2；被否，用户明确暂不纳入。

### R11 后台会话恢复中的 2FA 不弹 UI

- **Decision**: `withSessionRecovery` 触发的完整重登录若返回 `TWO_FACTOR`，仍按恢复失败处理，不向 UI 注入二轮 2FA。二轮 2FA 只服务前台登录/验证链。
- **Rationale**: 后台恢复没有登录页上下文；强行弹 2FA 会打断用户当前操作，且与现有 `ensureFullReLogin` 的失败语义冲突。
- **Alternatives considered**: 全局广播 2FA 事件；被否，改动面大且不在本期需求内。

## Data Model

### 认证结果

| 字段 | 类型 | 说明 |
|---|---|---|
| `type` | `LoginResultType` | `success` / `two_factor` / `error` |
| `message` | `string` | 既有可读消息（仅用于错误/成功兜底） |
| `hintCode` | `string` | 新增：二轮 2FA 提示码，由 UI 映射 i18n |
| `warnings` | `string[]` | 新增：稳定警告码集合，由 UI 映射 Toast |
| `twoFactorRound` | `number` | 新增：本次登录已弹出的 2FA 轮次数（0 = 无；首次弹出 = 1；续链 = 2）。主登录未触发、后半段首次触发时也记 1 |
| `trace` | `string[]` | 既有诊断追踪，新增信任登记分类与续链阶段 |

### 信任登记结果

| 值 | 含义 | 后续动作 |
|---|---|---|
| `SUCCESS` | 服务端明确成功 | 允许凭证落盘（若勾选信任） |
| `QUOTA_FULL` | 服务端提示信任浏览器数量上限 | 不落盘；返回 `trust_device_quota_full` 警告 |
| `FAILED` | 非 JSON、HTTP 异常、其他错误结果 | 不落盘；返回 `trust_device_failed` 警告 |
| `NOT_ATTEMPTED` | 未勾选信任或缺少凭证 | 不落盘；不产生信任相关警告 |

### 二次认证阶段状态

| 字段 | 取值 | 说明 |
|---|---|---|
| `pendingStage` | `MAIN` / `ROAM` / `LEARN` | 当前等待验证码的阶段 |
| `secondaryRoundUsed` | `boolean` | 是否已使用唯一一次续链机会 |
| `twoFactorMethod` | `wechat` / `mobile` / `totp` | 最近一次发送或本次验证所选择的方式 |
| `trustDevice` | `boolean` | 本次登录的信任决定（由 UI 传入，缺省沿用设置） |
| `cachedCredentials` | 凭证对象 | 既有字段，二轮续链复用 |

### 状态转移

| 起点 | 事件 | 终点 | 结果 |
|---|---|---|---|
| 主登录 POST | 无二次认证标记 | 后半段建立会话 | 成功 / 带警告成功 |
| 主登录 POST | 含二次认证标记 | 等待主 2FA | `TWO_FACTOR`，轮次 1 |
| 主 2FA 验证成功 | 勾选信任 | 信任登记 | 成功则落盘；失败则不落盘并带警告 |
| 主 2FA 验证成功 | 未勾选信任 | 后半段建立会话 | 不登记、不落盘 |
| 后半段（门户/学习） | 出现二次认证且未续链 | 等待续链 2FA | `TWO_FACTOR`，轮次 2，标记 `secondaryRoundUsed` |
| 续链 2FA 验证成功 | 完成后半段 | 成功 / 带警告成功 | 清除待验证阶段 |
| 后半段（门户/学习） | 再次出现二次认证且已续链 | 不再弹窗 | 成功 + `two_factor_reappeared` 警告 |
| 任意验证 | 验证码错误/过期 | 等待重试 | `ERROR` 或停留在 2FA 视图，不消耗续链次数 |

### 凭证落盘规则

| 信任开关 | 信任登记结果 | 是否落盘 |
|---|---|---|
| 未勾选 | 未发起 | 否 |
| 勾选 | `SUCCESS` | 是 |
| 勾选 | `QUOTA_FULL` / `FAILED` | 否 |
| 勾选 | `NOT_ATTEMPTED`（缺少凭证等异常） | 否，并记录追踪 |

## Contracts & Interfaces

### 认证服务入口

- `login(credentials: CampusCredentials, trustDevice?: boolean): Promise<LoginResult>`
  - 缺省信任值沿用实例上一次设置（初始 `true`），保持既有调用零改动。
  - 主 2FA 返回 `TWO_FACTOR` 且 `twoFactorRound = 1`。
  - 后半段遇 2FA 返回 `TWO_FACTOR` 且 `twoFactorRound = 2`，并设置 `pendingStage`。
  - 后半段最终失败或续链超限返回 `SUCCESS` + `warnings`，不返回空数据式成功。
- `verify2FACode(code: string, method?: string): Promise<LoginResult>`
  - `method` 存在时更新本次验证方式；动作由方法决定。
  - 主 2FA 验证成功后执行信任登记（若勾选）、凭证落盘（仅成功时）、后半段建立会话。
  - 续链阶段验证成功后从重定向页继续对应后半段；不再重新发起完整登录。
  - 返回 `TWO_FACTOR` 表示需要下一轮；返回 `SUCCESS` 时可携带 `warnings`。
- `send2FACode(method: string): Promise<boolean>`
  - 保持既有行为，记录当前方式；不改变验证动作的最终来源（验证时仍显式传参）。

### 会话门面

- `SessionManager.verify2FACode(code: string, method?: string): Promise<LoginResult>`
  - 透传方式参数。
  - 结果分支：`SUCCESS` → 复位瞬态态 + `AuthManager.loginSuccess()`；`TWO_FACTOR` → `AuthManager.require2FA([])`，不得走 `loginFailed`；`ERROR` → `AuthManager.loginFailed(message)`。
- `SessionManager.login(studentId, password, trustDevice?)`
  - 保持现有指纹复用与信任缺省逻辑；不新增网络请求。

### 纯函数契约（新增 `AuthGuards.ets`）

- `isTwoFactorRequiredPage(html: string): boolean`
  - 仅当页面包含中文"二次认证"标记时返回 `true`。
- `resolveTwoFactorAction(method: string): string`
  - `totp` → TOTP 专用动作；其他（含空值/未知值）→ 普通验证码动作。
- `classifyTrustDeviceResponse(rawBody: string): TrustDeviceOutcome`
  - 解析 JSON；成功 → `SUCCESS`；错误消息含"上限" → `QUOTA_FULL`；解析失败/其他 → `FAILED`。
- `parseTwoFactorVerifyResponse(rawBody: string): TwoFactorVerifyOutcome`
  - 返回是否成功、可读消息（仅用于日志/兜底）、重定向地址是否存在；替代对响应体的子串匹配。
- 以上函数不得依赖网络、存储、全局状态，供启动自测直接调用。

### 外部响应契约

- 信任设备登记响应：包含 `result`（成功/错误）、`msg`（失败原因）、`object`（通常为空）。
- 二次认证验证响应：包含 `result`、`msg`、`object.redirectUrl`；成功时必须能取得重定向地址。
- 登录成功页：包含既有成功标记"登录成功。正在重定向到"与第一个 callback 链接；callback 只消费一次。

### UI 契约

- `LoginPage.handleLogin`
  - `SUCCESS`：进入主页；若 `warnings` 非空，按码映射为可读 Toast（优先展示警告，其次成功消息）。
  - `TWO_FACTOR`：进入 2FA 视图，设置方式列表与当前方式。
- `LoginPage.handleVerify`
  - 每次提交显式传入 `auth.selectedMethod`。
  - `TWO_FACTOR`：继续停留在 2FA 视图，按 `hintCode` 展示阶段提示，清空验证码输入，不进入主页、不判失败。
  - `SUCCESS`：进入主页；`warnings` 非空时展示警告 Toast。
  - `ERROR`：停留在 2FA 视图并在视图内展示错误消息（复用 `auth.error`），允许重试；不得退回账号密码表单，避免丢失待验证上下文。仅在 2FA 尚未开始的主登录失败时才显示账号密码表单错误。
- `LoginPage.aboutToAppear`
  - 自动登录遇 2FA 的入口保持现状；二轮 2FA 只经 `handleVerify` 返回结果驱动。

### 日志与追踪契约

- 成功：`trust_device_ok`。
- 失败：`trust_device_fail:quota_full` / `trust_device_fail:parse_error` / `trust_device_fail:http_error` / `trust_device_fail:<sanitized>`。
- 二轮：`2fa_secondary_roam`、`2fa_secondary_learn`、`2fa_secondary_resume_roam`、`2fa_secondary_resume_learn`、`2fa_round_exhausted`。
- 后半段：沿用既有 `info_roam_ok` / `info_roam_fail` / `learn_activated` / `learn_fail` 并补充警告码。
- 禁止输出密码、SM2 密文、Cookie、ticket、完整 callback 地址；服务端 `msg` 仅记录分类或截断后的安全片段。
