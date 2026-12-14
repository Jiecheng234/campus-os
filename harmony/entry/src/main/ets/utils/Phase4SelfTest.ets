import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  encodeBase64, decodeBase64, sha256, generateUUID,
  bytesToHex, stringToUint8Array, uint8ArrayToString
} from './CryptoUtils';
import { decodeURLEncodedGBK } from './EncodingUtils';
import { I18nUtils } from './I18nUtils';
import {
  addDaysToDate, dateToWeekdayIndex, formatDateText, isValidDateText,
  mondayOfDate, normalizeTimeText, parseDateText, timeToMinutes, weekDatesOf,
} from './ScheduleDates';
import { CookieJar } from '../services/CookieJar';
import { StateManager } from '../state/StateManager';
import { AuthManager } from '../state/AuthManager';
import { LearningManager } from '../state/LearningManager';
import { ScheduleManager } from '../state/ScheduleManager';
import { AIChatManager } from '../state/AIChatManager';
import { SettingsManager } from '../state/SettingsManager';
import { runCourseRegSelfTest, CourseRegSelfTestSummary } from './CourseRegSelfTest';
import {
  TrustDeviceOutcome, TwoFactorVerifyStatus,
  isTwoFactorRequiredPage, resolveTwoFactorAction,
  classifyTrustDeviceResponse, parseTwoFactorVerifyResponse, resolveLearnRoamCallback
} from '../services/auth/AuthGuards';
import {
  isValidMailAttachmentPart, sanitizeMailAttachmentName, mailAttachmentExtension,
  mailAttachmentErrorKey, buildMailAttachmentLocalPath, MAIL_ATT_ERR_TOO_LARGE
} from '../services/campus/MailAttachmentGuard';
import { decodeAttachmentBodyBytes, estimateEncodedSize } from '../services/campus/MailService';

const DOMAIN: number = 0xCAFE;
const TAG: string = 'Phase4Test';

class TestRunner {
  static passed: number = 0;
  static failed: number = 0;

  static log(msg: string): void {
    hilog.info(DOMAIN, TAG, '%{public}s', msg);
  }

  static test(name: string, fn: () => boolean): void {
    let result: boolean = false;
    try {
      result = fn();
    } catch (e) {
      TestRunner.logFail(name, 'Exception: ' + (e instanceof Error ? e.message : 'unknown'));
      return;
    }
    if (result) {
      hilog.info(DOMAIN, TAG, 'PASS: %{public}s', name);
      TestRunner.passed = TestRunner.passed + 1;
    } else {
      TestRunner.logFail(name, 'Assertion failed');
    }
  }

  static logFail(name: string, detail: string): void {
    hilog.error(DOMAIN, TAG, 'FAIL: %{public}s — %{public}s', name, detail);
    TestRunner.failed = TestRunner.failed + 1;
  }
}

export function runPhase4SelfTest(): number {
  TestRunner.passed = 0;
  TestRunner.failed = 0;

  TestRunner.log('===== Phase4 Self-Test Start =====');

  runCryptoTests();
  runEncodingTests();
  runI18nTests();
  runCookieTests();
  runStateTests();
  runScheduleDateTests();
  runAuthGuardTests();
  runMailAttachmentTests();

  // T03 选课系统纯函数 fixture 自测（内嵌 fixture，无网络请求）
  const courseReg: CourseRegSelfTestSummary = runCourseRegSelfTest();
  const courseRegTotal: number = courseReg.passed + courseReg.failed;

  const total: number = TestRunner.passed + TestRunner.failed;
  TestRunner.log(`===== Phase4 Self-Test Done: ${TestRunner.passed}/${total} passed, ${TestRunner.failed} failed; CourseReg: ${courseReg.passed}/${courseRegTotal} passed, ${courseReg.failed} failed =====`);
  return TestRunner.failed + courseReg.failed;
}

function runCryptoTests(): void {
  TestRunner.test('Base64 round-trip', () => {
    const input: string = 'Hello CampusOS 2025!';
    const encoded: string = encodeBase64(input);
    const decoded: string = decodeBase64(encoded);
    return decoded === input;
  });

  TestRunner.test('Base64 empty string', () => {
    const encoded: string = encodeBase64('');
    const decoded: string = decodeBase64(encoded);
    return decoded === '';
  });

  TestRunner.test('SHA256 hash length', () => {
    const hash: string = sha256('test');
    return hash.length === 64;
  });

  TestRunner.test('UUID generation', () => {
    const id1: string = generateUUID();
    const id2: string = generateUUID();
    return id1.length >= 36 && id1 !== id2;
  });

  TestRunner.test('BytesToHex round-trip', () => {
    const input: Uint8Array = new Uint8Array([0x48, 0x65, 0x6C, 0x6C, 0x6F]);
    const hex: string = bytesToHex(input);
    return hex === '48656c6c6f';
  });

  TestRunner.test('String/Uint8 conversion', () => {
    const input: string = 'CampusOS';
    const bytes: Uint8Array = stringToUint8Array(input);
    const back: string = uint8ArrayToString(bytes);
    return back === input;
  });
}

