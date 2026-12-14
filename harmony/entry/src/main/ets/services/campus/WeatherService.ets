/**
 * WeatherService — 海淀校区天气（Open-Meteo 公共 API，免登录免 key）
 * 坐标对齐原项目 weather.ts（清华园 39.9593, 116.2985）。
 * 模块级缓存 30 分钟：首页反复进入不重复请求。
 */
import { rcp } from '@kit.RemoteCommunicationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Log } from '../../utils/Logger';

const TAG: string = 'WeatherSvc';
const DOMAIN: number = 0x0001;

const HAIDIAN_LATITUDE: number = 39.9593;
const HAIDIAN_LONGITUDE: number = 116.2985;
const CACHE_TTL_MS: number = 30 * 60 * 1000;

const WEATHER_URL: string =
  'https://api.open-meteo.com/v1/forecast' +
  `?latitude=${HAIDIAN_LATITUDE}&longitude=${HAIDIAN_LONGITUDE}` +
  '&current=temperature_2m,apparent_temperature,weather_code' +
  '&hourly=precipitation_probability' +
  '&daily=temperature_2m_max,temperature_2m_min' +
  '&timezone=Asia/Shanghai&forecast_days=1';

/** 首页所需的精简天气快照 */
export class HomeWeather {
  temperature: number = NaN;        // 当前气温 ℃
  apparent: number = NaN;           // 体感温度 ℃
  condition: string = '';           // 天气描述（中文）
  minTemp: number = NaN;            // 今日最低 ℃
  maxTemp: number = NaN;            // 今日最高 ℃
  precipProbability: number = NaN;  // 未来 3 小时最大降水概率 %
  updatedAt: string = '';
}

/** WMO weather code → 中文描述（对齐原项目 describeWeatherCode 语义） */
export function describeWeatherCode(code: number): string {
  if (Number.isNaN(code)) {
    return '未知';
  }
  if (code === 0) {
    return '晴';
  }
  if (code === 1 || code === 2) {
    return '多云';
  }
  if (code === 3) {
    return '阴';
  }
  if (code === 45 || code === 48) {
    return '雾';
  }
  if (code === 51 || code === 53 || code === 55 || code === 56 || code === 57) {
    return '小雨';
  }
  if (code === 61 || code === 63 || code === 80 || code === 81) {
    return '有雨';
  }
  if (code === 65 || code === 82) {
    return '大雨';
  }
  if (code === 66 || code === 67) {
    return '冻雨';
  }
  if (code === 71 || code === 73 || code === 75 || code === 77 || code === 85 || code === 86) {
    return '降雪';
  }
  if (code === 95 || code === 96 || code === 99) {
    return '雷阵雨';
  }
  return '天气多变';
}

function numField(rec: Record<string, Object>, key: string): number {
  const v: Object | undefined = rec[key];
  return typeof v === 'number' ? v : NaN;
}

function strField(rec: Record<string, Object>, key: string): string {
  const v: Object | undefined = rec[key];
  return typeof v === 'string' ? v : '';
}

function arrField(rec: Record<string, Object>, key: string): Object[] {
  const v: Object | undefined = rec[key];
  if (Array.isArray(v)) {
    return v as Object[];
  }
  return [];
}

function recField(rec: Record<string, Object>, key: string): Record<string, Object> {
  const v: Object | undefined = rec[key];
  if (typeof v === 'object' && v !== null) {
    return v as Record<string, Object>;
  }
  const empty: Record<string, Object> = {};
  return empty;
}

/** Open-Meteo current.time 形如 "2026-09-19T14:00"（Asia/Shanghai 本地时间） */
function findCurrentHourIndex(hourlyTimes: Object[], currentTime: string): number {
  if (hourlyTimes.length === 0) {
    return -1;
  }
  const hourKey: string = currentTime.length >= 13 ? currentTime.substring(0, 13) : '';
  if (hourKey.length > 0) {
    for (let i: number = 0; i < hourlyTimes.length; i++) {
      const t: string = typeof hourlyTimes[i] === 'string' ? hourlyTimes[i] as string : '';
      if (t.length >= 13 && t.substring(0, 13) === hourKey) {
        return i;
      }
    }
  }
  return 0;
}

