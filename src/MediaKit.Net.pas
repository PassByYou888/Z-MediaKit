unit MediaKit.Net;

{ Self-contained TCP/UDP socket layer for Z.Container.

  The RTSP and RTMP transports operate directly on sockets, so they cannot use
  a message-framed peer layer. This unit wraps the native socket API behind a
  small FPC/Delphi compatible interface and has no dependency beyond the RTL
  and Z.Core.

  Platform/compiler coverage:
    * FPC: Windows (WinSock2), Linux, Android, macOS/iOS (Darwin), FreeBSD
    * Delphi: Windows (WinSock2), Linux, macOS/iOS (Posix.*)

  Key properties:
    * IPv4 and IPv6 with hostname resolution through getaddrinfo.
    * Bounded connect timeout (non-blocking connect + select + SO_ERROR).
    * Non-blocking sockets with select-based read/write timeouts, so reader
      loops can observe their stop flags without platform-specific wakeups.
    * SIGPIPE suppression (MSG_NOSIGNAL on Linux/Android/FreeBSD,
      SO_NOSIGPIPE on Darwin).
    * 64-bit capable socket handles on 64-bit Windows.
    * Proper WinSock startup/cleanup for both FPC and Delphi. }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}

interface

uses
  SysUtils, Classes, Z.Core;

type
  {$IFDEF MSWINDOWS}
  TNetHandle = NativeUInt;
  {$ELSE}
  TNetHandle = LongInt;
  {$ENDIF}

  { Owned connected TCP socket. }
  TNetSocket = class
  private
    FHandle: TNetHandle;
    FClosed: Boolean;
  public
    constructor Create(AHandle: TNetHandle);
    destructor Destroy; override;
    procedure Close;
    function SendAll(const AData; ASize: Integer): Boolean; overload;
    function SendAll(const AData; ASize, ATimeoutMs: Integer): Boolean; overload;
    function SendBytes(const AData: TBytes): Boolean;
    { Returns >0 bytes read, 0 when the timeout expired without data,
      -1 when the peer closed the connection or an error occurred. }
    function RecvSome(var ABuf; AMaxSize, ATimeoutMs: Integer): Integer;
    { Reads exactly ASize bytes before ATimeoutMs expires. }
    function RecvExact(var ABuf; ASize, ATimeoutMs: Integer): Boolean;
    function Connected: Boolean;
    function PeerIP: string;
    property Handle: TNetHandle read FHandle;
  end;

  { Listening TCP socket (non-blocking accept on all platforms). }
  TNetListener = class
  private
    FHandle: TNetHandle;
    FClosed: Boolean;
    FBoundPort: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    function Listen(const AHost: string; APort: Integer): Boolean;
    { Waits up to ATimeoutMs for a connection. Returns nil on timeout. }
    function Accept(ATimeoutMs: Integer): TNetSocket;
    procedure Close;
    property Handle: TNetHandle read FHandle;
    property BoundPort: Integer read FBoundPort;
  end;

  { UDP socket used for RTP/RTCP when RTSP negotiates UDP transport. }
  TNetUdpSocket = class
  private
    FHandle: TNetHandle;
    FClosed: Boolean;
    FBoundPort: Integer;
    FFamily: Integer;
    FCacheValid: Boolean;
    FCacheHost: string;
    FCachePort: Integer;
    FCacheLen: Integer;
    FCacheData: array[0..127] of Byte;
  public
    constructor Create;
    destructor Destroy; override;
    function Bind(const AHost: string; APort: Integer): Boolean;
    function SendTo(const AHost: string; APort: Integer;
      const AData; ASize: Integer): Boolean;
    { Returns >0 bytes, 0 timeout, -1 error. }
    function RecvFrom(var ABuf; AMaxSize, ATimeoutMs: Integer;
      out AFromHost: string; out AFromPort: Integer): Integer;
    procedure Close;
    property Handle: TNetHandle read FHandle;
    property BoundPort: Integer read FBoundPort;
    property Family: Integer read FFamily;
  end;

function NetResolveIPv4(const AHost: string): LongWord;
function NetConnect(const AHost: string; APort: Integer;
  ATimeoutMs: Integer = 5000): TNetSocket;

implementation

uses
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    winsock2
    {$ELSE}
    Winapi.Windows, Winapi.WinSock2
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    BaseUnix, UnixType, Sockets
    {$ELSE}
    Posix.Base, Posix.UniStd, Posix.SysSocket, Posix.ArpaInet,
    Posix.NetinetIn, Posix.NetDB, Posix.NetinetTCP, Posix.Fcntl,
    Posix.SysSelect, Posix.StrOpts, Posix.SysTime, Posix.Errno
    {$ENDIF}
  {$ENDIF};

const
  cRecvPollMs = 100;
  cNetAfUnspec = 0;
  {$IFDEF MSWINDOWS}
  cNetAfInet = 2;
  cNetAfInet6 = 23;
  {$ELSE}
  cNetAfInet = AF_INET;
  cNetAfInet6 = AF_INET6;
  {$ENDIF}
  cNetSockStream = 1;
  cNetSockDgram = 2;
  cNetIpProtoTcp = 6;
  cNetIpProtoUdp = 17;
  cNetAiPassive = 1;
  {$IFDEF MSWINDOWS}
  cNetNiNumericHost = 2;
  cNetNiNumericServ = 8;
  {$ELSE}
    {$IF DEFINED(FPC) and (DEFINED(FREEBSD) or DEFINED(DARWIN) or
      DEFINED(IOS) or DEFINED(OPENBSD) or DEFINED(NETBSD))}
  cNetNiNumericHost = 2;
  cNetNiNumericServ = 8;
    {$ELSE}
  cNetNiNumericHost = 1;
  cNetNiNumericServ = 2;
    {$IFEND}
  {$ENDIF}
  cNetTcpNoDelay = 1;

type
  TNetResolvedAddr = record
    Family: Integer;
    AddrLen: Integer;
    AddrData: array[0..127] of Byte;
  end;
  TNetResolvedAddrArray = array of TNetResolvedAddr;

{$IFDEF MSWINDOWS}
type
  { Winsock addrinfo layout. Defined locally so FPC and Delphi use the same
    declarations and so FPC can import getaddrinfo from ws2_32 directly. }
  PNetWinAddrInfo = ^TNetWinAddrInfo;
  TNetWinAddrInfo = record
    ai_flags: LongInt;
    ai_family: LongInt;
    ai_socktype: LongInt;
    ai_protocol: LongInt;
    ai_addrlen: NativeUInt;
    ai_canonname: PAnsiChar;
    ai_addr: PSockAddr;
    ai_next: PNetWinAddrInfo;
  end;

function NetWinGetAddrInfo(const AName, AService: PAnsiChar;
  const AHints: PNetWinAddrInfo; out AResult: PNetWinAddrInfo): LongInt; stdcall;
  external 'ws2_32.dll' name 'getaddrinfo';
procedure NetWinFreeAddrInfo(AInfo: PNetWinAddrInfo); stdcall;
  external 'ws2_32.dll' name 'freeaddrinfo';
function NetWinGetNameInfo(const AAddr: PSockAddr; AAddrLen: LongInt;
  AHost: PAnsiChar; AHostLen: LongWord; AServ: PAnsiChar;
  AServLen: LongWord; AFlags: LongInt): LongInt; stdcall;
  external 'ws2_32.dll' name 'getnameinfo';

var
  GWinSockReady: Boolean = False;

procedure EnsureWinsock;
var
  wsa: TWSAData;
begin
  if GWinSockReady then
    Exit;
  if WSAStartup($0202, wsa) = 0 then
    GWinSockReady := True;
