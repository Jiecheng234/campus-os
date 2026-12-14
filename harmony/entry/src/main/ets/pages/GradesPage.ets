/**
 * GradesPage — 成绩查询（真实模式：教务 zhjw 成绩单 + GPA；演示模式：内置示例）
 * 按学期分组展示（新 → 旧），组头显示学期绩点（对齐原项目 GradesScreen bySemester）。
 */
import { Theme, SafeTop, Space, Radius, FontSize } from './Theme';
import { DetailHeader } from '../components/Ui';
import { SessionManager } from '../services/auth/SessionManager';
import { CampusGrade, GradeReport } from '../services/campus/CampusDataService';
import { AuthManager } from '../state/AuthManager';
import { StateManager } from '../state/StateManager';
import { I18n } from '../utils/I18n';

class GradeItem {
  name: string = '';
  credits: number = 0;
  grade: string = '';
  point: number = 0;
  semester: string = '';
}

/** 学期分组（gpaValid=false 表示整组无计入绩点课程，如全部 P/F） */
class SemesterGroup {
  semester: string = '';
  courses: GradeItem[] = [];
  gpa: number = 0;
  gpaValid: boolean = false;
  credits: number = 0;
}

function rowsToMockGrades(rows: string[][]): GradeItem[] {
  const list: GradeItem[] = [];
  for (let i: number = 0; i < rows.length; i++) {
    const g: GradeItem = new GradeItem();
    g.name = rows[i][0];
    g.credits = Number(rows[i][1]);
    g.grade = rows[i][2];
    g.semester = rows[i][3];
    // 'PF' 表示通过制课程：绩点 NaN → 不计入学分绩但计入总学分（对齐真实成绩口径）
    g.point = rows[i][4] === 'PF' ? NaN : Number(rows[i][4]);
    list.push(g);
  }
  return list;
}

/** 演示模式：本科生示例成绩 */
function getMockGrades(): GradeItem[] {
  return rowsToMockGrades([
    ['英语阅读(4)', '2', 'B', '2025—2026 春季', '3.0'],
    ['物理实验A(1)', '1', 'A', '2025—2026 春季', '4.0'],
    ['体育(3)', '1', 'A-', '2025—2026 春季', '3.7'],
    ['高等数学(1)', '4', 'A', '2024—2025 秋季', '4.0'],
    ['大学物理B(2)', '4', 'A-', '2024—2025 秋季', '3.7'],
    ['线性代数', '3', 'B+', '2024—2025 秋季', '3.3'],
  ]);
}

/** 演示模式：研究生示例成绩（含 P/F 通过制课程，用于体现 GPA 口径；学期新 → 旧） */
function getMockGraduateGrades(): GradeItem[] {
  return rowsToMockGrades([
    ['机器学习', '3', 'A', '2025—2026 春季', '4.0'],
    ['学术道德规范', '1', 'P', '2025—2026 春季', 'PF'],
    ['高等数值分析', '3', 'A-', '2025—2026 秋季', '3.7'],
    ['学术英语', '2', 'B+', '2025—2026 秋季', '3.3'],
    ['科研实践', '2', 'P', '2025—2026 秋季', 'PF'],
  ]);
}

function gradeColor(grade: string): string {
  if (grade.startsWith('A')) {
    return '#16A34A';
  }
  if (grade.startsWith('B')) {
    return '#D97706';
  }
  if (grade.startsWith('C')) {
    return '#DC2626';
  }
  return '#6B7280';
}

/** 学分绩 = Σ(学分×绩点)/Σ(学分)，point 为 NaN 的 P/F 课不计（对齐 fetchGrades 汇总口径） */
function computeGpa(items: GradeItem[]): number {
  let totalPoint: number = 0;
  let totalCredit: number = 0;
  for (let i: number = 0; i < items.length; i++) {
    if (isNaN(items[i].point)) {
      continue;
    }
    totalCredit += items[i].credits;
    totalPoint += items[i].credits * items[i].point;
  }
  return totalCredit > 0 ? totalPoint / totalCredit : 0;
}

/** 按学期首遇顺序分组（入参须为新 → 旧），绩点/学分按组内汇总 */
function buildSemesterGroups(items: GradeItem[], locale: string): SemesterGroup[] {
  const groups: SemesterGroup[] = [];
  const indexBySemester: Record<string, number> = {};
  for (let i: number = 0; i < items.length; i++) {
    const item: GradeItem = items[i];
    const key: string = item.semester.length > 0 ? item.semester : I18n.t('campus.grades.noSemester', locale);
    let idx: number = indexBySemester[key];
    if (idx === undefined) {
      const group: SemesterGroup = new SemesterGroup();
      group.semester = key;
      groups.push(group);
      idx = groups.length - 1;
      indexBySemester[key] = idx;
    }
    groups[idx].courses.push(item);
    groups[idx].credits += item.credits;
  }
  for (let i: number = 0; i < groups.length; i++) {
    const group: SemesterGroup = groups[i];
    group.gpa = computeGpa(group.courses);
    let hasGraded: boolean = false;
    for (let j: number = 0; j < group.courses.length; j++) {
      if (!isNaN(group.courses[j].point)) {
        hasGraded = true;
        break;
      }
    }
    group.gpaValid = hasGraded;
  }
  return groups;
}

