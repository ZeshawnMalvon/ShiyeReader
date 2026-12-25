import { BookStore } from '../common/BookStore';
import { SourceEngine } from '../common/SourceEngine';
import { SourceManager } from '../components/SourceManager';
import { BookItem, BookSource, createBookId, SearchResult } from '../model/Book';

@Component
export struct ExplorePage {
  @State sources: BookSource[] = [];
  @State keyword: string = '';
  @State results: SearchResult[] = [];
  @State isSearching: boolean = false;
  @State isLoadingBook: boolean = false;
  @State showManage: boolean = false;
  @State message: string = '';

  aboutToAppear(): void {
    this.loadSources();
  }

  private async loadSources(): Promise<void> {
    let list: BookSource[] = await BookStore.getSources();
    if (list.length === 0) {
      list = [ExplorePage.sampleSource()];
      await BookStore.saveSources(list);
    }
    this.sources = list;
  }

  private static sampleSource(): BookSource {
    return {
      id: createBookId(),
      bookSourceName: '示例书源（Legado 格式模板，请替换）',
      bookSourceUrl: 'https://example.com',
      bookSourceType: 0,
      enabled: false,
      searchUrl: 'https://example.com/api/search?keyword={{key}}',
      ruleSearch: {
        bookList: '$.data.list[*]',
        name: '$.name',
        author: '$.author',
        bookUrl: '$.url'
      },
      ruleBookInfo: {
        tocUrl: ''
      },
      ruleToc: {
        chapterList: '$.data.chapters[*]',
        chapterName: '$.title',
        chapterUrl: '$.url'
      },
      ruleContent: {
        content: '$.data.content'
      }
    };
  }

  private enabledSources(): BookSource[] {
    return this.sources.filter((s: BookSource) => s !== null && s !== undefined && s.enabled === true);
  }

  private async doSearch(): Promise<void> {
    if (this.keyword.trim().length === 0 || this.isSearching) {
      return;
    }
    const enabled: BookSource[] = this.enabledSources();
    if (enabled.length === 0) {
      this.message = '请先在「书源管理」中启用至少一个书源';
      return;
    }
    this.isSearching = true;
    this.message = '';
    const all: SearchResult[] = [];
    for (let i: number = 0; i < enabled.length; i++) {
      try {
        const found: SearchResult[] = await SourceEngine.search(enabled[i], this.keyword.trim());
        for (let j: number = 0; j < found.length; j++) {
          all.push(found[j]);
        }
      } catch (err) {
        const msg: string = err instanceof Error ? err.message : '请求失败';
        this.message = `书源「${enabled[i].bookSourceName ?? '未命名书源'}」搜索失败：${msg}`;
      }
    }
    this.results = all;
    this.isSearching = false;
    if (all.length === 0 && this.message.length === 0) {
      this.message = '没有找到相关书籍';
    }
  }

  private async addToShelf(result: SearchResult): Promise<void> {
    if (this.isLoadingBook) {
      return;
    }
    const source: BookSource | undefined = this.sources.find(
      (s: BookSource) => s.id === result.sourceId
    );
    if (!source) {
      return;
    }
    this.isLoadingBook = true;
    try {
      const chapters = await SourceEngine.fetchCatalog(source, result.catalogUrl);
      if (chapters.length === 0) {
        this.message = '目录为空，无法加入书架';
        return;
      }
      const book: BookItem = await BookStore.createOnlineBook(
        result.title,
        result.author,
        source.id,
        result.catalogUrl,
        chapters,
        result.coverUrl ?? ''
      );
      AppStorage.setOrCreate('booksVersion', (AppStorage.get<number>('booksVersion') ?? 0) + 1);
      this.getUIContext().getPromptAction().showToast({ message: `《${book.title}》已加入书架` });
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '获取目录失败';
      this.message = `获取目录失败：${msg}`;
    } finally {
      this.isLoadingBook = false;
    }
  }

  build() {
    Column() {
      Row() {
        Text('发现')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Button(this.showManage ? '返回搜索' : '书源管理')
          .fontSize(13)
          .height(34)
          .padding({ left: 12, right: 12 })
          .backgroundColor($r('app.color.primary'))
          .onClick(() => {
            this.showManage = !this.showManage;
            if (!this.showManage) {
              this.loadSources();
            }
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 18, bottom: 12 })

      if (!this.showManage) {
        Row({ space: 8 }) {
          TextInput({ text: this.keyword, placeholder: '输入书名或作者' })
            .layoutWeight(1)
            .height(40)
            .fontSize(14)
            .backgroundColor($r('app.color.surface'))
            .onChange((value: string) => {
              this.keyword = value;
            })
          Button('搜索')
            .height(40)
            .fontSize(14)
            .backgroundColor($r('app.color.primary'))
            .enabled(!this.isSearching)
            .onClick(() => {
              this.doSearch();
            })
        }
        .width('100%')
        .padding({ left: 20, right: 20, bottom: 8 })

        Text(`已启用 ${this.enabledSources().length} 个书源`)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .alignSelf(ItemAlign.Start)
          .padding({ left: 20, bottom: 8 })

        if (this.message.length > 0) {
          Text(this.message)
            .fontSize(12)
            .fontColor($r('app.color.accent'))
            .alignSelf(ItemAlign.Start)
            .padding({ left: 20, right: 20, bottom: 8 })
        }

        Scroll() {
          Column({ space: 10 }) {
            ForEach(this.results, (item: SearchResult) => {
              Row({ space: 12 }) {
                Column({ space: 4 }) {
                  Text(item.title)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(`${item.author} · ${item.sourceName}`)
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(1)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Button('加入书架')
                  .fontSize(12)
                  .height(30)
                  .padding({ left: 10, right: 10 })
                  .backgroundColor($r('app.color.primary'))
                  .onClick(() => {
                    this.addToShelf(item);
                  })
              }
              .width('100%')
              .padding(14)
              .borderRadius(8)
              .backgroundColor($r('app.color.surface'))
            }, (item: SearchResult) => item.sourceId + item.catalogUrl)
          }
          .padding({ left: 20, right: 20, bottom: 24 })
        }
        .width('100%')
        .layoutWeight(1)
      } else {
        SourceManager()
          .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
  }
}
