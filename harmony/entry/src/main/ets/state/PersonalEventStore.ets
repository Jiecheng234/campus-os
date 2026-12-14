/**
 * ============================================================================
 * PersonalEventStore — 个人日程共享存储（schedule-personal-events 特性）
 * ============================================================================
 *
 * 【定位】个人日程数据的唯一读写入口：
 *   - 日程页（新增/编辑/删除/详情）、首页（今日合并）、
 *     AgentWriteTools（AI add/remove_personal_event）统一经本 store 读写，
 *     消除 AI 私有缓存与页面内存列表的两套数据源。
 *   - 页面一律经 ScheduleManager 门面访问（本 store 不直接暴露给 UI）。
 *
 * 【持久化】StorageKeys.PERSONAL_EVENTS（@campusos/personal_events），
 * 值为 PersonalEvent[] 的 JSON 字符串；读取时逐条解析并做内容校验
 * （id/title trim 非空、date 真实、时间格式合法），缺字段或类型不符的条目跳过并 Log.w
 * （旧「周几+节次」格式自然被忽略）。历史脏数据（结束不晚于开始）保留进入缓存展示
 * （网格最小高度兜底、列表显示真实时刻），写入路径仍严格拒绝；无法解析的原始非法/旧格式
 * 条目收集到模块级数组，持久化时随合法条目一并原样写回（忽略但不删除）。
 * 【损坏恢复】内容损坏（JSON 损坏/顶层非数组）：先把原始串 best-effort 备份到固定键
 * `<PERSONAL_EVENTS>.corrupt.latest`（仅排障用，不参与正常读取；固定键后写覆盖，
 * 不随冷启动累积），再以空列表恢复
 * 并放行后续写操作；存储读取 I/O 失败：置 loadFailed，写操作经 ensureWritable 最多
 * 重试两次加载，仍失败则中止写（空缓存不得覆盖可能仍可恢复的磁盘数据）。
 *
 * 【模式】严格沿用 ManualDeadlineStore：懒加载（幂等、并发共享同一 load task）
 * + 模块级缓存 + 串行写队列 + 订阅列表 + AppStorage 变更信号 personalEventsTick。
 *
 * 【校验】标题 trim 非空；日期为真实 YYYY-MM-DD；时间接受 H:mm/HH:mm 归一为
 * HH:mm；endTime 严格晚于 startTime。任一不满足返回 undefined/false，不落盘。
 */
import { PersonalEvent } from '../domain/ScheduleTypes';
import { PreferencesStorage } from '../storage/PreferencesStorage';
import { StorageKeys } from '../storage/StorageKeys';
import { isValidDateText, normalizeTimeText, timeToMinutes } from '../utils/ScheduleDates';
import { Log } from '../utils/Logger';

const LOG_TAG: string = 'PersonalEventStore';
/** AppStorage 变更信号：页面用 @StorageLink 订阅，即使 Tab 隐藏也能收到刷新通知 */
export const PERSONAL_EVENTS_TICK_KEY: string = 'personalEventsTick';

/** 新建/编辑入参（字段经 store 统一校验与归一后落盘） */
export class PersonalEventInput {
  date: string = '';
  title: string = '';
  startTime: string = '';
  endTime: string = '';
  location: string = '';
  note: string = '';
}

/** 订阅条目：id 由 subscribe 递增分配，unsubscribe 按 id 定位 */
class EventListenerEntry {
  id: number = 0;
  callback: () => void = () => {};
}

/** 进程内缓存（已排序数据源；load 幂等填充） */
let cache: PersonalEvent[] = [];
let loaded: boolean = false;
/** 最近一次读取是否 I/O 失败（Preferences 读取抛错；内容损坏不算——已备份并降级空列表）：写操作据此强制重试加载，仍失败则中止写（不得用空缓存覆盖磁盘旧数据） */
let loadFailed: boolean = false;
let loadTask: Promise<void> | undefined = undefined;
let listenerSeq: number = 0;
const listenerEntries: EventListenerEntry[] = [];
/** 串行写队列尾：append/update/remove 依次执行，避免并发写丢失更新；失败也推进队尾 */
let writeTail: Promise<void> = Promise.resolve();
/**
 * 加载时收集的原始非法/旧格式条目（「忽略但不删除」）：持久化时随合法条目一并原样写回。
 * 仅在加载成功时整体替换；loadFailed 期间写操作被中止，不会用到本数组。
 */