end;
{$ELSE}
  {$IFDEF FPC}
type
  { POSIX addrinfo is declared locally to avoid depending on the cNetDB
    package unit, which is missing from some FPC installations (e.g. macOS
    FPC 3.2.0). Field order differs between glibc/bionic and BSD/macOS. }
  PNetPosixAddrInfo = ^TNetPosixAddrInfo;
  TNetPosixAddrInfo = record
    ai_flags: LongInt;
    ai_family: LongInt;
    ai_socktype: LongInt;
    ai_protocol: LongInt;
    ai_addrlen: TSockLen;
    {$IF DEFINED(LINUX) or DEFINED(ANDROID)}
    ai_addr: PSockAddr;
    ai_canonname: PAnsiChar;
    {$ELSE}
    ai_canonname: PAnsiChar;
    ai_addr: PSockAddr;
    {$IFEND}
    ai_next: PNetPosixAddrInfo;
  end;

function NetPosixGetAddrInfo(const AName, AService: PAnsiChar;
  const AHints: PNetPosixAddrInfo; out AResult: PNetPosixAddrInfo): LongInt; cdecl;
  external 'c' name 'getaddrinfo';
procedure NetPosixFreeAddrInfo(AInfo: PNetPosixAddrInfo); cdecl;
  external 'c' name 'freeaddrinfo';
function NetPosixGetNameInfo(const AAddr: PSockAddr; AAddrLen: TSockLen;
  AHost: PAnsiChar; AHostLen: NativeUInt; AServ: PAnsiChar;
  AServLen: NativeUInt; AFlags: LongInt): LongInt; cdecl;
  external 'c' name 'getnameinfo';
  {$ENDIF}
{$ENDIF}

function NetTimeoutOrZero(ATimeoutMs: Integer): Integer; inline;
begin
  if ATimeoutMs < 0 then
    Result := 0
  else
    Result := ATimeoutMs;
end;

function NormalizeHost(const AHost: string): string;
begin
  Result := Trim(AHost);
  if (Length(Result) >= 2) and (Result[1] = '[') and
    (Result[Length(Result)] = ']') then
    Result := Copy(Result, 2, Length(Result) - 2);
end;

function Swap32(AValue: LongWord): LongWord; inline;
begin
  Result := ((AValue and $000000FF) shl 24) or
    ((AValue and $0000FF00) shl 8) or
    ((AValue and $00FF0000) shr 8) or
    ((AValue and $FF000000) shr 24);
end;

function NetHostToNet32(AValue: LongWord): LongWord; inline;
begin
  {$IFDEF FPC}
    {$IFDEF ENDIAN_LITTLE}
    Result := Swap32(AValue);
    {$ELSE}
    Result := AValue;
    {$ENDIF}
  {$ELSE}
    {$IF Defined(CPUX86) or Defined(CPUX64) or Defined(CPUARM)}
    Result := Swap32(AValue);
    {$ELSE}
    Result := AValue;
    {$ENDIF}
  {$ENDIF}
end;

function ParseIPv4Host(const AHost: string; out ANetValue: LongWord): Boolean;
var
  i, part, digits, value, octets: Integer;
  c: Char;
  hostValue: LongWord;
begin
  Result := False;
  ANetValue := 0;
  octets := 0;
  value := 0;
  digits := 0;
  hostValue := 0;
  for i := 1 to Length(AHost) + 1 do
    begin
      if i <= Length(AHost) then
        c := AHost[i]
      else
        c := '.';
      if c = '.' then
        begin
          if (digits = 0) or (value > 255) or (octets >= 4) then
            Exit;
          hostValue := (hostValue shl 8) or LongWord(value);
          Inc(octets);
          value := 0;
          digits := 0;
        end
      else if (c >= '0') and (c <= '9') then
        begin
          Inc(digits);
          if digits > 3 then
            Exit;
          value := value * 10 + Ord(c) - Ord('0');
        end
      else
        Exit;
    end;
  if octets <> 4 then
    Exit;
  ANetValue := NetHostToNet32(hostValue);
  Result := True;
end;

{ -------------------------------------------------------------------------- }
{ Platform error helpers                                                     }
{ -------------------------------------------------------------------------- }

function NetLastError: Integer;
begin
  {$IFDEF MSWINDOWS}
  Result := WSAGetLastError;
  {$ELSE}
    {$IFDEF FPC}
    Result := fpGetErrno;
    {$ELSE}
    Result := Posix.Errno.errno;
    {$ENDIF}
  {$ENDIF}
end;

function NetErrInterrupted(AError: Integer): Boolean;
begin
  {$IFDEF MSWINDOWS}
  Result := AError = WSAEINTR;
  {$ELSE}
    {$IFDEF FPC}
    Result := AError = ESysEINTR;
    {$ELSE}
    Result := AError = Posix.Errno.EINTR;
    {$ENDIF}
  {$ENDIF}
end;

function NetErrWouldBlock(AError: Integer): Boolean;
begin
  {$IFDEF MSWINDOWS}
  Result := AError = WSAEWOULDBLOCK;
  {$ELSE}
    {$IFDEF FPC}
    Result := (AError = ESysEAGAIN) or (AError = ESysEWOULDBLOCK);
    {$ELSE}
    Result := (AError = Posix.Errno.EAGAIN) or
      (AError = Posix.Errno.EWOULDBLOCK);
    {$ENDIF}
  {$ENDIF}
end;

function NetErrInProgress(AError: Integer): Boolean;
begin
  {$IFDEF MSWINDOWS}
  Result := (AError = WSAEWOULDBLOCK) or (AError = WSAEINPROGRESS) or
    (AError = WSAEALREADY);
  {$ELSE}
    {$IFDEF FPC}
    Result := (AError = ESysEINPROGRESS) or (AError = ESysEALREADY) or
      (AError = ESysEWOULDBLOCK);
    {$ELSE}
    Result := (AError = Posix.Errno.EINPROGRESS) or
      (AError = Posix.Errno.EALREADY) or (AError = Posix.Errno.EWOULDBLOCK);
    {$ENDIF}
  {$ENDIF}
end;

function NetErrAlreadyConnected(AError: Integer): Boolean;
begin
  {$IFDEF MSWINDOWS}
  Result := AError = WSAEISCONN;
  {$ELSE}
    {$IFDEF FPC}
    Result := AError = ESysEISCONN;
    {$ELSE}
    Result := AError = Posix.Errno.EISCONN;
    {$ENDIF}
  {$ENDIF}
end;

function NetSendFlags: Integer;
begin
  {$IFDEF MSWINDOWS}
  Result := 0;
  {$ELSE}
    {$IF Defined(DARWIN) or Defined(MACOS) or Defined(IOS)}
    Result := 0;
    {$ELSE}
      {$IFDEF FPC}
      Result := MSG_NOSIGNAL;
      {$ELSE}
      Result := Posix.SysSocket.MSG_NOSIGNAL;
      {$ENDIF}
    {$ENDIF}
  {$ENDIF}
end;

{ -------------------------------------------------------------------------- }
{ Raw native socket wrappers                                                 }
{ -------------------------------------------------------------------------- }

function NetNewSocket(AFamily, ASockType, AProtocol: Integer): TNetHandle;
begin
  {$IFDEF MSWINDOWS}
  EnsureWinsock;
    {$IFDEF FPC}
    Result := TNetHandle(winsock2.socket(AFamily, ASockType, AProtocol));
    {$ELSE}
    Result := TNetHandle(Winapi.WinSock2.socket(AFamily, ASockType, AProtocol));
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := TNetHandle(fpSocket(AFamily, ASockType, AProtocol));
    {$ELSE}
    Result := TNetHandle(Posix.SysSocket.socket(AFamily, ASockType, AProtocol));
    {$ENDIF}
  {$ENDIF}
