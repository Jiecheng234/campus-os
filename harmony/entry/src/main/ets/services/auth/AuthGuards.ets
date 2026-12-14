/**
 * ============================================================================
 * AuthGuards — 认证链路纯函数（可测试判定的唯一来源）
 * ============================================================================
 *
 * 承载从高危认证服务中隔离出来的可测试纯逻辑（plan R9）：
 *   - isTwoFactorRequiredPage      是否二次认证页（只认中文「二次认证」标记）
 *   - resolveTwoFactorAction       验证动作选择（TOTP 与普通验证码分开）
 *   - classifyTrustDeviceResponse  信任设备登记响应分类
 *   - parseTwoFactorVerifyResponse 二次认证验证响应解析
 *
 * 【约束】本文件只做纯计算：不依赖网络、存储、全局状态，不做任何 I/O；
 * 供 TsinghuaAuthService 与 Phase4SelfTest 启动自测直接调用（FR-016）。
 *
 * 判定标记语义（tsinghua-auth 技能 §二）：
 *   - 「二次认证」是是否需要 2FA 的唯一判据；
 *   - 成功页脚本可能包含 /b/doubleAuth/login 地址字符串，不得据此判定（FR-015）。
 * ============================================================================
 */

/** 信任设备登记结果分类（plan「信任登记结果」表） */
export enum TrustDeviceOutcome {
  /** 服务端明确返回成功 */
  SUCCESS = 'success',
  /** 服务端提示信任浏览器数量上限 */
  QUOTA_FULL = 'quota_full',
  /** 非 JSON、HTTP 异常占位、其他错误结果 */
  FAILED = 'failed',
  /** 未发起（未勾选信任或缺少凭证） */
  NOT_ATTEMPTED = 'not_attempted',
}

/** 二次认证验证响应状态 */
export enum TwoFactorVerifyStatus {
  /** result=success 且取得重定向地址 */
  SUCCESS = 'success',
  /** result=success 但缺少重定向地址（可继续但不 follow） */
  MISSING_REDIRECT = 'missing_redirect',
  /** 验证失败（result 非 success / 非 JSON） */
  FAILED = 'failed',
}

/** 二次认证验证响应解析结果（parseTwoFactorVerifyResponse 返回值） */
export class TwoFactorVerifyOutcome {
  status: TwoFactorVerifyStatus = TwoFactorVerifyStatus.FAILED;
  /** 服务端可读消息（仅用于日志/兜底，不直接展示给用户） */
  message: string = '';
  /** 成功时的重定向地址（MISSING_REDIRECT/FAILED 时为空串） */
  redirectUrl: string = '';
}

/**
 * 是否二次认证页：仅当页面包含中文「二次认证」标记时返回 true（FR-015）。
 * 注意：页面含 /b/doubleAuth/login 地址字符串但无中文标记时必须返回 false，
 * 否则成功页会被误判为 2FA（历史缺陷，US5）。
 */
export function isTwoFactorRequiredPage(html: string): boolean {
  return html.indexOf('二次认证') >= 0;
}

/**
 * 二次认证验证动作选择（FR-013）：
 *   - totp  → VERITY_TOTP_CODE（动态口令专用动作）
 *   - 其他（含空值/未知值）→ VERITY_CODE（普通验证码动作）
 * 注意动作名是 VERITY（服务端拼写，不是 VERIFY）。
 */
export function resolveTwoFactorAction(method: string): string {
  return method === 'totp' ? 'VERITY_TOTP_CODE' : 'VERITY_CODE';
}

/**
 * 信任设备登记响应分类（FR-002/FR-003）：
 *   - JSON 且 result === 'success'                      → SUCCESS
 *   - JSON 且错误消息含「上限」                          → QUOTA_FULL
 *   - 非 JSON / 空串（HTTP 异常占位）/ 其他错误结果      → FAILED
 * 纯函数：HTTP 异常由调用方捕获并以空串占位传入，此处不做网络判定。
 */
