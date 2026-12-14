# Feature Specification: 邮件附件下载与文件预览（mail-attachments）

**Created**: 2026-12-14
**Status**: Draft
**Input**: T08 · 邮件附件下载 + 文件预览：把邮件附件从“元信息”升级为可下载到应用沙箱、可打开/预览；学习资料复用同一文件预览能力。非目标：附件发送、草稿。

## Overview

清华邮箱（Coremail）详情已经能展示附件名与估算大小，但 `MailAttachment.part/id` 为空、没有字节下载入口，附件行也不可操作。本特性补齐：

1. 从真实邮件原始 RFC822 递归解析 MIME 附件并回填 `part`、唯一 `id` 与 `mimeType`，使同一邮件内同名附件也能被唯一定位；
2. `MailService.downloadAttachment(messageId, part)` 取回原始邮件、按 part 定位并解码为原始字节（不经 WebView / 不受远程 URL 控制）；
3. 应用私有目录原子落盘、已下载探测、与学习资料共用系统预览/另存为能力；
4. 邮件详情附件行提供「下载 / 下载中 / 打开 / 重试」状态与可读错误提示，演示模式零请求。

## User Scenarios & Testing *(mandatory)*

### User Story 1 - 在邮件详情下载附件到应用沙箱 (Priority: P1) 🎯 MVP

用户在真实模式打开一封带附件的邮件，看到附件名与大小。点击某个附件的「下载」后，应用获取该附件的真实字节并保存到应用私有目录 `mail_attachments/`，成功后该行变为「打开」；失败时有可读提示且可以重试。重复点击期间不会并发重复下载。演示模式点击只提示不可用，不发起任何网络请求、不落盘。

**Independent Test**: 在模拟器真实模式下打开含 PDF 附件的邮件，点击「下载」，确认落盘字节长度与邮件内估算大小/PDF 头一致，界面显示「打开」；断网/错误时显示错误可重试；演示模式点击零请求、状态不变。

**Acceptance Scenarios**:

1. **Given** 真实邮件详情有附件且 `name/size` 可见，**When** 查看附件行，**Then** 每个附件有唯一可操作行，大小缺失时不显示大小但名称仍展示。
2. **Given** 附件未下载，**When** 点击「下载」，**Then** 按钮显示「下载中…」并防重复触发；成功后显示「打开」，落盘路径位于应用私有 `mail_attachments/` 目录。
3. **Given** 下载失败（网络/会话/part 缺失/空响应/解码失败/过大），**When** 操作失败，**Then** 显示对应 i18n 可读错误提示，不显示成功、不产生假文件，可再次点击重试。
4. **Given** 演示模式，**When** 点击附件操作，**Then** 仅提示演示模式不可用，零网络请求、零文件写入、不改变状态。
5. **Given** 同一附件已下载并重新进入同一邮件详情，**When** 页面加载完成，**Then** 该行直接显示「打开」，无需重新下载。
6. **Given** 同一邮件内多个附件同名，**When** 分别下载，**Then** 以各自 `part` 定位与命名，互不覆盖、互不误判已下载。

---

### User Story 2 - 打开/预览已下载附件并复用学习资料能力 (Priority: P2)

下载完成后点击「打开」，通过与应用内学习资料相同的本地文件预览能力打开附件：优先系统 Preview Kit，失败时回退 `startAbility(viewData)` 并仅授予临时读 URI 权限；仍失败时给出可读提示。学习资料详情页的下载/打开/另存为/删除行为保持不变。

**Independent Test**: 下载真实邮件 PDF 附件后点击「打开」确认预览拉起或失败提示；学习资料详情页既有打开/另存为/删除回归自检通过。

**Acceptance Scenarios**:

1. **Given** 已下载附件，**When** 点击「打开」，**Then** 调用共享 `LocalFilePreview`（Preview Kit 优先、startAbility 回退），文件不存在或拉起失败时给出可读失败提示。
2. **Given** 已下载附件，**When** 应用重启/重新打开同一邮件，**Then** 通过确定性路径探测仍显示可打开。
3. **Given** 学习资料详情页，**When** 执行原有预览/下载/打开/另存为/删除，**Then** 既有行为、状态与错误提示保持不变。
4. **Given** 附件名含路径分隔符、控制字符、前后点或超长，**When** 展示、落盘或另存为，**Then** 名称被安全清洗，落盘路径始终位于应用私有 `mail_attachments/` 目录内，不越权写入。

---

### User Story 3 - 安全边界与会话异常可恢复 (Priority: P3)

附件 part 仅允许邮件原始 MIME 路径形态（`1`、`1.2` 等）；拒绝空/非法/多级越界路径；远端返回登录 HTML、空内容、解码失败或超限大小时不落假文件。后台会话失效时按 Coremail 错误码清缓存重试一次，仍失败给可读错误。新代码不记录附件内容、Cookie/sid 或完整敏感路径日志。

