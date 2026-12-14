# Implementation Plan: 邮件附件下载与文件预览（mail-attachments）

**Branch**: `dev/harmony` | **Date**: 2026-12-14 | **Spec**: `specs/mail-attachments/spec.md`

## Summary

以 Harmony 现有 Coremail 链路为基础（`MailService.readMessage` 已通过 `mbox:getMessageData` 取整封 raw RFC822 并解析出附件名/大小/元信息），补齐：

- MIME 递归时记录附件 part 路径（根 `1`，子 `${path}.${i+1}`）与 `mimeType`，回填 `MailAttachment.part/id`；
- `MailService.downloadAttachment(messageId, part)` 重新取 raw RFC822（会话失效最多自愈一次），按 part 定位部件并把 base64 / quoted-printable 解码为原始字节（大小上限 30 MiB、空/HTML/错误 JSON/解码失败均抛稳定错误码）；
- 新增纯函数 `MailAttachmentGuard`（part 白名单、文件名清洗、扩展名提取、错误码），并接入 Phase4 自测；
- 新增 `MailAttachmentStore`：`filesDir/mail_attachments` 私有目录、路径包含校验、写入前 tmp、短写校验、旧文件备份/恢复、in-flight 去重、已下载探测、打开/另存为；
- 把 `LearningFileStore` 的通用本地打开/另存为/MIME 能力抽到 `utils/LocalFilePreview.ets`，`LearningFileStore` 委托它（外部签名与 `FileDetailPage` 行为不变），邮件附件复用同一预览能力；
- `MailDetailView` 中附件行改为独立子组件（`@State` 四态 +「下载/下载中/打开/重试」），`MailPage` 传入 `demoMode` 用于演示零请求拦截；新增 i18n 键。

## Technical Context

- **Language/ArkTS**: HarmonyOS ArkTS 严格模式（无 any/unknown，显式类型标注，class 字段默认值，禁用对象字面量当类型）。
- **Existing mailbox stack**: `services/campus/MailService.ets`（1647 行）：Coremail JSON `/coremail/s/json?sid=...&func=...`，`readMessage` 通过 `fetchMessageData(id,'')` 取原始 RFC822；`collectAttachments` 目前只填 name/size。
- **Binary reality**: `HttpClient.postJsonRaw` 返回 UTF-8 文本；附件下载不走它解二进制，而是从 raw RFC822 的 base64/QP 文本在本地解码为 `Uint8Array`（`@kit.ArkTS` 的 `util.Base64Helper.decodeSync`），不新增二进制 POST 通道。
- **File storage**: `@kit.CoreFileKit` `fileIo` + `common.UIAbilityContext.filesDir`；参考 `LearningFileStore` 的临时文件/备份替换模式。
- **Preview**: `@kit.PreviewKit` `filePreview.openPreview` 优先；失败 `context.startAbility(viewData)` + `wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION`；`@kit.CoreFileKit` `picker.DocumentViewPicker.save` 另存为。
- **Verification target**: Mate 80 Pro Max 模拟器 `127.0.0.1:6555`，当前真实邮箱有 205 封邮件，搜索「附件」可定位含 7 附件（含 366.5 KB PDF）的真实邮件，可用于端到端走查。
- **Build/tests**: `devecocli check arkts`、`devecocli check lint`、`devecocli build`；启动自测 `Phase4SelfTest` 的既有基线 1 项已知失败（Base64 empty string）不得新增失败。

## Project Structure

### Documentation (this feature)

- `specs/mail-attachments/feature.json`
- `specs/mail-attachments/spec.md`
- `specs/mail-attachments/plan.md`
- `specs/mail-attachments/tasks.md`

### Source Code (repository root = `harmony/`)

