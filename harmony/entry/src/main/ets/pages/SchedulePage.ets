/**
 * SchedulePage — 课表页（块状周网格 + 周选择器 + 个人日程）
 * 真实模式：zhjw 周课表（Monday–Sunday JSONP），‹ › 切周、点中间回本周；
 * 演示模式：内置示例课程（与真实数据同构的 ScheduleBlock，复用同一渲染）。
 *
 * 【schedule-personal-events】个人日程与教务课程合并展示：
 *  - 数据源：ScheduleManager（内部 PersonalEventStore，持久化 + tick 广播）；
 *  - 网格：当周个人日程合成 ScheduleBlock（kind='personal'，警示色 + 备忘徽标）；
 *  - 选中日列表：ScheduleDayList（课程 + 个人日程按开始时间排序）；
 *  - 新增/编辑表单：单 bindSheet（sheetMode 区分课程详情 / 表单），
 *    日期/时间经 UIContext.showDatePickerDialog / showTimePickerDialog 录入；
 *  - 演示模式：周导航用 getMockBlocks(目标周一) 生成演示课程（不调教务服务），
 *    再与本地个人日程合并。
 *
 * 【节次区间换算】起始索引沿用既有阈值分桶（periodIndexFor 语义）；
 * 结束索引按各大节结束时间判定（结束时间 ≤ 哪节结束时间即为该节）；
 * 异常时间跳过/兜底单节并记日志，不阻塞渲染。
 */
import { Theme, SafeTop, Space, Radius, FontSize } from './Theme';
import { ScreenHeader } from '../components/Ui';
import { ScheduleGrid, ScheduleBlock, assignScheduleColorIndexes, scheduleNowLineOffset, SCHEDULE_PERIOD_STARTS, SCHEDULE_PERIOD_ENDS, SCHEDULE_PERIOD_COUNT } from '../components/ScheduleGrid';
import { ScheduleDayList, ScheduleDayItem } from '../components/ScheduleDayList';
import { SessionManager } from '../services/auth/SessionManager';
import { CampusDataService, ScheduleEvent } from '../services/campus/CampusDataService';
import { AuthManager } from '../state/AuthManager';
import { StateManager } from '../state/StateManager';
import { ScheduleManager } from '../state/ScheduleManager';
import { PersonalEventInput } from '../state/PersonalEventStore';
import { PersonalEvent } from '../domain/ScheduleTypes';
import {
  addDaysToDate, dateToWeekdayIndex, formatDateText, isValidDateText,
  mondayOfDate, normalizeTimeText, parseDateText, timeToMinutes, weekDatesOf,
} from '../utils/ScheduleDates';
import { Log } from '../utils/Logger';
import { I18n } from '../utils/I18n';

const MAX_WEEK_OFFSET: number = 12;
/** 网格单大节单元高度（vp；与 ScheduleGrid cellHeight 同值） */
const GRID_CELL_HEIGHT: number = 72;
/** 时间线刷新间隔（ms）：每分钟重算当前时刻 */
const NOW_TICK_INTERVAL_MS: number = 60000;
/** 各大节结束时间（分钟）：09:35 / 12:15 / 15:05 / 16:55 / 18:40 / 21:45（结束节次判定 + 与时间轴同源） */
const PERIOD_END_MINUTES: number[] = [575, 735, 905, 1015, 1120, 1305];

/**
 * 表单日期可选下界：今天 − MAX_WEEK_OFFSET 周（动态边界；与周导航范围对齐，
 * 避免保存到周导航无法定位的周。已保存的历史超范围数据不受影响，仍可加载展示）。
 */
function formDateMin(): Date {
  const d: Date = new Date();
  d.setDate(d.getDate() - MAX_WEEK_OFFSET * 7);
  // 归零到当日 00:00:00.000，避免边界日携带当前时刻导致的时间戳偏差
  d.setHours(0, 0, 0, 0);
  return d;
}

/** 表单日期可选上界：今天 + MAX_WEEK_OFFSET 周（动态边界，同 formDateMin） */
function formDateMax(): Date {
  const d: Date = new Date();
  d.setDate(d.getDate() + MAX_WEEK_OFFSET * 7);
  // 收口到当日 23:59:59.999，边界日整天可选
  d.setHours(23, 59, 59, 999);
  return d;
}

/** "HH:mm" → 当日分钟数；解析失败返回 -1 */
function parseHm(text: string): number {
  const parts: string[] = text.trim().split(':');
  if (parts.length < 2) {
    return -1;
  }
  const h: number = Number(parts[0]);
  const m: number = Number(parts[1]);
  if (isNaN(h) || isNaN(m)) {
    return -1;
  }
  if (h < 0 || h > 23 || m < 0 || m > 59) {
    return -1;
  }
  return h * 60 + m;
}

/** 开始时间（分钟）→ 起始大节 0-5（沿用既有 periodIndexFor 阈值语义） */
function startPeriodIndex(startMin: number): number {
  if (startMin < 585) { return 0; }
  if (startMin < 780) { return 1; }
  if (startMin < 910) { return 2; }
  if (startMin < 1020) { return 3; }
  if (startMin < 1140) { return 4; }
  return 5;
}

/** 结束时间（分钟）→ 结束大节：不晚于该节结束时间的最小大节（≥ 起始节；超出末节钳制） */
function endPeriodIndex(endMin: number, startIdx: number): number {
  for (let i: number = startIdx; i < PERIOD_END_MINUTES.length; i++) {
    if (endMin <= PERIOD_END_MINUTES[i]) {
      return i;
    }
  }
  return SCHEDULE_PERIOD_COUNT - 1;
}