function runEncodingTests(): void {
  TestRunner.test('Decode URL-encoded ASCII', () => {
    const result: string = decodeURLEncodedGBK('hello%20world');
    return result.indexOf('hello') >= 0;
  });

  TestRunner.test('Decode plain text passthrough', () => {
    const input: string = 'Hello World 2025';
    const result: string = decodeURLEncodedGBK(input);
    return result === input;
  });
}

function runI18nTests(): void {
  TestRunner.test('I18n format date short', () => {
    const date: Date = new Date(2025, 0, 15);
    const result: string = I18nUtils.formatDateShort(date);
    return result === '01/15';
  });

  TestRunner.test('I18n format relative time', () => {
    const result: string = I18nUtils.formatRelativeTime(new Date().toISOString());
    return result.length > 0;
  });

  TestRunner.test('I18n isZh default', () => {
    return I18nUtils.isZh() === true;
  });
}

function runCookieTests(): void {
  TestRunner.test('CookieJar set and get', () => {
    const jar: CookieJar = new CookieJar();
    jar.setFromResponse('https://tsinghua.edu.cn', 'session=abc123; Path=/; Domain=tsinghua.edu.cn');
    const cookieStr: string = jar.getCookieString('https://tsinghua.edu.cn/index');
    return cookieStr.indexOf('session=abc123') >= 0;
  });

  TestRunner.test('CookieJar clear', () => {
    const jar: CookieJar = new CookieJar();
    jar.setFromResponse('https://tsinghua.edu.cn', 'token=xyz');
    jar.clear();
    const cookieStr: string = jar.getCookieString('https://tsinghua.edu.cn');
    return cookieStr.length === 0;
  });

  TestRunner.test('CookieJar serialize/deserialize', () => {
    const jar: CookieJar = new CookieJar();
    jar.setFromResponse('https://tsinghua.edu.cn', 'session=s1');
    jar.setFromResponse('https://tsinghua.edu.cn', 'token=t1');
    const serialized: string = jar.serialize();
    const jar2: CookieJar = new CookieJar();
    jar2.deserialize(serialized);
    const cs: string = jar2.getCookieString('https://tsinghua.edu.cn');
    return cs.indexOf('session=s1') >= 0 && cs.indexOf('token=t1') >= 0;
  });
}

function runStateTests(): void {
  TestRunner.test('AuthManager reset', () => {
    AuthManager.reset();
    return AuthManager.isLoggedIn() === false;
  });

  TestRunner.test('AuthManager login flow', () => {
    AuthManager.startLogin();
    AuthManager.loginSuccess();
    const isLogged: boolean = AuthManager.isLoggedIn();
    AuthManager.reset();
    return isLogged === true;
  });

  TestRunner.test('LearningManager empty state', () => {
    const courses = LearningManager.getCourses();
    return courses.length === 0;
  });

  TestRunner.test('ScheduleManager personal events returns array', () => {
    // 评审修复：删除依赖「缓存尚未加载」的 length === 0 断言（时序 flaky ——
    // 启动自检与 PersonalEventStore 懒加载的先后无保证），只断言返回值为数组。
    return Array.isArray(ScheduleManager.listPersonalEvents());
  });

  TestRunner.test('AIChatManager create conversation', () => {
    const conv = AIChatManager.createConversation();
    const convId: string = conv.id;
    AIChatManager.deleteConversation(convId);
    return convId.length > 0;
  });

  TestRunner.test('SettingsManager locale', () => {
    // settings-integration 后 setLocale 会持久化：此处以「当前值」做幂等往返，
    // 避免启动自检把用户已持久化的语言偏好覆盖为硬编码值。
    const before: string = SettingsManager.getLocale();
    SettingsManager.setLocale(before);
    const locale: string = SettingsManager.getLocale();
    return locale === before;
  });

  TestRunner.test('StateManager settings present', () => {
    // settings-integration 后偏好持久化：demoMode 可能为用户保持的任意值，
    // 此处仅校验设置对象已就绪（locale 恒有值：默认 zh 或持久化值）
    return StateManager.settings.locale.length > 0;
  });
}

