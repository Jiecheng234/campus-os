import { Theme, SafeTop } from './Theme';
import { AuthState, AuthStatus, TwoFactorMethod, getDefaultTwoFactorMethods, authWarningToastText } from './AuthState';
import { SessionManager } from '../services/auth/SessionManager';
import {
  LoginResult, LoginResultType,
  HINT_SECONDARY_ROAM, HINT_SECONDARY_LEARN,
  ERR_SECONDARY_NO_CREDENTIALS, ERR_SECONDARY_REDIRECT_MISSING,
  ERR_TWO_FACTOR_REDIRECT_MISSING, ERR_TWO_FACTOR_REJECTED
} from '../services/auth/TsinghuaAuthService';
import { AuthManager } from '../state/AuthManager';
import { SettingsManager } from '../state/SettingsManager';
import { SecureStorage, SecureCredentials } from '../storage/SecureStorage';
import { I18n } from '../utils/I18n';

@Component
export struct LoginPage {
  /** 语言订阅：语言切换即时重渲染 */
  @StorageLink('locale') locale: string = 'zh';

  private tr(key: string): string {
    return I18n.t(key, this.locale);
  }

  private trp(key: string, args: Record<string, string>): string {
    return I18n.tp(key, args, this.locale);
  }

  /** 稳定错误码 → 本地化文案（T047/T056）：已知码映射 i18n；
   *  未知/空码回退 login.verifyFailed（服务层不写新的硬编码中文用户文案） */
  private errorTextByCode(code: string): string {
    if (code === ERR_SECONDARY_NO_CREDENTIALS) {
      return this.tr('login.errorSecondaryNoCredentials');
    }
    if (code === ERR_SECONDARY_REDIRECT_MISSING) {
      return this.tr('login.errorSecondaryRedirectMissing');
    }
    if (code === ERR_TWO_FACTOR_REDIRECT_MISSING) {
      return this.tr('login.errorTwoFactorRedirectMissing');
    }
    if (code === ERR_TWO_FACTOR_REJECTED) {
      return this.tr('login.errorTwoFactorRejected');
    }
    return this.tr('login.verifyFailed');
  }

  /** 验证错误结果 → 本地化文案（按 result.errorCode 映射，T056） */
  private errorText(result: LoginResult): string {
    return this.errorTextByCode(result.errorCode);
  }

  /** 警告码集合 → 去重后的本地化 Toast 文案（多条换行拼接；无警告返回空串） */
  private warningToastText(warnings: string[]): string {
    return authWarningToastText(warnings, this.locale);
  }

  /** 2FA 提示码 → 视图提示文案（二轮续链按阶段区分；未知非空提示码用通用二轮文案） */
  private hintText(hintCode: string, fallback: string): string {
    if (hintCode === HINT_SECONDARY_ROAM) {
      return this.tr('login.twoFactorSecondaryHintRoam');
    }
    if (hintCode === HINT_SECONDARY_LEARN) {
      return this.tr('login.twoFactorSecondaryHintLearn');
    }
    if (hintCode.length > 0) {
      return this.tr('login.twoFactorSecondaryHint');
    }
    if (fallback.length > 0) {
      return fallback;
    }
    return this.tr('login.twoFactorRequired');
  }

  @State auth: AuthState = new AuthState();
  @State studentId: string = '';
  @State password: string = '';
  @State twoFactorCode: string = '';
  @State isSubmitting: boolean = false;
  @State loggedIn: boolean = false;
  /** 信任此设备（初值 = 用户上次的选择；无历史默认不勾选） */
  @State trustDevice: boolean = false;
  /** 已回填已保存凭证（FR-017：信任开启且存在凭证时回填学号与密码） */
  @State credentialsPrefilled: boolean = false;
  /** 用户是否已手动操作过信任开关（避免异步加载的"上次选择"覆盖用户操作） */
  private trustTouched: boolean = false;

  onLoginSuccess: () => void = () => {};

