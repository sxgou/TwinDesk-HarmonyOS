// A small in-memory log the page can show. Also goes to hilog.

export type LogListener = (line: string) => void;

export class Log {
  private static lines: string[] = [];
  private static listeners: LogListener[] = [];
  private static readonly LIMIT: number = 200;

  static add(message: string): void {
    const now = new Date();
    const time = now.toTimeString().substring(0, 8);
    const line = time + '  ' + message;
    Log.lines.push(line);
    while (Log.lines.length > Log.LIMIT) {
      Log.lines.shift();
    }
    console.info('TwinDesk: ' + message);
    for (const listener of Log.listeners) {
      listener(line);
    }
  }

  static tail(count: number): string[] {
    return Log.lines.slice(Math.max(0, Log.lines.length - count));
  }

  static count(): number {
    return Log.lines.length;
  }

  static clear(): void {
    Log.lines = [];
  }

  static subscribe(listener: LogListener): void {
    Log.listeners.push(listener);
  }

  static unsubscribe(listener: LogListener): void {
    const at = Log.listeners.indexOf(listener);
    if (at >= 0) {
      Log.listeners.splice(at, 1);
    }
  }
}
