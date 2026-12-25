import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BookSource, ChapterItem, SearchResult, SourceCheckResult } from '../model/Book';
import { BookStore } from './BookStore';

const TAG: string = 'ShiyueGuangyu';

/** 线路列表，与 jsLib 中 hosts 保持一致；请求失败自动切换下一条 */
const GY_HOSTS: string[] = [
  'https://v1.qingtian618.com',
  'https://cdn.qingtian618.com',
  'https://v2.qingtian618.com',
  'https://v3.qingtian618.com',
  'https://v4.qingtian618.com'
];
const GY_VERSION: string = '26.10.9';
const GY_DEFAULT_TAB: string = '小说';
const GY_DEFAULT_SOURCE: string = '全部';
const KEY_TOKEN: string = 'gy_token';
const KEY_DEVICE: string = 'gy_device';

const BOOK_URI_PREFIX: string = 'gy://b/';
const CHAPTER_URI_PREFIX: string = 'gy://c/';

interface GyBookRef {
  b: string;
  s: string;
  t: string;
  u: string;
}

interface GyChapterRef {
  b: string;
  s: string;
  t: string;
  i: string;
}

interface GyVariable {
  custom: string;
}

interface GyCatalogBody {
  html: string;
}

interface GyContentBody {
  html: string;
  item_id: string;
  source: string;
  tab: string;
  tone_id: string;
  variable: string;
  version: string;
  god: boolean;
}

interface GyLoginBody {
  register_email: string;
  password: string;
}

interface GySearchItem {
  book_id?: string;
  source?: string;
  tab?: string;
  toc_url?: string;
  book_name?: string;
  author?: string;
  thumb_url?: string;
}

interface GySearchResp {
  code?: number;
  msg?: string;
  data?: GySearchItem[];
}

interface GyTocItem {
  title?: string;
  item_id?: string;
  source?: string;
  tab?: string;
  is_volume?: boolean;
}

interface GyTocResp {
  code?: number;
  msg?: string;
  data?: GyTocItem[];
}

interface GyContentResp {
  code?: number;
  msg?: string;
  title?: string;
  content?: string;
}

interface GyLoginResp {
  code?: number;
  msg?: string;
  key?: string;
}

/**
 * 「光遇聚合」直连适配器。
 * 该书源所有规则均为 JS 脚本、bookSourceUrl 不是真实 URL，走不了通用规则引擎；
 * 这里直接对接其服务端接口（/login_api、/search、/catalog、/content），
 * 返回与通用引擎相同的数据结构，页面层无需区分。
 */
export class GuangyuAdapter {
  private static token: string = '';
  private static email: string = '';
  private static deviceId: string = '';
  private static preferredHost: string = '';
  private static loaded: boolean = false;

  static isGuangyu(source: BookSource | undefined): boolean {
    return BookStore.isGuangyuSource(source);
  }

  static async refreshState(): Promise<boolean> {
    await GuangyuAdapter.ensureLoaded();
    return GuangyuAdapter.isLoggedIn();
  }

  static isLoggedIn(): boolean {
    return GuangyuAdapter.token.length > 10;
  }

  static loginEmail(): string {
    return GuangyuAdapter.email;
  }

