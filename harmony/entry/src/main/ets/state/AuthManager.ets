/**
 * ============================================================================
 * AuthManager — 登录态管理（AuthStatus 状态机 + 整应用门控信号）
 * ============================================================================
 *
 * 【门控信号】AUTH_GATE_TICK_KEY（AppStorage 时间戳）：每次登录态变化
 * （登录成功/失败/需 2FA/复位/退出）广播一次；Index 以
 * @StorageLink + @Watch 订阅并按 AuthManager.isLoggedIn() 重算门控——
 * 退出登录/会话失效时整应用立即切换（Tabs ↔ 登录页）。
 * "需 2FA"（AuthStatus.TWO_FACTOR）同样是登录态：门控渲染登录页，
 * LoginPage 检测 needs2FA() 后直接进入 2FA 视图（自动登录遇 2FA 的进入路径）。
 *
 * 【信号边界】信号只承载"变化时刻"，不承载状态本身——状态唯一事实源
 * 仍是 StateManager.authState。信号不驱动任何会话/凭证操作。
 * ============================================================================
 */
import { AuthStatus, AuthState, TwoFactorApproach } from '../domain/AuthTypes';
import { StateManager } from './StateManager';

/** 整应用登录门控信号键（AppStorage 时间戳；Index @StorageLink + @Watch 订阅） */
const AUTH_GATE_TICK_KEY: string = 'authGateTick';

export class AuthManager {
  static reset(): void {
    const state: AuthState = new AuthState();
    state.status = AuthStatus.IDLE;
    StateManager.authState = state;
    AuthManager.notifyGateChange();
  }

  static startLogin(): void {
    StateManager.authState.status = AuthStatus.AUTHENTICATING;
    // 新登录流程清掉上一次失败的错误与错误码，避免 stale 文案带进新视图（T056）；
    // 同时清 2FA 瞬态（方式列表与阶段提示码），保持状态机不变量（T060）
    StateManager.authState.error = '';
    StateManager.authState.errorCode = '';
    StateManager.authState.twoFactorApproaches = [];
    StateManager.authState.twoFactorHintCode = '';
    AuthManager.notifyGateChange();
  }

  static loginSuccess(): void {
    StateManager.authState.status = AuthStatus.AUTHENTICATED;
    // 登录成功即清错误与错误码：下次进入登录视图不得残留本次失败文案（T056）；
    // 2FA 瞬态（方式列表/阶段提示码）一并清理，不残留到下一次登录（T060）
    StateManager.authState.error = '';
    StateManager.authState.errorCode = '';
    StateManager.authState.twoFactorApproaches = [];
    StateManager.authState.twoFactorHintCode = '';
    AuthManager.notifyGateChange();
  }

  static loginFailed(errorMsg: string): void {
    StateManager.authState.status = AuthStatus.ERROR;
    StateManager.authState.error = errorMsg;
    // loginFailed 的可读原因以 message 为准：同时清 stale 错误码，
    // 避免旧码被 LoginPage.aboutToAppear 误映射（T060）
    StateManager.authState.errorCode = '';
    AuthManager.notifyGateChange();
  }

  static require2FA(methods: TwoFactorApproach[], hintCode?: string): void {
    StateManager.authState.status = AuthStatus.TWO_FACTOR;
    StateManager.authState.twoFactorApproaches = methods;
    // 阶段提示码（空=主 2FA；secondary_roam/secondary_learn=二轮续链）：
    // LoginPage 自动登录 2FA 入口按码映射提示（T055）
    StateManager.authState.twoFactorHintCode = hintCode !== undefined ? hintCode : '';
    // 进入新的 2FA 等待态时清掉上一次验证失败的错误与错误码（T056）
    StateManager.authState.error = '';
    StateManager.authState.errorCode = '';
    AuthManager.notifyGateChange();
  }

  /**
   * 2FA 验证失败（T051）：保持 AuthStatus.TWO_FACTOR（停留 2FA 视图、验证码可重试），
   * 仅把失败原因写入 authState.error 并广播门控——不得走 loginFailed（会把全局状态
   * 打成 ERROR，导致登录页退出 2FA 视图、丢失待验证上下文）。
   * 稳定错误码一并保存（T056）：LoginPage 重挂载时按码映射 i18n，
   * 不直接展示服务端原始 message。
   */
  static require2FAFailed(errorMsg: string, errorCode?: string): void {
    StateManager.authState.status = AuthStatus.TWO_FACTOR;
    StateManager.authState.error = errorMsg;
    StateManager.authState.errorCode = errorCode !== undefined ? errorCode : '';
    AuthManager.notifyGateChange();
  }

  static select2FAMethod(type: string): void {
    StateManager.authState.selectedTwoFactor = type;
  }

  static logout(): void {
    AuthManager.reset();
  }

  static isLoggedIn(): boolean {
    return StateManager.authState.status === AuthStatus.AUTHENTICATED;
  }

  /** 当前是否"需 2FA"（自动登录遇服务端要求二次认证时置位；待验证上下文保留在服务层） */
  static needs2FA(): boolean {
    return StateManager.authState.status === AuthStatus.TWO_FACTOR;
  }

  /** 最近一次登录失败的可读原因（供登录页进入时提示，如自动登录失败） */
  static getLastError(): string {
    return StateManager.authState.error;
  }

  /** 最近一次 2FA 验证失败的稳定错误码（LoginPage 重挂载时映射 i18n，不展示原始 message；T056） */
  static getLastErrorCode(): string {
    return StateManager.authState.errorCode;
  }

  /** 需 2FA 时的阶段提示码（空=主 2FA；secondary_roam/secondary_learn=二轮续链；T055） */
  static getTwoFactorHintCode(): string {
    return StateManager.authState.twoFactorHintCode;
  }

  static isDemoMode(): boolean {
    return StateManager.settings.demoMode;
  }

  /** 广播登录态门控信号（AppStorage 时间戳；不承载状态内容，仅驱动订阅方重算） */
  private static notifyGateChange(): void {
    AppStorage.setOrCreate<number>(AUTH_GATE_TICK_KEY, Date.now());
  }
}