  aboutToAppear(): void {
    // 信任开关初值 = 上次的选择（无历史默认不勾选；异步加载不覆盖用户已做的操作）
    SettingsManager.hasTrustChoice().then((made: boolean): void => {
      if (!this.trustTouched) {
        this.trustDevice = made ? SettingsManager.isTrustDevice() : false;
      }
    }).catch((): void => {
      // 读取失败保持默认不勾选
    });
    // FR-017：信任开启且存在已保存凭证 → 回填学号与密码（异步读取；
    // 未信任或无凭证时保持空白）。点击登录仍走完整 SessionManager.login，
    // 不因回填跳过服务端校验
    SecureStorage.getCredentials().then((creds: SecureCredentials | undefined): void => {
      if (!SettingsManager.isTrustDevice() || creds === undefined) {
        return;
      }
      // 异步返回时不覆盖用户已输入的内容
      if (this.studentId.length === 0 && this.password.length === 0) {
        this.studentId = creds.studentId;
        this.password = creds.password;
        this.credentialsPrefilled = true;
      }
    }).catch((): void => {
      // 凭证读取失败：保持空白（不回填）
    });
    // 自动登录遇服务端要求 2FA（信任浏览器数量超限/过期等）→ 直接进入 2FA 视图
    // （复用既有 2FA 流程与待验证上下文——服务层已缓存凭证，verify2FACode 可续链）
    if (AuthManager.needs2FA()) {
      this.auth.status = AuthStatus.TWO_FACTOR;
      this.auth.twoFactorMethods = getDefaultTwoFactorMethods();
      // 自动登录 2FA 入口：优先用全局保存的阶段提示码映射（如二轮续链提示，T055），
      // 空码回退通用 2FA 提示
      this.auth.twoFactorHint = this.hintText(AuthManager.getTwoFactorHintCode(), '');
      this.auth.selectedMethod = 'wechat';
      // 2FA 验证失败后重进（AuthManager.require2FAFailed 保持 TWO_FACTOR 状态）：
      // 按稳定错误码映射文案恢复到 2FA 视图（T051/T056），用户可直接重试验证码；
      // 不直接展示 getLastError() 服务端原始 message。
      // 恢复开关 = 错误码或 message 任一非空（T060）：errorCode 已设置但 message
      // 为空的失败（如 ERR_TWO_FACTOR_REDIRECT_MISSING / ERR_SECONDARY_NO_CREDENTIALS）
      // 不再静默无提示；无码时回退通用验证失败文案
      const lastErrorCode: string = AuthManager.getLastErrorCode();
      const lastVerifyError: string = AuthManager.getLastError();
      if (lastErrorCode.length > 0 || lastVerifyError.length > 0) {
        this.auth.error = lastErrorCode.length > 0 ?
          this.errorTextByCode(lastErrorCode) : this.tr('login.verifyFailed');
      }
    } else {
      // 自动登录因其它原因失败（网络/凭证无效等）→ 回登录页并提示可读原因
      const lastError: string = AuthManager.getLastError();
      if (lastError.length > 0) {
        this.auth.status = AuthStatus.ERROR;
        this.auth.error = lastError;
      }
    }
  }

  /** 登录成功后写回"上次选择/曾选择"（复用既有 trustDevice 持久化） */
  private rememberTrustChoice(): void {
    SettingsManager.setTrustDevice(this.trustDevice);
    SettingsManager.markTrustChoiceMade();
  }

