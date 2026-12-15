import { ColorMetrics, LengthMetrics } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import { FileJob, TransferRecord } from '../core/Files';
import { Log } from '../core/Log';
import { Strings } from '../core/Strings';
import { DARK, Palette } from './Theme';

/**
 * The fast-moving half of a send (bar, bytes, speed), driven by the live job itself: @ObjectLink
 * repaints it in place, so the row around it is not rebuilt while a file streams and the hover
 * and clicks of the row's links keep working. The colours are set once per state change.
 */
@Component
export struct JobProgressView {
  @ObjectLink job: FileJob;
  barColor: string = '#252525';
  trackColor: string = '#333333';
  textColor: string = '#888888';
  noteColor: string = '#888888';

  build() {
    Column({ space: 6 }) {
      Progress({ value: this.jobPercent(), total: 100, type: ProgressType.Linear })
        .width('100%')
        .color(this.barColor)
        .backgroundColor(this.trackColor)

      Row() {
        Text(this.formatBytes(this.job.sent) + ' / ' + this.formatBytes(this.job.size) +
          (this.job.state === 'sending' && this.job.speed > 0 ?
            ' · ' + this.formatSpeed(this.job.speed) : ''))
          .fontSize(10)
          .fontColor(this.textColor)
          .fontFamily('monospace')
        if (this.job.note.length > 0) {
          Blank()
          Text(this.job.note)
            .fontSize(10)
            .fontColor(this.noteColor)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .textAlign(TextAlign.End)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
  }

  private jobPercent(): number {
    if (this.job.state === 'done') {
      return 100;
    }
    if (this.job.size <= 0) {
      return 0;
    }
    return Math.min(99, Math.floor(this.job.sent * 100 / this.job.size));
  }

  private formatBytes(bytes: number): string {
    if (bytes < 1024) {
      return bytes + ' B';
    }
    if (bytes < 1024 * 1024) {
      return (bytes / 1024).toFixed(1) + ' KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
    }
    return (bytes / (1024 * 1024 * 1024)).toFixed(2) + ' GB';
  }

  private formatSpeed(bytesPerSec: number): string {
    if (bytesPerSec < 1024) {
      return Math.round(bytesPerSec) + ' B/s';
    }
    if (bytesPerSec < 1024 * 1024) {
      return (bytesPerSec / 1024).toFixed(0) + ' KB/s';
    }
    return (bytesPerSec / (1024 * 1024)).toFixed(1) + ' MB/s';
  }
}

/** A transfer in flight (either direction), with its progress, inside the send card. */
@Component
export struct FileJobRow {
  @ObjectLink job: FileJob;
  @Prop palette: Palette = DARK;
  @Prop lang: string = 'en';
  onCancel: (job: FileJob) => void = () => {};

  build() {
    Column({ space: 6 }) {
      Row() {
        Text(this.job.name)
          .fontSize(13)
          .fontColor(this.palette.text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.job.dir === 'in' ? '↓' : '↑')
          .fontSize(12)
          .fontColor(this.job.dir === 'in' ? this.palette.ok : this.palette.accent)
          .padding({ left: 6 })
          .accessibilityLevel('no')
        Text(this.t('files.state.' + this.job.state))
          .fontSize(11)
          .fontColor(this.stateColor())
          .padding({ left: 8 })
        if (this.cancellable()) {
          Text(this.t('files.cancel'))
            .fontSize(11)
            .fontColor(this.palette.muted)
            .padding({ left: 10, right: 2, top: 2, bottom: 2 })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .focusBox(this.focusRing())
            .onKeyEvent((event: KeyEvent) => {
              if (this.activates(event)) {
                this.onCancel(this.job);
              }
            })
            .onClick(() => this.onCancel(this.job))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      JobProgressView({
        job: this.job,
        barColor: this.stateColor(),
        trackColor: this.palette.strokeSoft,
        textColor: this.palette.muted,
        noteColor: this.job.state === 'error' ? this.palette.bad : this.palette.muted
      })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(12)
    .backgroundColor(this.palette.inset)
    .border({ width: 1, color: this.palette.strokeSoft })
  }

  private stateColor(): string {
    if (this.job.state === 'done') {
      return this.palette.ok;
    }
    if (this.job.state === 'refused') {
      return this.palette.warn;
    }
    if (this.job.state === 'error') {
      return this.palette.bad;
    }
    if (this.job.state === 'cancelled' || this.job.state === 'queued') {
      return this.palette.muted;
    }
    return this.palette.accent;
  }

  /** True while a job can still be stopped: it is queued, waiting, streaming or finishing. */
  private cancellable(): boolean {
    return this.job.state === 'queued' || this.job.state === 'offering' ||
      this.job.state === 'sending' || this.job.state === 'ending';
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

/** One finished transfer in the history card: an arrow, the direction, and where it went. */
@Component
export struct TransferRecordRow {
  rec: TransferRecord = new TransferRecord('');
  @Prop palette: Palette = DARK;
  @Prop lang: string = 'en';
  @Prop clock: number = 0;
  /** This PC's name, for "HarmonyOS PC → Mac". */
  @Prop meName: string = '';
  onView: (rec: TransferRecord) => void = () => {};
  onDelete: (rec: TransferRecord) => void = () => {};

  build() {
    Row({ space: 10 }) {
      Text(this.rec.dir === 'out' ? '↑' : '↓')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.rec.dir === 'out' ? this.palette.accent : this.palette.ok)
        .width(24)
        .height(24)
        .textAlign(TextAlign.Center)
        .borderRadius(12)
        .backgroundColor(this.palette.strokeSoft)

      Column({ space: 3 }) {
        Text(this.rec.name)
          .fontSize(13)
          .fontColor(this.palette.text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.directionCaption() + ' · ' + this.formatBytes(this.rec.size) + ' · ' +
          this.formatRelative(this.rec.at))
          .fontSize(10)
          .fontColor(this.palette.muted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.rec.dir === 'out' && this.rec.note.length > 0) {
          Text(this.rec.note)
            .fontSize(10)
            .fontColor(this.palette.muted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.rec.dir === 'out') {
        Text(this.t('files.state.' + this.rec.state))
          .fontSize(11)
          .fontColor(this.stateColor())
          .padding({ left: 8 })
      }
      if (this.rec.dir === 'in' && this.rec.path.length > 0) {
        Text(this.t('files.view'))
          .fontSize(12)
          .fontColor(this.palette.accent)
          .padding({ left: 8, right: 2, top: 2, bottom: 2 })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event)) {
              this.onView(this.rec);
            }
          })
          .onClick(() => this.onView(this.rec))
      }
      Text(this.t('files.delete'))
        .fontSize(12)
        .fontColor(this.palette.muted)
        .padding({ left: 8, right: 2, top: 2, bottom: 2 })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(true)
        .focusBox(this.focusRing())
        .onKeyEvent((event: KeyEvent) => {
          if (this.activates(event)) {
            this.onDelete(this.rec);
          }
        })
        .onClick(() => this.onDelete(this.rec))
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(12)
    .backgroundColor(this.palette.inset)
    .border({ width: 1, color: this.palette.strokeSoft })
    .alignItems(VerticalAlign.Center)
  }

  /** "HarmonyOS PC → Mac", matching the record's direction. */
  private directionCaption(): string {
    const me = this.meName.length > 0 ? this.meName : 'This PC';
    const other = this.rec.peer.length > 0 ? this.rec.peer : 'Other computer';
    return this.rec.dir === 'out' ? me + ' → ' + other : other + ' → ' + me;
  }

  private stateColor(): string {
    if (this.rec.state === 'done') {
      return this.palette.ok;
    }
    if (this.rec.state === 'refused') {
      return this.palette.warn;
    }
    if (this.rec.state === 'error') {
      return this.palette.bad;
    }
    return this.palette.muted;
  }

  private formatBytes(bytes: number): string {
    if (bytes < 1024) {
      return bytes + ' B';
    }
    if (bytes < 1024 * 1024) {
      return (bytes / 1024).toFixed(1) + ' KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
    }
    return (bytes / (1024 * 1024 * 1024)).toFixed(2) + ' GB';
  }

  /** 'just now', '5 min ago', '3 h ago', '2 d ago' — coarse on purpose, no wall clock. */
  private formatRelative(at: number): string {
    const diff = Math.max(0, this.clock - at);
    if (diff < 60 * 1000) {
      return this.t('time.justNow');
    }
    if (diff < 60 * 60 * 1000) {
      return this.t('time.minAgo', [Math.floor(diff / (60 * 1000)).toString()]);
    }
    if (diff < 24 * 60 * 60 * 1000) {
      return this.t('time.hourAgo', [Math.floor(diff / (60 * 60 * 1000)).toString()]);
    }
    return this.t('time.dayAgo', [Math.floor(diff / (24 * 60 * 60 * 1000)).toString()]);
  }

  private t(key: string, args?: string[]): string {
    return Strings.get(this.lang, key, args);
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
