unit MediaKit.RTSP;

{ Pure-Pascal RTSP 1.0 + RTP streaming engine for Z.Container.

  Supports pushing (ANNOUNCE/SETUP/RECORD) and pulling (DESCRIBE/SETUP/PLAY)
  for H.264, H.265, MP3, AAC, FLAC and Opus. Both a client and a small live
  server are provided: the server accepts a publisher and relays RTP to any
  number of players (TCP interleaved or plain UDP), which lets the library
  self-test without third-party tools while the client/server also
  interoperate with ffmpeg.

  RTP payload mapping:
    H.264 : RFC 6184 single NAL / STAP-A / FU-A
    H.265 : RFC 7798 single NAL / AP / FU
    AAC   : RFC 3640 MPEG4-GENERIC (AAC-hbr, one or more AUs per packet)
    MP3   : RFC 2250 MPA (16-bit MBZ + 16-bit fragment offset, 90 kHz clock)
    Opus  : RFC 7587 raw Opus packet
    FLAC  : Z.Container private framing [len:BE32][offset:BE32][bytes]
            (ffmpeg has no RTP FLAC payload handler, so FLAC RTSP interop is
            limited to Z.Container peers; MP4/MKV and RTMP FLAC stay fully
            interoperable). }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}

interface

uses
  SysUtils, Classes, Math, SyncObjs,
  Z.Core, MediaKit.Container.Types, MediaKit.Container.Codec, MediaKit.Stream,
  MediaKit.Net;

