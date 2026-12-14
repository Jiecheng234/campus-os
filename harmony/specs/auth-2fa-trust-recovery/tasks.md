# Tasks: 认证 2FA / 信任设备 / 校园数据加载静默失败修复

**Input**: Design documents from `harmony/specs/auth-2fa-trust-recovery/`
**Prerequisites**: plan.md (required), spec.md (required for user stories)

**Tests**: 本期按 spec FR-016 增加启动期纯函数自测，不引入独立测试框架；其余验证为构建、真机日志与人工走查。

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

## Path Conventions

- 鸿蒙工程根：`harmony/`
- 源码路径：`harmony/entry/src/main/ets/`
- SDD 产物：`harmony/specs/auth-2fa-trust-recovery/`

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: 确认改动面与基线，避免把无关改动混入认证修复

- [X] T001 [P] 读取并记录 `harmony/specs/auth-2fa-trust-recovery/spec.md` 与 `plan.md` 的验收项、改动面与信任语义，核对当前 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`、`harmony/entry/src/main/ets/services/auth/SessionManager.ets`、`harmony/entry/src/main/ets/pages/LoginPage.ets` 基线一致；本任务只读，不修改代码
- [X] T002 [P] 在 `harmony/` 工作区核对 `git status` 与最近提交，确认无认证无关的未提交改动会混入本次修复；记录当前构建与静态检查基线（不重复执行完整构建）

**Checkpoint**: 改动面与基线确认完成

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: 建立可测试的纯函数、认证结果模型、内部状态与文案；这些任务完成前，任何用户故事都无法独立验收

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [X] T003 [P] 新建 `harmony/entry/src/main/ets/services/auth/AuthGuards.ets`：导出 `TrustDeviceOutcome`、`TwoFactorVerifyOutcome`、`isTwoFactorRequiredPage`、`resolveTwoFactorAction`、`classifyTrustDeviceResponse`、`parseTwoFactorVerifyResponse`；只做纯计算，不依赖网络、存储或全局状态；信任响应分类覆盖成功、错误消息含“上限”、非 JSON、HTTP 异常占位
- [X] T004 [P] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：`LoginResult` 增加 `hintCode: string`、`warnings: string[]`、`twoFactorRound: number`；新增稳定警告码与提示码常量（信任登记名额满/失败、漫游不可用、学习系统不可用、2FA 再现、二轮提示）
- [X] T005 [P] 修改 `harmony/entry/src/main/ets/utils/I18n.ets`：新增 `login.warnTrustDeviceQuotaFull`、`login.warnTrustDeviceFailed`、`login.warnInfoRoamUnavailable`、`login.warnLearnUnavailable`、`login.warnTwoFactorReappeared`、`login.twoFactorSecondaryHint` 等词条，每个词条同时提供 `zh` 与 `en`
- [X] T006 [P] 修改 `harmony/entry/src/main/ets/utils/Phase4SelfTest.ets`：接入 `AuthGuards` 断言（中文“二次认证”标记为真、仅含 `/b/doubleAuth/login` 为假、TOTP 与微信/短信动作、信任响应四分类、验证响应成功/失败/缺重定向地址）；保持 `TestRunner` 同步契约，且不增加既有自测的失败项
- [X] T007 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：新增内部字段 `trustDevice`（统一信任决定语义）、`pendingStage`、`secondaryRoundUsed` 与 `SecondaryTwoFactorError` 类型；`login` 入参的信任决定同步写入；`resetSessionState` 清理二轮状态但保持既有 learn csrf 复位边界不变（依赖 T004）

**Checkpoint**: 纯函数、结果模型、状态与文案就绪，用户故事可开始

---

## Phase 3: User Story 1 - 勾选信任设备并完成 2FA 后，登记与数据加载都成功 (Priority: P1) 🎯 MVP

**Goal**: 仅勾选信任时登记设备；登记成功才落盘；主登录无 2FA 路径保持既有信任语义

**Independent Test**: 名额有空位时勾选信任完成 2FA，确认 `SAVE_FINGER` 成功、凭证落盘、冷启动不再要求 2FA

### Implementation for User Story 1

- [X] T008 [US1] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：在 `verify2FACode` 中仅在 `trustDevice === true` 时发起 `SAVE_FINGER_URL` 请求；未勾选时跳过并记录 `trust_device_skipped_untrusted`；调用顺序保持在 follow redirectUrl 之前
- [X] T009 [US1] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：用 `classifyTrustDeviceResponse` 解析信任登记响应；仅 `SUCCESS` 记录 `trust_device_ok`，并在该结果下允许后续凭证落盘；成功路径不得中断认证
- [X] T010 [US1] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：`verify2FACode` 的凭证落盘条件改为“勾选信任且登记成功”；`login()` 无 2FA 成功路径保持“信任才落盘、且不调用信任登记”

**Checkpoint**: User Story 1 可独立验收——名额有空位时登记成功、落盘、冷启动可跳过 2FA

---

## Phase 4: User Story 2 - 信任浏览器名额已满时，认证不中断且用户得到可读提示 (Priority: P1)

**Goal**: 名额满或登记失败时不误记成功、不落盘、不中断认证，并向 UI 返回可读警告

**Independent Test**: 名额已满时勾选信任完成 2FA，确认认证继续、出现可读提示、凭证未落盘、追踪记录失败分类

### Implementation for User Story 2

- [X] T011 [US2] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：信任登记非成功时按分类记录 `trust_device_fail:quota_full`、`trust_device_fail:failed`、`trust_device_fail:parse_error`、`trust_device_fail:http_error`；不得抛出异常中断认证
- [X] T012 [US2] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：把失败分类追加到 `LoginResult.warnings`（`trust_device_quota_full` 或 `trust_device_failed`）；返回类型仍为 `SUCCESS`，只带警告
- [X] T013 [US2] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：信任登记失败时跳过 `SecureStorage.saveCredentials`，并记录 `cred_persist_skipped_trust_failed`；不得写入任何凭证残留
- [X] T014 [US2] 修改 `harmony/entry/src/main/ets/pages/LoginPage.ets`：`handleLogin` 与 `handleVerify` 的 `SUCCESS` 分支按 `warnings` 映射 i18n 文案并 `showToast`；警告优先于普通成功消息，展示时长不少于 3000ms
- [X] T015 [US2] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：确保信任登记的 HTTP 异常、非 JSON、`result !== 'success'` 三种情况均被归类且不改变登录结果类型；`SAVE_FINGER` 日志只输出结果与分类，不输出敏感数据

**Checkpoint**: User Story 2 可独立验收——名额满时认证继续、提示可读、凭证不落盘

---

## Phase 5: User Story 3 - 校园门户或学习系统内再次要求 2FA 时，续一轮认证 (Priority: P1)

**Goal**: roam/learn 内 2FA 不再被吞掉；复用登录页 2FA 视图续最多 1 轮，超限转为可读警告

**Independent Test**: 回放主登录后漫游/学习激活返回 2FA 的场景，确认出现第二轮验证码视图；续链成功后数据可加载；再次出现时不无限弹窗

### Implementation for User Story 3

- [X] T016 [US3] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：从 `roamIdPolicy` 抽出 `finishRoamCompletion(payload, loginHtml)`（提取 callback → wrap → follow），正常路径改调用该完成步骤，行为保持不变
- [X] T017 [US3] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：从 `activateLearnSession` 抽出 `finishLearnActivation(loginHtml)`（提取 ticket → learnAuthRoam → 学生首页 → `_csrf`），正常路径改调用该完成步骤，行为保持不变
- [X] T018 [US3] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：`roamIdPolicy`、`activateLearnSession`、`roamCardPolicy` 遇 2FA 抛 `SecondaryTwoFactorError` 并携带阶段；`activateLearnWithRetry` 对该错误立即重抛、不重试
- [X] T019 [US3] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：`login()` 后半段捕获 `SecondaryTwoFactorError` 后设置 `pendingStage` 与 `secondaryRoundUsed`，返回 `TWO_FACTOR` + `hintCode` + `twoFactorRound`，不得吞掉后仍返回 `SUCCESS`
- [X] T020 [US3] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：`verify2FACode()` 后半段捕获 `SecondaryTwoFactorError`，按 T019 相同规则返回 `TWO_FACTOR`；保留 `cachedCredentials` 与本次信任决定
- [X] T021 [US3] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：实现 `pendingStage === ROAM` 的续链——验证码成功后从验证响应取重定向地址，follow 到登录成功页，调用 `finishRoamCompletion`，再继续学习系统激活
- [X] T022 [US3] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：实现 `pendingStage === LEARN` 的续链——验证码成功后 follow 重定向地址并调用 `finishLearnActivation`；成功后清除待验证阶段
- [X] T023 [US3] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：强制同一登录流程最多续 1 轮；已续链后再次出现 2FA 时不再返回 `TWO_FACTOR`，追加 `two_factor_reappeared` 警告并返回 `SUCCESS`，记录 `2fa_round_exhausted`
- [X] T024 [US3] 修改 `harmony/entry/src/main/ets/services/auth/SessionManager.ets`：`verify2FACode` 对 `TWO_FACTOR` 结果调用 `AuthManager.require2FA([])`，不得走 `loginFailed`；仅 `SUCCESS` 执行会话复位与 `loginSuccess`
- [X] T025 [US3] 修改 `harmony/entry/src/main/ets/pages/LoginPage.ets`：`handleVerify` 对 `TWO_FACTOR` 保持 2FA 视图、按 `hintCode` 设置提示、清空验证码、不进入主页；对 `ERROR` 保持 2FA 视图并显示错误，不退回账号密码表单
- [X] T026 [US3] 修改 `harmony/entry/src/main/ets/pages/LoginPage.ets`：2FA 视图渲染 `auth.error` 与二轮提示文案；验证失败后复位 `isSubmitting`，验证按钮可重试
- [X] T027 [US3] 修改 `harmony/entry/src/main/ets/pages/LoginPage.ets`：`handleLogin` 的 `SUCCESS` 警告映射覆盖 `info_roam_unavailable`、`learn_unavailable`、`two_factor_reappeared`；`aboutToAppear` 自动登录入口保持现有 2FA 进入逻辑
- [X] T028 [US3] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：补齐 `2fa_secondary_roam`、`2fa_secondary_learn`、`2fa_secondary_resume_roam`、`2fa_secondary_resume_learn`、`2fa_round_exhausted` 追踪与日志；不得输出敏感数据

**Checkpoint**: User Story 3 可独立验收——二轮 2FA 视图出现、续链后数据可加载、超限有警告

---

## Phase 6: User Story 4 - TOTP 与其他验证方式使用匹配的请求动作 (Priority: P2)

**Goal**: TOTP 使用动态口令动作，微信/短信使用普通验证码动作；验证时显式携带 UI 当前方式

**Independent Test**: 分别选择 TOTP、微信、短信并直接提交验证码，检查请求动作与所选方式一致

### Implementation for User Story 4

- [X] T029 [US4] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：`verify2FACode(code, method?)` 增加可选方式参数并写入 `twoFactorMethod`；动作由 `resolveTwoFactorAction` 决定（TOTP → `VERITY_TOTP_CODE`，其他 → `VERITY_CODE`）
- [X] T030 [US4] 修改 `harmony/entry/src/main/ets/services/auth/SessionManager.ets`：`verify2FACode(code, method?)` 透传方式参数；省略参数时保持既有调用兼容，沿用服务层当前方式
- [X] T031 [US4] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：用 `parseTwoFactorVerifyResponse` 替代响应体子串匹配；失败消息、缺重定向地址分别归类；成功时使用解析出的重定向地址
- [X] T032 [US4] 修改 `harmony/entry/src/main/ets/pages/LoginPage.ets`：`handleVerify` 调用 `SessionManager.verify2FACode(code, this.auth.selectedMethod)`，确保未点击“发送验证码”也使用界面当前方式
- [X] T033 [US4] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：`send2FACode` 继续记录方式，但不得覆盖验证时显式传入的方式；动作选择只以验证入参或当前方式为准

**Checkpoint**: User Story 4 可独立验收——三种方式的请求动作完全匹配

---

## Phase 7: User Story 5 - 2FA 判定只认中文标记，避免误判 (Priority: P2)

**Goal**: 成功页包含二次认证地址字符串但不含中文标记时，不得进入 2FA

**Independent Test**: 用仅含 `/b/doubleAuth/login` 字符串的成功页回放，确认不进入 2FA；含中文“二次认证”时仍进入

### Implementation for User Story 5

- [X] T034 [US5] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：主登录 `login()` 的 2FA 判定改用 `isTwoFactorRequiredPage`，移除 `/b/doubleAuth/login` URL 条件
- [X] T035 [US5] 修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：`roamIdPolicy`、`activateLearnSession`、`roamCardPolicy` 的 2FA 判定统一改用 `isTwoFactorRequiredPage`，保留各阶段原本的错误处理差异
- [X] T036 [US5] 修改 `harmony/entry/src/main/ets/utils/Phase4SelfTest.ets`：新增“成功页含 `/b/doubleAuth/login` 但不含中文‘二次认证’”断言，期望不判定为 2FA；同时保留中文标记正向断言

**Checkpoint**: User Story 5 可独立验收——URL-only 页面不误弹 2FA

---

## Phase 8: User Story 6 - 不勾选“信任此设备”时不消耗服务端名额 (Priority: P3)

**Goal**: 未勾选信任时不发起登记、不消耗名额、不落盘，且三条认证入口规则一致

**Independent Test**: 不勾选信任完成登录或 2FA，确认无信任登记请求、无凭证落盘、名额未变化

### Implementation for User Story 6

- [X] T037 [US6] 复核并修改 `harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`：确认未勾选信任时信任登记调用次数为 0、`SecureStorage.saveCredentials` 不执行，日志出现 `trust_device_skipped_untrusted` 或 `cred_persist_skipped_untrusted`
- [X] T038 [US6] 复核三条入口一致性：`login()`（无 2FA）、`verify2FACode()`（主 2FA/续链）、`tryAutoLogin()`（自动登录）均遵循同一信任门控与落盘规则；在 `harmony/entry/src/main/ets/services/auth/SessionManager.ets` 补充注释说明

**Checkpoint**: User Story 6 可独立验收——未勾选信任零登记、零落盘

---

## Phase 9: Polish & Cross-Cutting Concerns

**Purpose**: 文档同步、静态检查与改动审查

- [X] T039 [P] 更新 `DEVELOPMENT.md` 与 `docs/login-to-thu.md`：记录“仅勾选信任才发起信任登记”“登记失败不中断认证但提示且不落盘”“漫游/学习系统内 2FA 最多续 1 轮”
- [X] T040 [P] 更新 `docs/RN-FEATURE-SYNC.md`：若本次认证行为边界变化，按矩阵更新对应行并追加变更记录
- [X] T041 [P] 更新 `harmony/specs/INDEX.md`：新增 `auth-2fa-trust-recovery` 行与任务完成度
- [X] T042 对修改的 `.ets` 文件运行 `arkts_check` 并修复 ArkTS 严格模式问题：`harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets`、`SessionManager.ets`、`AuthGuards.ets`、`harmony/entry/src/main/ets/pages/LoginPage.ets`、`harmony/entry/src/main/ets/utils/I18n.ets`、`Phase4SelfTest.ets`
- [X] T043 审查最终 diff：确认未修改 RN 侧 `src/`、未混入无关文件、日志无密码/密文/Cookie/ticket/完整 callback、未使用 `--no-verify`；检查范围 `harmony/entry/src/main/ets/services/auth/`、`harmony/entry/src/main/ets/pages/`、`harmony/entry/src/main/ets/utils/`

**Checkpoint**: 文档、静态检查与改动审查完成

---

## Phase 10: Verification

<!-- verification_scope: build-only -->

**Purpose**: Build and deploy the implemented feature

- [X] T044 Build project and fix any compilation errors（在 `D:\Develop\campus_os\campus-os\harmony` 执行 `devecocli build`，timeout ≥ 600000ms；同一时刻只跑一条构建流水线；迭代 fix → build 直至成功）
- [X] T045 Deploy application to device（执行 `devecocli run --skip-build`；设备 `183.173.15.226:42803` 若离线先重连；确认应用可启动）

---

## Phase 11: Review Remediation (Post-Verification)

<!-- 评审返修（2026-11-08）：spec-verify 后 reviewer 只读评审提出的阻断项/重要项。
     返修后重建/复验仍归 spec-verify 会话（见 Phase 10）。 -->

**Purpose**: 修复评审 BLOCKED 的阻断项与重要项（警告丢失 / 硬编码文案 / 2FA 失败状态破坏 / 日志脱敏）

- [X] T046 [P] 警告跨阶段累积不丢：`TsinghuaAuthService` 增加 `loginWarnings` 全流程累积（`addWarning` 去重）+ `withLoginState()` 统一回填 `warnings`/`twoFactorRound`，二轮 2FA/续链新建的结果不再丢失主阶段警告（`resetSessionState()` 复位）
- [X] T047 [P] 稳定错误码取代硬编码文案：新增 `ERR_SECONDARY_NO_CREDENTIALS`/`ERR_SECONDARY_REDIRECT_MISSING`/`ERR_TWO_FACTOR_REDIRECT_MISSING`/`ERR_TWO_FACTOR_REJECTED`，`LoginResult.errorCode` + `buildVerifyErrorResult()`；`LoginPage.errorText()` 按码映射 i18n（未知/空码回退 `login.verifyFailed`）；服务层删除新增的硬编码中文用户文案
- [X] T048 [P] 续链语义重写：`resumeRoamStage`/`resumeLearnStage`——仅验证码本身失败（FAILED）返回可重试 ERROR；验证码被服务端接受后，缺重定向/完成步骤失败 → SUCCESS + 子系统不可用警告（验证码已被消费，不诱导重试）；重定向页仍 2FA → `handleSecondaryTwoFactor` 返回 SUCCESS + `two_factor_reappeared`；最终清理 `pendingStage` 并经 `withLoginState` 回填
- [X] T049 [P] 信任落盘语义统一：`login()` 尾部改为 `establishCampusSessions` 之后、`finalResult.type===SUCCESS && trustDevice` 才落盘；`trustDecisionResolved` 守卫（主 2FA 路径登记后置位，续链 `registerTrustAndPersistCredentials()` 跳过）保证同一登录流程至多一次 saveFinger；无 2FA 主登录无登记机会、落盘只由信任开关决定（FR-007）
- [X] T050 [P] MISSING_REDIRECT 双路径区分：主 2FA 路径缺重定向 → 立即 ERROR（`ERR_TWO_FACTOR_REDIRECT_MISSING`，不继续登记/落盘/建会话）；续链路径缺重定向 → SUCCESS + 子系统不可用警告（认证已通过，验证码已被消费）
- [X] T051 [P] 2FA 验证失败停留 2FA 视图：`AuthManager.require2FAFailed()`（保持 `TWO_FACTOR` 状态 + 写 error + 广播门控）；`SessionManager.verify2FACode` ERROR 分支改用它（不再 `loginFailed` 打成全局 ERROR）；`LoginPage.aboutToAppear` 在 `needs2FA()` 时经 `getLastError()` 恢复 2FA 视图内错误
- [X] T052 [P] 日志脱敏：2FA/主登录 callback（一次性 SSO 地址）只输出长度；`LEARN_BODY` 整段移除（改长度+判定布尔）；SM2 加密结果只输出长度
- [X] T053 [P] 未知警告码兜底：`LoginPage.warningText()` 未知非空警告码返回 `login.warnGeneric`（不静默丢弃）；`I18n.ets` 新增 `login.warnGeneric` + 4 个错误码词条（zh/en）
- [X] T054 [P] 文档同步：`DEVELOPMENT.md`（信任落盘分路径条件/续链语义/警告累积/错误码/2FA 失败停留视图/日志脱敏）、`specs/INDEX.md`（feature 24 行 + 合计）、`docs/RN-FEATURE-SYNC.md`（头部计数 + 变更记录）
- [X] T055 [P] 自动登录成功警告不丢弃（二次评审应修 1）：`pages/Index.ets` `tryAutoLogin()` SUCCESS 且 `warnings.length>0` 时按码映射 i18n Toast（≥3000ms）；警告码表抽到 `pages/AuthState.ets`（`authWarningText`/`authWarningToastText`）供 LoginPage/Index 共用（不改 LoginPage 既有行为）；自动登录 2FA 入口的 `hintCode` 经 `AuthManager.require2FA([], result.hintCode)` 存入全局认证状态（`domain/AuthTypes.ets` `AuthState.twoFactorHintCode`），`LoginPage.aboutToAppear` 在 `needs2FA()` 时优先按该 hintCode 映射提示、空码回退 `login.twoFactorRequired`
- [X] T056 [P] 2FA 失败重挂载不展示原始 message、stale error 清理（二次评审应修 2）：`domain/AuthTypes.ets` `AuthState` 增加 `errorCode`；`AuthManager.require2FAFailed(msg, errorCode?)` 同时保存 message 与错误码，`startLogin`/`require2FA`/`loginSuccess` 清空 `error`/`errorCode`，新增 `getLastErrorCode()`；`SessionManager.verify2FACode` ERROR 分支传 `result.errorCode`；`LoginPage` 拆出 `errorTextByCode(code)`（`errorText` 委托之），`aboutToAppear` 需 2FA 时按 `getLastErrorCode()` 映射、空码回退 `login.verifyFailed`，不直接展示 `getLastError()` 原文
- [X] T057 [P] 主 2FA 重试不重复 saveFinger（二次评审应修 3）：`TsinghuaAuthService` 新增 `cachedTrustOutcome`/`credentialsPersisted`（`login()` 起点与 `resetSessionState()` 复位）；主 2FA 路径已决策则复用缓存结果、仅首次决策 POST SAVE_FINGER；落盘仅 `trustDevice && cachedTrustOutcome===SUCCESS && !credentialsPersisted`，成功后置位防重写；`registerTrustAndPersistCredentials()` 已决策时复用缓存（缓存 SUCCESS 且未落盘则补落盘，不重复 saveFinger）；`DEVELOPMENT.md`「同一登录流程至多一次 saveFinger」表述与实现一致
- [X] T058 [P] 2FA 视图增加「返回登录」入口（二次评审应修 4，US3 AC4「返回或退出」）：验证按钮下方新增 `login.backToLogin` 按钮（所有 2FA 视图可见）；点击清空本地验证码与 `auth.error`、`auth.status=IDLE`、调用 `AuthManager.logout()`（仅复位登录态），不调用 `SessionManager.logout()`（避免误清已保存凭证/偏好）；`I18n.ets` 新增 `login.backToLogin`（zh/en）
- [X] T059 [P] 二次评审低风险建议两则：① `resumeRoamStage` 缺重定向分支追加 `WARN_LEARN_UNAVAILABLE`（该分支不再尝试 learn，同时提示学习数据不可用）；② 日志脱敏收尾——移除 `AJAX1/2/3` 脚本片段与 `CSRF=` 上下文输出、`LEARN_FP` 只输出长度、`CAB_AUTH_ADDRESS` 只输出长度（不改任何业务判定逻辑）
- [X] T060 [P] 三次评审收尾小修（唯一应修 + 低风险建议）：① `LoginPage.aboutToAppear` 2FA 重挂载恢复开关由「`getLastError()` 非空」改为「`getLastErrorCode()`/`getLastError()` 任一非空」——`ERR_TWO_FACTOR_REDIRECT_MISSING`/`ERR_SECONDARY_NO_CREDENTIALS` 等 errorCode 已设置但 message 为空的失败不再静默无提示；有码按码映射 i18n、无码回退 `login.verifyFailed`，不展示原始 message 原文；② `AuthManager` 状态机不变量收敛：`loginFailed` 清 `errorCode`，`startLogin`/`loginSuccess` 顺带清 `twoFactorHintCode` 与 `twoFactorApproaches`；③ 删除 `LoginPage.warningText()` 死代码（`warningToastText` 仍走共享 `authWarningToastText`，行为不变）；④ `TsinghuaAuthService` 主登录 2FA 分支删除硬编码 `twoFactorHint='请选择验证方式'`，`LoginPage.hintText` 回退 i18n `login.twoFactorRequired`（英文界面不再出现中文）；⑤ `SessionManager` 新增公开方法 `reset2FAState()`（仅复位认证服务 2FA 瞬态/警告/trace，不动 Cookie/凭证；`LoginPage.handleBackToLogin()` 调用，清除上次中断流程的 `pendingStage`/`secondaryRoundUsed`/`trustDecisionResolved`/`cachedTrustOutcome`/`credentialsPersisted`/`loginWarnings`；**不得**加入 `login()`/`verify2FACode()` 成功路径，避免清掉刚拿到的 learn csrf）+ `verify2FACode` 结果分支注释更新为现状（TWO_FACTOR → `require2FA([], hintCode)`；ERROR → `require2FAFailed(result.message, result.errorCode)`）；⑥ 文档同步：`docs/RN-FEATURE-SYNC.md` 第 8 节补 T055–T059 变更记录行（与头部一致）、`specs/INDEX.md` 任务计数 60/60 + 合计 560/560

**Checkpoint**: 评审阻断项与重要项全部修复；arkts_check 0 error

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: 无依赖，T001、T002 可并行（只读）
- **Foundational (Phase 2)**: 依赖 Setup；T003 必须先完成；T004、T005、T006 可在 T003 后并行；T007 依赖 T004；全部完成后才能进入用户故事
- **User Stories (Phase 3–8)**: 依赖 Foundational；按 US1 → US2 → US3 → US4 → US5 → US6 顺序执行；US1 与 US2 共享同一服务方法，US3 依赖其结果模型与学生态，US4/US5 依赖 US3 的验证与判定路径
- **Polish (Phase 9)**: 依赖所有用户故事完成
- **Verification (Phase 10)**: 依赖 Polish 完成

### User Story Dependencies

- **User Story 1 (P1)**: 依赖 Foundational；无其它故事依赖，构成信任成功路径 MVP
- **User Story 2 (P1)**: 依赖 US1 的信任门控与登记调用；复用同一响应分类
- **User Story 3 (P1)**: 依赖 Foundational 的结果模型与内部状态；与 US1/US2 共用 `verify2FACode`，必须在二者后执行
- **User Story 4 (P2)**: 依赖 US3 的验证入口与重定向解析；在 US3 后执行
- **User Story 5 (P2)**: 依赖 US3 的 roam/learn 判定点；可紧随 US3，但为减少同文件冲突排在 US4 后
- **User Story 6 (P3)**: 依赖 US1/US2 的信任门控；作为回归复核收尾

### Within Each User Story

- 纯函数与结果模型先于服务接入
- 服务接入先于页面展示
- 页面状态机先于文案与 Toast
- 每个故事完成后先自测，再进入下一条

### Parallel Opportunities

- T001 与 T002 可并行（只读基线）
- T004、T005、T006 可在 T003 完成后并行（不同文件）
- T039、T040、T041 可并行（不同文档）
- 其余任务因集中在 `TsinghuaAuthService.ets`、`SessionManager.ets`、`LoginPage.ets` 三个高危文件，按顺序执行以避免同文件冲突

---

## 📊 Dependency Graph

```mermaid
graph TD
  T001[T001 Baseline] --> T003[T003 AuthGuards]
  T002[T002 Workspace check] --> T003
  T003 --> T004[T004 LoginResult model]
  T003 --> T005[T005 I18n keys]
  T003 --> T006[T006 Self-test]
  T004 --> T007[T007 Internal state]
  T007 --> T008[T008 Gate saveFinger]
  T008 --> T009[T009 Classify success]
  T009 --> T010[T010 Persist on success]
  T009 --> T011[T011 Failure trace]
  T011 --> T012[T012 Warning codes]
  T012 --> T013[T013 Skip persist on failure]
  T005 --> T014[T014 UI warning toast]
  T012 --> T014
  T013 --> T015[T015 Result type invariant]
  T010 --> T016[T016 Finish roam helper]
  T016 --> T017[T017 Finish learn helper]
  T017 --> T018[T018 Typed 2FA errors]
  T018 --> T019[T019 login secondary 2FA]
  T019 --> T020[T020 verify secondary 2FA]
  T020 --> T021[T021 Resume ROAM]
  T021 --> T022[T022 Resume LEARN]
  T022 --> T023[T023 Max one round]
  T023 --> T024[T024 SessionManager TWO_FACTOR]
  T024 --> T025[T025 LoginPage TWO_FACTOR]
  T025 --> T026[T026 2FA view error]
  T026 --> T027[T027 Login warnings]
  T027 --> T028[T028 Secondary traces]
  T028 --> T029[T029 TOTP action]
  T029 --> T030[T030 SessionManager method]
  T030 --> T031[T031 Parse verify response]
  T031 --> T032[T032 Pass selectedMethod]
  T032 --> T033[T033 send2FACode consistency]
  T033 --> T034[T034 login detection]
  T034 --> T035[T035 roam/learn detection]
  T035 --> T036[T036 URL-only self-test]
  T036 --> T037[T037 Untrusted regression]
  T037 --> T038[T038 Three entry consistency]
  T038 --> T039[T039 Docs auth]
  T039 --> T040[T040 RN-FEATURE-SYNC]
  T040 --> T041[T041 specs INDEX]
  T041 --> T042[T042 arkts_check]
  T042 --> T043[T043 Diff review]
  T043 --> T044[T044 Build]
  T044 --> T045[T045 Deploy]
