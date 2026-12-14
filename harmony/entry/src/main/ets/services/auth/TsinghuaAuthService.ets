import { HttpClient, HttpResponse } from '../HttpClient';
import { Log } from '../../utils/Logger';
import { CookieManager } from '../CookieManager';
import { WEBVPN_OAUTH_LOGIN_URL, WEBVPN_BASE_URL, wrapWebVPNUrl, ID_HOST_URL, ID_LOGIN_URL, DOUBLE_AUTH_URL, SAVE_FINGER_URL, INFO_PORTAL_YYFWID, getSubsystemUrl, SUBSYSTEM_LEARN } from '../WebvpnConstants';
import {
  encryptPassword, extractSm2PublicKey, extractCsrfToken,
  extractFirstAnchorHref, extractMsgNote, extractMetaRedirect, extractFormAction
} from '../../utils/SM2Crypto';
import { generateUUID } from '../../utils/CryptoUtils';
import { SecureStorage, SecureCredentials } from '../../storage/SecureStorage';
import { CampusCredentials } from '../../domain/AuthTypes';
import {
  TrustDeviceOutcome, TwoFactorVerifyStatus, TwoFactorVerifyOutcome,
  isTwoFactorRequiredPage, resolveTwoFactorAction,
  classifyTrustDeviceResponse, isTrustDeviceJsonBody, parseTwoFactorVerifyResponse,
  resolveLearnRoamCallback
} from './AuthGuards';

/**
 * ============================================================================
 * TsinghuaAuthService — 清华大学统一身份认证服务（项目最核心、最易出错的部分）
 * ============================================================================
 *
 * 【认证链路总览】（login()，顺序不可调整，每步依赖前一步写入的 Cookie）：
 *   1. clearSession()                    清旧 Cookie，避免污染
 *   2. GET WEBVPN_OAUTH_LOGIN_URL ×2     预热 WebVPN→OAuth→ID 链至登录表单
 *   3. 提取 sm2publicKey                 #sm2publicKey 元素文本
 *   4. SM2 加密密码                      输出需 DER→裸格式（见 SM2Crypto.derToRawSM2）
 *   5. POST ID_LOGIN_URL                 i_user/i_pass/fingerPrint/.../i_captcha
 *        - isTwoFactorRequiredPage（仅中文「二次认证」标记，FR-015）
 *                                       → 返回 TWO_FACTOR，UI 走 verify2FACode 续链
 *        - 含 LOGIN_SUCCESS_MARK        → 成功（设备被信任时跳过 2FA）
 *   6. follow callback href（仅用一次）   建立 WebVPN 会话（重复消费会清会话）
 *   7. roamIdPolicy(INFO_PORTAL_YYFWID)  建立 info 门户会话（校园通用门户漫游）
 *   8. activateLearnSession              learn 域激活（ticket → ID 登录下发的 learn 回调 → _csrf）
 *   ※ 7/8 内再次出现二次认证（SecondaryTwoFactorError）→ 二轮 2FA 续链，最多 1 轮（FR-011）
 *
 * 【判定标记】（极易错，务必用对）：
 *   - LOGIN_SUCCESS_MARK = '登录成功。正在重定向到'（带后缀，不是裸「登录成功」）
 *   - 是否二次认证统一走 AuthGuards.isTwoFactorRequiredPage（中文「二次认证」标记，
 *     不是 URL 路径 /b/doubleAuth/login，FR-015）
 *
 * 【关键约束】：
 *   - POST 必须带 Content-Type: application/x-www-form-urlencoded（HttpClient 已处理）
 *   - fingerprint 复用 SecureStorage 持久化值（32 位无横线 UUID），避免设备信任超限
 *   - learn csrf（本服务 csrfToken）≠ WebVPN csrf（教务等漫游用 XSRF-TOKEN）
 *
 * 参考：原项目 src/services/auth/tsinghuaAuth.ts、docs/login-to-thu.md
 * ============================================================================
 */
const LEARN_BASE: string = 'https://learn.tsinghua.edu.cn';
const ID_BASE_URL: string = 'https://id.tsinghua.edu.cn/do/off/ui/auth/login/form/';
const LEARN_LOGIN_YYFWID: string = 'bb5df85216504820be7bba2b0ae1535b/0';
const LEARN_STUDENT_HOME: string = LEARN_BASE + '/f/wlxt/index/course/student/';
// 与原项目一致的权威判定标记
const LOGIN_SUCCESS_MARK: string = '登录成功。正在重定向到';
// 是否二次认证的判定统一走 AuthGuards.isTwoFactorRequiredPage（中文「二次认证」标记）

// === 稳定警告码（服务层只返回码，UI 经 I18n 映射文案，FR-017）===
/** 信任浏览器名额已满（登记未成功） */
export const WARN_TRUST_DEVICE_QUOTA_FULL: string = 'trust_device_quota_full';
/** 信任设备登记失败（非 JSON / HTTP 异常 / 其他错误结果） */
export const WARN_TRUST_DEVICE_FAILED: string = 'trust_device_failed';
/** 校园门户漫游不可用（info 会话未建立） */
export const WARN_INFO_ROAM_UNAVAILABLE: string = 'info_roam_unavailable';
/** 学习系统不可用（learn 会话未激活） */
export const WARN_LEARN_UNAVAILABLE: string = 'learn_unavailable';
/** 二轮 2FA 已续满后再次出现（不再弹窗，转为警告） */
export const WARN_TWO_FACTOR_REAPPEARED: string = 'two_factor_reappeared';

// === 二轮 2FA 提示码（TWO_FACTOR 结果的 hintCode，UI 映射 i18n）===
/** 校园门户漫游阶段需要再次验证 */
export const HINT_SECONDARY_ROAM: string = 'secondary_roam';
/** 学习系统激活阶段需要再次验证 */
export const HINT_SECONDARY_LEARN: string = 'secondary_learn';

// === 稳定错误码（LoginResult.errorCode，UI 映射 i18n；服务层只写码，不新增硬编码中文用户文案，T047）===
/** 续链凭证缺失（需重新登录） */
export const ERR_SECONDARY_NO_CREDENTIALS: string = 'secondary_no_credentials';
/** 续链验证响应缺少重定向地址（分类码，用于追踪/日志） */
export const ERR_SECONDARY_REDIRECT_MISSING: string = 'secondary_redirect_missing';
/** 主 2FA 验证响应缺少重定向地址（无法继续建立会话） */
export const ERR_TWO_FACTOR_REDIRECT_MISSING: string = 'two_factor_redirect_missing';
/** 2FA 验证码被服务端拒绝（错误/过期，可重试） */
export const ERR_TWO_FACTOR_REJECTED: string = 'two_factor_rejected';
// === 研读间（cab）端点（对齐原项目 ENDPOINTS.libRoomBooking* / LIB_ROOM_TOKEN） ===
/** 研读间 webvpn token（原项目 LIB_ROOM_TOKEN） */
const CAB_ROOM_TOKEN: string = '77726476706e69737468656265737421f3f643d22b396a1e6a1b80a29f5d363409e413829737d1';
/** 研读间根地址（webvpn 前缀，前缀替换目标） */
const CAB_ROOM_BOOKING_ROOT: string = WEBVPN_BASE_URL + '/https/' + CAB_ROOM_TOKEN;
/** 研读间直连根地址（前缀替换源） */
const CAB_LIB_ROOT: string = 'https://cab.lib.tsinghua.edu.cn';
/** 研读间"认证地址"接口（返回动态登录地址） */
const CAB_QUERY_AUTH_ADDRESS_URL: string = CAB_ROOM_BOOKING_ROOT
  + '/ic-web/auth/address?finalAddress=https:%2F%2Fcab.lib.tsinghua.edu.cn'
  + '&errPageUrl=https:%2F%2Fcab.lib.tsinghua.edu.cn%2F%23%2Ferror&manager=false&consoleType=16';
/** 研读间"用户信息"接口（登录后账号一致性校验） */
const CAB_USER_INFO_URL: string = CAB_ROOM_BOOKING_ROOT + '/ic-web/auth/userInfo';

export enum LoginResultType {
  SUCCESS = 'success',
  TWO_FACTOR = 'two_factor',
  ERROR = 'error',
}

export class LoginResult {
  type: LoginResultType = LoginResultType.ERROR;
  message: string = '';
  twoFactorHint: string = '';
  /** 二轮 2FA 提示码（secondary_roam / secondary_learn），由 UI 映射 i18n（FR-017） */
  hintCode: string = '';
  /** 稳定警告码集合（如 trust_device_quota_full），由 UI 映射 Toast；成功结果可携带 */
  warnings: string[] = [];
  /** 稳定错误码（如 two_factor_rejected），由 UI 映射 i18n；服务层不新增硬编码中文用户文案（T047） */
  errorCode: string = '';
  /** 本次登录已弹出的 2FA 轮次（0=无；主 2FA=1；后半段续链=2；主登录未触发、后半段首次触发也记 1） */
  twoFactorRound: number = 0;
  trace: string[] = [];
}

export class TwoFactorApproach {
  type: string = '';
  label: string = '';
}

export class TwoFactorHandler {
  resolve: (() => void) = () => {};
  reject: ((reason: string) => void) = () => {};
}