/** auth-2fa-trust-recovery：AuthGuards 纯函数断言（2FA 判定 / 动作选择 / 信任分类 / 验证解析，FR-016） */
function runAuthGuardTests(): void {
  // US5：2FA 判定只认中文「二次认证」标记（正向）
  TestRunner.test('AuthGuards 2FA page by Chinese mark', () => {
    return isTwoFactorRequiredPage('<div>二次认证</div>') === true &&
      isTwoFactorRequiredPage('<html>登录成功</html>') === false;
  });

  // US5：成功页含 /b/doubleAuth/login 地址字符串但不含中文标记 → 不判定为 2FA（T036）
  TestRunner.test('AuthGuards URL-only success page not 2FA', () => {
    const successPage: string = '<html><script>var u="/b/doubleAuth/login";</script>登录成功。正在重定向到</html>';
    return isTwoFactorRequiredPage(successPage) === false;
  });

  // US4：TOTP 与微信/短信的动作选择（FR-013）
  TestRunner.test('AuthGuards two-factor action by method', () => {
    return resolveTwoFactorAction('totp') === 'VERITY_TOTP_CODE' &&
      resolveTwoFactorAction('wechat') === 'VERITY_CODE' &&
      resolveTwoFactorAction('mobile') === 'VERITY_CODE' &&
      resolveTwoFactorAction('') === 'VERITY_CODE';
  });

  // US1/US2：信任登记响应四分类（成功 / 错误消息含「上限」/ 非 JSON / HTTP 异常空占位）
  TestRunner.test('AuthGuards trust device response classify', () => {
    return classifyTrustDeviceResponse('{"result":"success"}') === TrustDeviceOutcome.SUCCESS &&
      classifyTrustDeviceResponse('{"result":"error","msg":"信任浏览器数量已达到上限"}') === TrustDeviceOutcome.QUOTA_FULL &&
      classifyTrustDeviceResponse('<html>not json</html>') === TrustDeviceOutcome.FAILED &&
      classifyTrustDeviceResponse('') === TrustDeviceOutcome.FAILED;
  });

  // US4：验证响应解析（成功取重定向 / 失败带消息 / 缺重定向地址归类）
  TestRunner.test('AuthGuards 2FA verify response parse', () => {
    const ok = parseTwoFactorVerifyResponse('{"result":"success","object":{"redirectUrl":"/do/off/ui/auth/login/success"}}');
    const fail = parseTwoFactorVerifyResponse('{"result":"error","msg":"验证码错误"}');
    const missing = parseTwoFactorVerifyResponse('{"result":"success"}');
    return ok.status === TwoFactorVerifyStatus.SUCCESS && ok.redirectUrl.length > 0 &&
      fail.status === TwoFactorVerifyStatus.FAILED && fail.message.length > 0 &&
      missing.status === TwoFactorVerifyStatus.MISSING_REDIRECT;
  });
  TestRunner.test('AuthGuards learn roam callback uses upstream href', () => {
    const f: string = resolveLearnRoamCallback(
      '<html><a href="https://learn.tsinghua.edu.cn/f/j_spring_security_thauth_roaming_entry?ticket=abc-123">继续</a></html>');
    const b: string = resolveLearnRoamCallback(
      '<A HREF="https://learn.tsinghua.edu.cn/b/j_spring_security_thauth_roaming_entry?ticket=old">继续</A>');
    return f === 'https://learn.tsinghua.edu.cn/f/j_spring_security_thauth_roaming_entry?ticket=abc-123'
      && b === 'https://learn.tsinghua.edu.cn/b/j_spring_security_thauth_roaming_entry?ticket=old'
      && resolveLearnRoamCallback('<a href="https://evil.example/f/foo?ticket=x">x</a>') === ''
      && resolveLearnRoamCallback('<a href="https://learn.tsinghua.edu.cn/f/foo">x</a>') === '';
  });
}