/** 未来 hours 小时内最大降水概率（%），无数据返回 NaN */
function maxPrecipProbability(probs: Object[], startIndex: number, hours: number): number {
  if (startIndex < 0 || probs.length === 0) {
    return NaN;
  }
  let max: number = NaN;
  const end: number = Math.min(startIndex + hours, probs.length);
  for (let i: number = startIndex; i < end; i++) {
    const v: Object = probs[i];
    if (typeof v === 'number') {
      const n: number = v as number;
      if (Number.isNaN(max) || n > max) {
        max = n;
      }
    }
  }
  return max;
}

let cachedWeather: HomeWeather | undefined = undefined;
let cachedAtMs: number = 0;

/**
 * 拉取海淀当前天气（带缓存）。
 * forceRefresh=true 时无视缓存重新请求。
 */
export async function fetchHomeWeather(forceRefresh: boolean): Promise<HomeWeather> {
  const now: number = Date.now();
  if (!forceRefresh && cachedWeather !== undefined && now - cachedAtMs < CACHE_TTL_MS) {
    return cachedWeather;
  }

  const session: rcp.Session = rcp.createSession();
  try {
    const config: rcp.Configuration = {
      transfer: {
        autoRedirect: true,
        timeout: { connectMs: 15000, transferMs: 15000 }
      }
    };
    const req: rcp.Request = new rcp.Request(WEATHER_URL, 'GET', {}, '', undefined, undefined, config);
    const resp: rcp.Response = await session.fetch(req);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw new Error(`weather http ${resp.statusCode}`);
    }
    const body: string = resp.toString() ?? '';
    const root: Record<string, Object> = JSON.parse(body) as Record<string, Object>;

    const current: Record<string, Object> = recField(root, 'current');
    const hourly: Record<string, Object> = recField(root, 'hourly');
    const daily: Record<string, Object> = recField(root, 'daily');

    const w: HomeWeather = new HomeWeather();
    w.temperature = numField(current, 'temperature_2m');
    w.apparent = numField(current, 'apparent_temperature');
    w.updatedAt = strField(current, 'time');
    const code: number = numField(current, 'weather_code');
    w.condition = describeWeatherCode(code);

    const dailyMax: Object[] = arrField(daily, 'temperature_2m_max');
    const dailyMin: Object[] = arrField(daily, 'temperature_2m_min');
    if (typeof dailyMax[0] === 'number') {
      w.maxTemp = dailyMax[0] as number;
    }
    if (typeof dailyMin[0] === 'number') {
      w.minTemp = dailyMin[0] as number;
    }

    const hourlyTimes: Object[] = arrField(hourly, 'time');
    const hourlyProbs: Object[] = arrField(hourly, 'precipitation_probability');
    const idx: number = findCurrentHourIndex(hourlyTimes, w.updatedAt);
    w.precipProbability = maxPrecipProbability(hourlyProbs, idx, 3);

    cachedWeather = w;
    cachedAtMs = now;
    hilog.info(DOMAIN, TAG, 'WEATHER ok temp=%{public}f code cond=%{public}s', w.temperature, w.condition);
    return w;
  } finally {
    session.close();
  }
}

/** 首页副标题："海淀 23° · 晴 · 今日 18/30°"（+ 降水概率高时提示带伞） */
export function buildWeatherSubtitle(w: HomeWeather): string {
  const parts: string[] = [];
  parts.push('海淀');
  if (!Number.isNaN(w.temperature)) {
    parts.push(`${Math.round(w.temperature)}°`);
  }
  if (w.condition.length > 0) {
    parts.push(w.condition);
  }
  let s: string = parts.join(' ');
  if (!Number.isNaN(w.minTemp) && !Number.isNaN(w.maxTemp)) {
    s += ` · 今日 ${Math.round(w.minTemp)}/${Math.round(w.maxTemp)}°`;
  }
  if (!Number.isNaN(w.precipProbability) && w.precipProbability >= 45) {
    s += ' · 建议带伞';
  }
  return s;
}