/** 二次认证所处阶段（pendingStage 取值；MAIN=主登录 2FA，ROAM/LEARN=后半段续链） */
export enum TwoFactorStage {
  MAIN = 'main',
  ROAM = 'roam',
  LEARN = 'learn',
}

/**
 * 后半段（info 门户漫游 / learn 激活）内再次遇到二次认证页（FR-008/FR-009）：
 * 由 roamIdPolicy / activateLearnSession / roamCardPolicy 抛出，
 * login()/verify2FACode() 后半段捕获并转为二轮 2FA 续链（同一登录流程最多续 1 轮，FR-011）；
 * 后台会话恢复（withSessionRecovery）路径按恢复失败处理，不向 UI 注入二轮 2FA（plan R11）。
 */
export class SecondaryTwoFactorError extends Error {
  stage: TwoFactorStage = TwoFactorStage.MAIN;

  constructor(stage: TwoFactorStage) {
    super('secondary 2FA required: ' + stage);
    this.stage = stage;
  }
}

export class TsinghuaAuthService {
  private csrfToken: string = '';
  private trace: string[] = [];
  private cachedCredentials: CampusCredentials | undefined = undefined;
  /** 同一时刻只允许一个完整重登录 Promise 在跑（withSessionRecovery 兜底层用） */
  private reloginInflight: Promise<void> | undefined = undefined;
  private twoFactorHandler: TwoFactorHandler | undefined = undefined;
  private twoFactorMethod: string = 'mobile';
  /** 本次登录的信任决定（信任此设备 → 2FA 通过后登记设备并落盘凭证）。
   *  统一信任语义（T007）：由 login(credentials, trustDevice?) 设置；
   *  verify2FACode 主 2FA/续链均遵循同一决定。 */
  private trustDevice: boolean = true;
  /** 当前等待二次认证验证码的阶段（MAIN=主登录 2FA；ROAM/LEARN=后半段续链待验证） */
  private pendingStage: TwoFactorStage = TwoFactorStage.MAIN;
  /** 是否已使用唯一一次二轮续链机会（同一登录流程最多续 1 轮，FR-011） */
  private secondaryRoundUsed: boolean = false;
  /** 本次登录已弹出的 2FA 轮次（login() 起点复位；弹出时自增） */
  private twoFactorRound: number = 0;
  /** 本次登录累积的警告码集合（login()/resetSessionState() 复位；addWarning 去重；
   *  所有返回给 UI 的 LoginResult 统一经 withLoginState 带出，T046） */
  private loginWarnings: string[] = [];
  /** 本次登录流程是否已完成信任登记+落盘决策（主 2FA 路径置位；
   *  防止二轮续链重复发起 saveFinger 消耗服务端名额，T049） */
  private trustDecisionResolved: boolean = false;
  /** 信任登记已缓存的决策结果（主 2FA 重试复用，不重复 POST SAVE_FINGER；
   *  login() 起点与 resetSessionState() 复位，T057） */
  private cachedTrustOutcome: TrustDeviceOutcome = TrustDeviceOutcome.NOT_ATTEMPTED;
  /** 本次登录流程凭证是否已落盘（避免主 2FA 重试重复写 ASSET；
   *  login() 起点与 resetSessionState() 复位，T057） */
  private credentialsPersisted: boolean = false;
  private http: HttpClient;

  constructor() {
    this.http = new HttpClient(new CookieManager());
  }

  setTwoFactorHandler(handler: TwoFactorHandler): void {
    this.twoFactorHandler = handler;
  }

  getCsrfToken(): string {
    return this.csrfToken;
  }

  getLastTrace(): string[] {
    return this.trace;
  }

  addTrace(msg: string): void {
    this.trace.push(msg);
  }

  /**
   * 会话瞬态复位（SessionManager 在退出登录 / 登录成功两处统一调用）：
   * 清 learn csrf 与 trace 等瞬态会话态，避免进程内"退出→再登录"残留上一会话状态；
   * 同时清理二轮 2FA 状态（阶段回主流程、续链机会与轮次复位，T007）。
   * 【边界】不清 Cookie（保持"退出不清 Cookies"的会话复用语义，FR-012）、
   * 不动 cachedCredentials / trustDevice（凭证信任策略由调用方处理）；
   * learn csrf 复位边界保持不变（仍在此处清空，login() 首步亦自行复位）。
   */
  resetSessionState(): void {
    this.csrfToken = '';
    this.trace = [];
    this.pendingStage = TwoFactorStage.MAIN;
    this.secondaryRoundUsed = false;
    this.twoFactorRound = 0;
    this.loginWarnings = [];
    this.trustDecisionResolved = false;
    this.cachedTrustOutcome = TrustDeviceOutcome.NOT_ATTEMPTED;
    this.credentialsPersisted = false;
  }

  /**
   * 追加本次登录的警告码（去重；T046）。
   * 替代直接 push 到某个 LoginResult.warnings——二轮 2FA/续链会新建结果对象，
   * 直接 push 会丢失主 2FA 阶段已产生的警告（如 trust_device_quota_full）。
   */
  private addWarning(code: string): void {
    if (this.loginWarnings.indexOf(code) < 0) {
      this.loginWarnings.push(code);
    }
  }

  /**
   * 把本次登录累积的警告集合与 2FA 轮次回填到结果（T046）。
   * 所有返回给 UI 的 LoginResult（TWO_FACTOR 与最终 SUCCESS/ERROR）统一经此方法带出，
   * 保证"主 2FA 名额满 + 后半段二轮 2FA"最终仍显示名额满警告。
   */
  private withLoginState(result: LoginResult): LoginResult {
    result.warnings = this.loginWarnings.slice();
    result.twoFactorRound = this.twoFactorRound;
    return result;
  }

  /**
   * 从 SecureStorage 恢复凭证到内存（hydrate）。
   * 【关键】fingerprint 复用已持久化值（服务器已信任的设备指纹）；
   * 若无则生成 32 位无横线 UUID（与 SessionManager.login 格式一致）。
   * 注意：仅恢复凭证，不执行 login()；建立会话需调 login()（见 SessionManager.tryAutoLogin）。
   */
  async hydrateCredentials(): Promise<boolean> {
    const creds: SecureCredentials | undefined = await SecureStorage.getCredentials();
    if (creds !== undefined) {
      const campusCreds: CampusCredentials = new CampusCredentials();
      campusCreds.studentId = creds.studentId;
      campusCreds.password = creds.password;
      // 复用已持久化的 fingerprint（与服务器信任的设备保持一致）；
      // 若无则生成 32 位无横线格式，与 SessionManager.login 保持一致
      if (creds.fingerprint.length > 0) {
        campusCreds.fingerprint = creds.fingerprint;
      } else {
        campusCreds.fingerprint = generateUUID().replace(/-/g, '');
      }
      this.cachedCredentials = campusCreds;
      return true;
    }
    return false;
  }

