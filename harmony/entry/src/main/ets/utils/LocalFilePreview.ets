/**
 * LocalFilePreview — 通用本地文件预览 / 另存为 / MIME 推断（T08 从 LearningFileStore 抽离）。
 *
 * 供学习资料（FileDetailPage → LearningFileStore）与邮件附件（MailAttachmentStore）共用：
 *   - open：确认文件存在 → Preview Kit 系统预览优先 → startAbility(viewData) + 临时读权限回退；
 *   - exportTo：系统 DocumentViewPicker 另存为用户选择的位置（ok / cancelled / failed）；
 *   - guessMimeType：按扩展名给出 MIME，未知返回空串交由系统按后缀判断。
 * 不接收网络 URL；只操作调用方给出的本地文件路径。
 */
import { common, Want, wantConstant } from '@kit.AbilityKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { filePreview } from '@kit.PreviewKit';
import { Log } from './Logger';

export class LocalFilePreview {
  /** 按扩展名给出 MIME（对照 Preview Kit 支持类型表）；无法确定返回空串（系统按后缀判断） */
  static guessMimeType(fileName: string): string {
    const ext: string = LocalFilePreview.extOf(fileName);
    if (ext === 'txt') {
      return 'text/plain';
    }
    if (ext === 'html' || ext === 'htm') {
      return 'text/html';
    }
    if (ext === 'xml') {
      return 'text/xml';
    }
    if (ext === 'csv') {
      return 'text/csv';
    }
    if (ext === 'pdf') {
      return 'application/pdf';
    }
    if (ext === 'doc') {
      return 'application/msword';
    }
    if (ext === 'docx') {
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    }
    if (ext === 'xls') {
      return 'application/vnd.ms-excel';
    }
    if (ext === 'xlsx') {
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    }
    if (ext === 'ppt') {
      return 'application/vnd.ms-powerpoint';
    }
    if (ext === 'pptx') {
      return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
    }
    if (ext === 'jpg' || ext === 'jpeg') {
      return 'image/jpeg';
    }
    if (ext === 'png') {
      return 'image/png';
    }
    if (ext === 'gif') {
      return 'image/gif';
    }
    if (ext === 'webp') {
      return 'image/webp';
    }
    if (ext === 'bmp') {
      return 'image/bmp';
    }
    if (ext === 'svg') {
      return 'image/svg+xml';
    }
    if (ext === 'mp4') {
      return 'video/mp4';
    }
    if (ext === 'mp3') {
      return 'audio/mpeg';
    }
    if (ext === 'wav') {
      return 'audio/x-wav';
    }
    if (ext === 'zip') {
      return 'application/zip';
    }
    return '';
  }

  /**
   * 打开本地文件：Preview Kit 优先，startAbility(viewData) 回退。
   * 目标不存在直接返回 false（不拉起空 URI）。只看本地路径，不接受 remote URL。
   */
  static async open(context: common.UIAbilityContext, path: string, title: string): Promise<boolean> {
    try {
      fileIo.statSync(path);
    } catch (e) {
      Log.i('LocalPreview', 'OPEN target missing');
      return false;
    }
    const uri: string = fileUri.getUriFromPath(path);
    const mimeType: string = LocalFilePreview.guessMimeType(path);
    const previewTitle: string = title.length > 0 ? title : 'download';
    try {
      const previewInfo: filePreview.PreviewInfo = {
        title: previewTitle,
        uri: uri,
        mimeType: mimeType
      };
      await filePreview.openPreview(context, previewInfo);
      Log.i('LocalPreview', 'OPEN preview ok');
      return true;
    } catch (e) {
      Log.i('LocalPreview', 'OPEN preview fallback');
    }
    try {
      const want: Want = {
        action: 'ohos.want.action.viewData',
        uri: uri,
        // 临时授权读：接收方应用需要读该 URI 的权限
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION
      };
      if (mimeType.length > 0) {
        want.type = mimeType;
      }
      await context.startAbility(want);
      Log.i('LocalPreview', 'OPEN startAbility ok');
      return true;
    } catch (e) {
      Log.i('LocalPreview', 'OPEN all failed');
      return false;
    }
  }

  /**
   * 另存为：打开系统文件选择器，把已下载文件复制到用户可见位置。
   * 返回 'ok' / 'cancelled' / 'failed'。
   */
  static async exportTo(context: common.UIAbilityContext, path: string, suggestedName: string): Promise<string> {
    try {
      const ext: string = LocalFilePreview.extOf(path);
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      let name: string = suggestedName.trim();
      if (name.length === 0) {
        name = ext.length > 0 ? 'download.' + ext : 'download';
      }
      options.newFileNames = [name];
      if (ext.length > 0) {
        options.fileSuffixChoices = ['.' + ext];
      }
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const uris: string[] = await documentPicker.save(options);
      if (uris.length === 0) {
        return 'cancelled';
      }
      const src: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      let dst: fileIo.File | undefined = undefined;
      try {
        dst = fileIo.openSync(uris[0],
          fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
        fileIo.copyFileSync(src.fd, dst.fd);
      } finally {
        fileIo.closeSync(src);
        if (dst !== undefined) {
          fileIo.closeSync(dst);
        }
      }
      Log.i('LocalPreview', 'EXPORT ok');
      return 'ok';
    } catch (e) {
      Log.w('LocalPreview', 'EXPORT failed');
      return 'failed';
    }
  }

  /** 取小写 ASCII 扩展名（非纯字母数字视为无扩展名） */
  private static extOf(name: string): string {
    const idx: number = name.lastIndexOf('.');
    if (idx < 0 || idx === name.length - 1) {
      return '';
    }
    const ext: string = name.substring(idx + 1).toLowerCase();
    for (let i: number = 0; i < ext.length; i++) {
      const code: number = ext.charCodeAt(i);
      const isDigit: boolean = code >= 0x30 && code <= 0x39;
      const isLower: boolean = code >= 0x61 && code <= 0x7a;
      if (!isDigit && !isLower) {
        return '';
      }
    }
    return ext;
  }
}
