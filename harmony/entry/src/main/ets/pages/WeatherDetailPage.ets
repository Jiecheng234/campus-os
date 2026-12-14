/**
 * WeatherDetailPage — 海淀天气详情（当前 / 逐小时 / 逐日 / 出行指标）
 *
 * 对齐原项目 src/features/home/WeatherDetailScreen.tsx：
 *   - 真实模式：WeatherService.fetchWeatherDetail（Open-Meteo，30 分钟缓存；手动刷新强制）；
 *   - 演示模式：buildDemoWeatherDetail() 内置示例，零网络请求；
 *   - 已有数据时刷新失败不清空内容（仅日志）；首次失败显示可重试错误态；
 *   - 文案全部走 i18n（weather.*），服务层仅返回条件/建议键。
 */
import { Theme, SafeTop, Space, Radius, FontSize } from './Theme';
import { DetailHeader, StateBlock, StateTone } from '../components/Ui';
import { AuthManager } from '../state/AuthManager';
import { StateManager } from '../state/StateManager';
import { I18n } from '../utils/I18n';
import { Log } from '../utils/Logger';
import {
  WeatherDetailData,
  WeatherHourPoint,
  WeatherDayPoint,
  fetchWeatherDetail,
  weatherConditionKey,
  upcomingHourly,
  buildDemoWeatherDetail,
} from '../services/campus/WeatherService';

const TAG: string = 'WeatherDetail';

/** 出行指标卡（@Component + @Prop：刷新后指标数值随之更新） */
@Component
struct WeatherMetricCard {
  @Prop metricLabel: string = '';
  @Prop metricValue: string = '';
  @Prop metricDetail: string = '';

  build() {
    Column({ space: 4 }) {
      Text(this.metricLabel)
        .fontSize(FontSize.micro)
        .fontColor(Theme.textMuted)
      Text(this.metricValue)
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.text)
        .maxLines(1)
      if (this.metricDetail.length > 0) {
        Text(this.metricDetail)
          .fontSize(FontSize.micro)
          .fontColor(Theme.textSecondary)
          .maxLines(1)
      }
    }
    .layoutWeight(1)
    .constraintSize({ minHeight: 96 })
    .alignItems(HorizontalAlign.Start)
    .justifyContent(FlexAlign.Center)
    .padding(Space.md)
    .borderRadius(Radius.md)
    .backgroundColor(Theme.surface)
    .border({ width: 1, color: Theme.borderSubtle })
  }
}

@Component
export struct WeatherDetailPage {
  onBack: () => void = () => {};
  /** 语言订阅：语言切换即时重渲染 */
  @StorageLink('locale') locale: string = 'zh';

  @State detail: WeatherDetailData = new WeatherDetailData();
  @State hourly: WeatherHourPoint[] = [];
  @State daily: WeatherDayPoint[] = [];
  /** 当前天气卡展示的建议（最多 2 条键） */
  @State adviceTop: string[] = [];
  @State hasData: boolean = false;
  @State loading: boolean = false;
  @State errorText: string = '';
  @State isReal: boolean = false;
  /** 演示模式切换信号：设置页开关切换后即时刷新模式（Tab 常驻页不重建） */
  @StorageLink('demoModeTick') @Watch('onDemoModeChange') demoModeTick: number = 0;
  private requestSeq: number = 0;
  /** 数据版本：自增后拼入 ForEach 键，确保刷新后列表项（时间为同一天/小时）重新渲染 */
  private dataVersion: number = 0;

  private tr(key: string): string {
    return I18n.t(key, this.locale);
  }

  private trp(key: string, args: Record<string, string>): string {
    return I18n.tp(key, args, this.locale);
  }

  aboutToAppear(): void {
    this.isReal = AuthManager.isLoggedIn() && !StateManager.isDemoMode();
    if (this.isReal) {
      this.load(false);
    } else {
      this.applyDetail(buildDemoWeatherDetail());
    }
  }