// ============================================================
// T07：天气详情（当前 / 逐小时 / 逐日 / 出行指标）
// 对齐原项目 src/services/campus/weather.ts + WeatherDetailScreen.tsx：
//   - 完整 Open-Meteo 字段（forecast_days=3，timezone=Asia/Shanghai）
//   - 独立 30 分钟模块缓存（不改变首页 fetchHomeWeather 的请求与缓存）
//   - 服务层返回 i18n 键（weatherConditionKey / buildWeatherAdviceKeys），不新增中文硬编码
// ============================================================

const DETAIL_CACHE_TTL_MS: number = 30 * 60 * 1000;

const WEATHER_DETAIL_URL: string =
  'https://api.open-meteo.com/v1/forecast' +
  `?latitude=${HAIDIAN_LATITUDE}&longitude=${HAIDIAN_LONGITUDE}` +
  '&current=temperature_2m,apparent_temperature,precipitation,weather_code,' +
  'wind_speed_10m,wind_gusts_10m,relative_humidity_2m' +
  '&hourly=temperature_2m,apparent_temperature,weather_code,precipitation_probability,' +
  'precipitation,uv_index,wind_speed_10m,relative_humidity_2m' +
  '&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,' +
  'uv_index_max,wind_speed_10m_max' +
  '&timezone=Asia/Shanghai&forecast_days=3';

/** 逐小时预报点（缺失字段为 NaN） */
export class WeatherHourPoint {
  time: string = '';
  temperature: number = NaN;
  apparent: number = NaN;
  weatherCode: number = NaN;
  precipProbability: number = NaN;
  precipitation: number = NaN;
  uvIndex: number = NaN;
  windSpeed: number = NaN;
  humidity: number = NaN;
}

/** 逐日预报点（缺失字段为 NaN） */
export class WeatherDayPoint {
  date: string = '';
  weatherCode: number = NaN;
  tempMin: number = NaN;
  tempMax: number = NaN;
  precipProbabilityMax: number = NaN;
  uvIndexMax: number = NaN;
  windSpeedMax: number = NaN;
}

/** 天气详情完整快照（字段映射与派生口径对齐原项目 CampusWeather） */
export class WeatherDetailData {
  updatedAt: string = '';
  temperature: number = NaN;
  apparent: number = NaN;
  tempMin: number = NaN;
  tempMax: number = NaN;
  weatherCode: number = NaN;
  /** 未来 3 小时最大降水概率 %（若当前有降水则并入 100；无数据为 NaN） */
  shortTermPrecipProbability: number = NaN;
  /** 今日最高降水概率 % */
  dailyPrecipProbabilityMax: number = NaN;
  /** 展示用降水概率 = 短时概率优先，缺失回退今日最高 */
  precipProbability: number = NaN;
  precipitation: number = NaN;
  /** 今日最高紫外线（daily.uv_index_max[0]） */
  uvIndex: number = NaN;
  windSpeed: number = NaN;
  windGusts: number = NaN;
  humidity: number = NaN;
  /** 天气条件 i18n 键（weather.cond.*） */
  conditionKey: string = 'weather.cond.unknown';
  hourly: WeatherHourPoint[] = [];
  daily: WeatherDayPoint[] = [];
  /** 出行建议 i18n 键列表（weather.advice.*，最多 3 条） */
  adviceKeys: string[] = [];
}

function numberFromArray(items: Object[], index: number): number {
  if (index < 0 || index >= items.length) {
    return NaN;
  }
  const v: Object = items[index];
  return typeof v === 'number' ? v as number : NaN;
}

