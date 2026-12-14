/**
 * ScheduleManager — 课表领域门面（schedule-personal-events 特性改造）
 *
 * 【个人日程】数据源唯一：PersonalEventStore（懒加载 + 串行写 + 订阅 + tick 广播）。
 * 页面与 AI 工具一律经本门面读写，禁止绕过 store 直接访问 PreferencesStorage。
 *
 * 【教务课表】setCampusSchedules / setSemesterCalendar / getCurrentWeek
 * 仍走 StateManager 静态持有（本特性不改变教务数据获取链路）。
 */
import { PersonalEvent, CampusSchedule, SemesterCalendar } from '../domain/ScheduleTypes';
import { StateManager } from './StateManager';
import { PersonalEventStore, PersonalEventInput } from './PersonalEventStore';

export class ScheduleManager {
  // ── 个人日程（PersonalEventStore 门面转发，不持有第二份缓存）──

  /** 懒加载个人日程（幂等；并发共享同一 load task）；页面 aboutToAppear / 激活时调用 */
  static async loadPersonalEvents(): Promise<void> {
    await PersonalEventStore.load();
  }

  /** 已加载缓存的升序副本（未加载时为空列表；需要数据先 await load/listAsync） */
  static listPersonalEvents(): PersonalEvent[] {
    return PersonalEventStore.list();
  }

  /** 加载（幂等）后返回升序列表副本 */
  static async listPersonalEventsAsync(): Promise<PersonalEvent[]> {
    return PersonalEventStore.listAsync();
  }

  /** 新增（校验 → 串行队列 → 持久化 → 广播 tick）；校验/持久化失败返回 undefined */
  static async addPersonalEvent(input: PersonalEventInput): Promise<PersonalEvent | undefined> {
    return PersonalEventStore.append(input);
  }

  /** 按 id 编辑（保持 id/createdAt）；不存在/校验/持久化失败返回 false */
  static async updatePersonalEvent(id: string, input: PersonalEventInput): Promise<boolean> {
    return PersonalEventStore.update(id, input);
  }

  /** 按 id 删除；不存在或持久化失败返回 false */
  static async removePersonalEvent(id: string): Promise<boolean> {
    return PersonalEventStore.remove(id);
  }

  /** 单日精确匹配（按开始时间升序） */
  static async listPersonalEventsForDate(date: string): Promise<PersonalEvent[]> {
    return PersonalEventStore.listForDate(date);
  }

  /** 闭区间日期过滤（空串不设边界；按日期 + 开始时间升序） */
  static async listPersonalEventsInRange(startDate: string, endDate: string): Promise<PersonalEvent[]> {
    return PersonalEventStore.listInRange(startDate, endDate);
  }

  /** 缓存中定位：id → 标题全等 → 标题包含 */
  static async findPersonalEvent(key: string): Promise<PersonalEvent | undefined> {
    return PersonalEventStore.findAsync(key);
  }

  /** 订阅个人日程变更；返回订阅 id（页面 aboutToDisappear 调 unsubscribe） */
  static subscribePersonalEvents(listener: () => void): number {
    return PersonalEventStore.subscribe(listener);
  }

  /** 取消订阅（id 不存在时静默忽略） */
  static unsubscribePersonalEvents(id: number): void {
    PersonalEventStore.unsubscribe(id);
  }

  // ── 教务课表（保持既有行为，本特性不改教务链路）──

  static setCampusSchedules(schedules: CampusSchedule[]): void {
    StateManager.campusSchedules = schedules;
  }

  static setSemesterCalendar(calendar: SemesterCalendar): void {
    StateManager.semesterCalendar = calendar;
  }

  static getCurrentWeek(): number {
    return StateManager.semesterCalendar.currentWeekIndex;
  }
}
