import { ScheduleEvent } from './LearningTypes';

/**
 * 个人日程条目（用户自建单日事件；schedule-personal-events 特性统一模型）。
 * 与教务课程并列：日期 + 起止时刻可表达任意时段；旧「周几 + 节次」内存模型已删除。
 * 持久化形状：PersonalEvent[] 的 JSON 数组（StorageKeys.PERSONAL_EVENTS）。
 */
export class PersonalEvent {
  /** 唯一标识；新建时 pe-<时间戳>-<随机串> */
  id: string = '';
  /** YYYY-MM-DD（真实日期） */
  date: string = '';
  title: string = '';
  /** HH:mm（24 小时制） */
  startTime: string = '';
  /** HH:mm，严格晚于 startTime */
  endTime: string = '';
  location: string = '';
  note: string = '';
  /** ISO 8601；旧数据缺失保持空串 */
  createdAt: string = '';
}

export class SemesterCalendar {
  semesterId: string = '';
  semesterName: string = '';
  startDate: string = '';
  endDate: string = '';
  weeks: number = 0;
  currentWeekIndex: number = 0;
}

export class CampusSchedule {
  scheduleId: string = '';
  semesterId: string = '';
  events: ScheduleEvent[] = [];
}