function stringFromArray(items: Object[], index: number): string {
  if (index < 0 || index >= items.length) {
    return '';
  }
  const v: Object = items[index];
  return typeof v === 'string' ? v as string : '';
}

/** WMO weather code → i18n 条件文案键（不返回具体语言文本） */
export function weatherConditionKey(code: number): string {
  if (Number.isNaN(code)) {
    return 'weather.cond.unknown';
  }
  if (code === 0) {
    return 'weather.cond.clear';
  }
  if (code === 1 || code === 2) {
    return 'weather.cond.partlyCloudy';
  }
  if (code === 3) {
    return 'weather.cond.overcast';
  }
  if (code === 45 || code === 48) {
    return 'weather.cond.fog';
  }
  if (code === 51 || code === 53 || code === 55 || code === 56 || code === 57) {
    return 'weather.cond.drizzle';
  }
  if (code === 61 || code === 63 || code === 80 || code === 81) {
    return 'weather.cond.rain';
  }
  if (code === 65 || code === 82) {
    return 'weather.cond.heavyRain';
  }
  if (code === 66 || code === 67) {
    return 'weather.cond.freezingRain';
  }
  if (code === 71 || code === 73 || code === 75 || code === 77 || code === 85 || code === 86) {
    return 'weather.cond.snow';
  }
  if (code === 95 || code === 96 || code === 99) {
    return 'weather.cond.thunderstorm';
  }
  return 'weather.cond.variable';
}

function findDetailHourIndex(hourlyTimes: Object[], currentTime: string): number {
  if (hourlyTimes.length === 0) {
    return -1;
  }
  const hourKey: string = currentTime.length >= 13 ? currentTime.substring(0, 13) : '';
  if (hourKey.length > 0) {
    for (let i: number = 0; i < hourlyTimes.length; i++) {
      const t: string = stringFromArray(hourlyTimes, i);
      if (t.length >= 13 && t.substring(0, 13) === hourKey) {
        return i;
      }
    }
  }
  const currentMs: number = Date.parse(currentTime);
  if (!Number.isNaN(currentMs)) {
    for (let i: number = 0; i < hourlyTimes.length; i++) {
      const ms: number = Date.parse(stringFromArray(hourlyTimes, i));
      if (!Number.isNaN(ms) && ms >= currentMs) {
        return i;
      }
    }
  }
  return 0;
}

const RAIN_WEATHER_CODES: number[] = [51, 53, 55, 56, 57, 61, 63, 65, 80, 81, 82, 95, 96, 99];

function isRainCode(code: number): boolean {
  if (Number.isNaN(code)) {
    return false;
  }
  for (let i: number = 0; i < RAIN_WEATHER_CODES.length; i++) {
    if (RAIN_WEATHER_CODES[i] === code) {
      return true;
    }
  }
  return false;
}

/** 出行建议规则（对齐原项目 buildWeatherAdvice 顺序与阈值），返回 i18n 键 */
export function buildWeatherAdviceKeys(d: WeatherDetailData): string[] {
  const keys: string[] = [];
  const probability: number = Number.isNaN(d.precipProbability) ? 0 : d.precipProbability;
  if (probability >= 45 || isRainCode(d.weatherCode)) {
    keys.push('weather.advice.rain');
  }
  const hotTemp: number = !Number.isNaN(d.tempMax)
    ? d.tempMax
    : (!Number.isNaN(d.temperature) ? d.temperature : 0);
  if (hotTemp >= 30) {
    keys.push('weather.advice.hot');
  }
  const coldTemp: number = !Number.isNaN(d.temperature)
    ? d.temperature
    : (!Number.isNaN(d.tempMax) ? d.tempMax : 99);
  if (coldTemp <= 5) {
    keys.push('weather.advice.cold');
  }
  if (!Number.isNaN(d.uvIndex) && d.uvIndex >= 6) {
    keys.push('weather.advice.uv');
  }
  if (!Number.isNaN(d.windSpeed) && d.windSpeed >= 28) {
    keys.push('weather.advice.wind');
  }
  if (keys.length === 0) {
    keys.push('weather.advice.normal');
  }
  return keys.slice(0, 3);
}