end;

function NetHandleValid(AHandle: TNetHandle): Boolean;
begin
  {$IFDEF MSWINDOWS}
  Result := AHandle <> High(TNetHandle);
  {$ELSE}
  Result := AHandle >= 0;
  {$ENDIF}
end;

procedure NetCloseRaw(AHandle: TNetHandle);
begin
  if not NetHandleValid(AHandle) then
    Exit;
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    winsock2.closesocket(winsock2.TSocket(AHandle));
    {$ELSE}
    Winapi.WinSock2.closesocket(Winapi.WinSock2.TSocket(AHandle));
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    fpClose(LongInt(AHandle));
    {$ELSE}
    Posix.UniStd.__close(LongInt(AHandle));
    {$ENDIF}
  {$ENDIF}
end;

procedure NetShutdownRaw(AHandle: TNetHandle);
begin
  if not NetHandleValid(AHandle) then
    Exit;
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    winsock2.shutdown(winsock2.TSocket(AHandle), 2);
    {$ELSE}
    Winapi.WinSock2.shutdown(Winapi.WinSock2.TSocket(AHandle), 2);
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    fpShutdown(LongInt(AHandle), 2);
    {$ELSE}
    Posix.SysSocket.shutdown(LongInt(AHandle), 2);
    {$ENDIF}
  {$ENDIF}
end;

function NetBindRaw(AHandle: TNetHandle; AAddr: Pointer;
  AAddrLen: Integer): Integer;
begin
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.bind(winsock2.TSocket(AHandle),
      winsock2.PSockAddr(AAddr), AAddrLen);
    {$ELSE}
    Result := Winapi.WinSock2.bind(Winapi.WinSock2.TSocket(AHandle),
      Winapi.WinSock2.PSockAddr(AAddr)^, AAddrLen);
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := fpBind(LongInt(AHandle), PSockAddr(AAddr), TSockLen(AAddrLen));
    {$ELSE}
    Result := Posix.SysSocket.bind(LongInt(AHandle),
      PSockAddr(AAddr)^, AAddrLen);
    {$ENDIF}
  {$ENDIF}
end;

function NetConnectRaw(AHandle: TNetHandle; AAddr: Pointer;
  AAddrLen: Integer): Integer;
begin
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.connect(winsock2.TSocket(AHandle),
      winsock2.PSockAddr(AAddr), AAddrLen);
    {$ELSE}
    Result := Winapi.WinSock2.connect(Winapi.WinSock2.TSocket(AHandle),
      Winapi.WinSock2.PSockAddr(AAddr)^, AAddrLen);
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := fpConnect(LongInt(AHandle), PSockAddr(AAddr),
      TSockLen(AAddrLen));
    {$ELSE}
    Result := Posix.SysSocket.connect(LongInt(AHandle),
      PSockAddr(AAddr)^, AAddrLen);
    {$ENDIF}
  {$ENDIF}
end;

function NetListenRaw(AHandle: TNetHandle; ABacklog: Integer): Integer;
begin
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.listen(winsock2.TSocket(AHandle), ABacklog);
    {$ELSE}
    Result := Winapi.WinSock2.listen(Winapi.WinSock2.TSocket(AHandle),
      ABacklog);
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := fpListen(LongInt(AHandle), ABacklog);
    {$ELSE}
    Result := Posix.SysSocket.listen(LongInt(AHandle), ABacklog);
    {$ENDIF}
  {$ENDIF}
end;

function NetAcceptRaw(AHandle: TNetHandle; out AClient: TNetHandle): Boolean;
var
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    h: winsock2.TSocket;
    {$ELSE}
    h: Winapi.WinSock2.TSocket;
    {$ENDIF}
  {$ELSE}
  h: Integer;
    {$IFDEF FPC}
    sl: TSockLen;
    {$ELSE}
    sl: socklen_t;
    {$ENDIF}
  {$ENDIF}
  sa: array[0..127] of Byte;
begin
  Result := False;
  AClient := TNetHandle(0);
  FillChar(sa, SizeOf(sa), 0);
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    h := winsock2.accept(winsock2.TSocket(AHandle), nil, nil);
    if h = winsock2.INVALID_SOCKET then
      Exit;
    {$ELSE}
    h := Winapi.WinSock2.accept(Winapi.WinSock2.TSocket(AHandle), nil, nil);
    if h = Winapi.WinSock2.INVALID_SOCKET then
      Exit;
    {$ENDIF}
    AClient := TNetHandle(h);
  {$ELSE}
    {$IFDEF FPC}
    sl := SizeOf(sa);
    h := fpAccept(LongInt(AHandle), PSockAddr(@sa[0]), @sl);
    if h < 0 then
      Exit;
    {$ELSE}
    sl := SizeOf(sa);
    h := Posix.SysSocket.accept(LongInt(AHandle), PSockAddr(@sa[0])^, sl);
    if h < 0 then
      Exit;
    {$ENDIF}
    AClient := TNetHandle(h);
  {$ENDIF}
  Result := True;
end;

function NetSendRaw(AHandle: TNetHandle; ABuf: Pointer;
  ALength: Integer): Integer;
begin
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.send(winsock2.TSocket(AHandle), ABuf, ALength, 0);
    {$ELSE}
    Result := Winapi.WinSock2.send(Winapi.WinSock2.TSocket(AHandle),
      PByte(ABuf)^, ALength, 0);
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := Integer(fpSend(LongInt(AHandle), ABuf, ALength,
      NetSendFlags));
    {$ELSE}
    Result := Posix.SysSocket.send(LongInt(AHandle), PByte(ABuf)^,
      ALength, NetSendFlags);
    {$ENDIF}
  {$ENDIF}
end;

function NetRecvRaw(AHandle: TNetHandle; ABuf: Pointer;
  AMaxLength: Integer): Integer;
begin
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.recv(winsock2.TSocket(AHandle), ABuf, AMaxLength, 0);
    {$ELSE}
    Result := Winapi.WinSock2.recv(Winapi.WinSock2.TSocket(AHandle),
      PByte(ABuf)^, AMaxLength, 0);
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := Integer(fpRecv(LongInt(AHandle), ABuf, AMaxLength, 0));
    {$ELSE}
    Result := Posix.SysSocket.recv(LongInt(AHandle), PByte(ABuf)^,
      AMaxLength, 0);
    {$ENDIF}
  {$ENDIF}
end;

function NetSendToRaw(AHandle: TNetHandle; ABuf: Pointer; ALength: Integer;
  AAddr: Pointer; AAddrLen: Integer): Integer;
begin
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.sendto(winsock2.TSocket(AHandle), ABuf, ALength, 0,
      winsock2.PSockAddr(AAddr), AAddrLen);
    {$ELSE}
    Result := Winapi.WinSock2.sendto(Winapi.WinSock2.TSocket(AHandle),
      PByte(ABuf)^, ALength, 0, Winapi.WinSock2.PSockAddr(AAddr),
      AAddrLen);
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := Integer(fpSendTo(LongInt(AHandle), ABuf, ALength,
      NetSendFlags, PSockAddr(AAddr), TSockLen(AAddrLen)));
    {$ELSE}
    Result := Posix.SysSocket.sendto(LongInt(AHandle), PByte(ABuf)^,
      ALength, NetSendFlags, PSockAddr(AAddr)^, AAddrLen);
    {$ENDIF}
  {$ENDIF}
