/**
 * ============================================================================
 * ScheduleDates — 个人日程日期/时间纯函数工具
 * ============================================================================
 *
 * 【定位】个人日程特性（schedule-personal-events）的日期/时间基础层：
 *   - PersonalEventStore：入参校验（真实日期、HH:mm 归一、结束晚于开始）；
 *   - SchedulePage / HomePage：周映射（周一列、当周日期数组）、时刻比较；
 *   - AgentWriteTools / AgentTools：经 ScheduleManager 间接复用同一套语义；
 *   - Phase4SelfTest：纯函数断言（非法日期、进位、时间归一、周一映射）。
 *
 * 【约定】全部函数纯且不抛异常：非法输入返回 空串 / -1 / undefined / 空数组，
 * 调用方无需 try/catch。日期文本统一 YYYY-MM-DD，时间文本统一 HH:mm（24 小时制）。
 */

/** 校验真实日期 YYYY-MM-DD：解析后回读年/月/日一致（拒绝 2026-02-31 这类自动进位日期） */
export function isValidDateText(s: string): boolean {
  const re: RegExp = /^\d{4}-\d{2}-\d{2}$/;
  if (!re.test(s)) {
    return false;
  }
  const parts: string[] = s.split('-');
  const y: number = Number(parts[0]);
  const m: number = Number(parts[1]);
  const d: number = Number(parts[2]);
  if (isNaN(y) || isNaN(m) || isNaN(d)) {
    return false;
  }
  const parsed: Date = new Date(y, m - 1, d);
  return parsed.getFullYear() === y && parsed.getMonth() === m - 1 && parsed.getDate() === d;
}

/** 校验并归一时间：接受 H:mm / HH:mm，归一为 HH:mm（小时 0–23、分钟 0–59）；非法返回空串 */
export function normalizeTimeText(s: string): string {
  const re: RegExp = /^\d{1,2}:\d{2}$/;
  if (!re.test(s)) {
    return '';
  }
  const parts: string[] = s.split(':');
  const h: number = Number(parts[0]);
  const m: number = Number(parts[1]);
  if (isNaN(h) || isNaN(m) || h < 0 || h > 23 || m < 0 || m > 59) {
    return '';
  }
  return (h < 10 ? '0' + String(h) : String(h)) + ':' + (m < 10 ? '0' + String(m) : String(m));
}

/** "HH:mm"（兼容 H:mm）→ 当日分钟数；非法返回 -1 */
export function timeToMinutes(s: string): number {
  const normalized: string = normalizeTimeText(s);
  if (normalized.length === 0) {
    return -1;
  }
  const parts: string[] = normalized.split(':');
  const h: number = Number(parts[0]);
  const m: number = Number(parts[1]);
  return h * 60 + m;
}

/** 解析 YYYY-MM-DD 为本地零点 Date（先经 isValidDateText 严格校验）；非法返回 undefined */
export function parseDateText(s: string): Date | undefined {
  if (!isValidDateText(s)) {
    return undefined;
  }
  const parts: string[] = s.split('-');
  return new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]));
}

/** Date → YYYY-MM-DD；无效 Date（NaN）返回空串 */
export function formatDateText(d: Date): string {
  if (isNaN(d.getTime())) {
    return '';
  }
  const y: number = d.getFullYear();
  const m: number = d.getMonth() + 1;
  const day: number = d.getDate();
  return y + '-' + (m < 10 ? '0' + String(m) : String(m)) + '-' + (day < 10 ? '0' + String(day) : String(day));
}

/** 日期文本 → 星期下标（周一=0 … 周日=6）；非法返回 -1 */
export function dateToWeekdayIndex(dateText: string): number {
  const d: Date | undefined = parseDateText(dateText);
  if (d === undefined) {
    return -1;
  }
  return (d.getDay() + 6) % 7;
}

/** 日期文本 → 所在周周一的日期文本（YYYY-MM-DD）；非法返回空串 */
export function mondayOfDate(dateText: string): string {
  const d: Date | undefined = parseDateText(dateText);
  if (d === undefined) {
    return '';
  }
  const wd: number = (d.getDay() + 6) % 7;
  d.setDate(d.getDate() - wd);
  return formatDateText(d);
}

/** 日期文本 + 偏移天数 → 新日期文本（负数向前）；任一输入非法返回空串 */
export function addDaysToDate(dateText: string, days: number): string {
  const d: Date | undefined = parseDateText(dateText);
  if (d === undefined) {
    return '';
  }
  d.setDate(d.getDate() + days);
  return formatDateText(d);
}

/** 周一日期文本 → 当周 7 个日期文本（周一→周日）；非法返回空数组 */
export function weekDatesOf(mondayText: string): string[] {
  if (!isValidDateText(mondayText)) {
    return [];
  }
  const dates: string[] = [];
  for (let i: number = 0; i < 7; i++) {
    const d: string = addDaysToDate(mondayText, i);
    if (d.length > 0) {
      dates.push(d);
    }
  }
  return dates.length === 7 ? dates : [];
}