/** 从当前小时起最多取 12 项逐小时预报（找不到则从首项起） */
export function upcomingHourly(items: WeatherHourPoint[]): WeatherHourPoint[] {
  if (items.length === 0) {
    return [];
  }
  const threshold: number = Date.now() - 60 * 60 * 1000;
  let firstIndex: number = -1;
  for (let i: number = 0; i < items.length; i++) {
    const ms: number = Date.parse(items[i].time);
    if (!Number.isNaN(ms) && ms >= threshold) {
      firstIndex = i;
      break;
    }
  }
  const start: number = firstIndex > 0 ? firstIndex : 0;
  const end: number = Math.min(start + 12, items.length);
  return items.slice(start, end);
}

/** Open-Meteo 详情 JSON → 严格模型（字段映射与短时降水派生对齐原项目） */
export function parseOpenMeteoDetail(root: Record<string, Object>): WeatherDetailData {
  const current: Record<string, Object> = recField(root, 'current');
  const hourly: Record<string, Object> = recField(root, 'hourly');
  const daily: Record<string, Object> = recField(root, 'daily');

  const d: WeatherDetailData = new WeatherDetailData();
  d.updatedAt = strField(current, 'time');
  d.temperature = numField(current, 'temperature_2m');
  d.apparent = numField(current, 'apparent_temperature');
  d.precipitation = numField(current, 'precipitation');
  d.windGusts = numField(current, 'wind_gusts_10m');
  d.humidity = numField(current, 'relative_humidity_2m');

  const dailyTimes: Object[] = arrField(daily, 'time');
  const dailyCodes: Object[] = arrField(daily, 'weather_code');
  const dailyMax: Object[] = arrField(daily, 'temperature_2m_max');
  const dailyMin: Object[] = arrField(daily, 'temperature_2m_min');
  const dailyPrecip: Object[] = arrField(daily, 'precipitation_probability_max');
  const dailyUv: Object[] = arrField(daily, 'uv_index_max');
  const dailyWind: Object[] = arrField(daily, 'wind_speed_10m_max');

  let currentCode: number = numField(current, 'weather_code');
  if (Number.isNaN(currentCode)) {
    currentCode = numberFromArray(dailyCodes, 0);
  }
  d.weatherCode = currentCode;
  d.conditionKey = weatherConditionKey(currentCode);
  d.tempMax = numberFromArray(dailyMax, 0);
  d.tempMin = numberFromArray(dailyMin, 0);
  d.dailyPrecipProbabilityMax = numberFromArray(dailyPrecip, 0);
  d.uvIndex = numberFromArray(dailyUv, 0);

  let wind: number = numField(current, 'wind_speed_10m');
  if (Number.isNaN(wind)) {
    wind = numberFromArray(dailyWind, 0);
  }
  d.windSpeed = wind;

  const hourlyTimes: Object[] = arrField(hourly, 'time');
  const hourlyTemp: Object[] = arrField(hourly, 'temperature_2m');
  const hourlyApparent: Object[] = arrField(hourly, 'apparent_temperature');
  const hourlyCodes: Object[] = arrField(hourly, 'weather_code');
  const hourlyPrecipProb: Object[] = arrField(hourly, 'precipitation_probability');
  const hourlyPrecip: Object[] = arrField(hourly, 'precipitation');
  const hourlyUv: Object[] = arrField(hourly, 'uv_index');
  const hourlyWind: Object[] = arrField(hourly, 'wind_speed_10m');
  const hourlyHumidity: Object[] = arrField(hourly, 'relative_humidity_2m');

  const hours: WeatherHourPoint[] = [];
  for (let i: number = 0; i < hourlyTimes.length; i++) {
    const p: WeatherHourPoint = new WeatherHourPoint();
    p.time = stringFromArray(hourlyTimes, i);
    p.temperature = numberFromArray(hourlyTemp, i);
    p.apparent = numberFromArray(hourlyApparent, i);
    p.weatherCode = numberFromArray(hourlyCodes, i);
    p.precipProbability = numberFromArray(hourlyPrecipProb, i);
    p.precipitation = numberFromArray(hourlyPrecip, i);
    p.uvIndex = numberFromArray(hourlyUv, i);
    p.windSpeed = numberFromArray(hourlyWind, i);
    p.humidity = numberFromArray(hourlyHumidity, i);
    hours.push(p);
  }
  d.hourly = hours;

  const days: WeatherDayPoint[] = [];
  for (let i: number = 0; i < dailyTimes.length; i++) {
    const day: WeatherDayPoint = new WeatherDayPoint();
    day.date = stringFromArray(dailyTimes, i);
    day.weatherCode = numberFromArray(dailyCodes, i);
    day.tempMin = numberFromArray(dailyMin, i);
    day.tempMax = numberFromArray(dailyMax, i);
    day.precipProbabilityMax = numberFromArray(dailyPrecip, i);
    day.uvIndexMax = numberFromArray(dailyUv, i);
    day.windSpeedMax = numberFromArray(dailyWind, i);
    days.push(day);
  }
  d.daily = days;

  const idx: number = findDetailHourIndex(hourlyTimes, d.updatedAt);
  let shortTerm: number = maxPrecipProbability(hourlyPrecipProb, idx, 3);
  if (!Number.isNaN(d.precipitation) && d.precipitation > 0) {
    shortTerm = 100;
  }
  d.shortTermPrecipProbability = shortTerm;
  d.precipProbability = !Number.isNaN(shortTerm) ? shortTerm : d.dailyPrecipProbabilityMax;
  d.adviceKeys = buildWeatherAdviceKeys(d);
  return d;
}

