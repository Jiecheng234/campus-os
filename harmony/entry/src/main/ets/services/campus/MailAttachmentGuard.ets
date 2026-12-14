/**
 * MailAttachmentGuard — 邮件附件下载的纯函数安全规则与稳定错误码（T08）。
 *
 * 不依赖网络、文件或全局状态，便于 Phase4SelfTest 直接断言：
 *   - part 白名单：只接受数字点路径（1 / 1.6 / 1.2.1 …），拒绝空/非数字/连续点/超长；
 *   - 文件名清洗：远端附件名是不可信输入，去除路径分隔符与控制字符、首尾点/空白，
 *     限制长度；清洗后为空（例如 ".."）由调用方用 i18n 兜底展示/默认落盘名；
 *   - 扩展名：只接受 1–10 位小写字母数字，否则回退 bin（仅用于本地路径与 MIME 猜测）。
 * 错误码为稳定英文串，UI 在 utils/I18n 中映射成中英文可读文案。
 */

/** 附件下载硬上限（解码后字节数）：30 MiB。 */
export const MAIL_ATTACHMENT_MAX_BYTES: number = 30 * 1024 * 1024;

export const MAIL_ATT_ERR_PART_INVALID: string = 'attachment_part_invalid';
export const MAIL_ATT_ERR_NOT_FOUND: string = 'attachment_not_found';
export const MAIL_ATT_ERR_EMPTY: string = 'attachment_empty';
export const MAIL_ATT_ERR_TOO_LARGE: string = 'attachment_too_large';
export const MAIL_ATT_ERR_DECODE_FAILED: string = 'attachment_decode_failed';
export const MAIL_ATT_ERR_SESSION_EXPIRED: string = 'attachment_session_expired';
export const MAIL_ATT_ERR_NETWORK_FAILED: string = 'attachment_network_failed';
export const MAIL_ATT_ERR_WRITE_FAILED: string = 'attachment_write_failed';

/** MIME part 路径校验：仅允许数字点路径，长度 ≤64，防止拿 part 当任意字符串/路径使用。 */
export function isValidMailAttachmentPart(part: string): boolean {
  if (part.length === 0 || part.length > 64) {
    return false;
  }
  if (!/^\d+(\.\d+)*$/.test(part)) {
    return false;
  }
  return part.split('.').length <= 12;
}

/**
 * 清洗远端附件名（展示 / 本地文件名 / 另存为建议名共用）。
 * - 替换路径分隔符与保留字符 `/ \ : * ? " < > |` 为 `_`；
 * - 移除控制字符（<0x20、0x7f）；折叠连续点；去除首尾空白和点；
 * - 限长 120 个 UTF-16 码元；结果为空时返回空串（由调用方决定 i18n 兜底/默认名）。
 */
export function sanitizeMailAttachmentName(raw: string): string {
  let out: string = '';
  for (let i: number = 0; i < raw.length; i++) {
    const ch: string = raw.charAt(i);
    const code: number = raw.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) {
      continue;
    }
    if (ch === '/' || ch === '\\' || ch === ':' || ch === '*' || ch === '?' ||
      ch === '"' || ch === '<' || ch === '>' || ch === '|') {
      out += '_';
      continue;
    }
    out += ch;
  }
  out = out.replace(/\.{2,}/g, '.');
  out = out.trim();
  let start: number = 0;
  let end: number = out.length;
  while (start < end && (out.charAt(start) === '.' || out.charAt(start) === ' ')) {
    start++;
  }
  while (end > start && (out.charAt(end - 1) === '.' || out.charAt(end - 1) === ' ')) {
    end--;
  }
  out = out.substring(start, end);
  if (out.length > 120) {
    out = out.substring(0, 120);
    out = out.trim();
    while (out.length > 0 && out.charAt(out.length - 1) === '.') {
      out = out.substring(0, out.length - 1);
    }
  }
  if (out.length === 0 || out === '.' || out === '..') {
    return '';
  }
  return out;
}