  handleLogin(): void {
    if (this.isSubmitting) {
      return;
    }
    if (this.studentId.trim() === '' || this.password.trim() === '') {
      this.auth.status = AuthStatus.ERROR;
      this.auth.error = this.tr('login.errorEmptyFields');
      return;
    }

    this.isSubmitting = true;
    this.auth.status = AuthStatus.AUTHENTICATING;
    this.auth.error = '';

    SessionManager.login(this.studentId.trim(), this.password, this.trustDevice).then((result: LoginResult) => {
      this.isSubmitting = false;
      if (result.type === LoginResultType.SUCCESS) {
        this.auth.status = AuthStatus.AUTHENTICATED;
        this.rememberTrustChoice();
        // 警告优先于普通成功消息（T014/T027）：trust_device_* / info_roam_unavailable /
        // learn_unavailable / two_factor_reappeared 按码映射可读提示，时长 ≥ 3000ms
        const warnText: string = this.warningToastText(result.warnings);
        if (warnText.length > 0) {
          this.getUIContext().getPromptAction().showToast({ message: warnText, duration: 3000 });
        } else {
          this.getUIContext().getPromptAction().showToast({ message: result.message, duration: 3000 });
        }
        this.onLoginSuccess();
      } else if (result.type === LoginResultType.TWO_FACTOR) {
        this.auth.status = AuthStatus.TWO_FACTOR;
        this.auth.twoFactorMethods = getDefaultTwoFactorMethods();
        this.auth.twoFactorHint = this.hintText(result.hintCode, result.twoFactorHint);
        this.auth.selectedMethod = 'wechat';
      } else {
        this.auth.status = AuthStatus.ERROR;
        this.auth.error = this.trp('login.errorServerResponse', { 'msg': result.message });
      }
    }).catch((err: Error) => {
      this.isSubmitting = false;
      this.auth.status = AuthStatus.ERROR;
      this.auth.error = this.tr('login.errorNetwork');
    });
  }

  handleDemo(): void {
    SessionManager.demoLogin();
    this.auth.status = AuthStatus.AUTHENTICATED;
    this.onLoginSuccess();
  }

  handleSendCode(): void {
    SessionManager.send2FACode(this.auth.selectedMethod).then((sent: boolean) => {
      if (sent) {
        this.getUIContext().getPromptAction().showToast({ message: this.tr('login.codeSent'), duration: 2000 });
      } else {
        this.getUIContext().getPromptAction().showToast({ message: this.tr('login.codeSendFailed'), duration: 2000 });
      }
    });
  }

  handleVerify(): void {
    if (this.twoFactorCode.trim() === '') {
      // 空验证码：留在 2FA 视图内提示（不得翻回账号密码表单，T025）
      this.auth.error = this.tr('login.errorEmptyCode');
      return;
    }
    this.isSubmitting = true;
    this.auth.error = '';

    // 显式传当前方式（T032/FR-014）：未点「发送验证码」也使用界面当前选择
    SessionManager.verify2FACode(this.twoFactorCode.trim(), this.auth.selectedMethod).then((result: LoginResult) => {
      this.isSubmitting = false;
      if (result.type === LoginResultType.SUCCESS) {
        this.auth.status = AuthStatus.AUTHENTICATED;
        this.rememberTrustChoice();
        // 警告优先于普通成功消息（T014）：信任登记/漫游/学习/二轮超限警告按码映射
        const warnText: string = this.warningToastText(result.warnings);
        if (warnText.length > 0) {
          this.getUIContext().getPromptAction().showToast({ message: warnText, duration: 3000 });
        }
        this.onLoginSuccess();
      } else if (result.type === LoginResultType.TWO_FACTOR) {
        // 二轮 2FA（后半段续链）：保持 2FA 视图、按提示码更新文案、清空验证码、不进主页（T025）
        this.auth.status = AuthStatus.TWO_FACTOR;
        this.auth.twoFactorHint = this.hintText(result.hintCode, this.auth.twoFactorHint);
        this.twoFactorCode = '';
      } else {
        // 验证失败：留在 2FA 视图展示错误、可重试；不得退回账号密码表单（T025/T026）。
        // 文案按稳定错误码映射 i18n（T047），未知/空码回退通用验证失败文案
        this.auth.status = AuthStatus.TWO_FACTOR;
        this.auth.error = this.errorText(result);
      }
    }).catch((err: Error) => {
      this.isSubmitting = false;
      this.auth.status = AuthStatus.TWO_FACTOR;
      this.auth.error = this.tr('login.errorRetry');
    });
  }

