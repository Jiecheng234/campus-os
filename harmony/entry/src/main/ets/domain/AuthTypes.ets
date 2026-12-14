export enum AuthStatus {
  IDLE = 'idle',
  AUTHENTICATING = 'authenticating',
  TWO_FACTOR = 'two_factor',
  AUTHENTICATED = 'authenticated',
  ERROR = 'error'
}

export class TwoFactorApproach {
  type: string = '';
  label: string = '';
}

export class AuthState {
  status: AuthStatus = AuthStatus.IDLE;
  error: string = '';
  /** 最近一次 2FA 验证失败的稳定错误码（UI 映射 i18n，不展示服务端原始 message；T056） */
  errorCode: string = '';
  twoFactorApproaches: TwoFactorApproach[] = [];
  selectedTwoFactor: string = '';
  /** 需 2FA 时的阶段提示码（secondary_roam/secondary_learn；空=主 2FA），
   *  供 LoginPage 自动登录 2FA 入口按码映射提示（T055） */
  twoFactorHintCode: string = '';
}

export class CampusCredentials {
  studentId: string = '';
  password: string = '';
  fingerprint: string = '';
}

export class CampusSession {
  isAuthenticated: boolean = false;
  studentId: string = '';
  displayName: string = '';
  authenticatedAt: string = '';
  webvpnReady: boolean = false;
  cookiePool: string = '';
}