let preservedRawEntries: Object[] = [];

/** 入队一个写操作：前一个写 settle 后才执行（cache.slice 必须在队列内、await 持久化之前执行） */
function enqueueWrite<T>(task: () => Promise<T>): Promise<T> {
  const run: Promise<T> = writeTail.then(task);
  writeTail = run.then((): void => {}, (): void => {});
  return run;
}

/**
 * 持久化：合法条目 + 保留的原始非法/旧格式条目一起写回（忽略但不删除）。
 * 用 setString + JSON.stringify：合并数组含异构条目（PersonalEvent 与原始 JSON 对象），
 * 不走 setJson 的单一泛型形状。
 */
async function persistEvents(next: PersonalEvent[]): Promise<void> {
  const combined: Object[] = [];
  for (let i: number = 0; i < next.length; i++) {
    combined.push(next[i]);
  }
  for (let i: number = 0; i < preservedRawEntries.length; i++) {
    combined.push(preservedRawEntries[i]);
  }
  await PreferencesStorage.setString(StorageKeys.PERSONAL_EVENTS, JSON.stringify(combined));
}

/**
 * 损坏内容 best-effort 备份：把原始字符串写入固定键
 * `StorageKeys.PERSONAL_EVENTS + '.corrupt.latest'`（PreferencesStorage.setString）。
 * 固定键后写覆盖，避免每次冷启动损坏时以时间戳动态键累积残留；该键仅用于排障/人工恢复，
 * 不参与任何正常读取路径，因此不登记进 StorageKeys；
 * 备份失败仅记日志，不阻塞「空列表恢复 + 放行写操作」的主流程。
 */
async function backupCorruptRaw(raw: string): Promise<void> {
  const backupKey: string = StorageKeys.PERSONAL_EVENTS + '.corrupt.latest';
  try {
    await PreferencesStorage.setString(backupKey, raw);
    Log.w(LOG_TAG, 'corrupt personal events backed up to key=%{public}s len=%{public}d',
      backupKey, raw.length);
  } catch (e) {
    Log.w(LOG_TAG, 'corrupt personal events backup failed len=%{public}d', raw.length);
  }
}

/**
 * 解析单条持久化记录：
 *  - 结构校验：字段缺失/类型不符 → undefined（跳过脏数据与旧格式条目）；
 *  - 内容校验：id/title trim 非空、date 为真实 YYYY-MM-DD、
 *    startTime/endTime 经 normalizeTimeText 合法（格式非法条目跳过并 Log.w）；
 *  - 历史脏数据（endTime <= startTime）：格式合法即保留进入缓存（网格按最小高度兜底、
 *    列表显示真实时刻），仅 Log.w 排障；写入路径（append/update）仍严格拒绝该情形。
 */