@Component
export struct GradesPage {
  onBack: () => void = () => {};
  /** 语言订阅：新增可见文案走 i18n（语言切换即时重渲染） */
  @StorageLink('locale') locale: string = 'zh';

  private tr(key: string): string {
    return I18n.t(key, this.locale);
  }

  private trp(key: string, args: Record<string, string>): string {
    return I18n.tp(key, args, this.locale);
  }

  @State grades: GradeItem[] = getMockGrades();
  @State groups: SemesterGroup[] = [];
  @State gpaText: string = '0.00';
  /** 副标题结构化数据（allCredit = -1 表示演示提示；语言切换即时重渲染） */
  @State subtitleAllCredit: number = -1;
  @State subtitleGpaCredit: number = 0;
  @State subtitleCourseCount: number = 0;
  @State loading: boolean = false;
  @State errorText: string = '';
  /** 培养层次：false=本科生（默认），true=研究生 */
  @State graduate: boolean = false;
  @State isReal: boolean = false;
  /** 演示模式切换信号：设置页开关切换后即时刷新模式（Tab 常驻页不重建） */
  @StorageLink('demoModeTick') @Watch('onDemoModeChange') demoModeTick: number = 0;
  /** 请求序号：快速连续切换时丢弃旧响应，避免覆盖最新学段 */
  private requestSeq: number = 0;
  /** 列表数据版本：自增后拼入 ForEach 键，避免切换学段时复用旧节点不刷新 */
  private dataVersion: number = 0;

  aboutToAppear(): void {
    this.isReal = AuthManager.isLoggedIn() && !StateManager.isDemoMode();
    if (this.isReal) {
      this.loadGrades();
    } else {
      this.applyMock();
    }
  }