- **New** `entry/src/main/ets/services/campus/MailAttachmentGuard.ets` — 纯函数 + 错误码。
- **New** `entry/src/main/ets/services/campus/MailAttachmentStore.ets` — 本地路径/落盘/探测/打开/另存为。
- **New** `entry/src/main/ets/utils/LocalFilePreview.ets` — 从 LearningFileStore 抽出的通用本地预览/导出/MIME。
- **Modify** `entry/src/main/ets/services/campus/MailService.ets` — 附件 part/mimeType 解析 + `downloadAttachment`。
- **Modify** `entry/src/main/ets/services/learning/LearningFileStore.ets` — 委托 `LocalFilePreview`，签名/行为不变。
- **Modify** `entry/src/main/ets/pages/campus/MailDetailView.ets` — 附件行子组件 + 状态 + 打开/下载。
- **Modify** `entry/src/main/ets/pages/campus/MailPage.ets` — 向详情传 `demoMode`。
- **Modify** `entry/src/main/ets/utils/I18n.ets` — 新增 `mail.attachment.*` zh/en。
- **Modify** `entry/src/main/ets/utils/Phase4SelfTest.ets` — 接入 MailAttachmentGuard 断言。
- **Docs** `harmony/specs/INDEX.md`、`harmony/DEVELOPMENT.md`、`docs/RN-FEATURE-SYNC.md`。
- **RN read-only reference**: `../android/app/src/main/java/com/campusos/NativeMailModule.kt`、`../src/services/campus/mail.ts`、`../src/features/campus/CampusMailDetailScreen.tsx`（不修改）。

## Complexity Tracking

- 不引入新依赖、不改认证/课程/课表服务、不改 `MailService.readMessage` 正文/附件元信息语义。
- 主要风险在 MIME part 路径一致性与二进制解码正确性；用真实 7 附件邮件验证 + 纯函数自测覆盖安全规则。

## Research & Decisions

### D-001 直接复用 raw RFC822 MIME，不依赖未证实的 Coremail 服务端 part
- 现状：鸿蒙 `readMessage` 已从 `mbox:getMessageData {id,mode:'download'}` 取 raw RFC822 并本地遍历 MIME；`MailAttachment.part` 恒空，Coremail JSON 接口的附件元信息未实测返回。
- 决策：递归 `collectAttachments` 增加 `path` 参数（根 `1`；子 `${path}.${i+1}`，对齐 RN `parsePart`），`att.part = path`、`att.id = path`、`att.mimeType = ct 去参数小写`。下载时重新取 raw（会话失效清缓存最多重试 1 次）并按同一索引查找，再本地解码原始字节。
- 理由：不依赖未验证的服务端 part 约定、无需新增二进制 POST `HttpClient` 能力、不接受远程 URL；与 T08 的 part 解析目标一致。
- 权衡：每个附件下载会重新取整封 raw（当前实测邮件 raw 1.13 MB），实现时可接受；后续若性能需要再做单邮件 raw 缓存，不在本轮范围。

### D-002 字节解码与错误语义
- base64：去空白后 `util.Base64Helper.decodeSync(clean)` 得 `Uint8Array`（二进制安全）；QP：按 `=XX`/软换行解析原始字节；7bit/8bit/binary/未声明：`stringToUint8Array(body)`。
- 上限：`MAIL_ATTACHMENT_MAX_BYTES = 30 * 1024 * 1024`；解码前用 `estimateEncodedSize` 粗判，解码后复核。
- 错误码（服务层新错误只用稳定英文代码）：`attachment_part_invalid`、`attachment_not_found`、`attachment_empty`、`attachment_too_large`、`attachment_decode_failed`、`attachment_session_expired`、`attachment_network_failed`、`attachment_write_failed`。
- HTML 登录页嗅探：raw 文本（`trimStart` 后）以 `<!doctype html`/`<html` 开头或 Coremail 错误 JSON/XML → 抛错，不落盘。