export function classifyTrustDeviceResponse(rawBody: string): TrustDeviceOutcome {
  const body: string = rawBody.trim();
  if (body.length === 0) {
    // HTTP 异常占位（调用方网络失败时传入空串）
    return TrustDeviceOutcome.FAILED;
  }
  let parsed: Record<string, Object>;
  try {
    parsed = JSON.parse(body) as Record<string, Object>;
  } catch (e) {
    // 非 JSON 响应
    return TrustDeviceOutcome.FAILED;
  }
  const resultVal: Object | undefined = parsed['result'];
  if (resultVal !== undefined && String(resultVal) === 'success') {
    return TrustDeviceOutcome.SUCCESS;
  }
  const msgVal: Object | undefined = parsed['msg'];
  const msg: string = msgVal !== undefined && msgVal !== null ? String(msgVal) : '';
  if (msg.indexOf('上限') >= 0) {
    return TrustDeviceOutcome.QUOTA_FULL;
  }
  return TrustDeviceOutcome.FAILED;
}

/**
 * 判断信任登记响应体是否为 JSON（供调用方区分 parse_error 与 failed 追踪分类）。
 */
export function isTrustDeviceJsonBody(rawBody: string): boolean {
  const body: string = rawBody.trim();
  if (body.length === 0) {
    return false;
  }
  try {
    JSON.parse(body);
    return true;
  } catch (e) {
    return false;
  }
}

/**
 * 二次认证验证响应解析（FR-013/US4）：
 *   - JSON 且 result === 'success' 且 object.redirectUrl 非空 → SUCCESS（携带地址）
 *   - JSON 且 result === 'success' 但缺 redirectUrl            → MISSING_REDIRECT
 *   - JSON 且 result !== 'success'                             → FAILED（携带 msg）
 *   - 非 JSON                                                  → FAILED（空消息）
 * 替代对响应体的子串匹配（旧实现 body.indexOf('success')）。
 */
export function parseTwoFactorVerifyResponse(rawBody: string): TwoFactorVerifyOutcome {
  const outcome: TwoFactorVerifyOutcome = new TwoFactorVerifyOutcome();
  const body: string = rawBody.trim();
  if (body.length === 0) {
    outcome.status = TwoFactorVerifyStatus.FAILED;
    return outcome;
  }
  let parsed: Record<string, Object>;
  try {
    parsed = JSON.parse(body) as Record<string, Object>;
  } catch (e) {
    outcome.status = TwoFactorVerifyStatus.FAILED;
    return outcome;
  }
  const resultVal: Object | undefined = parsed['result'];
  const msgVal: Object | undefined = parsed['msg'];
  outcome.message = msgVal !== undefined && msgVal !== null ? String(msgVal) : '';
  if (resultVal === undefined || String(resultVal) !== 'success') {
    outcome.status = TwoFactorVerifyStatus.FAILED;
    return outcome;
  }
  let redirectUrl: string = '';
  const objectVal: Object | undefined = parsed['object'];
  if (objectVal !== undefined && objectVal !== null && typeof objectVal === 'object' && !Array.isArray(objectVal)) {
    const objectRec: Record<string, Object> = objectVal as Record<string, Object>;
    const redirectVal: Object | undefined = objectRec['redirectUrl'];
    redirectUrl = redirectVal !== undefined && redirectVal !== null ? String(redirectVal).trim() : '';
  }
  if (redirectUrl.length === 0) {
    outcome.status = TwoFactorVerifyStatus.MISSING_REDIRECT;
    return outcome;
  }
  outcome.status = TwoFactorVerifyStatus.SUCCESS;
  outcome.redirectUrl = redirectUrl;
  return outcome;
}

/**
 * 从 ID 登录成功页解析 learn 一次性回调地址（由上游下发，路径可能变动）。
 * 2026-12-15 实测：上游回调从 /b/j_spring_security_thauth_roaming_entry 改为
 * /f/j_spring_security_thauth_roaming_entry；旧实现丢弃回调路径、硬编码 /b/ 拼 ticket
 * 会得到 403 错误页，导致 learn 未激活（学习页 trace=no_csrf）。
 * 仅接受 learn.tsinghua.edu.cn 域下带非空 ticket 的地址；不合规/缺失返回空串，不发请求。
 */
export function resolveLearnRoamCallback(loginHtml: string): string {
  const pattern: RegExp = /<a[^>]+href\s*=\s*["']([^"']+)["']/i;
  const match: RegExpExecArray | null = pattern.exec(loginHtml);
  if (match === null || match.length < 2) {
    return '';
  }
  const href: string = match[1].replace(/&amp;/g, '&');
  if (!href.startsWith('https://learn.tsinghua.edu.cn/')) {
    return '';
  }
  if (!/[?&]ticket=[^&#]+/.test(href)) {
    return '';
  }
  return href;
}