  /**
   * 登录（完整认证链路，见类头注释）。
   *
   * @param trustDevice 可选：是否信任此设备（统一信任决定语义，T007）。
   *        - true  → 2FA 通过后登记信任设备并落盘凭证（无 2FA 路径登录成功后写 ASSET）；
   *        - false → 不登记、不写（仅内存会话，应用退出/强杀自然失效）；
   *        - 缺省 → 沿用本实例上一次的设置（初始 true，既有调用行为不变）。
   *        该决定同步写入 this.trustDevice，同时约束 verify2FACode 续链。
   */
  async login(credentials: CampusCredentials, trustDevice?: boolean): Promise<LoginResult> {
    this.trace = [];
    this.addTrace('login_start');
    this.http.clearSession();
    // 复位上一会话的 learn csrf：logout() 现已不再调用 service.logout()，
    // 若不清这里，"退出登录→再次登录"会复用陈旧 csrfToken 导致课表/成绩 403
    // （现象：教务会话未打通 / SEMESTER 403 / FETCH_COURSES Invalid Token）
    this.csrfToken = '';

    if (trustDevice !== undefined) {
      this.trustDevice = trustDevice;
    }

    // 新登录流程：复位二轮 2FA 状态（阶段 / 续链机会 / 轮次）、
    // 本次登录警告累积与信任登记决策标记（T046/T049），
    // 以及信任登记缓存与凭证落盘标记（T057：同一登录流程至多一次 saveFinger / 一次落盘）
    this.pendingStage = TwoFactorStage.MAIN;
    this.secondaryRoundUsed = false;
    this.twoFactorRound = 0;
    this.loginWarnings = [];
    this.trustDecisionResolved = false;
    this.cachedTrustOutcome = TrustDeviceOutcome.NOT_ATTEMPTED;
    this.credentialsPersisted = false;

    this.cachedCredentials = credentials;

    let oauthPage: string = '';
    try {
      this.addTrace('warmup');
      const w1: HttpResponse = await this.http.get(WEBVPN_OAUTH_LOGIN_URL);
      Log.i('LearnAct',  'WARMUP code=%{public}d len=%{public}d', w1.statusCode, w1.body.length);

      this.addTrace('fetch_form');
      const formResp: HttpResponse = await this.http.get(WEBVPN_OAUTH_LOGIN_URL);
      oauthPage = formResp.body;
      Log.i('LearnAct',  'FORM code=%{public}d len=%{public}d has_sm2=%{public}s',
        formResp.statusCode, oauthPage.length, oauthPage.indexOf('sm2publicKey') >= 0);
      this.addTrace('form_len:' + oauthPage.length);
    } catch (e) {
      const result: LoginResult = new LoginResult();
      result.type = LoginResultType.ERROR;
      result.message = '无法连接校园网: ' + (e instanceof Error ? e.message : '网络不可达');
      result.trace = this.trace;
      return result;
    }

    if (oauthPage.indexOf('sm2publicKey') < 0) {
      const result: LoginResult = new LoginResult();
      result.type = LoginResultType.ERROR;
      result.message = '认证链异常（需清华校园网）；详细信息：' + oauthPage.substring(0, 80);
      result.trace = this.trace;
      return result;
    }

    const sm2Key: string = extractSm2PublicKey(oauthPage);
    this.addTrace('pk:' + sm2Key.length);
    const formAction: string = extractFormAction(oauthPage);
    Log.i('LearnAct',  'FORM_ACTION=%{public}s', formAction);
    const loginFormIdx: number = oauthPage.indexOf('sm2publicKey');
    if (loginFormIdx >= 0) {
      Log.i('LearnAct',  'SM2EL=%{public}s', oauthPage.substring(loginFormIdx - 20, loginFormIdx + 150));
    }
    // 日志脱敏（T059）：不再输出 AJAX1/2/3 页面脚本片段与 CSRF= 上下文片段

    if (sm2Key.length === 0) {
      const result: LoginResult = new LoginResult();
      result.type = LoginResultType.ERROR;
      result.message = '获取SM2公钥失败';
      result.trace = this.trace;
      return result;
    }

    const encryptedPw: string = await encryptPassword(credentials.password, sm2Key);
    if (encryptedPw.length === 0) {
      const result: LoginResult = new LoginResult();
      result.type = LoginResultType.ERROR;
      result.message = 'SM2加密失败';
      result.trace = this.trace;
      return result;
    }
    Log.i('LearnAct', 'SM2 len=%{public}d', encryptedPw.length);

    const formData: Record<string, string> = {
      'i_user': credentials.studentId,
      'i_pass': encryptedPw,
      'fingerPrint': credentials.fingerprint,
      'fingerGenPrint': '',
      'fingerGenPrint3': '',
      'i_captcha': '',
    };
    this.addTrace('post_id_login');

    let idResponse: string = '';
    try {
      const idResp: HttpResponse = await this.http.postForm(ID_LOGIN_URL, formData);
      idResponse = idResp.body;
    } catch (e) {
      const result: LoginResult = new LoginResult();
      result.type = LoginResultType.ERROR;
      result.message = '登录请求失败: ' + (e instanceof Error ? e.message : '未知错误');
      result.trace = this.trace;
      return result;
    }
    this.addTrace('id_resp:' + idResponse.length);
    Log.i('LearnAct',  'MAIN_POST len=%{public}d has_ok=%{public}s has_err=%{public}s',
      idResponse.length, idResponse.indexOf('登录成功') >= 0, idResponse.indexOf('出错了') >= 0);
    // 日志脱敏（T052）：callback 是一次性 SSO 地址，只输出长度，不输出前缀/完整地址
    const mainCb: string = extractFirstAnchorHref(idResponse);
    Log.i('LearnAct',  'MAIN_POST cb_len=%{public}d', mainCb.length);

    // 2FA 判定只认中文「二次认证」标记（FR-015，US5）：
    // 成功页脚本可能包含 /b/doubleAuth/login 地址字符串，URL 条件会误弹 2FA，已移除
    if (isTwoFactorRequiredPage(idResponse)) {
      this.twoFactorRound = 1;
      const result: LoginResult = new LoginResult();
      result.type = LoginResultType.TWO_FACTOR;
      result.message = '需要双因子认证';
      // twoFactorHint 不再硬编码中文（T060）：留空让 LoginPage.hintText
      // 回退 i18n login.twoFactorRequired，避免英文界面出现中文
      result.trace = this.trace;
      return this.withLoginState(result);
    }

    const errorMsg: string = extractMsgNote(idResponse);
    if (errorMsg.length > 0) {
      const result: LoginResult = new LoginResult();
      result.type = LoginResultType.ERROR;
      result.message = errorMsg;
      result.trace = this.trace;
      return result;
    }

    const redirectUrl: string = extractFirstAnchorHref(idResponse);
    if (redirectUrl.length > 0) {
      this.addTrace('following_redirect');
      const cbResp: HttpResponse = await this.http.get(redirectUrl);
      Log.i('LearnAct',  'MAIN_CB code=%{public}d len=%{public}d', cbResp.statusCode, cbResp.body.length);
    }

    const successResult: LoginResult = new LoginResult();
    successResult.type = LoginResultType.SUCCESS;
    successResult.message = '登录成功';
    successResult.trace = this.trace;

    // 后半段会话建立（info 门户漫游 + learn 激活）：
    // - roam/learn 内再次遇到二次认证 → 未续链过则返回 TWO_FACTOR 续链（最多 1 轮，FR-008/009/011）；
    // - roam/learn 普通失败不中断认证，但追加可读警告码（不再静默，FR-012）
    const finalResult: LoginResult = await this.establishCampusSessions(successResult);

    // 凭证落盘（T049）：不在 establishCampusSessions 之前落盘——
    // - 最终 SUCCESS 且勾选信任 → 落盘（主登录无 2FA 不发起信任登记，FR-007，落盘只由信任开关决定）；
    // - 返回 TWO_FACTOR（后半段首次遇 2FA）→ 暂不落盘，由续链（resumeRoamStage/resumeLearnStage）
    //   在信任登记成功后落盘；
    // - 未勾选信任 → 不落盘（仅内存会话，应用退出/强杀自然失效）。
    if (finalResult.type === LoginResultType.SUCCESS) {
      if (this.trustDevice) {
        await SecureStorage.saveCredentials(credentials.studentId, credentials.password, credentials.fingerprint);
        this.addTrace('cred_persisted');
      } else {
        this.addTrace('cred_persist_skipped_untrusted');
      }
    }
    return this.withLoginState(finalResult);
  }

  /**
   * 后半段会话建立（info 门户漫游 + learn 激活），login() 与 verify2FACode() 共用：
   * - roam/learn 内再次出现二次认证（SecondaryTwoFactorError）→ 未续链过则返回
   *   TWO_FACTOR（携带阶段提示码与轮次）；已续链过则追加 two_factor_reappeared 警告
   *   并返回成功（FR-011/FR-012，不再无限弹窗）；
   * - roam/learn 普通失败不中断认证，分别追加 info_roam_unavailable / learn_unavailable
   *   警告码（由 UI 映射可读提示，不再静默返回无数据）。
   */
  private async establishCampusSessions(successResult: LoginResult): Promise<LoginResult> {
    const creds: CampusCredentials | undefined = this.cachedCredentials;
    if (creds === undefined) {
      return this.withLoginState(successResult);
    }
    try {
      await this.roamIdPolicy(creds, INFO_PORTAL_YYFWID);
      this.addTrace('info_roam_ok');
    } catch (e) {
      if (e instanceof SecondaryTwoFactorError) {
        return this.handleSecondaryTwoFactor(e.stage, successResult);
      }
      this.addTrace('info_roam_fail:' + (e instanceof Error ? e.message : ''));
      Log.i('LearnAct', 'INFO_ROAM fail: %{public}s', e instanceof Error ? e.message : '');
      this.addWarning(WARN_INFO_ROAM_UNAVAILABLE);
    }
    return await this.establishLearnSession(successResult);
  }

  /** learn 激活 + 失败/二轮 2FA 处理（roam 完成后与登录成功路径共用） */
  private async establishLearnSession(successResult: LoginResult): Promise<LoginResult> {
    const creds: CampusCredentials | undefined = this.cachedCredentials;
    if (creds === undefined) {
      return this.withLoginState(successResult);
    }
    this.addTrace('activating_learn');
    try {
      await this.activateLearnWithRetry(creds);
      this.addTrace('learn_activated');
    } catch (e) {
      if (e instanceof SecondaryTwoFactorError) {
        return this.handleSecondaryTwoFactor(e.stage, successResult);
      }
      // learn 激活失败不再静默：已在 activateLearnWithRetry 内重试一次并留痕，
      // 这里补最终失败日志 + 警告码，避免"登录成功但学习链路不可用"无感知
      const learnErrMsg: string = e instanceof Error ? e.message : '';
      this.addTrace('learn_fail:' + learnErrMsg);
      Log.i('LearnAct', 'LEARN_ACTIVATE final_fail (learn APIs unavailable): %{public}s', learnErrMsg);
      this.addWarning(WARN_LEARN_UNAVAILABLE);
    }
    return this.withLoginState(successResult);
  }

