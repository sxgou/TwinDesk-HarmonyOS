import { ColorMetrics, LengthMetrics } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import { FileJob, TransferRecord } from '../core/Files';
import { Log } from '../core/Log';
import { Strings } from '../core/Strings';
import { DARK, Palette } from './Theme';
import { FileJobRow, TransferRecordRow } from './TransferWidgets';

/**
 * The whole Files page: send, receive and history. It owns only how the page looks; the state
 * lives on Index (which also feeds the Overview's send panel) and reaches this struct as links,
 * so cancelling a job or changing a preference inside the cards still writes the one copy.
 */
@Component
export struct FilesSection {
  @Link jobs: FileJob[];
  @Link records: TransferRecord[];
  @Link dragOver: boolean;
  @Link recordsFilter: string;
  @Link mouseFirst: boolean;
  @Link sendLimit: number;
  @Link sendLimitText: string;
  @Link askIncoming: boolean;
  @Link receiveMode: string;
  @Prop online: boolean = false;
  @Prop palette: Palette = DARK;
  @Prop lang: string = 'en';
  @Prop clock: number = 0;
  /** This PC's name, as the history rows show it. */
  @Prop meName: string = '';
  /** The formatted receive folder, e.g. "Downloads" or the chosen folder's name. */
  @Prop receiveLocation: string = '';

  onPick: () => void = () => {};
  /** Named off the built-in attribute on purpose: a member called onDrop would override it. */
  onFilesDrop: (event: DragEvent) => void = () => {};
  onClearHistory: () => void = () => {};
  onCancelJob: (job: FileJob) => void = () => {};
  onViewRecord: (rec: TransferRecord) => void = () => {};
  onDeleteRecord: (rec: TransferRecord) => void = () => {};
  onSetMouseFirst: (on: boolean) => void = () => {};
  onStepSendLimit: (delta: number) => void = () => {};
  onSaveSendLimitText: () => void = () => {};
  onPickReceiveDir: () => void = () => {};
  onOpenReceiveFolder: () => void = () => {};
  onResetReceiveDir: () => void = () => {};
  onSetAskIncoming: (on: boolean) => void = () => {};

  build() {
    Column() {
      this.sectionTitle('files.send', true)
      this.sendCard()

      this.sectionTitle('files.receive', false)
      this.receiveCard()

      this.sectionTitle('files.records', false)
      this.recordsCard()
    }
    .width('100%')
    .constraintSize({ maxWidth: 820 })
    .padding({ left: 24, right: 24, top: 26, bottom: 26 })
  }