function parseStoredEvent(entry: Object): PersonalEvent | undefined {
  if (entry === null || typeof entry !== 'object') {
    Log.w(LOG_TAG, 'skip stored event: entry is not an object');
    return undefined;
  }
  const rec: Record<string, Object> = entry as Record<string, Object>;
  const id: Object | undefined = rec['id'];
  const date: Object | undefined = rec['date'];
  const title: Object | undefined = rec['title'];
  if (typeof id !== 'string' || typeof date !== 'string' || typeof title !== 'string') {
    Log.w(LOG_TAG, 'skip stored event: id/date/title missing or wrong type');
    return undefined;
  }
  const trimmedId: string = id.trim();
  const trimmedTitle: string = title.trim();
  const trimmedDate: string = date.trim();
  if (trimmedId.length === 0 || trimmedTitle.length === 0 || !isValidDateText(trimmedDate)) {
    Log.w(LOG_TAG, 'skip stored event: blank id/title or invalid date=%{public}s', trimmedDate);
    return undefined;
  }
  const startTime: Object | undefined = rec['startTime'];
  const endTime: Object | undefined = rec['endTime'];
  if (typeof startTime !== 'string' || typeof endTime !== 'string') {
    Log.w(LOG_TAG, 'skip stored event: startTime/endTime missing or wrong type');
    return undefined;
  }
  const startNorm: string = normalizeTimeText(startTime.trim());
  const endNorm: string = normalizeTimeText(endTime.trim());
  if (startNorm.length === 0 || endNorm.length === 0) {
    Log.w(LOG_TAG, 'skip stored event: invalid time %{public}s-%{public}s title=%{public}s',
      startTime, endTime, trimmedTitle);
    return undefined;
  }
  if (timeToMinutes(endNorm) <= timeToMinutes(startNorm)) {
    // 历史脏数据（end <= start）：保留进入缓存展示（展示层兜底），写入校验仍拒绝
    Log.w(LOG_TAG, 'stored event end <= start %{public}s-%{public}s title=%{public}s (kept)',
      startNorm, endNorm, trimmedTitle);
  }
  const item: PersonalEvent = new PersonalEvent();
  item.id = trimmedId;
  item.date = trimmedDate;
  item.title = trimmedTitle;
  item.startTime = startNorm;
  item.endTime = endNorm;
  const location: Object | undefined = rec['location'];
  item.location = typeof location === 'string' ? location : '';
  const note: Object | undefined = rec['note'];
  item.note = typeof note === 'string' ? note : '';
  const createdAt: Object | undefined = rec['createdAt'];
  item.createdAt = typeof createdAt === 'string' ? createdAt : '';
  return item;
}

/** 按 date + startTime 升序副本（无法解析的字段按字符串比较自然兜底） */
function sortedCopy(): PersonalEvent[] {
  const sorted: PersonalEvent[] = cache.slice();
  sorted.sort((a: PersonalEvent, b: PersonalEvent): number => {
    const byDate: number = a.date.localeCompare(b.date);
    return byDate !== 0 ? byDate : a.startTime.localeCompare(b.startTime);
  });
  return sorted;
}

/** 数据变更广播：遍历监听器快照（回调内订阅/退订不影响本轮遍历）；任一监听器异常不影响其余 */
function broadcastChange(): void {
  const snapshot: EventListenerEntry[] = listenerEntries.slice();
  for (let i: number = 0; i < snapshot.length; i++) {
    try {
      snapshot[i].callback();
    } catch (e) {
      Log.w(LOG_TAG, 'listener notify failed idx=%{public}d', i);
    }
  }
  // AppStorage 信号：Tabs 常驻/隐藏页面收不到可见性回调时，仍能通过 @StorageLink @Watch 刷新
  try {
    AppStorage.setOrCreate<number>(PERSONAL_EVENTS_TICK_KEY, Date.now());
  } catch (e) {
    Log.w(LOG_TAG, 'tick publish failed');
  }
}

/** 校验并归一入参：非法返回 undefined（不落盘）；合法返回归一后的输入副本 */
function normalizeInput(input: PersonalEventInput): PersonalEventInput | undefined {
  const trimmedTitle: string = input.title.trim();
  const trimmedDate: string = input.date.trim();
  const start: string = normalizeTimeText(input.startTime.trim());
  const end: string = normalizeTimeText(input.endTime.trim());
  if (trimmedTitle.length === 0 || !isValidDateText(trimmedDate)) {
    return undefined;
  }
  if (start.length === 0 || end.length === 0) {
    return undefined;
  }
  // 结束必须严格晚于开始（同为合法 HH:mm 后按分钟数比较）
  if (timeToMinutes(end) <= timeToMinutes(start)) {
    return undefined;
  }
  const normalized: PersonalEventInput = new PersonalEventInput();
  normalized.date = trimmedDate;
  normalized.title = trimmedTitle;
  normalized.startTime = start;
  normalized.endTime = end;
  normalized.location = input.location.trim();
  normalized.note = input.note.trim();
  return normalized;
}