end;

function NetRecvFromRaw(AHandle: TNetHandle; ABuf: Pointer;
  AMaxLength: Integer; AAddr: Pointer; var AAddrLen: Integer): Integer;
var
  {$IFDEF MSWINDOWS}
  l: LongInt;
  {$ELSE}
    {$IFDEF FPC}
    l: TSockLen;
    {$ELSE}
    l: socklen_t;
    {$ENDIF}
  {$ENDIF}
begin
  l := AAddrLen;
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.recvfrom(winsock2.TSocket(AHandle), ABuf,
      AMaxLength, 0, winsock2.PSockAddr(AAddr), @l);
    {$ELSE}
    Result := Winapi.WinSock2.recvfrom(Winapi.WinSock2.TSocket(AHandle),
      PByte(ABuf)^, AMaxLength, 0, Winapi.WinSock2.PSockAddr(AAddr)^, l);
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := Integer(fpRecvFrom(LongInt(AHandle), ABuf, AMaxLength, 0,
      PSockAddr(AAddr), @l));
    {$ELSE}
    Result := Posix.SysSocket.recvfrom(LongInt(AHandle), PByte(ABuf)^,
      AMaxLength, 0, PSockAddr(AAddr)^, l);
    {$ENDIF}
  {$ENDIF}
  AAddrLen := l;
end;

function NetGetPeerNameRaw(AHandle: TNetHandle; AAddr: Pointer;
  var AAddrLen: Integer): Boolean;
var
  {$IFDEF MSWINDOWS}
  l: LongInt;
  {$ELSE}
    {$IFDEF FPC}
    l: TSockLen;
    {$ELSE}
    l: socklen_t;
    {$ENDIF}
  {$ENDIF}
begin
  l := AAddrLen;
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.getpeername(winsock2.TSocket(AHandle),
      winsock2.PSockAddr(AAddr)^, l) = 0;
    {$ELSE}
    Result := Winapi.WinSock2.getpeername(Winapi.WinSock2.TSocket(AHandle),
      Winapi.WinSock2.PSockAddr(AAddr)^, l) = 0;
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := fpGetPeerName(LongInt(AHandle), PSockAddr(AAddr), @l) = 0;
    {$ELSE}
    Result := Posix.SysSocket.getpeername(LongInt(AHandle),
      PSockAddr(AAddr)^, l) = 0;
    {$ENDIF}
  {$ENDIF}
  AAddrLen := l;
end;

function NetGetSockNameRaw(AHandle: TNetHandle; AAddr: Pointer;
  var AAddrLen: Integer): Boolean;
var
  {$IFDEF MSWINDOWS}
  l: LongInt;
  {$ELSE}
    {$IFDEF FPC}
    l: TSockLen;
    {$ELSE}
    l: socklen_t;
    {$ENDIF}
  {$ENDIF}
begin
  l := AAddrLen;
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.getsockname(winsock2.TSocket(AHandle),
      winsock2.PSockAddr(AAddr)^, l) = 0;
    {$ELSE}
    Result := Winapi.WinSock2.getsockname(Winapi.WinSock2.TSocket(AHandle),
      Winapi.WinSock2.PSockAddr(AAddr)^, l) = 0;
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := fpGetSockName(LongInt(AHandle), PSockAddr(AAddr), @l) = 0;
    {$ELSE}
    Result := Posix.SysSocket.getsockname(LongInt(AHandle),
      PSockAddr(AAddr)^, l) = 0;
    {$ENDIF}
  {$ENDIF}
  AAddrLen := l;
end;

function NetSetSockOptionRaw(AHandle: TNetHandle; ALevel, AOption: Integer;
  AValue: Pointer; ALength: Integer): Boolean;
begin
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.setsockopt(winsock2.TSocket(AHandle), ALevel,
      AOption, AValue, ALength) = 0;
    {$ELSE}
    Result := Winapi.WinSock2.setsockopt(Winapi.WinSock2.TSocket(AHandle),
      ALevel, AOption, PAnsiChar(AValue), ALength) = 0;
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := fpSetSockOpt(LongInt(AHandle), ALevel, AOption, AValue,
      TSockLen(ALength)) = 0;
    {$ELSE}
    Result := Posix.SysSocket.setsockopt(LongInt(AHandle), ALevel, AOption,
      PByte(AValue)^, ALength) = 0;
    {$ENDIF}
  {$ENDIF}
end;

function NetGetSockOptionRaw(AHandle: TNetHandle; ALevel, AOption: Integer;
  AValue: Pointer; var ALength: Integer): Boolean;
var
  {$IFDEF MSWINDOWS}
  l: LongInt;
  {$ELSE}
    {$IFDEF FPC}
    l: TSockLen;
    {$ELSE}
    l: socklen_t;
    {$ENDIF}
  {$ENDIF}
begin
  l := ALength;
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.getsockopt(winsock2.TSocket(AHandle), ALevel,
      AOption, AValue, l) = 0;
    {$ELSE}
    Result := Winapi.WinSock2.getsockopt(Winapi.WinSock2.TSocket(AHandle),
      ALevel, AOption, PAnsiChar(AValue), l) = 0;
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := fpGetSockOpt(LongInt(AHandle), ALevel, AOption, AValue,
      @l) = 0;
    {$ELSE}
    Result := Posix.SysSocket.getsockopt(LongInt(AHandle), ALevel, AOption,
      PByte(AValue)^, l) = 0;
    {$ENDIF}
  {$ENDIF}
  ALength := l;
end;

function NetGetSocketError(AHandle: TNetHandle): Integer;
var
  v: Integer;
  l: Integer;
begin
  v := 0;
  l := SizeOf(v);
  if NetGetSockOptionRaw(AHandle, SOL_SOCKET, SO_ERROR, @v, l) then
    Result := v
  else
    Result := NetLastError;
end;

function NetSetNonBlockRaw(AHandle: TNetHandle; AEnable: Boolean): Boolean;
var
  {$IFDEF MSWINDOWS}
  v: LongWord;
  {$ELSE}
  flags: LongInt;
  {$ENDIF}
begin
  {$IFDEF MSWINDOWS}
  if AEnable then
    v := 1
  else
    v := 0;
    {$IFDEF FPC}
    Result := winsock2.ioctlsocket(winsock2.TSocket(AHandle),
      LongInt(FIONBIO), @v) = 0;
    {$ELSE}
    Result := Winapi.WinSock2.ioctlsocket(
      Winapi.WinSock2.TSocket(AHandle), LongInt(FIONBIO), v) = 0;
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    flags := fpfcntl(LongInt(AHandle), F_GETFL, 0);
    if flags < 0 then
      Exit(False);
    if AEnable then
      flags := flags or O_NONBLOCK
    else
      flags := flags and not O_NONBLOCK;
    Result := fpfcntl(LongInt(AHandle), F_SETFL, flags) = 0;
    {$ELSE}
    flags := Posix.Fcntl.fcntl(LongInt(AHandle), Posix.Fcntl.F_GETFL);
    if flags < 0 then
      Exit(False);
    if AEnable then
      flags := flags or Posix.Fcntl.O_NONBLOCK
    else
      flags := flags and not Posix.Fcntl.O_NONBLOCK;
    Result := Posix.Fcntl.fcntl(LongInt(AHandle),
      Posix.Fcntl.F_SETFL, flags) = 0;
    {$ENDIF}
  {$ENDIF}
end;

procedure NetSetNoSigPipe(AHandle: TNetHandle);
var
  v: Integer;
