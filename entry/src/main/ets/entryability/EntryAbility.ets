import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want, WantAgent, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { display, window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { Store } from '../core/Store';
import { Log } from '../core/Log';

/** The page's smallest comfortable size: one column, two cards wide, at 360 × 480 vp. */
const MIN_WINDOW_W_VP: number = 360;
const MIN_WINDOW_H_VP: number = 480;

export default class EntryAbility extends UIAbility {
  private keepAlive: boolean = false;
  private keepAliveTriedAt: number = 0;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    Store.init(this.context);
    this.syncSystemConfig(this.context.config);
    Log.add('TwinDesk started');
  }

  /**
   * The page follows the system colour mode and language until the user picks one in Appearance,
   * so the two values are published through AppStorage and refreshed when the system changes.
   */
  onConfigurationUpdate(newConfig: Configuration): void {
    this.syncSystemConfig(newConfig);
  }

  private syncSystemConfig(config: Configuration): void {
    const dark = config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate('systemDark', dark);
    AppStorage.setOrCreate('systemLanguage', config.language ?? '');
    Log.add('System theme ' + (dark ? 'dark' : 'light') + ', language ' + (config.language ?? 'unknown'));
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err.code) {
        Log.add('Could not load the page: ' + err.message);
        return;
      }
      windowStage.getMainWindow().then((win: window.Window) => {
        // A KVM client is useless with the screen asleep: keep it on while the app is open.
        win.setWindowKeepScreenOn(true).catch(() => {});
        this.applyWindowLimits(win);
      }).catch(() => {});
      // Ask once the page is up: a continuous task needs the ability to be in the foreground.
      this.startKeepAlive();
    });
  }

  onForeground(): void {
    // The system may have stopped the task (resource pressure, a reboot); ask again when shown.
    this.startKeepAlive();
  }

  onDestroy(): void {
    this.stopKeepAlive();
    // The user asked for the records to go when the app does. The cleared marker hides the
    // Downloads files the next scan would re-list; the files themselves stay on disk.
    if (Store.bool('clearHistoryOnExit', false)) {
      Store.clear('receivedList');
      Store.clear('sentList');
      Store.clear('clipList');
      Store.clear('hiddenReceived');
      Store.setNumber('historyClearedAt', Date.now());
      Log.add('Transfer records cleared on exit');
    }
    Log.add('TwinDesk stopped');
  }

  /**
   * A continuous task keeps the process alive while the window is in the background, so the
   * session's timers keep running, the Mac does not drop the link, and the per-process input
   * injection grant stays valid. The system shows its usual "running" notification. If the
   * device refuses it, the app still works, only with the usual background freeze.
   */
  private startKeepAlive(): void {
    if (this.keepAlive) {
      return;
    }
    // The system can refuse (for example when the task type does not match the app); do not ask on
    // every foreground, but try again after a while.
    const now = Date.now();
    if (now - this.keepAliveTriedAt < 30000) {
      return;
    }
    this.keepAliveTriedAt = now;
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: this.context.abilityInfo.bundleName,
        abilityName: this.context.abilityInfo.name
      }],
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      requestCode: 1
    };
    try {
      wantAgent.getWantAgent(info).then((agent: WantAgent) => {
        return backgroundTaskManager.startBackgroundRunning(this.context,
          backgroundTaskManager.BackgroundMode.MULTI_DEVICE_CONNECTION, agent);
      }).then(() => {
        this.keepAlive = true;
        Log.add('Background keep-alive is on');
      }).catch((err: BusinessError) => {
        Log.add('Background keep-alive unavailable: ' + err.message);
      });
    } catch (err) {
      const reason = err as BusinessError;
      Log.add('Background keep-alive unavailable: ' + reason.message);
    }
  }

  private stopKeepAlive(): void {
    if (!this.keepAlive) {
      return;
    }
    this.keepAlive = false;
    backgroundTaskManager.stopBackgroundRunning(this.context).catch(() => {});
  }

  /**
   * Keeps a 2in1 window from being dragged smaller than the layout can take. WindowLimits are in
   * pixels, so the vp minimum is scaled by the display density; a device that does not support
   * this (or a non-2in1 window) simply rejects the call and the window stays freely resizable.
   */
  private applyWindowLimits(win: window.Window): void {
    let density = 1;
    try {
      const info = display.getDefaultDisplaySync();
      density = info.densityPixels > 0 ? info.densityPixels : 1;
    } catch (err) {
      // Falls back to 1:1, which is only a hint to the window manager anyway.
    }
    const limits: window.WindowLimits = {
      minWidth: Math.round(MIN_WINDOW_W_VP * density),
      minHeight: Math.round(MIN_WINDOW_H_VP * density)
    };
    win.setWindowLimits(limits).then(() => {
      Log.add('Window minimum size ' + MIN_WINDOW_W_VP + '×' + MIN_WINDOW_H_VP + ' vp');
    }).catch((err: BusinessError) => {
      Log.add('Window minimum size unavailable: ' + err.message);
    });
  }
}
