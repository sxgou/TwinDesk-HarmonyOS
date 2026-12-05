// Keyboard layouts, as far as TwinDesk's key messages need them.
//
// TwinDesk sends each key by its physical place (`code`, a DOM KeyboardEvent.code) and also says
// the letter it types on the sender's layout (`ch`). Without Ctrl or Cmd the place is right: the
// receiver's layout decides what that place types. With Ctrl or Cmd the *letter* is the shortcut
// (Cmd+Z is undo even on a German Mac, where Z is in the Y place), so the key has to move to the
// place that types that letter on this computer's layout. That is the one thing a receiver cannot
// guess: HarmonyOS has no public API for the active hardware layout, so it is a setting here.
//
// The other alphabet (`tx`) and input-method (`im`) fields are read as well. HarmonyOS cannot type
// arbitrary text globally, so `tx` falls back to the physical key, exactly like TwinDesk's older
// helpers that do not report `type: true`. `im` is surfaced so the UI can say which language the
// Mac's input method is composing in; HarmonyOS only lets an input-method app switch the active
// one, so this side cannot do it on the user's behalf.

/** Every letter/punctuation key of the three rows, in DOM code order. */
const CODES: string[] = [
  'KeyQ', 'KeyW', 'KeyE', 'KeyR', 'KeyT', 'KeyY', 'KeyU', 'KeyI', 'KeyO', 'KeyP',
  'KeyA', 'KeyS', 'KeyD', 'KeyF', 'KeyG', 'KeyH', 'KeyJ', 'KeyK', 'KeyL', 'Semicolon',
  'KeyZ', 'KeyX', 'KeyC', 'KeyV', 'KeyB', 'KeyN', 'KeyM', 'Comma', 'Period', 'Slash'
];

export class LayoutOption {
  id: string = 'us';
  name: string = 'US QWERTY';
  /** What each key of CODES types alone; only the a–z letters are used. */
  letters: string = 'qwertyuiopasdfghjkl;zxcvbnm,./';
}

function layout(id: string, name: string, letters: string): LayoutOption {
  const option = new LayoutOption();
  option.id = id;
  option.name = name;
  option.letters = letters;
  return option;
}

export const LAYOUTS: LayoutOption[] = [
  layout('us', 'US QWERTY', 'qwertyuiopasdfghjkl;zxcvbnm,./'),
  layout('uk', 'UK QWERTY', 'qwertyuiopasdfghjkl;zxcvbnm,./'),
  layout('de', 'German QWERTZ', 'qwertzuiopasdfghjklöyxcvbnm,.-'),
  layout('fr', 'French AZERTY', 'azertyuiopqsdfghjklmwxcvbn,;:!'),
  layout('es', 'Spanish QWERTY', 'qwertyuiopasdfghjklñzxcvbnm,.-'),
  layout('dvorak', 'Dvorak', "',.pyfgcrlaoeuidhtns;qjkxbmwvz"),
  layout('colemak', 'Colemak', 'qwfpgjluy;arstdhneiozxcvbkm,./')
];

/** A shortcut is a letter key with Ctrl or Cmd held: those are remapped, nothing else. */
const LETTER = /^[a-z]$/;

function byCharOf(letters: string): Map<string, string> {
  const out: Map<string, string> = new Map<string, string>();
  for (let i = 0; i < CODES.length && i < letters.length; i++) {
    const ch = letters.charAt(i);
    if (LETTER.test(ch)) {
      out.set(ch, CODES[i]);
    }
  }
  return out;
}

function optionOf(id: string): LayoutOption {
  for (const option of LAYOUTS) {
    if (option.id === id) {
      return option;
    }
  }
  return LAYOUTS[0];
}

export function layoutName(id: string): string {
  return optionOf(id).name;
}

export class KeyLayout {
  private byChar: Map<string, string> = byCharOf(LAYOUTS[0].letters);
  private held: Map<string, string> = new Map<string, string>();
  private control: boolean = false;
  private meta: boolean = false;

  setLayout(id: string): void {
    this.byChar = byCharOf(optionOf(id).letters);
    this.held.clear();
  }

  /** Applies the layout swap: the DOM code to inject for this key event. */
  resolve(code: string, ch: string, down: boolean): string {
    const shortcut = code === 'ControlLeft' || code === 'ControlRight';
    const command = code === 'MetaLeft' || code === 'MetaRight';
    if (down) {
      if (shortcut) {
        this.control = true;
      }
      if (command) {
        this.meta = true;
      }
    } else {
      if (shortcut) {
        this.control = false;
      }
      if (command) {
        this.meta = false;
      }
      const was = this.held.get(code);
      if (was !== undefined) {
        this.held.delete(code);
        return was;
      }
      return code;
    }
    if ((this.control || this.meta) && !shortcut && !command && LETTER.test(ch)) {
      const target = this.byChar.get(ch);
      if (target !== undefined && target !== code) {
        this.held.set(code, target);
        return target;
      }
    }
    return code;
  }

  reset(): void {
    this.held.clear();
    this.control = false;
    this.meta = false;
  }
}

/** The language of the Mac's input method, for the status chip. */
export function inputMethodName(im: string): string {
  switch (im) {
    case 'zh-Hans':
    case 'zh':
      return 'Chinese (Simplified)';
    case 'zh-Hant':
      return 'Chinese (Traditional)';
    case 'ja':
      return 'Japanese';
    case 'ko':
      return 'Korean';
    default:
      return im;
  }
}
