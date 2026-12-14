# Tasks: 邮件附件下载与文件预览（mail-attachments）

**Input**: Design documents from `harmony/specs/mail-attachments/`
**Prerequisites**: plan.md (required), spec.md (required for user stories)

**Tests**: 纯函数自测接入 `Phase4SelfTest`；真实/演示模式在 Mate 80 Pro Max 模拟器走查；静态检查 + build + reviewer 评审。

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Exact file paths are given in the task descriptions.

## Path Conventions

- 工程根：`D:\Develop\campus_os\campus-os`
- 代码根：`harmony/entry/src/main/ets/`
- 本特性文档：`harmony/specs/mail-attachments/`

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: 读取契约与技能，确认当前邮件附件/文件预览现状并建立 SDD 文档

- [X] T001 读取 `harmony/AGENTS.md`、`docs/RN-FEATURE-SYNC.md`、`docs/RN-FEATURE-SYNC-PLAN.md` T08 段，加载 `hmos-arkui-develop-skill`（必读）与 `campus-endpoints`；核对 `MailService.ets`/`MailDetailView.ets`/`MailPage.ets`/`LearningFileStore.ets`/`FileDetailPage.ets` 与 RN 对照基线，并找到真实带附件邮件样本用于验证
- [X] T002 新建 `harmony/specs/mail-attachments/{feature.json,spec.md,plan.md,tasks.md}`，同步 `harmony/specs/INDEX.md` 新增行（任务计数随后续阶段更新）

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: 纯函数安全校验、附件 part 解析、字节下载、私有存储与共享预览能力

**⚠️ CRITICAL**: 本阶段完成前，用户故事无法开始

- [X] T003 [P] 新建 `entry/src/main/ets/services/campus/MailAttachmentGuard.ets`：`isValidMailAttachmentPart`（`^\d+(\.\d+)*$` 且长度受限）、`sanitizeMailAttachmentName`（去/替换 `/ \ : * ? " < > |` 与控制字符、去首尾点/空白、压缩下划线、截 120、空/`.`/`..` 返回空）、`mailAttachmentExtension`（1–10 位小写字母数字，缺省 `bin`）与稳定错误码常量、`MAIL_ATTACHMENT_MAX_BYTES = 30 * 1024 * 1024`
- [X] T004 修改 `entry/src/main/ets/services/campus/MailService.ets`：`MailAttachment` 新增 `mimeType` 字段；`collectAttachments(part,out,depth,path)` 从根 `1`/子 `${path}.${i+1}` 递归并回填 `att.part`、`att.id`（等于 part）、`att.mimeType`（小写去参数 Content-Type）；保留 `name`（RFC2047 解码）、`size` 估算与正文解析/`hasAttachment` 语义；调用点传入路径 `1`
- [X] T005 修改 `entry/src/main/ets/services/campus/MailService.ets`：新增 `downloadAttachment(messageId, part): Promise<Uint8Array>` 与私有 MIME 查找/解码辅助：校验 id/part 白名单；`mbox:getMessageData {id,part:'',mode:'download'}` 重取 raw（Coremail 会话失效清缓存重试最多 1 次）；HTML 登录页/错误 JSON/缺失 part/空内容/超 30MiB/解码失败抛稳定错误码；base64 用 `util.Base64Helper.decodeSync` 得原始字节，QP 解原始字节，7bit/8bit/binary 转 UTF-8 字节；新增错误不硬编码中文、不输出敏感日志
- [X] T006 [P] 新建 `entry/src/main/ets/utils/LocalFilePreview.ets`：从 `LearningFileStore.ets` 抽离 `guessMimeType`、`open(context,path,title)`（stat→fileUri→Preview Kit 优先→startAbility+临时读权限回退）与 `exportTo(context,path,suggestedName)`（DocumentViewPicker.save，返回 ok/cancelled/failed）；`LearningFileStore.openDownloaded/exportTo/guessMimeType` 改委托，签名/行为/FileDetailPage 零改动兼容
- [X] T007 新建 `entry/src/main/ets/services/campus/MailAttachmentStore.ets`：`dir/localPath/downloadedPath`（`filesDir/mail_attachments/<msgToken>_<partToken>_<safeBase>.<ext>`，父目录前缀与 basename 硬校验）；`download(context,messageId,attachment)` 调 `SessionManager.getMailService().downloadAttachment` 后写唯一 tmp、校验写入字节数、备份旧文件、rename 替换、失败恢复/清理，按最终路径 in-flight 去重；`openDownloaded/exportDownloaded` 委托 `LocalFilePreview`
- [X] T008 修改 `entry/src/main/ets/utils/I18n.ets`：新增 `mail.attachment.*` 中英成对词条（download/downloading/open/retry/demoUnavailable/unnamed/下载/打开失败与稳定错误码映射：partInvalid/notFound/empty/tooLarge/decodeFailed/sessionExpired/networkFailed/writeFailed）
- [X] T009 修改 `entry/src/main/ets/utils/Phase4SelfTest.ets`：接入 `MailAttachmentGuard` 纯函数断言（合法/非法 part；`../../x`、`a\\b`、前导点、超长、空名清洗；扩展名提取；结果不含分隔符/控制字符/越界）；保证既有自测不新增失败