**Independent Test**: 纯函数自测覆盖 part 白名单、文件名清洗、路径前缀；模拟器上构造/观察失败分支并确认无文件写入、错误可读；`check arkts` / `build` / `reviewer` 通过。

**Acceptance Scenarios**:

1. **Given** part 为 `../2`、`1..2`、空串或非数字路径，**When** 请求下载，**Then** 在发起网络前被拒绝并返回稳定错误码。
2. **Given** part 不存在于该邮件 raw MIME，**When** 下载，**Then** 返回 `attachment_not_found` 错误，不写文件。
3. **Given** 远端返回 HTML 登录页/错误 JSON 或空内容，**When** 下载，**Then** 不将 HTML 当作附件保存，返回可读错误；会话失效时清缓存重试最多 1 次。
4. **Given** 解码后超过 30 MiB 或为空，**When** 下载，**Then** 拒绝并返回 `attachment_too_large` / `attachment_empty`，不落盘。
5. **Given** 写入失败/短写，**When** 落盘，**Then** 临时文件被清理、旧文件不被破坏，返回错误供 UI 重试。

### Edge Cases

- 附件名缺失/仅空白：UI 显示 i18n 兜底名「附件 / Attachment」，本地路径使用安全默认名。
- 附件名包含 `../../x`、`a/b\c`、前导点、控制字符、超长（>120 字符）：清洗后不含路径分隔符/控制字符，不以点开头，长度受限；落盘前再校验目标路径必须以 `mail_attachments/` 为前缀。
- 同一邮件里同名附件、同附件重复点击：part 作为唯一键；`inflight` 去重共享同一个 Promise；同名不同 part 使用不同落盘名。
- 缺失 `Content-Transfer-Encoding` / `7bit` / `8bit` / `binary`：按文本 UTF-8 编码为字节；`base64`、`quoted-printable` 按原始字节解码。
- MIME 深度 >4 或嵌套 multipart：已存在解析上限（>4 跳过）；附件找不到时返回错误而不是崩溃。
- 富文本正文与附件同页时：下载状态只更新附件行自身的 @State，不改 `detail` prop，不触发 WebView 重载。
- 演示模式打开邮件：附件仍仅展示示例元信息；点击提示不可用且零请求。
- 学习资料详情页：重构后打开/另存为/删除路径与提示不变，既有已知限制不扩大。

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: `MailAttachment` MUST 保留 `id/name/size/part` 并新增 `mimeType`；`MailService.readMessage` 的 MIME 递归收集 MUST 为每个附件填充稳定 `part`（根 `1`，子 `${path}.${i+1}`）、唯一 `id`（等于 part）、`mimeType`（去参数的小写 MIME），并保留名称/大小估算与既有正文解析结果。
- **FR-002**: `MailService` MUST 提供 `downloadAttachment(messageId: string, part: string): Promise<Uint8Array>`：只接受合法 part（`^\d+(\.\d+)*$` 且长度受限），重新获取该邮件 raw RFC822（会话错误清缓存重试至多 1 次），在该 MIME 树中按 part 定位叶部件并返回原始字节；不得信任附件提供的任何 URL，不修改邮件已读/写状态。
- **FR-003**: 附件字节解码 MUST 支持 `base64`（二进制安全）、`quoted-printable`（原始字节）、`7bit/8bit/binary/未声明`；空正文、解码失败、part 不存在、HTML 登录页/错误 JSON MUST 返回稳定错误码（不以中文作为服务层新错误文案）。
- **FR-004**: 下载 MUST 有大小上限 30 MiB（解码前估算 + 解码后复核）与空内容校验；超限或空 MUST 抛 `attachment_too_large` / `attachment_empty`。
- **FR-005**: 新增纯函数模块 `services/campus/MailAttachmentGuard.ets`：`isValidMailAttachmentPart`、`sanitizeMailAttachmentName`、`mailAttachmentExtension` 与稳定错误码常量；文件名清洗 MUST 去除/替换 `/ \ : * ? " < > |` 与控制字符、去前导/尾随点/空白、限制 ≤120 字符，空名返回兜底或空由 UI 本地化。
- **FR-006**: 新增 `services/campus/MailAttachmentStore.ets`：私有目录 `filesDir/mail_attachments`，确定性路径由安全 `messageId` 令牌 + `part` + 清洗后文件名 + 安全扩展名组成；MUST 校验父目录前缀/禁止 `..`，临时文件写入并校验字节数，备份后原子替换，失败清理临时文件并恢复旧文件；按最终路径 in-flight 去重。
- **FR-007**: `MailAttachmentStore.download(context, messageId, attachment): Promise<string>` MUST 通过 `SessionManager.getMailService().downloadAttachment(...)` 取字节并原子落盘；`downloadedPath(context, messageId, part, name)` MUST 能探测既有下载文件并返回本地路径。
- **FR-008**: 抽离共享 `utils/LocalFilePreview.ets`：提供 `open(context, path, title)`（Preview Kit 优先，startAbility 回退 + 临时读权限）、`exportTo(context, path, suggestedName)` 与 `guessMimeType(fileName)`；`LearningFileStore.openDownloaded/exportTo/guessMimeType` MUST 委托给它且外部签名/行为不变，`FileDetailPage` 既有流程零改动即可复用。
- **FR-009**: `MailAttachmentStore.openDownloaded/exportDownloaded` MUST 复用 `LocalFilePreview`；仅打开存在的私有文件，不把远程 URL 交给预览器。
- **FR-010**: `MailDetailView` MUST 在附件行加入逐附件操作：idle「下载」、downloading「下载中…」且不可重复点击、done「打开」、failed「重试」+可读错误提示；状态由独立附件子组件 `@State` 维护，不覆盖 `detail`。
- **FR-011**: 附件 ForEach MUST 使用包含 `detail.id + part + name + index` 的唯一 key；`MailDetailView` MUST 接收 `demoMode`（来自 `MailPage`）并在演示模式拦截下载/打开，仅显示 i18n 不可用提示，零请求、零落盘。
- **FR-012**: 所有新增用户可见文案 MUST 在 `utils/I18n.ets` 中英文成对；服务层/存储层新增错误只抛稳定代码（如 `attachment_part_invalid`、`attachment_not_found`、`attachment_empty`、`attachment_too_large`、`attachment_decode_failed`、`attachment_session_expired`），页面映射为 i18n 文案；日志不得输出附件内容、Cookie/sid、凭据。
- **FR-013**: 新增纯函数自测（`Phase4SelfTest` 或独立文件）覆盖：合法/非法 part、`../../x`/`a\\b`/前导点/超长/空文件名的安全清洗、扩展名提取、错误码映射；既有自测结果不得新增失败。
- **FR-014**: 非目标保持：不实现附件发送/草稿；不把附件交给 WebView 或外部任意 URL；不改 `../src`、`../android`；不改邮件列表/正文/删除/移动/已读主流程的既有语义。

