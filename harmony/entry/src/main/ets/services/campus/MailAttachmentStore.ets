/**
 * MailAttachmentStore — 邮件附件本地存储与打开（T08）。
 *
 * - 只写入应用私有 filesDir/mail_attachments/；路径由安全 token + part + 清洗后文件名确定，
 *   不接受远程 URL / 路径片段；同名不同 part 不碰撞。
 * - 下载：MailService.downloadAttachment 取原始字节 → 唯一 tmp 写入并校验字节数 →
 *   备份旧文件 → rename 原子替换；失败清理 tmp 并恢复旧文件。按最终路径 in-flight 去重。
 * - 打开/另存为委托共享 LocalFilePreview（与学习资料 FileDetailPage 复用同一实现）。
 * - 抛出的错误为稳定英文错误码或 MailService 的稳定码；不记录附件内容/敏感信息。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { MailAttachment, MailService } from './MailService';
import { SessionManager } from '../auth/SessionManager';
import { Log } from '../../utils/Logger';
import { LocalFilePreview } from '../../utils/LocalFilePreview';
import {
  MAIL_ATTACHMENT_MAX_BYTES,
  MAIL_ATT_ERR_EMPTY,
  MAIL_ATT_ERR_PART_INVALID,
  MAIL_ATT_ERR_TOO_LARGE,
  MAIL_ATT_ERR_WRITE_FAILED,
  buildMailAttachmentLocalPath,
  isValidMailAttachmentPart,
  sanitizeMailAttachmentName,
} from './MailAttachmentGuard';

const MAIL_ATTACHMENT_DIR_NAME: string = 'mail_attachments';
const inflightMailAttachmentDownloads: Map<string, Promise<string>> = new Map();

export class MailAttachmentStore {
  /** 附件私有目录：filesDir/mail_attachments */
  static dir(context: common.UIAbilityContext): string {
    return context.filesDir + '/' + MAIL_ATTACHMENT_DIR_NAME;
  }

  /**
   * 确定性本地路径：dir/<msgToken>_<msgHash>_<partToken>_<stem>.<ext>。
   * 所有片段只来自白名单清洗；任何情况下结果必须仍位于 dir 下。
   */
  static localPath(context: common.UIAbilityContext, messageId: string, part: string, name: string): string {
    const dir: string = MailAttachmentStore.dir(context);
    return buildMailAttachmentLocalPath(dir, messageId, part, name);
  }

  /** 已下载探测：确定性路径存在则返回本地路径，否则空串（不抛错） */
  static downloadedPath(context: common.UIAbilityContext, messageId: string, part: string, name: string): string {
    const path: string = MailAttachmentStore.localPath(context, messageId, part, name);
    try {
      fileIo.statSync(path);
      return path;
    } catch (e) {
      return '';
    }
  }

  /**
   * 下载并落盘：成功返回本地路径；失败抛稳定错误码，不产生半成品/不破坏已存在的旧文件。
   * 同一 messageId+part+name 的并发下载共享同一 Promise。
   */
  static async download(context: common.UIAbilityContext, messageId: string,
    attachment: MailAttachment): Promise<string> {
    if (messageId.trim().length === 0 || !isValidMailAttachmentPart(attachment.part)) {
      throw new Error(MAIL_ATT_ERR_PART_INVALID);
    }
    const finalPath: string = MailAttachmentStore.localPath(context, messageId, attachment.part, attachment.name);
    const dir: string = MailAttachmentStore.dir(context);
    if (!MailAttachmentStore.isInsideDir(finalPath, dir)) {
      throw new Error(MAIL_ATT_ERR_WRITE_FAILED);
    }
    const existing: string = MailAttachmentStore.downloadedPath(
      context, messageId, attachment.part, attachment.name);
    if (existing.length > 0) {
      return existing;
    }
    const inflight: Promise<string> | undefined = inflightMailAttachmentDownloads.get(finalPath);
    if (inflight !== undefined) {
      return inflight;
    }
    const task: Promise<string> = MailAttachmentStore.doDownload(
      context, messageId, attachment, finalPath, dir);
    inflightMailAttachmentDownloads.set(finalPath, task);
    try {
      return await task;
    } finally {
      inflightMailAttachmentDownloads.delete(finalPath);
    }
  }

  private static async doDownload(context: common.UIAbilityContext, messageId: string,
    attachment: MailAttachment, finalPath: string, dir: string): Promise<string> {
    const service: MailService = SessionManager.getMailService();
    const bytes: Uint8Array = await service.downloadAttachment(messageId, attachment.part);
    if (bytes.length === 0) {
      throw new Error(MAIL_ATT_ERR_EMPTY);
    }
    if (bytes.length > MAIL_ATTACHMENT_MAX_BYTES) {
      throw new Error(MAIL_ATT_ERR_TOO_LARGE);
    }
    MailAttachmentStore.ensureDir(dir);
    if (!MailAttachmentStore.isInsideDir(finalPath, dir)) {
      throw new Error(MAIL_ATT_ERR_WRITE_FAILED);
    }
    const tmpPath: string = finalPath + '.tmp-' + Date.now() + '-'
      + Math.random().toString(36).substring(2, 8);
    MailAttachmentStore.removeIfExists(tmpPath);
    let opened: fileIo.File | undefined = undefined;
    try {
      opened = fileIo.openSync(tmpPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      const body: ArrayBuffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
      const written: number = fileIo.writeSync(opened.fd, body);
      if (written !== bytes.length) {
        throw new Error('Short write');
      }
      fileIo.closeSync(opened);
      opened = undefined;
    } catch (e) {
      if (opened !== undefined) {
        try {
          fileIo.closeSync(opened);
        } catch (e2) {
          // 清理路径不因关闭失败而跳过
        }
      }
      MailAttachmentStore.removeIfExists(tmpPath);
      throw new Error(MAIL_ATT_ERR_WRITE_FAILED);
    }
    const bakPath: string = finalPath + '.bak-' + Date.now() + '-'
      + Math.random().toString(36).substring(2, 8);
    let hadOld: boolean = false;
    try {
      fileIo.statSync(finalPath);
      hadOld = true;
      fileIo.renameSync(finalPath, bakPath);
    } catch (e) {
      let stillExists: boolean = false;
      try {
        fileIo.statSync(finalPath);
        stillExists = true;
      } catch (e2) {
        stillExists = false;
      }
      if (stillExists) {
        MailAttachmentStore.removeIfExists(tmpPath);
        throw new Error(MAIL_ATT_ERR_WRITE_FAILED);
      }
      hadOld = false;
    }
    try {
      fileIo.renameSync(tmpPath, finalPath);
    } catch (e) {
      if (hadOld) {
        try {
          fileIo.renameSync(bakPath, finalPath);
        } catch (e2) {
          Log.w('MailAtt', 'ATT_BAK_RESTORE_FAILED');
        }
      }
      MailAttachmentStore.removeIfExists(tmpPath);
      throw new Error(MAIL_ATT_ERR_WRITE_FAILED);
    }
    MailAttachmentStore.removeIfExists(bakPath);
    Log.i('MailAtt', 'ATT_SAVED bytes=%{public}d', bytes.length);
    return finalPath;
  }

  /** 打开已下载附件：复用 LocalFilePreview（Preview Kit 优先、startAbility 回退） */
  static async openDownloaded(context: common.UIAbilityContext, path: string, name: string): Promise<boolean> {
    if (!MailAttachmentStore.isInsideDir(path, MailAttachmentStore.dir(context))) {
      return false;
    }
    const safeName: string = sanitizeMailAttachmentName(name);
    return LocalFilePreview.open(context, path, safeName.length > 0 ? safeName : 'attachment');
  }

  /** 另存为：复用 LocalFilePreview 的系统文件选择器导出（'ok' / 'cancelled' / 'failed'） */
  static async exportDownloaded(context: common.UIAbilityContext, path: string, name: string): Promise<string> {
    if (!MailAttachmentStore.isInsideDir(path, MailAttachmentStore.dir(context))) {
      return 'failed';
    }
    const safeName: string = sanitizeMailAttachmentName(name);
    return LocalFilePreview.exportTo(context, path, safeName.length > 0 ? safeName : 'attachment');
  }

  /** 路径必须严格位于私有附件目录下且 leaf 不含分隔符/上跳 */
  private static isInsideDir(finalPath: string, dir: string): boolean {
    const prefix: string = dir + '/';
    if (!finalPath.startsWith(prefix)) {
      return false;
    }
    const leaf: string = finalPath.substring(prefix.length);
    if (leaf.length === 0 || leaf.indexOf('/') >= 0 || leaf.indexOf('\\') >= 0) {
      return false;
    }
    return leaf !== '.' && leaf !== '..';
  }

  /** 创建目录（递归）：已存在视为成功；创建后仍不存在才报错 */
  private static ensureDir(dir: string): void {
    try {
      fileIo.mkdirSync(dir, true);
      return;
    } catch (e) {
      // 递归创建抛错（多为已存在）：回查确认
    }
    try {
      fileIo.statSync(dir);
    } catch (e) {
      throw new Error(MAIL_ATT_ERR_WRITE_FAILED);
    }
  }

  private static removeIfExists(path: string): void {
    try {
      fileIo.unlinkSync(path);
    } catch (e) {
      // 目标不存在即视为成功
    }
  }
}
