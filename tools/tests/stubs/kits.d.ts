// Minimal stand-ins for the HarmonyOS kits, only for a local `tsc` type check.
declare module '@kit.BasicServicesKit' {
  export interface BusinessError<T = void> extends Error {
    code: number;
    data?: T;
  }
  export interface PasteData {
    getPrimaryText(): string;
  }
  export interface SystemPasteboard {
    getData(): Promise<PasteData>;
    setData(data: PasteData): Promise<void>;
    on(type: 'update', callback: () => void): void;
    off(type: 'update', callback?: () => void): void;
  }
  export namespace pasteboard {
    const MIMETYPE_TEXT_PLAIN: string;
    function createData(mimeType: string, value: string): PasteData;
    function getSystemPasteboard(): SystemPasteboard;
  }
}

declare module '@kit.CryptoArchitectureKit' {
  export namespace cryptoFramework {
    export interface DataBlob {
      data: Uint8Array;
    }
    export interface Md {
      update(input: DataBlob): Promise<void>;
      digest(): Promise<DataBlob>;
      digestSync(): DataBlob;
    }
    export interface Random {
      generateRandomSync(len: number): DataBlob;
    }
    function createMd(algName: string): Md;
    function createRandom(): Random;
  }
}

declare module '@kit.ArkTS' {
  export namespace util {
    export class TextEncoder {
      static create(encoding?: string): TextEncoder;
      encodeInto(input?: string): Uint8Array;
    }
    export class TextDecoder {
      static create(encoding?: string): TextDecoder;
      decodeToString(input: Uint8Array): string;
    }
    export class Base64Helper {
      encodeToStringSync(src: Uint8Array): string;
      decodeSync(src: string): Uint8Array;
    }
  }
}

declare module '@kit.DeviceCertificateKit' {
  export namespace cert {
    export enum EncodingFormat {
      FORMAT_DER = 0,
      FORMAT_PEM = 1,
      FORMAT_PKCS7 = 2
    }
    export interface EncodingBlob {
      data: Uint8Array;
      encodingFormat: EncodingFormat;
    }
  }
}

declare module '@kit.NetworkKit' {
  import type { BusinessError } from '@kit.BasicServicesKit';
  export namespace socket {
    export enum Protocol {
      TLSv12 = 'TLSv1.2',
      TLSv13 = 'TLSv1.3'
    }
    export interface NetAddress {
      address: string;
      family?: number;
      port?: number;
    }
    export interface TLSSecureOptions {
      ca?: string | Array<string>;
      cert?: string | Array<string>;
      key?: string;
      protocols?: Protocol | Array<Protocol>;
      signatureAlgorithms?: string;
      isBidirectionalAuthentication?: boolean;
    }
    export interface TLSConnectOptions {
      address: NetAddress;
      secureOptions: TLSSecureOptions;
      ALPNProtocols?: Array<string>;
      skipRemoteValidation?: boolean;
      timeout?: number;
    }
    export interface SocketRemoteInfo {
      address: string;
      port: number;
      size: number;
    }
    export interface SocketMessageInfo {
      message: ArrayBuffer;
      remoteInfo: SocketRemoteInfo;
    }
    export interface UDPExtraOptions {
      broadcast?: boolean;
      reuseAddress?: boolean;
      receiveBufferSize?: number;
      sendBufferSize?: number;
    }
    export interface UDPSendOptions {
      data: string | ArrayBuffer;
      address: NetAddress;
    }
    export interface UDPSocket {
      bind(address: NetAddress): Promise<void>;
      send(options: UDPSendOptions): Promise<void>;
      setExtraOptions(options: UDPExtraOptions): Promise<void>;
      close(): Promise<void>;
      on(type: 'message', callback: (info: SocketMessageInfo) => void): void;
    }
    function constructUDPSocketInstance(): UDPSocket;
    export interface EncodingBlob {
      data: Uint8Array;
      encodingFormat: number;
    }
    export interface TLSSocket {
      bind(address: NetAddress): Promise<void>;
      connect(options: TLSConnectOptions): Promise<void>;
      send(data: string | ArrayBuffer): Promise<void>;
      close(): Promise<void>;
      getRemoteCertificate(): Promise<EncodingBlob>;
      getProtocol(): Promise<string>;
      getCipherSuite(): Promise<Array<string>>;
      on(type: 'message', callback: (info: SocketMessageInfo) => void): void;
      on(type: 'close', callback: () => void): void;
      on(type: 'error', callback: (err: BusinessError) => void): void;
      off(type: 'message', callback?: (info: SocketMessageInfo) => void): void;
      off(type: 'close', callback?: () => void): void;
      off(type: 'error', callback?: (err: BusinessError) => void): void;
    }
    function constructTLSSocketInstance(): TLSSocket;
  }
}

declare module '@kit.ArkData' {
  export namespace preferences {
    export type ValueType = number | string | boolean;
    export interface Options {
      name: string;
    }
    export interface Preferences {
      getSync(key: string, defValue: ValueType): ValueType;
      putSync(key: string, value: ValueType): void;
      deleteSync(key: string): void;
      hasSync(key: string): boolean;
      flush(): Promise<void>;
    }
    function getPreferencesSync(context: object, options: Options): Preferences;
  }
}

declare module '@kit.AbilityKit' {
  export namespace common {
    export interface UIAbilityContext {
      filesDir: string;
      cacheDir: string;
    }
  }
}

/** The ArkUI @Observed class decorator: a plain pass-through outside the UI. */
declare function Observed(constructor: Function): void;

declare module '@kit.CoreFileKit' {
  export namespace fileIo {
    export interface Stat {
      size: number;
      mtime: number;
      isDirectory(): boolean;
    }
    export interface File {
      fd: number;
    }
    export interface OpenMode {
      READ_ONLY: number;
      READ_WRITE: number;
      WRITE_ONLY: number;
      CREATE: number;
      TRUNC: number;
      DIRECTORY: number;
    }
    export interface ListFilter {
      recursion?: boolean;
    }
    const OpenMode: OpenMode;
    function openSync(path: string, mode?: number): File;
    function closeSync(file: File): void;
    function readSync(fd: number, buffer: ArrayBuffer): number;
    function writeSync(fd: number, data: ArrayBuffer | Uint8Array): number;
    function statSync(pathOrFd: string | number): Stat;
    function mkdirSync(path: string, modeOrRecursion?: boolean | number): void;
    function unlinkSync(path: string): void;
    function listFileSync(path: string, filter?: ListFilter): Array<string>;
    function copyFileSync(src: string, dest: string): void;
    function copy(src: string, dest: string): Promise<void>;
  }
  export namespace fileUri {
    function getUriFromPath(path: string): string;
  }
  export namespace Environment {
    function getUserDownloadDir(): string;
  }
}

declare module 'libentry.so' {
  export interface Pointer {
    x: number;
    y: number;
    ok?: boolean;
  }
  const entry: {
    setScreen(width: number, height: number): boolean;
    moveTo(x: number, y: number): Pointer;
    button(button: number, down: boolean): boolean;
    wheel(dx: number, dy: number): boolean;
    key(code: string, down: boolean): boolean;
    requestAuthorization(): number;
    queryAuthorization(): number;
    releaseAll(): boolean;
    capsLock(): boolean;
  };
  export default entry;
}
