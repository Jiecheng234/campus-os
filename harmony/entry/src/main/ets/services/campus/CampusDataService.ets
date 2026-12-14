/**
 * ============================================================================
 * CampusDataService — 校园真实数据接入服务（learn 域 + 教务 zhjw 域）
 * ============================================================================
 *
 * 【数据接入总览】（均需先经 TsinghuaAuthService 完成 learn 激活拿到 _csrf）：
 *   - fetchCourses          课程列表（先取学期 ID，再取课程；URL 含 /wlxt/ 段）
 *   - fetchHomework         作业（按课程遍历 Wj/Yjwg/Ypg 三状态端点，POST aoData）
 *   - fetchNotifications    通知（POST aoData；内容 ggnr 是 Base64 编码 HTML）
 *   - fetchFiles            课件文件（GET；object 可能是数组或 {resultsList}）
 *   - fetchHomeworkDetail   作业详情（GET viewCj 页 HTML 解析作业要求/附件）
 *   - fetchScheduleEvents   课表（教务 zhjw JSONP，需先 ensureRegistrarRoam 教务激活）
 *   - fetchGrades           成绩（教务 zhjw HTML 表格，漫游 yyfwid 与课表不同）
 *   - fetchNewsList         校园资讯（info 门户 JSON，object.dataList）
 *
 * 【learn API 通用规则】：
 *   - URL 用 withCsrf(url, csrf) 拼 _csrf 参数
 *   - aoData 是 [{"name":"wlkcid","value":"课程id"}] 的 JSON 字符串，POST urlencoded 提交
 *   - 响应数据行通常在 object.aaData 或 object.resultsList
 *
 * 【CSRF 区分】：
 *   - learn csrf（getCsrfToken）     learn 学生首页提取，用于 learn API
 *   - WebVPN csrf（getWebvpnCsrf）   cookieSync 接口提取 XSRF-TOKEN，用于教务等漫游
 *
 * 参考：原项目 src/services/campus/learningAdapter.ts、scheduleService.ts
 * ============================================================================
 */
import { HttpClient, HttpResponse, HttpBytesResponse } from '../HttpClient';
import { SessionManager } from '../auth/SessionManager';
import { TsinghuaAuthService } from '../auth/TsinghuaAuthService';
import { Log } from '../../utils/Logger';
import { decodeBase64 } from '../../utils/CryptoUtils';
import { gb2312PercentEncode } from '../../utils/EncodingUtils';
import { parseDeadlineMs } from '../../utils/DeadlineFormat';
import { webview } from '@kit.ArkWeb';
import { DORM_HEALTH_YYFWID } from '../WebvpnConstants';

const LEARN_BASE: string = 'https://learn.tsinghua.edu.cn';
const SCHEDULE_BASE: string = 'https://webvpn.tsinghua.edu.cn/http/77726476706e69737468656265737421eaff4b8b69336153301c9aa596522b20bc86e6e559a9b290';
/** info 门户 webvpn 前缀（新闻列表/详情等，对齐原项目 ENDPOINTS.newsRedirectBase） */
const INFO_BASE: string = 'https://webvpn.tsinghua.edu.cn/https/77726476706e69737468656265737421f9f9479369247b59700f81b9991b2631506205de';

/** 宿舍电费 webvpn token（对齐原项目 ELE_TOKEN，GBK 后端） */
const ELE_TOKEN: string = '77726476706e69737468656265737421fdee49932a3526446d0187ab9040227bca90a6e14cc9';
/** 电费余额详情页（只读） */
const ELE_REMAINDER_URL: string = 'https://webvpn.tsinghua.edu.cn/http/' + ELE_TOKEN + '/Netweb_List/Netweb_Home_electricity_Detail.aspx';
/** 充值着陆页（含房间信息隐藏 input，只读解析房间信息用） */
const ELE_RECHARGE_URL: string = 'https://webvpn.tsinghua.edu.cn/http/' + ELE_TOKEN + '/netweb_user/recharge_ele.aspx';
/** 缴费记录 */
const ELE_PAY_RECORD_URL: string = 'https://webvpn.tsinghua.edu.cn/http/' + ELE_TOKEN + '/Netweb_List/netweb_ele_pay_record.aspx';
/** 电费子系统 id-roam payload（对齐原项目 SUBSYSTEM_YYFWID.dormElectricity） */
const ELE_YYFWID: string = '0a993de7e533cd43a594459abdcab27d/1';
/** 成绩漫游 yyfwid（对齐原项目 grades.ts：本科 / 研究生） */
const BKS_REPORT_YYFWID: string = 'B7EF0ADF9406335AD7905B30CD7B49B1';
const YJS_REPORT_YYFWID: string = 'E35232808C08C8C5F199F13BF6B7F5D0';

function pad2(n: number): string {
  return n < 10 ? '0' + String(n) : String(n);
}

/** learn 时间字段统一格式化为 "YYYY-MM-DD HH:mm"（兼容毫秒时间戳/字符串/null） */
function formatDateTime(value: Object | null | undefined): string {
  if (value === null || value === undefined) { return ''; }
  const text: string = String(value);
  if (text.length === 0 || text === 'null') { return ''; }
  let isDigits: boolean = true;
  for (let i: number = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (ch < '0' || ch > '9') { isDigits = false; break; }
  }
  if (isDigits && text.length >= 10) {
    let num: number = Number(text);
    if (text.length === 10) { num = num * 1000; }
    const d: Date = new Date(num);
    if (!isNaN(d.getTime())) {
      return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
    }
    return text;
  }
  if (text.length >= 10 && text.charAt(4) === '-') {
    return text.replace('T', ' ').substring(0, 16);
  }
  return text;
}

/** 常用命名实体（资讯标题/来源里高频出现 &ldquo; &middot; 等中文排版实体） */
const NAMED_HTML_ENTITIES: Record<string, string> = {
  'nbsp': ' ',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'ldquo': '\u201C',
  'rdquo': '\u201D',
  'lsquo': '\u2018',
  'rsquo': '\u2019',
  'mdash': '\u2014',
  'ndash': '\u2013',
  'hellip': '\u2026',
  'middot': '\u00B7',
  'bull': '\u2022',
  'times': '\u00D7',
  'divide': '\u00F7',
  'copy': '\u00A9',
  'reg': '\u00AE',
  'trade': '\u2122',
  'prime': '\u2032',
  'deg': '\u00B0',
};

/**
 * HTML 实体解码：数值（&#xHH; / &#DD;）→ 命名实体 → &amp; 最后。
 * &amp; 必须放最后，避免 "&amp;ldquo;" 这类已被转义的字面量被二次解码。
 */
function decodeHtmlEntities(value: string): string {
  let out: string = decodeNumericEntities(value);
  out = out.replace(/&([a-zA-Z][a-zA-Z0-9]*);/g, (m: string, name: string): string => {
    const hit: string | undefined = NAMED_HTML_ENTITIES[name.toLowerCase()];
    return hit !== undefined ? hit : m;
  });
  out = out.replace(/&amp;/g, '&');
  return out;
}

/** 去除 HTML 标签，保留文本与换行（用于通知/作业内容纯文本展示） */
function stripHtml(html: string): string {
  let s: string = html;
  // 先剥离 script/style 整块（大小写不敏感、跨行），避免块内文本与标签混入正文
  s = s.replace(/<script[\s\S]*?<\/script>/gi, '');
  s = s.replace(/<style[\s\S]*?<\/style>/gi, '');
  s = s.replace(/<br\s*\/?>/gi, '\n');
  s = s.replace(/<\/(p|div|li|tr|h[1-6])>/gi, '\n');
  s = s.replace(/<li>/gi, '· ');
  s = s.replace(/<[^>]+>/g, '');
  s = decodeHtmlEntities(s);
  // 压缩多余空行
  s = s.replace(/\n{3,}/g, '\n\n');
  return s.trim();
}

function withCsrf(url: string, csrf: string): string {
  const sep: string = url.indexOf('?') >= 0 ? '&' : '?';
  return url + sep + '_csrf=' + encodeURIComponent(csrf);
}

/** 倒序排序的索引包装（稳定排序：时间相等/不可解析时按原始下标保持相对顺序） */
class IndexedNotification {
  item: CampusNotification = new CampusNotification();
  index: number = 0;
}

/** 通知按发布时间倒序（不可解析的保持相对顺序，排在可解析项之后） */
function sortNotificationsByPublishTimeDesc(list: CampusNotification[]): CampusNotification[] {
  const indexed: IndexedNotification[] = [];
  for (let i: number = 0; i < list.length; i++) {
    const entry: IndexedNotification = new IndexedNotification();
    entry.item = list[i];
    entry.index = i;
    indexed.push(entry);
  }
  indexed.sort((a: IndexedNotification, b: IndexedNotification): number => {
    const msA: number = parseDeadlineMs(a.item.publishTime);
    const msB: number = parseDeadlineMs(b.item.publishTime);
    const validA: boolean = !isNaN(msA);
    const validB: boolean = !isNaN(msB);
    if (validA && validB) {
      if (msA !== msB) {
        return msB - msA;
      }
      return a.index - b.index;
    }
    if (validA) {
      return -1;
    }
    if (validB) {
      return 1;
    }
    return a.index - b.index;
  });
  const sorted: CampusNotification[] = [];
  for (let i: number = 0; i < indexed.length; i++) {
    sorted.push(indexed[i].item);
  }
  return sorted;
}

/** 数值 HTML 实体（&#xHH; / &#DD;）解码（对齐原项目 news.ts decodeText） */
function decodeNumericEntities(value: string): string {
  let out: string = value.replace(/&#x([0-9a-fA-F]+);/g, (m: string, hex: string): string => {
    return String.fromCharCode(parseInt(hex, 16));
  });
  out = out.replace(/&#(\d+);/g, (m: string, dec: string): string => {
    return String.fromCharCode(parseInt(dec, 10));
  });
  return out;
}

/** HTML 片段 → 纯文本（去标签 + 实体解码） */
function htmlCellText(cellHtml: string): string {
  return decodeHtmlEntities(cellHtml.replace(/<[^>]+>/g, '')).trim();
}

/**
 * 新闻详情 URL 归一（对齐原项目 news.ts buildNewsDetailUrl）：
 * info.tsinghua.edu.cn 直链 → 替换为 webvpn info 前缀；
 * 其他 http(s) 链接原样返回；相对路径拼到 info 前缀下。
 */
function buildNewsDetailUrl(url: string): string {
  const value: string = decodeHtmlEntities(url).trim();
  if (value.startsWith('http://info.tsinghua.edu.cn')) {
    return value.replace('http://info.tsinghua.edu.cn', INFO_BASE);
  }
  if (value.startsWith('https://info.tsinghua.edu.cn')) {
    return value.replace('https://info.tsinghua.edu.cn', INFO_BASE);
  }
  if (value.startsWith('http')) {
    return value;
  }
  return INFO_BASE + (value.startsWith('/') ? '' : '/') + value;
}

/**
 * 新闻详情文本解码（严格对齐原项目 news.ts decodeText）：
 * 数值实体 → &nbsp; → &amp; → &lt; → &gt; → &quot; → &#39;。
 * 注意 &amp; 在 &lt; 之前解码——info 门户 nr 字段是实体转义后的 HTML，
 * 需完整还原成真实标签后再交给 WebView 渲染。
 */