### D-003 安全文件名与私有目录
- `MailAttachmentGuard.sanitizeMailAttachmentName`：允许中文/字母/数字/空格/`_-.,()[]!` 等非路径标点，替换 `/ \ : * ? " < > |` 为 `_`，移除控制字符，去首尾空白与点，压缩连续下划线，截 120 字符；空/`.`/`..` 返回空串供 UI 用 i18n 兜底、存储用 `attachment` 兜底。
- `mailAttachmentExtension`：取最后一个 `.` 后 1–10 位 `[a-z0-9]`，否则 `bin`。
- `MailAttachmentStore` 路径：`filesDir/mail_attachments/<msgToken>_<partToken>_<safeBase>.<ext>`；`msgToken` 只保留 `[A-Za-z0-9_-]` 并截 40；`partToken` 把 `.` 换 `-`。写入前硬校验 `finalPath.startsWith(dir + '/')` 与 basename 无 `/`、`\`。
- 原子写：唯一 `.tmp-<ts>-<rand>` → `openSync(READ_WRITE|CREATE|TRUNC)` → `writeSync` 后校验 `written === bytes.length` → 备份旧文件为 `.bak-...` → `renameSync(tmp, final)` → 失败恢复旧文件/清理 tmp。in-flight Map 以最终路径为 key。

### D-004 与学习资料共用预览能力
- 从 `LearningFileStore` 抽出 `utils/LocalFilePreview.ets`：
  - `open(context, path, title): Promise<boolean>` — stat 确认存在 → `fileUri.getUriFromPath` → Preview Kit `openPreview({title,uri,mimeType})` → 失败 `startAbility(viewData)` + `FLAG_AUTH_READ_URI_PERMISSION`；全失败 false。
  - `exportTo(context, path, suggestedName): Promise<string>` — `DocumentViewPicker.save`，返回 `'ok' | 'cancelled' | 'failed'`。
  - `guessMimeType(fileName)` — 原 `LearningFileStore.guessMimeType` 实现搬迁。
- `LearningFileStore.openDownloaded/exportTo/guessMimeType` 委托，外部签名/结果不变；`FileDetailPage` 不需改动即可复用；`MailAttachmentStore.openDownloaded/exportDownloaded` 调同一 helper。

### D-005 UI 状态与事件
- `MailDetailView` 内新增 `@Component MailAttachmentRow`：`@Prop att/messageId/demoMode`，`@State status: 'idle'|'downloading'|'done'|'failed'`，`@State localPath: string`；`aboutToAppear` 非演示时探测 `MailAttachmentStore.downloadedPath`。
- 行布局：📎 + 文件名/大小 + 右侧动作文本：「下载」/「下载中…」（禁用）/「打开」；失败在行内显示「重试」+ Toast 错误。打开调用 `MailAttachmentStore.openDownloaded(context, localPath, name)`，失败 Toast i18n。
- `MailDetailView` 新增 `demoMode: boolean = false`；`MailPage` 实例化处传 `demoMode: this.isDemo`。演示模式点击只 `showToast(mail.attachment.demoUnavailable)`，零请求。
- `ForEach` key：`this.detail.id + '|' + att.part + '|' + att.name + '|' + index`；不改 `detail` prop，避免 `@Watch onDetailChanged` 重载 WebView。
- 错误码 → i18n key 映射在页面的 `attachmentErrorText(code)`（未知错误回退通用失败文案），不把原始错误字符串直接展示给用户。

### D-006 测试与验证
- 纯函数自测新增（Phase4SelfTest）：`isValidMailAttachmentPart`（真/假）、`sanitizeMailAttachmentName` 结果不含 `/`/`\`/控制字符且非 `.`/`..`、超长截断、扩展名；`MailAttachmentErrorText` 可省略在页面验证。
- 模拟器真实验证：搜索「附件」→ 打开含 7 附件（366.5 KB PDF）邮件 → 显示名称/大小 → 点击 PDF 的「下载」→ 日志确认 part/字节数 / 本地文件 `%PDF-` 前缀（通过附加诊断日志只记字节数/哈希或前 5 字符，不记内容）→ 显示「打开」→ 点击打开（PreviewKit/startAbility）→ 返回；重新进入邮件检查「打开」保持；演示模式点击零请求/不落盘；必要时验证 `../../` 名称/非法 part 的错误文案（纯函数自测 + 代码走查）。
- `arkts_check` 0 error、`check lint` 0 Error、`build` 成功；独立 reviewer 只读评审无阻断。
- 文档：`docs/RN-FEATURE-SYNC.md` 邮件附件下载行（原 🟡）状态/证据/变更记录；`specs/INDEX.md` 新增 feature 行；`DEVELOPMENT.md` 追加 T08 说明与已知限制。

## Data Model

```text
MailAttachment
  id: string          // = part（MIME 路径，唯一）
  name: string        // 解码后的原始文件名
  size: number        // 原始字节估算
  part: string        // 根 "1"；子 "1.2" ...
  mimeType: string    // 去参数的小写 Content-Type