  /**
   * 后半段再次出现二次认证的统一处理（T019/T020/T023）：
   * - 未续链过：进入二轮 2FA（置 pendingStage / secondaryRoundUsed，返回 TWO_FACTOR
   *   + hintCode + twoFactorRound）；保留 cachedCredentials 与信任决定供续链复用；
   *   结果经 withLoginState 带出主 2FA 阶段已累积的警告（T046）；
   * - 已续链过（同一登录流程已续 1 轮）：不再弹窗，追加 two_factor_reappeared
   *   警告并返回成功结果（FR-011/FR-012）。
   * 服务层不写新的用户可见中文文案（T047）：提示经 hintCode 由 UI 映射 i18n。
   */
  private handleSecondaryTwoFactor(stage: TwoFactorStage, successResult: LoginResult): LoginResult {
    this.addTrace(stage === TwoFactorStage.LEARN ? '2fa_secondary_learn' : '2fa_secondary_roam');
    if (!this.secondaryRoundUsed) {
      this.secondaryRoundUsed = true;
      this.pendingStage = stage;
      this.twoFactorRound += 1;
      const result: LoginResult = new LoginResult();
      result.type = LoginResultType.TWO_FACTOR;
      result.hintCode = stage === TwoFactorStage.LEARN ? HINT_SECONDARY_LEARN : HINT_SECONDARY_ROAM;
      result.trace = this.trace;
      return this.withLoginState(result);
    }
    this.addTrace('2fa_round_exhausted');
    Log.i('LearnAct', '2FA_ROUND_EXHAUSTED stage=%{public}s', stage);
    this.addWarning(WARN_TWO_FACTOR_REAPPEARED);
    return this.withLoginState(successResult);
  }

  /**
   * 门户漫游（roamIdPolicy）：为目标 yyfwid 重新走一遍 ID 登录，建立该子系统会话。
   * 用于 info 门户（INFO_PORTAL_YYFWID，校园通用门户）等。
   * 步骤：取表单+SM2 → POST ID_LOGIN_URL → finishRoamCompletion（提取 callback
   * → wrapWebVPNUrl → follow lbredirect）。
   * 遇二次认证页（中文标记，FR-015）抛 SecondaryTwoFactorError(ROAM)：
   * 前台登录链由 login()/verify2FACode() 后半段捕获转二轮 2FA 续链（最多 1 轮）；
   * 后台会话恢复（withSessionRecovery）路径按恢复失败处理（plan R11）。
   */
  private async roamIdPolicy(credentials: CampusCredentials, payload: string): Promise<void> {
    let response: string = '';
    for (let i: number = 0; i < 2; i++) {
      const formHtml: string = await this.http.get(ID_BASE_URL + payload).then((r: HttpResponse) => r.body);
      const pk: string = extractSm2PublicKey(formHtml);
      if (pk.length === 0) {
        throw new Error('roam: no sm2 key');
      }
      const epw: string = await encryptPassword(credentials.password, pk);
      const fd: Record<string, string> = {
        'i_user': credentials.studentId,
        'i_pass': epw,
        'fingerPrint': credentials.fingerprint,
        'fingerGenPrint': '',
        'fingerGenPrint3': '',
        'i_captcha': '',
      };
      response = await this.http.postForm(ID_LOGIN_URL, fd).then((r: HttpResponse) => r.body);
      if (isTwoFactorRequiredPage(response)) {
        throw new SecondaryTwoFactorError(TwoFactorStage.ROAM);
      }
      if (response.indexOf(LOGIN_SUCCESS_MARK) >= 0) {
        break;
      }
    }
    if (response.indexOf(LOGIN_SUCCESS_MARK) < 0) {
      throw new Error('roam: login failed');
    }
    await this.finishRoamCompletion(payload, response);
  }

  /**
   * 从 roam 登录成功页完成漫游（T016，可复用完成步骤）：
   * 提取 callback → wrapWebVPNUrl → follow lbredirect。
   * 正常路径（roamIdPolicy）与二轮 2FA 续链（resumeRoamStage）共用；
   * 不重新执行完整登录（callback/SSO ticket 只能消费一次，plan R4）。
   */
  private async finishRoamCompletion(payload: string, loginHtml: string): Promise<void> {
    const callbackHref: string = extractFirstAnchorHref(loginHtml);
    if (callbackHref.length === 0) {
      throw new Error('roam: no callback');
    }
    const wrapped: string = wrapWebVPNUrl(callbackHref);
    const lbResp: HttpResponse = await this.http.get(wrapped);
    Log.i('LearnAct', 'ROAM_LB code=%{public}d len=%{public}d has_sm2=%{public}s payload_len=%{public}d',
      lbResp.statusCode, lbResp.body.length, lbResp.body.indexOf('sm2publicKey') >= 0, payload.length);
  }

  /**
   * learn 激活（失败重试一次 + 可读日志）：
   * 之前 login()/verify2FACode() 内激活失败被静默吞掉，进程内"退出→重登"后
   * 学习链路可能未重新激活且无任何感知（学习页始终无数据）。现失败先重试一次，
   * 仍失败抛出（调用方记录最终日志并在结果 message 标注"learn未激活"）。
   */
  private async activateLearnWithRetry(credentials: CampusCredentials): Promise<void> {
    let lastErrMsg: string = '';
    for (let attempt: number = 1; attempt <= 2; attempt++) {
      try {
        await this.activateLearnSession(credentials);
        if (attempt > 1) {
          this.addTrace('learn_retry_ok');
          Log.i('LearnAct', 'LEARN_ACTIVATE retry_ok');
        }
        return;
      } catch (e) {
        if (e instanceof SecondaryTwoFactorError) {
          // 二次认证不重试：立即上抛，交由 login()/verify2FACode() 后半段转二轮 2FA 续链（T018）
          throw e;
        }
        lastErrMsg = e instanceof Error ? e.message : String(e);
        this.addTrace('learn_fail_' + String(attempt) + ':' + lastErrMsg);
        Log.i('LearnAct', 'LEARN_ACTIVATE attempt=%{public}d fail: %{public}s', attempt, lastErrMsg);
      }
    }
    throw new Error(lastErrMsg);
  }

  /**
   * learn 域激活（建立 learn.tsinghua.edu.cn 会话并取 _csrf）。
   *
   * 步骤（对齐原项目 activateLearn）：
   *   1. GET  ID_BASE_URL + LEARN_LOGIN_YYFWID  取 learn 登录表单 + SM2 公钥
   *   2. POST ID_LOGIN_URL                      learn yyfwid 的 ID 登录
   *      - 含二次认证（中文标记，FR-015）→ 抛 SecondaryTwoFactorError(LEARN)（T018）
   *      - 含 LOGIN_SUCCESS_MARK → finishLearnActivation 完成后半段
   *   3. finishLearnActivation：提取 ID 登录下发的 callback（含 ticket）→ 跟随该 learn 回调 → 学生首页 → _csrf
   *
   * 注意：learn 激活返回的「登录成功页」内嵌 doubleauth JS，易被误判为 2FA 页，
   *       必须用中文「二次认证」标记（isTwoFactorRequiredPage）而非 URL 路径判定。
   */
  private async activateLearnSession(credentials: CampusCredentials): Promise<void> {
    let response: string = '';
    // 日志脱敏（T059）：fingerprint 只输出长度，不输出前缀
    Log.i('LearnAct',  'LEARN_FP len=%{public}d', credentials.fingerprint.length);
    for (let i: number = 0; i < 2; i++) {
      const formUrl: string = ID_BASE_URL + LEARN_LOGIN_YYFWID;
      const formHtml: string = await this.http.get(formUrl).then((r: HttpResponse) => r.body);
      Log.i('LearnAct',  'form_len=%{public}d has_sm2=%{public}s', formHtml.length, formHtml.indexOf('sm2publicKey') >= 0);

      const pk: string = extractSm2PublicKey(formHtml);
      if (pk.length === 0) {
        throw new Error('learn: missing sm2publicKey;len=' + formHtml.length);
      }

      const epw: string = await encryptPassword(credentials.password, pk);
      if (epw.length === 0) {
        throw new Error('learn encrypt failed');
      }

      const fd: Record<string, string> = {
        'i_user': credentials.studentId,
        'i_pass': epw,
        'fingerPrint': credentials.fingerprint,
        'fingerGenPrint': '',
        'fingerGenPrint3': '',
        'i_captcha': '',
      };

      const respObj: HttpResponse = await this.http.postForm(ID_LOGIN_URL, fd);
      response = respObj.body;
      const has2fa: boolean = isTwoFactorRequiredPage(response);
      const hasSuccess: boolean = response.indexOf(LOGIN_SUCCESS_MARK) >= 0;
      Log.i('LearnAct',  'LEARN_POST len=%{public}d has_2fa=%{public}s has_success=%{public}s',
        response.length, has2fa, hasSuccess);
      if (has2fa) {
        throw new SecondaryTwoFactorError(TwoFactorStage.LEARN);
      }
      if (hasSuccess) {
        break;
      }
    }

    if (response.indexOf(LOGIN_SUCCESS_MARK) < 0) {
      throw new Error('learn: id login failed;len=' + response.length);
    }

    await this.finishLearnActivation(response);
  }

