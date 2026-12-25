/**
 * Passive home-screen task card (Android 0.8.10 widget parity).
 * Reads only the bounded snapshot summary published by TaskProgressService; it never starts
 * a network connection or a background service.
 */
@Entry
@Component
struct ProgressWidgetCard {
  @LocalStorageProp('title') title: string = 'DSH 任务';
  @LocalStorageProp('counts') counts: string = '暂无运行中的任务';
  @LocalStorageProp('detail') detail: string = '打开 DSH Mobile 查看';

  build() {
    Column({ space: 6 }) {
      Text(this.title)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor('#F2F5FA')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.counts)
        .fontSize(12)
        .fontColor('#8FA3C0')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.detail)
        .fontSize(12)
        .fontColor('#D7E2F2')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height('100%')
    .padding(12)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor('#141B28')
  }
}
