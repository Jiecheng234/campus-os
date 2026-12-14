/**
 * CampusOS 共享 UI 组件库 — 对齐 docs/CAMPUS_OS_DESIGN_SYSTEM_V1.md
 * 与原项目 src/features/common/components/Ui.tsx 视觉一致。
 */
import { Theme, Space, Radius, FontSize } from '../pages/Theme';

@Builder
function emptyContent() {}

// ────────────────────────────────
// ScreenHeader：Tab 根页头部（eyebrow + 标题 + 副标题 + 右侧插槽）
// ────────────────────────────────
@Component
export struct ScreenHeader {
  /** @Prop：父组件状态（如 i18n locale）更新时需跟随刷新 */
  @Prop eyebrow: string = '';
  @Prop title: string = '';
  /** @Prop：父组件 @State 更新时副标题需跟随刷新（天气/周范围等动态副标题） */
  @Prop subtitle: string = '';
  /** 可选副标题点击回调（如首页天气副标题进入天气详情）；默认空操作不影响既有页面 */
  onSubtitleClick: () => void = () => {};
  @BuilderParam right: () => void = emptyContent;

  build() {
    Row() {
      Column({ space: 3 }) {
        if (this.eyebrow.length > 0) {
          Text(this.eyebrow.toUpperCase())
            .fontSize(FontSize.micro)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.textMuted)
            .letterSpacing(1.4)
        }
        Text(this.title)
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.text)
          .letterSpacing(-0.3)
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(FontSize.caption)
            .fontColor(Theme.textMuted)
            .margin({ top: 2 })
            .onClick(() => { this.onSubtitleClick(); })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      this.right()
    }
    .width('100%')
    .alignItems(VerticalAlign.Bottom)
  }
}

// ────────────────────────────────
// SectionHeader：数据组标题（12px 大写小标题 + 可选右侧操作）
// ────────────────────────────────
@Component
export struct SectionHeader {
  /** @Prop：父组件状态（如 i18n locale）更新时需跟随刷新 */
  @Prop title: string = '';
  @Prop actionText: string = '';
  onAction: () => void = () => {};

  build() {
    Row() {
      Text(this.title.toUpperCase())
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.textSecondary)
        .letterSpacing(0.2)
      Blank()
      if (this.actionText.length > 0) {
        Text(this.actionText)
          .fontSize(FontSize.label)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.primary)
          .onClick(() => { this.onAction(); })
      }
    }
    .width('100%')
    .margin({ top: Space.lg, bottom: Space.sm })
  }
}

// ────────────────────────────────
// Badge：pill 状态标签
// ────────────────────────────────
export enum BadgeTone {
  Default = 'default',
  Success = 'success',
  Warning = 'warning',
  Error = 'error',
}

@Component
export struct StatusBadge {
  /** @Prop：父组件状态（如 i18n locale、状态文案）更新时需跟随刷新 */
  @Prop text: string = '';
  @Prop tone: BadgeTone = BadgeTone.Default;

  private bgColor(): string {
    if (this.tone === BadgeTone.Success) { return Theme.successMuted; }
    if (this.tone === BadgeTone.Warning) { return Theme.warningMuted; }
    if (this.tone === BadgeTone.Error) { return Theme.errorMuted; }
    return Theme.primaryMuted;
  }

  private fgColor(): string {
    if (this.tone === BadgeTone.Success) { return Theme.success; }
    if (this.tone === BadgeTone.Warning) { return Theme.warning; }
    if (this.tone === BadgeTone.Error) { return Theme.error; }
    return Theme.primary;
  }

  build() {
    Text(this.text)
      .fontSize(FontSize.micro)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.fgColor())
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .borderRadius(Radius.pill)
      .backgroundColor(this.bgColor())
  }
}

// ────────────────────────────────
// ListCard：可导航记录卡（可选左侧 2px accent 条）
// ────────────────────────────────
export enum CardAccent {
  None = 'none',
  Primary = 'primary',
  Success = 'success',
  Warning = 'warning',
  Error = 'error',
}

@Component
export struct ListCard {
  accent: CardAccent = CardAccent.None;
  onCardClick: () => void = () => {};
  @BuilderParam content: () => void = emptyContent;

  private accentColor(): string {
    if (this.accent === CardAccent.Primary) { return Theme.primary; }
    if (this.accent === CardAccent.Success) { return Theme.success; }
    if (this.accent === CardAccent.Warning) { return Theme.warning; }
    if (this.accent === CardAccent.Error) { return Theme.error; }
    return 'transparent';
  }

  build() {
    Flex({ direction: FlexDirection.Row, alignItems: ItemAlign.Stretch }) {
      if (this.accent !== CardAccent.None) {
        Column()
          .width(2)
          .backgroundColor(this.accentColor())
      }
      Column() {
        this.content()
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .padding({ left: this.accent !== CardAccent.None ? 14 : Space.md, right: Space.md, top: Space.md, bottom: Space.md })
    }
    .width('100%')
    .borderRadius(Radius.lg)
    .backgroundColor(Theme.surface)
    .border({ width: 1, color: Theme.borderSubtle })
    .margin({ bottom: Space.sm })
    .onClick(() => { this.onCardClick(); })
  }
}

// ────────────────────────────────
// InfoRow：标签—值详情行（label 宽 80 + value）
// ────────────────────────────────
@Component
export struct InfoRow {
  /** @Prop：父组件状态（如异步加载的账号信息、i18n locale）更新时需跟随刷新 */
  @Prop label: string = '';
  @Prop value: string = '';