begin
  {$IFDEF MSWINDOWS}
  // Winsock does not raise SIGPIPE.
  {$ELSE}
    {$IF Defined(DARWIN) or Defined(MACOS) or Defined(IOS)}
    v := 1;
    NetSetSockOptionRaw(AHandle, SOL_SOCKET, SO_NOSIGPIPE, @v, SizeOf(v));
    {$ENDIF}
  {$ENDIF}
end;

function NetSelectRaw(AHandle: TNetHandle; AWantRead, AWantWrite: Boolean;
  ATimeoutMs: Integer): Integer;
var
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    rs, ws: winsock2.TFDSet;
    tv: winsock2.TTimeVal;
    rp, wp: winsock2.PFDSet;
    {$ELSE}
    rs, ws: Winapi.WinSock2.TFdSet;
    tv: Winapi.WinSock2.TTimeVal;
    rp, wp: Winapi.WinSock2.PFdSet;
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    rs, ws: TFDSet;
    tv: TTimeVal;
    rp, wp: PFDSet;
    {$ELSE}
    rs, ws: Posix.SysSelect.fd_set;
    tv: Posix.SysTime.timeval;
    rp, wp: Posix.SysSelect.Pfd_set;
    {$ENDIF}
  {$ENDIF}
begin
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    winsock2.FD_ZERO(rs);
    winsock2.FD_ZERO(ws);
    if AWantRead then
      winsock2.FD_SET(winsock2.TSocket(AHandle), rs);
    if AWantWrite then
      winsock2.FD_SET(winsock2.TSocket(AHandle), ws);
    {$ELSE}
    Winapi.WinSock2.FD_ZERO(rs);
    Winapi.WinSock2.FD_ZERO(ws);
    if AWantRead then
      Winapi.WinSock2._FD_SET(Winapi.WinSock2.TSocket(AHandle), rs);
    if AWantWrite then
      Winapi.WinSock2._FD_SET(Winapi.WinSock2.TSocket(AHandle), ws);
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    fpFD_ZERO(rs);
    fpFD_ZERO(ws);
    if AWantRead then
      fpFD_SET(LongInt(AHandle), rs);
    if AWantWrite then
      fpFD_SET(LongInt(AHandle), ws);
    {$ELSE}
    Posix.SysSelect.FD_ZERO(rs);
    Posix.SysSelect.FD_ZERO(ws);
    if AWantRead then
      Posix.SysSelect._FD_SET(LongInt(AHandle), rs);
    if AWantWrite then
      Posix.SysSelect._FD_SET(LongInt(AHandle), ws);
    {$ENDIF}
  {$ENDIF}
  rp := nil;
  wp := nil;
  if AWantRead then rp := @rs;
  if AWantWrite then wp := @ws;
  tv.tv_sec := ATimeoutMs div 1000;
  tv.tv_usec := (ATimeoutMs mod 1000) * 1000;
  {$IFDEF MSWINDOWS}
    {$IFDEF FPC}
    Result := winsock2.select(0, rp, wp, nil, @tv);
    {$ELSE}
    Result := Winapi.WinSock2.select(0, rp, wp, nil, @tv);
    {$ENDIF}
  {$ELSE}
    {$IFDEF FPC}
    Result := fpSelect(LongInt(AHandle) + 1, rp, wp, nil, @tv);
    {$ELSE}
    Result := Posix.SysSelect.select(LongInt(AHandle) + 1, rp, wp, nil, @tv);
    {$ENDIF}
  {$ENDIF}
end;

function NetSelect(AHandle: TNetHandle; AWantRead, AWantWrite: Boolean;
  ATimeoutMs: Integer): Integer;
var
  deadline: TTimeTick;
  nowTick, rem: TTimeTick;
  err: Integer;
begin
  if ATimeoutMs < 0 then
    ATimeoutMs := 0;
  deadline := GetTimeTick + TTimeTick(ATimeoutMs);
  repeat
    if ATimeoutMs = 0 then
      rem := 0
    else
      begin
        nowTick := GetTimeTick;
        if nowTick >= deadline then
          rem := 0
        else
          begin
            rem := deadline - nowTick;
            if rem > TTimeTick(ATimeoutMs) then
              rem := TTimeTick(ATimeoutMs);
          end;
      end;
    Result := NetSelectRaw(AHandle, AWantRead, AWantWrite, Integer(rem));
    if Result >= 0 then
      Exit;
    err := NetLastError;
    if not NetErrInterrupted(err) then
      Exit(-1);
    if (ATimeoutMs > 0) and (GetTimeTick >= deadline) then
      Exit(0);
  until False;
end;

{ -------------------------------------------------------------------------- }
{ Address resolution and formatting                                          }
{ -------------------------------------------------------------------------- }

function AnsiCharsToString(const AChars: array of AnsiChar): string;
begin
  Result := string(AnsiString(PAnsiChar(@AChars[0])));
end;

function NetSockAddrToHostPort(AAddr: Pointer; AAddrLen: Integer;
  out AHost: string; out APort: Integer): Boolean;
var
  hostBuf: array[0..127] of AnsiChar;
  servBuf: array[0..31] of AnsiChar;
  rc: Integer;
begin
  Result := False;
  AHost := '';
  APort := 0;
  if (AAddr = nil) or (AAddrLen <= 0) then
    Exit;
  FillChar(hostBuf, SizeOf(hostBuf), 0);
  FillChar(servBuf, SizeOf(servBuf), 0);
  {$IFDEF MSWINDOWS}
  rc := NetWinGetNameInfo(PSockAddr(AAddr), AAddrLen, @hostBuf[0],
    SizeOf(hostBuf), @servBuf[0], SizeOf(servBuf),
    cNetNiNumericHost or cNetNiNumericServ);
  {$ELSE}
    {$IFDEF FPC}
    rc := NetPosixGetNameInfo(PSockAddr(AAddr), TSockLen(AAddrLen),
      PAnsiChar(@hostBuf[0]), NativeUInt(SizeOf(hostBuf)),
      PAnsiChar(@servBuf[0]), NativeUInt(SizeOf(servBuf)),
      cNetNiNumericHost or cNetNiNumericServ);
    {$ELSE}
    rc := Posix.NetDB.getnameinfo(PSockAddr(AAddr)^, AAddrLen,
      @hostBuf[0], SizeOf(hostBuf), @servBuf[0], SizeOf(servBuf),
      Posix.NetDB.NI_NUMERICHOST or Posix.NetDB.NI_NUMERICSERV);
    {$ENDIF}
  {$ENDIF}
  if rc = 0 then
    begin
      AHost := AnsiCharsToString(hostBuf);
      APort := StrToIntDef(AnsiCharsToString(servBuf), 0);
      Result := AHost <> '';
    end;
end;

function NetResolveAll(const AHost: string; APort: Integer;
  ASockType, AProtocol, AFlags, APreferredFamily: Integer;
  out AAddrs: TNetResolvedAddrArray): Boolean;
var
  hostA, servA: AnsiString;
  hostPtr, servPtr: PAnsiChar;
  n, i: Integer;
  len: Integer;
  {$IFDEF MSWINDOWS}
  hints: TNetWinAddrInfo;
  p, first: PNetWinAddrInfo;
  rc: LongInt;
  {$ELSE}
    {$IFDEF FPC}
    hints: TNetPosixAddrInfo;
    p, first: PNetPosixAddrInfo;
    {$ELSE}
    hints: Posix.NetDB.addrinfo;
    p, first: Posix.NetDB.Paddrinfo;
    {$ENDIF}
  rc: Integer;
  {$ENDIF}