  /** 演示模式开关变化：演示切本地示例（零请求），真实按当前学段重载（丢弃在途旧响应） */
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
      this.loadGrades();
    } else {
      this.applyMock();
    }
  }

  private applyMock(): void {
    const mock: GradeItem[] = this.graduate ? getMockGraduateGrades() : getMockGrades();
    this.applyItems(mock);
    this.subtitleAllCredit = -1;
    this.subtitleGpaCredit = 0;
    this.subtitleCourseCount = 0;
    this.errorText = '';
    this.loading = false;
  }

  private applyItems(items: GradeItem[]): void {
    this.dataVersion++;
    this.grades = items;
    this.groups = buildSemesterGroups(items, this.locale);
    this.gpaText = computeGpa(items).toFixed(2);
  }

  /** 切换本科生 / 研究生：演示模式切本地示例（零请求），真实模式按当前学段重载 */
  private selectAudience(graduate: boolean): void {
    if (this.graduate === graduate) {
      return;
    }
    this.graduate = graduate;
    this.errorText = '';
    if (this.isReal) {
      this.loadGrades();
    } else {
      this.applyMock();
    }
  }

  private async loadGrades(): Promise<void> {
    const requestId: number = ++this.requestSeq;
    this.loading = true;
    this.errorText = '';
    try {
      const report: GradeReport = await SessionManager.getCampusDataService().fetchGrades(this.graduate);
      if (requestId !== this.requestSeq) {
        return;
      }
      const items: GradeItem[] = [];
      // 倒序：最新学期在前
      for (let i: number = report.courses.length - 1; i >= 0; i--) {
        const c: CampusGrade = report.courses[i];
        const item: GradeItem = new GradeItem();
        item.name = c.name;
        item.credits = c.credit;
        item.grade = c.grade;
        item.point = c.point;
        item.semester = c.semester;
        items.push(item);
      }
      this.applyItems(items);
      // 总 GPA 用服务端口径（P/F 课不计入 totalCredit）
      this.gpaText = report.gpa.toFixed(2);
      this.subtitleAllCredit = report.allCredit;
      this.subtitleGpaCredit = report.totalCredit;
      this.subtitleCourseCount = items.length;
    } catch (e) {
      if (requestId !== this.requestSeq) {
        return;
      }
      // 失败时清空上一学段残留数据，避免新学段标签下继续显示旧学段课程/统计
      this.dataVersion++;
      this.grades = [];
      this.groups = [];
      this.gpaText = '--';
      this.subtitleAllCredit = 0;
      this.subtitleGpaCredit = 0;
      this.subtitleCourseCount = 0;
      this.errorText = e instanceof Error ? e.message : String(e);
    } finally {
      if (requestId === this.requestSeq) {
        this.loading = false;
      }
    }
  }

  @Builder SemesterHeader(group: SemesterGroup) {
    Row() {
      Text(group.semester)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.text)
      Blank()
      if (group.gpaValid) {
        Text(this.trp('campus.grades.gpaShort', { 'n': group.gpa.toFixed(2) }))
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.primary)
      }
      Text(this.trp('campus.grades.credits', { 'n': group.credits.toString() }))
        .fontSize(12)
        .fontColor(Theme.textMuted)
        .margin({ left: Space.sm })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 16, bottom: 8 })
  }

  @Builder GradeRow(item: GradeItem) {
    Row() {
      Column() {
        Text(item.name)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.text)
        Text(this.trp('campus.grades.courseMeta', {
          'c': item.credits.toString(),
          'p': isNaN(item.point) ? 'N/A' : item.point.toFixed(1)
        }))
          .fontSize(12)
          .fontColor(Theme.textMuted)
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(item.grade.length > 0 ? item.grade : '-')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(gradeColor(item.grade))
        .width(40)
        .height(40)
        .textAlign(TextAlign.Center)
        .borderRadius(8)
        .backgroundColor(`${gradeColor(item.grade)}20`)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column() {
      SafeTop()

      DetailHeader({ title: this.tr('campus.grades.title'), onBack: () => { this.onBack(); } })

      Divider().color(Theme.divider)

      // 本科生 / 研究生分段切换（对齐原项目 GradesScreen SegmentedControl）
      Row({ space: Space.xs }) {
        Text(this.tr('campus.grades.tabUndergrad'))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.graduate ? Theme.textSecondary : Theme.textInvert)
          .padding({ left: Space.md, right: Space.md, top: 6, bottom: 6 })
          .borderRadius(Radius.pill)
          .backgroundColor(this.graduate ? Theme.surfaceAlt : Theme.primary)
          .onClick(() => { this.selectAudience(false); })
        Text(this.tr('campus.grades.tabGraduate'))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.graduate ? Theme.textInvert : Theme.textSecondary)
          .padding({ left: Space.md, right: Space.md, top: 6, bottom: 6 })
          .borderRadius(Radius.pill)
          .backgroundColor(this.graduate ? Theme.primary : Theme.surfaceAlt)
          .onClick(() => { this.selectAudience(true); })
      }
      .width('100%')
      .padding({ left: Space.md, right: Space.md, top: Space.sm, bottom: Space.sm })

      // GPA 汇总
      Column() {
        Text(this.subtitleAllCredit >= 0
          ? this.trp('campus.grades.subtitleStats', {
            'all': this.subtitleAllCredit.toString(),
            'total': this.subtitleGpaCredit.toString(),
            'n': this.subtitleCourseCount.toString()
          })
          : this.tr('campus.grades.demoHint'))
          .fontSize(13)
          .fontColor(Theme.textMuted)
          .textAlign(TextAlign.Center)
        Row({ space: Space.sm }) {
          Text('GPA')
            .fontSize(14)
            .fontColor(Theme.textMuted)
          Text(this.gpaText)
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.primary)
          if (this.loading) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(Theme.primary)
              .margin({ left: Space.xs })
          }
        }
        .margin({ top: 4 })

        if (this.errorText.length > 0) {
          Column({ space: Space.sm }) {
            Text(this.errorText)
              .fontSize(FontSize.caption)
              .fontColor(Theme.warning)
              .textAlign(TextAlign.Center)
            Text(this.tr('status.retry'))
              .fontSize(FontSize.caption)
              .fontColor(Theme.primary)
              .padding({
                left: Space.md, right: Space.md,
                top: Space.xs, bottom: Space.xs,
              })
              .borderRadius(8)
              .border({ width: 1, color: Theme.primary })
              .onClick(() => { this.loadGrades(); })
          }
          .margin({ top: Space.sm })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .padding({ top: 24, bottom: 20 })

      // 成绩列表（按学期分组）
      List() {
        ForEach(this.groups, (group: SemesterGroup) => {
          ListItemGroup({ header: this.SemesterHeader(group) }) {
            ForEach(group.courses, (item: GradeItem) => {
              ListItem() {
                this.GradeRow(item)
              }
            }, (item: GradeItem) => this.dataVersion.toString() + '|' + item.semester + '|' + item.name)
          }
          .divider({ strokeWidth: 0.5, color: Theme.divider })
        }, (group: SemesterGroup) => this.dataVersion.toString() + '|' + group.semester)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.background)
  }
}