/** 演示示例（与真实数据同构的块模型；含跨两节/空地点/长地点等边界样例） */
function getMockBlocks(monday: Date): ScheduleBlock[] {
  const defs: string[][] = [
    ['0', '0', '1', '高等数学(1)', '第六教学楼6A118'],
    ['0', '2', '2', '线性代数', '六教6A215'],
    ['0', '3', '3', '新生研讨', '三教1301'],
    ['1', '1', '2', '大学物理B(2)', '四教4302'],
    ['2', '0', '0', '英语阅读', '五教5102'],
    ['3', '3', '3', '体育课', ''],
    ['4', '5', '5', '实验课', '物理楼B1层基础物理实验中心'],
    ['5', '4', '4', '数据结构', '六教6B201'],
  ];
  const blocks: ScheduleBlock[] = [];
  for (let i: number = 0; i < defs.length; i++) {
    const b: ScheduleBlock = new ScheduleBlock();
    b.dayIndex = Number(defs[i][0]);
    b.startPeriod = Number(defs[i][1]);
    b.endPeriod = Number(defs[i][2]);
    b.title = defs[i][3];
    b.location = defs[i][4];
    // 与真实数据同构：日期 = 当周周一 + dayIndex；起止时间取对应大节起止
    const d: Date = addDays(monday, b.dayIndex);
    b.date = `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
    b.startTime = SCHEDULE_PERIOD_STARTS[b.startPeriod];
    b.endTime = SCHEDULE_PERIOD_ENDS[b.endPeriod];
    blocks.push(b);
  }
  return applyScheduleColors(blocks);
}

/**
 * 两段式配色第二段：对整周课程块统一分配 colorIndex（真实/演示共用同一逻辑）。
 * 先映射全部块，再按「课名去重 → 字典序 → 散列基址 → 线性探测顺延」回填，
 * 保证本周不同课名（≤16）零撞色、同名同色、未冲突课程跨周稳定。
 */
function applyScheduleColors(blocks: ScheduleBlock[]): ScheduleBlock[] {
  const titles: string[] = [];
  for (let i: number = 0; i < blocks.length; i++) {
    titles.push(blocks[i].title);
  }
  const colorMap: Map<string, number> = assignScheduleColorIndexes(titles);
  for (let i: number = 0; i < blocks.length; i++) {
    const idx: number | undefined = colorMap.get(blocks[i].title);
    blocks[i].colorIndex = idx !== undefined ? idx : 0;
  }
  return blocks;
}

function mondayOf(date: Date): Date {
  const d: Date = new Date(date.getFullYear(), date.getMonth(), date.getDate());
  const wd: number = d.getDay();
  d.setDate(d.getDate() + (wd === 0 ? -6 : 1 - wd));
  return d;
}

function addDays(date: Date, days: number): Date {
  const d: Date = new Date(date.getTime());
  d.setDate(d.getDate() + days);
  return d;
}

function pad2(n: number): string {
  return n < 10 ? '0' + String(n) : String(n);
}

function ymdCompact(d: Date): string {
  return `${d.getFullYear()}${pad2(d.getMonth() + 1)}${pad2(d.getDate())}`;
}

@Component
export struct SchedulePage {
  /** 语言订阅：语言切换即时重渲染 */
  @StorageLink('locale') locale: string = 'zh';
  /** Tab 激活态（Index 传 currentIndex === 2；激活时重载个人日程） */
  @Prop @Watch('onActiveChange') active: boolean = false;
  /** 个人日程数据变更信号（PersonalEventStore 广播；tick 变化即异步重载） */
  @StorageLink('personalEventsTick') @Watch('onPersonalEventsTick') personalEventsTick: number = 0;

  /** Tab 激活：重载个人日程（含演示模式） */
  private onActiveChange(): void {
    if (this.active) {
      this.reloadPersonalEvents();
    }
  }

  /** 数据变更信号（页面隐藏时 Tabs 常驻也能收到刷新通知） */
  private onPersonalEventsTick(): void {
    this.reloadPersonalEvents();
  }

  private tr(key: string): string {
    return I18n.t(key, this.locale);
  }

  private trp(key: string, args: Record<string, string>): string {
    return I18n.tp(key, args, this.locale);
  }

  /** 日期显示文案（按当前语言格式化：zh "{m}月{d}日" / en "{m}/{d}"） */
  private fmtDate(d: Date): string {
    return this.trp('schedule.dateMd', { 'm': String(d.getMonth() + 1), 'd': String(d.getDate()) });
  }

  @State weekOffset: number = 0;
  @State weekNumber: number = 0;
  @State rangeLabel: string = '';
  @State blocks: ScheduleBlock[] = [];
  @State dateLabels: string[] = [];
  @State loading: boolean = false;
  @State hint: string = '';
  /** 详情弹层：当前选中的课程块（关闭时清空） */
  @State detailBlock: ScheduleBlock | null = null;
  /** 当前时刻距 0 点的分钟数（-1 = 未初始化；驱动时间指示线） */
  @State nowMinuteOfDay: number = -1;
  /** 今天所在日列下标 0-6（仅 weekOffset === 0 有效，否则 -1 不显示指示线） */
  @State todayIndex: number = -1;
  /** 当周周一（YYYY-MM-DD；个人日程周归属判定） */
  @State weekStart: string = '';
  /** 选中日期（YYYY-MM-DD；驱动选中日列表，默认今天） */
  @State selectedDate: string = '';
  /** 个人日程（PersonalEventStore 已排序副本） */
  @State personalEvents: PersonalEvent[] = [];
  /** 选中日合并列表条目（课程 + 个人日程） */
  @State dayItems: ScheduleDayItem[] = [];
  /** 弹层模式：'none' / 'courseDetail'（课程详情，只读）/ 'personalDetail'（个人日程详情）/ 'form'（新增/编辑表单） */
  @State sheetMode: string = 'none';
  /** 弹层可见（bindSheet $$ 双向绑定） */
  @State sheetVisible: boolean = false;
  /** 个人日程详情：当前展示的日程（关闭时清空；编辑/删除入口依据） */
  @State detailEvent: PersonalEvent | null = null;
  /** 表单模式：'create' / 'edit' */
  @State formMode: string = 'create';
  /** 编辑中的个人日程 id（仅 formMode === 'edit' 有值） */
  @State editingId: string = '';
  /** 表单字段 */
  @State formTitle: string = '';
  @State formDate: string = '';
  @State formStart: string = '';
  @State formEnd: string = '';
  @State formLocation: string = '';
  @State formNote: string = '';
  /** 保存中（防重复提交） */
  @State saving: boolean = false;
  /** 删除中（防重复提交） */
  @State deleting: boolean = false;
  /** 课程块（不含个人日程；合并后渲染网格） */
  private courseBlocks: ScheduleBlock[] = [];
  /** 周数据加载代次：每次 loadWeek 自增；所有 await 后的状态写入前校验，过期响应整体丢弃 */
  private loadSeq: number = 0;
  /** 时间线 60s 计时器句柄（aboutToDisappear 清理） */
  private nowTimerId: number = -1;
  /** NOW_LINE 日志去重键：仅跨大节/进入隐藏态时输出，避免每分钟一条 */
  private lastNowLineLogKey: string = '';

  private showToast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
  }

  /** 立即重算当前时刻与今日列索引；仅在指示线状态跨大节变化时输出一条换算日志 */
  private recomputeNowState(): void {
    const now: Date = new Date();
    this.nowMinuteOfDay = now.getHours() * 60 + now.getMinutes();
    this.todayIndex = this.weekOffset === 0 ? (now.getDay() + 6) % 7 : -1;
    if (this.todayIndex < 0) {
      this.lastNowLineLogKey = '';
      return;
    }
    const offset: number = scheduleNowLineOffset(this.nowMinuteOfDay, GRID_CELL_HEIGHT);
    const logKey: string = String(this.todayIndex) + ':'
      + (offset >= 0 ? String(Math.min(5, Math.floor(offset / GRID_CELL_HEIGHT))) : 'hidden');
    if (logKey !== this.lastNowLineLogKey) {
      this.lastNowLineLogKey = logKey;
      Log.i('SchedAct', 'NOW_LINE day=%{public}d minute=%{public}d offset=%{public}s',
        this.todayIndex, this.nowMinuteOfDay, offset.toFixed(1));
    }
  }

  /** 启动时间线计时器：立即重算一次 + 每 60s 刷新 */
  private startNowTicker(): void {
    this.recomputeNowState();
    this.nowTimerId = setInterval((): void => {
      this.recomputeNowState();
    }, NOW_TICK_INTERVAL_MS);
  }

  aboutToDisappear(): void {
    if (this.nowTimerId >= 0) {
      clearInterval(this.nowTimerId);
      this.nowTimerId = -1;
    }
  }

  /** 当周周一 → 7 个日列日期标签（MM-DD，随周导航更新） */
  private buildDateLabels(monday: Date): string[] {
    const labels: string[] = [];
    for (let i: number = 0; i < 7; i++) {
      const d: Date = addDays(monday, i);
      labels.push(pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()));
    }
    return labels;
  }

  /** 星期标签（schedule.day0-6 经词典翻译） */
  private dayLabelList(): string[] {
    const labels: string[] = [];
    for (let i: number = 0; i < 7; i++) {
      labels.push(this.tr('schedule.day' + String(i)));
    }
    return labels;
  }

  /** 时间轴标签（各大节"起-止"，纯数字无需 i18n） */
  private axisLabelList(): string[] {
    const labels: string[] = [];
    for (let i: number = 0; i < SCHEDULE_PERIOD_STARTS.length; i++) {
      labels.push(SCHEDULE_PERIOD_STARTS[i] + '-' + SCHEDULE_PERIOD_ENDS[i]);
    }
    return labels;
  }

  /** 今天日期文本（YYYY-MM-DD） */
  private todayDateText(): string {
    return formatDateText(new Date());
  }

  /** 切周后选中日重定位：选中日不在目标周 → 目标周含今天选今天，否则落到周一 */
  private repositionSelectedDate(): void {
    const weekDates: string[] = weekDatesOf(this.weekStart);
    if (weekDates.length === 0) {
      return;
    }
    let inWeek: boolean = false;
    for (let i: number = 0; i < weekDates.length; i++) {
      if (weekDates[i] === this.selectedDate) {
        inWeek = true;
        break;
      }
    }
    if (inWeek) {
      return;
    }
    const today: string = this.todayDateText();
    this.selectedDate = mondayOfDate(today) === this.weekStart ? today : weekDates[0];
  }

  /** 日头点击：按当周列下标（0-6）选中该日并重算列表 */
  private selectDayByIndex(index: number): void {
    if (this.weekStart.length === 0 || index < 0 || index > 6) {
      return;
    }
    const dateText: string = addDaysToDate(this.weekStart, index);
    if (dateText.length === 0) {
      return;
    }
    this.selectedDate = dateText;
    this.rebuildDayItems();
  }

  /** 选中日在当周的下标（-1 = 不在当前显示周，日头不高亮） */
  private selectedDayIndex(): number {
    if (this.weekStart.length === 0 || this.selectedDate.length === 0) {
      return -1;
    }
    if (mondayOfDate(this.selectedDate) !== this.weekStart) {
      return -1;
    }
    return dateToWeekdayIndex(this.selectedDate);
  }

  aboutToAppear(): void {
    this.startNowTicker();
    this.selectedDate = this.todayDateText();
    // 个人日程懒加载（幂等）→ 合并渲染；与 loadWeek 各自收尾合并，先后到达均收敛
    this.reloadPersonalEvents();
    this.loadWeek(0);
  }

  /** 重载个人日程（已排序副本）并重算网格与选中日列表 */
  private reloadPersonalEvents(): void {
    ScheduleManager.listPersonalEventsAsync().then((events: PersonalEvent[]): void => {
      this.personalEvents = events;
      this.rebuildMerged();
    });
  }

  /**
   * 加载指定周（相对本周偏移）：真实模式走教务服务；演示/未登录模式用
   * getMockBlocks(目标周一) 生成演示课程（不调教务服务），均与个人日程合并。
   * 【评审修复：请求代次】每次进入 loadSeq 自增；每个 await 之后、状态写入之前
   * 校验代次，过期响应（含 switchToWeekOf 引发的并发加载）整体丢弃，
   * 防止慢响应把新一周的 courseBlocks/hint/weekNumber/weekStart 等回滚成旧值。
   */
  private async loadWeek(offset: number): Promise<void> {
    this.loadSeq++;
    const seq: number = this.loadSeq;
    this.weekOffset = offset;
    // 切周后今日列立即失效/生效（不等下一次 60s 计时）
    this.recomputeNowState();
    this.loading = true;
    this.hint = '';
    const monday: Date = addDays(mondayOf(new Date()), offset * 7);
    const sunday: Date = addDays(monday, 6);
    this.weekStart = formatDateText(monday);
    this.rangeLabel = this.fmtDate(monday) + ' – ' + this.fmtDate(sunday);
    this.dateLabels = this.buildDateLabels(monday);
    // 切周后选中日重定位（目标周含今天 → 今天；否则周一）
    this.repositionSelectedDate();

    if (AuthManager.isLoggedIn() && !StateManager.isDemoMode()) {
      const service: CampusDataService = SessionManager.getCampusDataService();
      const firstDay: string = await service.fetchSemesterInfo();
      if (seq !== this.loadSeq) {
        return;
      }
      if (firstDay.length >= 10) {
        const start: Date = new Date(firstDay.substring(0, 10) + 'T00:00:00');
        const weeks: number = Math.floor((monday.getTime() - start.getTime()) / 604800000) + 1;
        this.weekNumber = weeks > 0 ? weeks : 0;
      } else {
        this.weekNumber = 0;
      }

      try {
        const events: ScheduleEvent[] = await service.fetchScheduleEvents(ymdCompact(monday), ymdCompact(sunday));
        if (seq !== this.loadSeq) {
          return;
        }
        if (service.scheduleStatus !== 'ok') {
          this.courseBlocks = [];
          this.hint = 'schedule.fetchFailedSession';
        } else {
          this.courseBlocks = this.mapEventsToBlocks(events);
          this.hint = this.courseBlocks.length === 0 ? 'schedule.emptyWeek' : '';
        }
      } catch (e) {
        if (seq !== this.loadSeq) {
          return;
        }
        this.courseBlocks = [];
        this.hint = 'schedule.fetchFailed';
        Log.i('SchedAct', 'loadWeek ex=%{public}s', e instanceof Error ? e.message : String(e));
      }
    } else {
      // 演示模式：当周演示课程（本地生成），个人日程仍为真实本地数据
      this.courseBlocks = getMockBlocks(monday);
      this.weekNumber = 0;
      this.hint = 'schedule.demoHint';
    }
    if (seq !== this.loadSeq) {
      return;
    }
    this.loading = false;
    this.rebuildMerged();
  }

  /**
   * zhjw 事件 → 课程块（节次区间换算）：
   * 起始按既有阈值分桶；结束按大节结束时间判定；异常时间跳过或兜底单节并记日志。
   */
  private mapEventsToBlocks(events: ScheduleEvent[]): ScheduleBlock[] {
    const sorted: ScheduleEvent[] = events.slice(0).sort((a: ScheduleEvent, b: ScheduleEvent): number => {
      return a.startTime.localeCompare(b.startTime);
    });
    const blocks: ScheduleBlock[] = [];
    for (let i: number = 0; i < sorted.length; i++) {
      const ev: ScheduleEvent = sorted[i];
      if (ev.date.length < 10) {
        Log.i('SchedAct', 'MAP_SKIP date=%{public}s title=%{public}s', ev.date, ev.title);
        continue;
      }
      const d: Date = new Date(ev.date.substring(0, 10) + 'T00:00:00');
      if (isNaN(d.getTime())) {
        Log.i('SchedAct', 'MAP_SKIP badDate=%{public}s title=%{public}s', ev.date, ev.title);
        continue;
      }
      const startMin: number = parseHm(ev.startTime);
      if (startMin < 0) {
        Log.i('SchedAct', 'MAP_SKIP badStart=%{public}s title=%{public}s', ev.startTime, ev.title);
        continue;
      }
      const startIdx: number = startPeriodIndex(startMin);
      const endMin: number = parseHm(ev.endTime);
      let endIdx: number = startIdx;
      if (endMin < 0 || endMin <= startMin) {
        // 结束时间缺失/非法/不晚于开始：兜底为单节（保留课程可见），记日志
        Log.i('SchedAct', 'MAP_FALLBACK_SINGLE end=%{public}s title=%{public}s', ev.endTime, ev.title);
      } else {
        endIdx = endPeriodIndex(endMin, startIdx);
      }
      const block: ScheduleBlock = new ScheduleBlock();
      block.dayIndex = (d.getDay() + 6) % 7;
      block.startPeriod = startIdx;
      block.endPeriod = endIdx;
      block.title = ev.title;
      block.location = ev.location;
      block.date = ev.date.substring(0, 10);
      block.startTime = ev.startTime;
      block.endTime = ev.endTime;
      blocks.push(block);
    }
    return applyScheduleColors(blocks);
  }

  /**
   * 个人日程 → 网格块：日期匹配当周日列（非当周不渲染）；
   * 起止时间映射大节（越界钳制首/末节）；kind='personal' 走警示色渲染。
   */
  private personalEventToBlock(ev: PersonalEvent, weekDates: string[]): ScheduleBlock | undefined {
    let dayIndex: number = -1;
    for (let i: number = 0; i < weekDates.length; i++) {
      if (weekDates[i] === ev.date) {
        dayIndex = i;
        break;
      }
    }
    if (dayIndex < 0) {
      return undefined;
    }
    const startMin: number = timeToMinutes(ev.startTime);
    const endMin: number = timeToMinutes(ev.endTime);
    if (startMin < 0 || endMin < 0) {
      return undefined;
    }
    const block: ScheduleBlock = new ScheduleBlock();
    block.dayIndex = dayIndex;
    block.startPeriod = startPeriodIndex(startMin);
    block.endPeriod = endPeriodIndex(endMin, block.startPeriod);
    block.title = ev.title;
    block.location = ev.location;
    block.date = ev.date;
    block.startTime = ev.startTime;
    block.endTime = ev.endTime;
    block.kind = 'personal';
    block.eventId = ev.id;
    return block;
  }

  /** 合并课程块 + 当周个人日程 → 网格 blocks；重算选中日列表 */
  private rebuildMerged(): void {
    const merged: ScheduleBlock[] = [];
    for (let i: number = 0; i < this.courseBlocks.length; i++) {
      merged.push(this.courseBlocks[i]);
    }
    const weekDates: string[] = this.weekStart.length > 0 ? weekDatesOf(this.weekStart) : [];
    for (let i: number = 0; i < this.personalEvents.length; i++) {
      const block: ScheduleBlock | undefined = this.personalEventToBlock(this.personalEvents[i], weekDates);
      if (block !== undefined) {
        merged.push(block);
      }
    }
    this.blocks = merged;
    this.rebuildDayItems();
  }

  /** 选中日条目：当日课程块 + 当日个人日程，按开始时间升序（列表显示真实时刻） */
  private rebuildDayItems(): void {
    const items: ScheduleDayItem[] = [];
    const target: string = this.selectedDate;
    if (target.length > 0) {
      for (let i: number = 0; i < this.courseBlocks.length; i++) {
        const b: ScheduleBlock = this.courseBlocks[i];
        if (b.date !== target) {
          continue;
        }
        const item: ScheduleDayItem = new ScheduleDayItem();
        item.kind = 'course';
        item.date = b.date;
        item.title = b.title;
        item.location = b.location;
        item.startTime = b.startTime;
        item.endTime = b.endTime;
        item.block = b;
        items.push(item);
      }
      for (let i: number = 0; i < this.personalEvents.length; i++) {
        const ev: PersonalEvent = this.personalEvents[i];
        if (ev.date !== target) {
          continue;
        }
        const item: ScheduleDayItem = new ScheduleDayItem();
        item.kind = 'personal';
        item.refId = ev.id;
        item.date = ev.date;
        item.title = ev.title;
        item.location = ev.location;
        item.note = ev.note;
        item.startTime = ev.startTime;
        item.endTime = ev.endTime;
        item.event = ev;
        items.push(item);
      }
    }
    items.sort((a: ScheduleDayItem, b: ScheduleDayItem): number => {
      const byStart: number = a.startTime.localeCompare(b.startTime);
      return byStart !== 0 ? byStart : a.title.localeCompare(b.title);
    });
    this.dayItems = items;
  }

  /** 切换到目标日期所在周（目标周不在当前显示周时；钳制到 ±MAX_WEEK_OFFSET） */
  private switchToWeekOf(dateText: string): void {
    const targetMonday: string = mondayOfDate(dateText);
    const thisMonday: string = mondayOfDate(this.todayDateText());
    if (targetMonday.length === 0 || thisMonday.length === 0 || targetMonday === this.weekStart) {
      return;
    }
    const t: Date | undefined = parseDateText(targetMonday);
    const b: Date | undefined = parseDateText(thisMonday);
    if (t === undefined || b === undefined) {
      return;
    }
    const dayDiff: number = Math.round((t.getTime() - b.getTime()) / 86400000);
    const offset: number = Math.round(dayDiff / 7);
    const clamped: number = Math.max(-MAX_WEEK_OFFSET, Math.min(MAX_WEEK_OFFSET, offset));
    this.loadWeek(clamped);
  }

  /** 个人日程写成功后：选中目标日期；目标日期不在当前周则切换周次（周块与列表随重载刷新） */
  private afterPersonalWrite(dateText: string): void {
    this.selectedDate = dateText;
    this.reloadPersonalEvents();
    const monday: string = mondayOfDate(dateText);
    if (monday.length > 0 && monday !== this.weekStart) {
      this.switchToWeekOf(dateText);
    }
  }

  // ── 弹层（课程详情 / 个人日程表单）──

  /** 关闭弹层并复位模式与选中块 */
  private closeSheet(): void {
    this.sheetVisible = false;
    this.sheetMode = 'none';
    this.detailBlock = null;
    this.detailEvent = null;
  }

  /** 打开课程详情（只读） */
  private openCourseDetail(block: ScheduleBlock): void {
    this.detailBlock = block;
    this.sheetMode = 'courseDetail';
    this.sheetVisible = true;
  }

  /** 打开新增日程表单（预填选中日期） */
  private openCreateForm(): void {
    this.formMode = 'create';
    this.editingId = '';
    this.formTitle = '';
    this.formDate = this.selectedDate.length > 0 ? this.selectedDate : this.todayDateText();
    // 默认时间（FR-003）：09:00 – 10:00，用户只填标题即可保存
    this.formStart = '09:00';
    this.formEnd = '10:00';
    this.formLocation = '';
    this.formNote = '';
    this.sheetMode = 'form';
    this.sheetVisible = true;
  }

  /** 按 id 查个人日程（网格个人块点击 → 详情） */
  private findEventById(id: string): PersonalEvent | undefined {
    if (id.length === 0) {
      return undefined;
    }
    for (let i: number = 0; i < this.personalEvents.length; i++) {
      if (this.personalEvents[i].id === id) {
        return this.personalEvents[i];
      }
    }
    return undefined;
  }

  /** 打开个人日程详情（编辑/删除入口；课程详情保持只读不受影响） */
  private openPersonalDetail(ev: PersonalEvent): void {
    this.detailEvent = ev;
    this.sheetMode = 'personalDetail';
    this.sheetVisible = true;
  }

  /** 详情 → 编辑：复用表单并预填原值（不关闭弹层，sheetMode 切换内容） */
  private openEditForm(): void {
    const ev: PersonalEvent | null = this.detailEvent;
    if (ev === null) {
      return;
    }
    this.formMode = 'edit';
    this.editingId = ev.id;
    this.formTitle = ev.title;
    this.formDate = ev.date;
    this.formStart = ev.startTime;
    this.formEnd = ev.endTime;
    this.formLocation = ev.location;
    this.formNote = ev.note;
    this.sheetMode = 'form';
    this.sheetVisible = true;
  }

  /** 删除二次确认（标题/正文/取消均走词典；取消不触发任何写操作） */
  private confirmDeleteEvent(): void {
    const ev: PersonalEvent | null = this.detailEvent;
    if (ev === null) {
      return;
    }
    this.getUIContext().showAlertDialog({
      title: this.tr('schedule.personal.deleteTitle'),
      message: this.trp('schedule.personal.deleteMessage', { 'title': ev.title }),
      primaryButton: {
        value: this.tr('common.cancel'),
        action: (): void => {}
      },
      secondaryButton: {
        value: this.tr('schedule.personal.delete'),
        fontColor: Theme.error,
        action: (): void => {
          this.deleteEvent();
        }
      }
    });
  }

  /** 确认删除：成功关弹层并刷新周块与列表；失败保留详情并提示 */
  private deleteEvent(): void {
    const ev: PersonalEvent | null = this.detailEvent;
    if (ev === null || this.deleting) {
      return;
    }
    this.deleting = true;
    ScheduleManager.removePersonalEvent(ev.id).then((ok: boolean): void => {
      this.deleting = false;
      if (!ok) {
        this.showToast(this.tr('schedule.personal.deleteFailed'));
        return;
      }
      this.closeSheet();
      // 刷新网格（移除个人块）与选中日列表（剩课程或显示当天暂无安排）
      this.reloadPersonalEvents();
    }).catch((): void => {
      // 异常路径：复位删除态并提示，避免 deleting 卡 true 永久禁用删除按钮
      this.deleting = false;
      this.showToast(this.tr('schedule.personal.deleteFailed'));
    });
  }

  /** 表单标题：新增 / 编辑 */
  private formTitleText(): string {
    return this.formMode === 'edit' ? this.tr('schedule.personal.editTitle') : this.tr('schedule.personal.createTitle');
  }

  /** 表单日期行显示：本地化格式（YYYY-MM-DD 经 parseDateText + fmtDate；内部仍保存 YYYY-MM-DD） */
  private formDateDisplayText(): string {
    if (this.formDate.length === 0) {
      return 'YYYY-MM-DD';
    }
    const d: Date | undefined = parseDateText(this.formDate);
    return d !== undefined ? this.fmtDate(d) : this.formDate;
  }

  /** 日期选择弹窗（onDateAccept 取值；取消保持原值；范围与周导航 ±MAX_WEEK_OFFSET 周动态对齐） */
  private pickFormDate(): void {
    const parsed: Date | undefined = parseDateText(this.formDate);
    this.getUIContext().showDatePickerDialog({
      start: formDateMin(),
      end: formDateMax(),
      selected: parsed !== undefined ? parsed : new Date(),
      onDateAccept: (value: Date): void => {
        this.formDate = formatDateText(value);
      },
    });
  }

  /** 时间选择弹窗（useMilitaryTime 24 小时制；field: 'start' | 'end'） */
  private pickFormTime(field: string): void {
    const minutes: number = timeToMinutes(field === 'start' ? this.formStart : this.formEnd);
    const selected: Date = new Date();
    if (minutes >= 0) {
      selected.setHours(Math.floor(minutes / 60), minutes % 60, 0, 0);
    } else {
      selected.setHours(9, 0, 0, 0);
    }
    this.getUIContext().showTimePickerDialog({
      selected: selected,
      useMilitaryTime: true,
      onAccept: (value: TimePickerResult): void => {
        const text: string = pad2(value.hour) + ':' + pad2(value.minute);
        if (field === 'start') {
          this.formStart = text;
        } else {
          this.formEnd = text;
        }
      },
    });
  }

  /** 表单校验：标题非空、日期合法、时间合法且结束晚于开始（不满足给可读 toast） */
  private validateForm(date: string, startNorm: string, endNorm: string): boolean {
    if (this.formTitle.trim().length === 0) {
      this.showToast(this.tr('schedule.personal.titleRequired'));
      return false;
    }
    if (!isValidDateText(date)) {
      this.showToast(this.tr('schedule.personal.saveFailed'));
      return false;
    }
    if (startNorm.length === 0 || endNorm.length === 0
      || timeToMinutes(endNorm) <= timeToMinutes(startNorm)) {
      this.showToast(this.tr('schedule.personal.timeInvalid'));
      return false;
    }
    return true;
  }

  /** 保存表单：新增走 addPersonalEvent，编辑走 updatePersonalEvent；失败保留表单并提示 */
  private saveForm(): void {
    if (this.saving) {
      return;
    }
    const date: string = this.formDate.trim();
    const startNorm: string = normalizeTimeText(this.formStart.trim());
    const endNorm: string = normalizeTimeText(this.formEnd.trim());
    if (!this.validateForm(date, startNorm, endNorm)) {
      return;
    }
    const input: PersonalEventInput = new PersonalEventInput();
    input.title = this.formTitle.trim();
    input.date = date;
    input.startTime = startNorm;
    input.endTime = endNorm;
    input.location = this.formLocation.trim();
    input.note = this.formNote.trim();
    this.saving = true;
    if (this.formMode === 'edit' && this.editingId.length > 0) {
      ScheduleManager.updatePersonalEvent(this.editingId, input).then((ok: boolean): void => {
        this.saving = false;
        if (!ok) {
          this.showToast(this.tr('schedule.personal.saveFailed'));
          return;
        }
        this.closeSheet();
        this.afterPersonalWrite(date);
      }).catch((): void => {
        // 异常兜底：复位 saving（否则 onWillDismiss 的 saving 守卫导致弹层永久无法关闭）
        this.saving = false;
        this.showToast(this.tr('schedule.personal.saveFailed'));
      });
      return;
    }
    ScheduleManager.addPersonalEvent(input).then((ev: PersonalEvent | undefined): void => {
      this.saving = false;
      if (ev === undefined) {
        // 校验/持久化失败：保留表单（已填内容不丢），提示后可重试
        this.showToast(this.tr('schedule.personal.saveFailed'));
        return;
      }
      this.closeSheet();
      this.afterPersonalWrite(ev.date);
    }).catch((): void => {
      // 异常兜底：复位 saving（否则 onWillDismiss 的 saving 守卫导致弹层永久无法关闭）
      this.saving = false;
      this.showToast(this.tr('schedule.personal.saveFailed'));
    });
  }

  // ── 课程详情弹层（US1）：取值方法（detailBlock 空安全兜底，文案全部走词典） ──

  private detailTitleText(): string {
    return this.detailBlock !== null ? this.detailBlock.title : '';
  }

  /** 详情日期：YYYY-MM-DD → 按语言格式化；解析失败原样展示 */
  private detailDateText(): string {
    const b: ScheduleBlock | null = this.detailBlock;
    if (b === null) {
      return '';
    }
    if (b.date.length >= 10) {
      const d: Date = new Date(b.date.substring(0, 10) + 'T00:00:00');
      if (!isNaN(d.getTime())) {
        return this.fmtDate(d);
      }
    }
    return b.date;
  }

  /** 星期：schedule.day0-6（周一为 0） */
  private detailWeekdayText(): string {
    const b: ScheduleBlock | null = this.detailBlock;
    if (b === null || b.dayIndex < 0 || b.dayIndex > 6) {
      return '';
    }
    return this.tr('schedule.day' + String(b.dayIndex));
  }

  /** 节次区间（1 基）：第 {start}–{end} 节 */
  private detailPeriodText(): string {
    const b: ScheduleBlock | null = this.detailBlock;
    if (b === null) {
      return '';
    }
    return this.trp('schedule.detail.periodRange',
      { 'start': String(b.startPeriod + 1), 'end': String(b.endPeriod + 1) });
  }

  /** 起止时间：endTime 为空时只显示 startTime */
  private detailTimeText(): string {
    const b: ScheduleBlock | null = this.detailBlock;
    if (b === null) {
      return '';
    }
    if (b.endTime.trim().length === 0) {
      return b.startTime;
    }
    return b.startTime + ' – ' + b.endTime;
  }

  /** 地点：空/纯空白 → 「未填写」占位 */
  private detailLocationText(): string {
    const b: ScheduleBlock | null = this.detailBlock;
    if (b === null) {
      return '';
    }
    const loc: string = b.location.trim();
    return loc.length > 0 ? loc : this.tr('schedule.detail.noLocation');
  }

  // ── 个人日程详情弹层（US3/US4）：取值方法（detailEvent 空安全兜底，文案全部走词典） ──

  private personalDetailTitleText(): string {
    return this.detailEvent !== null ? this.detailEvent.title : '';
  }

  /** 详情日期：YYYY-MM-DD → 按语言格式化；解析失败原样展示 */
  private personalDetailDateText(): string {
    const ev: PersonalEvent | null = this.detailEvent;
    if (ev === null) {
      return '';
    }
    const d: Date | undefined = parseDateText(ev.date);
    return d !== undefined ? this.fmtDate(d) : ev.date;
  }

  /** 星期：schedule.day0-6（周一为 0） */
  private personalDetailWeekdayText(): string {
    const ev: PersonalEvent | null = this.detailEvent;
    if (ev === null) {
      return '';
    }
    const wd: number = dateToWeekdayIndex(ev.date);
    return wd >= 0 ? this.tr('schedule.day' + String(wd)) : '';
  }

  /** 起止时间 */
  private personalDetailTimeText(): string {
    const ev: PersonalEvent | null = this.detailEvent;
    if (ev === null) {
      return '';
    }
    if (ev.endTime.trim().length === 0) {
      return ev.startTime;
    }
    return ev.startTime + ' – ' + ev.endTime;
  }

  /** 地点：空/纯空白 → 「未填写」占位 */
  private personalDetailLocationText(): string {
    const ev: PersonalEvent | null = this.detailEvent;
    if (ev === null) {
      return '';
    }
    const loc: string = ev.location.trim();
    return loc.length > 0 ? loc : this.tr('schedule.detail.noLocation');
  }

  /** 备注：空/纯空白 → 「未填写」占位 */
  private personalDetailNoteText(): string {
    const ev: PersonalEvent | null = this.detailEvent;
    if (ev === null) {
      return '';
    }
    const note: string = ev.note.trim();
    return note.length > 0 ? note : this.tr('schedule.detail.noLocation');
  }

  /** 选中日标题：日期 · 星期（schedule.day0-6） */
  private selectedDayTitleText(): string {
    const d: Date | undefined = parseDateText(this.selectedDate);
    if (d === undefined) {
      return this.selectedDate;
    }
    const wd: number = dateToWeekdayIndex(this.selectedDate);
    if (wd < 0) {
      return this.fmtDate(d);
    }
    return this.trp('schedule.personal.dayTitle',
      { 'date': this.fmtDate(d), 'day': this.tr('schedule.day' + String(wd)) });
  }

  @Builder
  private DetailRowBuilder(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(FontSize.caption)
        .fontColor(Theme.textMuted)
        .width(76)
      Text(value)
        .fontSize(FontSize.body)
        .fontColor(Theme.text)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  private DetailSheetBuilder() {
    // 内容区可滚动：弹层高度下，超长课程名/地点仍可完整查看
    Scroll() {
      Column() {
        // 弹层标题区：小标签 + 课程名（完整展示，不截断）
        Column({ space: Space.xs }) {
          Text(this.tr('schedule.detail.title'))
            .fontSize(FontSize.micro)
            .fontColor(Theme.textMuted)
          Text(this.detailTitleText())
            .fontSize(FontSize.h2)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.text)
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ top: Space.lg, bottom: Space.md })

        Divider()
          .color(Theme.divider)

        // 详情字段：日期 / 星期 / 节次 / 时间 / 地点
        Column({ space: Space.md }) {
          this.DetailRowBuilder(this.tr('schedule.detail.date'), this.detailDateText())
          this.DetailRowBuilder(this.tr('schedule.detail.weekday'), this.detailWeekdayText())
          this.DetailRowBuilder(this.tr('schedule.detail.periods'), this.detailPeriodText())
          this.DetailRowBuilder(this.tr('schedule.detail.time'), this.detailTimeText())
          this.DetailRowBuilder(this.tr('schedule.location'), this.detailLocationText())
        }
        .width('100%')
        .padding({ left: Space.lg, right: Space.lg, top: Space.md, bottom: Space.lg })
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  /** 个人日程详情弹层（US3/US4）：字段只读展示 + 「编辑」「删除」操作 */
  @Builder
  private PersonalDetailSheetBuilder() {
    Scroll() {
      Column() {
        // 弹层标题区：小标签 + 日程名（完整展示，不截断）
        Column({ space: Space.xs }) {
          Text(this.tr('schedule.personal.detailTitle'))
            .fontSize(FontSize.micro)
            .fontColor(Theme.textMuted)
          Text(this.personalDetailTitleText())
            .fontSize(FontSize.h2)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.text)
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ top: Space.lg, bottom: Space.md })

        Divider()
          .color(Theme.divider)

        // 详情字段：日期 / 星期 / 时间 / 地点 / 备注
        Column({ space: Space.md }) {
          this.DetailRowBuilder(this.tr('schedule.personal.date'), this.personalDetailDateText())
          this.DetailRowBuilder(this.tr('schedule.detail.weekday'), this.personalDetailWeekdayText())
          this.DetailRowBuilder(this.tr('schedule.detail.time'), this.personalDetailTimeText())
          this.DetailRowBuilder(this.tr('schedule.personal.location'), this.personalDetailLocationText())
          this.DetailRowBuilder(this.tr('schedule.personal.note'), this.personalDetailNoteText())
        }
        .width('100%')
        .padding({ left: Space.lg, right: Space.lg, top: Space.md })

        // 操作区：编辑（回表单预填）/ 删除（二次确认）
        Row() {
          Button(this.tr('schedule.personal.edit'))
            .type(ButtonType.Normal)
            .width('48%')
            .height(44)
            .fontSize(FontSize.body)
            .fontColor(Theme.text)
            .backgroundColor(Theme.surfaceAlt)
            .borderRadius(10)
            .onClick(() => {
              this.openEditForm();
            })

          Blank()

          Button(this.tr('schedule.personal.delete'))
            .type(ButtonType.Normal)
            .width('48%')
            .height(44)
            .fontSize(FontSize.body)
            .fontColor(Theme.error)
            .backgroundColor(Theme.surfaceAlt)
            .borderRadius(10)
            .enabled(!this.deleting)
            .opacity(this.deleting ? 0.6 : 1)
            .onClick(() => {
              this.confirmDeleteEvent();
            })
        }
        .width('100%')
        .padding({ left: Space.lg, right: Space.lg, top: Space.md, bottom: Space.lg })
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  /**
   * 表单选择行：label + 当前值（空值显示格式占位）；点击打开对应选择弹窗。
   * 【注意】必须直接读取 this.formX 状态，不能经 @Builder 形参按值传入：
   * 按值传参时状态改变不会刷新 @Builder 内 UI（ArkUI 官方约束），
   * 会出现「选择器已确认但行内仍显示 HH:mm」的假象。
   */
  @Builder
  private FormDateRowBuilder() {
    Row() {
      Text(this.tr('schedule.personal.date'))
        .fontSize(FontSize.caption)
        .fontColor(Theme.textMuted)
      Blank()
      // 显示本地化格式（parseDateText + fmtDate）；内部仍保存 YYYY-MM-DD
      Text(this.formDateDisplayText())
        .fontSize(FontSize.body)
        .fontColor(this.formDate.length > 0 ? Theme.text : Theme.textMuted)
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .backgroundColor(Theme.surface)
    .border({ width: 1, color: Theme.border })
    .borderRadius(10)
    .onClick(() => {
      this.pickFormDate();
    })
    .alignItems(VerticalAlign.Center)
  }

  /** 表单开始时间行（直接读取 this.formStart，保证选择后即时刷新） */
  @Builder
  private FormStartRowBuilder() {
    Row() {
      Text(this.tr('schedule.personal.start'))
        .fontSize(FontSize.caption)
        .fontColor(Theme.textMuted)
      Blank()
      Text(this.formStart.length > 0 ? this.formStart : 'HH:mm')
        .fontSize(FontSize.body)
        .fontColor(this.formStart.length > 0 ? Theme.text : Theme.textMuted)
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .backgroundColor(Theme.surface)
    .border({ width: 1, color: Theme.border })
    .borderRadius(10)
    .onClick(() => {
      this.pickFormTime('start');
    })
    .alignItems(VerticalAlign.Center)
  }

  /** 表单结束时间行（直接读取 this.formEnd，保证选择后即时刷新） */
  @Builder
  private FormEndRowBuilder() {
    Row() {
      Text(this.tr('schedule.personal.end'))
        .fontSize(FontSize.caption)
        .fontColor(Theme.textMuted)
      Blank()
      Text(this.formEnd.length > 0 ? this.formEnd : 'HH:mm')
        .fontSize(FontSize.body)
        .fontColor(this.formEnd.length > 0 ? Theme.text : Theme.textMuted)
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .backgroundColor(Theme.surface)
    .border({ width: 1, color: Theme.border })
    .borderRadius(10)
    .onClick(() => {
      this.pickFormTime('end');
    })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private FormSheetBuilder() {
    Column() {
      // 字段区可滚动：键盘弹起导致弹层压缩时仍可访问全部字段
      Scroll() {
        Column() {
          Text(this.formTitleText())
            .fontSize(FontSize.h2)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.text)
            .margin({ bottom: Space.md })

          TextInput({ placeholder: this.tr('schedule.personal.titleLabel'), text: this.formTitle })
            .width('100%')
            .height(44)
            .fontSize(FontSize.body)
            .backgroundColor(Theme.surface)
            .border({ width: 1, color: Theme.border })
            .borderRadius(10)
            .padding({ left: 12 })
            .margin({ bottom: 10 })
            .onChange((v: string): void => {
              this.formTitle = v;
            })

          this.FormDateRowBuilder()

          Row({ space: Space.sm }) {
            Column() {
              this.FormStartRowBuilder()
            }
            .layoutWeight(1)

            Column() {
              this.FormEndRowBuilder()
            }
            .layoutWeight(1)
          }
          .width('100%')
          .margin({ top: 10, bottom: 10 })

          TextInput({ placeholder: this.tr('schedule.personal.location'), text: this.formLocation })
            .width('100%')
            .height(44)
            .fontSize(FontSize.body)
            .backgroundColor(Theme.surface)
            .border({ width: 1, color: Theme.border })
            .borderRadius(10)
            .padding({ left: 12 })
            .margin({ bottom: 10 })
            .onChange((v: string): void => {
              this.formLocation = v;
            })

          TextInput({ placeholder: this.tr('schedule.personal.note'), text: this.formNote })
            .width('100%')
            .height(44)
            .fontSize(FontSize.body)
            .backgroundColor(Theme.surface)
            .border({ width: 1, color: Theme.border })
            .borderRadius(10)
            .padding({ left: 12 })
            .onChange((v: string): void => {
              this.formNote = v;
            })
        }
        .width('100%')
        .padding({ left: Space.lg, right: Space.lg, top: Space.lg })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)

      // 固定操作栏：不随字段区滚动，键盘弹起压缩弹层时「保存」仍可见
      Row() {
        // 保存中禁用「取消」：避免持久化进行途中关闭表单造成状态断裂（评审修复）
        Button(this.tr('common.cancel'))
          .type(ButtonType.Normal)
          .width('48%')
          .height(44)
          .fontSize(FontSize.body)
          .fontColor(Theme.text)
          .backgroundColor(Theme.surfaceAlt)
          .borderRadius(10)
          .enabled(!this.saving)
          .opacity(this.saving ? 0.6 : 1)
          .onClick(() => {
            this.closeSheet();
          })

        Blank()

        Button(this.tr('schedule.personal.save'))
          .type(ButtonType.Normal)
          .width('48%')
          .height(44)
          .fontSize(FontSize.body)
          .fontColor(Theme.textInvert)
          .backgroundColor(Theme.primary)
          .borderRadius(10)
          .enabled(!this.saving)
          .opacity(this.saving ? 0.6 : 1)
          .onClick(() => {
            this.saveForm();
          })
      }
      .width('100%')
      .padding({ left: Space.lg, right: Space.lg, top: Space.sm, bottom: Space.lg })
    }
    .width('100%')
    .height('100%')
  }

  /** 弹层内容：按 sheetMode 分发（课程详情只读 / 个人日程详情 / 个人日程表单） */
  @Builder
  private ActiveSheetBuilder() {
    if (this.sheetMode === 'form') {
      this.FormSheetBuilder()
    } else if (this.sheetMode === 'personalDetail') {
      this.PersonalDetailSheetBuilder()
    } else {
      this.DetailSheetBuilder()
    }
  }

  /** 选中日区块：标题（日期 · 星期 + 今日徽标）+ 合并列表 */
  @Builder
  private SelectedDaySectionBuilder() {
    Column() {
      Row({ space: Space.sm }) {
        Text(this.selectedDayTitleText())
          .fontSize(FontSize.h3)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.text)
        if (this.selectedDate === this.todayDateText()) {
          Text(this.tr('schedule.personal.todayTitle'))
            .fontSize(FontSize.micro)
            .fontColor(Theme.primary)
            .backgroundColor(Theme.primaryMuted)
            .borderRadius(Radius.sm)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ top: Space.md, bottom: Space.sm })

      ScheduleDayList({
        items: this.dayItems,
        selectedDate: this.selectedDate,
        onItemSelect: (item: ScheduleDayItem): void => {
          if (item.kind === 'course' && item.block !== undefined) {
            this.openCourseDetail(item.block);
          } else if (item.kind === 'personal' && item.event !== undefined) {
            // 个人日程条目 → 详情（编辑/删除入口；US3/US4）
            this.openPersonalDetail(item.event);
          }
        },
      })
    }
    .width('100%')
    .padding({ left: Space.lg, right: Space.lg, bottom: Space.lg })
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      SafeTop()

      // 头部
      Column() {
        ScreenHeader({
          eyebrow: 'SCHEDULE',
          title: this.tr('schedule.title'),
          subtitle: this.rangeLabel.length > 0
            ? (this.weekNumber > 0
              ? `${this.rangeLabel} · ${this.trp('schedule.week', { 'n': String(this.weekNumber) })}`
              : this.rangeLabel)
            : this.tr('schedule.subtitle'),
        })
      }
      .width('100%')
      .padding({ left: Space.lg, right: Space.lg, top: Space.lg, bottom: Space.sm })

      // 周选择器（36×36 白底方块 ‹ › + 周标签 + 新增日程入口，点中间回本周）
      Row() {
        Text('‹')
          .fontSize(20)
          .fontColor(Theme.text)
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(Radius.sm)
          .backgroundColor(Theme.surface)
          .border({ width: 1, color: Theme.borderSubtle })
          .onClick(() => {
            if (!this.loading && this.weekOffset > -MAX_WEEK_OFFSET) {
              this.loadWeek(this.weekOffset - 1);
            }
          })

        Column() {
          Text(this.weekNumber > 0
            ? this.trp('schedule.week', { 'n': String(this.weekNumber) })
            : (this.weekOffset === 0 ? this.tr('schedule.thisWeek') : this.tr('schedule.offSemester')))
            .fontSize(FontSize.h3)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.text)
          Text(this.rangeLabel)
            .fontSize(FontSize.micro)
            .fontColor(Theme.textMuted)
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1)
        .onClick(() => {
          if (!this.loading && this.weekOffset !== 0) {
            this.loadWeek(0);
          }
        })

        Text('›')
          .fontSize(20)
          .fontColor(Theme.text)
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(Radius.sm)
          .backgroundColor(Theme.surface)
          .border({ width: 1, color: Theme.borderSubtle })
          .onClick(() => {
            if (!this.loading && this.weekOffset < MAX_WEEK_OFFSET) {
              this.loadWeek(this.weekOffset + 1);
            }
          })

        // 新增日程入口（个人日程）
        Text('+')
          .fontSize(20)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.textInvert)
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(Radius.sm)
          .backgroundColor(Theme.primary)
          .margin({ left: Space.sm })
          .onClick(() => {
            this.openCreateForm();
          })
      }
      .width('100%')
      .padding({ left: Space.lg, right: Space.lg, top: Space.sm, bottom: Space.sm })

      // 加载/空态提示行
      if (this.loading || this.hint.length > 0) {
        Row({ space: Space.sm }) {
          if (this.loading) {
            LoadingProgress()
              .width(16)
              .height(16)
              .color(Theme.primary)
          }
          Text(this.loading ? this.tr('status.loading') : this.tr(this.hint))
            .fontSize(FontSize.caption)
            .fontColor(Theme.textMuted)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: Space.xs, bottom: Space.xs })
      }

      // 分割线
      Divider()
        .color(Theme.divider)

      // 整页内容滚动：周网格 + 选中日标题与合并列表
      Scroll() {
        Column() {
          // 块状课表网格（时间轴 + 日列头 + 课程/个人日程块；纯展示，字样经 props 传入）
          ScheduleGrid({
            blocks: this.blocks,
            axisLabels: this.axisLabelList(),
            dayLabels: this.dayLabelList(),
            dateLabels: this.dateLabels,
            cellHeight: GRID_CELL_HEIGHT,
            todayIndex: this.todayIndex,
            nowMinuteOfDay: this.nowMinuteOfDay,
            personalBadge: this.tr('schedule.personal.badge'),
            selectedIndex: this.selectedDayIndex(),
            onDaySelect: (index: number): void => {
              this.selectDayByIndex(index);
            },
            onBlockSelect: (block: ScheduleBlock): void => {
              if (block.kind === 'personal') {
                // 个人日程块 → 详情（编辑/删除入口；US3/US4）
                const ev: PersonalEvent | undefined = this.findEventById(block.eventId);
                if (ev !== undefined) {
                  this.openPersonalDetail(ev);
                }
                return;
              }
              this.openCourseDetail(block);
            },
          })
          .width('100%')

          this.SelectedDaySectionBuilder()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.surface)
    // 底部弹层（唯一 bindSheet；课程详情只读 / 个人日程详情 / 表单，按 sheetMode 分发）
    .bindSheet($$this.sheetVisible, this.ActiveSheetBuilder(), {
      height: this.sheetMode === 'form' ? 500 : (this.sheetMode === 'personalDetail' ? 440 : 360),
      dragBar: false,
      showClose: true,
      // 仅禁用下滑关闭；关闭按钮 / 点击遮罩 / 返回键仍可关闭；
      // 保存中（saving）禁止任何方式关闭，避免保存被中断
      onWillDismiss: (dismissAction: DismissSheetAction) => {
        if (this.saving) {
          return;
        }
        if (dismissAction.reason !== DismissReason.SLIDE_DOWN) {
          dismissAction.dismiss();
        }
      },
      onDisappear: () => {
        this.sheetMode = 'none';
        this.detailBlock = null;
        this.detailEvent = null;
        this.sheetVisible = false;
      },
    })
  }
}
