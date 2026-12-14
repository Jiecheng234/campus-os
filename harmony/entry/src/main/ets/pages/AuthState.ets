import { I18n } from '../utils/I18n';
import {
  WARN_TRUST_DEVICE_QUOTA_FULL, WARN_TRUST_DEVICE_FAILED,
  WARN_INFO_ROAM_UNAVAILABLE, WARN_LEARN_UNAVAILABLE, WARN_TWO_FACTOR_REAPPEARED
} from '../services/auth/TsinghuaAuthService';

/**
 * AuthState — 本地认证状态机
 * 5 种状态: idle | authenticating | two_factor | authenticated | error
 */
export enum AuthStatus {
  IDLE = 'idle',
  AUTHENTICATING = 'authenticating',
  TWO_FACTOR = 'two_factor',
  AUTHENTICATED = 'authenticated',
  ERROR = 'error'
}

export class TwoFactorMethod {
  type: string = '';
  label: string = '';
}

export class AuthState {
  status: AuthStatus = AuthStatus.IDLE;
  error: string = '';
  twoFactorMethods: TwoFactorMethod[] = [];
  selectedMethod: string = '';
  twoFactorHint: string = '';
}

export function getDefaultTwoFactorMethods(): TwoFactorMethod[] {
  const methods: TwoFactorMethod[] = [];
  const m1: TwoFactorMethod = new TwoFactorMethod();
  m1.type = 'wechat'; m1.label = '微信';
  methods.push(m1);
  const m2: TwoFactorMethod = new TwoFactorMethod();
  m2.type = 'mobile'; m2.label = '短信';
  methods.push(m2);
  const m3: TwoFactorMethod = new TwoFactorMethod();
  m3.type = 'totp'; m3.label = 'TOTP';
  methods.push(m3);
  return methods;
}

/**
 * 稳定警告码 → 本地化文案（FR-017：服务层只返回码，UI 映射文案）。
 * LoginPage（登录/验证成功分支）与 Index（自动登录成功分支）共用同一码表（T055）；
 * 未知非空警告码返回通用警告兜底，不静默丢弃（T053）。
 */
export function authWarningText(code: string, locale: string): string {
  if (code === WARN_TRUST_DEVICE_QUOTA_FULL) {
    return I18n.t('login.warnTrustDeviceQuotaFull', locale);
  }
  if (code === WARN_TRUST_DEVICE_FAILED) {
    return I18n.t('login.warnTrustDeviceFailed', locale);
  }
  if (code === WARN_INFO_ROAM_UNAVAILABLE) {
    return I18n.t('login.warnInfoRoamUnavailable', locale);
  }
  if (code === WARN_LEARN_UNAVAILABLE) {
    return I18n.t('login.warnLearnUnavailable', locale);
  }
  if (code === WARN_TWO_FACTOR_REAPPEARED) {
    return I18n.t('login.warnTwoFactorReappeared', locale);
  }
  // 未知非空警告码：通用警告兜底（不静默丢弃，T053）
  if (code.length > 0) {
    return I18n.t('login.warnGeneric', locale);
  }
  return '';
}

/** 警告码集合 → 去重后的本地化 Toast 文案（多条换行拼接；无警告返回空串） */
export function authWarningToastText(warnings: string[], locale: string): string {
  const parts: string[] = [];
  for (const code of warnings) {
    const text: string = authWarningText(code, locale);
    if (text.length > 0 && parts.indexOf(text) < 0) {
      parts.push(text);
    }
  }
  return parts.join('\n');
}