let cachedDetail: WeatherDetailData | undefined = undefined;
let cachedDetailAtMs: number = 0;

/** 拉取天气详情（带 30 分钟缓存）；forceRefresh=true 时强制请求 */
export async function fetchWeatherDetail(forceRefresh: boolean): Promise<WeatherDetailData> {
  const now: number = Date.now();
  if (!forceRefresh && cachedDetail !== undefined && now - cachedDetailAtMs < DETAIL_CACHE_TTL_MS) {
    return cachedDetail;
  }
  const session: rcp.Session = rcp.createSession();
  try {
    const config: rcp.Configuration = {
      transfer: {
        autoRedirect: true,
        timeout: { connectMs: 15000, transferMs: 15000 }
      }
    };
    const req: rcp.Request = new rcp.Request(WEATHER_DETAIL_URL, 'GET', {}, '', undefined, undefined, config);
    const resp: rcp.Response = await session.fetch(req);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw new Error('weather http ' + resp.statusCode);
    }
    const body: string = resp.toString() ?? '';
    const root: Record<string, Object> = JSON.parse(body) as Record<string, Object>;
    const data: WeatherDetailData = parseOpenMeteoDetail(root);
    cachedDetail = data;
    cachedDetailAtMs = now;
    Log.i(TAG, 'WEATHER detail ok temp=%{public}s hourly=%{public}d daily=%{public}d',
      data.temperature.toFixed(1), data.hourly.length, data.daily.length);
    return data;
  } finally {
    session.close();
  }
}

function demoPad2(n: number): string {
  return n < 10 ? '0' + String(n) : String(n);
}

/** Open-Meteo 本地时间格式 "YYYY-MM-DDTHH:00"（演示数据用） */
function demoTimestamp(d: Date): string {
  return `${d.getFullYear()}-${demoPad2(d.getMonth() + 1)}-${demoPad2(d.getDate())}` +
    `T${demoPad2(d.getHours())}:00`;
}