export class PersonalEventStore {
  /**
   * 懒加载持久化数据（幂等；并发调用共享同一任务）。
   * 上次读取异常（loadFailed）时不吃幂等缓存，重新执行一次加载（写操作借此强制重试）。
   * 解析失败回退空数组，不抛出。try/finally 清理 loadTask，避免 rejected Promise 被永久缓存。
   */
  static async load(): Promise<void> {
    if (loaded && !loadFailed) {
      return;
    }
    if (loadTask !== undefined) {
      await loadTask;
      return;
    }
    const task: Promise<void> = PersonalEventStore.doLoad();
    loadTask = task;
    try {
      await task;
    } finally {
      if (loadTask === task) {
        loadTask = undefined;
      }
    }
  }

  private static async doLoad(): Promise<void> {
    const items: PersonalEvent[] = [];
    const keepRaw: Object[] = [];
    let failed: boolean = false;
    let raw: string = '';
    try {
      raw = await PreferencesStorage.getString(StorageKeys.PERSONAL_EVENTS, '');
    } catch (e) {
      // 存储读取 I/O 失败：磁盘数据可能仍可恢复，置 loadFailed 阻止后续写覆盖
      failed = true;
      Log.w(LOG_TAG, 'storage read failed, keep writes blocked');
    }
    let corrupt: boolean = false;
    if (!failed && raw.length > 0) {
      try {
        const parsed: Object = JSON.parse(raw) as Object;
        if (Array.isArray(parsed)) {
          const arr: Object[] = parsed as Object[];
          for (let i: number = 0; i < arr.length; i++) {
            const item: PersonalEvent | undefined = parseStoredEvent(arr[i]);
            if (item !== undefined) {
              items.push(item);
            } else {
              // 保留原始非法/旧格式条目：持久化时原样写回（忽略但不删除）
              keepRaw.push(arr[i]);
            }
          }
        } else {
          // 顶层 JSON 不是数组：内容损坏
          corrupt = true;
          Log.w(LOG_TAG, 'stored events json is not an array, treat as corrupt');
        }
      } catch (e) {
        // JSON 解析抛错：内容损坏
        corrupt = true;
        Log.w(LOG_TAG, 'stored events json parse failed, treat as corrupt');
      }
    }
    if (corrupt) {
      // 内容损坏：显式清空已收集条目（「损坏即清空」不依赖异常发生时机，
      // 即使解析中途已收集部分条目也不带入损坏前的残留），
      // best-effort 备份原始串后以空列表恢复，放行后续写操作
      // （对齐 spec Edge Cases「内容损坏时页面以空列表启动，其余功能正常」）
      items.length = 0;
      keepRaw.length = 0;
      await backupCorruptRaw(raw);
    }
    loadFailed = failed;
    cache = items;
    // 仅读取未失败时替换保留集（I/O 失败时保留集不参与写，写已被 ensureWritable 中止；
    // 内容损坏路径 keepRaw 为空数组，保留集随之清空，后续写不再携带损坏前的残留）
    if (!failed) {
      preservedRawEntries = keepRaw;
    }
    loaded = true;
  }

  /**
   * 写前检查：loadFailed 时再加载一次（load 在 loadFailed 时不吃幂等缓存、自行重跑
   * doLoad），合计最多重试两次；仍失败才返回 false，调用方中止写操作
   * （空缓存不得覆盖磁盘旧数据）。
   * 不先清 loadFailed：避免并发写在中途看到「未失败」的假恢复窗口、
   * 带着失败加载的空 cache 落盘。
   */
  private static async ensureWritable(): Promise<boolean> {
    await PersonalEventStore.load();
    if (loadFailed) {
      await PersonalEventStore.load();
    }
    if (loadFailed) {
      Log.w(LOG_TAG, 'write aborted: storage load still failing');
      return false;
    }
    return true;
  }