begin
  Result := False;
  AAddrs := nil;
  if (APort < 0) or (APort > 65535) then
    Exit;
  hostA := AnsiString(Trim(AHost));
  servA := AnsiString(IntToStr(APort));
  if hostA = '' then
    hostPtr := nil
  else
    hostPtr := PAnsiChar(hostA);
  servPtr := PAnsiChar(servA);

  FillChar(hints, SizeOf(hints), 0);
  {$IFDEF MSWINDOWS}
  hints.ai_flags := AFlags;
  hints.ai_family := cNetAfUnspec;
  hints.ai_socktype := ASockType;
  hints.ai_protocol := AProtocol;
  first := nil;
  rc := NetWinGetAddrInfo(hostPtr, servPtr, @hints, first);
  {$ELSE}
    {$IFDEF FPC}
    hints.ai_flags := AFlags;
    hints.ai_family := cNetAfUnspec;
    hints.ai_socktype := ASockType;
    hints.ai_protocol := AProtocol;
    first := nil;
    rc := NetPosixGetAddrInfo(hostPtr, servPtr, @hints, first);
    {$ELSE}
    hints.ai_flags := AFlags;
    hints.ai_family := cNetAfUnspec;
    hints.ai_socktype := ASockType;
    hints.ai_protocol := AProtocol;
    first := nil;
    rc := Posix.NetDB.getaddrinfo(hostPtr, servPtr, hints, first);
    {$ENDIF}
  {$ENDIF}
  if rc <> 0 then
    Exit;

  n := 0;
  p := first;
  while p <> nil do
    begin
      {$IFDEF MSWINDOWS}
      len := Integer(p^.ai_addrlen);
      {$ELSE}
      len := Integer(p^.ai_addrlen);
      {$ENDIF}
      if ((APreferredFamily = cNetAfUnspec) or
        (p^.ai_family = APreferredFamily)) and
        (p^.ai_addr <> nil) and (len > 0) and (len <= 128) then
        begin
          SetLength(AAddrs, n + 1);
          FillChar(AAddrs[n], SizeOf(TNetResolvedAddr), 0);
          AAddrs[n].Family := p^.ai_family;
          AAddrs[n].AddrLen := len;
          CopyPtr(p^.ai_addr, @AAddrs[n].AddrData[0], len);
          Inc(n);
        end;
      p := p^.ai_next;
    end;

  {$IFDEF MSWINDOWS}
  if first <> nil then
    NetWinFreeAddrInfo(first);
  {$ELSE}
    {$IFDEF FPC}
    if first <> nil then
      NetPosixFreeAddrInfo(first);
    {$ELSE}
    if first <> nil then
      Posix.NetDB.freeaddrinfo(first^);
    {$ENDIF}
  {$ENDIF}
  Result := n > 0;
  if not Result then
    AAddrs := nil;
end;

function NetResolveIPv4(const AHost: string): LongWord;
var
  h, ipStr: string;
  addrs: TNetResolvedAddrArray;
  i, port: Integer;
  v: LongWord;
begin
  Result := 0;
  h := NormalizeHost(AHost);
  if (h = '') or (h = '*') or (h = '0.0.0.0') then
    begin
      Result := 0;
      Exit;
    end;
  if SameText(h, 'localhost') then
    h := '127.0.0.1';
  if ParseIPv4Host(h, v) then
    begin
      Result := v;
      Exit;
    end;
  if not NetResolveAll(h, 0, cNetSockStream, cNetIpProtoTcp, 0,
    cNetAfInet, addrs) then
    Exit;
  for i := 0 to High(addrs) do
    if (addrs[i].Family = cNetAfInet) and
      NetSockAddrToHostPort(@addrs[i].AddrData[0], addrs[i].AddrLen,
      ipStr, port) then
      if ParseIPv4Host(ipStr, v) then
        begin
          Result := v;
          Exit;
        end;
end;

{ -------------------------------------------------------------------------- }
{ Connected socket options                                                   }
{ -------------------------------------------------------------------------- }

procedure ConfigureConnectedSocket(AHandle: TNetHandle);
var
  v: Integer;
begin
  NetSetNoSigPipe(AHandle);
  v := 1;
  NetSetSockOptionRaw(AHandle, cNetIpProtoTcp, cNetTcpNoDelay, @v, SizeOf(v));
end;

{ -------------------------------------------------------------------------- }
{ TNetSocket                                                                 }
{ -------------------------------------------------------------------------- }

constructor TNetSocket.Create(AHandle: TNetHandle);
begin
  inherited Create;
  FHandle := AHandle;
  FClosed := not NetHandleValid(AHandle);
  if not FClosed then
    begin
      NetSetNonBlockRaw(FHandle, True);
      ConfigureConnectedSocket(FHandle);
    end;
end;

destructor TNetSocket.Destroy;
begin
  Close;
  inherited Destroy;
end;

procedure TNetSocket.Close;
var
  h: TNetHandle;
begin
  if FClosed then
    Exit;
  FClosed := True;
  h := FHandle;
  FHandle := TNetHandle(0);
  if NetHandleValid(h) then
    begin
      NetShutdownRaw(h);
      NetCloseRaw(h);
    end;
end;

function TNetSocket.SendAll(const AData; ASize: Integer): Boolean;
begin
  Result := SendAll(AData, ASize, 5000);
end;

function TNetSocket.SendAll(const AData; ASize, ATimeoutMs: Integer): Boolean;
var
  p: PByte;
  sent, err, waitMs: Integer;
  deadline: TTimeTick;
  nowTick: TTimeTick;
begin
  Result := False;
  if FClosed then
    Exit;
  if ASize <= 0 then
    Exit(True);
  p := @AData;
  deadline := GetTimeTick + TTimeTick(NetTimeoutOrZero(ATimeoutMs));
  while ASize > 0 do
    begin
      sent := NetSendRaw(FHandle, p, ASize);
      if sent > 0 then
        begin
          Inc(p, sent);
          Dec(ASize, sent);
          Continue;
        end;
      err := NetLastError;
      if (sent < 0) and NetErrInterrupted(err) then
        Continue;
      if (sent < 0) and NetErrWouldBlock(err) then
        begin
          nowTick := GetTimeTick;
          if nowTick >= deadline then
            Exit(False);
          waitMs := Integer(deadline - nowTick);
          if waitMs > 500 then
            waitMs := 500;
          if NetSelect(FHandle, False, True, waitMs) < 0 then
            Exit(False);
          Continue;
        end;
      if sent = 0 then
        Continue;
      Close;
      Exit(False);
    end;
  Result := True;
end;

function TNetSocket.SendBytes(const AData: TBytes): Boolean;
begin
  if Length(AData) = 0 then
    Result := Connected
  else
    Result := SendAll(AData[0], Length(AData));
end;

function TNetSocket.RecvSome(var ABuf; AMaxSize, ATimeoutMs: Integer): Integer;
var
  n, err, waitMs: Integer;
  deadline: TTimeTick;
  nowTick: TTimeTick;
begin
  Result := 0;
  if FClosed then
    Exit(-1);
  if AMaxSize <= 0 then
    Exit(0);
  deadline := GetTimeTick + TTimeTick(NetTimeoutOrZero(ATimeoutMs));
  repeat
    n := NetRecvRaw(FHandle, @ABuf, AMaxSize);
    if n > 0 then
      Exit(n);
    if n = 0 then
      Exit(-1);
    err := NetLastError;
    if NetErrInterrupted(err) then
      Continue;
    if not NetErrWouldBlock(err) then
      Exit(-1);
    nowTick := GetTimeTick;
    if nowTick >= deadline then
      Exit(0);
    waitMs := Integer(deadline - nowTick);
    if waitMs > cRecvPollMs then
      waitMs := cRecvPollMs;
    n := NetSelect(FHandle, True, False, waitMs);
    if n < 0 then
      Exit(-1);
    if n = 0 then
      begin
        if GetTimeTick >= deadline then
          Exit(0);
      end;
  until False;