  /** 演示模式开关变化：即时切换真实/演示数据（演示零请求；丢弃在途旧响应） */
  private onDemoModeChange(): void {
    const real: boolean = AuthManager.isLoggedIn() && !StateManager.isDemoMode();
    if (this.isReal === real) {
      return;
    }
    this.isReal = real;
    this.requestSeq++;
    this.loading = false;
    this.errorText = '';
    if (real) {
      // 退出演示：丢弃演示快照后重新拉取真实天气（失败显示可重试错误态）
      this.hasData = false;
      this.dataVersion++;
      this.load(true);
    } else {
      // 进入演示：立即切内置示例并零网络请求
      this.applyDetail(buildDemoWeatherDetail());
    }
  }

  private async load(force: boolean): Promise<void> {
    if (this.loading) {
      return;
    }
    this.loading = true;
    if (!this.hasData) {
      this.errorText = '';
    }
    const seq: number = ++this.requestSeq;
    try {
      const data: WeatherDetailData = await fetchWeatherDetail(force);
      if (seq !== this.requestSeq) {
        return;
      }
      this.applyDetail(data);
      this.errorText = '';
    } catch (e) {
      if (seq !== this.requestSeq) {
        return;
      }
      Log.i(TAG, 'WEATHER_DETAIL ex=%{public}s', e instanceof Error ? e.message : String(e));
      // 已有数据时刷新失败保留旧内容（对齐原项目：不覆盖、不提示）
      if (!this.hasData) {
        this.errorText = this.tr('weather.loadFailedMessage');
      }
    } finally {
      if (seq === this.requestSeq) {
        this.loading = false;
      }
    }
  }

  private onRefresh(): void {
    if (this.loading) {
      return;
    }
    if (this.isReal) {
      this.load(true);
    } else {
      this.applyDetail(buildDemoWeatherDetail());
    }
  }

  private applyDetail(data: WeatherDetailData): void {
    this.dataVersion++;
    this.detail = data;
    this.hourly = upcomingHourly(data.hourly);
    this.daily = data.daily;
    this.adviceTop = data.adviceKeys.slice(0, 2);
    this.hasData = true;
  }

  // ── 展示辅助（数值缺失统一 '--'，不出现 NaN）──

  private roundText(value: number, suffix: string): string {
    if (Number.isNaN(value)) {
      return '--';
    }
    return String(Math.round(value)) + suffix;
  }

  private updatedAtLabel(): string {
    const ms: number = Date.parse(this.detail.updatedAt);
    if (this.detail.updatedAt.length === 0 || Number.isNaN(ms)) {
      return this.tr('weather.updatedJustNow');
    }
    const d: Date = new Date(ms);
    const hh: string = d.getHours() < 10 ? '0' + String(d.getHours()) : String(d.getHours());
    const mm: string = d.getMinutes() < 10 ? '0' + String(d.getMinutes()) : String(d.getMinutes());
    return this.trp('weather.updatedAt', { 'time': hh + ':' + mm });
  }

  private hourLabel(index: number, time: string): string {
    if (index === 0) {
      return this.tr('weather.now');
    }
    const ms: number = Date.parse(time);
    if (Number.isNaN(ms)) {
      return '--';
    }
    const h: number = new Date(ms).getHours();
    return (h < 10 ? '0' + String(h) : String(h)) + ':00';
  }

  private dayLabel(index: number, date: string): string {
    if (index === 0) {
      return this.tr('common.today');
    }
    if (index === 1) {
      return this.tr('common.tomorrow');
    }
    const parts: string[] = date.split('-');
    if (parts.length === 3) {
      const y: number = Number(parts[0]);
      const m: number = Number(parts[1]);
      const d: number = Number(parts[2]);
      if (!Number.isNaN(y) && !Number.isNaN(m) && !Number.isNaN(d)) {
        const weekday: number = new Date(y, m - 1, d).getDay();
        return this.tr('weather.weekday' + String(weekday));
      }
    }
    return date;
  }

  private rainSummary(): string {
    const probability: number = this.detail.shortTermPrecipProbability;
    if (Number.isNaN(probability)) {
      return this.tr('weather.rainPending');
    }
    if (probability <= 5) {
      return this.tr('weather.rainNone');
    }
    return this.trp('weather.rainShortTerm', { 'n': String(Math.round(probability)) });
  }

  private dailyRainLabel(probability: number): string {
    if (Number.isNaN(probability)) {
      return '--';
    }
    return this.trp('weather.rainMax', { 'n': String(Math.round(probability)) });
  }