**Checkpoint**: 附件字节可取、安全落盘与共享预览能力就绪

---

## Phase 3: User Story 1 - 在邮件详情下载附件到应用沙箱 (Priority: P1) 🎯 MVP

**Goal**: 附件行可点击下载，显示「下载中…」→「打开」；失败可读可重试；演示模式零请求

**Independent Test**: 真实带附件邮件点击下载 PDF，本地出现正确字节文件并显示「打开」；失败分支不产生假文件；演示模式点击只提示

### Implementation for User Story 1

- [X] T010 修改 `entry/src/main/ets/pages/campus/MailDetailView.ets`：新增独立 `@Component MailAttachmentRow`（`@Prop att/messageId/demoMode`、`@State status: idle/downloading/done/failed`、`@State localPath`），附件行显示 📎 + 清洗后文件名 + 大小（缺失省略）+ 右侧「下载」/「下载中…」（禁用）/「重试」；点击防重入调用 `MailAttachmentStore.download`，成功后置 `done` 与本地路径并 toast 成功，失败按 `attachmentErrorText` 显示 i18n 错误并置 `failed`；日志只记长度/阶段
- [X] T011 修改 `entry/src/main/ets/pages/campus/MailDetailView.ets` 与 `entry/src/main/ets/pages/campus/MailPage.ets`：`AttachmentSection` 改用 `MailAttachmentRow`，ForEach key 为 `detail.id + '|' + att.part + '|' + att.name + '|' + index`；`MailDetailView` 新增 `demoMode: boolean = false`，`MailPage` 实例化处传 `demoMode: this.isDemo`；演示模式点击下载只 toast `mail.attachment.demoUnavailable`，零请求、零落盘；不改 `detail` 对象避免 WebView 重载

**Checkpoint**: US1 可独立验收（真实下载、状态、错误、演示拦截）

---

## Phase 4: User Story 2 - 打开/预览已下载附件并复用学习资料能力 (Priority: P2)

**Goal**: 已下载附件可打开；已下载状态持久探测；学习资料打开/另存为复用同一 helper 且回归正常

**Independent Test**: 下载真实 PDF 后点击「打开」触发 PreviewKit/startAbility 或可读失败提示；重启/重进详情仍显示「打开」；纯函数与静态检查通过

### Implementation for User Story 2

- [X] T012 修改 `entry/src/main/ets/pages/campus/MailDetailView.ets`：`MailAttachmentRow.aboutToAppear` 非演示时调用 `MailAttachmentStore.downloadedPath` 探测已有下载并置 done/localPath；`done` 状态右侧显示「打开」，点击调用 `MailAttachmentStore.openDownloaded(context, localPath, name)`（内部复用 `LocalFilePreview`），失败 toast `mail.attachment.openFailed`，期间 `opening` 防重入
- [X] T013 回归核对 `entry/src/main/ets/pages/learning/FileDetailPage.ets` 与 `LearningFileStore`：`openDownloaded/exportTo/guessMimeType` 委托后签名/返回值/错误提示不变；构建后静态扫描引用点，并在模拟器抽查既有学习资料文件预览或至少不出现编译/类型错误

**Checkpoint**: US2 可独立验收（打开/预览、复用、重启探测）

---

## Phase 5: User Story 3 - 安全边界与会话异常可恢复 (Priority: P3)

**Goal**: 路径/part/大小边界安全，异常可读可恢复

**Independent Test**: 自测覆盖清洗/part；模拟器失败分支/演示切换无假文件；`arkts_check` 0 error

### Implementation for User Story 3

- [X] T014 修改 `entry/src/main/ets/pages/campus/MailDetailView.ets`（及必要 `MailAttachmentStore`）：错误码到 i18n 的稳定映射与未知错误兜底；缺 part/演示/空响应/超限/登录 HTML/网络/写入失败均不显示成功；`MailAttachmentStore` 已有下载失败/损坏文件不覆盖旧文件，短写清理 tmp
- [X] T015 安全与边界自测/走查：确认 `MailAttachmentStore.localPath` 对 `../../evil.pdf`、`a/b\c`、空/超长文件名、`messageId` 含分隔符时结果仍在 `mail_attachments/` 目录；同名不同 part 路径不同；`MailService` 对 `../2`/`1..2`/空 part 在请求前抛 `attachment_part_invalid`；记录测试结论