end;

function TNetSocket.RecvExact(var ABuf; ASize, ATimeoutMs: Integer): Boolean;
var
  p: PByte;
  left, n: Integer;
  deadline: TTimeTick;
begin
  Result := False;
  if FClosed then
    Exit;
  if ASize <= 0 then
    Exit(True);
  p := @ABuf;
  left := ASize;
  deadline := GetTimeTick + TTimeTick(NetTimeoutOrZero(ATimeoutMs));
  while left > 0 do
    begin
      if GetTimeTick >= deadline then
        Exit(False);
      n := RecvSome(p^, left, cRecvPollMs);
      if n > 0 then
        begin
          Inc(p, n);
          Dec(left, n);
          Continue;
        end;
      if n < 0 then
        Exit(False);
      if GetTimeTick >= deadline then
        Exit(False);
    end;
  Result := True;
end;

function TNetSocket.Connected: Boolean;
begin
  Result := (not FClosed) and NetHandleValid(FHandle);
end;

function TNetSocket.PeerIP: string;
var
  sa: array[0..127] of Byte;
  len: Integer;
  port: Integer;
begin
  Result := '';
  if FClosed then
    Exit;
  FillChar(sa, SizeOf(sa), 0);
  len := SizeOf(sa);
  if NetGetPeerNameRaw(FHandle, @sa[0], len) then
    NetSockAddrToHostPort(@sa[0], len, Result, port);
end;

{ -------------------------------------------------------------------------- }
{ TNetListener                                                               }
{ -------------------------------------------------------------------------- }

constructor TNetListener.Create;
begin
  inherited Create;
  FHandle := TNetHandle(0);
  FClosed := True;
  FBoundPort := 0;
end;

destructor TNetListener.Destroy;
begin
  Close;
  inherited Destroy;
end;

function TNetListener.Listen(const AHost: string; APort: Integer): Boolean;
var
  host: string;
  addrs: TNetResolvedAddrArray;
  i, prefFamily, v, port: Integer;
  h: TNetHandle;
  sa: array[0..127] of Byte;
  saLen: Integer;
begin
  Result := False;
  Close;
  if (APort < 0) or (APort > 65535) then
    Exit;
  host := NormalizeHost(AHost);
  if (host = '') or (host = '*') then
    host := '0.0.0.0';
  if SameText(host, 'localhost') then
    host := '127.0.0.1';
  if host = '0.0.0.0' then
    prefFamily := cNetAfInet
  else if Pos(':', host) > 0 then
    prefFamily := cNetAfInet6
  else
    prefFamily := cNetAfUnspec;
  if not NetResolveAll(host, APort, cNetSockStream, cNetIpProtoTcp,
    cNetAiPassive, prefFamily, addrs) then
    Exit;

  for i := 0 to High(addrs) do
    begin
      h := NetNewSocket(addrs[i].Family, cNetSockStream, cNetIpProtoTcp);
      if not NetHandleValid(h) then
        Continue;
      v := 1;
      NetSetSockOptionRaw(h, SOL_SOCKET, SO_REUSEADDR, @v, SizeOf(v));
      if NetBindRaw(h, @addrs[i].AddrData[0], addrs[i].AddrLen) <> 0 then
        begin
          NetCloseRaw(h);
          Continue;
        end;
      if NetListenRaw(h, 64) <> 0 then
        begin
          NetCloseRaw(h);
          Continue;
        end;
      if not NetSetNonBlockRaw(h, True) then
        begin
          NetCloseRaw(h);
          Continue;
        end;
      FillChar(sa, SizeOf(sa), 0);
      saLen := SizeOf(sa);
      port := APort;
      if NetGetSockNameRaw(h, @sa[0], saLen) then
        begin
          host := '';
          if NetSockAddrToHostPort(@sa[0], saLen, host, port) then
            FBoundPort := port
          else
            FBoundPort := APort;
        end
      else
        FBoundPort := APort;
      FHandle := h;
      FClosed := False;
      Result := True;
      Exit;
    end;
end;

function TNetListener.Accept(ATimeoutMs: Integer): TNetSocket;
var
  client: TNetHandle;
  deadline: TTimeTick;
  nowTick: TTimeTick;
  waitMs: Integer;
  r, err: Integer;
begin
  Result := nil;
  if FClosed then
    Exit;
  deadline := GetTimeTick + TTimeTick(NetTimeoutOrZero(ATimeoutMs));
  repeat
    if NetAcceptRaw(FHandle, client) then
      begin
        Result := TNetSocket.Create(client);
        Exit;
      end;
    err := NetLastError;
    if NetErrInterrupted(err) then
      Continue;
    if not NetErrWouldBlock(err) then
      begin
        // Listener was closed or failed; avoid a hot spin.
        Sleep(10);
        if FClosed then
          Exit;
        Continue;
      end;
    nowTick := GetTimeTick;
    if nowTick >= deadline then
      Exit;
    waitMs := Integer(deadline - nowTick);
    if waitMs > cRecvPollMs then
      waitMs := cRecvPollMs;
    r := NetSelect(FHandle, True, False, waitMs);
    if r < 0 then
      begin
        if FClosed then
          Exit;
        Sleep(1);
      end;
  until False;
end;

procedure TNetListener.Close;
var
  h: TNetHandle;
begin
  if FClosed then
    Exit;
  FClosed := True;
  h := FHandle;
  FHandle := TNetHandle(0);
  if NetHandleValid(h) then
    begin
      NetShutdownRaw(h);
      NetCloseRaw(h);
    end;
end;

{ -------------------------------------------------------------------------- }
{ TNetUdpSocket                                                              }
{ -------------------------------------------------------------------------- }

constructor TNetUdpSocket.Create;
begin
  inherited Create;
  FHandle := TNetHandle(0);
  FClosed := True;
  FBoundPort := 0;
  FFamily := cNetAfInet;
  FCacheValid := False;
  FCacheHost := '';
  FCachePort := 0;
  FCacheLen := 0;
end;

destructor TNetUdpSocket.Destroy;
begin
  Close;
  inherited Destroy;
end;

function TNetUdpSocket.Bind(const AHost: string; APort: Integer): Boolean;
var
  host: string;
  addrs: TNetResolvedAddrArray;
  i, prefFamily, v, port: Integer;
  h: TNetHandle;
  sa: array[0..127] of Byte;
  saLen: Integer;