type
  TStreamInfoProc = procedure(const AInfo: TStreamMediaInfo) of object;

  { Parsed SDP track description. }
  TRtspSdpTrack = record
    Kind: TTrackKind;
    Codec: TCodecKind;
    PayloadType: Integer;
    EncodingName: string;
    ClockRate: Integer;
    Channels: Integer;
    Control: string;
    Fmtp: string;
  end;
  TRtspSdpTrackArray = array of TRtspSdpTrack;

  TRtspSdp = record
    Info: TStreamMediaInfo;
    Tracks: TRtspSdpTrackArray;
  end;

  { One RTSP request or response. HeaderLines keeps raw "Name: Value" lines. }
  TRtspMessage = record
    IsRequest: Boolean;
    Method: string;
    URI: string;
    Version: string;
    StatusLine: string;
    StatusCode: Integer;
    HeaderLines: array of string;
    Body: string;
  end;

  { Buffered reader that separates interleaved '$' RTP frames from RTSP text. }
  TRtspConnReader = class
  private
    FSock: TNetSocket;
    FBuf: TBytes;
    FLen: Integer;
    procedure Consume(ACount: Integer);
    procedure Append(const AData: TBytes; ACount: Integer);
  public
    constructor Create(ASock: TNetSocket);
    { Returns 0 = timeout, 1 = interleaved frame, 2 = RTSP message, -1 = closed. }
    function ReadEvent(ATimeoutMs: Integer; out AIsInterleaved: Boolean;
      out AChannel: Byte; out APayload: TBytes;
      out AMsg: TRtspMessage): Integer;
  end;

  { RTP depacketizer for one track. Push() returns at most one media sample. }
  TRtpDepacketizer = class
  private
    FKind: TTrackKind;
    FCodec: TCodecKind;
    FClockRate: Integer;
    FPayloadType: Integer;
    FAuNals: TBytesArray;
    FAuActive: Boolean;
    FAuKey: Boolean;
    FFuBuf: TBytes;
    FFuActive: Boolean;
    FFragBuf: TBytes;
    FFragExpected: Integer;
    FSps, FPps, FVps: TBytes;
    FConfigChanged: Boolean;
    FPendingData: TBytesArray;
    FPendingTickOffset: array of Integer;
    procedure ResetAU;
    procedure AddNal(const ANal: TBytes; AIsH265: Boolean);
    function FlushVideo(out ASample: TStreamSample): Boolean;
    function PushH264(const APayload: TBytes; AMarker: Boolean;
      out ASample: TStreamSample): Boolean;
    function PushH265(const APayload: TBytes; AMarker: Boolean;
      out ASample: TStreamSample): Boolean;
    procedure ParseAAC(const APayload: TBytes);
    function PopAAC(out ASample: TStreamSample;
      out ATickOffset: Integer): Boolean;
    function PushMP3(const APayload: TBytes; AMarker: Boolean;
      out ASample: TStreamSample): Boolean;
    function PushOpus(const APayload: TBytes; out ASample: TStreamSample): Boolean;
    function PushFLAC(const APayload: TBytes; AMarker: Boolean;
      out ASample: TStreamSample): Boolean;
  public
    constructor Create(AKind: TTrackKind; ACodec: TCodecKind;
      AClockRate, APayloadType: Integer);
    destructor Destroy; override;
    function Push(ATs: LongWord; AMarker: Boolean; const APayload: TBytes;
      out ASample: TStreamSample; out ATickOffset: Integer): Boolean;
    function PopPendingAudio(out ASample: TStreamSample;
      out ATickOffset: Integer): Boolean;
    function TakeVideoPrivate(out ACodecPrivate: TBytes): Boolean;
    property ConfigChanged: Boolean read FConfigChanged;
  end;

  { RTSP/RTP client: Push() publishes a file source, Pull() receives and
    invokes OnInfo once + OnSample for every depacketized sample. }
  TRTSPClient = class
  private
    FSock: TNetSocket;
    FReader: TRtspConnReader;
    FCSeq: Integer;
    FSession: string;
    FOnLog: TStreamLogProc;
    FOnSample: TStreamSampleProc;
    FOnInfo: TStreamInfoProc;
    FStats: string;
    procedure Log(const AText: string);
    function Request(const AMethod, AUri, AExtraHeaders, AContentType,
      ABody: string; ATimeoutMs: Integer; out AResp: TRtspMessage;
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
    property OnInfo: TStreamInfoProc read FOnInfo write FOnInfo;
    property Stats: string read FStats;
  end;

  { Live RTSP server: accepts a publisher and relays RTP to players. }
  TRTSPServer = class
  private
    FListener: TNetListener;
    FLock: TCriticalSection;
    FInfo: TStreamMediaInfo;
    FHasPublisher: Boolean;
    FStop: Boolean;
    FPort: Integer;
    FOnLog: TStreamLogProc;
    FCache: array of record
      IsVideo: Boolean;
      Data: TBytes;
    end;
    FCacheSize: Int64;
    FPlayers: array of TObject;
    FPublisherCount: Integer;
    FPlayerCount: Integer;
    FPublishedPackets: Int64;
    FForwardedPackets: Int64;
    FUdpPortCursor: Integer;
    procedure Log(const AText: string);
    procedure AcceptLoop;
    procedure HandleConnection(ASock: TNetSocket);
    procedure PublishPacket(const APacket: TBytes; AIsVideo: Boolean);
    procedure RegisterPlayer(APlayer: TObject);
    procedure UnregisterPlayer(APlayer: TObject);
    function AllocUdpSocket(out APort: Integer): TNetUdpSocket;
    procedure SendResponse(ASock: TNetSocket; const ACSeq: string;
      ACode: Integer; const AReason, AExtraHeaders, AContentType,
      ABody: string);
  public
    constructor Create;
    destructor Destroy; override;
    function Start(const AHost: string; APort: Integer): Boolean;
    procedure Stop;
    function GetInfo(out AInfo: TStreamMediaInfo): Boolean;
    property OnLog: TStreamLogProc read FOnLog write FOnLog;
    property Port: Integer read FPort;
    property HasPublisher: Boolean read FHasPublisher;
    property PublisherCount: Integer read FPublisherCount;
    property PlayerCount: Integer read FPlayerCount;
    property PublishedPackets: Int64 read FPublishedPackets;
    property ForwardedPackets: Int64 read FForwardedPackets;
  end;

{ SDP helpers. }
function RtspBuildSDP(const AInfo: TStreamMediaInfo;
  const AOriginHost: string = '127.0.0.1'): string;
function RtspParseSDP(const ASdp: string; out ASdpInfo: TRtspSdp): Boolean;
function RtspUrlHostPort(const AUrl: string; out AHost: string;
  out APort: Integer; out APath: string): Boolean;

implementation

{ -------------------------------------------------------------------------- }
{ Small helpers                                                              }
{ -------------------------------------------------------------------------- }

function ParseInterleavedChannels(const ATransport: string;
  out AHas: Boolean; out ARtp, ARtcp: Integer): Boolean;
var
  p, q, p2: Integer;
  s: string;
begin
  AHas := False;
  ARtp := 0;
  ARtcp := 1;
  Result := False;
  p := Pos('interleaved=', LowerCase(ATransport));
  if p <= 0 then
    Exit;
  s := Copy(ATransport, p + Length('interleaved='), MaxInt);
  q := Pos(';', s);
  if q > 0 then s := Copy(s, 1, q - 1);
  q := Pos(',', s);
  if q > 0 then s := Copy(s, 1, q - 1);
  s := Trim(s);
  p2 := Pos('-', s);
  if p2 > 0 then
    begin
      ARtp := StrToIntDef(Trim(Copy(s, 1, p2 - 1)), 0);
      ARtcp := StrToIntDef(Trim(Copy(s, p2 + 1, MaxInt)), ARtp + 1);
    end
  else
    begin
      ARtp := StrToIntDef(s, 0);
      ARtcp := ARtp + 1;
    end;
  AHas := True;
  Result := True;
end;

function ParseClientPort(const ATransport: string; out AHas: Boolean;
  out APort: Integer): Boolean;
var
  p, q, p2: Integer;
  s: string;
begin
  AHas := False;
  APort := 0;
  Result := False;
  p := Pos('client_port=', LowerCase(ATransport));
  if p <= 0 then
    Exit;
  s := Copy(ATransport, p + Length('client_port='), MaxInt);
  q := Pos(';', s);
  if q > 0 then s := Copy(s, 1, q - 1);
  q := Pos(',', s);
  if q > 0 then s := Copy(s, 1, q - 1);
  s := Trim(s);
  p2 := Pos('-', s);
  if p2 > 0 then s := Copy(s, 1, p2 - 1);
  APort := StrToIntDef(Trim(s), 0);
  AHas := APort > 0;
  Result := AHas;
end;

function TransportWantsTcp(const ATransport: string): Boolean;
var
  low: string;
begin
  low := LowerCase(ATransport);
  Result := (Pos('rtp/avp/tcp', low) > 0) or (Pos('interleaved=', low) > 0);
end;

function MsgHeader(const AMsg: TRtspMessage; const AName: string): string;
var
  i, p: Integer;
  line, name, value: string;
begin
  Result := '';
  for i := 0 to High(AMsg.HeaderLines) do
    begin
      line := AMsg.HeaderLines[i];
      p := Pos(':', line);
      if p <= 0 then
        Continue;
      name := Trim(Copy(line, 1, p - 1));
      if SameText(name, AName) then
        begin
          value := Trim(Copy(line, p + 1, MaxInt));
          if Result <> '' then
            Result := Result + ', ';
          Result := Result + value;
        end;
    end;
end;

function FmtpGet(const AFmtp, AKey: string): string;
var
  i, p, n, q: Integer;
  part, key, value: string;
begin
  Result := '';
  i := 1;
  n := Length(AFmtp);
  while i <= n do
    begin
      p := i;
      while (p <= n) and (AFmtp[p] <> ';') do
        Inc(p);
      part := Trim(Copy(AFmtp, i, p - i));
      q := Pos('=', part);
      if q > 0 then
        begin
          key := Trim(Copy(part, 1, q - 1));
          value := Trim(Copy(part, q + 1, MaxInt));
          if SameText(key, AKey) then
            begin
              Result := value;
              Exit;
            end;
        end
      else if SameText(part, AKey) then
        begin
          Result := '1';
          Exit;
        end;
      i := p + 1;
    end;
end;

procedure ParseRtspMessage(const AText: string; out AMsg: TRtspMessage);
var
  p, lineStart, lineEnd, q: Integer;
  head, line, rest: string;
  firstLine: Boolean;
begin
  FillChar(AMsg, SizeOf(AMsg), 0);
  AMsg.HeaderLines := nil;
  AMsg.Body := '';
  AMsg.StatusCode := 0;
  p := Pos(#13#10#13#10, AText);
  if p > 0 then
    begin
      head := Copy(AText, 1, p - 1);
      AMsg.Body := Copy(AText, p + 4, MaxInt);
    end
  else
    head := AText;
  firstLine := True;
  lineStart := 1;
  while lineStart <= Length(head) do
    begin
      lineEnd := Pos(#13#10, Copy(head, lineStart, MaxInt));
      if lineEnd > 0 then
        begin
          line := Copy(head, lineStart, lineEnd - 1);
          Inc(lineStart, lineEnd + 1);
        end
      else
        begin
          line := Copy(head, lineStart, MaxInt);
          lineStart := Length(head) + 1;
        end;
      if firstLine then
        begin
          firstLine := False;
          if Copy(line, 1, 5) = 'RTSP/' then
            begin
              AMsg.IsRequest := False;
              AMsg.Version := 'RTSP/1.0';
              AMsg.StatusLine := line;
              q := Pos(' ', line);
              if q > 0 then
                begin
                  rest := Trim(Copy(line, q + 1, MaxInt));
                  q := Pos(' ', rest);
                  if q > 0 then rest := Copy(rest, 1, q - 1);
                  AMsg.StatusCode := StrToIntDef(rest, 0);
                end;
            end
          else
            begin
              AMsg.IsRequest := True;
              AMsg.Version := 'RTSP/1.0';
              q := Pos(' ', line);
              if q > 0 then
                begin
                  AMsg.Method := Copy(line, 1, q - 1);
                  rest := Trim(Copy(line, q + 1, MaxInt));
                  q := Pos(' ', rest);
                  if q > 0 then
                    begin
                      AMsg.URI := Copy(rest, 1, q - 1);
                      AMsg.Version := Trim(Copy(rest, q + 1, MaxInt));
                    end
                  else
                    AMsg.URI := rest;
                end;
            end;
        end
      else if Trim(line) <> '' then
        begin
          SetLength(AMsg.HeaderLines, Length(AMsg.HeaderLines) + 1);
          AMsg.HeaderLines[High(AMsg.HeaderLines)] := line;
        end;
    end;
  if AMsg.Version = '' then
    AMsg.Version := 'RTSP/1.0';
end;

function RtspUrlHostPort(const AUrl: string; out AHost: string;
  out APort: Integer; out APath: string): Boolean;
var
  s, rest: string;
  p, q: Integer;
begin
  Result := False;
  AHost := '';
  APort := 554;
  APath := '/';
  s := Trim(AUrl);
  if LowerCase(Copy(s, 1, 7)) = 'rtsp://' then
    rest := Copy(s, 8, MaxInt)
  else if LowerCase(Copy(s, 1, 8)) = 'rtsps://' then
    rest := Copy(s, 9, MaxInt)
  else
    rest := s;
  p := Pos('/', rest);
  if p > 0 then
    begin
      APath := Copy(rest, p, MaxInt);
      rest := Copy(rest, 1, p - 1);
    end;
  q := Pos(':', rest);
  if q > 0 then
    begin
      AHost := Copy(rest, 1, q - 1);
      APort := StrToIntDef(Copy(rest, q + 1, MaxInt), 554);
    end
  else
    AHost := rest;
  if (AHost = '') or (APort <= 0) then
    Exit;
  Result := True;
end;

function SendInterleaved(ASock: TNetSocket; AChannel: Byte;
  const AData: TBytes): Boolean;
var
  frame: TBytes;
  n: Integer;
begin
  n := Length(AData);
  if n > $FFFF then
    n := $FFFF;
  SetLength(frame, 4 + n);
  frame[0] := Ord('$');
  frame[1] := AChannel;
  frame[2] := Byte((n shr 8) and $FF);
  frame[3] := Byte(n and $FF);
  if n > 0 then
    CopyPtr(@AData[0], @frame[4], n);
  Result := ASock.SendAll(frame[0], Length(frame));
end;

{ -------------------------------------------------------------------------- }
{ SDP build / parse                                                          }
{ -------------------------------------------------------------------------- }

function RtspBuildSDP(const AInfo: TStreamMediaInfo;
  const AOriginHost: string): string;
const
  cCRLF = #13#10;
var
  nals: TAnnexBNalArray;
  lenSize, i, ord, pt: Integer;
  sps, pps, vps, h265sps, h265pps, flacInfo: TBytes;
  fmtp, line, host: string;
begin
  host := AOriginHost;
  if host = '' then host := '127.0.0.1';
  Result := 'v=0' + cCRLF;
  Result := Result + 'o=- 0 0 IN IP4 ' + host + cCRLF;
  Result := Result + 's=Z.Container' + cCRLF;
  Result := Result + 'c=IN IP4 0.0.0.0' + cCRLF;
  Result := Result + 't=0 0' + cCRLF;
  Result := Result + 'a=control:*' + cCRLF;
  ord := 0;
  if AInfo.HasVideo then
    begin
      pt := 96;
      Result := Result + 'm=video 0 RTP/AVP ' + IntToStr(pt) + cCRLF;
      if AInfo.VideoCodec = ckH265 then
        begin
          Result := Result + 'a=rtpmap:' + IntToStr(pt) + ' H265/90000' + cCRLF;
          vps := nil; h265sps := nil; h265pps := nil;
          fmtp := '';
          if GetCodecPrivateParamNals(ckH265, AInfo.VideoPrivate, nals, lenSize) then
            for i := 0 to High(nals) do
              begin
                if Length(nals[i].Data) = 0 then Continue;
                case (nals[i].Data[0] shr 1) and $3F of
                  32: if Length(vps) = 0 then vps := nals[i].Data;
                  33: if Length(h265sps) = 0 then h265sps := nals[i].Data;
                  34: if Length(h265pps) = 0 then h265pps := nals[i].Data;
                end;
              end;
          if Length(vps) > 0 then fmtp := 'sprop-vps=' + StreamBase64Encode(vps);
          if Length(h265sps) > 0 then
            begin
              if fmtp <> '' then fmtp := fmtp + ';';
              fmtp := fmtp + 'sprop-sps=' + StreamBase64Encode(h265sps);
            end;
          if Length(h265pps) > 0 then
            begin
              if fmtp <> '' then fmtp := fmtp + ';';
              fmtp := fmtp + 'sprop-pps=' + StreamBase64Encode(h265pps);
            end;
          if fmtp <> '' then
            Result := Result + 'a=fmtp:' + IntToStr(pt) + ' ' + fmtp + cCRLF;
        end
      else
        begin
          Result := Result + 'a=rtpmap:' + IntToStr(pt) + ' H264/90000' + cCRLF;
          sps := nil; pps := nil;
          if GetCodecPrivateParamNals(ckH264, AInfo.VideoPrivate, nals, lenSize) then
            for i := 0 to High(nals) do
              begin
                if Length(nals[i].Data) = 0 then Continue;
                case nals[i].Data[0] and $1F of
                  7: if Length(sps) = 0 then sps := nals[i].Data;
                  8: if Length(pps) = 0 then pps := nals[i].Data;
                end;
              end;
          fmtp := 'packetization-mode=1';
          if Length(sps) >= 4 then
            fmtp := fmtp + ';profile-level-id=' + IntToHex(sps[1], 2) +
              IntToHex(sps[2], 2) + IntToHex(sps[3], 2);
          if (Length(sps) > 0) and (Length(pps) > 0) then
            fmtp := fmtp + ';sprop-parameter-sets=' + StreamBase64Encode(sps) +
              ',' + StreamBase64Encode(pps);
          Result := Result + 'a=fmtp:' + IntToStr(pt) + ' ' + fmtp + cCRLF;
        end;
      Result := Result + 'a=control:trackID=' + IntToStr(ord) + cCRLF;
      Inc(ord);
    end;
  if AInfo.HasAudio then
    begin
      pt := 97;
      Result := Result + 'm=audio 0 RTP/AVP ' + IntToStr(pt) + cCRLF;
      case AInfo.AudioCodec of
        ckAAC:
          begin
            Result := Result + Format('a=rtpmap:%d MPEG4-GENERIC/%d/%d',
              [pt, AInfo.SampleRate, AInfo.Channels]) + cCRLF;
            fmtp := 'streamtype=5;profile-level-id=1;mode=AAC-hbr;' +
              'sizelength=13;indexlength=3;indexdeltalength=3';
            if Length(AInfo.AudioPrivate) > 0 then
              fmtp := fmtp + ';config=' + StreamHexEncode(AInfo.AudioPrivate);
            Result := Result + 'a=fmtp:' + IntToStr(pt) + ' ' + fmtp + cCRLF;
          end;
        ckMP3:
          begin
            Result := Result + 'a=rtpmap:' + IntToStr(pt) + ' MPA/90000' + cCRLF;
            Result := Result + Format('a=fmtp:%d samplerate=%d;channels=%d',
              [pt, AInfo.SampleRate, AInfo.Channels]) + cCRLF;
          end;
        ckOpus:
          begin
            Result := Result + Format('a=rtpmap:%d opus/48000/%d',
              [pt, AInfo.Channels]) + cCRLF;
            fmtp := 'minptime=10;useinbandfec=1';
            if AInfo.Channels = 2 then
              fmtp := fmtp + ';stereo=1';
            Result := Result + 'a=fmtp:' + IntToStr(pt) + ' ' + fmtp + cCRLF;
          end;
        ckFLAC:
          begin
            Result := Result + Format('a=rtpmap:%d FLAC/%d/%d',
              [pt, AInfo.SampleRate, AInfo.Channels]) + cCRLF;
            flacInfo := StreamStreamInfoFromFLACPrivate(AInfo.AudioPrivate);
            line := '';
            if Length(flacInfo) = 34 then
              line := 'config=' + StreamHexEncode(flacInfo);
            if line <> '' then
              Result := Result + 'a=fmtp:' + IntToStr(pt) + ' ' + line + cCRLF;
          end;
      else
        Result := Result + Format('a=rtpmap:%d unknown/%d/%d',
          [pt, AInfo.SampleRate, AInfo.Channels]) + cCRLF;
      end;
      Result := Result + 'a=control:trackID=' + IntToStr(ord) + cCRLF;
      Inc(ord);
    end;
end;

function RtspParseSDP(const ASdp: string; out ASdpInfo: TRtspSdp): Boolean;
var
  lines: TCore_StringList;
  i, p, pt, clockRate, idx, slash, slash2, vidx, aidx, k, w, h: Integer;
  line, value, enc, params, s, ctrl: string;
  trKind: TTrackKind;
  tr, cur: TRtspSdpTrack;
  b1, vps, sps, pps: TBytes;
  spsList, ppsList: TBytesArray;
  info: TStreamMediaInfo;
  hasCur: Boolean;
  encList: TCore_StringList;
begin
  Result := False;
  FillChar(ASdpInfo, SizeOf(ASdpInfo), 0);
  ASdpInfo.Tracks := nil;
  FillChar(info, SizeOf(info), 0);
  lines := TCore_StringList.Create;
  encList := TCore_StringList.Create;
  try
    s := ASdp;
    while s <> '' do
      begin
        p := Pos(#10, s);
        if p > 0 then
          begin
            line := Copy(s, 1, p - 1);
            s := Copy(s, p + 1, MaxInt);
          end
        else
          begin
            line := s;
            s := '';
          end;
        if (Length(line) > 0) and (line[Length(line)] = #13) then
          line := Copy(line, 1, Length(line) - 1);
        lines.Add(line);
      end;
    hasCur := False;
    FillChar(cur, SizeOf(cur), 0);
    for i := 0 to lines.Count - 1 do
      begin
        line := lines[i];
        if Copy(line, 1, 2) = 'm=' then
          begin
            value := LowerCase(Copy(line, 3, MaxInt));
            if Pos('video', value) = 1 then trKind := tkVideo
            else if Pos('audio', value) = 1 then trKind := tkAudio
            else trKind := tkVideo;
            FillChar(cur, SizeOf(cur), 0);
            cur.Kind := trKind;
            cur.PayloadType := -1;
            cur.Codec := ckUnknown;
            hasCur := True;
            SetLength(ASdpInfo.Tracks, Length(ASdpInfo.Tracks) + 1);
            ASdpInfo.Tracks[High(ASdpInfo.Tracks)] := cur;
          end
        else if (Copy(line, 1, 2) = 'a=') and hasCur then
          begin
            idx := High(ASdpInfo.Tracks);
            value := Copy(line, 3, MaxInt);
            if LowerCase(Copy(value, 1, 7)) = 'rtpmap:' then
              begin
                s := Copy(value, 8, MaxInt);
                p := Pos(' ', s);
                if p > 0 then
                  begin
                    tr := ASdpInfo.Tracks[idx];
                    pt := StrToIntDef(Trim(Copy(s, 1, p - 1)), -1);
                    enc := Trim(Copy(s, p + 1, MaxInt));
                    slash := Pos('/', enc);
                    if slash > 0 then
                      begin
                        tr.EncodingName := Copy(enc, 1, slash - 1);
                        value := Copy(enc, slash + 1, MaxInt);
                        slash2 := Pos('/', value);
                        if slash2 > 0 then
                          begin
                            tr.ClockRate := StrToIntDef(Copy(value, 1, slash2 - 1), 0);
                            tr.Channels := StrToIntDef(Copy(value, slash2 + 1, MaxInt), 0);
                          end
                        else
                          tr.ClockRate := StrToIntDef(value, 0);
                      end
                    else
                      tr.EncodingName := enc;
                    tr.PayloadType := pt;
                    if SameText(tr.EncodingName, 'H264') then tr.Codec := ckH264
                    else if SameText(tr.EncodingName, 'H265') or
                      SameText(tr.EncodingName, 'HEVC') then tr.Codec := ckH265
                    else if SameText(tr.EncodingName, 'MPEG4-GENERIC') then tr.Codec := ckAAC
                    else if SameText(tr.EncodingName, 'MPA') or
                      SameText(tr.EncodingName, 'MP3') then tr.Codec := ckMP3
                    else if SameText(tr.EncodingName, 'opus') then tr.Codec := ckOpus
                    else if SameText(tr.EncodingName, 'FLAC') then tr.Codec := ckFLAC;
                    ASdpInfo.Tracks[idx] := tr;
                  end;
              end
            else if LowerCase(Copy(value, 1, 5)) = 'fmtp:' then
              begin
                s := Copy(value, 6, MaxInt);
                p := Pos(' ', s);
                if p > 0 then
                  begin
                    pt := StrToIntDef(Trim(Copy(s, 1, p - 1)), -1);
                    params := Trim(Copy(s, p + 1, MaxInt));
                    if pt = ASdpInfo.Tracks[idx].PayloadType then
                      ASdpInfo.Tracks[idx].Fmtp := params;
                  end;
              end
            else if LowerCase(Copy(value, 1, 8)) = 'control:' then
              ASdpInfo.Tracks[idx].Control := Trim(Copy(value, 9, MaxInt));
          end;
      end;
    if Length(ASdpInfo.Tracks) = 0 then
      Exit;
    vidx := -1;
    aidx := -1;
    for i := 0 to High(ASdpInfo.Tracks) do
      begin
        tr := ASdpInfo.Tracks[i];
        if tr.PayloadType < 0 then Continue;
        if (tr.Kind = tkVideo) and (tr.Codec in [ckH264, ckH265]) and (vidx < 0) then
          vidx := i
        else if (tr.Kind = tkAudio) and
          (tr.Codec in [ckMP3, ckAAC, ckFLAC, ckOpus]) and (aidx < 0) then
          aidx := i;
      end;
    if vidx >= 0 then
      begin
        tr := ASdpInfo.Tracks[vidx];
        info.HasVideo := True;
        info.VideoCodec := tr.Codec;
        info.FPSNum := 90000;
        info.FPSDen := 3000;
        if tr.Codec = ckH264 then
          begin
            spsList := nil; ppsList := nil;
            params := FmtpGet(tr.Fmtp, 'sprop-parameter-sets');
            if params <> '' then
              begin
                encList.Clear;
                s := params;
                while s <> '' do
                  begin
                    p := Pos(',', s);
                    if p > 0 then
                      begin
                        encList.Add(Trim(Copy(s, 1, p - 1)));
                        s := Trim(Copy(s, p + 1, MaxInt));
                      end
                    else
                      begin
                        encList.Add(Trim(s));
                        s := '';
                      end;
                  end;
                for k := 0 to encList.Count - 1 do
                  if StreamBase64Decode(encList[k], b1) then
                    if Length(b1) > 0 then
                      begin
                        if (b1[0] and $1F) = 7 then
                          begin
                            SetLength(spsList, Length(spsList) + 1);
                            spsList[High(spsList)] := b1;
                          end
                        else if (b1[0] and $1F) = 8 then
                          begin
                            SetLength(ppsList, Length(ppsList) + 1);
                            ppsList[High(ppsList)] := b1;
                          end
                        else if k = 0 then
                          begin
                            SetLength(spsList, Length(spsList) + 1);
                            spsList[High(spsList)] := b1;
                          end
                        else
                          begin
                            SetLength(ppsList, Length(ppsList) + 1);
                            ppsList[High(ppsList)] := b1;
                          end;
                      end;
              end;
            if (Length(spsList) > 0) and (Length(ppsList) > 0) then
              info.VideoPrivate := BuildAVCC(spsList[0], ppsList[0]);
          end
        else
          begin
            vps := nil; sps := nil; pps := nil;
            params := FmtpGet(tr.Fmtp, 'sprop-vps');
            if params <> '' then StreamBase64Decode(params, vps);
            params := FmtpGet(tr.Fmtp, 'sprop-sps');
            if params <> '' then StreamBase64Decode(params, sps);
            params := FmtpGet(tr.Fmtp, 'sprop-pps');
            if params <> '' then StreamBase64Decode(params, pps);
            if (Length(vps) > 0) and (Length(sps) > 0) and (Length(pps) > 0) then
              info.VideoPrivate := BuildHEVCC(vps, sps, pps);
          end;
        if Length(info.VideoPrivate) > 0 then
          if StreamInfoFromVideoPrivate(info.VideoCodec, info.VideoPrivate, w, h) then
            begin
              info.Width := w;
              info.Height := h;
            end;
      end;
    if aidx >= 0 then
      begin
        tr := ASdpInfo.Tracks[aidx];
        info.HasAudio := True;
        info.AudioCodec := tr.Codec;
        info.SampleRate := tr.ClockRate;
        if tr.Channels > 0 then info.Channels := tr.Channels else info.Channels := 2;
        if tr.Codec = ckAAC then
          begin
            params := FmtpGet(tr.Fmtp, 'config');
            if (params <> '') and StreamHexDecode(params, b1) then
              info.AudioPrivate := b1;
            if info.SampleRate <= 0 then info.SampleRate := 44100;
          end
        else if tr.Codec = ckMP3 then
          begin
            s := FmtpGet(tr.Fmtp, 'samplerate');
            if s <> '' then info.SampleRate := StrToIntDef(s, 44100)
            else info.SampleRate := 44100;
            s := FmtpGet(tr.Fmtp, 'channels');
            if s <> '' then info.Channels := StrToIntDef(s, 2)
            else info.Channels := 2;
          end
        else if tr.Codec = ckOpus then
          begin
            info.SampleRate := 48000;
            if tr.Channels <= 0 then info.Channels := 2;
            info.AudioPrivate := OpusBuildOpusHead(info.Channels, 48000, 0);
          end
        else if tr.Codec = ckFLAC then
          begin
            params := FmtpGet(tr.Fmtp, 'config');
            if (params <> '') and StreamHexDecode(params, b1) then
              info.AudioPrivate := StreamFLACPrivateFromStreamInfo(b1);
            if info.SampleRate <= 0 then info.SampleRate := 44100;
          end;
      end;
    ASdpInfo.Info := info;
    Result := (vidx >= 0) or (aidx >= 0);
  finally
    encList.Free;
    lines.Free;
  end;
  ctrl := '';
  if ctrl <> '' then ;
end;

{ -------------------------------------------------------------------------- }
{ Connection reader                                                          }
{ -------------------------------------------------------------------------- }

constructor TRtspConnReader.Create(ASock: TNetSocket);
begin
  inherited Create;
  FSock := ASock;
  FBuf := nil;
  FLen := 0;
end;

procedure TRtspConnReader.Consume(ACount: Integer);
begin
  if ACount <= 0 then
    Exit;
  if ACount >= FLen then
    begin
      FLen := 0;
      FBuf := nil;
      Exit;
    end;
  CopyPtr(@FBuf[ACount], @FBuf[0], FLen - ACount);
  Dec(FLen, ACount);
  if FLen = 0 then
    FBuf := nil;
end;

procedure TRtspConnReader.Append(const AData: TBytes; ACount: Integer);
var
  i: Integer;
begin
  if ACount <= 0 then
    Exit;
  if FLen + ACount > Length(FBuf) then
    SetLength(FBuf, Max((FLen + ACount) * 2, 4096));
  for i := 0 to ACount - 1 do
    FBuf[FLen + i] := AData[i];
  Inc(FLen, ACount);
end;

function FindCrlfCrlf(const Buf: TBytes; Len: Integer): Integer;
var
  i: Integer;
begin
  Result := -1;
  for i := 0 to Len - 4 do
    if (Buf[i] = $0D) and (Buf[i + 1] = $0A) and (Buf[i + 2] = $0D) and
      (Buf[i + 3] = $0A) then
      begin
        Result := i;
        Exit;
      end;
end;

function TRtspConnReader.ReadEvent(ATimeoutMs: Integer;
  out AIsInterleaved: Boolean; out AChannel: Byte; out APayload: TBytes;
  out AMsg: TRtspMessage): Integer;
var
  deadline: TTimeTick;
  p, idx, headLen, contentLen, total, len, n, rem, lineStart, lineEnd, i: Integer;
  text, head, l, name: string;
  tmp: TBytes;
begin
  AIsInterleaved := False;
  AChannel := 0;
  APayload := nil;
  FillChar(AMsg, SizeOf(AMsg), 0);
  AMsg.HeaderLines := nil;
  AMsg.Body := '';
  Result := 0;
  deadline := GetTimeTick + ATimeoutMs;
  SetLength(tmp, 8192);
  repeat
    if FLen > 0 then
      begin
        if FBuf[0] = Ord('$') then
          begin
            if FLen >= 4 then
              begin
                len := (FBuf[2] shl 8) or FBuf[3];
                if FLen >= 4 + len then
                  begin
                    AIsInterleaved := True;
                    AChannel := FBuf[1];
                    SetLength(APayload, len);
                    if len > 0 then
                      CopyPtr(@FBuf[4], @APayload[0], len);
                    Consume(4 + len);
                    Exit(1);
                  end;
              end;
          end
        else
          begin
            idx := FindCrlfCrlf(FBuf, FLen);
            if idx >= 0 then
              begin
                headLen := idx + 4;
                SetLength(head, idx);
                for i := 0 to idx - 1 do
                  head[i + 1] := Chr(FBuf[i]);
                contentLen := 0;
                lineStart := 1;
                while lineStart <= Length(head) do
                  begin
                    lineEnd := Pos(#13#10, Copy(head, lineStart, MaxInt));
                    if lineEnd > 0 then
                      begin
                        l := Copy(head, lineStart, lineEnd - 1);
                        Inc(lineStart, lineEnd + 1);
                      end
                    else
                      begin
                        l := Copy(head, lineStart, MaxInt);
                        lineStart := Length(head) + 1;
                      end;
                    p := Pos(':', l);
                    if p > 0 then
                      begin
                        name := Trim(Copy(l, 1, p - 1));
                        if SameText(name, 'Content-Length') then
                          contentLen := StrToIntDef(Trim(Copy(l, p + 1, MaxInt)), 0);
                      end;
                  end;
                total := headLen + contentLen;
                if FLen >= total then
                  begin
                    SetLength(text, total);
                    for i := 0 to total - 1 do
                      text[i + 1] := Chr(FBuf[i]);
                    Consume(total);
                    ParseRtspMessage(text, AMsg);
                    Exit(2);
                  end;
              end;
          end;
      end;
    rem := deadline - GetTimeTick;
    if rem <= 0 then
      Exit(0);
    if rem > 100 then rem := 100;
    n := FSock.RecvSome(tmp[0], Length(tmp), rem);
    if n > 0 then
      Append(tmp, n)
    else if n < 0 then
      Exit(-1);
  until False;
end;

{ -------------------------------------------------------------------------- }
{ RTP depacketizer                                                           }
{ -------------------------------------------------------------------------- }

constructor TRtpDepacketizer.Create(AKind: TTrackKind; ACodec: TCodecKind;
  AClockRate, APayloadType: Integer);
begin
  inherited Create;
  FKind := AKind;
  FCodec := ACodec;
  FClockRate := AClockRate;
  FPayloadType := APayloadType;
  FAuNals := nil;
  FFuBuf := nil;
  FFragBuf := nil;
  FSps := nil;
  FPps := nil;
  FVps := nil;
  FPendingData := nil;
  FPendingTickOffset := nil;
end;

destructor TRtpDepacketizer.Destroy;
begin
  inherited Destroy;
end;

procedure TRtpDepacketizer.ResetAU;
begin
  FAuNals := nil;
  FAuActive := False;
  FAuKey := False;
end;

procedure TRtpDepacketizer.AddNal(const ANal: TBytes; AIsH265: Boolean);
var
  t: Integer;
begin
  if Length(ANal) = 0 then
    Exit;
  SetLength(FAuNals, Length(FAuNals) + 1);
  FAuNals[High(FAuNals)] := BytesCopy(ANal, 0, Length(ANal));
  FAuActive := True;
  if AIsH265 then
    begin
      t := (ANal[0] shr 1) and $3F;
      if (t >= 16) and (t <= 21) then
        FAuKey := True;
      if (t = 32) and (Length(FVps) = 0) then
        begin
          FVps := BytesCopy(ANal, 0, Length(ANal));
          FConfigChanged := True;
        end
      else if (t = 33) and (Length(FSps) = 0) then
        begin
          FSps := BytesCopy(ANal, 0, Length(ANal));
          FConfigChanged := True;
        end
      else if (t = 34) and (Length(FPps) = 0) then
        begin
          FPps := BytesCopy(ANal, 0, Length(ANal));
          FConfigChanged := True;
        end;
    end
  else
    begin
      t := ANal[0] and $1F;
      if t = 5 then
        FAuKey := True;
      if (t = 7) and (Length(FSps) = 0) then
        begin
          FSps := BytesCopy(ANal, 0, Length(ANal));
          FConfigChanged := True;
        end
      else if (t = 8) and (Length(FPps) = 0) then
        begin
          FPps := BytesCopy(ANal, 0, Length(ANal));
          FConfigChanged := True;
        end;
    end;
end;

function TRtpDepacketizer.FlushVideo(out ASample: TStreamSample): Boolean;
begin
  Result := False;
  FillChar(ASample, SizeOf(ASample), 0);
  if (not FAuActive) or (Length(FAuNals) = 0) then
    begin
      ResetAU;
      Exit;
    end;
  ASample.Kind := tkVideo;
  ASample.Key := FAuKey;
  ASample.Data := StreamPackLengthPrefixed(FAuNals, 4);
  ResetAU;
  Result := Length(ASample.Data) > 0;
end;

function TRtpDepacketizer.PushH264(const APayload: TBytes; AMarker: Boolean;
  out ASample: TStreamSample): Boolean;
var
  nalType, off, sz, i: Integer;
  b: Byte;
  tmp: TBytes;
begin
  Result := False;
  FillChar(ASample, SizeOf(ASample), 0);
  if Length(APayload) = 0 then
    Exit;
  nalType := APayload[0] and $1F;
  if (nalType >= 1) and (nalType <= 23) then
    begin
      tmp := BytesCopy(APayload, 0, Length(APayload));
      AddNal(tmp, False);
    end
  else if nalType = 24 then
    begin
      off := 1;
      while off + 2 <= Length(APayload) do
        begin
          sz := (APayload[off] shl 8) or APayload[off + 1];
          Inc(off, 2);
          if (sz <= 0) or (off + sz > Length(APayload)) then
            Break;
          tmp := BytesCopy(APayload, off, sz);
          AddNal(tmp, False);
          Inc(off, sz);
        end;
    end
  else if nalType = 28 then
    begin
      if Length(APayload) < 3 then
        Exit;
      b := APayload[1];
      if (b and $80) <> 0 then
        begin
          SetLength(FFuBuf, 1 + Length(APayload) - 2);
          FFuBuf[0] := (APayload[0] and $E0) or (b and $1F);
          CopyPtr(@APayload[2], @FFuBuf[1], Length(APayload) - 2);
          FFuActive := True;
        end
      else
        begin
          if not FFuActive then
            Exit;
          i := Length(FFuBuf);
          SetLength(FFuBuf, i + Length(APayload) - 2);
          CopyPtr(@APayload[2], @FFuBuf[i], Length(APayload) - 2);
        end;
      if (b and $40) <> 0 then
        begin
          tmp := FFuBuf;
          FFuBuf := nil;
          FFuActive := False;
          AddNal(tmp, False);
        end;
    end
  else
    Exit;
  if AMarker then
    Result := FlushVideo(ASample);
end;

function TRtpDepacketizer.PushH265(const APayload: TBytes; AMarker: Boolean;
  out ASample: TStreamSample): Boolean;
var
  nalType, off, sz, i: Integer;
  b0, b1, fu: Byte;
  tmp: TBytes;
begin
  Result := False;
  FillChar(ASample, SizeOf(ASample), 0);
  if Length(APayload) < 2 then
    Exit;
  nalType := (APayload[0] shr 1) and $3F;
  if nalType <= 47 then
    begin
      tmp := BytesCopy(APayload, 0, Length(APayload));
      AddNal(tmp, True);
    end
  else if nalType = 48 then
    begin
      off := 2;
      while off + 2 <= Length(APayload) do
        begin
          sz := (APayload[off] shl 8) or APayload[off + 1];
          Inc(off, 2);
          if (sz <= 0) or (off + sz > Length(APayload)) then
            Break;
          tmp := BytesCopy(APayload, off, sz);
          AddNal(tmp, True);
          Inc(off, sz);
        end;
    end
  else if nalType = 49 then
    begin
      if Length(APayload) < 4 then
        Exit;
      fu := APayload[2];
      b0 := (APayload[0] and $81) or ((fu and $3F) shl 1);
      b1 := APayload[1];
      if (fu and $80) <> 0 then
        begin
          SetLength(FFuBuf, 2 + Length(APayload) - 3);
          FFuBuf[0] := b0;
          FFuBuf[1] := b1;
          CopyPtr(@APayload[3], @FFuBuf[2], Length(APayload) - 3);
          FFuActive := True;
        end
      else
        begin
          if not FFuActive then
            Exit;
          i := Length(FFuBuf);
          SetLength(FFuBuf, i + Length(APayload) - 3);
          CopyPtr(@APayload[3], @FFuBuf[i], Length(APayload) - 3);
        end;
      if (fu and $40) <> 0 then
        begin
          tmp := FFuBuf;
          FFuBuf := nil;
          FFuActive := False;
          AddNal(tmp, True);
        end;
    end
  else
    Exit;
  if AMarker then
    Result := FlushVideo(ASample);
end;

procedure TRtpDepacketizer.ParseAAC(const APayload: TBytes);
var
  auHeaderBits, off, nAu, i, sz, hdr: Integer;
begin
  FPendingData := nil;
  FPendingTickOffset := nil;
  if Length(APayload) < 4 then
    Exit;
  auHeaderBits := (APayload[0] shl 8) or APayload[1];
  if auHeaderBits <= 0 then
    Exit;
  off := 2 + (auHeaderBits + 7) div 8;
  nAu := auHeaderBits div 16;
  if (nAu <= 0) or (off > Length(APayload)) then
    Exit;
  for i := 0 to nAu - 1 do
    begin
      if 2 + i * 2 + 1 >= Length(APayload) then
        Break;
      hdr := (APayload[2 + i * 2] shl 8) or APayload[2 + i * 2 + 1];
      sz := (hdr shr 3) and $1FFF;
      if (sz <= 0) or (off + sz > Length(APayload)) then
        Break;
      SetLength(FPendingData, Length(FPendingData) + 1);
      FPendingData[High(FPendingData)] := BytesCopy(APayload, off, sz);
      SetLength(FPendingTickOffset, Length(FPendingTickOffset) + 1);
      FPendingTickOffset[High(FPendingTickOffset)] := i * 1024;
      Inc(off, sz);
    end;
end;

function TRtpDepacketizer.PopAAC(out ASample: TStreamSample;
  out ATickOffset: Integer): Boolean;
var
  i: Integer;
begin
  Result := False;
  FillChar(ASample, SizeOf(ASample), 0);
  ATickOffset := 0;
  if Length(FPendingData) = 0 then
    Exit;
  ASample.Data := FPendingData[0];
  ATickOffset := FPendingTickOffset[0];
  if Length(FPendingData) > 1 then
    begin
      for i := 1 to High(FPendingData) do
        begin
          FPendingData[i - 1] := FPendingData[i];
          FPendingTickOffset[i - 1] := FPendingTickOffset[i];
        end;
      SetLength(FPendingData, Length(FPendingData) - 1);
      SetLength(FPendingTickOffset, Length(FPendingTickOffset) - 1);
    end
  else
    begin
      FPendingData := nil;
      FPendingTickOffset := nil;
    end;
  Result := True;
end;

function TRtpDepacketizer.PushMP3(const APayload: TBytes; AMarker: Boolean;
  out ASample: TStreamSample): Boolean;
var
  fragOff, i: Integer;
  tmp: TBytes;
begin
  Result := False;
  FillChar(ASample, SizeOf(ASample), 0);
  if Length(APayload) <= 4 then
    Exit;
  fragOff := (APayload[2] shl 8) or APayload[3];
  if fragOff = 0 then
    FFragBuf := BytesCopy(APayload, 4, Length(APayload) - 4)
  else
    begin
      if Length(FFragBuf) <> fragOff then
        Exit;
      i := Length(FFragBuf);
      SetLength(FFragBuf, i + Length(APayload) - 4);
      CopyPtr(@APayload[4], @FFragBuf[i], Length(APayload) - 4);
    end;
  if AMarker then
    begin
      tmp := FFragBuf;
      FFragBuf := nil;
      if Length(tmp) > 0 then
        begin
          ASample.Data := tmp;
          Result := True;
        end;
    end;
end;

function TRtpDepacketizer.PushOpus(const APayload: TBytes;
  out ASample: TStreamSample): Boolean;
begin
  FillChar(ASample, SizeOf(ASample), 0);
  if Length(APayload) = 0 then
    Exit(False);
  ASample.Data := BytesCopy(APayload, 0, Length(APayload));
  Result := True;
end;

function TRtpDepacketizer.PushFLAC(const APayload: TBytes; AMarker: Boolean;
  out ASample: TStreamSample): Boolean;
var
  frameLen, fragOff, i: Integer;
  tmp: TBytes;
begin
  Result := False;
  FillChar(ASample, SizeOf(ASample), 0);
  if Length(APayload) <= 8 then
    Exit;
  frameLen := (APayload[0] shl 24) or (APayload[1] shl 16) or
    (APayload[2] shl 8) or APayload[3];
  fragOff := (APayload[4] shl 24) or (APayload[5] shl 16) or
    (APayload[6] shl 8) or APayload[7];
  if fragOff = 0 then
    FFragBuf := BytesCopy(APayload, 8, Length(APayload) - 8)
  else
    begin
      if Length(FFragBuf) <> fragOff then
        Exit;
      i := Length(FFragBuf);
      SetLength(FFragBuf, i + Length(APayload) - 8);
      CopyPtr(@APayload[8], @FFragBuf[i], Length(APayload) - 8);
    end;
  FFragExpected := frameLen;
  if AMarker and (Length(FFragBuf) >= FFragExpected) then
    begin
      tmp := BytesCopy(FFragBuf, 0, FFragExpected);
      FFragBuf := nil;
      ASample.Data := tmp;
      Result := True;
    end;
end;

function TRtpDepacketizer.Push(ATs: LongWord; AMarker: Boolean;
  const APayload: TBytes; out ASample: TStreamSample;
  out ATickOffset: Integer): Boolean;
begin
  Result := False;
  ATickOffset := 0;
  FillChar(ASample, SizeOf(ASample), 0);
  if FKind = tkVideo then
    begin
      if FCodec = ckH265 then
        Result := PushH265(APayload, AMarker, ASample)
      else
        Result := PushH264(APayload, AMarker, ASample);
    end
  else
    begin
      case FCodec of
        ckAAC:
          begin
            if Length(FPendingData) = 0 then
              ParseAAC(APayload);
            Result := PopAAC(ASample, ATickOffset);
          end;
        ckMP3: Result := PushMP3(APayload, AMarker, ASample);
        ckOpus: Result := PushOpus(APayload, ASample);
        ckFLAC: Result := PushFLAC(APayload, AMarker, ASample);
      end;
      if Result then
        ASample.Kind := tkAudio;
    end;
  ATs := ATs;
end;

function TRtpDepacketizer.PopPendingAudio(out ASample: TStreamSample;
  out ATickOffset: Integer): Boolean;
begin
  Result := False;
  ATickOffset := 0;
  if FCodec = ckAAC then
    begin
      Result := PopAAC(ASample, ATickOffset);
      if Result then
        ASample.Kind := tkAudio;
    end;
end;

function TRtpDepacketizer.TakeVideoPrivate(out ACodecPrivate: TBytes): Boolean;
begin
  ACodecPrivate := nil;
  if FCodec = ckH265 then
    begin
      if (Length(FVps) > 0) and (Length(FSps) > 0) and (Length(FPps) > 0) then
        ACodecPrivate := BuildHEVCC(FVps, FSps, FPps);
    end
  else if FCodec = ckH264 then
    begin
      if (Length(FSps) > 0) and (Length(FPps) > 0) then
        ACodecPrivate := BuildAVCC(FSps, FPps);
    end;
  Result := Length(ACodecPrivate) > 0;
end;

{ -------------------------------------------------------------------------- }
{ RTP packetizer helpers                                                     }
{ -------------------------------------------------------------------------- }

function MakeRtpHeader(AMarker: Boolean; APayloadType: Byte; ASeq: Word;
  ATimestamp, ASSRC: LongWord): TBytes;
begin
  SetLength(Result, 12);
  Result[0] := $80;
  if AMarker then
    Result[1] := $80 or (APayloadType and $7F)
  else
    Result[1] := APayloadType and $7F;
  Result[2] := Byte(ASeq shr 8);
  Result[3] := Byte(ASeq and $FF);
  Result[4] := Byte(ATimestamp shr 24);
  Result[5] := Byte(ATimestamp shr 16);
  Result[6] := Byte(ATimestamp shr 8);
  Result[7] := Byte(ATimestamp);
  Result[8] := Byte(ASSRC shr 24);
  Result[9] := Byte(ASSRC shr 16);
  Result[10] := Byte(ASSRC shr 8);
  Result[11] := Byte(ASSRC);
end;

function BuildRtpPacketsFromPayloads(const APayloads: TBytesArray;
  APayloadType: Byte; var ASeq: Word; ATimestamp, ASSRC: LongWord): TBytesArray;
var
  i, j, hdrLen, sz: Integer;
  pkt: TBytes;
  marker: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(APayloads));
  for i := 0 to High(APayloads) do
    begin
      marker := i = High(APayloads);
      pkt := MakeRtpHeader(marker, APayloadType, ASeq, ATimestamp, ASSRC);
      hdrLen := Length(pkt);
      sz := Length(APayloads[i]);
      SetLength(pkt, hdrLen + sz);
      for j := 0 to sz - 1 do
        pkt[hdrLen + j] := APayloads[i][j];
      Result[i] := pkt;
      Inc(ASeq);
    end;
end;

function PacketizeVideoPayloads(ACodec: TCodecKind; const ASample: TBytes;
  ANalLengthSize: Integer): TBytesArray;
const
  cMaxPayload = 1400;
var
  nals: TBytesArray;
  i, off, chunk, remain, sz: Integer;
  nal, payload: TBytes;
  startBit, endBit: Boolean;
begin
  Result := nil;
  if not StreamSplitLengthPrefixed(ASample, ANalLengthSize, nals) then
    Exit;
  for i := 0 to High(nals) do
    begin
      nal := nals[i];
      sz := Length(nal);
      if sz <= 0 then
        Continue;
      if ACodec = ckH265 then
        begin
          if sz <= cMaxPayload then
            begin
              SetLength(Result, Length(Result) + 1);
              Result[High(Result)] := BytesCopy(nal, 0, sz);
            end
          else
            begin
              off := 2;
              while off < sz do
                begin
                  remain := sz - off;
                  if remain > cMaxPayload - 3 then chunk := cMaxPayload - 3
                  else chunk := remain;
                  startBit := off = 2;
                  endBit := off + chunk >= sz;
                  SetLength(payload, 3 + chunk);
                  payload[0] := (nal[0] and $81) or (49 shl 1);
                  payload[1] := nal[1];
                  payload[2] := Byte((Ord(startBit) shl 7) or
                    (Ord(endBit) shl 6) or ((nal[0] shr 1) and $3F));
                  CopyPtr(@nal[off], @payload[3], chunk);
                  SetLength(Result, Length(Result) + 1);
                  Result[High(Result)] := payload;
                  Inc(off, chunk);
                end;
            end;
        end
      else
        begin
          if sz <= cMaxPayload then
            begin
              SetLength(Result, Length(Result) + 1);
              Result[High(Result)] := BytesCopy(nal, 0, sz);
            end
          else
            begin
              off := 1;
              while off < sz do
                begin
                  remain := sz - off;
                  if remain > cMaxPayload - 2 then chunk := cMaxPayload - 2
                  else chunk := remain;
                  startBit := off = 1;
                  endBit := off + chunk >= sz;
                  SetLength(payload, 2 + chunk);
                  payload[0] := (nal[0] and $E0) or 28;
                  payload[1] := Byte((Ord(startBit) shl 7) or
                    (Ord(endBit) shl 6) or (nal[0] and $1F));
                  CopyPtr(@nal[off], @payload[2], chunk);
                  SetLength(Result, Length(Result) + 1);
                  Result[High(Result)] := payload;
                  Inc(off, chunk);
                end;
            end;
        end;
    end;
end;

function PacketizeAudioPayloads(ACodec: TCodecKind;
  const AData: TBytes): TBytesArray;
const
  cMaxPayload = 1400;
var
  payload: TBytes;
  pos, remain, chunk, sz: Integer;
begin
  Result := nil;
  if Length(AData) = 0 then
    Exit;
  case ACodec of
    ckAAC:
      begin
        SetLength(payload, 4 + Length(AData));
        payload[0] := 0;
        payload[1] := 16;
        sz := Length(AData);
        payload[2] := Byte(((sz and $1FFF) shr 5) and $FF);
        payload[3] := Byte((sz and $1FFF) shl 3);
        CopyPtr(@AData[0], @payload[4], Length(AData));
        SetLength(Result, 1);
        Result[0] := payload;
      end;
    ckMP3:
      begin
        pos := 0;
        while pos < Length(AData) do
          begin
            remain := Length(AData) - pos;
            if remain > cMaxPayload - 4 then chunk := cMaxPayload - 4
            else chunk := remain;
            SetLength(payload, 4 + chunk);
            payload[0] := 0;
            payload[1] := 0;
            payload[2] := Byte((pos shr 8) and $FF);
            payload[3] := Byte(pos and $FF);
            CopyPtr(@AData[pos], @payload[4], chunk);
            SetLength(Result, Length(Result) + 1);
            Result[High(Result)] := payload;
            Inc(pos, chunk);
          end;
      end;
    ckOpus:
      begin
        SetLength(Result, 1);
        Result[0] := BytesCopy(AData, 0, Length(AData));
      end;
    ckFLAC:
      begin
        pos := 0;
        while pos < Length(AData) do
          begin
            remain := Length(AData) - pos;
            if remain > cMaxPayload - 8 then chunk := cMaxPayload - 8
            else chunk := remain;
            SetLength(payload, 8 + chunk);
            sz := Length(AData);
            payload[0] := Byte((sz shr 24) and $FF);
            payload[1] := Byte((sz shr 16) and $FF);
            payload[2] := Byte((sz shr 8) and $FF);
            payload[3] := Byte(sz and $FF);
            payload[4] := Byte((pos shr 24) and $FF);
            payload[5] := Byte((pos shr 16) and $FF);
            payload[6] := Byte((pos shr 8) and $FF);
            payload[7] := Byte(pos and $FF);
            CopyPtr(@AData[pos], @payload[8], chunk);
            SetLength(Result, Length(Result) + 1);
            Result[High(Result)] := payload;
            Inc(pos, chunk);
          end;
      end;
  else
    begin
      SetLength(Result, 1);
      Result[0] := BytesCopy(AData, 0, Length(AData));
    end;
  end;
end;

{ -------------------------------------------------------------------------- }
{ Stream helpers                                                             }
{ -------------------------------------------------------------------------- }

function OpusPacketDurationUs(const AData: TBytes): Int64;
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
      else
        frameUs := 20000;
      end;
    end;
  frames := (AData[0] and 3) + 1;
  Result := Int64(frameUs) * frames;
end;

function MP3FrameSamples(const AData: TBytes): Integer;
begin
  Result := 1152;
  if Length(AData) >= 2 then
    if ((AData[1] shr 3) and 3) <> 3 then
      Result := 576;
end;

{ -------------------------------------------------------------------------- }
{ RTSP client                                                                }
{ -------------------------------------------------------------------------- }

constructor TRTSPClient.Create;
begin
  inherited Create;
  FCSeq := 0;
  FSession := '';
  FStats := '';
end;

destructor TRTSPClient.Destroy;
begin
  Disconnect;
  inherited Destroy;
end;

procedure TRTSPClient.Disconnect;
begin
  if FReader <> nil then
    begin
      FReader.Free;
      FReader := nil;
    end;
  if FSock <> nil then
    begin
      FSock.Free;
      FSock := nil;
    end;
end;

procedure TRTSPClient.Log(const AText: string);
begin
  if Assigned(FOnLog) then
    FOnLog(AText);
end;

function TRTSPClient.Request(const AMethod, AUri, AExtraHeaders,
  AContentType, ABody: string; ATimeoutMs: Integer;
  out AResp: TRtspMessage; out AError: string): Boolean;
var
  text, extra: string;
  isInter: Boolean;
  ch: Byte;
  payload: TBytes;
  ev: Integer;
  deadline: TTimeTick;
  waitMs: Integer;
begin
  Result := False;
  AError := '';
  FillChar(AResp, SizeOf(AResp), 0);
  AResp.HeaderLines := nil;
  AResp.Body := '';
  if FReader = nil then
    begin
      AError := 'RTSP client is not connected';
      Exit;
    end;
  Inc(FCSeq);
  text := AMethod + ' ' + AUri + ' RTSP/1.0' + #13#10;
  text := text + 'CSeq: ' + IntToStr(FCSeq) + #13#10;
  text := text + 'User-Agent: Z.Container.RTSP/1.0' + #13#10;
  if FSession <> '' then
    text := text + 'Session: ' + FSession + #13#10;
  extra := Trim(AExtraHeaders);
  if extra <> '' then
    text := text + extra + #13#10;
  if (ABody <> '') or (AContentType <> '') then
    begin
      if AContentType <> '' then
        text := text + 'Content-Type: ' + AContentType + #13#10;
      text := text + 'Content-Length: ' + IntToStr(Length(ABody)) + #13#10;
    end;
  text := text + #13#10 + ABody;
  if not FSock.SendAll(text[1], Length(text)) then
    begin
      AError := 'send ' + AMethod + ' failed';
      Exit;
    end;
  deadline := GetTimeTick + ATimeoutMs;
  repeat
    waitMs := Integer(deadline - GetTimeTick);
    if waitMs <= 0 then
      begin
        AError := 'timeout waiting for ' + AMethod + ' response';
        Exit;
      end;
    ev := FReader.ReadEvent(waitMs, isInter, ch, payload, AResp);
    if ev = -1 then
      begin
        AError := 'connection closed while waiting for ' + AMethod + ' response';
        Exit;
      end;
    if ev = 0 then
      begin
        AError := 'timeout waiting for ' + AMethod + ' response';
        Exit;
      end;
    if ev = 2 then
      begin
        if AResp.IsRequest then
          Continue;
        if AResp.StatusCode <= 0 then
          begin
            AError := 'invalid RTSP response status to ' + AMethod;
            Exit;
          end;
        Result := True;
        Exit;
      end;
  until False;
end;

function ParseSessionId(const AHeader: string): string;
var
  p: Integer;
begin
  p := Pos(';', AHeader);
  if p > 0 then
    Result := Trim(Copy(AHeader, 1, p - 1))
  else
    Result := Trim(AHeader);
end;

function TRTSPClient.Push(const AUrl: string; const AInfo: TStreamMediaInfo;
  ASource: TContainerFileSource; ARealtime: Boolean;
  AStopFlag: PBoolean; ATimeoutMs: Integer; out AError: string): Boolean;
var
  host, baseUrl, path, uri, sdpBody, transport: string;
  port, trackOrd, i, pt, clockRate, nalLen, dueTick, nowTick, logTick: Integer;
  resp, teardownResp: TRtspMessage;
  info: TStreamMediaInfo;
  vChRtp, vChRtcp, aChRtp, aChRtcp, rtpCh, rtcpCh: Integer;
  hasInter: Boolean;
  sample: TStreamSample;
  seqVideo, seqAudio: Word;
  ssrcVideo, ssrcAudio, tsVideo, tsAudio: LongWord;
  payloads, pkts: TBytesArray;
  sampleData: TBytes;
  startTick: Integer;
  sentVideo, sentAudio: Integer;
  tempErr: string;
begin
  Result := False;
  AError := '';
  FStats := '';
  Disconnect;
  FSession := '';
  FCSeq := 0;
  info := AInfo;
  if not RtspUrlHostPort(AUrl, host, port, path) then
    begin
      AError := 'invalid RTSP URL: ' + AUrl;
      Exit;
    end;
  baseUrl := 'rtsp://' + host + ':' + IntToStr(port) + path;
  FSock := NetConnect(host, port, ATimeoutMs);
  if FSock = nil then
    begin
      AError := 'connect to ' + host + ':' + IntToStr(port) + ' failed';
      Exit;
    end;
  FReader := TRtspConnReader.Create(FSock);
  sdpBody := RtspBuildSDP(info, host);
  Log('RTSP push: ANNOUNCE ' + baseUrl);
  if not Request('ANNOUNCE', baseUrl, '', 'application/sdp', sdpBody,
    ATimeoutMs, resp, AError) then
    Exit;
  if resp.StatusCode <> 200 then
    begin
      AError := 'ANNOUNCE rejected: ' + resp.StatusLine;
      Exit;
    end;
  trackOrd := 0;
  vChRtp := 0; vChRtcp := 1;
  aChRtp := 2; aChRtcp := 3;
  if info.HasVideo then
    begin
      uri := baseUrl + '/trackID=' + IntToStr(trackOrd);
      transport := Format('Transport: RTP/AVP/TCP;unicast;interleaved=%d-%d;mode=record',
        [vChRtp, vChRtcp]);
      if not Request('SETUP', uri, transport, '', '', ATimeoutMs, resp, AError) then
        Exit;
      if resp.StatusCode <> 200 then
        begin
          AError := 'SETUP(video) rejected: ' + resp.StatusLine;
          Exit;
        end;
      FSession := ParseSessionId(MsgHeader(resp, 'Session'));
      if ParseInterleavedChannels(MsgHeader(resp, 'Transport'), hasInter, rtpCh, rtcpCh) then
        begin
          vChRtp := rtpCh;
          vChRtcp := rtcpCh;
        end;
      Inc(trackOrd);
    end;
  if info.HasAudio then
    begin
      uri := baseUrl + '/trackID=' + IntToStr(trackOrd);
      transport := Format('Transport: RTP/AVP/TCP;unicast;interleaved=%d-%d;mode=record',
        [aChRtp, aChRtcp]);
      if not Request('SETUP', uri, transport, '', '', ATimeoutMs, resp, AError) then
        Exit;
      if resp.StatusCode <> 200 then
        begin
          AError := 'SETUP(audio) rejected: ' + resp.StatusLine;
          Exit;
        end;
      if FSession = '' then
        FSession := ParseSessionId(MsgHeader(resp, 'Session'));
      if ParseInterleavedChannels(MsgHeader(resp, 'Transport'), hasInter, rtpCh, rtcpCh) then
        begin
          aChRtp := rtpCh;
          aChRtcp := rtcpCh;
        end;
      Inc(trackOrd);
    end;
  if not Request('RECORD', baseUrl, 'Range: npt=0.000-', '', '',
    ATimeoutMs, resp, AError) then
    Exit;
  if resp.StatusCode <> 200 then
    begin
      AError := 'RECORD rejected: ' + resp.StatusLine;
      Exit;
    end;
  Log('RTSP push: RECORD started, session=' + FSession);
  seqVideo := 0;
  seqAudio := 0;
  ssrcVideo := LongWord(GetTimeTick) xor $12345678;
  ssrcAudio := LongWord(GetTimeTick) xor $87654321;
  tsVideo := 0;
  tsAudio := 0;
  sentVideo := 0;
  sentAudio := 0;
  startTick := GetTimeTick;
  logTick := startTick;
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
      if sample.Kind = tkVideo then
        begin
          if not info.HasVideo then Continue;
          pt := 96;
          tsVideo := LongWord(Round(sample.PTS * 90000.0 / 1000000.0));
          nalLen := StreamNALLengthSizeOf(info.VideoCodec, info.VideoPrivate);
          payloads := PacketizeVideoPayloads(info.VideoCodec, sample.Data, nalLen);
          pkts := BuildRtpPacketsFromPayloads(payloads, Byte(pt), seqVideo,
            tsVideo, ssrcVideo);
          for i := 0 to High(pkts) do
            if not SendInterleaved(FSock, Byte(vChRtp), pkts[i]) then
              begin
                AError := 'send video RTP failed';
                Result := False;
                Break;
              end;
          if not Result then Break;
          Inc(sentVideo);
        end
      else
        begin
          if not info.HasAudio then Continue;
          pt := 97;
          if info.AudioCodec = ckMP3 then clockRate := 90000
          else if info.AudioCodec = ckOpus then clockRate := 48000
          else clockRate := info.SampleRate;
          if clockRate <= 0 then clockRate := 90000;
          tsAudio := LongWord(Round(sample.PTS * clockRate / 1000000.0));
          payloads := PacketizeAudioPayloads(info.AudioCodec, sample.Data);
          pkts := BuildRtpPacketsFromPayloads(payloads, Byte(pt), seqAudio,
            tsAudio, ssrcAudio);
          for i := 0 to High(pkts) do
            if not SendInterleaved(FSock, Byte(aChRtp), pkts[i]) then
              begin
                AError := 'send audio RTP failed';
                Result := False;
                Break;
              end;
          if not Result then Break;
          Inc(sentAudio);
        end;
      if GetTimeTick - logTick > 1000 then
        begin
          logTick := GetTimeTick;
          Log(Format('RTSP push: video=%d audio=%d', [sentVideo, sentAudio]));
        end;
    end;
  FStats := Format('video=%d audio=%d', [sentVideo, sentAudio]);
  Log('RTSP push: done ' + FStats);
  FSession := FSession;
  Request('TEARDOWN', baseUrl, '', '', '', 1000, teardownResp, tempErr);
  Disconnect;
  sampleData := nil;
  if sampleData <> nil then ;
end;

{ Per-track state used by Pull. }
type
  TRtspPullTrack = class
  public
    Sdp: TRtspSdpTrack;
    RtpChannel: Integer;
    Depack: TRtpDepacketizer;
    BaseTs: LongWord;
    HaveBase: Boolean;
    PendingValid: Boolean;
    Pending: TStreamSample;
    PendingRawTs: LongWord;
    HaveLastRawTs: Boolean;
    LastRawTs: LongWord;
    LastDurationUs: Int64;
    constructor Create;
    destructor Destroy; override;
  end;

constructor TRtspPullTrack.Create;
begin
  inherited Create;
  FillChar(Sdp, SizeOf(Sdp), 0);
  RtpChannel := -1;
  Depack := nil;
  BaseTs := 0;
  HaveBase := False;
  PendingValid := False;
  FillChar(Pending, SizeOf(Pending), 0);
  PendingRawTs := 0;
  HaveLastRawTs := False;
  LastRawTs := 0;
  LastDurationUs := 0;
end;

destructor TRtspPullTrack.Destroy;
begin
  Depack.Free;
  inherited Destroy;
end;

function TRTSPClient.Pull(const AUrl: string; ATimeoutMs: Integer;
  AStopFlag: PBoolean; out AInfo: TStreamMediaInfo;
  out AError: string): Boolean;
var
  host, baseUrl, path, uri, transport, ctrl, val, entry, urlField, rtptimeField: string;
  port, i, k, p, nTracks, lastCh, rtpCh, rtcpCh: Integer;
  resp, tdResp: TRtspMessage;
  sdp: TRtspSdp;
  tracks: array of TRtspPullTrack;
  inter: Boolean;
  ch: Byte;
  payload: TBytes;
  ev: Integer;
  lastPacketTick: TTimeTick;
  totalSamples, sentVideo, sentAudio: Integer;
  info: TStreamMediaInfo;
  infoFinalized: Boolean;
  rtptimes: array of LongWord;
  haveRtptime: array of Boolean;
  haveInfoCb: Boolean;
  deferred: array of TStreamSample;
  nDeferred: Integer;
  mp3AudioSeen: Boolean;
  sampleDataTmp: TBytes;

  procedure FinalizeInfo;
  var
    t, sr, cn, br, fb, w, h: Integer;
    vpriv: TBytes;
  begin
    if infoFinalized then
      Exit;
    infoFinalized := True;
    info.FPSNum := 90000;
    info.FPSDen := 3000;
    if info.HasAudio and (info.AudioCodec = ckMP3) then
      begin
        for t := 0 to nTracks - 1 do
          if (tracks[t].Sdp.Kind = tkAudio) and (Length(tracks[t].Pending.Data) > 0) then
            begin
              if ParseMP3Header(tracks[t].Pending.Data, sr, cn, br, fb) then
                begin
                  if sr > 0 then info.SampleRate := sr;
                  if cn > 0 then info.Channels := cn;
                  if br > 0 then info.BitrateKbps := br;
                end;
              Break;
            end;
      end;
    if info.HasVideo and (Length(info.VideoPrivate) = 0) then
      begin
        for t := 0 to nTracks - 1 do
          if (tracks[t].Sdp.Kind = tkVideo) and (tracks[t].Depack <> nil) then
            if tracks[t].Depack.TakeVideoPrivate(vpriv) then
              begin
                info.VideoPrivate := vpriv;
                if StreamInfoFromVideoPrivate(info.VideoCodec, info.VideoPrivate, w, h) then
                  begin
                    info.Width := w;
                    info.Height := h;
                  end;
              end;
      end;
    if Assigned(FOnInfo) and (not haveInfoCb) then
      begin
        haveInfoCb := True;
        FOnInfo(info);
      end;
  end;

  procedure EmitSample(const S: TStreamSample);
  begin
    if (not infoFinalized) and info.HasAudio and (info.AudioCodec = ckMP3) and
      (not mp3AudioSeen) and (S.Kind = tkVideo) then
      begin
        { Hold video until the first MP3 frame reveals the real sample rate,
          so the sink is opened with the correct audio parameters. }
        SetLength(deferred, nDeferred + 1);
        deferred[nDeferred] := S;
        Inc(nDeferred);
        Exit;
      end;
    FinalizeInfo;
    if Assigned(FOnSample) then
      FOnSample(S);
    Inc(totalSamples);
    if S.Kind = tkVideo then Inc(sentVideo) else Inc(sentAudio);
  end;

  function EmitAudioSample(const S: TStreamSample): TStreamSample;
  var
    dur: Int64;
  begin
    if info.AudioCodec = ckAAC then
      dur := 1024 * 1000000 div Max(1, info.SampleRate)
    else if info.AudioCodec = ckMP3 then
      dur := Int64(MP3FrameSamples(S.Data)) * 1000000 div Max(1, info.SampleRate)
    else if info.AudioCodec = ckOpus then
      dur := OpusPacketDurationUs(S.Data)
    else
      dur := StreamDefaultAudioDurationUs(info);
    if dur <= 0 then dur := 20000;
    Result := S;
    Result.Duration := dur;
  end;

  procedure FlushPendingVideo(T: TRtspPullTrack);
  var
    s: TStreamSample;
    dur: Int64;
  begin
    if not T.PendingValid then
      Exit;
    s := T.Pending;
    T.PendingValid := False;
    if T.LastDurationUs > 0 then dur := T.LastDurationUs else dur := 33333;
    s.Duration := dur;
    EmitSample(s);
  end;

var
  tr: TRtspPullTrack;
  smp, emit: TStreamSample;
  tickOffset: Integer;
  rawTs, relTicks, lastRaw: LongWord;
  ptsUs, durUs: Int64;
  clock: Integer;
  idx, nEnt, pos1, pos2: Integer;
  marker: Boolean;
  hasRtptimeEntry: Boolean;
begin
  Result := False;
  AError := '';
  FStats := '';
  FillChar(AInfo, SizeOf(AInfo), 0);
  Disconnect;
  FSession := '';
  FCSeq := 0;
  nTracks := 0;
  totalSamples := 0;
  sentVideo := 0;
  sentAudio := 0;
  infoFinalized := False;
  haveInfoCb := False;
  nDeferred := 0;
  mp3AudioSeen := False;
  if not RtspUrlHostPort(AUrl, host, port, path) then
    begin
      AError := 'invalid RTSP URL: ' + AUrl;
      Exit;
    end;
  baseUrl := 'rtsp://' + host + ':' + IntToStr(port) + path;
  FSock := NetConnect(host, port, ATimeoutMs);
  if FSock = nil then
    begin
      AError := 'connect to ' + host + ':' + IntToStr(port) + ' failed';
      Exit;
    end;
  FReader := TRtspConnReader.Create(FSock);
  Log('RTSP pull: DESCRIBE ' + baseUrl);
  if not Request('DESCRIBE', baseUrl, 'Accept: application/sdp', '', '',
    ATimeoutMs, resp, AError) then
    Exit;
  if resp.StatusCode <> 200 then
    begin
      AError := 'DESCRIBE rejected: ' + resp.StatusLine;
      Exit;
    end;
  if not RtspParseSDP(resp.Body, sdp) then
    begin
      AError := 'failed to parse SDP description';
      Exit;
    end;
  SetLength(tracks, 0);
  for i := 0 to High(sdp.Tracks) do
    begin
      if not (sdp.Tracks[i].Codec in [ckH264, ckH265, ckMP3, ckAAC, ckFLAC, ckOpus]) then
        Continue;
      if (sdp.Tracks[i].Kind = tkVideo) and
        (sdp.Tracks[i].Codec in [ckH264, ckH265]) then
        begin
          SetLength(tracks, nTracks + 1);
          tracks[nTracks] := TRtspPullTrack.Create;
          tracks[nTracks].Sdp := sdp.Tracks[i];
          Inc(nTracks);
        end
      else if (sdp.Tracks[i].Kind = tkAudio) and
        (sdp.Tracks[i].Codec in [ckMP3, ckAAC, ckFLAC, ckOpus]) then
        begin
          SetLength(tracks, nTracks + 1);
          tracks[nTracks] := TRtspPullTrack.Create;
          tracks[nTracks].Sdp := sdp.Tracks[i];
          Inc(nTracks);
        end;
    end;
  if nTracks = 0 then
    begin
      AError := 'SDP has no supported track';
      Exit;
    end;
  info := sdp.Info;
  info.FPSNum := 90000;
  info.FPSDen := 3000;
  lastCh := 0;
  for i := 0 to nTracks - 1 do
    begin
      ctrl := tracks[i].Sdp.Control;
      if ctrl = '' then
        uri := baseUrl + '/trackID=' + IntToStr(i)
      else if LowerCase(Copy(ctrl, 1, 7)) = 'rtsp://' then
        uri := ctrl
      else if Copy(ctrl, 1, 1) = '/' then
        uri := 'rtsp://' + host + ':' + IntToStr(port) + ctrl
      else
        uri := baseUrl + '/' + ctrl;
      transport := Format('Transport: RTP/AVP/TCP;unicast;interleaved=%d-%d',
        [lastCh, lastCh + 1]);
      if not Request('SETUP', uri, transport, '', '', ATimeoutMs, resp, AError) then
        Exit;
      if resp.StatusCode <> 200 then
        begin
          AError := 'SETUP rejected: ' + resp.StatusLine;
          Exit;
        end;
      if FSession = '' then
        FSession := ParseSessionId(MsgHeader(resp, 'Session'));
      rtpCh := lastCh;
      rtcpCh := lastCh + 1;
      if ParseInterleavedChannels(MsgHeader(resp, 'Transport'), inter, k, lastCh) then
        begin
          rtpCh := k;
          rtcpCh := lastCh;
        end;
      lastCh := rtcpCh + 1;
      tracks[i].RtpChannel := rtpCh;
      tracks[i].Depack := TRtpDepacketizer.Create(tracks[i].Sdp.Kind,
        tracks[i].Sdp.Codec, tracks[i].Sdp.ClockRate, tracks[i].Sdp.PayloadType);
    end;
  if not Request('PLAY', baseUrl, 'Range: npt=0.000-', '', '',
    ATimeoutMs, resp, AError) then
    Exit;
  if resp.StatusCode <> 200 then
    begin
      AError := 'PLAY rejected: ' + resp.StatusLine;
      Exit;
    end;
  SetLength(rtptimes, nTracks);
  SetLength(haveRtptime, nTracks);
  for i := 0 to nTracks - 1 do
    begin
      rtptimes[i] := 0;
      haveRtptime[i] := False;
    end;
  { RTP-Info: url=...;seq=..;rtptime=..[,url=...] }
  val := MsgHeader(resp, 'RTP-Info');
  if val <> '' then
    begin
      i := 1;
      while i <= Length(val) do
        begin
          k := i;
          while (k <= Length(val)) and (val[k] <> ',') do Inc(k);
          entry := Trim(Copy(val, i, k - i));
          i := k + 1;
          if entry = '' then Continue;
          urlField := '';
          rtptimeField := '';
          pos1 := 1;
          while pos1 <= Length(entry) do
            begin
              pos2 := pos1;
              while (pos2 <= Length(entry)) and (entry[pos2] <> ';') do Inc(pos2);
              ctrl := Trim(Copy(entry, pos1, pos2 - pos1));
              pos1 := pos2 + 1;
              if LowerCase(Copy(ctrl, 1, 4)) = 'url=' then
                urlField := Copy(ctrl, 5, MaxInt)
              else if LowerCase(Copy(ctrl, 1, 8)) = 'rtptime=' then
                rtptimeField := Copy(ctrl, 9, MaxInt);
            end;
          if rtptimeField = '' then Continue;
          idx := -1;
          for k := 0 to nTracks - 1 do
            if (tracks[k].Sdp.Control <> '') and
              (Pos(LowerCase(tracks[k].Sdp.Control), LowerCase(urlField)) > 0) then
              begin
                idx := k;
                Break;
              end;
          if idx < 0 then
            for k := 0 to nTracks - 1 do
              if not haveRtptime[k] then
                begin
                  idx := k;
                  Break;
                end;
          if idx >= 0 then
            begin
              rtptimes[idx] := LongWord(StrToInt64Def(rtptimeField, 0));
              haveRtptime[idx] := True;
            end;
        end;
    end;
  for i := 0 to nTracks - 1 do
    if haveRtptime[i] then
      begin
        tracks[i].BaseTs := rtptimes[i];
        tracks[i].HaveBase := True;
      end;
  Log('RTSP pull: PLAY started, session=' + FSession);
  lastPacketTick := GetTimeTick;
  Result := True;
  while True do
    begin
      if (AStopFlag <> nil) and (AStopFlag^) then
        Break;
      ev := FReader.ReadEvent(100, inter, ch, payload, resp);
      if ev = -1 then
        Break;
      if ev = 0 then
        begin
          if Integer(GetTimeTick - lastPacketTick) > ATimeoutMs then
            Break;
          Continue;
        end;
      if ev = 2 then
        Continue;
      lastPacketTick := GetTimeTick;
      idx := -1;
      for k := 0 to nTracks - 1 do
        if tracks[k].RtpChannel = ch then
          begin
            idx := k;
            Break;
          end;
      if idx < 0 then
        Continue;
      if Length(payload) < 12 then
        Continue;
      if (payload[0] shr 6) <> 2 then
        Continue;
      marker := (payload[1] and $80) <> 0;
      rawTs := (LongWord(payload[4]) shl 24) or (LongWord(payload[5]) shl 16) or
        (LongWord(payload[6]) shl 8) or LongWord(payload[7]);
      if not tracks[idx].HaveBase then
        begin
          tracks[idx].BaseTs := rawTs;
          tracks[idx].HaveBase := True;
        end;
      SetLength(sampleDataTmp, Length(payload) - 12);
      if Length(sampleDataTmp) > 0 then
        CopyPtr(@payload[12], @sampleDataTmp[0], Length(payload) - 12);
      if not tracks[idx].Depack.Push(rawTs, marker, sampleDataTmp, smp, tickOffset) then
        Continue;
      tr := tracks[idx];
      relTicks := LongWord(rawTs + LongWord(tickOffset) - tr.BaseTs);
      clock := tr.Sdp.ClockRate;
      if clock <= 0 then clock := 90000;
      ptsUs := Int64(relTicks) * 1000000 div clock;
      smp.PTS := ptsUs;
      if tr.Sdp.Kind = tkVideo then
        begin
          if tr.HaveLastRawTs then
            begin
              lastRaw := LongWord(rawTs - tr.LastRawTs);
              if lastRaw > 0 then
                begin
                  durUs := Int64(lastRaw) * 1000000 div clock;
                  if (durUs > 0) and (durUs < 5000000) then
                    tr.LastDurationUs := durUs;
                end;
            end;
          tr.LastRawTs := rawTs;
          tr.HaveLastRawTs := True;
          if tr.PendingValid then
            begin
              emit := tr.Pending;
              tr.PendingValid := False;
              if tr.LastDurationUs > 0 then emit.Duration := tr.LastDurationUs
              else emit.Duration := 33333;
              EmitSample(emit);
            end;
          tr.Pending := smp;
          tr.PendingRawTs := rawTs;
          tr.PendingValid := True;
        end
      else
        begin
          { One RTP packet may carry several AAC AUs; emit all of them. }
          repeat
            relTicks := LongWord(rawTs + LongWord(tickOffset) - tr.BaseTs);
            ptsUs := Int64(relTicks) * 1000000 div clock;
            smp.PTS := ptsUs;
            tr.Pending := smp;
            if info.HasAudio and (info.AudioCodec = ckMP3) then
              begin
                mp3AudioSeen := True;
                FinalizeInfo;
              end;
            emit := EmitAudioSample(smp);
            EmitSample(emit);
            if (tr.Sdp.Codec <> ckAAC) or
              (not tr.Depack.PopPendingAudio(smp, tickOffset)) then
              Break;
          until False;
          if nDeferred > 0 then
            begin
              for k := 0 to nDeferred - 1 do
                begin
                  if Assigned(FOnSample) then
                    FOnSample(deferred[k]);
                  Inc(totalSamples);
                  if deferred[k].Kind = tkVideo then Inc(sentVideo)
                  else Inc(sentAudio);
                end;
              nDeferred := 0;
              deferred := nil;
            end;
        end;
    end;
  for i := 0 to nTracks - 1 do
    if tracks[i].Sdp.Kind = tkVideo then
      FlushPendingVideo(tracks[i]);
  for i := 0 to nDeferred - 1 do
    begin
      if Assigned(FOnSample) then
        FOnSample(deferred[i]);
      Inc(totalSamples);
    end;
  nDeferred := 0;
  FStats := Format('video=%d audio=%d', [sentVideo, sentAudio]);
  Log('RTSP pull: done ' + FStats);
  AInfo := info;
  if not infoFinalized then
    begin
      if not haveInfoCb and Assigned(FOnInfo) then
        FOnInfo(info);
    end;
  FSession := FSession;
  Request('TEARDOWN', baseUrl, '', '', '', 1000, tdResp, AError);
  AError := '';
  Disconnect;
  for i := 0 to nTracks - 1 do
    tracks[i].Free;
  tracks := nil;
  Result := totalSamples > 0;
  if not Result then
    AError := 'RTSP pull produced no media samples';
end;

{ -------------------------------------------------------------------------- }
{ RTSP server                                                                }
{ -------------------------------------------------------------------------- }

type
  TRtspConnTask = class
  public
    Server: TRTSPServer;
    Sock: TNetSocket;
    procedure Run;
  end;

procedure TRtspConnTask.Run;
begin
  try
    Server.HandleConnection(Sock);
  finally
    Free;
  end;
end;

type
  TRtspQueuedPkt = record
    IsVideo: Boolean;
    Data: TBytes;
  end;
  TRtspQueuedPktArray = array of TRtspQueuedPkt;

  TRtspServerPlayer = class
  public
    Lock: TCriticalSection;
    Queue: TRtspQueuedPktArray;
    QueueCount: Integer;
    VideoCh, AudioCh: Integer;
    UseUdp: Boolean;
    VideoClientHost: string;
    AudioClientHost: string;
    VideoClientPort, AudioClientPort: Integer;
    constructor Create;
    destructor Destroy; override;
    procedure Enqueue(AIsVideo: Boolean; const APkt: TBytes);
    function Drain: TRtspQueuedPktArray;
  end;

constructor TRtspServerPlayer.Create;
begin
  inherited Create;
  Lock := TCriticalSection.Create;
  Queue := nil;
  QueueCount := 0;
  VideoCh := 0;
  AudioCh := 2;
  UseUdp := False;
  VideoClientPort := 0;
  AudioClientPort := 0;
end;

destructor TRtspServerPlayer.Destroy;
begin
  Lock.Free;
  inherited Destroy;
end;

procedure TRtspServerPlayer.Enqueue(AIsVideo: Boolean; const APkt: TBytes);
begin
  Lock.Enter;
  try
    if QueueCount >= Length(Queue) then
      SetLength(Queue, Max(QueueCount * 2, 64));
    Queue[QueueCount].IsVideo := AIsVideo;
    Queue[QueueCount].Data := BytesCopy(APkt, 0, Length(APkt));
    Inc(QueueCount);
  finally
    Lock.Leave;
  end;
end;

function TRtspServerPlayer.Drain: TRtspQueuedPktArray;
var
  i: Integer;
begin
  Result := nil;
  Lock.Enter;
  try
    if QueueCount > 0 then
      begin
        SetLength(Result, QueueCount);
        for i := 0 to QueueCount - 1 do
          Result[i] := Queue[i];
        QueueCount := 0;
      end;
  finally
    Lock.Leave;
  end;
end;

constructor TRTSPServer.Create;
begin
  inherited Create;
  FListener := TNetListener.Create;
  FLock := TCriticalSection.Create;
  FillChar(FInfo, SizeOf(FInfo), 0);
  FHasPublisher := False;
  FStop := False;
  FPort := 0;
  FPublisherCount := 0;
  FPlayerCount := 0;
  FPublishedPackets := 0;
  FForwardedPackets := 0;
  FUdpPortCursor := 32000;
  FCache := nil;
  FCacheSize := 0;
  FPlayers := nil;
end;

destructor TRTSPServer.Destroy;
begin
  Stop;
  FLock.Free;
  FListener.Free;
  inherited Destroy;
end;

procedure TRTSPServer.Log(const AText: string);
begin
  if Assigned(FOnLog) then
    FOnLog(AText);
end;

function TRTSPServer.AllocUdpSocket(out APort: Integer): TNetUdpSocket;
var
  tries, p: Integer;
begin
  Result := nil;
  APort := 0;
  for tries := 0 to 199 do
    begin
      p := FUdpPortCursor;
      Inc(FUdpPortCursor, 2);
      if FUdpPortCursor > 60000 then FUdpPortCursor := 32000;
      if (p and 1) <> 0 then Inc(p);
      Result := TNetUdpSocket.Create;
      if Result.Bind('0.0.0.0', p) then
        begin
          APort := Result.BoundPort;
          Exit;
        end;
      Result.Free;
      Result := nil;
    end;
end;

function TRTSPServer.Start(const AHost: string; APort: Integer): Boolean;
begin
  Result := False;
  FStop := False;
  if not FListener.Listen(AHost, APort) then
    Exit;
  FPort := APort;
  Log(Format('RTSP server listening on %s:%d', [AHost, APort]));
  TCompute.RunM_NP(AcceptLoop);
  Result := True;
end;

procedure TRTSPServer.Stop;
begin
  if FStop then
    Exit;
  FStop := True;
  FListener.Close;
  FLock.Enter;
  try
    FillChar(FInfo, SizeOf(FInfo), 0);
    FCache := nil;
    FCacheSize := 0;
  finally
    FLock.Leave;
  end;
end;

function TRTSPServer.GetInfo(out AInfo: TStreamMediaInfo): Boolean;
begin
  FLock.Enter;
  try
    AInfo := FInfo;
    Result := FHasPublisher;
  finally
    FLock.Leave;
  end;
end;

procedure TRTSPServer.RegisterPlayer(APlayer: TObject);
var
  i: Integer;
begin
  FLock.Enter;
  try
    for i := 0 to High(FPlayers) do
      if FPlayers[i] = nil then
        begin
          FPlayers[i] := APlayer;
          Inc(FPlayerCount);
          Exit;
        end;
    SetLength(FPlayers, Length(FPlayers) + 1);
    FPlayers[High(FPlayers)] := APlayer;
    Inc(FPlayerCount);
  finally
    FLock.Leave;
  end;
end;

procedure TRTSPServer.UnregisterPlayer(APlayer: TObject);
var
  i: Integer;
begin
  FLock.Enter;
  try
    for i := 0 to High(FPlayers) do
      if FPlayers[i] = APlayer then
        begin
          FPlayers[i] := nil;
          if FPlayerCount > 0 then Dec(FPlayerCount);
          Break;
        end;
  finally
    FLock.Leave;
  end;
end;

function IsVideoKeyPacket(const APacket: TBytes; ACodec: TCodecKind): Boolean;
var
  p, sz: Integer;
  t, fu: Integer;
begin
  Result := False;
  if Length(APacket) < 13 then
    Exit;
  p := 12;
  sz := Length(APacket) - 12;
  if ACodec = ckH265 then
    begin
      t := (APacket[p] shr 1) and $3F;
      if t = 49 then
        begin
          if sz < 4 then Exit;
          fu := APacket[p + 2];
          if (fu and $80) = 0 then Exit;
          t := fu and $3F;
          Result := (t >= 16) and (t <= 21);
        end
      else
        Result := (t >= 16) and (t <= 21);
    end
  else
    begin
      t := APacket[p] and $1F;
      if t = 28 then
        begin
          if sz < 3 then Exit;
          fu := APacket[p + 1];
          if (fu and $80) = 0 then Exit;
          t := fu and $1F;
          Result := t = 5;
        end
      else
        Result := t = 5;
    end;
end;

procedure TRTSPServer.PublishPacket(const APacket: TBytes; AIsVideo: Boolean);
var
  pkt: TBytes;
  i: Integer;
  ptByte: Byte;
  key: Boolean;
  codec: TCodecKind;
begin
  if Length(APacket) < 12 then
    Exit;
  pkt := BytesCopy(APacket, 0, Length(APacket));
  if AIsVideo then ptByte := 96 else ptByte := 97;
  pkt[1] := (pkt[1] and $80) or ptByte;
  FLock.Enter;
  try
    FPublishedPackets := FPublishedPackets + 1;
    FForwardedPackets := FForwardedPackets + FPlayerCount;
    { Maintain a keyframe-aligned GOP cache for late players. }
    codec := ckH264;
    if FInfo.HasVideo then codec := FInfo.VideoCodec;
    key := AIsVideo and IsVideoKeyPacket(pkt, codec);
    if key then
      begin
        FCache := nil;
        FCacheSize := 0;
      end;
    if (Length(FCache) = 0) and AIsVideo and (not key) and
      (not FInfo.HasVideo) then
      ;
    SetLength(FCache, Length(FCache) + 1);
    FCache[High(FCache)].IsVideo := AIsVideo;
    FCache[High(FCache)].Data := pkt;
    Inc(FCacheSize, Length(pkt));
    if (Length(FCache) > 8192) or (FCacheSize > 16 * 1024 * 1024) then
      begin
        { Drop the oldest entry (live players already copied it). }
        if Length(FCache) > 1 then
          begin
            Dec(FCacheSize, Length(FCache[0].Data));
            CopyPtr(@FCache[1], @FCache[0], (Length(FCache) - 1) * SizeOf(FCache[0]));
            SetLength(FCache, Length(FCache) - 1);
          end;
      end;
    for i := 0 to High(FPlayers) do
      if FPlayers[i] <> nil then
        TRtspServerPlayer(FPlayers[i]).Enqueue(AIsVideo, pkt);
  finally
    FLock.Leave;
  end;
end;

procedure TRTSPServer.SendResponse(ASock: TNetSocket; const ACSeq: string;
  ACode: Integer; const AReason, AExtraHeaders, AContentType, ABody: string);
var
  text: string;
begin
  case ACode of
    200: text := 'RTSP/1.0 200 OK' + #13#10;
    400: text := 'RTSP/1.0 400 Bad Request' + #13#10;
    404: text := 'RTSP/1.0 404 Not Found' + #13#10;
    454: text := 'RTSP/1.0 454 Session Not Found' + #13#10;
    461: text := 'RTSP/1.0 461 Unsupported Transport' + #13#10;
    500: text := 'RTSP/1.0 500 Internal Server Error' + #13#10;
    503: text := 'RTSP/1.0 503 Service Unavailable' + #13#10;
  else
    text := Format('RTSP/1.0 %d %s', [ACode, AReason]) + #13#10;
  end;
  if ACSeq <> '' then
    text := text + 'CSeq: ' + ACSeq + #13#10;
  text := text + 'Server: Z.Container.RTSP/1.0' + #13#10;
  if AExtraHeaders <> '' then
    text := text + AExtraHeaders + #13#10;
  if (ABody <> '') or (AContentType <> '') then
    begin
      if AContentType <> '' then
        text := text + 'Content-Type: ' + AContentType + #13#10;
      text := text + 'Content-Length: ' + IntToStr(Length(ABody)) + #13#10;
    end;
  text := text + #13#10 + ABody;
  if Length(text) > 0 then
    ASock.SendAll(text[1], Length(text));
end;

procedure TRTSPServer.AcceptLoop;
var
  sock: TNetSocket;
  task: TRtspConnTask;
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
          task := TRtspConnTask.Create;
          task.Server := Self;
          task.Sock := sock;
          TCompute.RunM_NP(task.Run);
        end;
    end;
end;

function ExtractTrackOrdinal(const AUri: string; AFallback: Integer): Integer;
var
  low, tail: string;
  p, q: Integer;
begin
  Result := AFallback;
  low := LowerCase(AUri);
  p := Pos('trackid=', low);
  if p <= 0 then
    p := Pos('streamid=', low);
  if p > 0 then
    begin
      tail := Copy(low, p + 9, MaxInt);
      q := 1;
      while (q <= Length(tail)) and (tail[q] in ['0'..'9']) do
        Inc(q);
      if q > 1 then
        Result := StrToIntDef(Copy(tail, 1, q - 1), AFallback);
    end;
end;

procedure TRTSPServer.HandleConnection(ASock: TNetSocket);
type
  TSetupItem = record
    IsVideo: Boolean;
    UseTcp: Boolean;
    RtpCh: Integer;
    ClientPort: Integer;
    ServerPort: Integer;
    UdpSock: TNetUdpSocket;
  end;
var
  reader: TRtspConnReader;
  msg, dummy: TRtspMessage;
  ev, i, j, ordinal, nSetup, rtpCh, rtcpCh, clientPort, serverPort: Integer;
  isInter: Boolean;
  ch: Byte;
  payload, udpBuf, pktCopy: TBytes;
  setups: array of TSetupItem;
  sdp: TRtspSdp;
  sdpValid, isPublisher, recording, playing, isPlayerConn: Boolean;
  sessionId, method, cseq, uri, transport, respExtra, rtpInfo, baseUrl: string;
  useTcp, hasInter, hasClientPort, fromSetup: Boolean;
  player: TRtspServerPlayer;
  playerUdpSock: TNetUdpSocket;
  infoSnap: TStreamMediaInfo;
  n, fromPort: Integer;
  fromHost: string;
  queued: TRtspQueuedPktArray;
  seqWord: Word;
  tsVal: LongWord;
  curInfo: TStreamMediaInfo;
  curValid, isVideoTrack, isAudioTrack: Boolean;
  setupIdx: Integer;
  peerHost: string;
  playerRegistered: Boolean;
  skip: Boolean;
  waitMs: Integer;
begin
  reader := TRtspConnReader.Create(ASock);
  setups := nil;
  nSetup := 0;
  sdpValid := False;
  isPublisher := False;
  recording := False;
  playing := False;
  isPlayerConn := False;
  player := nil;
  playerUdpSock := nil;
  playerRegistered := False;
  skip := False;
  sessionId := '';
  FillChar(sdp, SizeOf(sdp), 0);
  sdp.Tracks := nil;
  peerHost := ASock.PeerIP;
  try
    while (not FStop) and ASock.Connected do
      begin
        { Poll UDP publisher sockets when recording over UDP. Drain every
          datagram that is already queued so a burst of fragmented video or
          audio packets is never delayed behind the RTSP control poll. }
        if recording then
          begin
            for i := 0 to nSetup - 1 do
              if (setups[i].UdpSock <> nil) then
                begin
                  if Length(udpBuf) < 65536 then SetLength(udpBuf, 65536);
                  for j := 1 to 256 do
                    begin
                      n := setups[i].UdpSock.RecvFrom(udpBuf[0],
                        Length(udpBuf), 0, fromHost, fromPort);
                      if n <= 0 then Break;
                      SetLength(pktCopy, n);
                      CopyPtr(@udpBuf[0], @pktCopy[0], n);
                      PublishPacket(pktCopy, setups[i].IsVideo);
                    end;
                end;
          end;
        { Flush queued RTP to a playing client. }
        if playing and (player <> nil) then
          begin
            skip := False;
            queued := player.Drain;
            for j := 0 to High(queued) do
              begin
                if player.UseUdp and (playerUdpSock <> nil) then
                  begin
                    if queued[j].IsVideo then
                      begin
                        if player.VideoClientPort > 0 then
                          playerUdpSock.SendTo(player.VideoClientHost,
                            player.VideoClientPort, queued[j].Data[0],
                            Length(queued[j].Data));
                      end
                    else
                      begin
                        if player.AudioClientPort > 0 then
                          playerUdpSock.SendTo(player.AudioClientHost,
                            player.AudioClientPort, queued[j].Data[0],
                            Length(queued[j].Data));
                      end;
                  end
                else
                  begin
                    if queued[j].IsVideo then
                      ch := Byte(player.VideoCh) else ch := Byte(player.AudioCh);
                    if not SendInterleaved(ASock, ch, queued[j].Data) then
                      begin
                        skip := True;
                        Break;
                      end;
                  end;
              end;
            if skip then
              Break;
          end;
        { End player sessions once the live publisher is gone. }
        if isPlayerConn and (not FHasPublisher) then
          Break;
        if recording then
          waitMs := 5
        else
          waitMs := 20;
        ev := reader.ReadEvent(waitMs, isInter, ch, payload, msg);
        if ev = -1 then
          Break;
        if ev = 1 then
          begin
            if recording then
              for i := 0 to nSetup - 1 do
                if setups[i].UseTcp and (setups[i].RtpCh = ch) then
                  begin
                    PublishPacket(payload, setups[i].IsVideo);
                    Break;
                  end;
            Continue;
          end;
        if ev = 0 then
          Continue;
        method := msg.Method;
        cseq := MsgHeader(msg, 'CSeq');
        uri := msg.URI;
        if SameText(method, 'OPTIONS') then
          begin
            SendResponse(ASock, cseq, 200, 'OK',
              'Public: OPTIONS, DESCRIBE, ANNOUNCE, SETUP, PLAY, RECORD, ' +
              'PAUSE, TEARDOWN, GET_PARAMETER, SET_PARAMETER', '', '');
          end
        else if SameText(method, 'ANNOUNCE') then
          begin
            if FHasPublisher then
              begin
                SendResponse(ASock, cseq, 503, 'Service Unavailable', '', '', '');
                Continue;
              end;
            if not RtspParseSDP(msg.Body, sdp) then
              begin
                SendResponse(ASock, cseq, 400, 'Bad Request', '', '', '');
                Continue;
              end;
            sdpValid := True;
            isPublisher := True;
            FLock.Enter;
            try
              FInfo := sdp.Info;
              FHasPublisher := True;
              FPublisherCount := 1;
              FCache := nil;
              FCacheSize := 0;
              FPublishedPackets := 0;
              FForwardedPackets := 0;
            finally
              FLock.Leave;
            end;
            baseUrl := uri;
            Log('RTSP server: ANNOUNCE ' + StreamDescribeMediaInfo(sdp.Info));
            SendResponse(ASock, cseq, 200, 'OK', '', '', '');
          end
        else if SameText(method, 'DESCRIBE') then
          begin
            if not GetInfo(infoSnap) then
              begin
                SendResponse(ASock, cseq, 404, 'Not Found', '', '', '');
                Continue;
              end;
            rtpInfo := RtspBuildSDP(infoSnap, '0.0.0.0');
            SendResponse(ASock, cseq, 200, 'OK', 'Cache-Control: no-cache',
              'application/sdp', rtpInfo);
          end
        else if SameText(method, 'SETUP') then
          begin
            if sessionId = '' then
              sessionId := Format('%.8x%.8x', [Random(MaxInt), GetTimeTick]);
            ordinal := ExtractTrackOrdinal(uri, nSetup);
            transport := MsgHeader(msg, 'Transport');
            useTcp := TransportWantsTcp(transport);
            if isPublisher and sdpValid then
              begin
                if ordinal < Length(sdp.Tracks) then
                  isVideoTrack := sdp.Tracks[ordinal].Kind = tkVideo
                else
                  isVideoTrack := ordinal = 0;
              end
            else
              begin
                curInfo := infoSnap;
                GetInfo(curInfo);
                if curInfo.HasVideo then
                  isVideoTrack := ordinal = 0
                else
                  isVideoTrack := False;
              end;
            SetLength(setups, nSetup + 1);
            setups[nSetup].IsVideo := isVideoTrack;
            setups[nSetup].UseTcp := useTcp;
            setups[nSetup].RtpCh := 0;
            setups[nSetup].ClientPort := 0;
            setups[nSetup].ServerPort := 0;
            setups[nSetup].UdpSock := nil;
            if useTcp then
              begin
                if ParseInterleavedChannels(transport, hasInter, rtpCh, rtcpCh) then
                  begin
                    setups[nSetup].RtpCh := rtpCh;
                  end
                else
                  setups[nSetup].RtpCh := nSetup * 2;
                transport := Format('RTP/AVP/TCP;unicast;interleaved=%d-%d',
                  [setups[nSetup].RtpCh, setups[nSetup].RtpCh + 1]);
                if isPublisher then
                  transport := transport + ';mode=record';
              end
            else
              begin
                if not ParseClientPort(transport, hasClientPort, clientPort) then
                  clientPort := 0;
                setups[nSetup].ClientPort := clientPort;
                if isPublisher then
                  begin
                    setups[nSetup].UdpSock := AllocUdpSocket(serverPort);
                    if setups[nSetup].UdpSock = nil then
                      begin
                        SendResponse(ASock, cseq, 500, 'Internal Server Error', '', '', '');
                        Continue;
                      end;
                    setups[nSetup].ServerPort := serverPort;
                    transport := Format('RTP/AVP;unicast;client_port=%d-%d;' +
                      'server_port=%d-%d;mode=record', [clientPort, clientPort + 1,
                      serverPort, serverPort + 1]);
                  end
                else
                  begin
                    if playerUdpSock = nil then
                      begin
                        playerUdpSock := AllocUdpSocket(serverPort);
                        if playerUdpSock = nil then
                          begin
                            SendResponse(ASock, cseq, 500, 'Internal Server Error', '', '', '');
                            Continue;
                          end;
                        setups[nSetup].ServerPort := serverPort;
                      end
                    else
                      serverPort := playerUdpSock.BoundPort;
                    transport := Format('RTP/AVP;unicast;client_port=%d-%d;' +
                      'server_port=%d-%d', [clientPort, clientPort + 1,
                      serverPort, serverPort + 1]);
                  end;
              end;
            Inc(nSetup);
            respExtra := Format('Session: %s;timeout=60'#13#10'Transport: %s',
              [sessionId, transport]);
            SendResponse(ASock, cseq, 200, 'OK', respExtra, '', '');
          end
        else if SameText(method, 'RECORD') then
          begin
            if not isPublisher then
              begin
                SendResponse(ASock, cseq, 454, 'Session Not Found', '', '', '');
                Continue;
              end;
            recording := True;
            SendResponse(ASock, cseq, 200, 'OK',
              'Session: ' + sessionId + ';timeout=60', '', '');
            Log('RTSP server: RECORD started');
          end
        else if SameText(method, 'PLAY') then
          begin
            if not GetInfo(curInfo) then
              begin
                SendResponse(ASock, cseq, 404, 'Not Found', '', '', '');
                Continue;
              end;
            player := TRtspServerPlayer.Create;
            for i := 0 to nSetup - 1 do
              if setups[i].IsVideo then
                begin
                  player.VideoCh := setups[i].RtpCh;
                  player.VideoClientPort := setups[i].ClientPort;
                  player.VideoClientHost := peerHost;
                  if not setups[i].UseTcp then
                    player.UseUdp := True;
                end
              else
                begin
                  player.AudioCh := setups[i].RtpCh;
                  player.AudioClientPort := setups[i].ClientPort;
                  player.AudioClientHost := peerHost;
                  if not setups[i].UseTcp then
                    player.UseUdp := True;
                end;
            rtpInfo := '';
            FLock.Enter;
            try
              for i := 0 to High(FCache) do
                player.Enqueue(FCache[i].IsVideo, FCache[i].Data);
              SetLength(FPlayers, Length(FPlayers) + 1);
              FPlayers[High(FPlayers)] := player;
              Inc(FPlayerCount);
              playerRegistered := True;
              { Build RTP-Info from the first cached video/audio packets. }
              begin
                seqWord := 0; tsVal := 0;
                for i := 0 to High(FCache) do
                  begin
                    if FCache[i].IsVideo and (Length(FCache[i].Data) >= 12) then
                      begin
                        seqWord := (FCache[i].Data[2] shl 8) or FCache[i].Data[3];
                        tsVal := (LongWord(FCache[i].Data[4]) shl 24) or
                          (LongWord(FCache[i].Data[5]) shl 16) or
                          (LongWord(FCache[i].Data[6]) shl 8) or
                          LongWord(FCache[i].Data[7]);
                        if curInfo.HasVideo then
                          ordinal := 0 else ordinal := 0;
                        rtpInfo := Format('url=%s/trackID=%d;seq=%d;rtptime=%u',
                          [uri, ordinal, seqWord, tsVal]);
                        Break;
                      end;
                  end;
                for i := 0 to High(FCache) do
                  begin
                    if (not FCache[i].IsVideo) and (Length(FCache[i].Data) >= 12) then
                      begin
                        seqWord := (FCache[i].Data[2] shl 8) or FCache[i].Data[3];
                        tsVal := (LongWord(FCache[i].Data[4]) shl 24) or
                          (LongWord(FCache[i].Data[5]) shl 16) or
                          (LongWord(FCache[i].Data[6]) shl 8) or
                          LongWord(FCache[i].Data[7]);
                        if curInfo.HasVideo then ordinal := 1 else ordinal := 0;
                        if rtpInfo <> '' then rtpInfo := rtpInfo + ',';
                        rtpInfo := rtpInfo + Format('url=%s/trackID=%d;seq=%d;rtptime=%u',
                          [uri, ordinal, seqWord, tsVal]);
                        Break;
                      end;
                  end;
              end;
            finally
              FLock.Leave;
            end;
            playing := True;
            isPlayerConn := True;
            respExtra := 'Session: ' + sessionId + ';timeout=60';
            if rtpInfo <> '' then
              respExtra := respExtra + #13#10'RTP-Info: ' + rtpInfo;
            SendResponse(ASock, cseq, 200, 'OK', respExtra, '', '');
            Log(Format('RTSP server: PLAY started (%d cached packets)', [Length(FCache)]));
          end
        else if SameText(method, 'GET_PARAMETER') or
          SameText(method, 'SET_PARAMETER') or SameText(method, 'PAUSE') then
          begin
            if sessionId <> '' then
              SendResponse(ASock, cseq, 200, 'OK',
                'Session: ' + sessionId + ';timeout=60', '', '')
            else
              SendResponse(ASock, cseq, 200, 'OK', '', '', '');
          end
        else if SameText(method, 'TEARDOWN') then
          begin
            { A UDP publisher's last RTP datagrams can still sit in the
              kernel receive queue when TEARDOWN arrives over TCP. Drain
              them before closing so the tail of the stream is not lost. }
            if recording then
              begin
                if Length(udpBuf) < 65536 then SetLength(udpBuf, 65536);
                for i := 0 to nSetup - 1 do
                  if setups[i].UdpSock <> nil then
                    for j := 1 to 256 do
                      begin
                        n := setups[i].UdpSock.RecvFrom(udpBuf[0],
                          Length(udpBuf), 0, fromHost, fromPort);
                        if n <= 0 then Break;
                        SetLength(pktCopy, n);
                        CopyPtr(@udpBuf[0], @pktCopy[0], n);
                        PublishPacket(pktCopy, setups[i].IsVideo);
                      end;
              end;
            SendResponse(ASock, cseq, 200, 'OK', '', '', '');
            Break;
          end
        else
          SendResponse(ASock, cseq, 200, 'OK', '', '', '');
      end;
  finally
    if isPublisher then
      begin
        FLock.Enter;
        try
          FPublisherCount := 0;
          FHasPublisher := False;
          FCache := nil;
          FCacheSize := 0;
        finally
          FLock.Leave;
        end;
        Log('RTSP server: publisher disconnected');
      end;
    if playerRegistered and (player <> nil) then
      UnregisterPlayer(player);
    player.Free;
    playerUdpSock.Free;
    for i := 0 to nSetup - 1 do
      setups[i].UdpSock.Free;
    reader.Free;
    ASock.Free;
  end;
end;

end.