  /** 已加载列表的升序副本（未 load 时返回空；需要数据先 await load/listAsync） */
  static list(): PersonalEvent[] {
    return sortedCopy();
  }

  /** 加载（幂等）后返回升序列表副本（页面与 AI 上下文共用入口） */
  static async listAsync(): Promise<PersonalEvent[]> {
    await PersonalEventStore.load();
    return sortedCopy();
  }

  /**
   * 新增个人日程：生成 pe- 前缀 id 与 createdAt，校验通过 → 串行队列 → 持久化 → 广播。
   * 校验：标题非空、日期真实、时间合法且结束晚于开始（不满足返回 undefined，不落盘）。
   * 持久化失败返回 undefined（调用方给可读失败提示，缓存不更新）。
   */
  static async append(input: PersonalEventInput): Promise<PersonalEvent | undefined> {
    if (!(await PersonalEventStore.ensureWritable())) {
      return undefined;
    }
    const normalized: PersonalEventInput | undefined = normalizeInput(input);
    if (normalized === undefined) {
      return undefined;
    }
    // 串行写队列：cache 快照必须在队列内、await 持久化之前执行（并发调用不丢更新）
    return enqueueWrite<PersonalEvent | undefined>(async (): Promise<PersonalEvent | undefined> => {
      const item: PersonalEvent = new PersonalEvent();
      item.id = 'pe-' + Date.now() + '-' + Math.random().toString(36).substring(2, 8);
      item.date = normalized.date;
      item.title = normalized.title;
      item.startTime = normalized.startTime;
      item.endTime = normalized.endTime;
      item.location = normalized.location;
      item.note = normalized.note;
      item.createdAt = new Date().toISOString();
      const next: PersonalEvent[] = cache.slice();
      next.push(item);
      try {
        await persistEvents(next);
      } catch (e) {
        Log.w(LOG_TAG, 'append persist failed len=%{public}d', next.length);
        return undefined;
      }
      cache = next;
      broadcastChange();
      return item;
    });
  }

  /**
   * 按 id 编辑：保持 id 与 createdAt 不变，替换其余字段；持久化成功后广播。
   * 校验规则与 append 一致；id 不存在、校验失败或持久化失败返回 false（缓存不更新）。
   */
  static async update(id: string, input: PersonalEventInput): Promise<boolean> {
    if (!(await PersonalEventStore.ensureWritable())) {
      return false;
    }
    const trimmedId: string = id.trim();
    if (trimmedId.length === 0) {
      return false;
    }
    const normalized: PersonalEventInput | undefined = normalizeInput(input);
    if (normalized === undefined) {
      return false;
    }
    return enqueueWrite<boolean>(async (): Promise<boolean> => {
      let exists: boolean = false;
      const next: PersonalEvent[] = [];
      for (let i: number = 0; i < cache.length; i++) {
        if (cache[i].id === trimmedId) {
          exists = true;
          const updated: PersonalEvent = new PersonalEvent();
          updated.id = cache[i].id;
          updated.date = normalized.date;
          updated.title = normalized.title;
          updated.startTime = normalized.startTime;
          updated.endTime = normalized.endTime;
          updated.location = normalized.location;
          updated.note = normalized.note;
          updated.createdAt = cache[i].createdAt;
          next.push(updated);
        } else {
          next.push(cache[i]);
        }
      }
      if (!exists) {
        return false;
      }
      try {
        await persistEvents(next);
      } catch (e) {
        Log.w(LOG_TAG, 'update persist failed len=%{public}d', next.length);
        return false;
      }
      cache = next;
      broadcastChange();
      return true;
    });
  }

