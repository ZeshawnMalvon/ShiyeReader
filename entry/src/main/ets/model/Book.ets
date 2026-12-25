export enum BookSourceType {
  LOCAL = 'local',
  ONLINE = 'online'
}

export interface ReadingProgress {
  spineIndex: number;
  domPos: string;
  chapterIndex: number;
  updatedAt: number;
}

export interface ChapterItem {
  index: number;
  title: string;
  url: string;
}

export interface BookItem {
  id: string;
  title: string;
  author: string;
  sourceType: BookSourceType;
  filePath: string;
  format: string;
  originUri: string;
  addedAt: number;
  lastReadAt: number;
  progress: ReadingProgress;
  sourceId: string;
  catalogUrl: string;
  chapters: ChapterItem[];
  coverColor: string;
  /** 封面：在线书为图片 URL，本地书为解析出的封面文件路径；为空时书架显示色块 */
  coverUrl?: string;
}

export interface ReaderSettings {
  fontSize: number;
  lineHeight: number;
  nightMode: boolean;
  /** 外观模式：'system' 跟随系统，'light' 固定浅色，'dark' 固定深色；旧数据缺省按 system 处理 */
  themeMode: string;
  flipMode: string; // '0' 仿真翻页，'1' 横滑翻页
  themeColor: string;
  fontColor: string;
}

/** Legado（阅读 3.0）书源规则：搜索 */
export interface LegadoRuleSearch {
  bookList?: string;
  name?: string;
  author?: string;
  bookUrl?: string;
  kind?: string;
  wordCount?: string;
  lastChapter?: string;
  intro?: string;
  coverUrl?: string;
}

/** Legado 书源规则：发现页列表（缺省时回退到 ruleSearch） */
export type LegadoRuleExplore = LegadoRuleSearch;

/** Legado 书源规则：详情页 */
export interface LegadoRuleBookInfo {
  name?: string;
  author?: string;
  tocUrl?: string;
  kind?: string;
  wordCount?: string;
  lastChapter?: string;
  intro?: string;
  coverUrl?: string;
}

/** Legado 书源规则：目录 */
export interface LegadoRuleToc {
  chapterList?: string;
  chapterName?: string;
  chapterUrl?: string;
  isVip?: string;
  updateTime?: string;
}

/** Legado 书源规则：正文 */
export interface LegadoRuleContent {
  content?: string;
  nextContentUrl?: string;
  sourceRegex?: string;
  replaceRegex?: string;
  webJs?: string;
  imageStyle?: string;
  payAction?: string;
}

/** Legado 书源 JSON 格式，额外增加本地 id 用于稳定关联书架 */
export interface BookSource {
  id: string;
  bookSourceName: string;
  bookSourceUrl: string;
  bookSourceType: number;
  bookSourceGroup?: string;
  bookSourceComment?: string;
  enabled: boolean;
  enabledExplore?: boolean;
  exploreUrl?: string;
  searchUrl?: string;
  header?: string;
  jsLib?: string;
  loginUrl?: string;
  loginUi?: string;
  loginCheckJs?: string;
  bookUrlPattern?: string;
  respondTime?: number;
  weight?: number;
  customOrder?: number;
  lastUpdateTime?: number;
  ruleSearch: LegadoRuleSearch;
  ruleExplore?: LegadoRuleExplore;
  ruleBookInfo: LegadoRuleBookInfo;
  ruleToc: LegadoRuleToc;
  ruleContent: LegadoRuleContent;
  /** UI 态：校验中 / 校验结果，不参与持久化规则 */
  checkState?: SourceCheckState;
}

export interface SearchResult {
  title: string;
  author: string;
  catalogUrl: string;
  sourceId: string;
  sourceName: string;
  coverUrl?: string;
}

export interface SourceImportResult {
  added: number;
  updated: number;
  skipped: number;
  jsSkipped: number;
}

export interface SourceCheckResult {
  ok: boolean;
  stage: string; // config | search | catalog | content | done
  detail: string;
}

/** 书源发现页里的一个分类入口 */
export interface ExploreCategory {
  id: string;
  title: string;
  url: string;
  group: string;
  sourceId: string;
  sourceName: string;
}

export interface SourceCheckState {
  checking: boolean;
  result?: SourceCheckResult;
}

/** 返回带有新校验状态的书源副本，用于驱动 ForEach 数据源刷新 */
export function withCheckState(source: BookSource, state: SourceCheckState | undefined): BookSource {
  return {
    id: source.id,
    bookSourceName: source.bookSourceName,
    bookSourceUrl: source.bookSourceUrl,
    bookSourceType: source.bookSourceType,
    bookSourceGroup: source.bookSourceGroup,
    bookSourceComment: source.bookSourceComment,
    enabled: source.enabled,
    enabledExplore: source.enabledExplore,
    exploreUrl: source.exploreUrl,
    searchUrl: source.searchUrl,
    header: source.header,
    jsLib: source.jsLib,
    loginUrl: source.loginUrl,
    loginUi: source.loginUi,
    loginCheckJs: source.loginCheckJs,
    bookUrlPattern: source.bookUrlPattern,
    respondTime: source.respondTime,
    weight: source.weight,
    customOrder: source.customOrder,
    lastUpdateTime: source.lastUpdateTime,
    ruleSearch: source.ruleSearch,
    ruleExplore: source.ruleExplore,
    ruleBookInfo: source.ruleBookInfo,
    ruleToc: source.ruleToc,
    ruleContent: source.ruleContent,
    checkState: state
  };
}

export function defaultReaderSettings(): ReaderSettings {
  return {
    fontSize: 18,
    lineHeight: 1.9,
    nightMode: false,
    themeMode: 'system',
    flipMode: '0',
    themeColor: '#FFFFFF',
    fontColor: '#24221F'
  };
}

export function emptyProgress(): ReadingProgress {
  return { spineIndex: 0, domPos: '', chapterIndex: 0, updatedAt: 0 };
}

export function createBookId(): string {
  return `${Date.now()}_${Math.floor(Math.random() * 1000000)}`;
}

export const COVER_COLORS: string[] = [
  '#3D5A4C', '#B86B4B', '#4A6078', '#8A6A4B', '#6B556E', '#5B7065'
];