  /**
   * 返回账号密码登录（US3 AC4「返回或退出」，T058）：2FA 视图内放弃验证的出口，
   * 对所有 2FA 视图可见（不仅限 terminal 错误）。
   * - 清空本地验证码与错误、回 IDLE（渲染账号密码表单）；
   * - 调用 SessionManager.reset2FAState() 复位认证服务内上次中断 2FA 流程的
   *   瞬态残留（pendingStage/续链轮次/信任登记缓存/累积警告/trace，T060）；
   * - 调用 AuthManager.logout()（= reset，仅复位登录态并广播门控）；
   * - 不调用 SessionManager.logout()——那会按信任策略清除凭证/自动登录偏好，
   *   误伤已保存的凭证。
   */
  private handleBackToLogin(): void {
    this.twoFactorCode = '';
    this.auth.error = '';
    this.auth.status = AuthStatus.IDLE;
    // 复位认证服务 2FA 瞬态残留（T060）：login() 起点本就自行复位，
    // 此处兜"用户中途放弃 2FA"的路径，清掉 pendingStage/secondaryRoundUsed/
    // trustDecisionResolved/cachedTrustOutcome/credentialsPersisted/loginWarnings
    SessionManager.reset2FAState();
    AuthManager.logout();
  }

  build() {
    Scroll() {
      Column() {
        SafeTop()

        Column() {
          Image($r('app.media.campus'))
            .width(96)
            .height(96)
            .objectFit(ImageFit.Contain)
            .opacity(0.95)

          Text('CampusOS')
            .fontSize(34)
            .fontWeight(FontWeight.Bold)
            .fontColor(Theme.primary)
            .letterSpacing(-0.6)
            .margin({ top: 24 })

          Text(this.tr('login.subtitle'))
            .fontSize(15)
            .fontColor(Theme.textSecondary)
            .margin({ top: 8, bottom: 40 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .margin({ top: 32 })

        if (this.auth.status === AuthStatus.TWO_FACTOR) {
          Column() {
            Text(this.tr('login.twoFactorTitle'))
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.text)
              .margin({ bottom: 4 })

            if (this.auth.twoFactorHint !== '') {
              Text(this.auth.twoFactorHint)
                .fontSize(13)
                .fontColor(Theme.warning)
                .margin({ bottom: 16 })
            }

            Row() {
              ForEach(this.auth.twoFactorMethods, (method: TwoFactorMethod) => {
                Text(method.label)
                  .fontSize(13)
                  .fontColor(this.auth.selectedMethod === method.type ?
                  Theme.primary : Theme.textSecondary)
                  .padding({ left: 16, right: 16, top: 8, bottom: 8 })
                  .borderRadius(999)
                  .backgroundColor(this.auth.selectedMethod === method.type ?
                  'rgba(124,92,250,0.10)' : Theme.surface)
                  .border({
                    width: 1,
                    color: this.auth.selectedMethod === method.type ?
                    Theme.primary : Theme.border
                  })
                  .margin({ right: 8 })
                  .onClick(() => {
                    this.auth.selectedMethod = method.type;
                  })
              })
            }
            .width('100%')
            .margin({ bottom: 16 })

            Button(this.tr('login.sendCode'))
              .type(ButtonType.Normal)
              .width('100%')
              .height(52)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.primary)
              .backgroundColor(Theme.surface)
              .border({ width: 1, color: Theme.border })
              .borderRadius(20)
              .margin({ bottom: 16 })
              .onClick(() => {
                this.handleSendCode();
              })

            TextInput({ placeholder: this.tr('login.codePlaceholder'), text: this.twoFactorCode })
              .type(InputType.Number)
              .width('100%')
              .height(52)
              .fontSize(15)
              .fontColor(Theme.text)
              .caretColor(Theme.primary)
              .placeholderColor(Theme.textMuted)
              .backgroundColor(Theme.surface)
              .border({ width: 1, color: Theme.border })
              .borderRadius(14)
              .padding({ left: 16, right: 16 })
              .onChange((value: string) => {
                this.twoFactorCode = value;
              })

            Button(this.tr('login.verify'))
              .type(ButtonType.Normal)
              .width('100%')
              .height(52)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.textInvert)
              .backgroundColor(Theme.primary)
              .borderRadius(20)
              .margin({ top: 16 })
              .enabled(!this.isSubmitting)
              .onClick(() => {
                this.handleVerify();
              })

            // 「返回登录」出口（US3 AC4「返回或退出」，T058）：所有 2FA 视图可见，
            // 放弃验证回到账号密码表单（不清已保存凭证）
            Button(this.tr('login.backToLogin'))
              .type(ButtonType.Normal)
              .width('100%')
              .height(44)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.textSecondary)
              .backgroundColor(Theme.surfaceAlt)
              .borderRadius(20)
              .margin({ top: 12 })
              .enabled(!this.isSubmitting)
              .onClick(() => {
                this.handleBackToLogin();
              })
          }
          .width('100%')
          .padding({ left: 24, right: 24 })
        } else {
          Column() {
            TextInput({ placeholder: this.tr('login.studentIdPlaceholder'), text: this.studentId })
              .type(InputType.Normal)
              .width('100%')
              .height(52)
              .fontSize(15)
              .fontColor(Theme.text)
              .caretColor(Theme.primary)
              .placeholderColor(Theme.textMuted)
              .backgroundColor(Theme.surface)
              .border({ width: 1, color: Theme.border })
              .borderRadius(14)
              .padding({ left: 16, right: 16 })
              .margin({ bottom: 12 })
              .enabled(!this.isSubmitting)
              .onChange((value: string) => {
                this.studentId = value;
              })

            TextInput({ placeholder: this.tr('login.passwordPlaceholder'), text: this.password })
              .type(InputType.Password)
              .width('100%')
              .height(52)
              .fontSize(15)
              .fontColor(Theme.text)
              .caretColor(Theme.primary)
              .placeholderColor(Theme.textMuted)
              .backgroundColor(Theme.surface)
              .border({ width: 1, color: Theme.border })
              .borderRadius(14)
              .padding({ left: 16, right: 16 })
              .margin({ bottom: 12 })
              .enabled(!this.isSubmitting)
              .onChange((value: string) => {
                this.password = value;
              })

            if (this.credentialsPrefilled) {
              Text(this.tr('login.savedCredentialsHint'))
                .fontSize(11)
                .fontColor(Theme.success)
                .maxLines(2)
                .margin({ bottom: 12 })
            }

            Row() {
              Text(this.tr('login.trustDevice'))
                .fontSize(14)
                .fontColor(Theme.textSecondary)
                .layoutWeight(1)

              Toggle({ type: ToggleType.Switch, isOn: $$this.trustDevice })
                .onChange((isOn: boolean) => {
                  this.trustTouched = true;
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .margin({ bottom: 4 })

            Text(this.tr('login.trustDeviceHint'))
              .fontSize(11)
              .fontColor(Theme.textMuted)
              .maxLines(2)
              .margin({ bottom: 20 })

            Button(this.auth.status === AuthStatus.AUTHENTICATING ? this.tr('login.loggingIn') : this.tr('login.loginButton'))
              .type(ButtonType.Normal)
              .width('100%')
              .height(52)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.textInvert)
              .backgroundColor(Theme.primary)
              .borderRadius(20)
              .enabled(!this.isSubmitting)
              .onClick(() => {
                this.handleLogin();
              })

            Button(this.tr('login.demoButton'))
              .type(ButtonType.Normal)
              .width('100%')
              .height(52)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.primary)
              .backgroundColor(Theme.surfaceAlt)
              .border({ width: 1.5, color: Theme.primary })
              .borderRadius(20)
              .margin({ top: 16 })
              .onClick(() => {
                this.handleDemo();
              })
          }
          .width('100%')
          .padding({ left: 24, right: 24 })
        }

        if (this.auth.error !== '') {
          Text(this.auth.error)
            .fontSize(13)
            .fontColor(Theme.error)
            .maxLines(6)
            .textAlign(TextAlign.Center)
            .width('90%')
            .margin({ top: 16 })
        }

        Column() {
          Text(this.tr('login.footerNote'))
            .fontSize(13)
            .fontColor(Theme.textMuted)

          Text('Campus OS v2.1.1')
            .fontSize(11)
            .fontColor(Theme.primary)
            .fontWeight(FontWeight.Medium)
            .margin({ top: 4 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .margin({ top: 32, bottom: 48 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.background)
    .scrollBar(BarState.Off)
  }
}