### Key Entities *(include if feature involves data)*

- **MailAttachment**：`id`（=MIME part 路径）、`name`（解码后的原始文件名，展示前清洗）、`size`（字节估算）、`part`（MIME 路径，如 `1.6`）、`mimeType`（`application/pdf` 等）。
- **MailAttachmentError codes**：稳定字符串代码（part 非法/不存在、空内容、超限、解码失败、会话失效、写入失败）。
- **MailAttachmentStore**：私有目录路径、确定性本地文件路径、in-flight Promise 去重表。

## Success Criteria *(mandatory)*

- **SC-001**: 真实带附件邮件在模拟器上附件名/大小可见；下载 PDF 后本地文件存在且字节数 >0、前缀为 `%PDF-`，UI 从「下载中…」变为「打开」，重复点击不重复请求/不重复写。
- **SC-002**: 点击「打开」能触发共享预览能力；失败时给出 i18n 可读提示，不崩溃；重新进入邮件仍识别已下载。
- **SC-003**: 演示模式点击下载/打开零网络请求、零文件写入、显示不可用提示；所有新增页面文案中英成对。
- **SC-004**: 非法 part、`../../evil.pdf`、`a/b\c`、空/超长/前导点文件名不会导致路径穿越或越权写入；所有落盘路径位于 `mail_attachments/` 内；同名附件不同 part 互不覆盖。
- **SC-005**: 缺失 part/HTML 登录页/空响应/超 30MiB/解码失败/写入失败均返回可读错误并可重试，不产生假成功或半成品。
- **SC-006**: `devecocli check arkts` 0 error、`devecocli check lint` 0 Error、`devecocli build` 成功；reviewer 只读评审无阻断。
- **SC-007**: 学习资料详情页下载/打开/另存为/删除既有流程回归正常；既有 Phase4 自测不新增失败。

## Assumptions

- Harmony 邮箱采用 Coremail JSON `mbox:getMessageData` 取 raw RFC822 的既有链路；`readMessage` 返回的 raw MIME 与附件 part 路径由同一递归索引（根 `1`，子 `.i+1`）产生，不依赖未验证的 Coremail 服务端 part 编号。
- 30 MiB 上限覆盖常见课程/证书 PDF 与图片附件；超限时提示用户换用网页邮箱下载。
- HarmonyOS 应用私有 `filesDir` 中文件可由 Preview Kit / 临时授权 URI 打开；模拟器验证以系统实际能力为准，失败回落为可读提示。
- 当前账号下真实邮件大小/附件元信息可用；演示数据不需要真实 part，但需维持演示零请求。

## Open Questions

- 无阻塞未决问题。若真实邮件 PDF 的 MIME 层级与预期编号不一致，将在实现阶段用真实附件（7 附件签证邮件）核验并修正同一路径算法，不引入远程 URL 或新依赖。