  /**
   * 按 id 删除：不存在或持久化失败返回 false；持久化成功后广播并返回 true。
   * 写走串行队列，与 append/update 互斥，避免并发丢更新。
   */
  static async remove(id: string): Promise<boolean> {
    if (!(await PersonalEventStore.ensureWritable())) {
      return false;
    }
    const trimmed: string = id.trim();
    if (trimmed.length === 0) {
      return false;
    }
    return enqueueWrite<boolean>(async (): Promise<boolean> => {
      let removed: boolean = false;
      const next: PersonalEvent[] = [];
      for (let i: number = 0; i < cache.length; i++) {
        if (cache[i].id === trimmed) {
          removed = true;
        } else {
          next.push(cache[i]);
        }
      }
      if (!removed) {
        return false;
      }
      try {
        await persistEvents(next);
      } catch (e) {
        Log.w(LOG_TAG, 'remove persist failed len=%{public}d', next.length);
        return false;
      }
      cache = next;
      broadcastChange();
      return true;
    });
  }

  /** 已加载缓存中定位：id 精确 → 标题全等 → 标题包含（对齐 RN findPersonalEvent） */
  static find(key: string): PersonalEvent | undefined {
    const trimmed: string = key.trim();
    if (trimmed.length === 0) {
      return undefined;
    }
    for (let i: number = 0; i < cache.length; i++) {
      if (cache[i].id === trimmed) {
        return cache[i];
      }
    }
    for (let i: number = 0; i < cache.length; i++) {
      if (cache[i].title === trimmed) {
        return cache[i];
      }
    }
    for (let i: number = 0; i < cache.length; i++) {
      if (cache[i].title.includes(trimmed)) {
        return cache[i];
      }
    }
    return undefined;
  }

  /** 加载（幂等）后定位（AI 工具首次调用时缓存未必已加载，用本入口） */
  static async findAsync(key: string): Promise<PersonalEvent | undefined> {
    await PersonalEventStore.load();
    return PersonalEventStore.find(key);
  }

  /** 单日精确匹配，按开始时间升序（选中日列表用） */
  static async listForDate(date: string): Promise<PersonalEvent[]> {
    await PersonalEventStore.load();
    const target: string = date.trim();
    const out: PersonalEvent[] = [];
    for (let i: number = 0; i < cache.length; i++) {
      if (cache[i].date === target) {
        out.push(cache[i]);
      }
    }
    out.sort((a: PersonalEvent, b: PersonalEvent): number =>
      a.startTime.localeCompare(b.startTime));
    return out;
  }

  /** 闭区间日期过滤（空串表示不设边界）；按日期 + 开始时间升序 */
  static async listInRange(startDate: string, endDate: string): Promise<PersonalEvent[]> {
    await PersonalEventStore.load();
    const start: string = startDate.trim();
    const end: string = endDate.trim();
    const out: PersonalEvent[] = [];
    for (let i: number = 0; i < cache.length; i++) {
      const d: string = cache[i].date;
      if (start.length > 0 && d < start) {
        continue;
      }
      if (end.length > 0 && d > end) {
        continue;
      }
      out.push(cache[i]);
    }
    out.sort((a: PersonalEvent, b: PersonalEvent): number => {
      const byDate: number = a.date.localeCompare(b.date);
      return byDate !== 0 ? byDate : a.startTime.localeCompare(b.startTime);
    });
    return out;
  }

  /** 订阅数据变更；返回订阅 id，页面在 aboutToDisappear 调 unsubscribe 取消 */
  static subscribe(listener: () => void): number {
    listenerSeq++;
    const entry: EventListenerEntry = new EventListenerEntry();
    entry.id = listenerSeq;
    entry.callback = listener;
    listenerEntries.push(entry);
    return entry.id;
  }

  /** 取消订阅（id 不存在时静默忽略） */
  static unsubscribe(id: number): void {
    for (let i: number = 0; i < listenerEntries.length; i++) {
      if (listenerEntries[i].id === id) {
        listenerEntries.splice(i, 1);
        return;
      }
    }
  }
}