  private uvDetail(): string {
    const uv: number = Number.isNaN(this.detail.uvIndex) ? 0 : this.detail.uvIndex;
    return uv >= 6 ? this.tr('weather.uvStrong') : this.tr('weather.uvModerate');
  }

  private footerText(): string {
    const probability: number = this.detail.dailyPrecipProbabilityMax;
    if (Number.isNaN(probability)) {
      // 词典模板自带 %，缺失时不展示 "--%"
      return this.tr('weather.footerNoData');
    }
    return this.trp('weather.footer', { 'n': String(Math.round(probability)) });
  }

  // ── 构建块 ──

  @Builder
  RightAction() {
    if (this.loading) {
      LoadingProgress()
        .width(20)
        .height(20)
        .color(Theme.primary)
    } else {
      Text(this.tr('common.refresh'))
        .fontSize(14)
        .fontColor(Theme.primary)
        .padding({ left: 12, right: 4, top: 8, bottom: 8 })
        .onClick(() => { this.onRefresh(); })
    }
  }

  @Builder
  CurrentCard() {
    Column({ space: Space.md }) {
      Row() {
        Column({ space: 2 }) {
          Text(this.tr('weather.location'))
            .fontSize(FontSize.h2)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.text)
          Text(this.updatedAtLabel())
            .fontSize(FontSize.micro)
            .fontColor(Theme.textMuted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text(this.tr(this.detail.conditionKey))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.primary)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .borderRadius(Radius.pill)
          .backgroundColor(Theme.primaryMuted)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Row() {
        Text(this.roundText(this.detail.temperature, '°'))
          .fontSize(58)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.text)
        Column({ space: 4 }) {
          Text(`${this.roundText(this.detail.tempMin, '°')} / ${this.roundText(this.detail.tempMax, '°')}`)
            .fontSize(FontSize.label)
            .fontColor(Theme.textMuted)
          Text(this.rainSummary())
            .fontSize(FontSize.body)
            .fontColor(Theme.textSecondary)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: Space.md })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.adviceTop.length > 0) {
        Column({ space: 4 }) {
          ForEach(this.adviceTop, (key: string) => {
            Text(this.tr(key))
              .fontSize(FontSize.micro)
              .fontColor(Theme.textSecondary)
          }, (key: string) => this.locale + '|' + key)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .padding(Space.md)
    .borderRadius(Radius.lg)
    .backgroundColor(Theme.surface)
    .border({ width: 1, color: Theme.borderSubtle })
  }

  @Builder
  HourlyTile(item: WeatherHourPoint, index: number) {
    Column({ space: Space.sm }) {
      Text(this.hourLabel(index, item.time))
        .fontSize(FontSize.micro)
        .fontColor(Theme.textMuted)
      Text(this.roundText(item.temperature, '°'))
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.text)
      Text(this.tr(weatherConditionKey(item.weatherCode)))
        .fontSize(FontSize.micro)
        .fontColor(Theme.textSecondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.roundText(item.precipProbability, '%'))
        .fontSize(FontSize.micro)
        .fontColor(Theme.primary)
    }
    .width(82)
    .height(132)
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(HorizontalAlign.Center)
    .padding(Space.sm)
    .borderRadius(Radius.md)
    .backgroundColor(Theme.surface)
    .border({ width: 1, color: Theme.borderSubtle })
  }

  @Builder
  HourlySection() {
    Column({ space: Space.sm }) {
      Text(this.tr('weather.hourly'))
        .fontSize(FontSize.caption)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.textSecondary)
        .width('100%')
      Scroll() {
        Row({ space: Space.sm }) {
          ForEach(this.hourly, (item: WeatherHourPoint, index: number) => {
            this.HourlyTile(item, index)
          }, (item: WeatherHourPoint, index: number) =>
            this.locale + '|' + this.dataVersion.toString() + '|' + item.time + '|' + index.toString())
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  DailyRow(item: WeatherDayPoint, index: number) {
    Row({ space: Space.sm }) {
      Text(this.dayLabel(index, item.date))
        .fontSize(FontSize.label)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.text)
        .width(48)
      Text(this.tr(weatherConditionKey(item.weatherCode)))
        .fontSize(FontSize.body)
        .fontColor(Theme.textSecondary)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(`${this.roundText(item.tempMin, '°')} / ${this.roundText(item.tempMax, '°')}`)
        .fontSize(FontSize.caption)
        .fontColor(Theme.textSecondary)
        .width(72)
        .textAlign(TextAlign.End)
      Text(this.dailyRainLabel(item.precipProbabilityMax))
        .fontSize(FontSize.caption)
        .fontColor(Theme.primary)
        .width(68)
        .textAlign(TextAlign.End)
        .maxLines(1)
    }
    .width('100%')
    .constraintSize({ minHeight: 52 })
    .padding({ left: Space.md, right: Space.md, top: Space.sm, bottom: Space.sm })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  DailySection() {
    Column({ space: Space.sm }) {
      Text(this.tr('weather.nextDays'))
        .fontSize(FontSize.caption)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.textSecondary)
        .width('100%')
      Text(this.tr('weather.dailyHint'))
        .fontSize(FontSize.micro)
        .fontColor(Theme.textMuted)
        .width('100%')
      Column() {
        ForEach(this.daily, (item: WeatherDayPoint, index: number) => {
          Column() {
            this.DailyRow(item, index)
            if (index < this.daily.length - 1) {
              Divider().color(Theme.divider)
            }
          }
        }, (item: WeatherDayPoint, index: number) =>
          this.locale + '|' + this.dataVersion.toString() + '|' + item.date + '|' + index.toString())
      }
      .width('100%')
      .borderRadius(Radius.lg)
      .backgroundColor(Theme.surface)
      .border({ width: 1, color: Theme.borderSubtle })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  MetricsSection() {
    Column({ space: Space.sm }) {
      Text(this.tr('weather.metrics'))
        .fontSize(FontSize.caption)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.textSecondary)
        .width('100%')
      Row({ space: Space.sm }) {
        WeatherMetricCard({
          metricLabel: this.tr('weather.uv'),
          metricValue: this.roundText(this.detail.uvIndex, ''),
          metricDetail: this.uvDetail(),
        })
        WeatherMetricCard({
          metricLabel: this.tr('weather.humidity'),
          metricValue: this.roundText(this.detail.humidity, '%'),
          metricDetail: '',
        })
      }
      .width('100%')
      Row({ space: Space.sm }) {
        WeatherMetricCard({
          metricLabel: this.tr('weather.feelsLike'),
          metricValue: this.roundText(this.detail.apparent, '°'),
          metricDetail: '',
        })
        WeatherMetricCard({
          metricLabel: this.tr('weather.wind'),
          metricValue: this.roundText(this.detail.windSpeed, ''),
          metricDetail: 'km/h',
        })
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      SafeTop()

      DetailHeader({
        title: this.tr('weather.detail.title'),
        onBack: () => { this.onBack(); },
        right: (): void => { this.RightAction(); },
      })

      Divider().color(Theme.divider)

      if (!this.hasData && this.loading) {
        Column({ space: Space.sm }) {
          LoadingProgress()
            .width(32)
            .height(32)
            .color(Theme.primary)
          Text(this.tr('weather.loading'))
            .fontSize(FontSize.caption)
            .fontColor(Theme.textMuted)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (!this.hasData) {
        Column() {
          StateBlock({
            tone: StateTone.Error,
            title: this.tr('weather.unavailable'),
            message: this.errorText.length > 0 ? this.errorText : this.tr('weather.loadFailedMessage'),
            actionText: this.tr('common.retry'),
            onAction: () => { this.load(true); }
          })
        }
        .width('100%')
        .padding(Space.lg)
        .layoutWeight(1)
      } else {
        Scroll() {
          Column({ space: Space.md }) {
            if (!this.isReal) {
              Text(this.tr('weather.demoHint'))
                .fontSize(FontSize.micro)
                .fontColor(Theme.textMuted)
                .width('100%')
                .textAlign(TextAlign.Center)
            }
            this.CurrentCard()
            this.HourlySection()
            this.DailySection()
            this.MetricsSection()
            Text(this.footerText())
              .fontSize(FontSize.micro)
              .fontColor(Theme.textMuted)
              .width('100%')
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: Space.lg, right: Space.lg, top: Space.md, bottom: Space.xxl })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.background)
  }
}