**Checkpoint**: US3 可独立验收（安全、错误、演示零请求）

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: 文档同步、静态检查、构建与独立评审

- [X] T016 更新 `docs/RN-FEATURE-SYNC.md`（邮件附件下载行、P1 清单、顶部最后更新、变更记录）、`harmony/specs/INDEX.md`（mail-attachments 行与总计）、`harmony/DEVELOPMENT.md`（T08 实现说明/已知限制）
- [X] T017 运行 `devecocli check arkts`（0 error）、`devecocli check lint`（解析 Errors 0）、`devecocli build`（成功）；修复本次引入的问题
- [X] T018 派发独立 reviewer 子 Agent 做只读评审（逐条处理阻断项并复跑检查）；保存评审结论

---

## Phase 7: Verification

**Purpose**: 模拟器端到端验证（真实/演示）与提交

- [X] T019 在 Mate 80 Pro Max 模拟器安装最新构建：真实模式搜索「附件」→ 打开 7 附件邮件 → 附件名/大小可见 → 下载 366.5 KB PDF → 验证落盘字节/`%PDF-` 前缀/「打开」状态 → 点击打开（PreviewKit/startAbility 或可读失败提示）→ 返回/重进确认 done 状态；观察日志无敏感信息
- [X] T020 演示模式：设置开启演示 → 进入邮件详情 → 点击附件操作仅提示不可用、零请求、无文件写入；关闭演示恢复正常；记录证据
- [X] T021 收尾：更新 tasks 全部勾选/文档计数，检查 `git diff --check`，提交并推送；确认工作树干净

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: 无依赖，已完成
- **Foundational (Phase 2)**: 依赖 Setup；T003 可先做，T004/T005 同文件串行，T006/T007 可与 MailService 改动并行（但 T007 依赖 T005 的签名），T008/T009 可在 T003 后并行
- **User Stories (Phase 3–5)**: 依赖 Foundational；US1 → US2 → US3
- **Polish (Phase 6)**: 依赖所有用户故事完成
- **Verification (Phase 7)**: 依赖 Polish 完成

### User Story Dependencies

- **User Story 1 (P1)**: 依赖 T003/T004/T005/T007/T008（下载与存储）与 T010/T011（UI）
- **User Story 2 (P2)**: 依赖 T006/T007/T012（共享预览与探测）
- **User Story 3 (P3)**: 依赖 T003/T005/T014/T015

### Within Each User Story

- `MailService.ets` 的 T004→T005 同文件顺序执行
- `MailDetailView.ets` 的 T010→T011→T012→T014 同文件顺序执行
- `MailPage.ets` 的 T011 注意不破坏既有删除/移动/已读流程
- `LearningFileStore.ets` 的 T006 改动必须保持既有公开方法签名

### Parallel Opportunities

- T003（Guard）与 T006（LocalFilePreview）可在 Foundational 阶段并行
- T008（I18n）与 T007（Store）可在 Guard/预览接口确定后并行
- 文档 T016 的三个文件可并行编辑（同一 Agent 串行提交即可）
- T017/T018 在实现完成后顺序执行（先检查后评审）

---

## Parallel Example: User Story 1

```text
# Foundational 可并行：
Task: "T003 新建 MailAttachmentGuard.ets（纯函数 + 错误码）"
Task: "T006 新建 LocalFilePreview.ets 并让 LearningFileStore 委托"

# Polish 文档可并行：
Task: "T016 更新 docs/RN-FEATURE-SYNC.md"
Task: "T016 更新 harmony/specs/INDEX.md 与 harmony/DEVELOPMENT.md"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. 完成 Foundational（Guard / MailService 解析与下载 / Store / I18n）
2. 完成 US1 附件行下载与三态 UI
3. **STOP and VALIDATE**：真实邮件下载 PDF 落盘成功、显示打开；失败/演示路径正确
4. 进入 US2 / US3 与共享预览回归

### Incremental Delivery

1. Foundational → 字节下载与安全落盘
2. US1 → 邮件详情附件下载可用（MVP）
3. US2 → 打开/预览与学习资料复用
4. US3 → 安全边界与错误恢复
5. Polish → 文档、检查、评审
6. Verification → 模拟器端到端与提交

---

## Notes

- 服务层新错误一律使用稳定英文错误码（`attachment_*`），页面负责 i18n 映射；不得新增硬编码中文用户文案
- 附件 part 路径为本地 raw MIME 索引（根 `1`、子 `.i+1`），不信任附件 URL，不向 WebView 加载附件
- 不修改 `../src`、`../android` 只读对照代码
- `MailService.ets`/`MailDetailView.ets`/`MailPage.ets` 为大体量既有文件，编辑时带足上下文，避免触碰无关逻辑
- 验证截图/临时日志统一放 `harmony/.tmp-ui-verify/mail-attachments/`
