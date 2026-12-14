/**
 * ScheduleDayList — 选中日合并列表（课程 + 个人日程，纯展示组件）
 *
 * 【职责边界】只负责渲染 SchedulePage 传入的选中日条目序列：
 * 时间列 + 色条 + 标题（课程/「备忘」徽标）+ 地点与备注（均非空时分行展示，空值不渲染）；条目点击回调给页面。
 * 不发起请求、不读写存储；文案全部经 I18n（@StorageLink('locale') 即时刷新）。
 *
 * 【配色】课程用 Theme.primary 色条；个人日程用 Theme.warning 色条与徽标，
 * 与 ScheduleGrid 的块级警示色渲染同源。
 */
import { Theme } from '../pages/Theme';
import { ScheduleBlock } from './ScheduleGrid';
import { PersonalEvent } from '../domain/ScheduleTypes';
import { I18n } from '../utils/I18n';

/**
 * 选中日列表条目（页面组装后传入）。
 * kind：'course'（教务课程）/ 'personal'（个人日程）；
 * block / event 用于点击回传详情（课程块 / 个人日程原对象，另一侧为 undefined）。
 */
export class ScheduleDayItem {
  kind: string = 'course';
  /** 个人日程 id（课程为空串） */
  refId: string = '';
  /** 条目日期（YYYY-MM-DD；ForEach key 组成部分，切日/切周后避免复用旧节点） */
  date: string = '';
  title: string = '';
  location: string = '';
  note: string = '';
  startTime: string = '';
  endTime: string = '';
  block: ScheduleBlock | undefined = undefined;
  event: PersonalEvent | undefined = undefined;
}

@Component
export struct ScheduleDayList {
  /** 选中日条目（页面已完成课程 + 个人日程的合并与排序） */
  @Prop items: ScheduleDayItem[] = [];
  /** 选中日期（YYYY-MM-DD；页面用于标题与数据组装，本组件留作渲染契约） */
  @Prop selectedDate: string = '';
  /** 语言（AppStorage 订阅，切换即时刷新文案） */
  @StorageLink('locale') locale: string = 'zh';
  /** 条目点击回调（页面接管打开课程/个人日程详情） */
  onItemSelect: (item: ScheduleDayItem) => void = () => {};

  private t(key: string): string {
    return I18n.t(key, this.locale);
  }

  /** 条目徽标文案：个人日程 →「备忘」；课程 →「课程」 */
  private badgeText(item: ScheduleDayItem): string {
    return item.kind === 'personal' ? this.t('schedule.personal.badge') : this.t('schedule.personal.kindCourse');
  }

  @Builder
  private ItemBuilder(item: ScheduleDayItem) {
    Row({ space: 10 }) {
      // 时间列（起 / 止两行）
      Column({ space: 2 }) {
        Text(item.startTime)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(item.kind === 'personal' ? Theme.warning : Theme.text)
          .maxLines(1)
        Text(item.endTime)
          .fontSize(10)
          .fontColor(Theme.textMuted)
          .maxLines(1)
      }
      .width(40)
      .alignItems(HorizontalAlign.Center)

      // 类别色条（课程紫 / 备忘警示黄）
      Column()
        .width(3)
        .height(32)
        .borderRadius(2)
        .backgroundColor(item.kind === 'personal' ? Theme.warning : Theme.primary)

      // 标题（含徽标）+ 地点 / 备注（两者都非空时分别渲染两行；空值不渲染）
      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text(item.title)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.badgeText(item))
            .fontSize(9)
            .fontColor(item.kind === 'personal' ? Theme.warning : Theme.textMuted)
            .backgroundColor(item.kind === 'personal' ? Theme.warningMuted : Theme.surfaceAlt)
            .borderRadius(4)
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .maxLines(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        if (item.location.trim().length > 0) {
          Text(item.location)
            .fontSize(12)
            .fontColor(Theme.textMuted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (item.note.trim().length > 0) {
          Text(item.note)
            .fontSize(12)
            .fontColor(Theme.textMuted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 8, bottom: 8, left: 6, right: 6 })
    .borderRadius(10)
    .backgroundColor(Theme.surface)
    .border({ width: 1, color: Theme.borderSubtle })
    .margin({ bottom: 8 })
    .onClick(() => {
      this.onItemSelect(item);
    })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column() {
      if (this.items.length === 0) {
        Column() {
          Text(this.t('schedule.personal.emptyDay'))
            .fontSize(13)
            .fontColor(Theme.textMuted)
        }
        .width('100%')
        .padding({ top: 24, bottom: 24 })
        .alignItems(HorizontalAlign.Center)
      } else {
        ForEach(this.items, (item: ScheduleDayItem, idx: number) => {
          this.ItemBuilder(item)
        }, (item: ScheduleDayItem, idx: number) =>
        // key 覆盖全部会展示且可编辑的字段 + 条目日期：切日/切周后不复用旧节点，详情日期正确
        'dayitem-' + String(idx) + '-' + item.kind + '-' + item.refId + '-' + item.title + '-' + item.startTime
          + '-' + item.endTime + '-' + item.location + '-' + item.note + '-' + item.date)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