  build() {
    Row({ space: Space.md }) {
      Text(this.label)
        .fontSize(FontSize.caption)
        .fontColor(Theme.textMuted)
        .width(80)
      Text(this.value.length > 0 ? this.value : '—')
        .fontSize(FontSize.body)
        .fontColor(Theme.text)
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ top: 14, bottom: 14 })
  }
}

// ────────────────────────────────
// EmptyHint：空状态提示
// ────────────────────────────────
@Component
export struct EmptyHint {
  /** @Prop：父组件状态（如 i18n locale）更新时需跟随刷新 */
  @Prop title: string = '';
  @Prop message: string = '';

  build() {
    Column({ space: Space.xs }) {
      Text(this.title)
        .fontSize(FontSize.body)
        .fontColor(Theme.textMuted)
        .textAlign(TextAlign.Center)
      if (this.message.length > 0) {
        Text(this.message)
          .fontSize(FontSize.caption)
          .fontColor(Theme.textMuted)
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .padding({ left: Space.md, right: Space.md, top: Space.xxl, bottom: Space.xxl })
  }
}

// ────────────────────────────────
// StateBlock：错误/警告/阻塞状态（左侧 4px 强调条）
// ────────────────────────────────
export enum StateTone {
  Neutral = 'neutral',
  Info = 'info',
  Success = 'success',
  Warning = 'warning',
  Error = 'error',
}

@Component
export struct StateBlock {
  /** @Prop：父组件状态（如 i18n locale）更新时需跟随刷新 */
  @Prop tone: StateTone = StateTone.Neutral;
  @Prop title: string = '';
  @Prop message: string = '';
  @Prop actionText: string = '';
  onAction: () => void = () => {};

  private accentColor(): string {
    if (this.tone === StateTone.Info) { return Theme.primary; }
    if (this.tone === StateTone.Success) { return Theme.success; }
    if (this.tone === StateTone.Warning) { return Theme.warning; }
    if (this.tone === StateTone.Error) { return Theme.error; }
    return Theme.textMuted;
  }

  private bgColor(): string {
    if (this.tone === StateTone.Info) { return Theme.primaryMuted; }
    if (this.tone === StateTone.Success) { return Theme.successMuted; }
    if (this.tone === StateTone.Warning) { return Theme.warningMuted; }
    if (this.tone === StateTone.Error) { return Theme.errorMuted; }
    return Theme.surface;
  }

  build() {
    Flex({ direction: FlexDirection.Row, alignItems: ItemAlign.Stretch }) {
      Column()
        .width(4)
        .backgroundColor(this.accentColor())
      Column({ space: Space.xs }) {
        if (this.title.length > 0) {
          Text(this.title)
            .fontSize(FontSize.label)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.accentColor())
        }
        if (this.message.length > 0) {
          Text(this.message)
            .fontSize(FontSize.caption)
            .fontColor(Theme.textSecondary)
        }
        if (this.actionText.length > 0) {
          Text(this.actionText)
            .fontSize(FontSize.label)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.accentColor())
            .margin({ top: Space.xs })
            .onClick(() => { this.onAction(); })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .padding(Space.md)
    }
    .width('100%')
    .borderRadius(Radius.lg)
    .backgroundColor(this.bgColor())
    .border({ width: 1, color: Theme.borderSubtle })
  }
}

// ────────────────────────────────
// MetricPill：并列统计块
// ────────────────────────────────
@Component
export struct MetricPill {
  /** @Prop：父组件 @State 变化时同步刷新（普通成员只初始化一次，不会更新） */
  @Prop value: string = '';
  @Prop label: string = '';
  @Prop tone: BadgeTone = BadgeTone.Default;

  private valueColor(): string {
    if (this.tone === BadgeTone.Success) { return Theme.success; }
    if (this.tone === BadgeTone.Warning) { return Theme.warning; }
    if (this.tone === BadgeTone.Error) { return Theme.error; }
    return Theme.primary;
  }

  build() {
    Column({ space: 2 }) {
      Text(this.value)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.valueColor())
      Text(this.label)
        .fontSize(FontSize.micro)
        .fontColor(Theme.textMuted)
    }
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .height(66)
    .borderRadius(Radius.md)
    .backgroundColor(Theme.surfaceAlt)
    .padding(Space.sm)
  }
}

// ────────────────────────────────
// DetailHeader：详情页头部（‹ 返回 + 居中标题 + 可选右操作）
// ────────────────────────────────
@Component
export struct DetailHeader {
  /** @Prop：父组件状态（如 i18n locale）更新时需跟随刷新 */
  @Prop title: string = '';
  onBack: () => void = () => {};
  @BuilderParam right: () => void = emptyContent;

  build() {
    Row() {
      // 左右等宽（72）：标题严格居中，同时容纳右侧「刷新 / Refresh」单行显示
      Row() {
        Text('‹')
          .fontSize(32)
          .fontWeight(FontWeight.Lighter)
          .fontColor(Theme.text)
          .width(40)
          .height(40)
          .textAlign(TextAlign.Center)
          .onClick(() => { this.onBack(); })
      }
      .width(72)
      .justifyContent(FlexAlign.Start)

      Text(this.title)
        .fontSize(FontSize.h3)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.text)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Column() {
        this.right()
      }
      .width(72)
      .alignItems(HorizontalAlign.End)
    }
    .width('100%')
    .padding({ left: Space.sm, right: Space.md, top: Space.sm, bottom: Space.sm })
    .alignItems(VerticalAlign.Center)
  }
}