/** 取安全扩展名：最后一个点后 1–10 位 [a-z0-9]，否则返回 bin。 */
export function mailAttachmentExtension(name: string): string {
  const dot: number = name.lastIndexOf('.');
  if (dot < 0 || dot === name.length - 1) {
    return 'bin';
  }
  const ext: string = name.substring(dot + 1).toLowerCase();
  if (ext.length === 0 || ext.length > 10) {
    return 'bin';
  }
  if (!/^[a-z0-9]+$/.test(ext)) {
    return 'bin';
  }
  return ext;
}

/**
 * 拼接私有附件目录下的确定性本地路径（纯函数，便于自测路径穿越）。
 * 目录由调用方固定传入（context.filesDir/mail_attachments）；messageId/part/name 全部经过
 * token 白名单或文件名清洗后才进入 basename，结果中不会出现 `/`、`\` 或 `..` 路径段。
 */
export function buildMailAttachmentLocalPath(dir: string, messageId: string, part: string, name: string): string {
  const safeName: string = sanitizeMailAttachmentName(name);
  let baseName: string = safeName.length > 0 ? safeName : 'attachment';
  const dot: number = baseName.lastIndexOf('.');
  let stem: string = dot > 0 ? baseName.substring(0, dot) : baseName;
  let ext: string = mailAttachmentExtension(baseName);
  if (stem.trim().length === 0) {
    stem = 'attachment';
    ext = 'bin';
  }
  if (stem.length > 64) {
    stem = stem.substring(0, 64);
  }
  const key: string = tokenPart(messageId, 32) + '_' + shortHash(messageId) + '_'
    + tokenPart(part.replace(/\./g, '-'), 64);
  return dir + '/' + key + '_' + stem + '.' + ext;
}

function tokenPart(raw: string, maxLen: number): string {
  let out: string = '';
  for (let i: number = 0; i < raw.length && out.length < maxLen; i++) {
    const code: number = raw.charCodeAt(i);
    const isDigit: boolean = code >= 0x30 && code <= 0x39;
    const isUpper: boolean = code >= 0x41 && code <= 0x5a;
    const isLower: boolean = code >= 0x61 && code <= 0x7a;
    const isSafe: boolean = raw.charAt(i) === '_' || raw.charAt(i) === '-';
    if (isDigit || isUpper || isLower || isSafe) {
      out += raw.charAt(i);
    } else {
      out += '_';
    }
  }
  return out.length > 0 ? out : 'x';
}

function shortHash(raw: string): string {
  let h: number = 0;
  for (let i: number = 0; i < raw.length; i++) {
    h = (h * 31 + raw.charCodeAt(i)) >>> 0;
  }
  return h.toString(16);
}

/** 稳定错误码 → i18n key（页面用 I18n.t 渲染；未知错误回退通用下载失败）。 */
export function mailAttachmentErrorKey(message: string): string {
  if (message === MAIL_ATT_ERR_PART_INVALID) {
    return 'mail.attachment.error.partInvalid';
  }
  if (message === MAIL_ATT_ERR_NOT_FOUND) {
    return 'mail.attachment.error.notFound';
  }
  if (message === MAIL_ATT_ERR_EMPTY) {
    return 'mail.attachment.error.empty';
  }
  if (message === MAIL_ATT_ERR_TOO_LARGE) {
    return 'mail.attachment.error.tooLarge';
  }
  if (message === MAIL_ATT_ERR_DECODE_FAILED) {
    return 'mail.attachment.error.decodeFailed';
  }
  if (message === MAIL_ATT_ERR_SESSION_EXPIRED) {
    return 'mail.attachment.error.sessionExpired';
  }
  if (message === MAIL_ATT_ERR_NETWORK_FAILED) {
    return 'mail.attachment.error.networkFailed';
  }
  if (message === MAIL_ATT_ERR_WRITE_FAILED) {
    return 'mail.attachment.error.writeFailed';
  }
  return 'mail.attachment.downloadFailed';
}