```

---

## ⚡ Parallel Execution Guide

| Phase | Tasks | Required Files | Execution Notes |
|---|---|---|---|
| Setup | T001, T002 | `harmony/specs/auth-2fa-trust-recovery/spec.md`, `plan.md`, 认证相关 `.ets` | 只读并行；确认无无关未提交改动 |
| Foundational | T003, T004, T005, T006, T007 | `AuthGuards.ets`, `TsinghuaAuthService.ets`, `I18n.ets`, `Phase4SelfTest.ets` | T003 先做；随后 T004/T005/T006 并行；T007 依赖 T004 |
| US1 + US2 | T008–T015 | `TsinghuaAuthService.ets`, `LoginPage.ets`, `I18n.ets` | 同一服务文件顺序执行；先成功路径再失败路径 |
| US3 | T016–T028 | `TsinghuaAuthService.ets`, `SessionManager.ets`, `LoginPage.ets` | 先抽完成步骤（T016/T017），再接入状态机；避免并行改同一文件 |
| US4 | T029–T033 | `TsinghuaAuthService.ets`, `SessionManager.ets`, `LoginPage.ets` | 顺序执行；动作解析与显式传参一起验收 |
| US5 | T034–T036 | `TsinghuaAuthService.ets`, `Phase4SelfTest.ets` | 判定替换后立即跑纯函数自测 |
| US6 | T037–T038 | `TsinghuaAuthService.ets`, `SessionManager.ets` | 回归复核；不改 RN 侧 |
| Polish | T039–T043 | `DEVELOPMENT.md`, `docs/`, `harmony/specs/INDEX.md`, 修改的 `.ets` | T039/T040/T041 可并行；T042/T043 最后做 |
| Verification | T044–T045 | `harmony/` 工程根 | 同一时刻只跑一条构建流水线；device 离线先重连 |

---

## Parallel Example

```text
# Foundational: T003 完成后，以下不同文件任务可并行：
Task: "T004 扩展 LoginResult 与警告码常量 in harmony/entry/src/main/ets/services/auth/TsinghuaAuthService.ets"
Task: "T005 新增登录警告与二轮 2FA 文案 in harmony/entry/src/main/ets/utils/I18n.ets"
Task: "T006 接入 AuthGuards 纯函数自测 in harmony/entry/src/main/ets/utils/Phase4SelfTest.ets"