  private static async ensureLoaded(): Promise<void> {
    if (GuangyuAdapter.loaded) {
      return;
    }
    GuangyuAdapter.loaded = true;
    try {
      GuangyuAdapter.token = await BookStore.getKV(KEY_TOKEN, '');
      GuangyuAdapter.email = await BookStore.getKV('gy_email', '');
      let device: string = await BookStore.getKV(KEY_DEVICE, '');
      if (device.length < 8) {
        device = GuangyuAdapter.makeDeviceId();
        await BookStore.setKV(KEY_DEVICE, device);
      }
      GuangyuAdapter.deviceId = device;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'load state failed');
    }
  }

  private static makeDeviceId(): string {
    let out: string = '';
    const chars: string = '0123456789abcdef';
    for (let i: number = 0; i < 16; i++) {
      out += chars.charAt(Math.floor(Math.random() * 16));
    }
    return out;
  }

  /** 发送接口请求；网络异常或非 2xx 时自动切换下一条线路 */
  private static async api(path: string, method: string, body: string, timeoutMs: number): Promise<string> {
    await GuangyuAdapter.ensureLoaded();
    const hosts: string[] = [];
    if (GuangyuAdapter.preferredHost.length > 0) {
      hosts.push(GuangyuAdapter.preferredHost);
    }
    for (let i: number = 0; i < GY_HOSTS.length; i++) {
      if (hosts.indexOf(GY_HOSTS[i]) < 0) {
        hosts.push(GY_HOSTS[i]);
      }
    }
    let lastError: string = '';
    for (let i: number = 0; i < hosts.length; i++) {
      const host: string = hosts[i];
      try {
        const text: string = await GuangyuAdapter.requestOnce(host + path, method, body, timeoutMs);
        GuangyuAdapter.preferredHost = host;
        return text;
      } catch (err) {
        lastError = err instanceof Error ? err.message : String(err);
        hilog.warn(0x0000, TAG, 'host %{public}s failed: %{public}s', host, lastError);
      }
    }
    throw new Error(`所有线路均不可用（${lastError}）`);
  }

  private static async requestOnce(
    url: string,
    method: string,
    body: string,
    timeoutMs: number
  ): Promise<string> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const header: Record<string, string> = {
        'User-Agent': 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120.0 Mobile Safari/537.36',
        'Accept': 'application/json',
        'Content-Type': 'application/json',
        'cookie': `qttoken=${GuangyuAdapter.token};deviceId=${GuangyuAdapter.deviceId};`
      };
      const options: http.HttpRequestOptions = {
        method: method === 'POST' ? http.RequestMethod.POST : http.RequestMethod.GET,
        header: header,
        extraData: method === 'POST' ? body : undefined,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: timeoutMs,
        readTimeout: timeoutMs,
        usingCache: false
      };
      const response: http.HttpResponse = await request.request(url, options);
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`HTTP ${response.responseCode}`);
      }
      return String(response.result ?? '');
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : String(err);
      throw new Error(`网络请求失败: ${msg}`);
    } finally {
      request.destroy();
    }
  }

  private static async ensureToken(): Promise<string> {
    await GuangyuAdapter.ensureLoaded();
    return GuangyuAdapter.token;
  }

  static async login(email: string, password: string): Promise<string> {
    await GuangyuAdapter.ensureLoaded();
    const mail: string = email.trim();
    const pwd: string = password;
    if (mail.length === 0 || pwd.length === 0) {
      throw new Error('请输入邮箱与密码');
    }
    if (mail.indexOf('@') < 0) {
      throw new Error('邮箱格式不正确');
    }
    const payload: GyLoginBody = { register_email: mail, password: pwd };
    const raw: string = await GuangyuAdapter.api('/login_api', 'POST', JSON.stringify(payload), 20000);
    let resp: GyLoginResp;
    try {
      resp = JSON.parse(raw) as GyLoginResp;
    } catch (err) {
      throw new Error('登录接口返回异常');
    }
    if ((resp.code ?? -1) !== 0 || (resp.key ?? '').length < 10) {
      throw new Error(resp.msg ?? '登录失败，请检查账号密码');
    }
    GuangyuAdapter.token = resp.key ?? '';
    GuangyuAdapter.email = mail;
    await BookStore.setKV(KEY_TOKEN, GuangyuAdapter.token);
    await BookStore.setKV('gy_email', mail);
    return '登录成功';
  }

  static async logout(): Promise<void> {
    await GuangyuAdapter.ensureLoaded();
    GuangyuAdapter.token = '';
    GuangyuAdapter.email = '';
    await BookStore.setKV(KEY_TOKEN, '');
    await BookStore.setKV('gy_email', '');
  }

  static async search(source: BookSource, keyword: string, timeoutMs: number = 20000): Promise<SearchResult[]> {
    await GuangyuAdapter.ensureToken();
    const path: string = `/search?title=${encodeURIComponent(keyword.trim())}` +
      `&tab=${encodeURIComponent(GY_DEFAULT_TAB)}&source=${encodeURIComponent(GY_DEFAULT_SOURCE)}` +
      '&page=1&disabled_sources=0';
    const raw: string = await GuangyuAdapter.api(path, 'GET', '', Math.max(timeoutMs, 20000));
    let resp: GySearchResp;
    try {
      resp = JSON.parse(raw) as GySearchResp;
    } catch (err) {
      throw new Error('搜索接口返回非 JSON');
    }
    if ((resp.code ?? 0) !== 0) {
      throw new Error(`搜索失败：${resp.msg ?? '服务端返回错误'}`);
    }
    const list: GySearchItem[] = resp.data ?? [];
    const results: SearchResult[] = [];
    for (let i: number = 0; i < list.length; i++) {
      const item: GySearchItem = list[i];
      const bookId: string = (item.book_id ?? '').trim();
      const src: string = (item.source ?? '').trim();
      const tab: string = (item.tab ?? '').trim().length > 0 ? (item.tab ?? '').trim() : GY_DEFAULT_TAB;
      const title: string = (item.book_name ?? '').trim();
      if (bookId.length === 0 || src.length === 0 || title.length === 0) {
        continue;
      }
      const ref: GyBookRef = { b: bookId, s: src, t: tab, u: (item.toc_url ?? '').trim() };
      results.push({
        title: title,
        author: (item.author ?? '').trim(),
        catalogUrl: BOOK_URI_PREFIX + encodeURIComponent(JSON.stringify(ref)),
        sourceId: source.id,
        sourceName: `${source.bookSourceName} · ${src}`,
        coverUrl: GuangyuAdapter.normalizeCover(item.thumb_url)
      });
    }
    return results;
  }

  /** 封面可能为空、协议相对或站内相对路径，统一成可加载的绝对地址 */
  private static normalizeCover(raw: string | undefined): string {
    const url: string = (raw ?? '').trim();
    if (url.length === 0) {
      return '';
    }
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return url;
    }
    if (url.startsWith('//')) {
      return `https:${url}`;
    }
    if (url.startsWith('/')) {
      return `${GY_HOSTS[0]}${url}`;
    }
    return `${GY_HOSTS[0]}/${url}`;
  }

  private static parseBookRef(uri: string): GyBookRef {
    if (uri.indexOf(BOOK_URI_PREFIX) !== 0) {
      throw new Error('书籍链接格式不正确');
    }
    try {
      const ref: GyBookRef = JSON.parse(decodeURIComponent(uri.substring(BOOK_URI_PREFIX.length))) as GyBookRef;
      if ((ref.b ?? '').length === 0 || (ref.s ?? '').length === 0) {
        throw new Error('bad ref');
      }
      return ref;
    } catch (err) {
      throw new Error('书籍链接解析失败');
    }
  }

  private static parseChapterRef(uri: string): GyChapterRef {
    if (uri.indexOf(CHAPTER_URI_PREFIX) !== 0) {
      throw new Error('章节链接格式不正确');
    }
    try {
      const ref: GyChapterRef = JSON.parse(decodeURIComponent(uri.substring(CHAPTER_URI_PREFIX.length))) as GyChapterRef;
      if ((ref.i ?? '').length === 0 || (ref.s ?? '').length === 0) {
        throw new Error('bad ref');
      }
      return ref;
    } catch (err) {
      throw new Error('章节链接解析失败');
    }
  }

  static async fetchCatalog(source: BookSource, catalogUrl: string, timeoutMs: number = 20000): Promise<ChapterItem[]> {
    await GuangyuAdapter.ensureLoaded();
    const ref: GyBookRef = GuangyuAdapter.parseBookRef(catalogUrl);
    const variable: GyVariable = { custom: '' };
    const path: string = `/catalog?book_id=${encodeURIComponent(ref.b)}&source=${encodeURIComponent(ref.s)}` +
      `&tab=${encodeURIComponent(ref.t || GY_DEFAULT_TAB)}&variable=${encodeURIComponent(JSON.stringify(variable))}`;
    const payload: GyCatalogBody = { html: '' };
    const raw: string = await GuangyuAdapter.api(path, 'POST', JSON.stringify(payload), Math.max(timeoutMs, 20000));
    let resp: GyTocResp;
    try {
      resp = JSON.parse(raw) as GyTocResp;
    } catch (err) {
      throw new Error('目录接口返回非 JSON');
    }
    if ((resp.code ?? 0) !== 0) {
      throw new Error(`目录获取失败：${resp.msg ?? '服务端返回错误'}`);
    }
    const list: GyTocItem[] = resp.data ?? [];
    const chapters: ChapterItem[] = [];
    for (let i: number = 0; i < list.length; i++) {
      const item: GyTocItem = list[i];
      const itemId: string = (item.item_id ?? '').trim();
      const title: string = (item.title ?? '').trim();
      if (itemId.length === 0 || title.length === 0) {
        continue;
      }
      const s: string = (item.source ?? '').trim().length > 0 ? (item.source ?? '').trim() : ref.s;
      const t: string = (item.tab ?? '').trim().length > 0 ? (item.tab ?? '').trim() : (ref.t || GY_DEFAULT_TAB);
      const chRef: GyChapterRef = { b: ref.b, s: s, t: t, i: itemId };
      chapters.push({
        index: chapters.length,
        title: title,
        url: CHAPTER_URI_PREFIX + encodeURIComponent(JSON.stringify(chRef))
      });
    }
    return chapters;
  }

  private static cleanContent(raw: string): string {
    let text: string = raw.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    text = text.replace(/<br\s*\/?>/gi, '\n');
    text = text.replace(/<\/(p|div|li|h[1-6])>/gi, '\n');
    text = text.replace(/<[^>]+>/g, '');
    text = text.replace(/&nbsp;/gi, ' ');
    text = text.replace(/&amp;/gi, '&');
    text = text.replace(/&lt;/gi, '<');
    text = text.replace(/&gt;/gi, '>');
    text = text.replace(/&quot;/gi, '"');
    text = text.replace(/&#39;|&apos;/gi, "'");
    text = text.replace(/[ \t]+\n/g, '\n');
    text = text.replace(/\n{3,}/g, '\n\n');
    return text.trim();
  }

  static async fetchContent(source: BookSource, chapterUrl: string, timeoutMs: number = 20000): Promise<string> {
    await GuangyuAdapter.ensureLoaded();
    const ref: GyChapterRef = GuangyuAdapter.parseChapterRef(chapterUrl);
    const variable: GyVariable = { custom: '' };
    const payload: GyContentBody = {
      html: '',
      item_id: ref.i,
      source: ref.s,
      tab: ref.t || GY_DEFAULT_TAB,
      tone_id: '4',
      variable: JSON.stringify(variable),
      version: GY_VERSION,
      god: false
    };
    const raw: string = await GuangyuAdapter.api('/content', 'POST', JSON.stringify(payload), Math.max(timeoutMs, 20000));
    let resp: GyContentResp;
    try {
      resp = JSON.parse(raw) as GyContentResp;
    } catch (err) {
      throw new Error('正文接口返回非 JSON');
    }
    if ((resp.code ?? 0) !== 0) {
      throw new Error(`正文获取失败：${resp.msg ?? '服务端返回错误'}`);
    }
    return GuangyuAdapter.cleanContent(resp.content ?? '');
  }

  static async validate(source: BookSource, keyword: string): Promise<SourceCheckResult> {
    const kw: string = keyword.trim().length > 0 ? keyword.trim() : '我';
    let stage: string = 'search';
    try {
      const found: SearchResult[] = await GuangyuAdapter.search(source, kw, 20000);
      if (found.length === 0) {
        return { ok: false, stage: 'search', detail: `搜索无结果（关键词「${kw}」）` };
      }
      stage = 'catalog';
      const chapters: ChapterItem[] = await GuangyuAdapter.fetchCatalog(source, found[0].catalogUrl, 20000);
      if (chapters.length === 0) {
        return { ok: false, stage: 'catalog', detail: `《${found[0].title}》目录为空` };
      }
      stage = 'content';
      const content: string = await GuangyuAdapter.fetchContent(source, chapters[0].url, 20000);
      if (content.length === 0) {
        return { ok: false, stage: 'content', detail: `《${found[0].title}》正文为空` };
      }
      const loginState: string = GuangyuAdapter.isLoggedIn()
        ? `已登录（${GuangyuAdapter.email.length > 0 ? GuangyuAdapter.email : '账号'}）`
        : '未登录（搜索/阅读可用，书架同步需登录）';
      return {
        ok: true,
        stage: 'done',
        detail: `校验通过（光遇聚合直连接口）：搜索 ${found.length} 条，目录 ${chapters.length} 章，` +
          `正文 ${content.length} 字，${loginState}`
      };
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : String(err);
      const label: string = stage === 'search' ? '搜索失败' : (stage === 'catalog' ? '目录失败' : '正文失败');
      return { ok: false, stage: stage, detail: `${label}：${msg}` };
    }
  }
}