```

错误码：`attachment_part_invalid` / `attachment_not_found` / `attachment_empty` / `attachment_too_large` / `attachment_decode_failed` / `attachment_session_expired` / `attachment_network_failed` / `attachment_write_failed`。

## Contracts & Interfaces

### MailService（modify）

```ts
export class MailAttachment {
  id: string = '';
  name: string = '';
  size: number = 0;
  part: string = '';
  mimeType: string = '';
}

async downloadAttachment(messageId: string, part: string): Promise<Uint8Array>;

// 私有：递归收集增加 path；按 path 定位部件 + 解码字节
function collectAttachments(part: string, out: MailAttachment[], depth: number, path: string): void;
function findMimePart(raw: string, path: string, target: string): string | undefined;
function decodeAttachmentBytes(body: string, encoding: string): Uint8Array;
```

### MailAttachmentGuard（new，纯函数）

```ts
export const MAIL_ATTACHMENT_MAX_BYTES: number = 30 * 1024 * 1024;
export const MAIL_ATT_ERR_PART_INVALID: string = 'attachment_part_invalid';
export const MAIL_ATT_ERR_NOT_FOUND: string = 'attachment_not_found';
export const MAIL_ATT_ERR_EMPTY: string = 'attachment_empty';
export const MAIL_ATT_ERR_TOO_LARGE: string = 'attachment_too_large';
export const MAIL_ATT_ERR_DECODE_FAILED: string = 'attachment_decode_failed';
export const MAIL_ATT_ERR_SESSION_EXPIRED: string = 'attachment_session_expired';
export const MAIL_ATT_ERR_NETWORK_FAILED: string = 'attachment_network_failed';
export const MAIL_ATT_ERR_WRITE_FAILED: string = 'attachment_write_failed';
export function isValidMailAttachmentPart(part: string): boolean;
export function sanitizeMailAttachmentName(raw: string): string;
export function mailAttachmentExtension(name: string): string;
```

### MailAttachmentStore（new）

```ts
export class MailAttachmentStore {
  static dir(context: common.UIAbilityContext): string;
  static localPath(context: common.UIAbilityContext, messageId: string, part: string, name: string): string;
  static downloadedPath(context: common.UIAbilityContext, messageId: string, part: string, name: string): string;
  static async download(context: common.UIAbilityContext, messageId: string, attachment: MailAttachment): Promise<string>;
  static async openDownloaded(context: common.UIAbilityContext, path: string, name: string): Promise<boolean>;
  static async exportDownloaded(context: common.UIAbilityContext, path: string, name: string): Promise<string>;
}
```

### LocalFilePreview（new）

```ts
export class LocalFilePreview {
  static guessMimeType(fileName: string): string;
  static async open(context: common.UIAbilityContext, path: string, title: string): Promise<boolean>;
  static async exportTo(context: common.UIAbilityContext, path: string, suggestedName: string): Promise<string>;
}
```

### I18n 新增键（zh/en 成对）

`mail.attachment.download`、`downloadBusy`、`open`、`retry`、`downloaded`、`demoUnavailable`、`unnamed`、`downloadFailed`、`openFailed`、`partInvalid`、`notFound`、`empty`、`tooLarge`、`decodeFailed`、`sessionExpired`、`networkFailed`、`writeFailed`。

## Quickstart Validation

1. `devecocli check arkts` → 0 error
2. `devecocli check lint` → 解析 `Summary: ... Errors: 0`
3. `devecocli build` → BUILD SUCCESSFUL
4. `devecocli run --skip-build --device 127.0.0.1:6555` → Smoke PASS
5. 模拟器：校园 → 校园邮件 → 搜索「附件」→ 含 7 附件的签证邮件 → 下载 PDF → 打开；切演示模式验证仅提示且零请求。