# Polish: 三份文档可并行：
Task: "T039 更新认证文档 DEVELOPMENT.md 与 docs/login-to-thu.md"
Task: "T040 更新 docs/RN-FEATURE-SYNC.md"
Task: "T041 更新 harmony/specs/INDEX.md"
```

---

## Implementation Strategy

### MVP First (US1 + US2)

1. 完成 Setup + Foundational
2. 完成 US1（信任门控 + 成功登记 + 落盘）与 US2（名额满警告 + 不落盘）
3. **STOP and VALIDATE**：名额有空位/已满两种场景下确认认证结果与凭证状态
4. 再进入 US3（roam/learn 二轮 2FA）

### Incremental Delivery

1. Foundational → 纯函数与结果模型就绪
2. US1 + US2 → 信任设备链路不再假成功（P0-1）
3. US3 → 校园数据不再静默为空（P0-2）
4. US4 + US5 → TOTP 与判定收紧（P1）
5. US6 → 未勾选信任回归保持（P3）
6. Polish + Verification → 构建、部署、文档与审查闭环

---

## Notes

- 认证服务、会话门面与登录页均为高危文件，改动后必须按 `tsinghua-auth` 技能第七节逐条回归
- 不修改 RN 侧 `src/`；不混入图标或其他无关改动
- 构建 timeout ≥ 600000ms；同一时刻只跑一条构建流水线
- 真机日志先过滤 `failed to remove snapshot files` 噪声；2FA 瞬时行为以日志 + 截图为准，不作为 `verify_ui` 判据
- 真机验收前确认服务端“信任浏览器”名额状态：成功路径需至少 1 个空位，失败路径需占满或复用已满账号
- 未勾选信任时不得出现 `SAVE_FINGER` 请求；信任登记失败时不得出现凭证落盘