  /**
   * 从 learn 登录成功页完成激活（T017，可复用完成步骤）：
   * 提取 ID 登录成功页下发的 learn 回调地址，使用其中的 ticket 跟随回调（建立 learn 域会话）→ 学生首页 → _csrf。
   * 注意：回调路径由上游决定（2026-12 实测为 /f/j_spring_security_thauth_roaming_entry；
   * 旧实现硬编码 /b/... 会得到 403 错误页），不能丢弃 callbackUrl 再自行拼旧路径。
   * 正常路径（activateLearnSession）与二轮 2FA 续链（resumeLearnStage）共用；
   * 不重新执行完整登录（ticket 只能消费一次，plan R4）。
   */
  private async finishLearnActivation(loginHtml: string): Promise<void> {
    // 提取 ID 登录成功页下发的 learn 回调地址；只跟随 learn 域名下带 ticket 的回调（防开放重定向/凭据外带）
    const callbackUrl: string = resolveLearnRoamCallback(loginHtml);
    if (callbackUrl.length === 0) {
      throw new Error('learn: invalid callback href');
    }
    const tm: RegExpExecArray | null = /[?&]ticket=([^&#]+)/.exec(callbackUrl);
    const ticket: string = tm !== null && tm.length >= 2 ? tm[1] : '';
    if (ticket.length === 0) {
      throw new Error('learn: no ticket in callback');
    }
    Log.i('LearnAct',  'LEARN_TICKET len=%{public}d', ticket.length);

    // 跟随 ID 登录下发的一次性回调（路径上游可能变动，如 /b/ → /f/）；不重复消费。
    const roamResp: HttpResponse = await this.http.get(callbackUrl);
    Log.i('LearnAct',  'LEARN_ROAM code=%{public}d len=%{public}d', roamResp.statusCode, roamResp.body.length);
    if (roamResp.statusCode !== 200) {
      throw new Error('learn: roam HTTP ' + roamResp.statusCode);
    }

    // 学生首页提取 _csrf
    const homeHtml: string = await this.http.get(LEARN_STUDENT_HOME).then((r: HttpResponse) => r.body);
    Log.i('LearnAct',  'LEARN_HOME len=%{public}d', homeHtml.length);
    const csrfPattern: RegExp = new RegExp('&_csrf=(\\S+?)["\'&]', 'g');
    let csrfFound: string = '';
    const m = csrfPattern.exec(homeHtml);
    if (m !== null && m.length >= 2) {
      csrfFound = m[1];
    }
    if (csrfFound.length > 0) {
      this.csrfToken = csrfFound;
      Log.i('LearnAct',  'LEARN_CSRF ok len=%{public}d', csrfFound.length);
      return;
    }
    throw new Error('learn: no _csrf in student home;len=' + homeHtml.length);
  }

  // ============================================================
  // 会话恢复兜底（对齐原项目 withSessionRecovery + ensureFullReLogin）
  // ============================================================

  /**
   * 取可用于漫游/重登录的凭证：优先内存缓存，其次 SecureStorage hydrate。
   * 都没有则抛"未登录"（调用方决定如何向用户呈现）。
   */
  async getRoamCredentials(): Promise<CampusCredentials> {
    if (this.cachedCredentials !== undefined) {
      return this.cachedCredentials;
    }
    const ok: boolean = await this.hydrateCredentials();
    if (ok && this.cachedCredentials !== undefined) {
      return this.cachedCredentials;
    }
    throw new Error('未登录，无法访问校园服务');
  }

  /**
   * 子系统 id-roam（对齐原项目 roam("id", payload)：宿舍电费等子系统）。
   * 取凭证 → roamIdPolicy（GET ID 表单 + SM2 → POST id_login_check → follow lbredirect）；
   * 凭证缺失时抛"未登录"。
   */
  async roamIdSubsystem(payload: string): Promise<void> {
    const creds: CampusCredentials = await this.getRoamCredentials();
    await this.roamIdPolicy(creds, payload);
  }

  /**
   * 研读间子系统登录（对齐原项目 tsinghuaAuth.ts cabLogin，L819–884）：
   *   ① 请求研读间"认证地址"接口（响应为 JSON 取 data 地址字段；纯地址文本兼容）
   *   ② 地址非 WebVPN 域 → 等价前缀替换（研读间根地址 → WebVPN 前缀）
   *   ③ resolveFinalUrl 跟随重定向取最终地址
   *   ④ 解析 /login/form/<标识>（保留 ?/# 之后完整尾串；缺失抛可读错误）
   *   ⑤ roamIdSubsystem(标识) 建立子系统会话（复用既有 id 漫游）
   *   ⑥ 请求"用户信息"接口校验：业务码 0 且 pid 与当前登录学号一致
   * 失败抛可读错误（调用方决定呈现与恢复）。
   */
  async cabLogin(): Promise<void> {
    const credentials: CampusCredentials = await this.getRoamCredentials();

    // ① 动态认证地址（{"code":0,"data":"https://cab..."}；少数环境为纯地址文本）
    const rawResp: HttpResponse = await this.http.get(CAB_QUERY_AUTH_ADDRESS_URL);
    const raw: string = rawResp.body.trim();
    let authAddress: string = raw;
    try {
      const parsed: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
      const codeVal: Object | undefined = parsed['code'];
      if (codeVal !== undefined && Number(codeVal) !== 0) {
        const msgVal: Object | undefined = parsed['message'];
        const msg: string = msgVal !== undefined && msgVal !== null ? String(msgVal) : '';
        throw new Error(msg.length > 0 ? msg : '获取研读间认证地址失败');
      }
      const dataVal: Object | undefined = parsed['data'];
      if (typeof dataVal === 'string' && dataVal.length > 0) {
        authAddress = dataVal.trim();
      }
    } catch (e) {
      if (e instanceof SyntaxError) {
        // 非 JSON：视为纯地址文本（对齐参考兼容分支）
        authAddress = raw;
      } else {
        // arkts-limited-throw：catch 参数为任意类型，需归一为 Error 再抛
        throw e instanceof Error ? e : new Error(String(e));
      }
    }
    // 日志脱敏（T059）：认证地址只输出长度，不输出地址前缀
    Log.i('LearnAct', 'CAB_AUTH_ADDRESS len=%{public}d', authAddress.length);

    // ② 非 WebVPN 域 → 等价前缀替换（cab.lib 根地址 → WebVPN 前缀）
    const wrapped: string = authAddress.indexOf('webvpn.tsinghua.edu.cn') >= 0
      ? authAddress
      : authAddress.replace(CAB_LIB_ROOT, CAB_ROOM_BOOKING_ROOT);

    // ③ 跟随重定向取最终地址（等价 XHR responseURL）
    const loginUrl: string = await this.http.resolveFinalUrl(wrapped);

    // ④ 解析 /login/form/<标识>——保留 ?/# 之后完整尾串（截断会让会话失效）
    const payloadMatch: RegExpExecArray | null = /\/login\/form\/(.+)$/.exec(loginUrl);
    if (payloadMatch === null || payloadMatch.length < 2 || payloadMatch[1].length === 0) {
      throw new Error('未解析到研读间登录标识（最终地址: '
        + (loginUrl.length > 0 ? loginUrl : '(空)') + '）');
    }
    const payload: string = payloadMatch[1];
    Log.i('LearnAct', 'CAB_PAYLOAD len=%{public}d', payload.length);

    // ⑤ 复用既有 id 漫游建立子系统会话
    await this.roamIdSubsystem(payload);

    // ⑥ 用户信息校验：业务码 0 且 pid 与当前学号一致（否则后续接口会报"用户未登录"）
    const userInfoResp: HttpResponse = await this.http.get(CAB_USER_INFO_URL);
    const userInfoText: string = userInfoResp.body;
    let userInfo: Record<string, Object>;
    try {
      userInfo = JSON.parse(userInfoText) as Record<string, Object>;
    } catch (e) {
      throw new Error('研读间用户信息响应非 JSON: ' + userInfoText.substring(0, 80));
    }
    const uiCodeVal: Object | undefined = userInfo['code'];
    if (uiCodeVal === undefined || Number(uiCodeVal) !== 0) {
      const msgVal: Object | undefined = userInfo['message'];
      const msg: string = msgVal !== undefined && msgVal !== null ? String(msgVal) : '';
      throw new Error(msg.length > 0 ? msg : '研读间用户信息校验失败');
    }
    let pid: string = '';
    const dataVal: Object | undefined = userInfo['data'];
    if (dataVal !== undefined && dataVal !== null && typeof dataVal === 'object' && !Array.isArray(dataVal)) {
      const dataRec: Record<string, Object> = dataVal as Record<string, Object>;
      const pidVal: Object | undefined = dataRec['pid'];
      pid = pidVal !== undefined && pidVal !== null ? String(pidVal) : '';
    }
    if (pid !== credentials.studentId) {
      throw new Error('研读间登录账号与当前账号不一致');
    }
    Log.i('LearnAct', 'CAB_LOGIN ok');
  }

  /**
   * 校园卡漫游（对齐原项目 roamCardPolicy = roam(helper, "card", payload)）。
   * 与 roamIdSubsystem 的区别：callback 直接访问，不包 WebVPN lbredirect——
   * card.tsinghua.edu.cn 的 cookie 需要落到正确域名。
   * 返回 callback 页面 HTML（调用方通常忽略）。
   */
  async roamCardPolicy(credentials: CampusCredentials, payload: string): Promise<string> {
    let response: string = '';
    for (let i: number = 0; i < 2; i++) {
      const formHtml: string = await this.http.get(ID_BASE_URL + payload).then((r: HttpResponse) => r.body);
      const pk: string = extractSm2PublicKey(formHtml);
      if (pk.length === 0) {
        throw new Error(`roamCard(${payload}): missing sm2publicKey (form len=${formHtml.length})`);
      }
      const epw: string = await encryptPassword(credentials.password, pk);
      const fd: Record<string, string> = {
        'i_user': credentials.studentId,
        'i_pass': epw,
        'fingerPrint': credentials.fingerprint,
        'fingerGenPrint': '',
        'fingerGenPrint3': '',
        'i_captcha': '',
      };
      response = await this.http.postForm(ID_LOGIN_URL, fd).then((r: HttpResponse) => r.body);
      if (isTwoFactorRequiredPage(response)) {
        // 同 roamIdPolicy：抛类型化二次认证错误（T018）；
        // 校园卡漫游仅发生在数据服务（withSessionRecovery）内，按恢复失败处理，不注入二轮 2FA
        throw new SecondaryTwoFactorError(TwoFactorStage.ROAM);
      }
      if (response.indexOf(LOGIN_SUCCESS_MARK) >= 0) {
        break;
      }
    }
    if (response.indexOf(LOGIN_SUCCESS_MARK) < 0) {
      throw new Error(`roamCard(${payload}): login failed`);
    }
    const callbackHref: string = extractFirstAnchorHref(response);
    if (callbackHref.length === 0) {
      throw new Error(`roamCard(${payload}): no callback href`);
    }
    const cbResp: HttpResponse = await this.http.get(callbackHref);
    Log.i('LearnAct', 'CARD_CB code=%{public}d len=%{public}d', cbResp.statusCode, cbResp.body.length);
    return cbResp.body;
  }

  /**
   * 两层会话兜底（原项目 withSessionRecovery，语义逐行对齐）：
   *   1. 直跑 operation
   *   2. 失败 → onReroam（默认重新漫游 info 门户）→ 重跑 operation
   *   3. 还失败 → 完整重新 login()（清 cookies / 走完整 OAuth 链）→ onReroam → 重跑 operation
   *   4. 全失败 → 抛第一次的 originalError
   *
   * @param onReroam 恢复阶段的子系统 roam；不传则默认重新漫游 info 门户
   * @param label    trace 标签（如 'campus-news'）
   */
  async withSessionRecovery<T>(operation: () => Promise<T>, onReroam?: () => Promise<void>, label: string = 'op'): Promise<T> {
    let firstError: Error | undefined = undefined;
    try {
      return await operation();
    } catch (e) {
      firstError = e instanceof Error ? e : new Error(String(e));
      this.addTrace(label + '-fail-1: ' + firstError.message.substring(0, 40));
    }

    const creds: CampusCredentials = new CampusCredentials();
    try {
      const hydrated: CampusCredentials = await this.getRoamCredentials();
      creds.studentId = hydrated.studentId;
      creds.password = hydrated.password;
      creds.fingerprint = hydrated.fingerprint;
    } catch (e) {
      throw firstError;
    }

    const reroam: () => Promise<void> = onReroam !== undefined
      ? onReroam
      : async (): Promise<void> => {
          await this.roamIdPolicy(creds, INFO_PORTAL_YYFWID);
        };

    // Layer 1: 重新激活子系统 session
    try {
      await reroam();
      this.addTrace(label + '-reroam');
      return await operation();
    } catch (e) {
      this.addTrace(label + '-fail-2: ' + (e instanceof Error ? e.message.substring(0, 40) : String(e)));
    }

    // Layer 2: 完整重登录 → 重新 roam → 重试
    try {
      await this.ensureFullReLogin(creds);
      this.addTrace(label + '-relogin');
      await reroam();
      this.addTrace(label + '-reroam-2');
      return await operation();
    } catch (e) {
      this.addTrace(label + '-fail-3: ' + (e instanceof Error ? e.message.substring(0, 40) : String(e)));
      throw firstError;
    }
  }

  /** 完整重登录；同一时刻只允许一个并发的 login Promise，避免多个操作同时失败时挤兑 */
  private async ensureFullReLogin(credentials: CampusCredentials): Promise<void> {
    if (this.reloginInflight !== undefined) {
      try {
        await this.reloginInflight;
        return;
      } catch (e) {
        this.reloginInflight = undefined;
      }
    }
    const inflight: Promise<void> = this.doFullReLogin(credentials);
    this.reloginInflight = inflight;
    await inflight;
  }

  private async doFullReLogin(credentials: CampusCredentials): Promise<void> {
    try {
      const result: LoginResult = await this.login(credentials);
      if (result.type !== LoginResultType.SUCCESS) {
        throw new Error('完整重登录失败：' + result.message);
      }
    } finally {
      this.reloginInflight = undefined;
    }
  }

  async send2FACode(method: string): Promise<boolean> {
    this.addTrace('sending_2fa:' + method);
    // 记录当前方式（T033）：供未显式传参的 verify2FACode 兼容路径使用；
    // 验证动作的最终来源是验证入参或当前方式（FR-014），显式入参优先，
    // 此处记录不得覆盖验证时显式传入的方式
    this.twoFactorMethod = method;
    const formData: Record<string, string> = {
      'action': 'SEND_CODE',
      'type': method,
    };
    try {
      const resp: HttpResponse = await this.http.postForm(DOUBLE_AUTH_URL, formData);
      const body: string = resp.body;
      if (body.indexOf('success') >= 0) {
        this.addTrace('2fa_sent_ok');
        return true;
      }
      this.addTrace('2fa_sent_fail:' + body.substring(0, 40));
      return false;
    } catch (e) {
      this.addTrace('2fa_send_exception');
      return false;
    }
  }

  /**
   * 二次认证验证码校验（主登录 2FA 与二轮续链均由 UI 调用）。
   *
   * 主 2FA（pendingStage === MAIN）：
   *   POST DOUBLE_AUTH_URL（动作由 resolveTwoFactorAction 按方式决定，FR-013）
   *   → 信任设备登记（仅勾选信任；须在 follow redirectUrl 之前，FR-006）
   *   → 凭证落盘（仅勾选信任且登记成功，FR-005）
   *   → follow redirectUrl → follow callback → establishCampusSessions（roam + learn）。
   * 二轮续链（pendingStage === ROAM/LEARN）：
   *   验证成功后从验证响应的重定向地址继续对应后半段（plan R4，不重跑完整登录）。
   *
   * @param method 可选：本次验证方式（wechat/mobile/totp）。存在时写入 twoFactorMethod
   *        （显式入参优先，FR-014）；省略时沿用当前方式（既有调用兼容）。
   *        twoFactorMethod 的历史来源是 send2FACode 的记录，但不得覆盖验证时显式传入的方式。
   */
  async verify2FACode(code: string, method?: string): Promise<LoginResult> {
    if (method !== undefined && method.length > 0) {
      this.twoFactorMethod = method;
    }
    this.addTrace('verifying_2fa:' + this.pendingStage);
    const action: string = resolveTwoFactorAction(this.twoFactorMethod);
    const formData: Record<string, string> = {
      'action': action,
      'type': this.twoFactorMethod,
      'vericode': code,
    };
    try {
      const resp: HttpResponse = await this.http.postForm(DOUBLE_AUTH_URL, formData);
      const body: string = resp.body;
      this.addTrace('2fa_resp:' + body.length);

      // 响应解析替代子串匹配（T031）：失败消息、缺重定向地址分别归类
      const outcome: TwoFactorVerifyOutcome = parseTwoFactorVerifyResponse(body);
      if (outcome.status === TwoFactorVerifyStatus.FAILED) {
        Log.i('LearnAct', '2FA_VERIFY len=%{public}d outcome=fail', body.length);
        // 验证码本身失败：可重试 ERROR（停留 2FA 视图）；错误码由 UI 映射 i18n（T047）
        const result: LoginResult = this.buildVerifyErrorResult(ERR_TWO_FACTOR_REJECTED, outcome.message);
        return this.withLoginState(result);
      }
      Log.i('LearnAct', '2FA_VERIFY len=%{public}d outcome=%{public}s stage=%{public}s',
        body.length, outcome.status, this.pendingStage);

      // ===== 二轮续链：从验证响应的重定向地址继续对应后半段 =====
      if (this.pendingStage === TwoFactorStage.ROAM) {
        return await this.resumeRoamStage(outcome);
      }
      if (this.pendingStage === TwoFactorStage.LEARN) {
        return await this.resumeLearnStage(outcome);
      }

      // ===== 主 2FA 验证成功（pendingStage === MAIN）=====
      // 缺重定向地址：无法继续建立会话，立即返回 ERROR（T050）——
      // 不得继续信任登记 / 凭证落盘 / establishCampusSessions
      if (outcome.status === TwoFactorVerifyStatus.MISSING_REDIRECT) {
        this.addTrace('2fa_redirect_missing');
        Log.i('LearnAct', '2FA_VERIFY outcome=missing_redirect');
        return this.withLoginState(this.buildVerifyErrorResult(ERR_TWO_FACTOR_REDIRECT_MISSING, ''));
      }

      // 1. 信任设备登记：仅勾选信任时发起 SAVE_FINGER（FR-001/FR-006）；
      //    未勾选跳过并记录（零请求、零名额消耗，US6）；不中断认证。
      //    顺序保持在 follow redirectUrl 之前（T049：saveFinger 在 follow 之前，成功才落盘）。
      //    重试验证复用首次决策的缓存结果，不重复 POST SAVE_FINGER——
      //    同一登录流程至多一次 saveFinger（T057）
      if (!this.trustDecisionResolved) {
        this.cachedTrustOutcome = await this.registerTrustedDevice();
        // 本次登录流程的信任登记+落盘决策已完成：重试/二轮续链不再重复发起 saveFinger（T049/T057）
        this.trustDecisionResolved = true;
      }
      const trustOutcome: TrustDeviceOutcome = this.cachedTrustOutcome;
      const trustRegistered: boolean = trustOutcome === TrustDeviceOutcome.SUCCESS;

      // 2. follow redirectUrl（解析出的重定向地址）→ 登录成功页 → callback
      //    （缺重定向地址已在上方提前返回，此处 outcome 必为 SUCCESS）
      this.addTrace('2fa_following_redirect');
      const redirectResp: HttpResponse = await this.http.get(ID_HOST_URL + outcome.redirectUrl);
      const redirectHtml: string = redirectResp.body;
      Log.i('LearnAct', '2FA_REDIRECT len=%{public}d has_ok=%{public}s',
        redirectHtml.length, redirectHtml.indexOf('登录成功') >= 0);
      const callbackUrl: string = extractFirstAnchorHref(redirectHtml);
      Log.i('LearnAct', '2FA_CALLBACK len=%{public}d', callbackUrl.length);
      if (callbackUrl.length > 0) {
        this.addTrace('2fa_following_callback');
        const cbResp: HttpResponse = await this.http.get(callbackUrl);
        Log.i('LearnAct', '2FA_CB_RESP code=%{public}d len=%{public}d', cbResp.statusCode, cbResp.body.length);
      } else {
        this.addTrace('2fa_no_callback');
      }

      // 3. 凭证落盘：仅勾选信任且登记成功（FR-005）；登记失败不写任何凭证残留（US2）；
      //    已落盘则不重复写 ASSET（主 2FA 重试场景，T057）
      if (this.cachedCredentials !== undefined) {
        if (this.trustDevice && trustRegistered && !this.credentialsPersisted) {
          await SecureStorage.saveCredentials(
            this.cachedCredentials.studentId,
            this.cachedCredentials.password,
            this.cachedCredentials.fingerprint
          );
          this.credentialsPersisted = true;
          this.addTrace('cred_persisted');
        } else if (this.trustDevice && trustRegistered) {
          this.addTrace('cred_persist_already_done');
        } else if (this.trustDevice) {
          // 勾选信任但登记未成功（名额满/失败/缺凭证）→ 不落盘
          this.addTrace('cred_persist_skipped_trust_failed');
        } else {
          this.addTrace('cred_persist_skipped_untrusted_2fa');
        }
      }

      // 4. 后半段会话建立（roam + learn；二次认证续链由 establishCampusSessions 统一处理）。
      //    返回 TWO_FACTOR（后半段 2FA）时保留 cachedCredentials 与本次信任决定（T020）；
      //    警告经 addWarning 累积，由 withLoginState 带出（T046）
      const successResult: LoginResult = new LoginResult();
      successResult.type = LoginResultType.SUCCESS;
      successResult.message = '认证成功';
      if (trustOutcome === TrustDeviceOutcome.QUOTA_FULL) {
        this.addWarning(WARN_TRUST_DEVICE_QUOTA_FULL);
      } else if (trustOutcome === TrustDeviceOutcome.FAILED) {
        this.addWarning(WARN_TRUST_DEVICE_FAILED);
      }
      successResult.trace = this.trace;
      return await this.establishCampusSessions(successResult);
    } catch (e) {
      const result: LoginResult = new LoginResult();
      result.type = LoginResultType.ERROR;
      result.message = '验证失败: ' + (e instanceof Error ? e.message : '');
      result.trace = this.trace;
      return this.withLoginState(result);
    }
  }

  /**
   * 信任设备登记（saveFinger，FR-001/FR-002/FR-003/FR-006）：
   * - 仅勾选信任（trustDevice）时发起 SAVE_FINGER 请求；未勾选 → NOT_ATTEMPTED
   *   （零请求、零名额消耗，US6）；缺少凭证同样 NOT_ATTEMPTED；
   * - 响应用 classifyTrustDeviceResponse 分类：仅服务端明确成功记 trust_device_ok；
   * - 非成功按分类记录追踪（quota_full / parse_error / failed / http_error，T011）；
   * - HTTP 异常、非 JSON、result !== 'success' 三种情况均被归类且不抛出、
   *   不改变登录结果类型（FR-003，T015）；
   * - 日志只输出结果与分类，不输出响应体或敏感数据（FR-018）。
   */
  private async registerTrustedDevice(): Promise<TrustDeviceOutcome> {
    if (!this.trustDevice) {
      this.addTrace('trust_device_skipped_untrusted');
      return TrustDeviceOutcome.NOT_ATTEMPTED;
    }
    if (this.cachedCredentials === undefined) {
      this.addTrace('trust_device_skipped_no_credentials');
      return TrustDeviceOutcome.NOT_ATTEMPTED;
    }
    let rawBody: string = '';
    try {
      const saveFinger: Record<string, string> = {
        'fingerprint': this.cachedCredentials.fingerprint,
        'deviceName': 'CampusOS',
        'radioVal': '是',
      };
      const sfResp: HttpResponse = await this.http.postForm(SAVE_FINGER_URL, saveFinger);
      rawBody = sfResp.body;
    } catch (e) {
      this.addTrace('trust_device_fail:http_error');
      Log.i('LearnAct', 'SAVE_FINGER outcome=fail category=http_error');
      return TrustDeviceOutcome.FAILED;
    }
    const outcome: TrustDeviceOutcome = classifyTrustDeviceResponse(rawBody);
    if (outcome === TrustDeviceOutcome.SUCCESS) {
      this.addTrace('trust_device_ok');
      Log.i('LearnAct', 'SAVE_FINGER outcome=ok');
      return TrustDeviceOutcome.SUCCESS;
    }
    if (outcome === TrustDeviceOutcome.QUOTA_FULL) {
      this.addTrace('trust_device_fail:quota_full');
      Log.i('LearnAct', 'SAVE_FINGER outcome=fail category=quota_full');
      return TrustDeviceOutcome.QUOTA_FULL;
    }
    if (!isTrustDeviceJsonBody(rawBody)) {
      this.addTrace('trust_device_fail:parse_error');
      Log.i('LearnAct', 'SAVE_FINGER outcome=fail category=parse_error');
      return TrustDeviceOutcome.FAILED;
    }
    this.addTrace('trust_device_fail:failed');
    Log.i('LearnAct', 'SAVE_FINGER outcome=fail category=failed');
    return TrustDeviceOutcome.FAILED;
  }

  /**
   * 二轮续链路径的信任登记与凭证落盘（T049）：
   * login() 无主 2FA、后半段首次遇 2FA 时，凭证落盘被推迟到续链——
   * 此处（follow redirect 前）若勾选信任则登记信任设备，登记成功才落盘；
   * 失败/名额满追加对应警告且不落盘；未勾选不登记、不落盘。
   * 主 2FA 路径已在 verify2FACode 内完成登记与落盘决策（trustDecisionResolved 置位），
   * 此处不再重复发起 saveFinger（避免同一登录流程重复消耗服务端名额）；
   * 已决策时复用缓存结果——缓存为 SUCCESS 且尚未落盘（如主 2FA 首次尝试
   * 在落盘前中断）则补落盘，不重复 saveFinger（T057）。
   */
  private async registerTrustAndPersistCredentials(): Promise<void> {
    if (this.trustDecisionResolved) {
      if (this.trustDevice && this.cachedTrustOutcome === TrustDeviceOutcome.SUCCESS
        && !this.credentialsPersisted && this.cachedCredentials !== undefined) {
        await SecureStorage.saveCredentials(
          this.cachedCredentials.studentId,
          this.cachedCredentials.password,
          this.cachedCredentials.fingerprint
        );
        this.credentialsPersisted = true;
        this.addTrace('cred_persisted');
      }
      return;
    }
    this.trustDecisionResolved = true;
    if (!this.trustDevice) {
      this.addTrace('cred_persist_skipped_untrusted');
      return;
    }
    const trustOutcome: TrustDeviceOutcome = await this.registerTrustedDevice();
    this.cachedTrustOutcome = trustOutcome;
    if (trustOutcome === TrustDeviceOutcome.SUCCESS) {
      if (this.cachedCredentials !== undefined) {
        await SecureStorage.saveCredentials(
          this.cachedCredentials.studentId,
          this.cachedCredentials.password,
          this.cachedCredentials.fingerprint
        );
        this.credentialsPersisted = true;
        this.addTrace('cred_persisted');
      }
      return;
    }
    if (trustOutcome === TrustDeviceOutcome.QUOTA_FULL) {
      this.addWarning(WARN_TRUST_DEVICE_QUOTA_FULL);
    } else {
      this.addWarning(WARN_TRUST_DEVICE_FAILED);
    }
  }

  /**
   * 二轮续链（pendingStage === ROAM）：恢复 info 门户漫游（T021，评审返修 T048 重写）。
   * - 仅验证码本身失败（FAILED）返回可重试 ERROR（停留 2FA 视图，不消耗续链状态）；
   * - 验证码已被服务端接受后：follow 重定向页若仍是 2FA 页 → 已续链过，
   *   handleSecondaryTwoFactor 返回 SUCCESS + two_factor_reappeared 警告；
   * - 缺重定向地址 / 完成步骤普通失败 → SUCCESS + info_roam_unavailable 警告
   *   （认证已通过，验证码已被消费，不诱导用户重试）；
   * - 最终返回前清理 pendingStage 并回填 twoFactorRound（withLoginState）。
   */
  private async resumeRoamStage(outcome: TwoFactorVerifyOutcome): Promise<LoginResult> {
    this.addTrace('2fa_secondary_resume_roam');
    // 验证码本身失败：可重试 ERROR（错误码由 UI 映射 i18n，T047）
    if (outcome.status === TwoFactorVerifyStatus.FAILED) {
      return this.withLoginState(this.buildVerifyErrorResult(ERR_TWO_FACTOR_REJECTED, outcome.message));
    }
    if (this.cachedCredentials === undefined) {
      // 续链凭证缺失：无法恢复后半段，需重新登录（稳定错误码，UI 映射文案）
      return this.withLoginState(this.buildVerifyErrorResult(ERR_SECONDARY_NO_CREDENTIALS, ''));
    }
    // 信任语义（T049）：follow redirect 前登记信任设备，登记成功才落盘凭证；
    // 失败追加警告且不落盘；主 2FA 路径已决策过则跳过（不重复 saveFinger）
    await this.registerTrustAndPersistCredentials();

    const successResult: LoginResult = new LoginResult();
    successResult.type = LoginResultType.SUCCESS;
    successResult.message = '认证成功';
    successResult.trace = this.trace;

    // 缺重定向地址（T050 续链路径）：认证已通过（验证码已被消费），
    // 返回 SUCCESS + 漫游不可用警告，不诱导用户重试已被消费的验证码
    if (outcome.status !== TwoFactorVerifyStatus.SUCCESS) {
      this.addTrace('secondary_redirect_missing');
      Log.i('LearnAct', '2FA_RESUME_ROAM outcome=%{public}s code=%{public}s',
        outcome.status, ERR_SECONDARY_REDIRECT_MISSING);
      // 该分支提前返回、不再尝试 learn 激活：同时提示学习数据不可用（T059）
      this.addWarning(WARN_INFO_ROAM_UNAVAILABLE);
      this.addWarning(WARN_LEARN_UNAVAILABLE);
      this.pendingStage = TwoFactorStage.MAIN;
      return this.withLoginState(successResult);
    }

    try {
      const redirectHtml: string = await this.followVerifyRedirect(outcome.redirectUrl);
      if (isTwoFactorRequiredPage(redirectHtml)) {
        // 验证码已接受但重定向页仍要求 2FA：已续链过 → SUCCESS + two_factor_reappeared 警告（T048）
        const resumedResult: LoginResult = this.handleSecondaryTwoFactor(TwoFactorStage.ROAM, successResult);
        this.pendingStage = TwoFactorStage.MAIN;
        return this.withLoginState(resumedResult);
      }
      await this.finishRoamCompletion(INFO_PORTAL_YYFWID, redirectHtml);
      this.addTrace('info_roam_ok_2fa_resume');
    } catch (e) {
      // 验证码已被服务端接受后的普通失败：不回到可重试 2FA 错误态（T048），
      // 包装为 SUCCESS + 漫游不可用警告
      this.addTrace('info_roam_fail:' + (e instanceof Error ? e.message : ''));
      Log.i('LearnAct', 'INFO_ROAM fail: %{public}s', e instanceof Error ? e.message : '');
      this.addWarning(WARN_INFO_ROAM_UNAVAILABLE);
    }
    this.pendingStage = TwoFactorStage.MAIN;
    return await this.establishLearnSession(successResult);
  }

  /**
   * 二轮续链（pendingStage === LEARN）：恢复学习系统激活（T022，评审返修 T048 重写）。
   * 语义与 resumeRoamStage 一致：仅验证码本身失败返回可重试 ERROR；
   * 接受后的缺重定向/完成步骤普通失败 → SUCCESS + learn_unavailable 警告；
   * 重定向页仍要求 2FA → SUCCESS + two_factor_reappeared 警告；
   * 最终返回前清理 pendingStage 并回填 twoFactorRound（withLoginState）。
   */
  private async resumeLearnStage(outcome: TwoFactorVerifyOutcome): Promise<LoginResult> {
    this.addTrace('2fa_secondary_resume_learn');
    // 验证码本身失败：可重试 ERROR（错误码由 UI 映射 i18n，T047）
    if (outcome.status === TwoFactorVerifyStatus.FAILED) {
      return this.withLoginState(this.buildVerifyErrorResult(ERR_TWO_FACTOR_REJECTED, outcome.message));
    }
    if (this.cachedCredentials === undefined) {
      // 续链凭证缺失：无法恢复后半段，需重新登录（稳定错误码，UI 映射文案）
      return this.withLoginState(this.buildVerifyErrorResult(ERR_SECONDARY_NO_CREDENTIALS, ''));
    }
    // 信任语义（T049）：follow redirect 前登记信任设备，登记成功才落盘凭证
    await this.registerTrustAndPersistCredentials();

    const successResult: LoginResult = new LoginResult();
    successResult.type = LoginResultType.SUCCESS;
    successResult.message = '认证成功';
    successResult.trace = this.trace;

    // 缺重定向地址（T050 续链路径）：认证已通过，返回 SUCCESS + learn 不可用警告
    if (outcome.status !== TwoFactorVerifyStatus.SUCCESS) {
      this.addTrace('secondary_redirect_missing');
      Log.i('LearnAct', '2FA_RESUME_LEARN outcome=%{public}s code=%{public}s',
        outcome.status, ERR_SECONDARY_REDIRECT_MISSING);
      this.addWarning(WARN_LEARN_UNAVAILABLE);
      this.pendingStage = TwoFactorStage.MAIN;
      return this.withLoginState(successResult);
    }

    try {
      const redirectHtml: string = await this.followVerifyRedirect(outcome.redirectUrl);
      if (isTwoFactorRequiredPage(redirectHtml)) {
        // 验证码已接受但重定向页仍要求 2FA：已续链过 → SUCCESS + two_factor_reappeared 警告（T048）
        const resumedResult: LoginResult = this.handleSecondaryTwoFactor(TwoFactorStage.LEARN, successResult);
        this.pendingStage = TwoFactorStage.MAIN;
        return this.withLoginState(resumedResult);
      }
      await this.finishLearnActivation(redirectHtml);
      this.addTrace('learn_activated_resume');
    } catch (e) {
      // 验证码已被服务端接受后的普通失败：不回到可重试 2FA 错误态（T048），
      // 包装为 SUCCESS + learn 不可用警告
      this.addTrace('learn_fail:' + (e instanceof Error ? e.message : ''));
      Log.i('LearnAct', 'LEARN_ACTIVATE final_fail (learn APIs unavailable): %{public}s',
        e instanceof Error ? e.message : '');
      this.addWarning(WARN_LEARN_UNAVAILABLE);
    }
    this.pendingStage = TwoFactorStage.MAIN;
    return this.withLoginState(successResult);
  }

  /** 跟随二次认证验证响应的重定向地址，返回登录成功页 HTML */
  private async followVerifyRedirect(redirectUrl: string): Promise<string> {
    this.addTrace('2fa_following_redirect');
    const redirectResp: HttpResponse = await this.http.get(ID_HOST_URL + redirectUrl);
    Log.i('LearnAct', '2FA_REDIRECT len=%{public}d has_ok=%{public}s',
      redirectResp.body.length, redirectResp.body.indexOf(LOGIN_SUCCESS_MARK) >= 0);
    return redirectResp.body;
  }

  /**
   * 构建验证错误结果（T047）：服务层只写稳定错误码，不写新的硬编码中文用户文案；
   * message 仅承载服务端原始消息（日志/兜底），用户可见文案由 LoginPage 按 errorCode 映射 i18n。
   */
  private buildVerifyErrorResult(errorCode: string, message: string): LoginResult {
    const result: LoginResult = new LoginResult();
    result.type = LoginResultType.ERROR;
    result.errorCode = errorCode;
    result.message = message;
    result.trace = this.trace;
    return result;
  }

  async logout(): Promise<void> {
    this.http.clearSession();
    this.csrfToken = '';
    this.trace = [];
    await SecureStorage.clearCredentials();
  }

  getHttpClient(): HttpClient {
    return this.http;
  }
}