begin
  Result := False;
  Close;
  if (APort < 0) or (APort > 65535) then
    Exit;
  host := NormalizeHost(AHost);
  if (host = '') or (host = '*') then
    host := '0.0.0.0';
  if SameText(host, 'localhost') then
    host := '127.0.0.1';
  if host = '0.0.0.0' then
    prefFamily := cNetAfInet
  else if Pos(':', host) > 0 then
    prefFamily := cNetAfInet6
  else
    prefFamily := cNetAfUnspec;
  if not NetResolveAll(host, APort, cNetSockDgram, cNetIpProtoUdp,
    cNetAiPassive, prefFamily, addrs) then
    Exit;
  for i := 0 to High(addrs) do
    begin
      h := NetNewSocket(addrs[i].Family, cNetSockDgram, cNetIpProtoUdp);
      if not NetHandleValid(h) then
        Continue;
      NetSetNoSigPipe(h);
      v := 1;
      NetSetSockOptionRaw(h, SOL_SOCKET, SO_REUSEADDR, @v, SizeOf(v));
      if NetBindRaw(h, @addrs[i].AddrData[0], addrs[i].AddrLen) <> 0 then
        begin
          NetCloseRaw(h);
          Continue;
        end;
      if not NetSetNonBlockRaw(h, True) then
        begin
          NetCloseRaw(h);
          Continue;
        end;
      FillChar(sa, SizeOf(sa), 0);
      saLen := SizeOf(sa);
      port := APort;
      if NetGetSockNameRaw(h, @sa[0], saLen) then
        begin
          host := '';
          if NetSockAddrToHostPort(@sa[0], saLen, host, port) then
            FBoundPort := port
          else
            FBoundPort := APort;
        end
      else
        FBoundPort := APort;
      FHandle := h;
      FFamily := addrs[i].Family;
      FClosed := False;
      FCacheValid := False;
      Result := True;
      Exit;
    end;
end;

function TNetUdpSocket.SendTo(const AHost: string; APort: Integer;
  const AData; ASize: Integer): Boolean;
var
  host: string;
  addrs: TNetResolvedAddrArray;
  i, n: Integer;
  cand: Integer;
begin
  Result := False;
  if FClosed then
    Exit;
  if ASize <= 0 then
    Exit(True);
  host := NormalizeHost(AHost);
  if SameText(host, 'localhost') then
    host := '127.0.0.1';

  if FCacheValid and (FCachePort = APort) and (FCacheHost = host) then
    begin
      n := NetSendToRaw(FHandle, @AData, ASize, @FCacheData[0], FCacheLen);
      Result := n = ASize;
      Exit;
    end;

  if not NetResolveAll(host, APort, cNetSockDgram, cNetIpProtoUdp, 0,
    cNetAfUnspec, addrs) then
    Exit;
  cand := -1;
  for i := 0 to High(addrs) do
    if addrs[i].Family = FFamily then
      begin
        cand := i;
        Break;
      end;
  if cand < 0 then
    cand := 0;
  n := NetSendToRaw(FHandle, @AData, ASize,
    @addrs[cand].AddrData[0], addrs[cand].AddrLen);
  if n = ASize then
    begin
      FCacheValid := True;
      FCacheHost := host;
      FCachePort := APort;
      FCacheLen := addrs[cand].AddrLen;
      CopyPtr(@addrs[cand].AddrData[0], @FCacheData[0], FCacheLen);
    end;
  Result := n = ASize;
end;

function TNetUdpSocket.RecvFrom(var ABuf; AMaxSize, ATimeoutMs: Integer;
  out AFromHost: string; out AFromPort: Integer): Integer;
var
  sa: array[0..127] of Byte;
  saLen, n, err, waitMs: Integer;
  deadline: TTimeTick;
  nowTick: TTimeTick;
begin
  AFromHost := '';
  AFromPort := 0;
  Result := 0;
  if FClosed then
    Exit(-1);
  if AMaxSize <= 0 then
    Exit(0);
  deadline := GetTimeTick + TTimeTick(NetTimeoutOrZero(ATimeoutMs));
  repeat
    FillChar(sa, SizeOf(sa), 0);
    saLen := SizeOf(sa);
    n := NetRecvFromRaw(FHandle, @ABuf, AMaxSize, @sa[0], saLen);
    if n >= 0 then
      begin
        if n > 0 then
          NetSockAddrToHostPort(@sa[0], saLen, AFromHost, AFromPort);
        Exit(n);
      end;
    err := NetLastError;
    if NetErrInterrupted(err) then
      Continue;
    if not NetErrWouldBlock(err) then
      Exit(-1);
    nowTick := GetTimeTick;
    if nowTick >= deadline then
      Exit(0);
    waitMs := Integer(deadline - nowTick);
    if waitMs > cRecvPollMs then
      waitMs := cRecvPollMs;
    n := NetSelect(FHandle, True, False, waitMs);
    if n < 0 then
      Exit(-1);
    if n = 0 then
      begin
        if GetTimeTick >= deadline then
          Exit(0);
      end;
  until False;
end;

procedure TNetUdpSocket.Close;
var
  h: TNetHandle;
begin
  if FClosed then
    Exit;
  FClosed := True;
  h := FHandle;
  FHandle := TNetHandle(0);
  FCacheValid := False;
  if NetHandleValid(h) then
    begin
      NetShutdownRaw(h);
      NetCloseRaw(h);
    end;
end;

{ -------------------------------------------------------------------------- }
{ TNetSocket client connector                                                }
{ -------------------------------------------------------------------------- }

function NetConnect(const AHost: string; APort: Integer;
  ATimeoutMs: Integer): TNetSocket;
var
  host: string;
  addrs: TNetResolvedAddrArray;
  i, nAddrs, remaining, perTry, waitRes, soErr: Integer;
  h: TNetHandle;
  deadline: TTimeTick;
  nowTick: TTimeTick;
  connected: Boolean;
begin
  Result := nil;
  if (APort <= 0) or (APort > 65535) then
    Exit;
  host := NormalizeHost(AHost);
  if host = '' then
    Exit;
  if ATimeoutMs <= 0 then
    ATimeoutMs := 1;
  if not NetResolveAll(host, APort, cNetSockStream, cNetIpProtoTcp, 0,
    cNetAfUnspec, addrs) then
    Exit;
  nAddrs := Length(addrs);
  deadline := GetTimeTick + TTimeTick(ATimeoutMs);
  for i := 0 to nAddrs - 1 do
    begin
      nowTick := GetTimeTick;
      if nowTick >= deadline then
        Break;
      remaining := Integer(deadline - nowTick);
      if nAddrs > 1 then
        begin
          perTry := ATimeoutMs div nAddrs;
          if perTry < 300 then
            perTry := 300;
          if perTry < remaining then
            remaining := perTry;
        end;

      h := NetNewSocket(addrs[i].Family, cNetSockStream, cNetIpProtoTcp);
      if not NetHandleValid(h) then
        Continue;
      NetSetNoSigPipe(h);
      if not NetSetNonBlockRaw(h, True) then
        begin
          NetCloseRaw(h);
          Continue;
        end;

      connected := False;
      if NetConnectRaw(h, @addrs[i].AddrData[0], addrs[i].AddrLen) = 0 then
        connected := True
      else
        begin
          soErr := NetLastError;
          if NetErrAlreadyConnected(soErr) then
            connected := True
          else if NetErrInProgress(soErr) then
            begin
              nowTick := GetTimeTick;
              if nowTick >= deadline then
                waitRes := 0
              else
                begin
                  remaining := Integer(deadline - nowTick);
                  if nAddrs > 1 then
                    begin
                      perTry := ATimeoutMs div nAddrs;
                      if perTry < 300 then
                        perTry := 300;
                      if perTry < remaining then
                        remaining := perTry;
                    end;
                  waitRes := NetSelect(h, False, True, remaining);
                end;
              if waitRes > 0 then
                begin
                  soErr := NetGetSocketError(h);
                  connected := soErr = 0;
                end;
            end;
        end;

      if connected then
        begin
          ConfigureConnectedSocket(h);
          Result := TNetSocket.Create(h);
          Exit;
        end;
      NetCloseRaw(h);
    end;
end;

initialization
  {$IFDEF MSWINDOWS}
  EnsureWinsock;
  {$ENDIF}

finalization
  {$IFDEF MSWINDOWS}
  if GWinSockReady then
    begin
      WSACleanup;
      GWinSockReady := False;
    end;
  {$ENDIF}

end.
