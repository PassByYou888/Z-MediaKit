unit MediaKit.RTMP;

{ Pure Pascal RTMP 1.0 client for the Z.Container media family.

  Supports two directions over the same wire engine:
    - Push: publishes TContainerFileSource samples to an RTMP server
      (connect -> createStream -> publish) using legacy FLV tags for
      H.264/AVC and AAC/MP3, plus Enhanced RTMP tags for H.265/HEVC,
      FLAC and Opus.
    - Pull: plays a stream (connect -> createStream -> play), parses
      both legacy and Enhanced FLV video/audio tags and emits
      TStreamSample events for the container stream sink.

  The transport layer implements the RTMP handshake (C0/C1/C2),
  chunk stream multiplexing (fmt 0..3, extended timestamps, per-csid
  partial message reassembly), protocol control messages (Set Chunk
  Size, Window Ack Size, Set Peer Bandwidth, User Control Ping),
  AMF0 command encoding/decoding (connect/createStream/publish/play/
  onStatus/_result/_error) and FLV media tag packing/unpacking. }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}

interface

uses
  SysUtils, Classes, SyncObjs, Z.Core,
  MediaKit.Container.Types, MediaKit.Container.Codec, MediaKit.Stream, MediaKit.Net;

type
  TRtmpInfoProc = procedure(const AInfo: TStreamMediaInfo) of object;

  TAmfKind = (akNumber, akBool, akString, akObject, akNull, akUndefined,
    akArray, akOther);
  TAmfValue = class;
  TAmfProp = record
    Name: string;
    Value: TAmfValue;
  end;
  TAmfValueArray = array of TAmfValue;

  TAmfValue = class
  public
    Kind: TAmfKind;
    Num: Double;
    BoolVal: Boolean;
    Str: string;
    Props: array of TAmfProp;
    Items: TAmfValueArray;
    constructor Create(AKind: TAmfKind);
    destructor Destroy; override;
    function PropValue(const AName: string): TAmfValue;
    function PropStr(const AName: string): string;
    function PropNum(const AName: string; ADefault: Double): Double;
  end;

  { RTMP client. OnInfo is invoked once before the first OnSample. }
  TRtmpClient = class
  private
    FSock: TNetSocket;
    FBuf: TBytes;
    FPos: Integer;
    FLen: Integer;
    FInChunkSize: Integer;
    FOutChunkSize: Integer;
    FNextTxn: Integer;
    FStreamId: LongWord;
    FOnLog: TStreamLogProc;
    FOnSample: TStreamSampleProc;
    FOnInfo: TRtmpInfoProc;
    FStats: string;
    FChunks: array of record
      Csid: Integer;
      MsgLen: LongWord;
      MsgType: Byte;
      StreamId: LongWord;
      Timestamp: LongWord;
      Delta: LongWord;
      HasExt: Boolean;
      Buf: TBytes;
      Pos: Integer;
    end;
    FTmpIn: array of Byte;
    procedure Log(const AText: string);
    procedure ResetState;
    function CompactAndFill(ANeed: Integer; ADeadline: TTimeTick;
      out AClosed: Boolean): Boolean;
    function ReadRawBytes(ANeed: Integer; ADeadline: TTimeTick;
      out AClosed: Boolean; out AData: TBytes): Boolean;
    function ReadRawByte(ADeadline: TTimeTick; out AClosed: Boolean;
      out AValue: Byte): Boolean;
    function ReadRawChunk(ADeadline: TTimeTick; out AType: Byte;
      out AStreamId, ATs: LongWord; out APayload: TBytes;
      out AClosed: Boolean): Boolean;
    function ReadMessage(ATimeoutMs: Integer; out AType: Byte;
      out AStreamId, ATs: LongWord; out APayload: TBytes): Boolean;
    function SendMessage(ACsid: Byte; AType: Byte; AStreamId, ATs: LongWord;
      const APayload: TBytes): Boolean;
    function SendSetChunkSize(ASize: Integer): Boolean;
    function SendUserControlPingResponse(ATimestamp: LongWord): Boolean;
    function Handshake(ATimeoutMs: Integer; out AError: string): Boolean;
    function SendCommand(const APayload: TBytes; AStreamId: LongWord): Boolean;
    function WaitTransaction(ATxn: Integer; ATimeoutMs: Integer;
      out AValues: TAmfValueArray; out AError: string): Boolean;
    function WaitOnStatus(const AExpectedPrefix: string; ATimeoutMs: Integer;
      out AError: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Disconnect;
    function Push(const AUrl: string; const AInfo: TStreamMediaInfo;
      ASource: TContainerFileSource; ARealtime: Boolean;
      AStopFlag: PBoolean; ATimeoutMs: Integer; out AError: string): Boolean;
    function Pull(const AUrl: string; ATimeoutMs: Integer;
      AStopFlag: PBoolean; out AInfo: TStreamMediaInfo;
      out AError: string): Boolean;
    property OnLog: TStreamLogProc read FOnLog write FOnLog;
    property OnSample: TStreamSampleProc read FOnSample write FOnSample;
    property OnInfo: TRtmpInfoProc read FOnInfo write FOnInfo;
    property Stats: string read FStats;
    { Server-side transport helpers used by TRtmpServer connections. }
    function ServerAccept(ASock: TNetSocket; ATimeoutMs: Integer;
      out AError: string): Boolean;
    function RecvMessage(ATimeoutMs: Integer; out AType: Byte;
      out AStreamId, ATs: LongWord; out APayload: TBytes): Boolean;
    function SendServerMessage(ACsid: Byte; AType: Byte; AStreamId,
      ATs: LongWord; const APayload: TBytes): Boolean;
    function SendChunkSizeNow(ASize: Integer): Boolean;
  end;

  TRtmpServer = class;
  TRtmpRoom = class;

  TRtmpTag = record
    MsgType: Byte;
    Ts: LongWord;
    Data: TBytes;
  end;
  TRtmpTagArray = array of TRtmpTag;

  { One TCP connection accepted by TRtmpServer. The same object first
    negotiates the RTMP handshake/commands and then becomes either a
    publisher (reads media tags) or a player (writer thread drains queue). }
  TRtmpServerConn = class
  public
    Server: TRtmpServer;
    Sock: TNetSocket;
    Transport: TRtmpClient;
    App: string;
    StreamName: string;
    Room: TRtmpRoom;
    Role: Integer; { 0=negotiating, 1=publisher, 2=player }
    StopFlag: Boolean;
    ClosedFlag: Boolean;
    WriterStarted: Boolean;
    WriterDone: Boolean;
    QueueClosed: Boolean;
    QueueLock: TCriticalSection;
    Queue: TRtmpTagArray;
    QueueHead: Integer;
    constructor Create(AServer: TRtmpServer; ASock: TNetSocket);
    destructor Destroy; override;
    procedure Run;
    procedure Enqueue(AType: Byte; ATs: LongWord; const APayload: TBytes);
    procedure CloseQueue;
    function Dequeue(out ATag: TRtmpTag): Boolean;
    procedure WriterLoop;
    procedure ReaderLoop;
  end;

  { One published RTMP path. All fields are protected by TRtmpServer.FLock. }
  TRtmpRoom = class
  public
    Key: string;
    Publisher: TRtmpServerConn;
    Meta: TBytes;
    HasMeta: Boolean;
    VideoSeq: TBytes;
    HasVideoSeq: Boolean;
    AudioSeqs: array of TBytes;
    Gop: TRtmpTagArray;
    GopBytes: Integer;
    Players: array of TRtmpServerConn;
    constructor Create(const AKey: string);
  end;

  { Minimal in-process RTMP server supporting legacy and Enhanced RTMP
    push/pull for H.264/H.265/AAC/MP3/FLAC/Opus without external tools. }
  TRtmpServer = class
  private
    FListener: TNetListener;
    FLock: TCriticalSection;
    FRooms: array of TRtmpRoom;
    FConns: array of TRtmpServerConn;
    FStop: Boolean;
    FPort: Integer;
    FOnLog: TStreamLogProc;
    FStats: string;
    FTagCount: Integer;
    procedure Log(const AText: string);
    procedure AcceptLoop;
    procedure AddConn(C: TRtmpServerConn);
    procedure RemoveConn(C: TRtmpServerConn);
    function FindRoom(const AKey: string): TRtmpRoom;
    function FindOrCreateRoom(const AKey: string): TRtmpRoom;
    procedure PublisherGone(ARoom: TRtmpRoom; C: TRtmpServerConn);
    procedure Broadcast(ARoom: TRtmpRoom; AType: Byte; ATs: LongWord;
      const APayload: TBytes);
    function RegisterPublisher(ARoom: TRtmpRoom;
      C: TRtmpServerConn): Boolean;
    function RegisterPlayer(ARoom: TRtmpRoom;
      C: TRtmpServerConn): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function Start(const AHost: string; APort: Integer): Boolean;
    procedure Stop;
    function Active: Boolean;
    property OnLog: TStreamLogProc read FOnLog write FOnLog;
    property Port: Integer read FPort;
    property Stats: string read FStats;
  end;

{ URL helper used by both client and higher level tools. }
function RtmpParseUrl(const AUrl: string; out AHost: string; out APort: Integer;
  out AApp, AStream: string; out AError: string): Boolean;

implementation

const
  cRtmpDefaultPort = 1935;
  cRtmpChunkDefault = 128;
  cRtmpChunkPreferred = 4096;

{ -------------------------------------------------------------------------- }
{ Byte buffer helper                                                         }
{ -------------------------------------------------------------------------- }

type
  TBuf = class
  public
    Data: TBytes;
    Len: Integer;
    procedure Reserve(AExtra: Integer);
    procedure AddByte(AValue: Byte);
    procedure AddBytes(const AData: TBytes; AOffset: Integer; ACount: Integer);
    procedure AddRawStr(const AText: string);
    procedure AddAmfString16(const AText: string);
    procedure AddBE16(AValue: Word);
    procedure AddBE24(AValue: LongWord);
    procedure AddBE32(AValue: LongWord);
    procedure AddLE32(AValue: LongWord);
    procedure AddDoubleBE(AValue: Double);
    procedure AddStringValue(const AText: string);
    procedure AddNumberValue(AValue: Double);
    procedure AddBoolValue(AValue: Boolean);
    procedure AddNullValue;
    procedure AddObjectStart;
    procedure AddPropName(const AName: string);
    procedure AddObjectEnd;
    procedure AddEcmaStart(APropCount: LongWord);
    function ToBytes: TBytes;
  end;

procedure TBuf.Reserve(AExtra: Integer);
var
  need: Integer;
begin
  need := Len + AExtra;
  if need > Length(Data) then
    SetLength(Data, need + 256);
end;

procedure TBuf.AddByte(AValue: Byte);
begin
  Reserve(1);
  Data[Len] := AValue;
  Inc(Len);
end;

procedure TBuf.AddBytes(const AData: TBytes; AOffset, ACount: Integer);
begin
  if ACount <= 0 then
    Exit;
  Reserve(ACount);
  CopyPtr(@AData[AOffset], @Data[Len], ACount);
  Inc(Len, ACount);
end;

procedure TBuf.AddRawStr(const AText: string);
var
  n: Integer;
  {$IFNDEF FPC}
  u: UTF8String;
  {$ENDIF}
begin
  {$IFDEF FPC}
  n := Length(AText);
  if n <= 0 then
    Exit;
  Reserve(n);
  CopyPtr(@AText[1], @Data[Len], n);
  {$ELSE}
  u := UTF8Encode(AText);
  n := Length(u);
  if n <= 0 then
    Exit;
  Reserve(n);
  CopyPtr(@u[1], @Data[Len], n);
  {$ENDIF}
  Inc(Len, n);
end;

procedure TBuf.AddAmfString16(const AText: string);
var
  n: Integer;
  {$IFNDEF FPC}
  u: UTF8String;
  {$ENDIF}
begin
  {$IFDEF FPC}
  n := Length(AText);
  if n > 65535 then n := 65535;
  AddBE16(Word(n));
  if n > 0 then
    begin
      Reserve(n);
      CopyPtr(@AText[1], @Data[Len], n);
      Inc(Len, n);
    end;
  {$ELSE}
  u := UTF8Encode(AText);
  n := Length(u);
  if n > 65535 then n := 65535;
  AddBE16(Word(n));
  if n > 0 then
    begin
      Reserve(n);
      CopyPtr(@u[1], @Data[Len], n);
      Inc(Len, n);
    end;
  {$ENDIF}
end;

procedure TBuf.AddBE16(AValue: Word);
begin
  AddByte(Byte(AValue shr 8));
  AddByte(Byte(AValue and $FF));
end;

procedure TBuf.AddBE24(AValue: LongWord);
begin
  AddByte(Byte(AValue shr 16));
  AddByte(Byte(AValue shr 8));
  AddByte(Byte(AValue and $FF));
end;

procedure TBuf.AddBE32(AValue: LongWord);
begin
  AddByte(Byte(AValue shr 24));
  AddByte(Byte(AValue shr 16));
  AddByte(Byte(AValue shr 8));
  AddByte(Byte(AValue and $FF));
end;

procedure TBuf.AddLE32(AValue: LongWord);
begin
  AddByte(Byte(AValue and $FF));
  AddByte(Byte(AValue shr 8));
  AddByte(Byte(AValue shr 16));
  AddByte(Byte(AValue shr 24));
end;

procedure TBuf.AddDoubleBE(AValue: Double);
var
  raw: array[0..7] of Byte;
  i: Integer;
begin
  CopyPtr(@AValue, @raw[0], 8);
  Reserve(8);
  for i := 7 downto 0 do
    begin
      Data[Len] := raw[i];
      Inc(Len);
    end;
end;

procedure TBuf.AddStringValue(const AText: string);
begin
  AddByte($02);
  AddAmfString16(AText);
end;

procedure TBuf.AddNumberValue(AValue: Double);
begin
  AddByte($00);
  AddDoubleBE(AValue);
end;

procedure TBuf.AddBoolValue(AValue: Boolean);
begin
  AddByte($01);
  if AValue then AddByte(1) else AddByte(0);
end;

procedure TBuf.AddNullValue;
begin
  AddByte($05);
end;

procedure TBuf.AddObjectStart;
begin
  AddByte($03);
end;

procedure TBuf.AddPropName(const AName: string);
begin
  AddAmfString16(AName);
end;

procedure TBuf.AddObjectEnd;
begin
  AddByte(0);
  AddByte(0);
  AddByte($09);
end;

procedure TBuf.AddEcmaStart(APropCount: LongWord);
begin
  AddByte($08);
  AddBE32(APropCount);
end;

function TBuf.ToBytes: TBytes;
begin
  SetLength(Result, Len);
  if Len > 0 then
    CopyPtr(@Data[0], @Result[0], Len);
end;

{ -------------------------------------------------------------------------- }
{ AMF0 decoder                                                               }
{ -------------------------------------------------------------------------- }

constructor TAmfValue.Create(AKind: TAmfKind);
begin
  inherited Create;
  Kind := AKind;
  Num := 0;
  BoolVal := False;
  Str := '';
end;

destructor TAmfValue.Destroy;
var
  i: Integer;
begin
  for i := 0 to High(Props) do
    Props[i].Value.Free;
  for i := 0 to High(Items) do
    Items[i].Free;
  inherited Destroy;
end;

function TAmfValue.PropValue(const AName: string): TAmfValue;
var
  i: Integer;
begin
  Result := nil;
  for i := 0 to High(Props) do
    if SameText(Props[i].Name, AName) then
      begin
        Result := Props[i].Value;
        Exit;
      end;
end;

function TAmfValue.PropStr(const AName: string): string;
var
  v: TAmfValue;
begin
  Result := '';
  v := PropValue(AName);
  if (v <> nil) and (v.Kind = akString) then
    Result := v.Str;
end;

function TAmfValue.PropNum(const AName: string; ADefault: Double): Double;
var
  v: TAmfValue;
begin
  Result := ADefault;
  v := PropValue(AName);
  if (v <> nil) and (v.Kind = akNumber) then
    Result := v.Num;
end;

procedure AmfFreeValues(var AValues: TAmfValueArray);
var
  i: Integer;
begin
  for i := 0 to High(AValues) do
    AValues[i].Free;
  AValues := nil;
end;

function ReadU16BE(const B: TBytes; AOff: Integer): Word;
begin
  Result := (Word(B[AOff]) shl 8) or B[AOff + 1];
end;

function ReadU32BE(const B: TBytes; AOff: Integer): LongWord;
begin
  Result := (LongWord(B[AOff]) shl 24) or (LongWord(B[AOff + 1]) shl 16) or
    (LongWord(B[AOff + 2]) shl 8) or LongWord(B[AOff + 3]);
end;

function ReadDoubleBE(const B: TBytes; AOff: Integer): Double;
var
  raw: array[0..7] of Byte;
  i: Integer;
begin
  for i := 0 to 7 do
    raw[i] := B[AOff + 7 - i];
  CopyPtr(@raw[0], @Result, 8);
end;

function WireBytesToStr(const B: TBytes; AOff, ALen: Integer): string;
{$IFNDEF FPC}
var
  u: UTF8String;
{$ENDIF}
begin
  Result := '';
  if ALen <= 0 then
    Exit;
  {$IFDEF FPC}
  SetLength(Result, ALen);
  CopyPtr(@B[AOff], @Result[1], ALen);
  {$ELSE}
  SetLength(u, ALen);
  CopyPtr(@B[AOff], @u[1], ALen);
  Result := UTF8ToString(u);
  {$ENDIF}
end;

function AmfDecodeValue(const B: TBytes; var P: Integer): TAmfValue;
var
  marker: Byte;
  len, i: Integer;
  propName: string;
  item: TAmfValue;
  keep: array[0..7] of Byte;
begin
  Result := nil;
  if P >= Length(B) then
    Exit;
  marker := B[P];
  Inc(P);
  case marker of
    $00:
      begin
        Result := TAmfValue.Create(akNumber);
        if P + 8 <= Length(B) then
          Result.Num := ReadDoubleBE(B, P)
        else
          Result.Num := 0;
        Inc(P, 8);
      end;
    $01:
      begin
        Result := TAmfValue.Create(akBool);
        if P < Length(B) then
          begin
            Result.BoolVal := B[P] <> 0;
            Inc(P);
          end;
      end;
    $02:
      begin
        Result := TAmfValue.Create(akString);
        if P + 2 <= Length(B) then
          begin
            len := ReadU16BE(B, P);
            Inc(P, 2);
          end
        else
          len := 0;
        if P + len > Length(B) then len := Length(B) - P;
        if len < 0 then len := 0;
        Result.Str := WireBytesToStr(B, P, len);
        Inc(P, len);
      end;
    $03, $08:
      begin
        if marker = $08 then
          begin
            if P + 4 <= Length(B) then
              Inc(P, 4);
          end;
        Result := TAmfValue.Create(akObject);
        while P <= Length(B) do
          begin
            if P >= Length(B) then
              Break;
            if (B[P] = 0) and (P + 1 < Length(B)) and (B[P + 1] = 0) then
              begin
                Inc(P, 2);
                if (P < Length(B)) and (B[P] = $09) then
                  Inc(P);
                Break;
              end;
            if P + 2 > Length(B) then
              Break;
            len := ReadU16BE(B, P);
            Inc(P, 2);
            if P + len > Length(B) then
              Break;
            propName := WireBytesToStr(B, P, len);
            Inc(P, len);
            item := AmfDecodeValue(B, P);
            if item = nil then
              Break;
            SetLength(Result.Props, Length(Result.Props) + 1);
            Result.Props[High(Result.Props)].Name := propName;
            Result.Props[High(Result.Props)].Value := item;
          end;
      end;
    $05:
      Result := TAmfValue.Create(akNull);
    $06:
      Result := TAmfValue.Create(akUndefined);
    $0A:
      begin
        Result := TAmfValue.Create(akArray);
        if P + 4 <= Length(B) then
          len := Integer(ReadU32BE(B, P))
        else
          len := 0;
        Inc(P, 4);
        if len < 0 then len := 0;
        SetLength(Result.Items, len);
        for i := 0 to len - 1 do
          begin
            if P >= Length(B) then
              Break;
            Result.Items[i] := AmfDecodeValue(B, P);
          end;
      end;
    $0B:
      begin
        Result := TAmfValue.Create(akNumber);
        if P + 10 <= Length(B) then
          begin
            Result.Num := ReadDoubleBE(B, P);
            Inc(P, 10);
          end;
      end;
    $07:
      begin
        Result := TAmfValue.Create(akNumber);
        if P + 2 <= Length(B) then
          Inc(P, 2);
      end;
    $0C:
      begin
        Result := TAmfValue.Create(akString);
        if P + 4 <= Length(B) then
          begin
            len := Integer(ReadU32BE(B, P));
            Inc(P, 4);
          end
        else
          len := 0;
        if P + len > Length(B) then len := Length(B) - P;
        if len < 0 then len := 0;
        Result.Str := WireBytesToStr(B, P, len);
        Inc(P, len);
      end;
  else
    begin
      Result := TAmfValue.Create(akOther);
      keep[0] := marker;
    end;
  end;
end;

function AmfDecodeAll(const B: TBytes; out AValues: TAmfValueArray): Boolean;
var
  p: Integer;
  v: TAmfValue;
begin
  AValues := nil;
  Result := True;
  p := 0;
  while p < Length(B) do
    begin
      v := AmfDecodeValue(B, p);
      if v = nil then
        Break;
      SetLength(AValues, Length(AValues) + 1);
      AValues[High(AValues)] := v;
    end;
  Result := Length(AValues) > 0;
end;

{ -------------------------------------------------------------------------- }
{ URL parsing                                                                }
{ -------------------------------------------------------------------------- }

function RtmpParseUrl(const AUrl: string; out AHost: string; out APort: Integer;
  out AApp, AStream: string; out AError: string): Boolean;
var
  u, rest, path, seg: string;
  p, q: Integer;
begin
  Result := False;
  AHost := '';
  APort := cRtmpDefaultPort;
  AApp := '';
  AStream := '';
  AError := '';
  u := Trim(AUrl);
  if LowerCase(Copy(u, 1, 7)) <> 'rtmp://' then
    begin
      AError := 'invalid RTMP URL (must start with rtmp://): ' + AUrl;
      Exit;
    end;
  rest := Copy(u, 8, MaxInt);
  p := Pos('/', rest);
  if p > 0 then
    begin
      path := Copy(rest, p + 1, MaxInt);
      rest := Copy(rest, 1, p - 1);
    end
  else
    path := '';
  q := Pos(':', rest);
  if q > 0 then
    begin
      AHost := Copy(rest, 1, q - 1);
      APort := StrToIntDef(Copy(rest, q + 1, MaxInt), cRtmpDefaultPort);
    end
  else
    AHost := rest;
  while (Length(path) > 0) and (path[Length(path)] = '/') do
    Delete(path, Length(path), 1);
  if AHost = '' then
    begin
      AError := 'missing RTMP host';
      Exit;
    end;
  if path = '' then
    path := 'live';
  p := 0;
  for q := 1 to Length(path) do
    if path[q] = '/' then p := q;
  if p > 0 then
    begin
      AApp := Copy(path, 1, p - 1);
      AStream := Copy(path, p + 1, MaxInt);
    end
  else
    begin
      AApp := path;
      AStream := path;
    end;
  if AApp = '' then AApp := 'live';
  if AStream = '' then AStream := AApp;
  seg := '';
  Result := True;
end;

{ -------------------------------------------------------------------------- }
{ TRtmpClient: low level I/O                                                 }
{ -------------------------------------------------------------------------- }

constructor TRtmpClient.Create;
begin
  inherited Create;
  FSock := nil;
  FInChunkSize := cRtmpChunkDefault;
  FOutChunkSize := cRtmpChunkDefault;
  FNextTxn := 0;
  FStreamId := 0;
  FStats := '';
end;

destructor TRtmpClient.Destroy;
begin
  Disconnect;
  inherited Destroy;
end;

procedure TRtmpClient.Disconnect;
begin
  if FSock <> nil then
    begin
      FSock.Free;
      FSock := nil;
    end;
  FBuf := nil;
  FPos := 0;
  FLen := 0;
  FChunks := nil;
end;

procedure TRtmpClient.Log(const AText: string);
begin
  if Assigned(FOnLog) then
    FOnLog(AText);
end;

procedure TRtmpClient.ResetState;
begin
  FBuf := nil;
  FPos := 0;
  FLen := 0;
  FInChunkSize := cRtmpChunkDefault;
  FOutChunkSize := cRtmpChunkDefault;
  FNextTxn := 1;
  FStreamId := 0;
  FChunks := nil;
end;

function TRtmpClient.CompactAndFill(ANeed: Integer; ADeadline: TTimeTick;
  out AClosed: Boolean): Boolean;
var
  n, waitMs: Integer;
begin
  AClosed := False;
  Result := False;
  while FLen - FPos < ANeed do
    begin
      if FPos > 0 then
        begin
          if FLen > FPos then
            CopyPtr(@FBuf[FPos], @FBuf[0], FLen - FPos);
          Dec(FLen, FPos);
          FPos := 0;
        end;
      if Integer(ADeadline - GetTimeTick) <= 0 then
        Exit;
      if Length(FBuf) < FLen + 16384 then
        SetLength(FBuf, FLen + 65536);
      waitMs := Integer(ADeadline - GetTimeTick);
      if waitMs > 100 then waitMs := 100;
      if waitMs < 1 then waitMs := 1;
      n := FSock.RecvSome(FBuf[FLen], Length(FBuf) - FLen, waitMs);
      if n < 0 then
        begin
          AClosed := True;
          Exit;
        end;
      if n > 0 then
        Inc(FLen, n);
    end;
  Result := True;
end;

function TRtmpClient.ReadRawBytes(ANeed: Integer; ADeadline: TTimeTick;
  out AClosed: Boolean; out AData: TBytes): Boolean;
begin
  Result := False;
  AData := nil;
  if ANeed < 0 then
    Exit;
  if not CompactAndFill(ANeed, ADeadline, AClosed) then
    Exit;
  SetLength(AData, ANeed);
  if ANeed > 0 then
    CopyPtr(@FBuf[FPos], @AData[0], ANeed);
  Inc(FPos, ANeed);
  if FPos >= FLen then
    begin
      FPos := 0;
      FLen := 0;
    end;
  Result := True;
end;

function TRtmpClient.ReadRawByte(ADeadline: TTimeTick; out AClosed: Boolean;
  out AValue: Byte): Boolean;
var
  d: TBytes;
begin
  Result := ReadRawBytes(1, ADeadline, AClosed, d);
  if Result then
    AValue := d[0]
  else
    AValue := 0;
end;

function FindChunkState(ACsid: Integer): Integer;
begin
  Result := -1;
end;

function TRtmpClient.ReadRawChunk(ADeadline: TTimeTick; out AType: Byte;
  out AStreamId, ATs: LongWord; out APayload: TBytes;
  out AClosed: Boolean): Boolean;
var
  b, fmt, csid, idx, i: Integer;
  b0: Byte;
  hdr, ext, chunk: TBytes;
  tsField, extVal, remaining, dataLen: LongWord;
begin
  Result := False;
  AType := 0;
  AStreamId := 0;
  ATs := 0;
  APayload := nil;
  AClosed := False;
  while True do
    begin
      if not ReadRawByte(ADeadline, AClosed, b0) then
        Exit;
      fmt := (b0 shr 6) and 3;
      csid := b0 and $3F;
      if csid = 0 then
        begin
          if not ReadRawByte(ADeadline, AClosed, b0) then Exit;
          csid := 64 + b0;
        end
      else if csid = 1 then
        begin
          if not ReadRawBytes(2, ADeadline, AClosed, hdr) then Exit;
          csid := 64 + hdr[0] + 256 * hdr[1];
        end;
      idx := -1;
      for i := 0 to High(FChunks) do
        if FChunks[i].Csid = csid then
          begin
            idx := i;
            Break;
          end;
      if idx < 0 then
        begin
          SetLength(FChunks, Length(FChunks) + 1);
          idx := High(FChunks);
          FChunks[idx].Csid := csid;
          FChunks[idx].MsgLen := 0;
          FChunks[idx].MsgType := 0;
          FChunks[idx].StreamId := 0;
          FChunks[idx].Timestamp := 0;
          FChunks[idx].Delta := 0;
          FChunks[idx].HasExt := False;
          FChunks[idx].Buf := nil;
          FChunks[idx].Pos := 0;
        end;
      case fmt of
        0:
          begin
            if not ReadRawBytes(11, ADeadline, AClosed, hdr) then Exit;
            tsField := (LongWord(hdr[0]) shl 16) or (LongWord(hdr[1]) shl 8) or
              LongWord(hdr[2]);
            FChunks[idx].MsgLen := (LongWord(hdr[3]) shl 16) or
              (LongWord(hdr[4]) shl 8) or LongWord(hdr[5]);
            FChunks[idx].MsgType := hdr[6];
            FChunks[idx].StreamId := LongWord(hdr[7]) or
              (LongWord(hdr[8]) shl 8) or (LongWord(hdr[9]) shl 16) or
              (LongWord(hdr[10]) shl 24);
            FChunks[idx].HasExt := tsField = $FFFFFF;
            if tsField = $FFFFFF then
              begin
                if not ReadRawBytes(4, ADeadline, AClosed, ext) then Exit;
                tsField := ReadU32BE(ext, 0);
              end;
            FChunks[idx].Timestamp := tsField;
            FChunks[idx].Delta := 0;
            FChunks[idx].Buf := nil;
            FChunks[idx].Pos := 0;
          end;
        1:
          begin
            if not ReadRawBytes(7, ADeadline, AClosed, hdr) then Exit;
            tsField := (LongWord(hdr[0]) shl 16) or (LongWord(hdr[1]) shl 8) or
              LongWord(hdr[2]);
            FChunks[idx].MsgLen := (LongWord(hdr[3]) shl 16) or
              (LongWord(hdr[4]) shl 8) or LongWord(hdr[5]);
            FChunks[idx].MsgType := hdr[6];
            FChunks[idx].HasExt := tsField = $FFFFFF;
            if tsField = $FFFFFF then
              begin
                if not ReadRawBytes(4, ADeadline, AClosed, ext) then Exit;
                tsField := ReadU32BE(ext, 0);
              end;
            FChunks[idx].Delta := tsField;
            Inc(FChunks[idx].Timestamp, tsField);
            FChunks[idx].Buf := nil;
            FChunks[idx].Pos := 0;
          end;
        2:
          begin
            if not ReadRawBytes(3, ADeadline, AClosed, hdr) then Exit;
            tsField := (LongWord(hdr[0]) shl 16) or (LongWord(hdr[1]) shl 8) or
              LongWord(hdr[2]);
            FChunks[idx].HasExt := tsField = $FFFFFF;
            if tsField = $FFFFFF then
              begin
                if not ReadRawBytes(4, ADeadline, AClosed, ext) then Exit;
                tsField := ReadU32BE(ext, 0);
              end;
            FChunks[idx].Delta := tsField;
            Inc(FChunks[idx].Timestamp, tsField);
            FChunks[idx].Buf := nil;
            FChunks[idx].Pos := 0;
          end;
        3:
          begin
            { Continuation of an unfinished message, or a new message that
              reuses the previous header and timestamp delta. }
            if FChunks[idx].Pos = 0 then
              begin
                Inc(FChunks[idx].Timestamp, FChunks[idx].Delta);
                FChunks[idx].Buf := nil;
              end;
            if FChunks[idx].HasExt then
              begin
                if not ReadRawBytes(4, ADeadline, AClosed, ext) then Exit;
                extVal := ReadU32BE(ext, 0);
                if FChunks[idx].Pos = 0 then
                  FChunks[idx].Timestamp := extVal;
              end;
          end;
      end;
      remaining := FChunks[idx].MsgLen - LongWord(FChunks[idx].Pos);
      dataLen := LongWord(FInChunkSize);
      if dataLen > remaining then
        dataLen := remaining;
      if not ReadRawBytes(Integer(dataLen), ADeadline, AClosed, chunk) then
        Exit;
      if dataLen > 0 then
        begin
          i := FChunks[idx].Pos;
          SetLength(FChunks[idx].Buf, i + Integer(dataLen));
          CopyPtr(@chunk[0], @FChunks[idx].Buf[i], dataLen);
          Inc(FChunks[idx].Pos, Integer(dataLen));
        end;
      if LongWord(FChunks[idx].Pos) >= FChunks[idx].MsgLen then
        begin
          AType := FChunks[idx].MsgType;
          AStreamId := FChunks[idx].StreamId;
          ATs := FChunks[idx].Timestamp;
          APayload := FChunks[idx].Buf;
          FChunks[idx].Buf := nil;
          FChunks[idx].Pos := 0;
          Result := True;
          Exit;
        end;
    end;
end;

function TRtmpClient.ReadMessage(ATimeoutMs: Integer; out AType: Byte;
  out AStreamId, ATs: LongWord; out APayload: TBytes): Boolean;
var
  deadline: TTimeTick;
  closed: Boolean;
  p, i: Integer;
  raw: TBytes;
  eventId: Word;
  pingTs: LongWord;
  payload2: TBytes;
begin
  Result := False;
  AType := 0;
  AStreamId := 0;
  ATs := 0;
  APayload := nil;
  deadline := GetTimeTick + ATimeoutMs;
  while True do
    begin
      if not ReadRawChunk(deadline, AType, AStreamId, ATs, APayload, closed) then
        Exit;
      case AType of
        1:
          begin
            if Length(APayload) >= 4 then
              begin
                FInChunkSize := Integer(ReadU32BE(APayload, 0) and $7FFFFFFF);
                if (FInChunkSize < 1) or (FInChunkSize > 16 * 1024 * 1024) then
                  FInChunkSize := cRtmpChunkDefault;
              end;
            Continue;
          end;
        2, 3:
          begin
            Continue;
          end;
        4:
          begin
            if Length(APayload) >= 6 then
              begin
                eventId := (Word(APayload[0]) shl 8) or APayload[1];
                if eventId = 6 then
                  begin
                    pingTs := ReadU32BE(APayload, 2);
                    SendUserControlPingResponse(pingTs);
                  end;
              end;
            Continue;
          end;
        5, 6:
          begin
            Continue;
          end;
        17:
          begin
            { AMF3 command: strip the leading format byte. }
            if Length(APayload) > 0 then
              begin
                SetLength(payload2, Length(APayload) - 1);
                CopyPtr(@APayload[1], @payload2[0], Length(payload2));
                APayload := payload2;
              end;
            AType := 20;
            Exit(True);
          end;
        8, 9, 18, 20:
          Exit(True);
      else
        Continue;
      end;
    end;
end;

function TRtmpClient.SendMessage(ACsid: Byte; AType: Byte;
  AStreamId, ATs: LongWord; const APayload: TBytes): Boolean;
var
  outb: TBytes;
  L, off, chunkLen, useTs: Integer;
  first: Boolean;
  ext: Boolean;
  b: TBuf;
begin
  Result := False;
  if FSock = nil then
    Exit;
  L := Length(APayload);
  if L > $FFFFFF then
    Exit;
  b := TBuf.Create;
  try
    off := 0;
    first := True;
    ext := ATs >= $FFFFFF;
    if ext then useTs := $FFFFFF else useTs := Integer(ATs);
    repeat
      if first then
        begin
          b.AddByte(ACsid and $3F);
          b.AddBE24(LongWord(useTs));
          b.AddBE24(LongWord(L));
          b.AddByte(AType);
          b.AddLE32(AStreamId);
          if ext then b.AddBE32(ATs);
        end
      else
        begin
          b.AddByte($C0 or (ACsid and $3F));
          if ext then b.AddBE32(ATs);
        end;
      chunkLen := FOutChunkSize;
      if chunkLen <= 0 then chunkLen := cRtmpChunkDefault;
      if L - off < chunkLen then chunkLen := L - off;
      if chunkLen > 0 then
        b.AddBytes(APayload, off, chunkLen);
      Inc(off, chunkLen);
      first := False;
    until off >= L;
    outb := b.ToBytes;
    if Length(outb) > 0 then
      Result := FSock.SendAll(outb[0], Length(outb))
    else
      Result := True;
  finally
    b.Free;
  end;
end;

function TRtmpClient.SendSetChunkSize(ASize: Integer): Boolean;
var
  b: TBuf;
  p: TBytes;
begin
  b := TBuf.Create;
  try
    b.AddBE32(LongWord(ASize));
    p := b.ToBytes;
    Result := SendMessage(2, 1, 0, 0, p);
    if Result then
      FOutChunkSize := ASize;
  finally
    b.Free;
  end;
end;

function TRtmpClient.SendUserControlPingResponse(ATimestamp: LongWord): Boolean;
var
  b: TBuf;
  p: TBytes;
begin
  b := TBuf.Create;
  try
    b.AddBE16(7);
    b.AddBE32(ATimestamp);
    p := b.ToBytes;
    Result := SendMessage(2, 4, 0, 0, p);
  finally
    b.Free;
  end;
end;

function TRtmpClient.Handshake(ATimeoutMs: Integer; out AError: string): Boolean;
var
  c0c1, resp, c2: TBytes;
  deadline: TTimeTick;
  closed: Boolean;
  i: Integer;
  seed: LongWord;
begin
  Result := False;
  AError := '';
  SetLength(c0c1, 1 + 1536);
  c0c1[0] := 3;
  FillChar(c0c1[1], 1536, 0);
  seed := LongWord(GetTimeTick) xor $5A3C96F1;
  for i := 8 to 1535 do
    begin
      seed := seed * 1103515245 + 12345;
      c0c1[1 + i] := Byte(seed shr 16);
    end;
  if not FSock.SendAll(c0c1[0], Length(c0c1)) then
    begin
      AError := 'send RTMP C0/C1 failed';
      Exit;
    end;
  deadline := GetTimeTick + ATimeoutMs;
  if not ReadRawBytes(1 + 1536 + 1536, deadline, closed, resp) then
    begin
      if closed then AError := 'connection closed during RTMP handshake'
      else AError := 'timeout during RTMP handshake';
      Exit;
    end;
  if resp[0] <> 3 then
    begin
      AError := Format('unsupported RTMP version %d', [resp[0]]);
      Exit;
    end;
  SetLength(c2, 1536);
  CopyPtr(@resp[1], @c2[0], 1536);
  if not FSock.SendAll(c2[0], 1536) then
    begin
      AError := 'send RTMP C2 failed';
      Exit;
    end;
  Result := True;
end;

function TRtmpClient.SendCommand(const APayload: TBytes;
  AStreamId: LongWord): Boolean;
begin
  Result := SendMessage(3, 20, AStreamId, 0, APayload);
end;

function BuildConnectPayload(const AApp, ATcUrl: string;
  ATxn: Integer): TBytes;
var
  b: TBuf;
begin
  b := TBuf.Create;
  try
    b.AddStringValue('connect');
    b.AddNumberValue(ATxn);
    b.AddObjectStart;
    b.AddPropName('app'); b.AddStringValue(AApp);
    b.AddPropName('type'); b.AddStringValue('nonprivate');
    b.AddPropName('flashVer'); b.AddStringValue('FMLE/3.0 (compatible; Z.Container.RTMP/1.0)');
    b.AddPropName('tcUrl'); b.AddStringValue(ATcUrl);
    b.AddPropName('fpad'); b.AddBoolValue(False);
    b.AddPropName('capabilities'); b.AddNumberValue(15);
    b.AddPropName('audioCodecs'); b.AddNumberValue(4071);
    b.AddPropName('videoCodecs'); b.AddNumberValue(252);
    b.AddPropName('videoFunction'); b.AddNumberValue(1);
    b.AddPropName('objectEncoding'); b.AddNumberValue(0);
    b.AddObjectEnd;
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildSimpleCmd(const AMethod: string; ATxn: Integer;
  const AArg1: string; AHasArg1: Boolean;
  const AArg2: string; AHasArg2: Boolean): TBytes;
var
  b: TBuf;
begin
  b := TBuf.Create;
  try
    b.AddStringValue(AMethod);
    b.AddNumberValue(ATxn);
    b.AddNullValue;
    if AHasArg1 then b.AddStringValue(AArg1);
    if AHasArg2 then b.AddStringValue(AArg2);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function TRtmpClient.WaitTransaction(ATxn: Integer; ATimeoutMs: Integer;
  out AValues: TAmfValueArray; out AError: string): Boolean;
var
  deadline: TTimeTick;
  mtype: Byte;
  mstream, mts: LongWord;
  payload: TBytes;
  vals: TAmfValueArray;
  methodName: string;
  txn: Integer;
begin
  Result := False;
  AValues := nil;
  AError := '';
  deadline := GetTimeTick + ATimeoutMs;
  while Integer(deadline - GetTimeTick) > 0 do
    begin
      if not ReadMessage(Integer(deadline - GetTimeTick), mtype, mstream, mts, payload) then
        begin
          AError := Format('timeout waiting for RTMP result txn=%d', [ATxn]);
          Exit;
        end;
      if mtype <> 20 then
        Continue;
      if not AmfDecodeAll(payload, vals) then
        Continue;
      methodName := '';
      if (Length(vals) > 0) and (vals[0].Kind = akString) then
        methodName := vals[0].Str;
      if (Length(vals) > 1) and (vals[1].Kind = akNumber) then
        txn := Round(vals[1].Num) else txn := -1;
      if (methodName = '_result') and (txn = ATxn) then
        begin
          AValues := vals;
          Result := True;
          Exit;
        end;
      if (methodName = '_error') and (txn = ATxn) then
        begin
          AError := 'RTMP command rejected with _error';
          AmfFreeValues(vals);
          Exit;
        end;
      AmfFreeValues(vals);
    end;
  AError := Format('timeout waiting for RTMP result txn=%d', [ATxn]);
end;

function TRtmpClient.WaitOnStatus(const AExpectedPrefix: string;
  ATimeoutMs: Integer; out AError: string): Boolean;
var
  deadline: TTimeTick;
  mtype: Byte;
  mstream, mts: LongWord;
  payload: TBytes;
  vals: TAmfValueArray;
  methodName, code: string;
  obj: TAmfValue;
  i: Integer;
begin
  Result := False;
  AError := '';
  deadline := GetTimeTick + ATimeoutMs;
  while Integer(deadline - GetTimeTick) > 0 do
    begin
      if not ReadMessage(Integer(deadline - GetTimeTick), mtype, mstream, mts, payload) then
        begin
          AError := 'timeout waiting for onStatus ' + AExpectedPrefix;
          Exit;
        end;
      if mtype <> 20 then
        Continue;
      if not AmfDecodeAll(payload, vals) then
        Continue;
      methodName := '';
      if (Length(vals) > 0) and (vals[0].Kind = akString) then
        methodName := vals[0].Str;
      if SameText(methodName, 'onStatus') then
        begin
          code := '';
          for i := 2 to High(vals) do
            if vals[i].Kind = akObject then
              begin
                obj := vals[i];
                code := obj.PropStr('code');
                if code = '' then
                  code := obj.PropStr('description');
                Break;
              end;
          if Pos(AExpectedPrefix, code) > 0 then
            begin
              Log('RTMP onStatus: ' + code);
              AmfFreeValues(vals);
              Result := True;
              Exit;
            end;
          if Pos('Failed', code) > 0 then
            begin
              AError := 'RTMP onStatus failed: ' + code;
              AmfFreeValues(vals);
              Exit;
            end;
        end
      else if SameText(methodName, '_error') then
        begin
          AError := 'RTMP _error while waiting for ' + AExpectedPrefix;
          AmfFreeValues(vals);
          Exit;
        end;
      AmfFreeValues(vals);
    end;
  AError := 'timeout waiting for onStatus ' + AExpectedPrefix;
end;

{ -------------------------------------------------------------------------- }
{ FLV / Enhanced RTMP tag builders (Push)                                    }
{ -------------------------------------------------------------------------- }

function BuildAvcSequenceTag(const APrivate: TBytes): TBytes;
var
  b: TBuf;
begin
  b := TBuf.Create;
  try
    b.AddByte($17); { key frame, AVC }
    b.AddByte(0);   { AVCPacketType = sequence header }
    b.AddBE24(0);
    b.AddBytes(APrivate, 0, Length(APrivate));
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildHevcSequenceTag(const APrivate: TBytes): TBytes;
var
  b: TBuf;
begin
  b := TBuf.Create;
  try
    b.AddByte($80 or (1 shl 4) or 0); { enhanced, key, SequenceStart }
    b.AddRawStr('hvc1');
    b.AddBytes(APrivate, 0, Length(APrivate));
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildVideoSampleTag(const AInfo: TStreamMediaInfo;
  const ASample: TStreamSample; ACtsMs: Integer): TBytes;
var
  b: TBuf;
  frameType: Byte;
  ctsField: LongWord;
begin
  b := TBuf.Create;
  try
    if ASample.Key then frameType := 1 else frameType := 2;
    ctsField := LongWord(ACtsMs) and $FFFFFF;
    if AInfo.VideoCodec = ckH265 then
      begin
        b.AddByte($80 or ((frameType and 7) shl 4) or 1); { CodedFrames }
        b.AddRawStr('hvc1');
        b.AddBE24(ctsField); { composition time offset }
        b.AddBytes(ASample.Data, 0, Length(ASample.Data));
      end
    else
      begin
        b.AddByte((frameType shl 4) or 7); { AVC }
        b.AddByte(1); { AVCPacketType = NALU }
        b.AddBE24(ctsField);
        b.AddBytes(ASample.Data, 0, Length(ASample.Data));
      end;
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildAacSequenceTag(const APrivate: TBytes): TBytes;
var
  b: TBuf;
begin
  b := TBuf.Create;
  try
    b.AddByte($AF);
    b.AddByte(0);
    b.AddBytes(APrivate, 0, Length(APrivate));
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildFlacSequenceTag(const AInfo: TStreamMediaInfo): TBytes;
var
  b: TBuf;
  si: TBytes;
begin
  b := TBuf.Create;
  try
    b.AddByte($90); { enhanced audio, SequenceStart }
    b.AddRawStr('fLaC');
    { Enhanced RTMP carries the 34-byte raw STREAMINFO payload. }
    si := StreamStreamInfoFromFLACPrivate(AInfo.AudioPrivate);
    if Length(si) = 34 then
      b.AddBytes(si, 0, 34)
    else
      b.AddBytes(AInfo.AudioPrivate, 0, Length(AInfo.AudioPrivate));
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildOpusSequenceTag(const AInfo: TStreamMediaInfo): TBytes;
var
  b: TBuf;
begin
  b := TBuf.Create;
  try
    b.AddByte($90); { enhanced audio, SequenceStart }
    b.AddRawStr('Opus');
    b.AddBytes(AInfo.AudioPrivate, 0, Length(AInfo.AudioPrivate));
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildOpusMultichannelTag(AChannels: Integer): TBytes;
var
  b: TBuf;
  mask: LongWord;
begin
  b := TBuf.Create;
  try
    b.AddByte($94); { enhanced audio, MultichannelConfig }
    b.AddRawStr('Opus');
    b.AddByte(1); { channel mapping family / order: interleaved }
    if AChannels < 1 then AChannels := 1;
    if AChannels > 2 then AChannels := 2;
    b.AddByte(Byte(AChannels));
    if AChannels = 1 then mask := 4 else mask := 3; { mono=FC, stereo=FL|FR }
    b.AddBE32(mask);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildAudioSampleTag(const AInfo: TStreamMediaInfo;
  const ASample: TStreamSample): TBytes;
var
  b: TBuf;
  rateBits, soundType, fmt: Byte;
begin
  b := TBuf.Create;
  try
    if AInfo.AudioCodec = ckAAC then
      begin
        b.AddByte($AF); { AAC, 44kHz, 16-bit, stereo flag }
        b.AddByte(1);   { raw AAC frame }
        b.AddBytes(ASample.Data, 0, Length(ASample.Data));
      end
    else if AInfo.AudioCodec = ckMP3 then
      begin
        if AInfo.SampleRate >= 32000 then rateBits := 3
        else if AInfo.SampleRate >= 16000 then rateBits := 2
        else if AInfo.SampleRate >= 8000 then rateBits := 1
        else rateBits := 0;
        if AInfo.Channels >= 2 then soundType := 1 else soundType := 0;
        fmt := (2 shl 4) or (rateBits shl 2) or (1 shl 1) or soundType;
        b.AddByte(fmt);
        b.AddBytes(ASample.Data, 0, Length(ASample.Data));
      end
    else if AInfo.AudioCodec = ckFLAC then
      begin
        b.AddByte($91); { enhanced audio, CodedFrames }
        b.AddRawStr('fLaC');
        b.AddBytes(ASample.Data, 0, Length(ASample.Data));
      end
    else if AInfo.AudioCodec = ckOpus then
      begin
        b.AddByte($91); { enhanced audio, CodedFrames }
        b.AddRawStr('Opus');
        b.AddBytes(ASample.Data, 0, Length(ASample.Data));
      end;
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildMetadataPayload(const AInfo: TStreamMediaInfo): TBytes;
var
  b: TBuf;
  vcodec, acodec: Integer;
begin
  vcodec := 0;
  acodec := 0;
  if AInfo.HasVideo then
    begin
      if AInfo.VideoCodec = ckH265 then vcodec := 12 { enhanced HEVC (legacy hint) }
      else vcodec := 7;
    end;
  if AInfo.HasAudio then
    begin
      case AInfo.AudioCodec of
        ckMP3: acodec := 2;
        ckAAC: acodec := 10;
        ckFLAC: acodec := 12; { enhanced FLAC }
        ckOpus: acodec := 13; { enhanced Opus }
      end;
    end;
  b := TBuf.Create;
  try
    b.AddStringValue('@setDataFrame');
    b.AddStringValue('onMetaData');
    b.AddEcmaStart(12);
    b.AddPropName('encoder'); b.AddStringValue('Z.Container.RTMP/1.0');
    if AInfo.HasVideo then
      begin
        b.AddPropName('width'); b.AddNumberValue(AInfo.Width);
        b.AddPropName('height'); b.AddNumberValue(AInfo.Height);
        b.AddPropName('videocodecid'); b.AddNumberValue(vcodec);
        if AInfo.FPSDen > 0 then
          begin
            b.AddPropName('framerate');
            b.AddNumberValue(AInfo.FPSNum / AInfo.FPSDen);
          end;
      end;
    if AInfo.HasAudio then
      begin
        b.AddPropName('audiocodecid'); b.AddNumberValue(acodec);
        b.AddPropName('audiosamplerate'); b.AddNumberValue(AInfo.SampleRate);
        b.AddPropName('audiosamplesize'); b.AddNumberValue(16);
        b.AddPropName('stereo');
        b.AddBoolValue(AInfo.Channels >= 2);
      end;
    b.AddObjectEnd;
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

{ -------------------------------------------------------------------------- }
{ TRtmpClient.Push                                                           }
{ -------------------------------------------------------------------------- }

function RtmpOpenPush(AUrl: string; ATimeoutMs: Integer;
  out AHost, AApp, AStream, AError: string): Boolean;
var
  port: Integer;
begin
  Result := False;
  if not RtmpParseUrl(AUrl, AHost, port, AApp, AStream, AError) then
    Exit;
  if AStream = '' then
    begin
      AError := 'missing RTMP stream name';
      Exit;
    end;
  Result := True;
end;

function TRtmpClient.Push(const AUrl: string; const AInfo: TStreamMediaInfo;
  ASource: TContainerFileSource; ARealtime: Boolean;
  AStopFlag: PBoolean; ATimeoutMs: Integer; out AError: string): Boolean;
var
  host, app, streamName, tcUrl: string;
  port, txn, i, dueTick, nowTick, logTick, startTick: Integer;
  obj: TObject;
  vals: TAmfValueArray;
  cmd: TBuf;
  payload: TBytes;
  sample: TStreamSample;
  sentVideo, sentAudio, tickMs: Integer;
  seqVideo, seqAudio, seqMeta: Boolean;
  videoTag, audioTag: TBytes;
  videoDtsUs, frameDurUs, stepUs, dtsUs, ctsMs: Int64;
begin
  Result := False;
  AError := '';
  FStats := '';
  Disconnect;
  ResetState;
  sentVideo := 0;
  sentAudio := 0;
  if not RtmpOpenPush(AUrl, ATimeoutMs, host, app, streamName, AError) then
    Exit;
  if not RtmpParseUrl(AUrl, host, port, app, streamName, AError) then
    Exit;
  FSock := NetConnect(host, port, ATimeoutMs);
  if FSock = nil then
    begin
      AError := Format('connect to %s:%d failed', [host, port]);
      Exit;
    end;
  tcUrl := Format('rtmp://%s:%d/%s', [host, port, app]);
  if not Handshake(ATimeoutMs, AError) then
    Exit;
  Log('RTMP push: connected to ' + AUrl);
  SendSetChunkSize(cRtmpChunkPreferred);
  inc(FNextTxn); txn := FNextTxn;
  payload := BuildConnectPayload(app, tcUrl, txn);
  if not SendCommand(payload, 0) then begin AError := 'send connect failed'; Exit; end;
  if not WaitTransaction(txn, ATimeoutMs, vals, AError) then Exit;
  AmfFreeValues(vals);
  Log('RTMP push: connect accepted');
  { Optional publishing helpers for maximum server compatibility. }
  inc(FNextTxn); txn := FNextTxn;
  payload := BuildSimpleCmd('releaseStream', txn, streamName, True, '', False);
  SendCommand(payload, 0);
  inc(FNextTxn); txn := FNextTxn;
  payload := BuildSimpleCmd('FCPublish', txn, streamName, True, '', False);
  SendCommand(payload, 0);
  { createStream }
  inc(FNextTxn); txn := FNextTxn;
  payload := BuildSimpleCmd('createStream', txn, '', False, '', False);
  if not SendCommand(payload, 0) then begin AError := 'send createStream failed'; Exit; end;
  if not WaitTransaction(txn, ATimeoutMs, vals, AError) then Exit;
  FStreamId := 1;
  for i := 0 to High(vals) do
    if (i >= 2) and (vals[i].Kind = akNumber) and (vals[i].Num > 0) then
      begin
        FStreamId := LongWord(Round(vals[i].Num));
        Break;
      end;
  AmfFreeValues(vals);
  { publish }
  inc(FNextTxn); txn := FNextTxn;
  cmd := TBuf.Create;
  try
    cmd.AddStringValue('publish');
    cmd.AddNumberValue(txn);
    cmd.AddNullValue;
    cmd.AddStringValue(streamName);
    cmd.AddStringValue('live');
    payload := cmd.ToBytes;
  finally
    cmd.Free;
  end;
  if not SendCommand(payload, FStreamId) then begin AError := 'send publish failed'; Exit; end;
  if not WaitOnStatus('Publish.Start', ATimeoutMs, AError) then Exit;
  Log(Format('RTMP push: publishing app=%s stream=%s id=%d', [app, streamName, FStreamId]));
  { Metadata + codec sequence headers. }
  payload := BuildMetadataPayload(AInfo);
  SendMessage(3, 18, FStreamId, 0, payload);
  seqVideo := False;
  seqAudio := False;
  if AInfo.HasVideo then
    begin
      if AInfo.VideoCodec = ckH265 then
        videoTag := BuildHevcSequenceTag(AInfo.VideoPrivate)
      else
        videoTag := BuildAvcSequenceTag(AInfo.VideoPrivate);
      SendMessage(6, 9, FStreamId, 0, videoTag);
      seqVideo := True;
    end;
  if AInfo.HasAudio then
    begin
      if AInfo.AudioCodec = ckAAC then
        audioTag := BuildAacSequenceTag(AInfo.AudioPrivate)
      else if AInfo.AudioCodec = ckFLAC then
        audioTag := BuildFlacSequenceTag(AInfo)
      else if AInfo.AudioCodec = ckOpus then
        audioTag := BuildOpusSequenceTag(AInfo)
      else
        audioTag := nil;
      if audioTag <> nil then
        SendMessage(4, 8, FStreamId, 0, audioTag);
      if AInfo.AudioCodec = ckOpus then
        begin
          audioTag := BuildOpusMultichannelTag(AInfo.Channels);
          SendMessage(4, 8, FStreamId, 0, audioTag);
        end;
      seqAudio := True;
    end;
  startTick := GetTimeTick;
  logTick := startTick;
  { RTMP FLV timestamps carry DTS; composition time offset carries PTS-DTS.
    Synthesize a monotonic decode timeline from the source frame rate so
    B-frame streams survive both server relaying and our puller. }
  frameDurUs := 0;
  if (AInfo.FPSNum > 0) and (AInfo.FPSDen > 0) then
    frameDurUs := Int64(1000000) * AInfo.FPSDen div AInfo.FPSNum;
  if frameDurUs <= 0 then frameDurUs := 33333;
  videoDtsUs := 0;
  Result := True;
  while ASource.NextSample(sample) do
    begin
      if (AStopFlag <> nil) and (AStopFlag^) then
        Break;
      if ARealtime then
        begin
          dueTick := startTick + Integer(sample.PTS div 1000);
          while True do
            begin
              if (AStopFlag <> nil) and (AStopFlag^) then Break;
              nowTick := GetTimeTick;
              if nowTick >= dueTick then Break;
              if dueTick - nowTick > 50 then Sleep(20) else Sleep(1);
            end;
          if (AStopFlag <> nil) and (AStopFlag^) then Break;
        end;
      if sample.PTS < 0 then tickMs := 0 else tickMs := sample.PTS div 1000;
      if sample.Kind = tkVideo then
        begin
          if not AInfo.HasVideo then Continue;
          dtsUs := videoDtsUs;
          tickMs := Integer(dtsUs div 1000);
          ctsMs := (sample.PTS - dtsUs) div 1000;
          if ctsMs > 8388607 then ctsMs := 8388607
          else if ctsMs < -8388608 then ctsMs := -8388608;
          videoTag := BuildVideoSampleTag(AInfo, sample, Integer(ctsMs));
          if sample.Duration > 0 then stepUs := sample.Duration
          else stepUs := frameDurUs;
          if stepUs <= 0 then stepUs := frameDurUs;
          Inc(videoDtsUs, stepUs);
          if not SendMessage(6, 9, FStreamId, LongWord(tickMs), videoTag) then
            begin
              AError := 'send video tag failed';
              Result := False;
              Break;
            end;
          Inc(sentVideo);
        end
      else
        begin
          if not AInfo.HasAudio then Continue;
          audioTag := BuildAudioSampleTag(AInfo, sample);
          if not SendMessage(4, 8, FStreamId, LongWord(tickMs), audioTag) then
            begin
              AError := 'send audio tag failed';
              Result := False;
              Break;
            end;
          Inc(sentAudio);
        end;
      if GetTimeTick - logTick > 1000 then
        begin
          logTick := GetTimeTick;
          Log(Format('RTMP push: video=%d audio=%d', [sentVideo, sentAudio]));
        end;
    end;
  FStats := Format('video=%d audio=%d', [sentVideo, sentAudio]);
  Log('RTMP push: done ' + FStats);
  if Result then
    begin
      { Politely announce the end of the stream. }
      inc(FNextTxn); txn := FNextTxn;
      cmd := TBuf.Create;
      try
        cmd.AddStringValue('deleteStream');
        cmd.AddNumberValue(txn);
        cmd.AddNullValue;
        cmd.AddNumberValue(FStreamId);
        payload := cmd.ToBytes;
      finally
        cmd.Free;
      end;
      SendCommand(payload, 0);
    end;
  Disconnect;
  seqVideo := seqVideo;
  seqAudio := seqAudio;
  seqMeta := seqMeta;
end;

{ -------------------------------------------------------------------------- }
{ Pull helpers                                                               }
{ -------------------------------------------------------------------------- }

function ParseAacAsc(const AData: TBytes; out ASampleRate, AChannels: Integer): Boolean;
const
  cRates: array[0..12] of Integer =
    (96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000,
     11025, 8000, 7350);
var
  b0, b1, idx, cfg: Integer;
begin
  Result := False;
  ASampleRate := 0;
  AChannels := 0;
  if Length(AData) < 2 then
    Exit;
  b0 := AData[0];
  b1 := AData[1];
  cfg := (b0 shr 3) and $1F;
  idx := ((b0 and 7) shl 1) or (b1 shr 7);
  if (idx >= 0) and (idx <= 12) then
    ASampleRate := cRates[idx];
  AChannels := (b1 shr 3) and $0F;
  if AChannels <= 0 then AChannels := 2;
  Result := ASampleRate > 0;
  if (cfg = 0) and (Length(AData) < 2) then Result := False;
end;

function ParseOpusHead(const AData: TBytes; out ASampleRate, AChannels: Integer): Boolean;
begin
  Result := False;
  ASampleRate := 48000;
  AChannels := 0;
  if Length(AData) < 10 then
    Exit;
  if StreamStringFromBytes(BytesCopy(AData, 0, 8)) <> 'OpusHead' then
    Exit;
  AChannels := AData[9];
  if AChannels <= 0 then AChannels := 2;
  Result := True;
end;

function ParseFlacStreamInfo(const AData: TBytes; out ASampleRate,
  AChannels: Integer): Boolean;
var
  si: TBytes;
  x: UInt64;
  i: Integer;
begin
  Result := False;
  ASampleRate := 0;
  AChannels := 0;
  si := StreamStreamInfoFromFLACPrivate(AData);
  if Length(si) < 34 then
    Exit;
  x := 0;
  for i := 10 to 17 do
    x := (x shl 8) or si[i];
  ASampleRate := Integer(x shr 44);
  AChannels := Integer(((x shr 41) and 7) + 1);
  Result := ASampleRate > 0;
end;

function RtmpOpusPacketDurationUs(const AData: TBytes): Int64;
var
  config, frames, frameUs: Integer;
begin
  Result := 20000;
  if Length(AData) = 0 then
    Exit;
  config := AData[0] shr 3;
  if config < 12 then
    begin
      case config shr 2 of
        0: frameUs := 10000;
        1: frameUs := 20000;
        2: frameUs := 40000;
      else
        frameUs := 60000;
      end;
    end
  else if config < 16 then
    begin
      if (config and 1) = 0 then frameUs := 10000 else frameUs := 20000;
    end
  else
    begin
      case (config - 16) div 4 of
        0: frameUs := 2500;
        1: frameUs := 5000;
        2: frameUs := 10000;
        3: frameUs := 20000;
      else
        frameUs := 20000;
      end;
    end;
  frames := (AData[0] and 3) + 1;
  Result := Int64(frameUs) * frames;
end;

function RtmpMp3FrameSamples(const AData: TBytes): Integer;
begin
  Result := 1152;
  if Length(AData) >= 2 then
    if ((AData[1] shr 3) and 3) <> 3 then
      Result := 576;
end;

{ -------------------------------------------------------------------------- }
{ TRtmpClient.Pull                                                           }
{ -------------------------------------------------------------------------- }

function TRtmpClient.Pull(const AUrl: string; ATimeoutMs: Integer;
  AStopFlag: PBoolean; out AInfo: TStreamMediaInfo;
  out AError: string): Boolean;
var
  host, app, streamName, tcUrl: string;
  port, txn, i, totalSamples, sentVideo, sentAudio: Integer;
  obj: TObject;
  vals: TAmfValueArray;
  cmd: TBuf;
  payload: TBytes;
  info: TStreamMediaInfo;
  infoFinalized, haveInfoCb, metaSeen, metaAudio, metaVideo: Boolean;
  deferred: array of TStreamSample;
  nDeferred: Integer;
  baseTsMs: LongWord;
  haveBaseTs: Boolean;
  lastMsgTick, startTick: TTimeTick;
  mtype: Byte;
  mstream, mts: LongWord;
  tag: TBytes;
  sample: TStreamSample;
  streamEnded: Boolean;
  tagB0: Byte;
  fourcc, methodName, code: string;
  ptype, frameType, soundFmt, aacType, w, h, sr, ch, br, fb: Integer;
  ap: Integer;
  v: TAmfValue;
  durUs, ptsUs: Int64;
  relMs: LongWord;
  dbgAudio, dbgVideo, dbgData, dbgCmd, dbgOther: Integer;

  function InfoReady: Boolean;
  begin
    if (not info.HasVideo) and (not info.HasAudio) then
      Exit(False);
    if metaSeen then
      begin
        if metaVideo and (not info.HasVideo) then Exit(False);
        if metaAudio and (not info.HasAudio) then Exit(False);
      end
    else
      begin
        if (not (info.HasVideo and info.HasAudio)) and
          (Integer(GetTimeTick - startTick) < 400) then
          Exit(False);
      end;
    if info.HasVideo then
      begin
        if (info.VideoCodec in [ckH264, ckH265]) and
          (Length(info.VideoPrivate) = 0) then
          Exit(False);
        if (info.Width <= 0) or (info.Height <= 0) then
          Exit(False);
      end;
    if info.HasAudio then
      begin
        if (info.AudioCodec = ckAAC) and (Length(info.AudioPrivate) = 0) then
          Exit(False);
        if (info.AudioCodec in [ckFLAC, ckOpus]) and
          (Length(info.AudioPrivate) = 0) then
          Exit(False);
        if info.SampleRate <= 0 then Exit(False);
        if info.Channels <= 0 then Exit(False);
      end;
    Result := True;
  end;

  procedure FinalizeInfo;
  begin
    if infoFinalized then Exit;
    infoFinalized := True;
    if info.HasVideo then
      begin
        info.FPSNum := 90000;
        info.FPSDen := 3000;
      end;
    if Assigned(FOnInfo) and (not haveInfoCb) then
      begin
        haveInfoCb := True;
        FOnInfo(info);
      end;
  end;

  procedure EmitOne(const S: TStreamSample);
  begin
    if Assigned(FOnSample) then
      FOnSample(S);
    Inc(totalSamples);
    if S.Kind = tkVideo then Inc(sentVideo) else Inc(sentAudio);
  end;

  procedure EmitSample(const S: TStreamSample);
  var
    k: Integer;
  begin
    if not infoFinalized then
      begin
        if InfoReady then
          begin
            FinalizeInfo;
            for k := 0 to nDeferred - 1 do
              EmitOne(deferred[k]);
            nDeferred := 0;
            deferred := nil;
            EmitOne(S);
          end
        else
          begin
            SetLength(deferred, nDeferred + 1);
            deferred[nDeferred] := S;
            Inc(nDeferred);
          end;
        Exit;
      end;
    EmitOne(S);
  end;

  procedure MakeAudioSample(const AData: TBytes; AClockMs: LongWord;
    ACodec: TCodecKind; out ASample: TStreamSample);
  var
    dur: Int64;
    ssr, scc, sbr, sfb: Integer;
  begin
    FillChar(ASample, SizeOf(ASample), 0);
    ASample.Kind := tkAudio;
    ASample.Key := True;
    ASample.Data := BytesCopy(AData, 0, Length(AData));
    if not haveBaseTs then
      begin
        haveBaseTs := True;
        baseTsMs := AClockMs;
      end;
    relMs := AClockMs - baseTsMs;
    ptsUs := Int64(relMs) * 1000;
    ASample.PTS := ptsUs;
    dur := 0;
    if ACodec = ckAAC then
      begin
        if info.SampleRate > 0 then dur := 1024 * 1000000 div info.SampleRate;
      end
    else if ACodec = ckMP3 then
      begin
        if ParseMP3Header(AData, ssr, scc, sbr, sfb) then
          begin
            if info.SampleRate <= 0 then info.SampleRate := ssr;
            if info.Channels <= 0 then info.Channels := scc;
            if info.BitrateKbps <= 0 then info.BitrateKbps := sbr;
          end;
        if info.SampleRate > 0 then
          dur := Int64(RtmpMp3FrameSamples(AData)) * 1000000 div info.SampleRate;
      end
    else if ACodec = ckOpus then
      dur := RtmpOpusPacketDurationUs(AData)
    else
      begin
        dur := StreamDefaultAudioDurationUs(info);
        if dur <= 0 then dur := 20000;
      end;
    if dur <= 0 then dur := 20000;
    ASample.Duration := dur;
  end;

  procedure HandleVideoTag(const ATag: TBytes; ATsMs: LongWord);
  var
    b0: Byte;
    isEnh: Boolean;
    ptype, ft, codecId: Integer;
    fc: string;
    priv, nalData: TBytes;
    smp: TStreamSample;
    key: Boolean;
    cts: Int32;
    rawPts: Int64;
  begin
    if Length(ATag) < 2 then Exit;
    cts := 0;
    b0 := ATag[0];
    isEnh := (b0 and $80) <> 0;
    if isEnh then
      begin
        ft := (b0 shr 4) and $07;
        ptype := b0 and $0F;
        if Length(ATag) < 5 then Exit;
        fc := StreamStringFromBytes(BytesCopy(ATag, 1, 4));
        if SameText(fc, 'hvc1') or SameText(fc, 'hev1') then
          codecId := 12
        else if SameText(fc, 'avc1') then
          codecId := 7
        else
          Exit;
        if ptype = 0 then
          begin
            priv := BytesCopy(ATag, 5, Length(ATag) - 5);
            if codecId = 12 then
              begin
                info.VideoCodec := ckH265;
                info.HasVideo := True;
                info.VideoPrivate := priv;
              end
            else
              begin
                info.VideoCodec := ckH264;
                info.HasVideo := True;
                info.VideoPrivate := priv;
              end;
            if StreamInfoFromVideoPrivate(info.VideoCodec, info.VideoPrivate, w, h) then
              begin
                info.Width := w;
                info.Height := h;
              end;
            Exit;
          end;
        if ptype = 1 then
          begin
            if Length(ATag) < 8 then Exit;
            cts := (Int32(ATag[5]) shl 16) or (Int32(ATag[6]) shl 8) or
              Int32(ATag[7]);
            if cts >= $800000 then Dec(cts, $1000000);
            nalData := BytesCopy(ATag, 8, Length(ATag) - 8);
          end
        else if ptype = 3 then
          nalData := BytesCopy(ATag, 5, Length(ATag) - 5)
        else
          Exit;
        if Length(nalData) = 0 then Exit;
        FillChar(smp, SizeOf(smp), 0);
        smp.Kind := tkVideo;
        smp.Data := nalData;
        smp.Key := ft = 1;
        if not haveBaseTs then
          begin
            haveBaseTs := True;
            baseTsMs := ATsMs;
          end;
        relMs := ATsMs - baseTsMs;
        rawPts := Int64(relMs) * 1000 + Int64(cts) * 1000;
        if rawPts < 0 then rawPts := 0;
        smp.PTS := rawPts;
        smp.Duration := 0;
        EmitSample(smp);
        Exit;
      end;
    codecId := b0 and $0F;
    ft := (b0 shr 4) and $0F;
    if codecId <> 7 then
      Exit; { legacy AVC only; HEVC uses Enhanced RTMP }
    if Length(ATag) < 5 then Exit;
    ptype := ATag[1];
    if ptype = 0 then
      begin
        priv := BytesCopy(ATag, 5, Length(ATag) - 5);
        info.VideoCodec := ckH264;
        info.HasVideo := True;
        info.VideoPrivate := priv;
        if StreamInfoFromVideoPrivate(ckH264, priv, w, h) then
          begin
            info.Width := w;
            info.Height := h;
          end;
        Exit;
      end;
    if ptype <> 1 then Exit;
    if Length(ATag) < 5 then Exit;
    { Legacy AVC tag: 3-byte signed composition time offset at bytes 2..4. }
    cts := (Int32(ATag[2]) shl 16) or (Int32(ATag[3]) shl 8) or
      Int32(ATag[4]);
    if cts >= $800000 then Dec(cts, $1000000);
    nalData := BytesCopy(ATag, 5, Length(ATag) - 5);
    if Length(nalData) = 0 then Exit;
    key := ft = 1;
    FillChar(smp, SizeOf(smp), 0);
    smp.Kind := tkVideo;
    smp.Data := nalData;
    smp.Key := key;
    if not haveBaseTs then
      begin
        haveBaseTs := True;
        baseTsMs := ATsMs;
      end;
    relMs := ATsMs - baseTsMs;
    rawPts := Int64(relMs) * 1000 + Int64(cts) * 1000;
    if rawPts < 0 then rawPts := 0;
    smp.PTS := rawPts;
    smp.Duration := 0;
    EmitSample(smp);
  end;

  procedure HandleAudioTag(const ATag: TBytes; ATsMs: LongWord);
  var
    b0: Byte;
    isEnh: Boolean;
    ptype, sf, at: Integer;
    fc: string;
    priv, frameData: TBytes;
    smp: TStreamSample;
  begin
    if Length(ATag) < 2 then Exit;
    b0 := ATag[0];
    sf := (b0 shr 4) and $0F;
    { Enhanced RTMP audio uses SoundFormat 9 (ExHeader), not a high-bit
      flag: legacy AAC (SoundFormat 10) has $AF as first byte. }
    isEnh := sf = 9;
    if isEnh then
      begin
        ptype := b0 and $0F;
        if Length(ATag) < 5 then Exit;
        fc := StreamStringFromBytes(BytesCopy(ATag, 1, 4));
        if ptype = 0 then
          begin
            priv := BytesCopy(ATag, 5, Length(ATag) - 5);
            if SameText(fc, 'fLaC') then
              begin
                info.AudioCodec := ckFLAC;
                info.HasAudio := True;
                if Length(priv) = 34 then
                  info.AudioPrivate := StreamFLACPrivateFromStreamInfo(priv)
                else
                  info.AudioPrivate := priv;
                if ParseFlacStreamInfo(info.AudioPrivate, sr, ch) then
                  begin
                    info.SampleRate := sr;
                    info.Channels := ch;
                  end;
              end
            else if SameText(fc, 'Opus') then
              begin
                info.AudioCodec := ckOpus;
                info.HasAudio := True;
                info.AudioPrivate := priv;
                if ParseOpusHead(priv, sr, ch) then
                  begin
                    info.SampleRate := sr;
                    info.Channels := ch;
                  end;
              end;
            Exit;
          end;
        if ptype = 1 then
          begin
            frameData := BytesCopy(ATag, 5, Length(ATag) - 5);
            if Length(frameData) = 0 then Exit;
            if SameText(fc, 'fLaC') then info.AudioCodec := ckFLAC
            else if SameText(fc, 'Opus') then info.AudioCodec := ckOpus;
            MakeAudioSample(frameData, ATsMs, info.AudioCodec, smp);
            EmitSample(smp);
          end;
        Exit;
      end;
    sf := (b0 shr 4) and $0F;
    if sf = 10 then
      begin
        at := ATag[1];
        if at = 0 then
          begin
            priv := BytesCopy(ATag, 2, Length(ATag) - 2);
            info.AudioCodec := ckAAC;
            info.HasAudio := True;
            info.AudioPrivate := priv;
            if ParseAacAsc(priv, sr, ch) then
              begin
                info.SampleRate := sr;
                info.Channels := ch;
              end;
            Exit;
          end;
        if at = 1 then
          begin
            frameData := BytesCopy(ATag, 2, Length(ATag) - 2);
            if Length(frameData) = 0 then Exit;
            info.AudioCodec := ckAAC;
            info.HasAudio := True;
            if (info.SampleRate <= 0) and (Length(info.AudioPrivate) > 0) then
              if ParseAacAsc(info.AudioPrivate, sr, ch) then
                begin
                  info.SampleRate := sr;
                  info.Channels := ch;
                end;
            MakeAudioSample(frameData, ATsMs, ckAAC, smp);
            EmitSample(smp);
          end;
        Exit;
      end;
    if (sf = 2) or (sf = 14) then
      begin
        frameData := BytesCopy(ATag, 1, Length(ATag) - 1);
        if Length(frameData) = 0 then Exit;
        info.AudioCodec := ckMP3;
        info.HasAudio := True;
        if info.SampleRate <= 0 then
          if ParseMP3Header(frameData, sr, ch, br, fb) then
            begin
              info.SampleRate := sr;
              info.Channels := ch;
              info.BitrateKbps := br;
            end;
        MakeAudioSample(frameData, ATsMs, ckMP3, smp);
        EmitSample(smp);
        Exit;
      end;
  end;

  procedure HandleDataTag(const ATag: TBytes; var ASawMeta: Boolean;
    var AMetaAudio, AMetaVideo: Boolean);
  var
    vv: TAmfValueArray;
    j: Integer;
    objv: TAmfValue;
    s: string;
    fv: Double;
  begin
    if not AmfDecodeAll(ATag, vv) then Exit;
    for j := 0 to High(vv) do
      begin
        if vv[j].Kind = akString then
          begin
            s := LowerCase(vv[j].Str);
            if (s = 'onmetadata') or (s = '@setdataframe') then
              ASawMeta := True;
          end
        else if vv[j].Kind = akObject then
          begin
            ASawMeta := True;
            objv := vv[j];
            if (objv.PropValue('width') <> nil) or
              (objv.PropValue('videocodecid') <> nil) then
              AMetaVideo := True;
            if (objv.PropValue('audiocodecid') <> nil) or
              (objv.PropValue('audiosamplerate') <> nil) then
              AMetaAudio := True;
            if info.Width <= 0 then
              begin
                fv := objv.PropNum('width', 0);
                if fv > 0 then info.Width := Round(fv);
              end;
            if info.Height <= 0 then
              begin
                fv := objv.PropNum('height', 0);
                if fv > 0 then info.Height := Round(fv);
              end;
            if (info.SampleRate <= 0) and AMetaAudio then
              begin
                fv := objv.PropNum('audiosamplerate', 0);
                if fv > 0 then info.SampleRate := Round(fv);
                if info.Channels <= 0 then
                  begin
                    fv := objv.PropNum('channels', 0);
                    if fv <= 0 then
                      begin
                        if objv.PropValue('stereo') <> nil then
                          begin
                            if objv.PropValue('stereo').BoolVal then fv := 2 else fv := 1;
                          end
                        else
                          fv := 2;
                      end;
                    info.Channels := Round(fv);
                  end;
              end;
          end;
      end;
    AmfFreeValues(vv);
  end;

procedure AddDeferredAll;
var
  k: Integer;
begin
  for k := 0 to nDeferred - 1 do
    EmitOne(deferred[k]);
  nDeferred := 0;
  deferred := nil;
end;

begin
  Result := False;
  AError := '';
  FStats := '';
  FillChar(AInfo, SizeOf(AInfo), 0);
  FillChar(info, SizeOf(info), 0);
  Disconnect;
  ResetState;
  totalSamples := 0;
  sentVideo := 0;
  sentAudio := 0;
  nDeferred := 0;
  deferred := nil;
  infoFinalized := False;
  haveInfoCb := False;
  metaSeen := False;
  metaAudio := False;
  metaVideo := False;
  haveBaseTs := False;
  baseTsMs := 0;
  streamEnded := False;
  dbgAudio := 0; dbgVideo := 0; dbgData := 0; dbgCmd := 0; dbgOther := 0;
  if not RtmpParseUrl(AUrl, host, port, app, streamName, AError) then
    Exit;
  FSock := NetConnect(host, port, ATimeoutMs);
  if FSock = nil then
    begin
      AError := Format('connect to %s:%d failed', [host, port]);
      Exit;
    end;
  tcUrl := Format('rtmp://%s:%d/%s', [host, port, app]);
  if not Handshake(ATimeoutMs, AError) then
    Exit;
  Log('RTMP pull: connected to ' + AUrl);
  SendSetChunkSize(cRtmpChunkPreferred);
  inc(FNextTxn); txn := FNextTxn;
  payload := BuildConnectPayload(app, tcUrl, txn);
  if not SendCommand(payload, 0) then begin AError := 'send connect failed'; Exit; end;
  if not WaitTransaction(txn, ATimeoutMs, vals, AError) then Exit;
  AmfFreeValues(vals);
  Log('RTMP pull: connect accepted');
  inc(FNextTxn); txn := FNextTxn;
  payload := BuildSimpleCmd('createStream', txn, '', False, '', False);
  if not SendCommand(payload, 0) then begin AError := 'send createStream failed'; Exit; end;
  if not WaitTransaction(txn, ATimeoutMs, vals, AError) then Exit;
  FStreamId := 1;
  for i := 0 to High(vals) do
    if (i >= 2) and (vals[i].Kind = akNumber) and (vals[i].Num > 0) then
      begin
        FStreamId := LongWord(Round(vals[i].Num));
        Break;
      end;
  AmfFreeValues(vals);
  { play }
  inc(FNextTxn); txn := FNextTxn;
  cmd := TBuf.Create;
  try
    cmd.AddStringValue('play');
    cmd.AddNumberValue(txn);
    cmd.AddNullValue;
    cmd.AddStringValue(streamName);
    cmd.AddNumberValue(-2000);
    cmd.AddBoolValue(False);
    payload := cmd.ToBytes;
  finally
    cmd.Free;
  end;
  if not SendCommand(payload, FStreamId) then begin AError := 'send play failed'; Exit; end;
  Log(Format('RTMP pull: playing app=%s stream=%s id=%d', [app, streamName, FStreamId]));
  startTick := GetTimeTick;
  lastMsgTick := GetTimeTick;
  Result := True;
  while True do
    begin
      if (AStopFlag <> nil) and (AStopFlag^) then
        Break;
      if streamEnded then
        Break;
      if not ReadMessage(100, mtype, mstream, mts, payload) then
        begin
          if Integer(GetTimeTick - lastMsgTick) > ATimeoutMs then
            Break;
          if FSock = nil then Break;
          { ReadMessage returns False on both timeout and close; distinguish
            close by a zero-byte peek through a 0ms window is not available,
            so rely on the idle timeout when no traffic arrives. }
          Continue;
        end;
      lastMsgTick := GetTimeTick;
      if mtype = 8 then
        begin
          Inc(dbgAudio);
          HandleAudioTag(payload, mts);
        end
      else if mtype = 9 then
        begin
          Inc(dbgVideo);
          HandleVideoTag(payload, mts);
        end
      else if mtype = 18 then
        begin
          Inc(dbgData);
          HandleDataTag(payload, metaSeen, metaAudio, metaVideo);
        end
      else if mtype = 20 then
        begin
          Inc(dbgCmd);
          if AmfDecodeAll(payload, vals) then
            begin
              methodName := '';
              if (Length(vals) > 0) and (vals[0].Kind = akString) then
                methodName := vals[0].Str;
              if SameText(methodName, 'onStatus') then
                begin
                  code := '';
                  for i := 2 to High(vals) do
                    if vals[i].Kind = akObject then
                      begin
                        v := vals[i];
                        code := v.PropStr('code');
                        Break;
                      end;
                  Log('RTMP pull: onStatus ' + code);
                  if (Pos('Play.Stop', code) > 0) or
                    (Pos('Play.UnpublishNotify', code) > 0) or
                    (Pos('Play.Failed', code) > 0) then
                    streamEnded := True;
                end
              else if SameText(methodName, '_error') then
                begin
                  AError := 'RTMP play rejected with _error';
                  AmfFreeValues(vals);
                  Break;
                end;
              AmfFreeValues(vals);
            end;
        end;
    end;
  if nDeferred > 0 then
    begin
      if InfoReady then
        begin
          FinalizeInfo;
          AddDeferredAll;
        end
      else if not infoFinalized then
        begin
          { Flush what we have so callers can still inspect partial streams. }
          FinalizeInfo;
          AddDeferredAll;
        end;
    end;
  if (not infoFinalized) and haveInfoCb = False then
    begin
      if info.HasVideo or info.HasAudio then
        begin
          FinalizeInfo;
          AddDeferredAll;
        end;
    end;
  FStats := Format('video=%d audio=%d', [sentVideo, sentAudio]);
  Log(Format('RTMP pull: done %s (tags v=%d a=%d d=%d c=%d)', [FStats,
    dbgVideo, dbgAudio, dbgData, dbgCmd]));
  AInfo := info;
  if totalSamples = 0 then
    begin
      Result := False;
      if AError = '' then
        AError := 'RTMP pull produced no media samples';
    end;
  Disconnect;
end;

{ -------------------------------------------------------------------------- }
{ TRtmpClient server-side transport helpers                                  }
{ -------------------------------------------------------------------------- }

function TRtmpClient.ServerAccept(ASock: TNetSocket; ATimeoutMs: Integer;
  out AError: string): Boolean;
var
  c0c1, resp, c2: TBytes;
  deadline: TTimeTick;
  closed: Boolean;
  i: Integer;
  seed: LongWord;
begin
  Result := False;
  AError := '';
  FSock := ASock;
  ResetState;
  deadline := GetTimeTick + ATimeoutMs;
  if not ReadRawBytes(1 + 1536, deadline, closed, c0c1) then
    begin
      if closed then AError := 'peer closed during RTMP C0/C1'
      else AError := 'timeout waiting for RTMP C0/C1';
      Exit;
    end;
  if c0c1[0] <> 3 then
    begin
      AError := Format('unsupported RTMP version %d', [c0c1[0]]);
      Exit;
    end;
  SetLength(resp, 1 + 1536 + 1536);
  resp[0] := 3;
  seed := LongWord(GetTimeTick) xor $3C6EF372;
  { S1: 4-byte time + 4-byte zero version (simple handshake) + 1528 random. }
  FillChar(resp[1], 8, 0);
  for i := 9 to 1536 do
    begin
      seed := seed * 1103515245 + 12345;
      resp[i] := Byte(seed shr 16);
    end;
  { S2 echoes the client's C1 by RTMP 1.0 specification. }
  CopyPtr(@c0c1[1], @resp[1 + 1536], 1536);
  if not FSock.SendAll(resp[0], Length(resp)) then
    begin
      AError := 'send RTMP S0/S1/S2 failed';
      Exit;
    end;
  if not ReadRawBytes(1536, deadline, closed, c2) then
    begin
      if closed then AError := 'peer closed during RTMP C2'
      else AError := 'timeout waiting for RTMP C2';
      Exit;
    end;
  Result := True;
end;

function TRtmpClient.RecvMessage(ATimeoutMs: Integer; out AType: Byte;
  out AStreamId, ATs: LongWord; out APayload: TBytes): Boolean;
begin
  Result := ReadMessage(ATimeoutMs, AType, AStreamId, ATs, APayload);
end;

function TRtmpClient.SendServerMessage(ACsid: Byte; AType: Byte; AStreamId,
  ATs: LongWord; const APayload: TBytes): Boolean;
begin
  Result := SendMessage(ACsid, AType, AStreamId, ATs, APayload);
end;

function TRtmpClient.SendChunkSizeNow(ASize: Integer): Boolean;
begin
  Result := SendSetChunkSize(ASize);
end;

{ -------------------------------------------------------------------------- }
{ TRtmpServer command payload builders                                       }
{ -------------------------------------------------------------------------- }

function BuildConnectResult(ATxn: Integer): TBytes;
var
  b: TBuf;
begin
  b := TBuf.Create;
  try
    b.AddStringValue('_result');
    b.AddNumberValue(ATxn);
    b.AddObjectStart;
    b.AddPropName('fmsVer'); b.AddStringValue('FMS/3,0,1,123');
    b.AddPropName('capabilities'); b.AddNumberValue(31);
    b.AddObjectEnd;
    b.AddObjectStart;
    b.AddPropName('level'); b.AddStringValue('status');
    b.AddPropName('code'); b.AddStringValue('NetConnection.Connect.Success');
    b.AddPropName('description'); b.AddStringValue('Connection succeeded.');
    b.AddPropName('objectEncoding'); b.AddNumberValue(0);
    b.AddObjectEnd;
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildSimpleResult(ATxn: Integer; AWithStreamId: Boolean): TBytes;
var
  b: TBuf;
begin
  b := TBuf.Create;
  try
    b.AddStringValue('_result');
    b.AddNumberValue(ATxn);
    b.AddNullValue;
    if AWithStreamId then
      b.AddNumberValue(1);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildOnStatusCmd(const ACode, ADesc, ALevel: string): TBytes;
var
  b: TBuf;
begin
  b := TBuf.Create;
  try
    b.AddStringValue('onStatus');
    b.AddNumberValue(0);
    b.AddNullValue;
    b.AddObjectStart;
    b.AddPropName('level'); b.AddStringValue(ALevel);
    b.AddPropName('code'); b.AddStringValue(ACode);
    b.AddPropName('description'); b.AddStringValue(ADesc);
    b.AddPropName('details'); b.AddStringValue('');
    b.AddPropName('clientid'); b.AddNumberValue(1);
    b.AddObjectEnd;
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

function BuildStreamBegin(AStreamId: LongWord): TBytes;
var
  b: TBuf;
begin
  b := TBuf.Create;
  try
    b.AddBE16(0); { User Control event 0 = Stream Begin }
    b.AddBE32(AStreamId);
    Result := b.ToBytes;
  finally
    b.Free;
  end;
end;

{ -------------------------------------------------------------------------- }
{ TRtmpRoom                                                                  }
{ -------------------------------------------------------------------------- }

constructor TRtmpRoom.Create(const AKey: string);
begin
  inherited Create;
  Key := AKey;
  Publisher := nil;
  Meta := nil;
  HasMeta := False;
  VideoSeq := nil;
  HasVideoSeq := False;
  AudioSeqs := nil;
  Gop := nil;
  GopBytes := 0;
  Players := nil;
end;

{ -------------------------------------------------------------------------- }
{ TRtmpServerConn                                                            }
{ -------------------------------------------------------------------------- }

constructor TRtmpServerConn.Create(AServer: TRtmpServer; ASock: TNetSocket);
begin
  inherited Create;
  Server := AServer;
  Sock := ASock;
  Transport := nil;
  App := '';
  StreamName := '';
  Room := nil;
  Role := 0;
  StopFlag := False;
  ClosedFlag := False;
  WriterStarted := False;
  WriterDone := True;
  QueueClosed := False;
  QueueLock := TCriticalSection.Create;
  Queue := nil;
  QueueHead := 0;
end;

destructor TRtmpServerConn.Destroy;
begin
  if Transport <> nil then
    begin
      Transport.Disconnect;
      Transport.Free;
      Transport := nil;
    end;
  QueueLock.Free;
  inherited Destroy;
end;

procedure TRtmpServerConn.Enqueue(AType: Byte; ATs: LongWord;
  const APayload: TBytes);
var
  n, i: Integer;
begin
  if QueueLock = nil then Exit;
  QueueLock.Enter;
  try
    if QueueClosed then Exit;
    n := Length(Queue);
    if (QueueHead > 512) and (QueueHead * 2 >= n) then
      begin
        for i := QueueHead to n - 1 do
          Queue[i - QueueHead] := Queue[i];
        SetLength(Queue, n - QueueHead);
        QueueHead := 0;
        n := Length(Queue);
      end;
    SetLength(Queue, n + 1);
    Queue[n].MsgType := AType;
    Queue[n].Ts := ATs;
    Queue[n].Data := BytesCopy(APayload, 0, Length(APayload));
  finally
    QueueLock.Leave;
  end;
end;

procedure TRtmpServerConn.CloseQueue;
begin
  if QueueLock = nil then Exit;
  QueueLock.Enter;
  try
    QueueClosed := True;
  finally
    QueueLock.Leave;
  end;
end;

function TRtmpServerConn.Dequeue(out ATag: TRtmpTag): Boolean;
var
  n, i: Integer;
begin
  Result := False;
  if QueueLock = nil then Exit;
  QueueLock.Enter;
  try
    n := Length(Queue);
    if QueueHead >= n then
      begin
        if n > 0 then
          begin
            SetLength(Queue, 0);
            QueueHead := 0;
          end;
        Exit;
      end;
    ATag := Queue[QueueHead];
    Queue[QueueHead].Data := nil;
    Inc(QueueHead);
    if QueueHead >= n then
      begin
        SetLength(Queue, 0);
        QueueHead := 0;
      end
    else if (QueueHead > 512) and (QueueHead * 2 >= n) then
      begin
        for i := QueueHead to n - 1 do
          Queue[i - QueueHead] := Queue[i];
        SetLength(Queue, n - QueueHead);
        QueueHead := 0;
      end;
    Result := True;
  finally
    QueueLock.Leave;
  end;
end;

procedure TRtmpServerConn.WriterLoop;
var
  tag: TRtmpTag;
  csid: Byte;
begin
  try
    while True do
      begin
        if StopFlag and (not QueueClosed) then Break;
        if not Dequeue(tag) then
          begin
            if QueueClosed or StopFlag then Break;
            Sleep(2);
            Continue;
          end;
        if StopFlag and (not QueueClosed) then Break;
        case tag.MsgType of
          8: csid := 4;
          9: csid := 6;
          18: csid := 5;
        else
          csid := 3;
        end;
        if (Transport = nil) or
          (not Transport.SendServerMessage(csid, tag.MsgType, 1, tag.Ts,
            tag.Data)) then
          begin
            StopFlag := True;
            ClosedFlag := True;
            Break;
          end;
      end;
    if QueueClosed then
      ClosedFlag := True;
  finally
    WriterDone := True;
  end;
end;

procedure TRtmpServerConn.ReaderLoop;
var
  mtype: Byte;
  mstream, mts: LongWord;
  payload: TBytes;
  vals: TAmfValueArray;
  methodName, appName, streamName: string;
  txn, i: Integer;
  negStart: TTimeTick;
  v: TAmfValue;
begin
  negStart := GetTimeTick;
  while not StopFlag do
    begin
      if ClosedFlag then Break;
      if not Transport.RecvMessage(200, mtype, mstream, mts, payload) then
        begin
          if (Sock <> nil) and (not Sock.Connected) then Break;
          if (Role = 0) and
            (Integer(GetTimeTick - negStart) > 15000) then Break;
          Continue;
        end;
      if mtype = 20 then
        begin
          if not AmfDecodeAll(payload, vals) then
            Continue;
          try
            methodName := '';
            txn := 0;
            if (Length(vals) > 0) and (vals[0].Kind = akString) then
              methodName := vals[0].Str;
            if (Length(vals) > 1) and (vals[1].Kind = akNumber) then
              txn := Round(vals[1].Num);
            if SameText(methodName, 'connect') then
              begin
                appName := 'live';
                if (Length(vals) > 2) and (vals[2].Kind = akObject) then
                  begin
                    v := vals[2].PropValue('app');
                    if (v <> nil) and (v.Kind = akString) and
                      (v.Str <> '') then
                      appName := v.Str;
                  end;
                App := appName;
                Transport.SendServerMessage(3, 20, 0, 0,
                  BuildConnectResult(txn));
                Server.Log('RTMP server: connect app=' + App);
              end
            else if SameText(methodName, 'releaseStream') or
              SameText(methodName, 'FCPublish') then
              begin
                Transport.SendServerMessage(3, 20, 0, 0,
                  BuildSimpleResult(txn, False));
              end
            else if SameText(methodName, 'createStream') then
              begin
                Transport.SendServerMessage(3, 20, 0, 0,
                  BuildSimpleResult(txn, True));
              end
            else if SameText(methodName, 'publish') then
              begin
                streamName := '';
                if (Length(vals) > 3) and (vals[3].Kind = akString) then
                  streamName := vals[3].Str;
                if streamName = '' then streamName := 'live';
                StreamName := streamName;
                if App = '' then App := 'live';
                Room := Server.FindOrCreateRoom(App + '/' + StreamName);
                if Server.RegisterPublisher(Room, Self) then
                  begin
                    Role := 1;
                    Transport.SendServerMessage(3, 20, 1, 0,
                      BuildOnStatusCmd('NetStream.Publish.Start',
                        'Start publishing', 'status'));
                    Server.Log('RTMP server: publish ' + Room.Key);
                  end
                else
                  begin
                    Transport.SendServerMessage(3, 20, 1, 0,
                      BuildOnStatusCmd('NetStream.Publish.BadName',
                        'Stream already publishing', 'error'));
                    Break;
                  end;
              end
            else if SameText(methodName, 'play') then
              begin
                streamName := '';
                if (Length(vals) > 3) and (vals[3].Kind = akString) then
                  streamName := vals[3].Str;
                if streamName = '' then streamName := 'live';
                StreamName := streamName;
                if App = '' then App := 'live';
                Room := Server.FindRoom(App + '/' + StreamName);
                if (Room = nil) or (Room.Publisher = nil) then
                  begin
                    Transport.SendServerMessage(3, 20, 1, 0,
                      BuildOnStatusCmd('NetStream.Play.StreamNotFound',
                        'Stream not found', 'error'));
                    Break;
                  end;
                Role := 2;
                Transport.SendServerMessage(2, 4, 0, 0,
                  BuildStreamBegin(1));
                Transport.SendServerMessage(3, 20, 1, 0,
                  BuildOnStatusCmd('NetStream.Play.Reset', 'Reset', 'status'));
                Transport.SendServerMessage(3, 20, 1, 0,
                  BuildOnStatusCmd('NetStream.Play.Start', 'Start', 'status'));
                Transport.SendServerMessage(3, 20, 1, 0,
                  BuildOnStatusCmd('NetStream.Data.Start', 'Data start',
                    'status'));
                if not Server.RegisterPlayer(Room, Self) then
                  begin
                    Transport.SendServerMessage(3, 20, 1, 0,
                      BuildOnStatusCmd('NetStream.Play.StreamNotFound',
                        'Stream not found', 'error'));
                    Break;
                  end;
                WriterDone := False;
                WriterStarted := True;
                TCompute.RunM_NP(WriterLoop);
                Server.Log('RTMP server: play ' + Room.Key);
              end
            else if SameText(methodName, 'deleteStream') or
              SameText(methodName, 'FCUnpublish') or
              SameText(methodName, 'closeStream') then
              begin
                if Role = 1 then Break;
              end;
          finally
            AmfFreeValues(vals);
          end;
          Continue;
        end;
      if (mtype = 8) or (mtype = 9) or (mtype = 18) then
        begin
          if (Role = 1) and (Room <> nil) then
            Server.Broadcast(Room, mtype, mts, payload);
        end;
    end;
end;

procedure TRtmpServerConn.Run;
var
  err: string;
  waited: Integer;
begin
  try
    Transport := TRtmpClient.Create;
    if not Transport.ServerAccept(Sock, 10000, err) then
      begin
        Server.Log('RTMP server: handshake failed: ' + err);
        Exit;
      end;
    { Transport now owns the accepted socket; Sock stays as a non-owning
      reference for peer-closed checks in ReaderLoop. }
    Transport.SendChunkSizeNow(cRtmpChunkPreferred);
    ReaderLoop;
    StopFlag := True;
    CloseQueue;
    if (Role = 1) and (Room <> nil) then
      Server.PublisherGone(Room, Self);
    if WriterStarted then
      begin
        waited := 0;
        while (not WriterDone) and (waited < 2500) do
          begin
            Sleep(5);
            Inc(waited, 5);
          end;
      end;
    if Transport <> nil then
      begin
        Transport.Disconnect;
        Transport.Free;
        Transport := nil;
      end;
  finally
    Server.RemoveConn(Self);
    Self.Free;
  end;
end;

{ -------------------------------------------------------------------------- }
{ TRtmpServer                                                                }
{ -------------------------------------------------------------------------- }

constructor TRtmpServer.Create;
begin
  inherited Create;
  FListener := nil;
  FLock := TCriticalSection.Create;
  FRooms := nil;
  FConns := nil;
  FStop := True;
  FPort := 0;
  FOnLog := nil;
  FStats := '';
  FTagCount := 0;
end;

destructor TRtmpServer.Destroy;
begin
  Stop;
  if FListener <> nil then
    begin
      FListener.Free;
      FListener := nil;
    end;
  FLock.Free;
  inherited Destroy;
end;

procedure TRtmpServer.Log(const AText: string);
begin
  if Assigned(FOnLog) then
    FOnLog(AText);
end;

function TRtmpServer.Active: Boolean;
begin
  Result := (FListener <> nil) and (not FStop);
end;

function TRtmpServer.Start(const AHost: string; APort: Integer): Boolean;
begin
  Result := False;
  if (FListener <> nil) and (not FStop) then Exit;
  FListener := TNetListener.Create;
  if not FListener.Listen(AHost, APort) then
    begin
      FListener.Free;
      FListener := nil;
      Exit;
    end;
  FPort := APort;
  FStop := False;
  TCompute.RunM_NP(AcceptLoop);
  Result := True;
end;

procedure TRtmpServer.Stop;
var
  i, waited: Integer;
  list: array of TRtmpServerConn;
begin
  if FListener = nil then Exit;
  FStop := True;
  if FListener <> nil then
    begin
      FListener.Close;
      FListener.Free;
      FListener := nil;
    end;
  FLock.Enter;
  try
    SetLength(list, Length(FConns));
    for i := 0 to High(FConns) do
      list[i] := FConns[i];
  finally
    FLock.Leave;
  end;
  for i := 0 to High(list) do
    if list[i] <> nil then
      begin
        list[i].StopFlag := True;
        list[i].CloseQueue;
      end;
  waited := 0;
  while waited < 3000 do
    begin
      FLock.Enter;
      try
        if Length(FConns) = 0 then
          Break;
      finally
        FLock.Leave;
      end;
      Sleep(10);
      Inc(waited, 10);
    end;
  FLock.Enter;
  try
    for i := 0 to High(FRooms) do
      FRooms[i].Free;
    FRooms := nil;
  finally
    FLock.Leave;
  end;
  FStats := Format('tags=%d', [FTagCount]);
end;

procedure TRtmpServer.AddConn(C: TRtmpServerConn);
begin
  FLock.Enter;
  try
    SetLength(FConns, Length(FConns) + 1);
    FConns[High(FConns)] := C;
  finally
    FLock.Leave;
  end;
end;

procedure TRtmpServer.RemoveConn(C: TRtmpServerConn);
var
  i, j, n: Integer;
  room: TRtmpRoom;
begin
  FLock.Enter;
  try
    for i := 0 to High(FConns) do
      if FConns[i] = C then
        begin
          if i < High(FConns) then
            CopyPtr(@FConns[i + 1], @FConns[i],
              (Length(FConns) - i - 1) * SizeOf(FConns[0]));
          SetLength(FConns, Length(FConns) - 1);
          Break;
        end;
    for j := 0 to High(FRooms) do
      begin
        room := FRooms[j];
        for i := 0 to High(room.Players) do
          if room.Players[i] = C then
            begin
              n := Length(room.Players);
              if i < n - 1 then
                CopyPtr(@room.Players[i + 1], @room.Players[i],
                  (n - i - 1) * SizeOf(room.Players[0]));
              SetLength(room.Players, n - 1);
              Break;
            end;
      end;
  finally
    FLock.Leave;
  end;
end;

function TRtmpServer.FindRoom(const AKey: string): TRtmpRoom;
var
  i: Integer;
begin
  Result := nil;
  for i := 0 to High(FRooms) do
    if FRooms[i].Key = AKey then
      begin
        Result := FRooms[i];
        Exit;
      end;
end;

function TRtmpServer.FindOrCreateRoom(const AKey: string): TRtmpRoom;
begin
  FLock.Enter;
  try
    Result := FindRoom(AKey);
    if Result = nil then
      begin
        Result := TRtmpRoom.Create(AKey);
        SetLength(FRooms, Length(FRooms) + 1);
        FRooms[High(FRooms)] := Result;
      end;
  finally
    FLock.Leave;
  end;
end;

function TRtmpServer.RegisterPublisher(ARoom: TRtmpRoom;
  C: TRtmpServerConn): Boolean;
begin
  Result := False;
  if ARoom = nil then Exit;
  FLock.Enter;
  try
    if ARoom.Publisher <> nil then Exit;
    ARoom.Publisher := C;
    ARoom.Meta := nil;
    ARoom.HasMeta := False;
    ARoom.VideoSeq := nil;
    ARoom.HasVideoSeq := False;
    ARoom.AudioSeqs := nil;
    ARoom.Gop := nil;
    ARoom.GopBytes := 0;
    Result := True;
  finally
    FLock.Leave;
  end;
end;

function TRtmpServer.RegisterPlayer(ARoom: TRtmpRoom;
  C: TRtmpServerConn): Boolean;
var
  i: Integer;
begin
  Result := False;
  if ARoom = nil then Exit;
  FLock.Enter;
  try
    if (ARoom.Publisher = nil) or (C = nil) then Exit;
    if ARoom.HasMeta then
      C.Enqueue(18, 0, ARoom.Meta);
    if ARoom.HasVideoSeq then
      C.Enqueue(9, 0, ARoom.VideoSeq);
    for i := 0 to High(ARoom.AudioSeqs) do
      C.Enqueue(8, 0, ARoom.AudioSeqs[i]);
    for i := 0 to High(ARoom.Gop) do
      C.Enqueue(ARoom.Gop[i].MsgType, ARoom.Gop[i].Ts, ARoom.Gop[i].Data);
    SetLength(ARoom.Players, Length(ARoom.Players) + 1);
    ARoom.Players[High(ARoom.Players)] := C;
    Result := True;
  finally
    FLock.Leave;
  end;
end;

procedure TRtmpServer.PublisherGone(ARoom: TRtmpRoom; C: TRtmpServerConn);
var
  i: Integer;
  st: TBytes;
begin
  if ARoom = nil then Exit;
  FLock.Enter;
  try
    if ARoom.Publisher = C then
      ARoom.Publisher := nil;
    for i := 0 to High(ARoom.Players) do
      if ARoom.Players[i] <> nil then
        begin
          try
            ARoom.Players[i].Enqueue(20, 0,
              BuildOnStatusCmd('NetStream.Play.UnpublishNotify',
                'Stream unpublished', 'status'));
          except
          end;
          ARoom.Players[i].CloseQueue;
        end;
    ARoom.Gop := nil;
    ARoom.GopBytes := 0;
    Log('RTMP server: unpublish ' + ARoom.Key);
  finally
    FLock.Leave;
  end;
end;

procedure TRtmpServer.Broadcast(ARoom: TRtmpRoom; AType: Byte;
  ATs: LongWord; const APayload: TBytes);
var
  i: Integer;
  b0: Byte;
  sf, ptype, ft, codecId: Integer;
  isEnh, isCfg, isKey: Boolean;
  n: Integer;
begin
  if (ARoom = nil) or (Length(APayload) = 0) then Exit;
  FLock.Enter;
  try
    Inc(FTagCount);
    isCfg := False;
    isKey := False;
    b0 := APayload[0];
    if AType = 18 then
      begin
        ARoom.Meta := BytesCopy(APayload, 0, Length(APayload));
        ARoom.HasMeta := True;
      end
    else if AType = 9 then
      begin
        isEnh := (b0 and $80) <> 0;
        if isEnh then
          begin
            ft := (b0 shr 4) and $07;
            ptype := b0 and $0F;
            isCfg := ptype = 0;
            isKey := (ft = 1) and (ptype = 1);
          end
        else
          begin
            codecId := b0 and $0F;
            ft := (b0 shr 4) and $0F;
            if Length(APayload) >= 2 then ptype := APayload[1]
            else ptype := -1;
            isCfg := (ptype = 0);
            isKey := (ft = 1) and (ptype = 1);
          end;
        if isCfg then
          begin
            ARoom.VideoSeq := BytesCopy(APayload, 0, Length(APayload));
            ARoom.HasVideoSeq := True;
            ARoom.Gop := nil;
            ARoom.GopBytes := 0;
          end
        else
          begin
            if isKey then
              begin
                ARoom.Gop := nil;
                ARoom.GopBytes := 0;
              end;
            n := Length(ARoom.Gop);
            SetLength(ARoom.Gop, n + 1);
            ARoom.Gop[n].MsgType := AType;
            ARoom.Gop[n].Ts := ATs;
            ARoom.Gop[n].Data := BytesCopy(APayload, 0, Length(APayload));
            Inc(ARoom.GopBytes, Length(APayload));
            if (Length(ARoom.Gop) > 4096) or
              (ARoom.GopBytes > 16 * 1024 * 1024) then
              begin
                { Safety cap: drop the oldest half so memory stays bounded. }
                n := Length(ARoom.Gop) div 2;
                CopyPtr(@ARoom.Gop[n], @ARoom.Gop[0],
                  (Length(ARoom.Gop) - n) * SizeOf(ARoom.Gop[0]));
                SetLength(ARoom.Gop, Length(ARoom.Gop) - n);
                ARoom.GopBytes := 0;
                for i := 0 to High(ARoom.Gop) do
                  Inc(ARoom.GopBytes, Length(ARoom.Gop[i].Data));
              end;
          end;
      end
    else if AType = 8 then
      begin
        sf := (b0 shr 4) and $0F;
        isEnh := sf = 9;
        ptype := -1;
        if isEnh then
          ptype := b0 and $0F;
        if (sf = 10) and (Length(APayload) >= 2) and
          (APayload[1] = 0) then
          isCfg := True;
        if isEnh and ((ptype = 0) or (ptype = 3) or (ptype = 4)) then
          isCfg := True;
        if isCfg then
          begin
            { Enhanced sequence start replaces the primary config tag;
              multichannel (ptype 3/4) tags are appended after it. }
            if isEnh and (ptype <> 0) and (Length(ARoom.AudioSeqs) > 0) then
              begin
                SetLength(ARoom.AudioSeqs, Length(ARoom.AudioSeqs) + 1);
                ARoom.AudioSeqs[High(ARoom.AudioSeqs)] :=
                  BytesCopy(APayload, 0, Length(APayload));
              end
            else
              begin
                SetLength(ARoom.AudioSeqs, 1);
                ARoom.AudioSeqs[0] := BytesCopy(APayload, 0,
                  Length(APayload));
              end;
          end
        else
          begin
            n := Length(ARoom.Gop);
            SetLength(ARoom.Gop, n + 1);
            ARoom.Gop[n].MsgType := AType;
            ARoom.Gop[n].Ts := ATs;
            ARoom.Gop[n].Data := BytesCopy(APayload, 0, Length(APayload));
            Inc(ARoom.GopBytes, Length(APayload));
            if (Length(ARoom.Gop) > 4096) or
              (ARoom.GopBytes > 16 * 1024 * 1024) then
              begin
                n := Length(ARoom.Gop) div 2;
                CopyPtr(@ARoom.Gop[n], @ARoom.Gop[0],
                  (Length(ARoom.Gop) - n) * SizeOf(ARoom.Gop[0]));
                SetLength(ARoom.Gop, Length(ARoom.Gop) - n);
                ARoom.GopBytes := 0;
                for i := 0 to High(ARoom.Gop) do
                  Inc(ARoom.GopBytes, Length(ARoom.Gop[i].Data));
              end;
          end;
      end;
    { Config tags are cached for late joiners above, and must also be sent to
      players that connected before the publisher's config arrived. }
    for i := 0 to High(ARoom.Players) do
      if ARoom.Players[i] <> nil then
        ARoom.Players[i].Enqueue(AType, ATs, APayload);
  finally
    FLock.Leave;
  end;
end;

procedure TRtmpServer.AcceptLoop;
var
  sock: TNetSocket;
  conn: TRtmpServerConn;
begin
  while not FStop do
    begin
      sock := FListener.Accept(100);
      if sock <> nil then
        begin
          if FStop then
            begin
              sock.Free;
              Break;
            end;
          conn := TRtmpServerConn.Create(Self, sock);
          AddConn(conn);
          TCompute.RunM_NP(conn.Run);
        end;
    end;
end;

end.
