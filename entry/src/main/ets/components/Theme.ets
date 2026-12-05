/**
 * The two colour palettes. Kept apart from the page so the widgets under components/ can paint
 * themselves without importing the whole UI.
 */
export interface Palette {
  bgTop: string;
  bgBottom: string;
  /** Ambient background glows: a faint accent / accent2 tint, alpha baked in. */
  glowA: string;
  glowB: string;
  surface: string;
  surfaceDeep: string;
  field: string;
  stroke: string;
  strokeSoft: string;
  strokeStrong: string;
  text: string;
  dim: string;
  muted: string;
  accent: string;
  accent2: string;
  accentSoft: string;
  onAccent: string;
  ok: string;
  okSoft: string;
  okLine: string;
  onOk: string;
  warn: string;
  bad: string;
  dangerSoft: string;
  chip: string;
  inset: string;
  button: string;
  scrim: string;
  shadow: string;
  shadowStrong: string;
  /** The Paste security button: unapproved and approved fill, plus its white label. */
  pasteOff: string;
  pasteOn: string;
  onPaste: string;
}

export const DARK: Palette = {
  bgTop: '#0a0f14',
  bgBottom: '#101a24',
  glowA: '#1F5aa9ff',
  glowB: '#167ee0c2',
  surface: '#141d26',
  surfaceDeep: '#101820',
  field: '#0b1219',
  stroke: '#22303c',
  strokeSoft: '#1b2833',
  strokeStrong: '#2b3a48',
  text: '#e9f0f8',
  dim: '#93a6ba',
  // Was #5d7082: only 3.3:1 on the card surfaces, below WCAG AA for the 11 px hints it is used on.
  muted: '#7d90a3',
  accent: '#5aa9ff',
  accent2: '#7ee0c2',
  accentSoft: '#122131',
  onAccent: '#06131f',
  ok: '#3ddc97',
  okSoft: '#10241d',
  okLine: '#1d4136',
  onOk: '#04150c',
  warn: '#f7bf4f',
  bad: '#ff6b6b',
  dangerSoft: '#2a1b20',
  chip: '#15202b',
  inset: '#0e1720',
  button: '#1a2531',
  scrim: '#B8000000',
  shadow: '#66000000',
  shadowStrong: '#99000000',
  pasteOff: '#9A3412',
  pasteOn: '#0e7a52',
  onPaste: '#ffffff',
};

export const LIGHT: Palette = {
  bgTop: '#f6f8fc',
  bgBottom: '#e8eef7',
  glowA: '#142559d6',
  glowB: '#100a7d63',
  surface: '#ffffff',
  surfaceDeep: '#f2f6fb',
  field: '#ffffff',
  stroke: '#dde5ee',
  strokeSoft: '#e9eff6',
  strokeStrong: '#c6d2e0',
  text: '#101a24',
  dim: '#46586b',
  // Was #7b8da0: 3.4:1 on white. Every foreground below was checked against the background it is
  // drawn on (card, inset, chip, okSoft/dangerSoft/accentSoft, the Paste button) for >= 4.5:1.
  muted: '#58697c',
  accent: '#2559d6',
  accent2: '#0a7d63',
  accentSoft: '#e8f0ff',
  onAccent: '#ffffff',
  ok: '#0a6b46',
  okSoft: '#e7f8f0',
  okLine: '#b9e6d3',
  onOk: '#ffffff',
  warn: '#965900',
  bad: '#b32b2b',
  dangerSoft: '#fdeceb',
  chip: '#f1f5fa',
  inset: '#f5f8fc',
  button: '#eef3f9',
  scrim: '#66000000',
  shadow: '#1F000000',
  shadowStrong: '#33000000',
  pasteOff: '#9A3412',
  pasteOn: '#0a6340',
  onPaste: '#ffffff',
};