function decodeNewsText(value: string): string {
  let out: string = decodeNumericEntities(value);
  out = out.replace(/&nbsp;/g, ' ');
  out = out.replace(/&amp;/g, '&');
  out = out.replace(/&lt;/g, '<');
  out = out.replace(/&gt;/g, '>');
  out = out.replace(/&quot;/g, '"');
  out = out.replace(/&#39;/g, "'");
  return out.trim();
}

/** 新闻正文相对资源路径重写为 webvpn 绝对地址（对齐原项目 fixNewsAssets） */
function fixNewsAssets(html: string): string {
  let out: string = html.replace(/src=(["'])\/b\/ckeditor\/downloadFiles/g,
    (m: string, q: string): string => 'src=' + q + INFO_BASE + '/b/ckeditor/downloadFiles');
  out = out.replace(/href=(["'])\/b\/info\/wj\/download/g,
    (m: string, q: string): string => 'href=' + q + INFO_BASE + '/b/info/wj/download');
  return out;
}

/** 剥离 script 块（富文本渲染安全兜底，CSP 之外的二道防线） */
function stripScriptBlocks(html: string): string {
  return html.replace(/<script[\s\S]*?<\/script>/gi, '');
}

/**
 * 解析 <table cellspacing=1> 每个 <tr> 的**子节点序列**——严格对齐原项目
 * htmlSelect.childText / thu-info-lib getCheerioText(element, index) 语义：
 * cheerio 的 children 包含标签之间的文本节点（换行缩进）。
 *
 * 真实成绩表 HTML 的 tr 内容形如 "\n<td>..</td>\n<td>..</td>\n..."，
 * children = [text, td, text, td, ...]，因此原项目取列 childText(tr, 3/5/7/9/11)
 * 实际对应第 2/3/4/5/6 个 td（课程名/学分/等级/绩点/学期）。
 * 之前只数 td 用 3/5/7/9/11 索引导致整列错位（绩点取到空列 → GPA 0.00）。
 */
function parseGradeTableChildren(html: string): string[][] {
  const rows: string[][] = [];
  const tableMatch: RegExpExecArray | null = /<table[^>]*cellspacing="1"[^>]*>([\s\S]*?)<\/table>/i.exec(html);
  const tableHtml: string = tableMatch !== null ? tableMatch[1] : '';
  if (tableHtml.length === 0) {
    return rows;
  }
  const trRe: RegExp = /<tr[^>]*>([\s\S]*?)<\/tr>/gi;
  let trMatch: RegExpExecArray | null = trRe.exec(tableHtml);
  while (trMatch !== null) {
    rows.push(parseGradeRowChildren(trMatch[1]));
    trMatch = trRe.exec(tableHtml);
  }
  return rows;
}

/** 解析 <tr> 内部子节点序列：标签间文本节点与 td/th 单元格文本各占一席（文本节点 trim 后多为空串，仅占位） */
function parseGradeRowChildren(trHtml: string): string[] {
  const children: string[] = [];
  // 先剥离 HTML 注释块（真实表头有被注释掉的列，如 <!-- <td>考试时间</td>... -->）：
  // cheerio 把整个注释当 1 个子节点（text 为空），若不剥离，注释内的 <td> 会被正则
  // 误提取为伪单元格、未闭合的 "<!--" 残片会混入文本节点
  const cleaned: string = trHtml.replace(/<!--[\s\S]*?-->/g, '');
  const tagRe: RegExp = /<(t[dh])[^>]*>([\s\S]*?)<\/\1>/gi;
  let lastEnd: number = 0;
  let m: RegExpExecArray | null = tagRe.exec(cleaned);
  while (m !== null) {
    if (m.index > lastEnd) {
      // 相邻标签之间存在文本（换行缩进）→ cheerio 里是一个文本节点子项，占一个下标
      children.push(htmlCellText(cleaned.substring(lastEnd, m.index)));
    }
    children.push(htmlCellText(m[2]));
    lastEnd = m.index + m[0].length;
    m = tagRe.exec(cleaned);
  }
  return children;
}

/** 解析 JSONP（形如 m([...])，取首个 [ 到末个 ]） */
function parseJsonpArray(raw: string): Object[] {
  const start: number = raw.indexOf('[');
  const end: number = raw.lastIndexOf(']');
  if (start < 0 || end < 0 || end <= start) { return []; }
  try {
    return JSON.parse(raw.substring(start, end + 1)) as Object[];
  } catch (e) {
    return [];
  }
}

/** 课表日期归一为 YYYY-MM-DD（兼容 YYYYMMDD） */
function normalizeScheduleDate(value: string): string {
  const s: string = value.trim();
  if (s.length >= 10 && s.charAt(4) === '-') { return s.substring(0, 10); }
  if (s.length === 8) {
    return s.substring(0, 4) + '-' + s.substring(4, 6) + '-' + s.substring(6, 8);
  }
  return s;
}

function formatYmd(d: Date): string {
  return `${d.getFullYear()}${pad2(d.getMonth() + 1)}${pad2(d.getDate())}`;
}

function formatDash(d: Date): string {
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

export class CampusCourse {
  id: string = '';
  name: string = '';
  teacher: string = '';
  code: string = '';
}

export class CampusHomework {
  id: string = '';
  baseId: string = '';
  courseId: string = '';
  title: string = '';
  courseName: string = '';
  deadline: string = '';
  status: string = '';
  submitted: boolean = false;
  graded: boolean = false;
  url: string = '';
  grade: string = '';
  gradeContent: string = '';
}

export class CampusNotification {
  id: string = '';
  /** 课程归属外键（fetchNotifications 的课程循环写入；课程详情聚合与正文补拉用） */
  courseId: string = '';
  /** 课程名（与 courseId 同源写入；通知详情展示课程上下文） */
  courseName: string = '';
  title: string = '';
  publisher: string = '';
  publishTime: string = '';
  isNew: boolean = false;
  content: string = '';
}

export class CampusFile {
  id: string = '';
  fileId: string = '';
  /** 课程归属外键（fetchFiles 的课程循环写入；课程详情聚合用） */
  courseId: string = '';
  title: string = '';
  courseName: string = '';
  /** 服务端文件类型（wjlx，如 pdf/docx/pptx；用于下载扩展名与预览 MIME） */
  fileType: string = '';
  size: string = '';
  isNew: boolean = false;
  description: string = '';
  uploadTime: string = '';
  downloadUrl: string = '';
  previewUrl: string = '';
}

/** 作业详情（解析 viewCj 页面 HTML 得到） */
export class HomeworkDetailData {
  description: string = '';
  answerContent: string = '';
  attachments: string[] = [];
}

/** 课表事件（教务 zhjw JSONP） */
export class ScheduleEvent {
  id: string = '';
  date: string = '';
  title: string = '';
  location: string = '';
  startTime: string = '';
  endTime: string = '';
}

/** 成绩课程（教务 zhjw cj.cjCjbAll.do） */
export class CampusGrade {
  name: string = '';
  credit: number = 0;
  grade: string = '';
  point: number = 0;
  semester: string = '';
}

/** 成绩单汇总（GPA 计算对齐原项目 computeGpa：point 为 NaN 的 P/F 课不计学分绩） */
export class GradeReport {
  courses: CampusGrade[] = [];
  gpa: number = 0;
  totalCredit: number = 0;
  allCredit: number = 0;
}

/** 校园资讯条目（info 门户新闻 JSON） */
export class CampusNews {
  id: string = '';
  title: string = '';
  /** 详情页 URL（列表行 url 字段，实体解码后；空 URL 的行会被过滤，对齐原项目 normalizeRows） */
  url: string = '';
  date: string = '';
  source: string = '';
  channel: string = '';
  topped: boolean = false;
}

/** 新闻详情（info 门户 xxDto；无 xxid 时回退解析页面 HTML） */
export class CampusNewsDetail {
  title: string = '新闻详情';
  /** 纯文本正文（去标签 + 实体解码，WebView 不可用时的回退展示） */
  content: string = '';
  /** 富文本正文 HTML（对齐原项目 NewsDetail.content，供 Web 组件渲染） */
  contentHtml: string = '';
  attachments: string[] = [];
}

// ============================================================
// 教室查询（对齐原项目 classroom.ts；zhjw 域，漫游 yyfwid 与课表/成绩不同）
// ============================================================

/** 教室状态数值枚举（与上游 thu-info-lib 一致：0..5） */
export enum ClassroomStatus {
  TEACHING = 0,
  EXAM = 1,
  BORROWED = 2,
  DISABLED = 3,
  RESERVED_FOR_COMPAT = 4,
  AVAILABLE = 5,
}

/** 教学楼入口（searchName 保留 href 原值，通常为 GBK percent-encoded，如 %C1%F9%BD%CC） */
export class ClassroomBuilding {
  name: string = '';
  weekNumber: number = 0;
  searchName: string = '';
}

/** 一间教室的一周状态：status 长度 42 = 7 天 × 6 节（自周一起按行展开） */
export class ClassroomStateRow {
  name: string = '';
  status: ClassroomStatus[] = [];
}

export class ClassroomStateResult {
  validWeekNumbers: number[] = [];
  currentWeekNumber: number = 0;
  /** 当前周周一→周日 7 个日期串（不含括号） */
  datesOfCurrentWeek: string[] = [];
  classroomStates: ClassroomStateRow[] = [];
}

export class ClassroomPeriod {
  period: number = 0;
  label: string = '';
  timeRange: string = '';
}

/** 每天 6 个大节（与上游 status 数组 7×6 约定绑定，勿改数量） */
export const CLASSROOM_PERIODS: ClassroomPeriod[] = [
  { period: 1, label: '第1节', timeRange: '08:00-09:35' },
  { period: 2, label: '第2节', timeRange: '09:50-12:15' },
  { period: 3, label: '第3节', timeRange: '13:30-15:05' },
  { period: 4, label: '第4节', timeRange: '15:20-16:55' },
  { period: 5, label: '第5节', timeRange: '17:10-18:45' },
  { period: 6, label: '第6节', timeRange: '19:20-21:45' },
];

const CLASSROOM_YYFWID: string = '40470BB47E0849E9EF717983490BC964';
const CLASSROOM_LIST_URL: string =
  SCHEDULE_BASE + '/portal3rd.do?url=/portal3rd.do&m=jasJy_Xs_Js_index';
const CLASSROOM_STATE_PREFIX: string = SCHEDULE_BASE + '/pk.classroomctrl.do?m=qyClassroomState&classroom=';

/**
 * 解析教学楼列表（上游 $(".w30 a[href^=/http/]")，正则化实现）：
 * anchor 全扫 + href 以 /http/ 开头 + classroom=/weeknumber= 参数决定入选。
 */
function parseClassroomList(html: string): ClassroomBuilding[] {
  const result: ClassroomBuilding[] = [];
  const anchorRe = /<a\b[^>]*href="([^"]*)"[^>]*>([\s\S]*?)<\/a>/gi;
  let m: RegExpExecArray | null = anchorRe.exec(html);
  while (m !== null) {
    const hrefRaw: string = m[1];
    if (hrefRaw.startsWith('/http/')) {
      // href 中 & 可能以 &amp; 出现，先解实体再取参
      const href: string = decodeHtmlEntities(hrefRaw);
      const paramMatch = /classroom=([^&]+)&weeknumber=(\d+)/.exec(href);
      const name: string = decodeHtmlEntities(m[2].replace(/<[^>]+>/g, '')).trim();
      if (paramMatch !== null && name.length > 0) {
        const searchName: string = paramMatch[1];
        const week: number = Number(paramMatch[2]);
        if (searchName.length > 0 && !isNaN(week)) {
          const b: ClassroomBuilding = new ClassroomBuilding();
          b.name = name;
          b.weekNumber = week;
          b.searchName = searchName;
          result.push(b);
        }
      }
    }
    m = anchorRe.exec(html);
  }
  if (result.length === 0) {
    throw new Error('未能从教务系统解析到教学楼列表');
  }
  return result;
}

/** 解析教室状态页（周次下拉 / 本周日期 / scrollContent 状态表） */
function parseClassroomState(html: string, weekHint: number): ClassroomStateResult {
  const result: ClassroomStateResult = new ClassroomStateResult();
  result.currentWeekNumber = weekHint;

  // 可选周次：<select id="weeknumber"> 的 option value
  const selectMatch = /<select[^>]*id="weeknumber"[^>]*>([\s\S]*?)<\/select>/i.exec(html);
  if (selectMatch !== null) {
    const optionRe = /<option[^>]*value="(\d+)"/gi;
    let om: RegExpExecArray | null = optionRe.exec(selectMatch[1]);
    while (om !== null) {
      const v: number = Number(om[1]);
      if (!isNaN(v)) {
        result.validWeekNumbers.push(v);
      }
      om = optionRe.exec(selectMatch[1]);
    }
  }

  // 本周日期：前 7 个 colspan=6 单元格，形如 "周一(12-04)"，取括号内
  const colspanRe = /<t[dh]\b[^>]*\bcolspan=(?:"6"|6)(?![0-9])[^>]*>([\s\S]*?)<\/t[dh]>/gi;
  let cm: RegExpExecArray | null = colspanRe.exec(html);
  while (cm !== null && result.datesOfCurrentWeek.length < 7) {
    const text: string = decodeHtmlEntities(cm[1].replace(/<[^>]+>/g, ''));
    const dm = /\((.+?)\)/.exec(text);
    result.datesOfCurrentWeek.push(dm !== null ? dm[1] : '');
    cm = colspanRe.exec(html);
  }

  // 状态表：#scrollContent 内逐行（首 td=教室名，其余 td=状态格）
  const scrollIdx: number = html.indexOf('id="scrollContent"');
  if (scrollIdx < 0) {
    throw new Error('未能解析到教室数据（HTML 中无 scrollContent 区块）');
  }
  const block: string = html.substring(scrollIdx);
  const trRe = /<tr[^>]*>([\s\S]*?)<\/tr>/gi;
  let tm: RegExpExecArray | null = trRe.exec(block);
  while (tm !== null) {
    const row: ClassroomStateRow | null = parseClassroomStateRow(tm[1]);
    if (row !== null) {
      result.classroomStates.push(row);
    }
    tm = trRe.exec(block);
  }
  return result;
}

/** 单行解析：名取首个 td 文本（"6A101:60(人)"）；状态按 td class 映射枚举 */
function parseClassroomStateRow(rowHtml: string): ClassroomStateRow | null {
  const tdRe = /<td\b([^>]*)>([\s\S]*?)<\/td>/gi;
  const attrs: string[] = [];
  const bodies: string[] = [];
  let tm: RegExpExecArray | null = tdRe.exec(rowHtml);
  while (tm !== null) {
    attrs.push(tm[1]);
    bodies.push(tm[2]);
    tm = tdRe.exec(rowHtml);
  }
  if (bodies.length === 0) {
    return null;
  }
  const name: string = decodeHtmlEntities(bodies[0].replace(/<[^>]+>/g, '')).trim();
  if (name.length === 0) {
    return null;
  }
  const status: ClassroomStatus[] = [];
  for (let i: number = 1; i < attrs.length; i++) {
    status.push(classifyClassroomCell(attrs[i]));
  }
  if (status.length === 0) {
    return null;
  }
  const row: ClassroomStateRow = new ClassroomStateRow();
  row.name = name;
  row.status = status;
  return row;
}

/** class 含 onteaching/onexam/onborrowed/ondisabled 之一 → 对应枚举，否则空闲 */
function classifyClassroomCell(tdAttr: string): ClassroomStatus {
  const clsMatch = /class\s*=\s*(?:"([^"]*)"|'([^']*)')/i.exec(tdAttr);
  if (clsMatch !== null) {
    const cls: string = clsMatch[1] !== undefined ? clsMatch[1] : clsMatch[2];
    const tokens: string[] = cls.split(/\s+/);
    for (let i: number = 0; i < tokens.length; i++) {
      if (tokens[i] === 'onteaching') {
        return ClassroomStatus.TEACHING;
      }
      if (tokens[i] === 'onexam') {
        return ClassroomStatus.EXAM;
      }
      if (tokens[i] === 'onborrowed') {
        return ClassroomStatus.BORROWED;
      }
      if (tokens[i] === 'ondisabled') {
        return ClassroomStatus.DISABLED;
      }
    }
  }
  return ClassroomStatus.AVAILABLE;
}

/** 体测成绩单项（label-value 行） */
export class PETestItem {
  label: string = '';
  value: string = '';
}

/** 体测漫游应用 ID 与成绩 JSON 接口（对齐原项目 PETEST_YYFWID / PHYSICAL_EXAM_URL） */
const PETEST_YYFWID: string = '8BF4F9A706589060488B6B6179E462E5';
const PETEST_URL: string = SCHEDULE_BASE + '/tyjx.tyjx_tc_xscjb.do?m=jsonCj';

function peNum(json: Record<string, Object>, key: string): number {
  const v: Object | undefined = json[key];
  if (v === undefined || v === null) {
    return 0;
  }
  return Number(v) || 0;
}

function peStr(json: Record<string, Object>, key: string): string {
  return String(json[key] ?? '');
}

/** 与 thu-info-lib 一致的参考成绩计算 */
function calcPEReference(json: Record<string, Object>): number {
  return peNum(json, 'fhltzfs') * 0.15
    + peNum(json, 'wsmpfs') * 0.2
    + peNum(json, 'zwtqqfs') * 0.1
    + peNum(json, 'ldtyfs') * 0.1
    + peNum(json, 'ytxsfs') * 0.1
    + peNum(json, 'yqmpfs') * 0.2
    + peNum(json, 'ywqzfs') * 0.1
    + peNum(json, 'bbmpfs') * 0.2
    + peNum(json, 'sgtzfs') * 0.15;
}

function pushPEItem(rows: PETestItem[], label: string, value: string): void {
  const it: PETestItem = new PETestItem();
  it.label = label;
  it.value = value;
  rows.push(it);
}

/**
 * 解析体测成绩 JSON（对齐原项目 fetchPEResult）：
 * success 为 false → 占位状态行；否则 27 项过滤空值/'null'/'undefined'。
 */
function parsePEResult(text: string): PETestItem[] {
  const json: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
  const successVal: Object | undefined = json['success'];
  if (successVal !== undefined && successVal !== null && String(successVal) === 'false') {
    const rows: PETestItem[] = [];
    pushPEItem(rows, '状态', '暂无可查成绩');
    return rows;
  }
  const rows: PETestItem[] = [];
  pushPEItem(rows, '是否免测', peStr(json, 'sfmc'));
  pushPEItem(rows, '免测原因', peStr(json, 'mcyy'));
  pushPEItem(rows, '总分', peStr(json, 'zf'));
  pushPEItem(rows, '标准分', peStr(json, 'bzf'));
  pushPEItem(rows, '附加分', peStr(json, 'fjf'));
  pushPEItem(rows, '长跑附加分', peStr(json, 'cpfjf'));
  pushPEItem(rows, '参考成绩（自动结算）', calcPEReference(json).toFixed(2));
  pushPEItem(rows, '身高', peStr(json, 'sg'));
  pushPEItem(rows, '体重', peStr(json, 'tz'));
  pushPEItem(rows, '身高体重分数', peStr(json, 'sgtzfs'));
  pushPEItem(rows, '肺活量', peStr(json, 'fhl'));
  pushPEItem(rows, '肺活量分数', peStr(json, 'fhltzfs'));
  pushPEItem(rows, '800M 跑', peStr(json, 'bbmp'));
  pushPEItem(rows, '800M 跑分数', peStr(json, 'bbmpfs'));
  pushPEItem(rows, '1000M 跑', peStr(json, 'yqmp'));
  pushPEItem(rows, '1000M 跑分数', peStr(json, 'yqmpfs'));
  pushPEItem(rows, '50M 跑', peStr(json, 'wsmp'));
  pushPEItem(rows, '50M 跑分数', peStr(json, 'wsmpfs'));
  pushPEItem(rows, '立定跳远', peStr(json, 'ldty'));
  pushPEItem(rows, '立定跳远分数', peStr(json, 'ldtyfs'));
  pushPEItem(rows, '坐位体前屈', peStr(json, 'zwtqq'));
  pushPEItem(rows, '坐位体前屈分数', peStr(json, 'zwtqqfs'));
  pushPEItem(rows, '仰卧起坐', peStr(json, 'ywqz'));
  pushPEItem(rows, '仰卧起坐分数', peStr(json, 'ywqzfs'));
  pushPEItem(rows, '引体向上', peStr(json, 'ytxs'));
  pushPEItem(rows, '引体向上分数', peStr(json, 'ytxsfs'));
  pushPEItem(rows, '体育课成绩', peStr(json, 'tykcj'));
  const filtered: PETestItem[] = [];
  for (let i: number = 0; i < rows.length; i++) {
    const v: string = rows[i].value;
    if (v.length > 0 && v !== 'null' && v !== 'undefined') {
      filtered.push(rows[i]);
    }
  }
  return filtered;
}

// =============================================================
// 宿舍电费（对齐原项目 electricity.ts 只读查询）
// =============================================================

/** 电费余额（度） */
export class EleRemainder {
  remainder: number = 0;
  /** 更新时间 */
  updateTime: string = '';
}

/** 电费户房间信息（充值着陆页隐藏 input） */
export class EleRoomInfo {
  userName: string = '';
  building: string = '';
  room: string = '';
  studentId: string = '';
}

/** 电费页未登录时落回 net_Default 登录控件（对齐原项目 isLoginPage） */
function isEleLoginPage(html: string): boolean {
  return html.indexOf('net_Default_LoginCtrl1_txtUserName') >= 0;
}

/** 按 id 提取元素文本（ASP.NET Label 渲染为 <span id="...">text</span>） */
function extractElementTextById(html: string, id: string): string {
  const re: RegExp = new RegExp('<[a-zA-Z][^>]*\\bid=(?:"' + id + '"|\'' + id + '\')[^>]*>([^<]*)', 'i');
  const m = re.exec(html);
  if (m === null || m.length < 2) {
    return '';
  }
  return decodeHtmlEntities(m[1]).replace(/\u00a0/g, ' ').trim();
}

/** 按 name 提取 input 的 value（对齐原项目 inputValue） */
function extractInputValue(html: string, name: string): string {
  const tagRe: RegExp = new RegExp('<input[^>]*name=(?:"' + name + '"|\'' + name + '\')[^>]*>', 'i');
  const tag = tagRe.exec(html);
  if (tag === null) {
    return '';
  }
  const valRe: RegExp = /value=(?:"([^"]*)"|'([^']*)')/i;
  const vm = valRe.exec(tag[0]);
  if (vm === null) {
    return '';
  }
  return decodeHtmlEntities(vm[1] !== undefined ? vm[1] : vm[2]);
}

/** 缴费记录列名（对齐原项目 RECORD_COLUMNS） */
const ELE_RECORD_COLUMNS: string[] = ['充值时间', '充值', '充值前', '充值后', '操作员', '备注'];

/**
 * 解析缴费记录 .myTable（对齐原项目：全部 tr 计数，≤2 行 → 空，否则去头尾行）。
 * td 文本压缩空白并解码实体。
 */
function parseElePayRecords(html: string): string[][] {
  const rows: string[][] = [];
  const tableRe: RegExp = /<table[^>]*class=(?:"[^"]*myTable[^"]*"|'[^']*myTable[^']*')[^>]*>([\s\S]*?)<\/table>/gi;
  let tm = tableRe.exec(html);
  while (tm !== null) {
    const inner: string = tm[1];
    const trRe: RegExp = /<tr[^>]*>([\s\S]*?)<\/tr>/gi;
    let trm = trRe.exec(inner);
    while (trm !== null) {
      const cells: string[] = [];
      const tdRe: RegExp = /<td[^>]*>([\s\S]*?)<\/td>/gi;
      let tdm = tdRe.exec(trm[1]);
      while (tdm !== null) {
        const text: string = decodeHtmlEntities(tdm[1].replace(/<[^>]+>/g, '')).replace(/\s+/g, ' ').trim();
        cells.push(text);
        tdm = tdRe.exec(trm[1]);
      }
      rows.push(cells);
      trm = trRe.exec(inner);
    }
    tm = tableRe.exec(html);
  }
  if (rows.length <= 2) {
    return [];
  }
  return rows.slice(1, rows.length - 1);
}

/** 资讯栏目标签（对齐原项目 CHANNEL_LABELS 子集） */
const NEWS_CHANNEL_LABELS: Record<string, string> = {
  'LM_BGTG': '办公通知',
  'LM_ZYGG': '重要公告',
  'LM_JWGG': '教务通知',
  'LM_KYTZ': '科研通知',
  'LM_XSBGGG': '学生工作通知',
  'LM_TTGGG': '图书馆信息',
  'LM_BYJYXX': '就业通知',
  'LM_JYZPXX': '招聘信息',
};

export class CampusDataService {
  private http: HttpClient;
  private learnReady: boolean = false;
  public trace: string = '';
  public currentSemester: string = '';
  private registrarRoamEnsured: boolean = false;
  private gradesRoamEnsured: boolean = false;
  /** 研究生成绩漫游是否已确保（与本科 yyfwid 不同，标志独立） */
  private gradesYjsRoamEnsured: boolean = false;
  /** 空教室子系统（zhjw 漫游）会话是否已确保 */
  private classroomRoamEnsured: boolean = false;
  /** 体测子系统会话是否已确保 */
  private petestRoamEnsured: boolean = false;
  /** 电费子系统会话是否已通过 id-roam 建立 */
  private eleSessionEnsured: boolean = false;
  /** 宿舍健康（健康打卡/报修）子系统会话是否已通过 id-roam 建立 */
  private dormHealthSessionEnsured: boolean = false;
  /** 课表拉取状态：'unknown' 未拉过 / 'ok' JSONP 正常（可能为空）/ 'error' 拿到非 JSONP（会话失效等） */
  public scheduleStatus: string = 'unknown';
  /** 当前学期首日（YYYY-MM-DD，learn getCurrentAndNextSemester result.kssj），周数计算用 */
  public semesterFirstDay: string = '';

  constructor(http: HttpClient) {
    this.http = http;
  }

  /**
   * 会话瞬态复位（SessionManager 在退出登录 / 登录成功两处统一调用）：
   * 清各子系统"已确保"标志与课表/学期缓存，避免进程内"退出→再登录"复用
   * 上一会话的陈旧标志（registrar/grades/ele 会话已随重登失效）导致
   * 重登后首次拉取失败且不再自动重试。Cookie/凭证不在本层管理，不涉及。
   */
  resetSessionState(): void {
    this.learnReady = false;
    this.invalidateSubsystemRoamFlags();
    this.scheduleStatus = 'unknown';
    this.semesterFirstDay = '';
    this.currentSemester = '';
    this.trace = '';
  }

  async getCsrfToken(): Promise<string> {
    // 【不本地缓存】始终以认证服务的 learn csrf 为准：完整重登录（用户"退出→重登"
    // 或 withSessionRecovery 会话恢复兜底）会换发新 _csrf，本地缓存跨会话必陈旧
    // → learn API 全量 403/Invalid Token（曾致"进程内重登后学习页始终无数据"）。
    return SessionManager.getAuthService().getCsrfToken();
  }

  /** WebVPN 的 XSRF-TOKEN（用于 webvpn 漫游，与 learn csrf 不同）。
   *  对齐原项目 transport.getCsrfToken：每次现取、不缓存——
   *  完整重登录会换发新 token，缓存旧值会导致所有 info 门户请求 403（曾致资讯全挂）。 */
  async getWebvpnCsrf(): Promise<string> {
    try {
      // 与原项目一致：cookieSync 接口在响应体里回显
      // webvpn 后端 jar 中的 info 域 cookies，从 body 提取 XSRF-TOKEN
      const url: string = 'https://webvpn.tsinghua.edu.cn/wengine-vpn/cookie?method=get&host=info.tsinghua.edu.cn&scheme=https&path=/f/info/gxfw_fg/common/index';
      const resp: HttpResponse = await this.http.get(url);
      Log.i('LearnAct', 'WEBVPN_COOKIESYNC code=%{public}d len=%{public}d body=%{public}s',
        resp.statusCode, resp.body.length, resp.body.substring(0, 150));
      const m = /XSRF-TOKEN=([^;]+);/.exec(resp.body + ';');
      if (m !== null && m.length >= 2 && m[1].length > 0) {
        Log.i('LearnAct', 'WEBVPN_CSRF ok len=%{public}d', m[1].length);
        return m[1];
      }
      // 回退：本地 cookie 管理器（info / webvpn 域）
      const infoCookies: string = this.http.getCookieManager().getCookieHeader('https://info.tsinghua.edu.cn/');
      const webvpnCookies: string = this.http.getCookieManager().getCookieHeader('https://webvpn.tsinghua.edu.cn/');
      let m2 = /XSRF-TOKEN=([^;]+)/.exec(infoCookies);
      if (m2 === null || m2.length < 2 || m2[1].length === 0) {
        m2 = /XSRF-TOKEN=([^;]+)/.exec(webvpnCookies);
      }
      if (m2 !== null && m2.length >= 2 && m2[1].length > 0) {
        Log.i('LearnAct', 'WEBVPN_CSRF fallback ok len=%{public}d', m2[1].length);
        return m2[1];
      }
      Log.i('LearnAct', 'WEBVPN_CSRF no_token bodyLen=%{public}d infoCookieLen=%{public}d',
        resp.body.length, infoCookies.length);
    } catch (e) {
      Log.i('LearnAct', 'WEBVPN_CSRF ex=%{public}s', e instanceof Error ? e.message : String(e));
    }
    return '';
  }

  /** 校验 info 门户会话（原项目 verifyInfoSession：infoUserData?_csrf= 检查 object.ryh） */
  async verifyInfoSession(expectedUserId: string): Promise<boolean> {
    const csrf: string = await this.getWebvpnCsrf();
    if (csrf.length === 0) {
      return false;
    }
    try {
      const INFO_TOKEN: string = '77726476706e69737468656265737421f9f9479369247b59700f81b9991b2631506205de';
      const userDataUrl: string = 'https://webvpn.tsinghua.edu.cn/https/' + INFO_TOKEN
        + '/b/info/gxfw_fg/common/grjbxx?_csrf=' + encodeURIComponent(csrf);
      const udResp: HttpResponse = await this.http.get(userDataUrl);
      Log.i('LearnAct', 'INFO_USERDATA code=%{public}d body=%{public}s', udResp.statusCode, udResp.body.substring(0, 150));
      const json: Record<string, Object> = JSON.parse(udResp.body) as Record<string, Object>;
      const objField = json['object'] as Record<string, Object>;
      return objField !== undefined && objField !== null && String(objField['ryh'] ?? '') === expectedUserId;
    } catch (e) {
      Log.i('LearnAct', 'INFO_USERDATA ex=%{public}s', e instanceof Error ? e.message : String(e));
      return false;
    }
  }

  async fetchCourses(): Promise<CampusCourse[]> {
    try {
      const csrf: string = await this.getCsrfToken();
      if (csrf.length === 0) {
        this.trace = 'no_csrf';
        return [];
      }

      // 1. 获取当前学期 ID（原项目 learnCurrentSemester）
      const semesterUrl: string = LEARN_BASE + '/b/kc/zhjw_v_code_xnxq/getCurrentAndNextSemester?_csrf=' + encodeURIComponent(csrf);
      const semesterResp: HttpResponse = await this.http.get(semesterUrl);
      Log.i('LearnAct',  'SEMESTER code=%{public}d body=%{public}s',
        semesterResp.statusCode, semesterResp.body.substring(0, 200));
      const semesterJson: Record<string, Object> = JSON.parse(semesterResp.body) as Record<string, Object>;
      const message: string = String(semesterJson['message'] ?? '');
      const resultObj = semesterJson['result'] as Record<string, Object>;
      if (message !== 'success' || resultObj === undefined || resultObj === null) {
        this.trace = 'no_semester';
        return [];
      }
      const semesterId: string = String(resultObj['id'] ?? '');
      if (semesterId.length === 0) {
        this.trace = 'no_semester_id';
        return [];
      }
      this.currentSemester = String(resultObj['xnxqmc'] ?? '');
      this.semesterFirstDay = String(resultObj['kssj'] ?? '').substring(0, 10);

      // 2. 用真实学期 ID 获取课程列表（正确路径含 /wlxt/）
      const listUrl: string = LEARN_BASE + '/b/wlxt/kc/v_wlkc_xs_xkb_kcb_extend/student/loadCourseBySemesterId/'
        + semesterId + '/zh?_csrf=' + encodeURIComponent(csrf);
      const resp: HttpResponse = await this.http.get(listUrl);
      Log.i('LearnAct',  'FETCH_COURSES code=%{public}d len=%{public}d body=%{public}s',
        resp.statusCode, resp.body.length, resp.body.substring(0, 200));
      const json: Record<string, Object> = JSON.parse(resp.body) as Record<string, Object>;
      const resultList = json['resultList'] as Object[];
      if (resultList === undefined || resultList === null) {
        this.trace = 'no_list';
        Log.i('LearnAct',  'FETCH_COURSES no_list keys=%{public}s', Object.keys(json).join(','));
        return [];
      }
      const courses: CampusCourse[] = [];
      for (let i: number = 0; i < resultList.length; i++) {
        const row: Record<string, Object> = resultList[i] as Record<string, Object>;
        const c: CampusCourse = new CampusCourse();
        c.id = String(row['wlkcid'] ?? '');
        // 原项目优先 kcm，回退 zywkcm
        const kcm: string = String(row['kcm'] ?? '');
        c.name = kcm.length > 0 ? kcm : String(row['zywkcm'] ?? '');
        c.teacher = String(row['jsm'] ?? '');
        c.code = String(row['kch'] ?? '');
        courses.push(c);
      }
      this.trace = 'ok:' + courses.length;
      return courses;
    } catch (e) {
      this.trace = 'ex';
      Log.i('LearnAct',  'FETCH_COURSES ex=%{public}s', e instanceof Error ? e.message : String(e));
      return [];
    }
  }

  /** 教务域激活：经信息门户漫游到 zhjw（原项目 roamDefault + ensureRegistrarRoam） */
  private async ensureRegistrarRoam(): Promise<void> {
    if (this.registrarRoamEnsured) {
      return;
    }
    let ok: boolean = await this.roamByYyfwid('287C0C6D90ABB364CD5FDF1495199962');
    if (!ok) {
      // csrf 缺失通常意味着 WebVPN 会话已失效：强制一次完整重登后重试，
      // 避免用户看到"教务会话未打通"且无法自愈
      await this.forceSessionRefreshOnce();
      ok = await this.roamByYyfwid('287C0C6D90ABB364CD5FDF1495199962');
    }
    if (ok) {
      this.registrarRoamEnsured = true;
    }
  }

  /**
   * 成绩域激活（与课表漫游是不同 yyfwid）：
   * 本科 BKS_REPORT_YYFWID / 研究生 YJS_REPORT_YYFWID，已确保标志按学段独立缓存。
   */
  private async ensureGradesRoam(graduate: boolean): Promise<void> {
    if (graduate ? this.gradesYjsRoamEnsured : this.gradesRoamEnsured) {
      return;
    }
    const yyfwid: string = graduate ? YJS_REPORT_YYFWID : BKS_REPORT_YYFWID;
    let ok: boolean = await this.roamByYyfwid(yyfwid);
    if (!ok) {
      await this.forceSessionRefreshOnce();
      ok = await this.roamByYyfwid(yyfwid);
    }
    if (ok) {
      if (graduate) {
        this.gradesYjsRoamEnsured = true;
      } else {
        this.gradesRoamEnsured = true;
      }
    }
  }

  /**
   * 会话失效兜底：借统一恢复链触发一次完整重登（层 1 重漫游 → 层 2 完整重登），
   * 用于 csrf/会话缺失的自愈；失败仅记日志（不抛，交由调用方给出可读提示）。
   *
   * 注意：后台完整重登会换发全新 WebVPN 会话，此前各子系统的「已确保」标志全部过期；
   * 必须统一失效，否则调用方随后重试/切回其它子系统会因旧标志跳过漫游 → timeout.jsp。
   */
  private async forceSessionRefreshOnce(): Promise<void> {
    try {
      const auth: TsinghuaAuthService = SessionManager.getAuthService();
      await auth.withSessionRecovery(async (): Promise<void> => {
        throw new Error('csrf-missing');
      }, undefined, 'session-refresh');
    } catch (e) {
      Log.i('LearnAct', 'FORCE_RELOGIN failed: %{public}s', e instanceof Error ? e.message : String(e));
    } finally {
      this.invalidateSubsystemRoamFlags();
    }
  }

  /** 使全部子系统「已确保」标志失效（完整重登/会话更换后调用） */
  private invalidateSubsystemRoamFlags(): void {
    this.registrarRoamEnsured = false;
    this.gradesRoamEnsured = false;
    this.gradesYjsRoamEnsured = false;
    this.classroomRoamEnsured = false;
    this.petestRoamEnsured = false;
    this.eleSessionEnsured = false;
    this.dormHealthSessionEnsured = false;
  }

  /** 信息门户 onlineAppRedirect 漫游到指定 yyfwid 子系统（通用化原项目 roamDefault） */
  private async roamByYyfwid(yyfwid: string): Promise<boolean> {
    const csrf: string = await this.getWebvpnCsrf();
    if (csrf.length === 0) {
      Log.i('LearnAct', 'REG_ROAM skip: no webvpn csrf');
      return false;
    }
    try {
      const INFO_TOKEN: string = '77726476706e69737468656265737421f9f9479369247b59700f81b9991b2631506205de';
      const roamUrl: string = 'https://webvpn.tsinghua.edu.cn/https/' + INFO_TOKEN
        + '/b/yyfw/vyyfwxx/info/portal_fg/common/onlineAppRedirect?yyfwid=' + yyfwid + '&_csrf='
        + encodeURIComponent(csrf) + '&machine=p';
      const resp: HttpResponse = await this.http.get(roamUrl);
      Log.i('LearnAct', 'REG_ROAM code=%{public}d body=%{public}s', resp.statusCode, resp.body.substring(0, 150));
      let json: Record<string, Object>;
      try {
        json = JSON.parse(resp.body) as Record<string, Object>;
      } catch (e) {
        Log.i('LearnAct', 'REG_ROAM non_json head=%{public}s', resp.body.substring(0, 120));
        return false;
      }
      const resultStr: string = String(json['result'] ?? '');
      if (resultStr.length > 0 && resultStr !== 'success') {
        Log.i('LearnAct', 'REG_ROAM fail result=%{public}s msg=%{public}s', resultStr, String(json['msg'] ?? ''));
        return false;
      }
      const objField = json['object'] as Record<string, Object>;
      if (objField === undefined || objField === null) {
        Log.i('LearnAct', 'REG_ROAM no_object keys=%{public}s', Object.keys(json).join(','));
        return false;
      }
      const roamingurl: string = String(objField['roamingurl'] ?? '').replace(/&amp;/g, '&');
      if (roamingurl.length === 0) {
        Log.i('LearnAct', 'REG_ROAM no_roamingurl');
        return false;
      }
      const finalUrl: string = this.parseToWebVPN(roamingurl);
      const authResp: HttpResponse = await this.http.get(finalUrl);
      // zhjw 页面以大量换行开头，trim 后再截取头部才有诊断价值
      Log.i('LearnAct', 'REG_AUTH code=%{public}d len=%{public}d head=%{public}s',
        authResp.statusCode, authResp.body.length, authResp.body.trim().substring(0, 80));
      return true;
    } catch (e) {
      Log.i('LearnAct', 'REG_ROAM ex=%{public}s', e instanceof Error ? e.message : String(e));
      return false;
    }
  }

  /** 把 zhjw 内网 URL 包装为 WebVPN URL（简化版 parseUrlToWebVPN） */
  private parseToWebVPN(url: string): string {
    if (url.indexOf('webvpn.tsinghua.edu.cn') >= 0) {
      return url;
    }
    const zhjwMarker: string = 'zhjw.cic.tsinghua.edu.cn';
    const idx: number = url.indexOf(zhjwMarker);
    if (idx >= 0) {
      const afterHost: string = url.substring(idx + zhjwMarker.length);
      const path: string = afterHost.startsWith('/') ? afterHost.substring(1) : afterHost;
      return SCHEDULE_BASE + '/' + path;
    }
    // 体育场馆子系统（gymbook）：roamingurl 为原始主机地址（50.tsinghua.edu.cn）时
    // 包装为 gymbook WebVPN 前缀后跟进落点（对齐参考 parseUrl.ts HOST_MAP '50' 条目；
    // 加法式补充，不影响既有 zhjw 分支）。
    const sportsHost: string = '50.tsinghua.edu.cn';
    const sportsIdx: number = url.indexOf(sportsHost);
    if (sportsIdx >= 0) {
      const sportsToken: string = '77726476706e69737468656265737421a5a70f8834396657761d88e29d51367b6a00';
      const afterSportsHost: string = url.substring(sportsIdx + sportsHost.length);
      const sportsPath: string = afterSportsHost.startsWith('/') ? afterSportsHost.substring(1) : afterSportsHost;
      return 'https://webvpn.tsinghua.edu.cn/http/' + sportsToken + '/' + sportsPath;
    }
    return url;
  }

  /**
   * roamByYyfwid 的 HTML 变体（校园网验证码登录取账号名用）：
   * 复刻既有漫游流程（webvpn csrf → onlineAppRedirect → roamingurl → 落点页），
   * 但返回漫游落点页 HTML；失败返回空串（不抛）。既有 roamByYyfwid 保持不变。
   */
  async roamByYyfwidHtml(yyfwid: string): Promise<string> {
    try {
      const csrf: string = await this.getWebvpnCsrf();
      if (csrf.length === 0) {
        Log.i('LearnAct', 'ROAM_HTML skip: no webvpn csrf');
        return '';
      }
      const INFO_TOKEN: string = '77726476706e69737468656265737421f9f9479369247b59700f81b9991b2631506205de';
      const roamUrl: string = 'https://webvpn.tsinghua.edu.cn/https/' + INFO_TOKEN
        + '/b/yyfw/vyyfwxx/info/portal_fg/common/onlineAppRedirect?yyfwid=' + yyfwid + '&_csrf='
        + encodeURIComponent(csrf) + '&machine=p';
      const resp: HttpResponse = await this.http.get(roamUrl);
      Log.i('LearnAct', 'ROAM_HTML code=%{public}d len=%{public}d', resp.statusCode, resp.body.length);
      let json: Record<string, Object>;
      try {
        json = JSON.parse(resp.body) as Record<string, Object>;
      } catch (e) {
        Log.i('LearnAct', 'ROAM_HTML non_json head=%{public}s', resp.body.substring(0, 120));
        return '';
      }
      const resultStr: string = String(json['result'] ?? '');
      if (resultStr.length > 0 && resultStr !== 'success') {
        Log.i('LearnAct', 'ROAM_HTML fail result=%{public}s msg=%{public}s', resultStr, String(json['msg'] ?? ''));
        return '';
      }
      const objField = json['object'] as Record<string, Object>;
      if (objField === undefined || objField === null) {
        Log.i('LearnAct', 'ROAM_HTML no_object keys=%{public}s', Object.keys(json).join(','));
        return '';
      }
      const roamingurl: string = String(objField['roamingurl'] ?? '').replace(/&amp;/g, '&');
      if (roamingurl.length === 0) {
        Log.i('LearnAct', 'ROAM_HTML no_roamingurl');
        return '';
      }
      const finalUrl: string = this.parseToWebVPN(roamingurl);
      const authResp: HttpResponse = await this.http.get(finalUrl);
      Log.i('LearnAct', 'ROAM_HTML landing url=%{public}s code=%{public}d len=%{public}d head=%{public}s',
        finalUrl.substring(0, 160), authResp.statusCode, authResp.body.length,
        authResp.body.substring(0, 160).replace(/[\r\n\t]+/g, ' '));
      return authResp.body;
    } catch (e) {
      Log.i('LearnAct', 'ROAM_HTML ex=%{public}s', e instanceof Error ? e.message : String(e));
      return '';
    }
  }

  /** 拉取今日课表事件（今天 + 明天范围，过滤今天） */
  async fetchTodaySchedule(): Promise<ScheduleEvent[]> {
    const now: Date = new Date();
    const tomorrow: Date = new Date(now.getTime() + 86400000);
    const events: ScheduleEvent[] = await this.fetchScheduleEvents(formatYmd(now), formatYmd(tomorrow));
    const todayDash: string = formatDash(now);
    const result: ScheduleEvent[] = [];
    for (let i: number = 0; i < events.length; i++) {
      if (events[i].date === todayDash) {
        result.push(events[i]);
      }
    }
    return result;
  }

  /** 拉取日期范围内的课表事件（教务 zhjw JSONP） */
  async fetchScheduleEvents(startYmd: string, endYmd: string): Promise<ScheduleEvent[]> {
    try {
      await this.ensureRegistrarRoam();
      const url: string = SCHEDULE_BASE + '/jxmh_out.do?m=bks_jxrl_all&p_start_date=' + startYmd + '&p_end_date=' + endYmd + '&jsoncallback=m';
      const resp: HttpResponse = await this.http.get(url);
      let hexHead: string = '';
      const hexLen: number = resp.body.length < 40 ? resp.body.length : 40;
      for (let i: number = 0; i < hexLen; i++) {
        hexHead = hexHead + resp.body.charCodeAt(i).toString(16) + ' ';
      }
      Log.i('LearnAct', 'SCHEDULE code=%{public}d len=%{public}d idxBracket=%{public}d hex=%{public}s',
        resp.statusCode, resp.body.length, resp.body.indexOf('['), hexHead);
      if (resp.body.indexOf('[') < 0) {
        // 无 JSONP 数据：多半是会话失效拿到登录/错误页，重置漫游缓存下次重新激活
        this.registrarRoamEnsured = false;
        this.scheduleStatus = 'error';
      } else {
        this.scheduleStatus = 'ok';
      }
      const rows: Object[] = parseJsonpArray(resp.body);
      const events: ScheduleEvent[] = [];
      for (let i: number = 0; i < rows.length; i++) {
        const row = rows[i] as Record<string, Object>;
        const ev: ScheduleEvent = new ScheduleEvent();
        ev.date = normalizeScheduleDate(String(row['nq'] ?? ''));
        ev.title = String(row['nr'] ?? '');
        ev.location = String(row['dd'] ?? '');
        ev.startTime = String(row['kssj'] ?? '').replace(/：/g, ':');
        ev.endTime = String(row['jssj'] ?? '').replace(/：/g, ':');
        ev.id = String(row['grrlID'] ?? (ev.date + '-' + ev.title + '-' + ev.startTime));
        events.push(ev);
      }
      Log.i('LearnAct', 'SCHEDULE events=%{public}d', events.length);
      return events;
    } catch (e) {
      Log.i('LearnAct', 'SCHEDULE ex=%{public}s', e instanceof Error ? e.message : String(e));
      this.scheduleStatus = 'error';
      return [];
    }
  }

  /** 获取当前学期首日（YYYY-MM-DD；已缓存直接返回；失败返回空串） */
  async fetchSemesterInfo(): Promise<string> {
    if (this.semesterFirstDay.length > 0) {
      return this.semesterFirstDay;
    }
    try {
      const csrf: string = await this.getCsrfToken();
      if (csrf.length === 0) {
        return '';
      }
      const semesterUrl: string = withCsrf(
        LEARN_BASE + '/b/kc/zhjw_v_code_xnxq/getCurrentAndNextSemester', csrf);
      const resp: HttpResponse = await this.http.get(semesterUrl);
      const json: Record<string, Object> = JSON.parse(resp.body) as Record<string, Object>;
      const resultObj = json['result'] as Record<string, Object>;
      if (resultObj === undefined || resultObj === null) {
        return '';
      }
      this.semesterFirstDay = String(resultObj['kssj'] ?? '').substring(0, 10);
      this.currentSemester = String(resultObj['xnxqmc'] ?? '');
      Log.i('LearnAct', 'SEMESTER_INFO firstDay=%{public}d name=%{public}s',
        this.semesterFirstDay.length, this.currentSemester);
      return this.semesterFirstDay;
    } catch (e) {
      Log.i('LearnAct', 'SEMESTER_INFO ex=%{public}s', e instanceof Error ? e.message : String(e));
      return '';
    }
  }

  /**
   * 成绩单（教务 zhjw HTML 表格，对齐原项目 grades.ts fetchGradeReport）：
   * - 本科：yyfwid=BKS → GET cj.cjCjbAll.do?m=bks_cjdcx&cjdlx=zw&flag=di1
   * - 研究生：yyfwid=YJS → GET cj.cjCjbAll.do?m=yjs_cjdcx&cjdlx=zw（无 flag）
   * 列取值按 cheerio 子节点序（含标签间文本节点）：本科 3/5/7/9/11，
   * 研究生 3/5/9/11/13（课名/学分/等级/绩点/学期）；首行为表头跳过（slice(1)）。
   * GPA 汇总口径（point 为空 → NaN，P/F 课不计学分绩、allCredit 含 P/F）两学段一致。
   */
  async fetchGrades(graduate: boolean = false): Promise<GradeReport> {
    await this.ensureGradesRoam(graduate);
    const url: string = graduate
      ? SCHEDULE_BASE + '/cj.cjCjbAll.do?m=yjs_cjdcx&cjdlx=zw'
      : SCHEDULE_BASE + '/cj.cjCjbAll.do?m=bks_cjdcx&cjdlx=zw&flag=di1';
    const resp: HttpResponse = await this.http.get(url);
    Log.i('LearnAct', 'GRADES graduate=%{public}d code=%{public}d len=%{public}d head=%{public}s',
      graduate ? 1 : 0, resp.statusCode, resp.body.length, resp.body.trim().substring(0, 80));
    if (resp.body.indexOf('time out用户登陆超时或访问内容不存在') >= 0) {
      throw new Error('教务系统会话超时，请重新同步');
    }
    if (resp.body.indexOf('<title>清华大学WebVPN</title>') >= 0) {
      throw new Error('WebVPN 会话失效，请重新登录');
    }
    const allRows: string[][] = parseGradeTableChildren(resp.body);
    if (allRows.length > 1) {
      // 诊断日志：表头 + 首个数据行的子节点序列，用于核对列位
      Log.i('LearnAct', 'GRADES row0=[%{public}s] row1=[%{public}s]',
        allRows[0].join('|').substring(0, 120), allRows[1].join('|').substring(0, 180));
    }
    // 研究生表比本科表多两列（grade/point/semester 各后移 2 位）
    const minChildren: number = graduate ? 14 : 12;
    const gradeIndex: number = graduate ? 9 : 7;
    const pointIndex: number = graduate ? 11 : 9;
    const semesterIndex: number = graduate ? 13 : 11;
    const courses: CampusGrade[] = [];
    for (let i: number = 1; i < allRows.length; i++) {
      const children: string[] = allRows[i];
      if (children.length < minChildren) {
        continue;
      }
      const name: string = children[3];
      if (name.length === 0) {
        continue;
      }
      const g: CampusGrade = new CampusGrade();
      g.name = name;
      g.credit = Number(children[5]) || 0;
      g.grade = children[gradeIndex];
      // 绩点列为空 → NaN：P/F 课不计入学分绩（对齐原项目 computeGpa 的 isNaN 跳过语义）
      const pointStr: string = children[pointIndex];
      g.point = pointStr.trim().length > 0 ? Number(pointStr) : NaN;
      g.semester = children[semesterIndex];
      courses.push(g);
    }
    if (courses.length === 0 && resp.body.indexOf('table1') < 0) {
      throw new Error('未解析到成绩数据');
    }
    const report: GradeReport = new GradeReport();
    let totalCredit: number = 0;
    let totalPoint: number = 0;
    let allCredit: number = 0;
    for (let i: number = 0; i < courses.length; i++) {
      const c: CampusGrade = courses[i];
      if (c.credit <= 0) {
        continue;
      }
      allCredit += c.credit;
      if (isNaN(c.point)) {
        continue;
      }
      totalCredit += c.credit;
      totalPoint += c.credit * c.point;
    }
    report.courses = courses;
    report.totalCredit = totalCredit;
    report.allCredit = allCredit;
    report.gpa = totalCredit > 0 ? totalPoint / totalCredit : 0;
    // 注意：hilog 仅支持 %{public}d/%{public}s，浮点需先转字符串，否则打印成 "}f"
    Log.i('LearnAct', 'GRADES courses=%{public}d gpa=%{public}s credit=%{public}s',
      courses.length, report.gpa.toFixed(2), report.allCredit.toFixed(1));
    return report;
  }

  /**
   * 校园资讯列表（info 门户 JSON，对齐原项目 news.ts getNewsList）：
   * GET /b/info/xxfb_fg/xnzx/template/more?oType=xs&lydw=&_csrf=..&lmid=all&currentPage=..&length=..
   * 包在 withSessionRecovery 内：403/会话失效时自动重漫游或完整重登录后重试。
   */
  async fetchNewsList(page: number, length: number): Promise<CampusNews[]> {
    const auth: TsinghuaAuthService = SessionManager.getAuthService();
    return auth.withSessionRecovery((): Promise<CampusNews[]> => {
      return this.doFetchNewsList(page, length);
    }, undefined, 'campus-news-list');
  }

  private async doFetchNewsList(page: number, length: number): Promise<CampusNews[]> {
    const csrf: string = await this.getWebvpnCsrf();
    if (csrf.length === 0) {
      throw new Error('info 门户会话未建立');
    }
    const INFO_TOKEN: string = '77726476706e69737468656265737421f9f9479369247b59700f81b9991b2631506205de';
    const base: string = 'https://webvpn.tsinghua.edu.cn/https/' + INFO_TOKEN;
    const url: string = base + '/b/info/xxfb_fg/xnzx/template/more?oType=xs&lydw='
      + '&_csrf=' + encodeURIComponent(csrf)
      + '&lmid=all&currentPage=' + String(page) + '&length=' + String(length);
    const resp: HttpResponse = await this.http.get(url);
    Log.i('LearnAct', 'NEWS code=%{public}d len=%{public}d head=%{public}s',
      resp.statusCode, resp.body.length, resp.body.substring(0, 100));
    let json: Record<string, Object>;
    try {
      json = JSON.parse(resp.body) as Record<string, Object>;
    } catch (e) {
      // 403/登录页等非 JSON 响应：给出可读错误，交由 withSessionRecovery 恢复重试
      throw new Error('资讯列表响应异常（HTTP ' + resp.statusCode + '）');
    }
    const objField = json['object'] as Record<string, Object>;
    if (objField === undefined || objField === null) {
      throw new Error('资讯响应格式异常');
    }
    const rows = objField['dataList'] as Object[];
    const result: CampusNews[] = [];
    if (rows === undefined || rows === null) {
      return result;
    }
    for (let i: number = 0; i < rows.length; i++) {
      const row: Record<string, Object> = rows[i] as Record<string, Object>;
      const title: string = decodeHtmlEntities(String(row['bt'] ?? '')).trim();
      const url: string = decodeHtmlEntities(String(row['url'] ?? '')).trim();
      // 对齐原项目 normalizeRows：标题或 URL 为空的行直接丢弃
      if (title.length === 0 || url.length === 0) {
        continue;
      }
      const item: CampusNews = new CampusNews();
      item.id = String(row['xxid'] ?? '');
      item.title = title;
      item.url = url;
      item.date = String(row['time'] ?? '');
      item.source = decodeHtmlEntities(String(row['dwmc_show'] ?? '')).trim();
      item.channel = NEWS_CHANNEL_LABELS[String(row['lmid'] ?? '')] ?? '通知';
      item.topped = String(row['yxzd'] ?? '').indexOf('1-') >= 0;
      result.push(item);
    }
    Log.i('LearnAct', 'NEWS items=%{public}d', result.length);
    return result;
  }

  /**
   * 新闻详情（对齐原项目 news.ts getNewsDetail）：
   * GET 详情页 → 提取 var xxid → 有 xxid 走 xxDto JSON（标题/正文/附件），
   * 无 xxid 或 xxDto 缺失时回退解析页面 HTML（title/h1-h3 + body 文本）。
   * 整体包在 withSessionRecovery 内（info 门户会话失效自动恢复）。
   */
  async fetchNewsDetail(url: string): Promise<CampusNewsDetail> {
    const auth: TsinghuaAuthService = SessionManager.getAuthService();
    return auth.withSessionRecovery((): Promise<CampusNewsDetail> => {
      return this.doFetchNewsDetail(url);
    }, undefined, 'campus-news');
  }

  private async doFetchNewsDetail(url: string): Promise<CampusNewsDetail> {
    const resp: HttpResponse = await this.http.get(buildNewsDetailUrl(url));
    const html: string = resp.body;
    Log.i('LearnAct', 'NEWS_DETAIL page code=%{public}d len=%{public}d', resp.statusCode, html.length);
    if (resp.statusCode === 403 || resp.statusCode === 401) {
      // 会话失效：抛错交由 withSessionRecovery 恢复，避免把错误页当正文渲染
      throw new Error('资讯详情会话失效（HTTP ' + resp.statusCode + '）');
    }

    const xxidMatch = /var\s+xxid\s*=\s*["'](.*?)["']/.exec(html);
    const xxid: string = xxidMatch !== null && xxidMatch.length >= 2 ? xxidMatch[1] : '';
    if (xxid.length === 0) {
      return this.adaptNewsHtml(html);
    }

    const csrf: string = await this.getWebvpnCsrf();
    if (csrf.length === 0) {
      throw new Error('info 门户会话未建立');
    }
    const detailUrl: string = INFO_BASE + '/b/info/xxfb_fg/xnzx/template/detail?_csrf='
      + encodeURIComponent(csrf) + '&xxid=' + encodeURIComponent(xxid) + '&preview=';
    const detailResp: HttpResponse = await this.http.get(detailUrl);
    let xxDto: Record<string, Object> | undefined = undefined;
    try {
      const json: Record<string, Object> = JSON.parse(detailResp.body) as Record<string, Object>;
      const objField = json['object'] as Record<string, Object>;
      if (objField !== undefined && objField !== null) {
        const dto = objField['xxDto'] as Record<string, Object>;
        if (dto !== undefined && dto !== null) {
          xxDto = dto;
        }
      }
    } catch (e) {
      xxDto = undefined;
    }
    if (xxDto === undefined) {
      return this.adaptNewsHtml(html);
    }

    // decodeNewsText 解双重转义（&amp;mdash; → &mdash;），decodeHtmlEntities 补命名实体（&mdash; 等）
    const title: string = decodeHtmlEntities(decodeNewsText(String(xxDto['bt'] ?? '')));
    const attachments: string[] = [];
    // nr 是实体转义后的 HTML（&lt;div&gt;...）：必须先 decodeNewsText 还原成真实标签，
    // 否则去标签后残留字面 "<div class=...>" 文本（这正是首版正文显示 HTML 源码的原因）
    let contentHtml: string = '<div>' + fixNewsAssets(decodeNewsText(String(xxDto['nr'] ?? '')));
    const files = xxDto['fjs_template'] as Object[];
    if (files !== undefined && files !== null) {
      for (let i: number = 0; i < files.length; i++) {
        const file = files[i] as Record<string, Object>;
        const wjid: string = String(file['wjid'] ?? '');
        if (wjid.length === 0) {
          continue;
        }
        const wjmc: string = decodeHtmlEntities(decodeNewsText(String(file['wjmc'] ?? '')));
        const name: string = wjmc.length > 0 ? wjmc : '附件';
        attachments.push(name);
        contentHtml = contentHtml + '<p><a href="' + INFO_BASE + '/b/info/wj/download/'
          + encodeURIComponent(wjid) + '?_csrf=' + encodeURIComponent(csrf) + '">附件：' + name + '</a></p>';
      }
    }
    contentHtml = stripScriptBlocks(contentHtml + '</div>');

    const detail: CampusNewsDetail = new CampusNewsDetail();
    detail.title = title.length > 0 ? title : '新闻详情';
    detail.contentHtml = contentHtml;
    detail.content = stripHtml(contentHtml);
    detail.attachments = attachments;
    Log.i('LearnAct', 'NEWS_DETAIL title_len=%{public}d content_len=%{public}d html_len=%{public}d attach=%{public}d',
      detail.title.length, detail.content.length, contentHtml.length, attachments.length);
    return detail;
  }

  /** 无 xxid 时的回退：直接解析详情页 HTML（对齐原项目 adaptNewsHtml，正文仍以 HTML 渲染） */
  private adaptNewsHtml(html: string): CampusNewsDetail {
    const detail: CampusNewsDetail = new CampusNewsDetail();
    let title: string = '';
    const titleMatch = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(html);
    if (titleMatch !== null && titleMatch.length >= 2) {
      title = htmlCellText(titleMatch[1]);
    }
    if (title.length === 0) {
      const hMatch = /<h[123][^>]*>([\s\S]*?)<\/h[123]>/i.exec(html);
      if (hMatch !== null && hMatch.length >= 2) {
        title = htmlCellText(hMatch[1]);
      }
    }
    detail.title = title.length > 0 ? title : '新闻详情';
    let bodyHtml: string = html;
    const bodyMatch = /<body[^>]*>([\s\S]*?)<\/body>/i.exec(html);
    if (bodyMatch !== null && bodyMatch.length >= 2) {
      bodyHtml = bodyMatch[1];
    }
    bodyHtml = stripScriptBlocks(fixNewsAssets(bodyHtml));
    detail.contentHtml = bodyHtml;
    detail.content = stripHtml(bodyHtml);
    detail.attachments = [];
    Log.i('LearnAct', 'NEWS_DETAIL fallback title_len=%{public}d content_len=%{public}d',
      detail.title.length, detail.content.length);
    return detail;
  }

  /**
   * 将 HttpClient 会话 Cookie 同步到 ArkWeb Cookie 存储——
   * 详情正文中的图片/附件走 webvpn 域，无会话 Cookie 会 403（对齐 RN 版 sharedCookiesEnabled）。
   * getCookieHeader 按域匹配（不按 path），一次即可取全 webvpn 域 Cookie。
   */
  syncWebvpnCookiesForWebView(): void {
    try {
      const header: string = this.http.getCookieManager().getCookieHeader('https://webvpn.tsinghua.edu.cn/');
      if (header.length === 0) {
        return;
      }
      const pairs: string[] = header.split(';');
      for (let i: number = 0; i < pairs.length; i++) {
        const pair: string = pairs[i].trim();
        if (pair.length > 0) {
          webview.WebCookieManager.configCookieSync('https://webvpn.tsinghua.edu.cn/', pair);
        }
      }
      Log.i('LearnAct', 'NEWS_DETAIL cookie_sync pairs=%{public}d', pairs.length);
    } catch (e) {
      Log.i('LearnAct', 'NEWS_DETAIL cookie_sync fail');
    }
  }

  /**
   * 将 learn 域会话 Cookie 同步到 ArkWeb（资料预览 WebView 用）。
   * learn 预览页（beforePlay）对 Cookie 敏感，无会话 Cookie 会跳登录页；
   * 同时补同步 id 域（预览页内跳转可能用到）。异常仅记录日志，不抛出。
   */
  syncLearnCookiesForWebView(): void {
    const domains: string[] = ['https://learn.tsinghua.edu.cn/', 'https://id.tsinghua.edu.cn/'];
    let totalPairs: number = 0;
    for (let di: number = 0; di < domains.length; di++) {
      try {
        const header: string = this.http.getCookieManager().getCookieHeader(domains[di]);
        if (header.length === 0) {
          continue;
        }
        const pairs: string[] = header.split(';');
        for (let i: number = 0; i < pairs.length; i++) {
          const pair: string = pairs[i].trim();
          if (pair.length > 0) {
            webview.WebCookieManager.configCookieSync(domains[di], pair);
            totalPairs++;
          }
        }
      } catch (e) {
        Log.i('LearnAct', 'LEARN_COOKIE_SYNC fail domain_idx=%{public}d', di);
      }
    }
    Log.i('LearnAct', 'LEARN_COOKIE_SYNC pairs=%{public}d', totalPairs);
  }

  /**
   * 下载资料文件（带响应元信息）：复用 HttpClient.getBytesWithMeta（自动带 Cookie、
   * 手动跟随重定向、二进制安全、HTTP >= 400 抛 HttpError 带 statusCode）。
   * 返回 bytes + headers，供调用方按 Content-Type/Content-Disposition 修正扩展名。
   */
  async downloadFile(url: string): Promise<HttpBytesResponse> {
    if (url.length === 0) {
      throw new Error('Empty download url');
    }
    return this.http.getBytesWithMeta(url);
  }

  /** 下载资料文件字节（保留旧签名，仅需 bytes 的调用方使用） */
  async downloadFileBytes(url: string): Promise<Uint8Array> {
    return (await this.downloadFile(url)).bytes;
  }

  /** 作业（宽松版）：无 CSRF 返回 []，单课单状态失败跳过（保持既有吞错行为） */
  async fetchHomework(courses: CampusCourse[]): Promise<CampusHomework[]> {
    return this.fetchHomeworkInternal(courses, false);
  }

  /** 作业（严格版）：无 CSRF 或全部请求失败时抛错；成功但为空仍返回 [] */
  async fetchHomeworkStrict(courses: CampusCourse[]): Promise<CampusHomework[]> {
    return this.fetchHomeworkInternal(courses, true);
  }

  /** 作业：对每门课遍历 未交(Wj)/已交未批改(Yjwg)/已批改(Ypg)，POST aoData */
  private async fetchHomeworkInternal(courses: CampusCourse[], strict: boolean): Promise<CampusHomework[]> {
    if (courses.length === 0) {
      return [];
    }
    const csrf: string = await this.getCsrfToken();
    if (csrf.length === 0) {
      if (strict) {
        throw new Error('No learning session');
      }
      return [];
    }
    const result: CampusHomework[] = [];
    const suffixes: string[] = ['Wj', 'Yjwg', 'Ypg'];
    const submittedFlags: boolean[] = [false, true, true];
    const gradedFlags: boolean[] = [false, false, true];
    let requestCount: number = 0;
    let parsedCount: number = 0;
    for (let ci: number = 0; ci < courses.length; ci++) {
      const course: CampusCourse = courses[ci];
      for (let si: number = 0; si < suffixes.length; si++) {
        try {
          requestCount++;
          const path: string = '/b/wlxt/kczy/zy/student/zyList' + suffixes[si];
          const aoData: string = '[{"name":"wlkcid","value":"' + course.id + '"}]';
          const resp: HttpResponse = await this.http.postForm(withCsrf(LEARN_BASE + path, csrf), { 'aoData': aoData });
          const json: Record<string, Object> = JSON.parse(resp.body) as Record<string, Object>;
          parsedCount++;
          const objField = json['object'] as Record<string, Object>;
          if (objField === undefined || objField === null) { continue; }
          const rows = objField['aaData'] as Object[];
          if (rows === undefined || rows === null) { continue; }
          for (let ri: number = 0; ri < rows.length; ri++) {
            const row = rows[ri] as Record<string, Object>;
            const item: CampusHomework = new CampusHomework();
            item.id = String(row['xszyid'] ?? '');
            item.baseId = String(row['zyid'] ?? '');
            item.courseId = course.id;
            item.title = decodeHtmlEntities(String(row['bt'] ?? ''));
            item.courseName = course.name;
            item.deadline = formatDateTime(row['jzsj']);
            item.submitted = submittedFlags[si];
            item.graded = gradedFlags[si];
            item.status = gradedFlags[si] ? '已批改' : (submittedFlags[si] ? '已提交' : '待提交');
            const wlkcid: string = String(row['wlkcid'] ?? course.id);
            item.url = LEARN_BASE + '/f/wlxt/kczy/zy/student/viewCj?wlkcid=' + wlkcid + '&xszyid=' + item.id;
            const cjVal: Object = row['cj'] as Object;
            item.grade = (cjVal !== undefined && cjVal !== null) ? String(cjVal) : '';
            item.gradeContent = String(row['pynr'] ?? '').trim();
            result.push(item);
          }
        } catch (e) {
          // 单门课某状态失败跳过（严格模式下全部失败在循环后统一抛错）
        }
      }
    }
    if (strict && requestCount > 0 && parsedCount === 0) {
      throw new Error('Learning fetch failed');
    }
    Log.i('LearnAct',  'FETCH_HW courses=%{public}d count=%{public}d strict=%{public}d', courses.length, result.length, strict ? 1 : 0);
    return result;
  }

  /** 通知（宽松版）：无 CSRF 返回 []，单课失败跳过（保持既有吞错行为） */
  async fetchNotifications(courses: CampusCourse[]): Promise<CampusNotification[]> {
    return this.fetchNotificationsInternal(courses, false);
  }

  /** 通知（严格版）：无 CSRF 或全部请求失败时抛错；成功但为空仍返回 [] */
  async fetchNotificationsStrict(courses: CampusCourse[]): Promise<CampusNotification[]> {
    return this.fetchNotificationsInternal(courses, true);
  }

  /** 通知：对每门课遍历 未过期(Wgq)/已过期(Ygq)，POST aoData；结果按发布时间倒序 */
  private async fetchNotificationsInternal(courses: CampusCourse[], strict: boolean): Promise<CampusNotification[]> {
    if (courses.length === 0) {
      return [];
    }
    const csrf: string = await this.getCsrfToken();
    if (csrf.length === 0) {
      if (strict) {
        throw new Error('No learning session');
      }
      return [];
    }
    const result: CampusNotification[] = [];
    const suffixes: string[] = ['Wgq', 'Ygq'];
    let requestCount: number = 0;
    let parsedCount: number = 0;
    for (let ci: number = 0; ci < courses.length; ci++) {
      const course: CampusCourse = courses[ci];
      for (let si: number = 0; si < suffixes.length; si++) {
        try {
          requestCount++;
          const path: string = '/b/wlxt/kcgg/wlkc_ggb/student/pageListXsby' + suffixes[si];
          const aoData: string = '[{"name":"wlkcid","value":"' + course.id + '"}]';
          const resp: HttpResponse = await this.http.postForm(withCsrf(LEARN_BASE + path, csrf), { 'aoData': aoData });
          Log.i('LearnAct',  'NOTIF_RESP sfx=%{public}s code=%{public}d body=%{public}s',
            suffixes[si], resp.statusCode, resp.body.substring(0, 250));
          const json: Record<string, Object> = JSON.parse(resp.body) as Record<string, Object>;
          parsedCount++;
          const objField = json['object'] as Record<string, Object>;
          if (objField === undefined || objField === null) { continue; }
          let rows = objField['aaData'] as Object[];
          if (rows === undefined || rows === null) { rows = objField['resultsList'] as Object[]; }
          if (rows === undefined || rows === null) { continue; }
          for (let ri: number = 0; ri < rows.length; ri++) {
            const row = rows[ri] as Record<string, Object>;
            const item: CampusNotification = new CampusNotification();
            item.id = String(row['ggid'] ?? '');
            item.courseId = course.id;
            item.courseName = course.name;
            item.title = decodeHtmlEntities(String(row['bt'] ?? ''));
            item.publisher = String(row['fbrxm'] ?? '');
            item.publishTime = formatDateTime(row['fbsj']);
            const hasRead: boolean = String(row['sfyd'] ?? '') === '是';
            item.isNew = !hasRead;
            // 通知内容 ggnr 是 Base64 编码的 HTML
            const ggnr: string = String(row['ggnr'] ?? '');
            let content: string = '';
            if (ggnr.length > 0) {
              try {
                content = stripHtml(decodeBase64(ggnr));
              } catch (e) {
                content = stripHtml(ggnr);
              }
            }
            item.content = content;
            result.push(item);
          }
        } catch (e) {
          // skip（严格模式下全部失败在循环后统一抛错）
        }
      }
    }
    if (strict && requestCount > 0 && parsedCount === 0) {
      throw new Error('Learning fetch failed');
    }
    Log.i('LearnAct',  'FETCH_NOTIF courses=%{public}d count=%{public}d strict=%{public}d', courses.length, result.length, strict ? 1 : 0);
    return sortNotificationsByPublishTimeDesc(result);
  }

  /** 课件文件（宽松版）：无 CSRF 返回 []，单课失败跳过（保持既有吞错行为） */
  async fetchFiles(courses: CampusCourse[]): Promise<CampusFile[]> {
    return this.fetchFilesInternal(courses, false);
  }

  /** 课件文件（严格版）：无 CSRF 或全部请求失败时抛错；成功但为空仍返回 [] */
  async fetchFilesStrict(courses: CampusCourse[]): Promise<CampusFile[]> {
    return this.fetchFilesInternal(courses, true);
  }

  /** 课件文件：对每门课 GET 列表 */
  private async fetchFilesInternal(courses: CampusCourse[], strict: boolean): Promise<CampusFile[]> {
    if (courses.length === 0) {
      return [];
    }
    const csrf: string = await this.getCsrfToken();
    if (csrf.length === 0) {
      if (strict) {
        throw new Error('No learning session');
      }
      return [];
    }
    const result: CampusFile[] = [];
    let requestCount: number = 0;
    let parsedCount: number = 0;
    for (let ci: number = 0; ci < courses.length; ci++) {
      const course: CampusCourse = courses[ci];
      try {
        requestCount++;
        const url: string = withCsrf(
          LEARN_BASE + '/b/wlxt/kj/wlkc_kjxxb/student/kjxxbByWlkcidAndSizeForStudent?wlkcid=' + course.id + '&size=200', csrf);
        const resp: HttpResponse = await this.http.get(url);
        Log.i('LearnAct',  'FILE_RESP code=%{public}d body=%{public}s',
          resp.statusCode, resp.body.substring(0, 250));
        const json: Record<string, Object> = JSON.parse(resp.body) as Record<string, Object>;
        parsedCount++;
        // object 可能是数组（直接是文件列表）或 {resultsList: [...]}
        const objectField: Object = json['object'] as Object;
        let rows: Object[] = [];
        if (Array.isArray(objectField)) {
          rows = objectField as Object[];
        } else if (objectField !== undefined && objectField !== null) {
          const objField = objectField as Record<string, Object>;
          const rl = objField['resultsList'] as Object[];
          if (rl !== undefined && rl !== null) { rows = rl; }
        }
        for (let ri: number = 0; ri < rows.length; ri++) {
          const row = rows[ri] as Record<string, Object>;
          const item: CampusFile = new CampusFile();
          item.id = String(row['kjxxid'] ?? '');
          item.fileId = String(row['wjid'] ?? '');
          item.courseId = course.id;
          item.title = decodeHtmlEntities(String(row['bt'] ?? ''));
          item.courseName = course.name;
          item.fileType = String(row['wjlx'] ?? '').trim();
          item.size = String(row['fileSize'] ?? row['wjdx'] ?? '');
          item.isNew = String(row['sfqd'] ?? '') === '是';
          item.description = stripHtml(String(row['ms'] ?? ''));
          item.uploadTime = formatDateTime(row['scsj']);
          item.downloadUrl = LEARN_BASE + '/b/wlxt/kj/wlkc_kjxxb/student/downloadFile?sfgk=0&wjid=' + item.fileId;
          item.previewUrl = LEARN_BASE + '/f/wlxt/kc/wj_wjb/student/beforePlay?wjid=' + item.fileId + '&mk=mk_kcwj&browser=-1&sfgk=0&pageType=all';
          result.push(item);
        }
      } catch (e) {
        // skip（严格模式下全部失败在循环后统一抛错）
      }
    }
    if (strict && requestCount > 0 && parsedCount === 0) {
      throw new Error('Learning fetch failed');
    }
    Log.i('LearnAct',  'FETCH_FILES courses=%{public}d count=%{public}d strict=%{public}d', courses.length, result.length, strict ? 1 : 0);
    return result;
  }

  /** 抓取并解析单条作业 viewCj 详情页（作业说明 + 附件），对齐 thu-learn-lib parseHomeworkAtUrl */
  async fetchHomeworkDetail(url: string): Promise<HomeworkDetailData> {
    const result: HomeworkDetailData = new HomeworkDetailData();
    try {
      const resp: HttpResponse = await this.http.get(url);
      const html: string = resp.body;
      const c55: string[] = this.extractByMarker(html, 'class="c55"');
      if (c55.length > 0) { result.description = stripHtml(c55[0]); }
      if (c55.length > 1) { result.answerContent = stripHtml(c55[1]); }
      result.attachments = this.extractAttachmentNames(html);
      Log.i('LearnAct',  'HW_DETAIL desc_len=%{public}d attach=%{public}d', result.description.length, result.attachments.length);
    } catch (e) {
      Log.i('LearnAct',  'HW_DETAIL ex=%{public}s', e instanceof Error ? e.message : String(e));
    }
    return result;
  }

  /** 提取所有匹配 marker 的 <div> 的平衡内容 */
  private extractByMarker(html: string, marker: string): string[] {
    const results: string[] = [];
    let searchFrom: number = 0;
    while (searchFrom < html.length) {
      const idx: number = html.indexOf(marker, searchFrom);
      if (idx < 0) { break; }
      const divStart: number = html.lastIndexOf('<div', idx);
      if (divStart < 0) { break; }
      const content: string = this.extractDivContent(html, divStart);
      results.push(content);
      searchFrom = idx + marker.length;
    }
    return results;
  }

  /** 从 <div 起始位置提取到平衡 </div> 的内部内容 */
  private extractDivContent(html: string, divStart: number): string {
    let depth: number = 0;
    let i: number = divStart;
    let contentStart: number = -1;
    const len: number = html.length;
    while (i < len) {
      if (html.substring(i, i + 4) === '<div') {
        depth++;
        if (contentStart < 0) {
          const gt: number = html.indexOf('>', i);
          if (gt < 0) { return ''; }
          contentStart = gt + 1;
          i = gt + 1;
          continue;
        }
        i += 4;
      } else if (html.substring(i, i + 6) === '</div>') {
        depth--;
        if (depth === 0 && contentStart >= 0) {
          return html.substring(contentStart, i);
        }
        i += 6;
      } else {
        i++;
      }
    }
    return '';
  }

  /** 提取作业附件文件名（div.list.fujian 区域内的链接文本） */
  private extractAttachmentNames(html: string): string[] {
    const names: string[] = [];
    const blocks: string[] = this.extractByMarker(html, 'list fujian');
    for (let bi: number = 0; bi < blocks.length; bi++) {
      const text: string = this.extractFirstAnchorText(blocks[bi]);
      if (text.length > 0) {
        names.push(text);
      }
    }
    return names;
  }

  private extractFirstAnchorText(fragment: string): string {
    const aStart: number = fragment.indexOf('<a');
    if (aStart < 0) { return ''; }
    const gt: number = fragment.indexOf('>', aStart);
    if (gt < 0) { return ''; }
    const aEnd: number = fragment.indexOf('</a>', gt);
    if (aEnd < 0) { return ''; }
    return stripHtml(fragment.substring(gt + 1, aEnd)).trim();
  }

  // ============================================================
  // 教室查询（zhjw 空教室；对齐原项目 classroom.ts）
  // ============================================================

  /** zhjw 会话守卫：系统超时页 / WebVPN 登录页兜底识别 */
  private ensureNotZhjwTimeout(body: string): void {
    if (body.indexOf('time out用户登陆超时或访问内容不存在') >= 0) {
      throw new Error('教务系统会话超时，请重新同步');
    }
    if (body.indexOf('<title>清华大学WebVPN</title>') >= 0) {
      throw new Error('WebVPN 会话失效，请重新登录');
    }
  }

  /**
   * 空教室子系统会话激活（对齐 ensureGradesRoam 的自愈模式）：
   * !force 时命中 ensured 标志直接跳过；roam 失败 → forceSessionRefreshOnce()
   * （借统一恢复链触发一次完整重登）→ 重试一次 roam；成功置标志。
   * 不抛：失败交由外层 withSessionRecovery 兜底（roam 失败静默返回 false）。
   */
  private async ensureClassroomRoam(force: boolean): Promise<void> {
    if (this.classroomRoamEnsured && !force) {
      return;
    }
    let ok: boolean = await this.roamByYyfwid(CLASSROOM_YYFWID);
    if (!ok) {
      await this.forceSessionRefreshOnce();
      ok = await this.roamByYyfwid(CLASSROOM_YYFWID);
    }
    if (ok) {
      this.classroomRoamEnsured = true;
    }
  }

  /**
   * 教学楼列表：漫游 + 拉取包在 withSessionRecovery 内（会话失效自动恢复），
   * 解析在兜底之外（解析错误不是会话错误）。
   */
  async fetchClassroomList(): Promise<ClassroomBuilding[]> {
    const auth: TsinghuaAuthService = SessionManager.getAuthService();
    const html: string = await auth.withSessionRecovery((): Promise<string> => {
      return this.doFetchClassroomListHtml();
    }, async (): Promise<void> => {
      this.classroomRoamEnsured = false;
      await this.ensureClassroomRoam(true);
    }, 'campus-classroom-list');
    return parseClassroomList(html);
  }

  private async doFetchClassroomListHtml(): Promise<string> {
    await this.ensureClassroomRoam(false);
    const resp: HttpResponse = await this.http.get(CLASSROOM_LIST_URL);
    Log.i('LearnAct', 'CLASSROOM_LIST code=%{public}d len=%{public}d head=%{public}s',
      resp.statusCode, resp.body.length, resp.body.trim().substring(0, 80));
    this.ensureNotZhjwTimeout(resp.body);
    return resp.body;
  }

  /**
   * 教室状态（searchName 须为列表 href 原值：raw 中文 "六教" 或已编码 "%C1%F9%BD%CC"）。
   * gb2312PercentEncode 只对汉字做 GBK percent-encode、其余穿透，两种形态都得到合法 URL。
   */
  async fetchClassroomState(searchName: string, week: number): Promise<ClassroomStateResult> {
    const auth: TsinghuaAuthService = SessionManager.getAuthService();
    const html: string = await auth.withSessionRecovery((): Promise<string> => {
      return this.doFetchClassroomStateHtml(searchName, week);
    }, async (): Promise<void> => {
      this.classroomRoamEnsured = false;
      await this.ensureClassroomRoam(true);
    }, 'campus-classroom-state');
    return parseClassroomState(html, week);
  }

  private async doFetchClassroomStateHtml(searchName: string, week: number): Promise<string> {
    // 每次状态查询都重新漫游 zhjw 子系统：与上游 roamingWrapper 等价，
    // 避免 UI 停留较久后切换周次遇到"用户登陆超时"
    // （故此处始终 force=true，绕过 ensured 标志的跳过语义）
    await this.ensureClassroomRoam(true);
    const url: string = CLASSROOM_STATE_PREFIX + gb2312PercentEncode(searchName) + '&weeknumber=' + week;
    const resp: HttpResponse = await this.http.get(url);
    Log.i('LearnAct', 'CLASSROOM_STATE week=%{public}d code=%{public}d len=%{public}d head=%{public}s',
      week, resp.statusCode, resp.body.length, resp.body.trim().substring(0, 80));
    this.ensureNotZhjwTimeout(resp.body);
    return resp.body;
  }

  /**
   * 体测子系统会话激活（对齐 ensureGradesRoam 的自愈模式）：
   * !force 时命中 ensured 标志直接跳过；roam 失败 → forceSessionRefreshOnce()
   * → 重试一次 roam；成功置标志。不抛：失败交由外层 withSessionRecovery 兜底。
   */
  private async ensurePetestRoam(force: boolean): Promise<void> {
    if (this.petestRoamEnsured && !force) {
      return;
    }
    let ok: boolean = await this.roamByYyfwid(PETEST_YYFWID);
    if (!ok) {
      await this.forceSessionRefreshOnce();
      ok = await this.roamByYyfwid(PETEST_YYFWID);
    }
    if (ok) {
      this.petestRoamEnsured = true;
    }
  }

  /**
   * 体测成绩：漫游 + 拉取包在 withSessionRecovery 内（会话失效自动恢复），解析在外。
   */
  async fetchPEResult(): Promise<PETestItem[]> {
    const auth: TsinghuaAuthService = SessionManager.getAuthService();
    const text: string = await auth.withSessionRecovery((): Promise<string> => {
      return this.doFetchPEResultText();
    }, async (): Promise<void> => {
      this.petestRoamEnsured = false;
      await this.ensurePetestRoam(true);
    }, 'campus-petest');
    return parsePEResult(text);
  }

  private async doFetchPEResultText(): Promise<string> {
    await this.ensurePetestRoam(false);
    const resp: HttpResponse = await this.http.get(PETEST_URL);
    Log.i('LearnAct', 'PETEST code=%{public}d len=%{public}d head=%{public}s',
      resp.statusCode, resp.body.length, resp.body.trim().substring(0, 80));
    this.ensureNotZhjwTimeout(resp.body);
    return resp.body;
  }

  // ============================================================
  // 宿舍电费（对齐原项目 electricity.ts 只读查询；充值链不迁移）
  // ============================================================

  /** 建立电费子系统会话（id-roam '0a993.../1'）；force=true 时强制重漫游 */
  private async ensureEleSession(force: boolean): Promise<void> {
    if (this.eleSessionEnsured && !force) {
      return;
    }
    const auth: TsinghuaAuthService = SessionManager.getAuthService();
    await auth.roamIdSubsystem(ELE_YYFWID);
    this.eleSessionEnsured = true;
  }

  // ============================================================
  // 宿舍健康打卡 / 报修（WebView 入口前置子系统会话，id-roam '0a993.../0'）
  // ============================================================

  /**
   * 建立宿舍健康子系统会话（健康打卡/报修 WebView 打开前调用）。
   * 失败向上抛出，由页面提示「取消 / 继续进入」（对齐原项目 CampusEntryScreen）。
   */
  async ensureDormHealthWebSession(force: boolean = false): Promise<void> {
    if (this.dormHealthSessionEnsured && !force) {
      return;
    }
    const auth: TsinghuaAuthService = SessionManager.getAuthService();
    await auth.roamIdSubsystem(DORM_HEALTH_YYFWID);
    this.dormHealthSessionEnsured = true;
    Log.i('LearnAct', 'DORM_HEALTH_SESSION ok');
  }

  /**
   * 电费余额（核心数据）。会话建立在外层；漫游+拉取包在 withSessionRecovery 内，
   * 失败时重置 eleSessionEnsured 并强制重漫游（对齐原项目 withEleRetry）。
   */
  async getEleRemainder(): Promise<EleRemainder> {
    await this.ensureEleSession(false);
    const auth: TsinghuaAuthService = SessionManager.getAuthService();
    return auth.withSessionRecovery((): Promise<EleRemainder> => {
      return this.doGetEleRemainder();
    }, async (): Promise<void> => {
      this.eleSessionEnsured = false;
      await this.ensureEleSession(true);
    }, 'ele-remainder');
  }

  private async doGetEleRemainder(): Promise<EleRemainder> {
    const resp: HttpResponse = await this.http.get(ELE_REMAINDER_URL);
    Log.i('LearnAct', 'ELE_DETAIL code=%{public}d len=%{public}d head=%{public}s',
      resp.statusCode, resp.body.length, resp.body.trim().substring(0, 80));
    if (isEleLoginPage(resp.body)) {
      throw new Error('电费会话失效');
    }
    const remainderText: string = extractElementTextById(resp.body, 'Netweb_Home_electricity_DetailCtrl1_lblele');
    if (remainderText.length === 0) {
      throw new Error('未解析到电费余额');
    }
    const result: EleRemainder = new EleRemainder();
    result.remainder = Number(remainderText);
    result.updateTime = extractElementTextById(resp.body, 'Netweb_Home_electricity_DetailCtrl1_lbltime');
    return result;
  }

  /** 房间信息（充值着陆页隐藏 input：户名/楼号/房间/学号） */
  async getEleRoomInfo(): Promise<EleRoomInfo> {
    await this.ensureEleSession(false);
    const auth: TsinghuaAuthService = SessionManager.getAuthService();
    return auth.withSessionRecovery((): Promise<EleRoomInfo> => {
      return this.doGetEleRoomInfo();
    }, async (): Promise<void> => {
      this.eleSessionEnsured = false;
      await this.ensureEleSession(true);
    }, 'ele-room');
  }

  private async doGetEleRoomInfo(): Promise<EleRoomInfo> {
    const resp: HttpResponse = await this.http.get(ELE_RECHARGE_URL);
    Log.i('LearnAct', 'ELE_ROOM code=%{public}d len=%{public}d head=%{public}s',
      resp.statusCode, resp.body.length, resp.body.trim().substring(0, 80));
    if (isEleLoginPage(resp.body)) {
      throw new Error('电费会话失效');
    }
    const info: EleRoomInfo = new EleRoomInfo();
    info.userName = extractInputValue(resp.body, 'username');
    info.building = extractInputValue(resp.body, 'louhao');
    info.room = extractInputValue(resp.body, 'room');
    info.studentId = extractInputValue(resp.body, 'student_id');
    return info;
  }

  /** 缴费记录（每行 6 列：充值时间/充值/充值前/充值后/操作员/备注） */
  async getElePayRecords(): Promise<string[][]> {
    await this.ensureEleSession(false);
    const auth: TsinghuaAuthService = SessionManager.getAuthService();
    return auth.withSessionRecovery((): Promise<string[][]> => {
      return this.doGetElePayRecords();
    }, async (): Promise<void> => {
      this.eleSessionEnsured = false;
      await this.ensureEleSession(true);
    }, 'ele-records');
  }

  private async doGetElePayRecords(): Promise<string[][]> {
    const resp: HttpResponse = await this.http.get(ELE_PAY_RECORD_URL);
    Log.i('LearnAct', 'ELE_RECORD code=%{public}d len=%{public}d head=%{public}s',
      resp.statusCode, resp.body.length, resp.body.trim().substring(0, 80));
    if (isEleLoginPage(resp.body)) {
      throw new Error('电费会话失效');
    }
    return parseElePayRecords(resp.body);
  }
}
