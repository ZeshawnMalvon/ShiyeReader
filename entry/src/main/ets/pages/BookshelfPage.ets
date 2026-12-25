import { hilog } from '@kit.PerformanceAnalysisKit';
import { BookStore } from '../common/BookStore';
import { BookItem, BookSourceType } from '../model/Book';

const TAG: string = 'ShiyueShelf';

@Component
export struct BookshelfPage {
  @StorageLink('booksVersion') @Watch('reloadBooks') booksVersion: number = 0;
  @State books: BookItem[] = [];
  @State isImporting: boolean = false;
  // 封面加载失败的书籍 id，失败后回退到纯色封面
  @State failedCovers: string[] = [];

  aboutToAppear(): void {
    this.reloadBooks();
  }

  private async reloadBooks(): Promise<void> {
    this.books = await BookStore.getBooks();
  }

  private async importBooks(): Promise<void> {
    if (this.isImporting) {
      return;
    }
    this.isImporting = true;
    try {
      const imported: BookItem[] = await BookStore.importLocalBooks();
      if (imported.length > 0) {
        await this.reloadBooks();
        this.getUIContext().getPromptAction().showToast({ message: `已导入 ${imported.length} 本书` });
      }
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '导入失败';
      if (msg.indexOf('Cancel') < 0 && msg.indexOf('cancel') < 0) {
        try {
          this.getUIContext().getPromptAction().showToast({ message: msg });
        } catch (toastErr) {
          hilog.warn(0x0000, TAG, 'showToast failed');
        }
      }
    } finally {
      this.isImporting = false;
    }
  }

  private coverSrc(book: BookItem): string {
    const raw: string = book.coverUrl ?? '';
    if (raw.length === 0) {
      return '';
    }
    if (raw.startsWith('http://') || raw.startsWith('https://') || raw.startsWith('file://')) {
      return raw;
    }
    return `file://${raw}`;
  }

  private openBook(book: BookItem): void {
    this.getUIContext().getRouter().pushUrl({
      url: 'pages/ReaderPage',
      params: { bookId: book.id }
    }).catch(() => {
      this.getUIContext().getPromptAction().showToast({ message: '打开阅读页失败' });
    });
  }

  private confirmDelete(book: BookItem): void {
    this.getUIContext().showAlertDialog({
      title: '移出书架',
      message: `确定删除《${book.title}》及其本地缓存吗？`,
      confirm: {
        value: '删除',
        fontColor: $r('app.color.accent'),
        action: async () => {
          await BookStore.removeBook(book.id);
          await this.reloadBooks();
        }
      },
      cancel: () => {}
    });
  }

  @Builder
  bookCard(book: BookItem): void {
    Column({ space: 8 }) {
      Stack() {
        Column() {
          Text(book.title)
            .fontSize(16)
            .fontColor('#FFFFFF')
            .fontWeight(FontWeight.Bold)
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .padding({ left: 12, right: 12 })
          Blank()
          Text(book.sourceType === BookSourceType.ONLINE ? '在线' : book.format.toUpperCase())
            .fontSize(10)
            .fontColor('rgba(255,255,255,0.8)')
            .alignSelf(ItemAlign.Start)
            .padding({ left: 12, bottom: 10 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Start)
        .padding({ top: 14 })

        if (this.coverSrc(book).length > 0 && this.failedCovers.indexOf(book.id) < 0) {
          Image(this.coverSrc(book))
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .borderRadius(8)
            .onError(() => {
              this.failedCovers = this.failedCovers.concat([book.id]);
            })
        }
      }
      .width('100%')
      .height(158)
      .borderRadius(8)
      .backgroundColor(book.coverColor)
      .shadow({ radius: 8, color: 'rgba(0,0,0,0.08)', offsetX: 0, offsetY: 2 })

      Text(book.title)
        .fontSize(14)
        .fontColor($r('app.color.text_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Text(book.author)
        .fontSize(11)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      if (book.progress.updatedAt > 0) {
        Text('继续阅读')
          .fontSize(11)
          .fontColor($r('app.color.accent'))
          .alignSelf(ItemAlign.Start)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onClick(() => {
      this.openBook(book);
    })
    .gesture(LongPressGesture().onAction(() => {
      this.confirmDelete(book);
    }))
  }

  build() {
    Column() {
      Row() {
        Text('书架')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Button(this.isImporting ? '导入中...' : '导入书籍')
          .fontSize(13)
          .height(34)
          .padding({ left: 14, right: 14 })
          .backgroundColor($r('app.color.primary'))
          .enabled(!this.isImporting)
          .onClick(() => {
            this.importBooks();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 18, bottom: 12 })

      if (this.books.length === 0) {
        Column({ space: 12 }) {
          Text('还没有书')
            .fontSize(16)
            .fontColor($r('app.color.text_secondary'))
          Text($r('app.string.empty_shelf'))
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
            .padding({ left: 32, right: 32 })
          Button('导入本地书籍')
            .fontSize(14)
            .margin({ top: 8 })
            .backgroundColor($r('app.color.primary'))
            .onClick(() => {
              this.importBooks();
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Scroll() {
          Grid() {
            ForEach(this.books, (book: BookItem) => {
              GridItem() {
                this.bookCard(book)
              }
            }, (book: BookItem) => book.id)
          }
          .columnsTemplate('1fr 1fr 1fr')
          .columnsGap(14)
          .rowsGap(20)
          .padding({ left: 20, right: 20, bottom: 24 })
        }
        .width('100%')
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.main_bg'))
  }
}