function demoDateText(d: Date): string {
  return `${d.getFullYear()}-${demoPad2(d.getMonth() + 1)}-${demoPad2(d.getDate())}`;
}

/** 演示模式示例详情（零网络请求） */
export function buildDemoWeatherDetail(): WeatherDetailData {
  const nowMs: number = Date.now();
  const base: Date = new Date(nowMs);
  base.setMinutes(0, 0, 0);

  const d: WeatherDetailData = new WeatherDetailData();
  d.updatedAt = demoTimestamp(base);
  d.temperature = 9;
  d.apparent = 7;
  d.tempMin = 4;
  d.tempMax = 12;
  d.weatherCode = 1;
  d.conditionKey = weatherConditionKey(d.weatherCode);
  d.precipitation = 0;
  d.windSpeed = 12;
  d.windGusts = 20;
  d.humidity = 42;
  d.uvIndex = 6;
  d.dailyPrecipProbabilityMax = 20;

  const hourlyCodes: number[] = [1, 1, 2, 3, 61, 61, 2, 1, 0, 0, 1, 2];
  const hourlyTemps: number[] = [9, 10, 11, 12, 10, 9, 8, 7, 6, 5, 5, 6];
  const hourlyProbs: number[] = [10, 10, 20, 30, 55, 60, 35, 20, 10, 10, 15, 20];
  const hours: WeatherHourPoint[] = [];
  const hourCursor: Date = new Date(nowMs);
  for (let i: number = 0; i < hourlyCodes.length; i++) {
    hourCursor.setTime(nowMs + i * 60 * 60 * 1000);
    const p: WeatherHourPoint = new WeatherHourPoint();
    p.time = demoTimestamp(hourCursor);
    p.temperature = hourlyTemps[i];
    p.apparent = hourlyTemps[i] - 1;
    p.weatherCode = hourlyCodes[i];
    p.precipProbability = hourlyProbs[i];
    p.precipitation = 0;
    p.uvIndex = 6;
    p.windSpeed = 12;
    p.humidity = 42;
    hours.push(p);
  }
  d.hourly = hours;
  d.shortTermPrecipProbability = 55;
  d.precipProbability = 55;

  const dailyCodes: number[] = [1, 61, 0];
  const dailyMin: number[] = [4, 3, 2];
  const dailyMax: number[] = [12, 10, 11];
  const dailyPrecip: number[] = [20, 65, 10];
  const dailyUv: number[] = [6, 2, 4];
  const dailyWind: number[] = [12, 18, 9];
  const days: WeatherDayPoint[] = [];
  const dayBase: Date = new Date(nowMs);
  dayBase.setHours(0, 0, 0, 0);
  const dayCursor: Date = new Date(dayBase.getTime());
  for (let i: number = 0; i < dailyCodes.length; i++) {
    dayCursor.setTime(dayBase.getTime() + i * 24 * 60 * 60 * 1000);
    const w: WeatherDayPoint = new WeatherDayPoint();
    w.date = demoDateText(dayCursor);
    w.weatherCode = dailyCodes[i];
    w.tempMin = dailyMin[i];
    w.tempMax = dailyMax[i];
    w.precipProbabilityMax = dailyPrecip[i];
    w.uvIndexMax = dailyUv[i];
    w.windSpeedMax = dailyWind[i];
    days.push(w);
  }
  d.daily = days;
  d.adviceKeys = buildWeatherAdviceKeys(d);
  return d;
}

/** 演示模式首页精简天气（零网络请求） */
export function buildDemoHomeWeather(): HomeWeather {
  const w: HomeWeather = new HomeWeather();
  w.temperature = 9;
  w.apparent = 7;
  w.condition = describeWeatherCode(1);
  w.minTemp = 4;
  w.maxTemp = 12;
  w.precipProbability = 20;
  w.updatedAt = demoTimestamp(new Date());
  return w;
}