/** mail-attachments（T08）：附件 part 白名单、文件名清洗与错误码映射纯函数断言 */
function runMailAttachmentTests(): void {
  TestRunner.test('MailAttachment valid/invalid part', () => {
    return isValidMailAttachmentPart('1') && isValidMailAttachmentPart('1.6')
      && isValidMailAttachmentPart('1.2.3')
      && !isValidMailAttachmentPart('')
      && !isValidMailAttachmentPart('../2')
      && !isValidMailAttachmentPart('1..2')
      && !isValidMailAttachmentPart('1.')
      && !isValidMailAttachmentPart('1.a');
  });
  TestRunner.test('MailAttachment sanitize traversal names', () => {
    const a: string = sanitizeMailAttachmentName('../../evil.pdf');
    const b: string = sanitizeMailAttachmentName('a/b\\c<div>.pdf');
    return a.length > 0 && a.indexOf('/') < 0 && a.indexOf('\\') < 0 && a.indexOf('..') < 0
      && a.indexOf('.') !== 0
      && b.length > 0 && b.indexOf('/') < 0 && b.indexOf('\\') < 0 && b.indexOf('<') < 0;
  });
  TestRunner.test('MailAttachment sanitize empty/dots/long/control', () => {
    const s: string = sanitizeMailAttachmentName('a'.repeat(200) + '.pdf');
    return sanitizeMailAttachmentName('..') === ''
      && sanitizeMailAttachmentName(' . ') === ''
      && sanitizeMailAttachmentName('a\nb\tc:.pdf').indexOf('\n') < 0
      && s.length <= 120 && s.indexOf('.') !== 0;
  });
  TestRunner.test('MailAttachment extension and error keys', () => {
    return mailAttachmentExtension('Training visa .PDF') === 'pdf'
      && mailAttachmentExtension('README') === 'bin'
      && mailAttachmentExtension('a.bad ext') === 'bin'
      && mailAttachmentErrorKey(MAIL_ATT_ERR_TOO_LARGE) === 'mail.attachment.error.tooLarge'
      && mailAttachmentErrorKey('unknown') === 'mail.attachment.downloadFailed';
  });
  TestRunner.test('MailAttachment local path stays inside private dir', () => {
    const dir: string = '/data/app/mail_attachments';
    const p1: string = buildMailAttachmentLocalPath(dir, '../msg/../../x', '1.6', '../../evil.pdf');
    const p2: string = buildMailAttachmentLocalPath(dir, '../msg/../../x', '1.7', '../../evil.pdf');
    return p1.startsWith(dir + '/') && p1.indexOf('..') < 0 && p1.indexOf('\\') < 0
      && p1 !== p2
      && buildMailAttachmentLocalPath(dir, 'msg', '1', '').startsWith(dir + '/');
  });
  TestRunner.test('MailAttachment decode base64/plain/QP bytes', () => {
    const b64: Uint8Array = decodeAttachmentBodyBytes('SGVsbG8=\r\n', 'Base64');
    const qp: Uint8Array = decodeAttachmentBodyBytes('A=42C=\r\nD', 'quoted-printable');
    const plain: Uint8Array = decodeAttachmentBodyBytes('hi', '7bit');
    let rejected: boolean = false;
    try {
      decodeAttachmentBodyBytes('AAA!AAAA', 'base64');
    } catch (e) {
      rejected = e instanceof Error && e.message === 'attachment_decode_failed';
    }
    return b64.length === 5 && b64[0] === 72 && b64[4] === 111
      && qp.length === 4 && qp[0] === 65 && qp[3] === 68
      && plain.length === 2 && rejected;
  });
  TestRunner.test('MailAttachment size estimate case-insensitive', () => {
    return estimateEncodedSize('QUJD', 'Base64') === 3
      && estimateEncodedSize('QUJD', 'base64') === 3;
  });
}

/** schedule-personal-events：ScheduleDates 纯函数断言（非法输入、进位、归一、周一映射） */
function runScheduleDateTests(): void {
  TestRunner.test('ScheduleDates reject invalid date', () => {
    return isValidDateText('2026-02-31') === false && isValidDateText('2026-13-01') === false &&
      isValidDateText('2026-1-01') === false && isValidDateText('not-a-date') === false;
  });

  TestRunner.test('ScheduleDates parse & format round-trip', () => {
    const d: Date | undefined = parseDateText('2026-02-28');
    return isValidDateText('2026-02-28') === true && d !== undefined &&
      formatDateText(d) === '2026-02-28' && parseDateText('2026-02-31') === undefined;
  });

  TestRunner.test('ScheduleDates normalize time', () => {
    return normalizeTimeText('9:05') === '09:05' && normalizeTimeText('23:59') === '23:59' &&
      normalizeTimeText('24:00') === '' && normalizeTimeText('12:60') === '' &&
      normalizeTimeText('0905') === '';
  });

  TestRunner.test('ScheduleDates time to minutes', () => {
    return timeToMinutes('09:05') === 545 && timeToMinutes('9:05') === 545 &&
      timeToMinutes('00:00') === 0 && timeToMinutes('bad') === -1;
  });

  TestRunner.test('ScheduleDates weekday & monday mapping', () => {
    // 2026-11-05 为周四（周一=0 下标 3），所在周周一为 2026-11-02
    return dateToWeekdayIndex('2026-11-05') === 3 && mondayOfDate('2026-11-05') === '2026-11-02' &&
      dateToWeekdayIndex('2026-11-02') === 0 && dateToWeekdayIndex('bad') === -1;
  });

  TestRunner.test('ScheduleDates add days & week dates', () => {
    const week: string[] = weekDatesOf('2026-11-02');
    return addDaysToDate('2026-11-02', -1) === '2026-11-01' &&
      addDaysToDate('2026-11-30', 1) === '2026-12-01' &&
      week.length === 7 && week[0] === '2026-11-02' && week[6] === '2026-11-08' &&
      weekDatesOf('bad').length === 0;
  });
}