  /**
   * A settings section's heading: outside its card, top-left, bigger and bolder than a card
   * title, with the gradient marker.
   */
  @Builder
  private sectionTitle(key: string, first: boolean) {
    Row({ space: 10 }) {
      Column()
        .width(5)
        .height(18)
        .borderRadius(3)
        .linearGradient({ angle: 180, colors: [[this.palette.accent, 0.0], [this.palette.accent2, 1.0]] })
        .accessibilityLevel('no')
      Text(this.t(key))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.palette.text)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ top: first ? 0 : 28, bottom: 12 })
  }

  @Builder
  private sendCard() {
    Column({ space: 14 }) {
      Row() {
        Text(this.t('files.hint'))
          .fontSize(11)
          .fontColor(this.palette.muted)
          .lineHeight(16)
          .layoutWeight(1)
        Button(this.t('files.pick'), { type: ButtonType.Normal, stateEffect: true })
          .height(34)
          .borderRadius(9)
          .padding({ left: 14, right: 14 })
          .backgroundColor(this.palette.accent)
          .linearGradient({ angle: 120, colors: [[this.palette.accent, 0.0], [this.palette.accent2, 1.0]] })
          .fontColor(this.palette.onAccent)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .enabled(this.online)
          .opacity(this.online ? 1 : 0.5)
          .onClick(() => this.onPick())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(this.t('files.dropHere'))
        .fontSize(11)
        .fontColor(this.dragOver ? this.palette.accent : this.palette.muted)
        .width('100%')
        .padding({ top: this.dragOver ? 10 : 0, bottom: this.dragOver ? 10 : 0 })
        .textAlign(TextAlign.Center)
        .borderRadius(10)
        .backgroundColor(this.dragOver ? this.palette.accentSoft : '#00000000')
        .border({ width: 1, color: this.dragOver ? this.palette.accent : '#00000000' })

      ForEach(this.jobs, (job: FileJob) => {
        FileJobRow({
          job: job,
          palette: this.palette,
          lang: this.lang,
          onCancel: (j: FileJob) => this.onCancelJob(j)
        })
      }, (job: FileJob) => job.id + '/' + job.state)

      Divider()
        .color(this.palette.strokeSoft)
        .strokeWidth(1)

      Row() {
        Column({ space: 3 }) {
          Text(this.t('files.mouseFirst'))
            .fontSize(13)
            .fontColor(this.palette.text)
          Text(this.t('files.mouseFirstHint'))
            .fontSize(11)
            .fontColor(this.palette.muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.mouseFirst })
          .selectedColor(this.palette.accent)
          .onChange((on: boolean) => this.onSetMouseFirst(on))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Divider()
        .color(this.palette.strokeSoft)
        .strokeWidth(1)

      Row() {
        Column({ space: 3 }) {
          Text(this.t('files.sendLimit'))
            .fontSize(13)
            .fontColor(this.palette.text)
          Text(this.t('files.sendLimitHint'))
            .fontSize(11)
            .fontColor(this.palette.muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text('−')
          .fontSize(16)
          .fontColor(this.palette.text)
          .width(34)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(this.palette.button)
          .border({ width: 1, color: this.palette.stroke })
          .opacity(this.sendLimit <= 1 ? 0.5 : 1)
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event) && this.sendLimit > 1) {
              this.onStepSendLimit(-1);
            }
          })
          .onClick(() => {
            if (this.sendLimit > 1) {
              this.onStepSendLimit(-1);
            }
          })

        TextInput({ text: this.sendLimitText })
          .width(56)
          .height(36)
          .margin({ left: 6, right: 6 })
          .borderRadius(10)
          .backgroundColor(this.palette.field)
          .border({ width: 1, color: this.palette.stroke })
          .fontColor(this.palette.text)
          .fontSize(14)
          .textAlign(TextAlign.Center)
          .type(InputType.Number)
          .maxLength(2)
          .enterKeyType(EnterKeyType.Done)
          .onChange((value: string) => {
            this.sendLimitText = value;
          })
          .onSubmit(() => this.onSaveSendLimitText())
          .onBlur(() => this.onSaveSendLimitText())

        Text('+')
          .fontSize(16)
          .fontColor(this.palette.text)
          .width(34)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(this.palette.button)
          .border({ width: 1, color: this.palette.stroke })
          .opacity(this.sendLimit >= 10 ? 0.5 : 1)
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event) && this.sendLimit < 10) {
              this.onStepSendLimit(1);
            }
          })
          .onClick(() => {
            if (this.sendLimit < 10) {
              this.onStepSendLimit(1);
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette.surface)
    .borderRadius(20)
    .border({
      width: this.dragOver ? 2 : 1,
      color: this.dragOver ? this.palette.accent : this.palette.stroke
    })
    .shadow({ radius: 22, color: this.palette.shadow, offsetY: 8 })
    .onDragEnter(() => {
      this.dragOver = true;
    })
    .onDragLeave(() => {
      this.dragOver = false;
    })
    .onDrop((event: DragEvent) => {
      this.onFilesDrop(event);
    })
  }

  @Builder
  private receiveCard() {
    Column({ space: 14 }) {
      Text(this.t('files.receiveHint'))
        .fontSize(11)
        .fontColor(this.palette.muted)
        .lineHeight(16)
        .width('100%')

      Row({ space: 14 }) {
        Column({ space: 3 }) {
          Text(this.t('files.location'))
            .fontSize(13)
            .fontColor(this.palette.text)
          Text(this.receiveLocation)
            .fontSize(11)
            .fontColor(this.palette.muted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.receiveMode === 'custom') {
          Text(this.t('files.locationReset'))
            .fontSize(12)
            .fontColor(this.palette.muted)
            .padding({ left: 8, right: 2, top: 2, bottom: 2 })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .focusBox(this.focusRing())
            .onKeyEvent((event: KeyEvent) => {
              if (this.activates(event)) {
                this.onResetReceiveDir();
              }
            })
            .onClick(() => this.onResetReceiveDir())
        }

        Text(this.t('files.locationChange'))
          .fontSize(12)
          .fontColor(this.palette.accent)
          .padding({ left: 8, right: 2, top: 2, bottom: 2 })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event)) {
              this.onPickReceiveDir();
            }
          })
          .onClick(() => this.onPickReceiveDir())

        Text(this.t('files.openFolder'))
          .fontSize(12)
          .fontColor(this.palette.accent)
          .padding({ left: 8, right: 2, top: 2, bottom: 2 })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event)) {
              this.onOpenReceiveFolder();
            }
          })
          .onClick(() => this.onOpenReceiveFolder())
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 11, bottom: 11 })
      .borderRadius(12)
      .backgroundColor(this.palette.inset)
      .border({ width: 1, color: this.palette.strokeSoft })
      .alignItems(VerticalAlign.Center)

      Row() {
        Column({ space: 3 }) {
          Text(this.t('files.askIncoming'))
            .fontSize(13)
            .fontColor(this.palette.text)
          Text(this.t('files.askIncomingHint'))
            .fontSize(11)
            .fontColor(this.palette.muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.askIncoming })
          .selectedColor(this.palette.accent)
          .onChange((on: boolean) => this.onSetAskIncoming(on))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette.surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette.stroke })
    .shadow({ radius: 22, color: this.palette.shadow, offsetY: 8 })
  }

  /** One of the history card's direction-filter choices. */
  @Builder
  private filterChip(mode: string, key: string) {
    Text(this.t(key))
      .fontSize(11)
      .fontWeight(this.recordsFilter === mode ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.recordsFilter === mode ? this.palette.onAccent : this.palette.muted)
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .borderRadius(12)
      .backgroundColor(this.recordsFilter === mode ? this.palette.accent : '#00000000')
      .hoverEffect(HoverEffect.Highlight)
      .focusable(true)
      .focusBox(this.focusRing())
      .onKeyEvent((event: KeyEvent) => {
        if (this.activates(event)) {
          this.recordsFilter = mode;
        }
      })
      .onClick(() => {
        this.recordsFilter = mode;
      })
  }

  /** The dedicated transfer-history area: every sent and received file, newest first. */
  @Builder
  private recordsCard() {
    Column({ space: 10 }) {
      Row() {
        Row({ space: 4 }) {
          this.filterChip('all', 'files.filterAll')
          this.filterChip('in', 'files.filterIn')
          this.filterChip('out', 'files.filterOut')
        }
        .padding(3)
        .borderRadius(14)
        .backgroundColor(this.palette.chip)
        .border({ width: 1, color: this.palette.strokeSoft })
        .alignItems(VerticalAlign.Center)

        Blank()
          .layoutWeight(1)

        Text(this.t('files.recordsClear'))
          .fontSize(12)
          .fontColor(this.palette.muted)
          .padding({ left: 8, right: 2, top: 2, bottom: 2 })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event)) {
              this.onClearHistory();
            }
          })
          .onClick(() => this.onClearHistory())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.records.length === 0) {
        Column({ space: 6 }) {
          Text(this.t('files.recordsEmpty'))
            .fontSize(12)
            .fontColor(this.palette.muted)
          Text(this.t('files.recordsEmptyHint'))
            .fontSize(11)
            .fontColor(this.palette.muted)
        }
        .width('100%')
        .padding({ top: 20, bottom: 20 })
        .alignItems(HorizontalAlign.Center)
      } else if (this.filteredRecords().length === 0) {
        Text(this.t('files.filterEmpty'))
          .fontSize(11)
          .fontColor(this.palette.muted)
          .width('100%')
          .padding({ top: 14, bottom: 14 })
          .textAlign(TextAlign.Center)
      } else {
        ForEach(this.filteredRecords(), (rec: TransferRecord) => {
          TransferRecordRow({
            rec: rec,
            palette: this.palette,
            lang: this.lang,
            clock: this.clock,
            meName: this.meName,
            onView: (r: TransferRecord) => this.onViewRecord(r),
            onDelete: (r: TransferRecord) => this.onDeleteRecord(r)
          })
        }, (rec: TransferRecord) => rec.dir + '/' + rec.at + '/' + rec.name + '/' + rec.state)
      }
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette.surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette.stroke })
    .shadow({ radius: 22, color: this.palette.shadow, offsetY: 8 })
  }

  /** The records the history card shows after the direction filter. */
  private filteredRecords(): TransferRecord[] {
    if (this.recordsFilter === 'all') {
      return this.records;
    }
    return this.records.filter((rec: TransferRecord): boolean => rec.dir === this.recordsFilter);
  }

  private t(key: string): string {
    return Strings.get(this.lang, key);
  }

  private activates(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    return event.keyCode === KeyCode.KEYCODE_ENTER ||
      event.keyCode === KeyCode.KEYCODE_NUMPAD_ENTER ||
      event.keyCode === KeyCode.KEYCODE_SPACE;
  }

  private focusRing(): FocusBoxStyle {
    let stroke: ColorMetrics = ColorMetrics.numeric(0xFF2559D6);
    try {
      stroke = ColorMetrics.resourceColor(this.palette.accent);
    } catch (err) {
      Log.add('Could not build the focus ring: ' + (err as Error).message);
    }
    return {
      strokeColor: stroke,
      strokeWidth: LengthMetrics.vp(2),
      margin: LengthMetrics.vp(2)
    };
  }
}
