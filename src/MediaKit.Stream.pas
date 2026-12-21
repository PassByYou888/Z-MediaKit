unit MediaKit.Stream;

{ Shared streaming helpers for the RTSP and RTMP engines:
    - TStreamSample / TStreamMediaInfo: codec-agnostic media timeline used by
      both protocols. PTS and Duration are expressed in microseconds.
    - TContainerFileSource: turns any MP4/MKV/FLAC file readable by
      TContainerReader into an interleaved sequence of stream samples
      (video samples stay length-prefixed, audio samples stay raw codec frames).
    - TContainerStreamSink: writes received samples back into an MP4/MKV file
      through TContainerWriter, which makes push/pull tests verifiable with
      independent probes (and with ffmpeg).
    - Small byte utilities shared by the SDP/AMF layers: Base64, length-prefixed
      NAL split/pack, parameter-set extraction from samples and codec-private
      conversion helpers (FLAC STREAMINFO, OpusHead, avcC/hvcC). }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}

interface

uses
  SysUtils, Classes, Math, Z.Core,
  MediaKit.Container.Types, MediaKit.Container.Codec, MediaKit.Container;

type
  { One media access unit on the wire. Data uses the same representation as
    container samples: H.264/H.265 = 4-byte length-prefixed NAL units,
    AAC = raw AAC frame, MP3 = raw MPEG audio frame, FLAC = FLAC frame,
    Opus = Opus packet. }
  TStreamSample = record
    Kind: TTrackKind;
    PTS: Int64;       { microseconds from stream start }
    Duration: Int64;  { microseconds, 0 when unknown }
    Key: Boolean;
    Data: TBytes;
  end;

  TStreamMediaInfo = record
    HasVideo: Boolean;
    VideoCodec: TCodecKind;
    Width: Integer;
    Height: Integer;
    FPSNum: Integer;
    FPSDen: Integer;
    VideoPrivate: TBytes;
    HasAudio: Boolean;
    AudioCodec: TCodecKind;
    SampleRate: Integer;
    Channels: Integer;
    BitrateKbps: Integer;
    AudioPrivate: TBytes;
  end;

  TStreamSampleProc = procedure(const ASample: TStreamSample) of object;
  TStreamLogProc = procedure(const AText: string) of object;

  { Iterates a container file as an interleaved live-style sample source. }
  TContainerFileSource = class
  private
    FReader: TContainerReader;
    FVideoTrack: Integer;
    FAudioTrack: Integer;
    FVideoInfo: TContainerTrackInfo;
    FAudioInfo: TContainerTrackInfo;
    FInfo: TStreamMediaInfo;
    FVideoCount: Int64;
    FAudioCount: Int64;
    FNextVideo: Int64;
    FNextAudio: Int64;
    FBaseUs: Int64;
    function TrackTimeUs(ATrack: Integer; ATicks: Int64): Int64;
    function PeekVideoUs: Int64;
    function PeekAudioUs: Int64;
  public
    constructor Create;
    destructor Destroy; override;
    function Open(const AFileName: string; out AError: string): Boolean;
    function OpenStream(AStream: TCore_Stream; AOwnStream: Boolean;
      out AError: string): Boolean;
    procedure Close;
    function NextSample(out ASample: TStreamSample): Boolean;
    function Rewind: Boolean;
    property Info: TStreamMediaInfo read FInfo;
    property VideoTrackInfo: TContainerTrackInfo read FVideoInfo;
    property AudioTrackInfo: TContainerTrackInfo read FAudioInfo;
    property VideoSampleCount: Int64 read FVideoCount;
    property AudioSampleCount: Int64 read FAudioCount;
  end;

  { Receives depacketized samples and muxes them into a container file. }
  TContainerStreamSink = class
  private
    FWriter: TContainerWriter;
    FInfo: TStreamMediaInfo;
    FFileName: string;
    FStream: TCore_Stream;
    FStreamOwn: Boolean;
    FUseStream: Boolean;
    FFormat: TContainerFormat;
    FOpened: Boolean;
    FFinished: Boolean;
    FVideoSamples: Int64;
    FAudioSamples: Int64;
    FVideoTicks: Int64;
    FAudioTicks: Int64;
    FVideoDefaultDur: Int64;
    FAudioDefaultDur: Int64;
    FLastError: string;
  public
    constructor Create(AFormat: TContainerFormat; const AFileName: string);
    { Creates a sink that writes container data to a caller supplied stream.
      Ownership of AStream follows AOwnStream. }
    constructor CreateStream(AFormat: TContainerFormat; AStream: TCore_Stream;
      AOwnStream: Boolean = False);
    destructor Destroy; override;
    function Open(const AInfo: TStreamMediaInfo): Boolean;
    function AddSample(const ASample: TStreamSample): Boolean;
    function Finish: Boolean;
    property LastError: string read FLastError;
    property VideoSamples: Int64 read FVideoSamples;
    property AudioSamples: Int64 read FAudioSamples;
    property Info: TStreamMediaInfo read FInfo;
  end;

{ ---- byte / base64 helpers ---- }
function StreamBase64Encode(const AData: TBytes): string;
function StreamBase64EncodeStr(const AText: string): string;
function StreamBase64Decode(const AText: string; out AData: TBytes): Boolean;
function StreamHexEncode(const AData: TBytes): string;
function StreamHexDecode(const AText: string; out AData: TBytes): Boolean;
function StreamBytesFromString(const AText: string): TBytes;
function StreamStringFromBytes(const AData: TBytes): string;

{ ---- NAL helpers ---- }
function StreamSplitLengthPrefixed(const AData: TBytes; ANalLengthSize: Integer;
  out ANals: TBytesArray): Boolean;
function StreamPackLengthPrefixed(const ANals: TBytesArray;
  ANalLengthSize: Integer = 4): TBytes;
function StreamNalType(ACodec: TCodecKind; const ANal: TBytes): Integer;
function StreamIsKeyNal(ACodec: TCodecKind; const ANal: TBytes): Boolean;
function StreamExtractH264Params(const AData: TBytes;
  out ASpsList, APpsList: TBytesArray): Boolean;
function StreamExtractH265Params(const AData: TBytes;
  out AVps, ASps, APps: TBytes): Boolean;
function StreamFirstNalOfType(const ANals: TBytesArray; AType: Integer): TBytes;
function StreamFilterNals(const ANals: TBytesArray; ATypeLow, ATypeHigh: Integer): TBytesArray;
function StreamNALLengthSizeOf(ACodec: TCodecKind; const ACodecPrivate: TBytes): Integer;

{ ---- codec-private conversion helpers ---- }
function StreamFLACPrivateFromStreamInfo(const AStreamInfo34: TBytes): TBytes;
function StreamStreamInfoFromFLACPrivate(const APrivate: TBytes): TBytes;
function StreamInfoFromVideoPrivate(ACodec: TCodecKind;
  const APrivate: TBytes; out AWidth, AHeight: Integer): Boolean;
function StreamDescribeMediaInfo(const AInfo: TStreamMediaInfo): string;
function StreamDefaultAudioDurationUs(const AInfo: TStreamMediaInfo): Int64;

implementation

{ -------------------------------------------------------------------------- }
{ Byte / text helpers                                                        }
{ -------------------------------------------------------------------------- }

function StreamBytesFromString(const AText: string): TBytes;
{$IFNDEF FPC}
var
  u: UTF8String;
{$ENDIF}
begin
  {$IFDEF FPC}
  SetLength(Result, Length(AText));
  if Length(AText) > 0 then
    CopyPtr(@AText[1], @Result[0], Length(AText));
  {$ELSE}
  u := UTF8Encode(AText);
  SetLength(Result, Length(u));
  if Length(u) > 0 then
    CopyPtr(@u[1], @Result[0], Length(u));
  {$ENDIF}
end;

function StreamStringFromBytes(const AData: TBytes): string;
{$IFNDEF FPC}
var
  u: UTF8String;
{$ENDIF}
begin
  if Length(AData) = 0 then
    Exit('');
  {$IFDEF FPC}
  SetLength(Result, Length(AData));
  CopyPtr(@AData[0], @Result[1], Length(AData));
  {$ELSE}
  SetLength(u, Length(AData));
  CopyPtr(@AData[0], @u[1], Length(AData));
  Result := UTF8ToString(u);
  {$ENDIF}
end;

function StreamBase64Encode(const AData: TBytes): string;
const
  cTable = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
var
  i, n: Integer;
  b0, b1, b2: Byte;
begin
  Result := '';
  n := Length(AData);
  i := 0;
  while i < n do
    begin
      b0 := AData[i];
      if i + 1 < n then b1 := AData[i + 1] else b1 := 0;
      if i + 2 < n then b2 := AData[i + 2] else b2 := 0;
      Result := Result + cTable[(b0 shr 2) + 1];
      Result := Result + cTable[(((b0 and 3) shl 4) or (b1 shr 4)) + 1];
      if i + 1 < n then
        Result := Result + cTable[(((b1 and 15) shl 2) or (b2 shr 6)) + 1]
      else
        Result := Result + '=';
      if i + 2 < n then
        Result := Result + cTable[(b2 and 63) + 1]
      else
        Result := Result + '=';
      Inc(i, 3);
    end;
end;

function StreamBase64EncodeStr(const AText: string): string;
begin
  Result := StreamBase64Encode(StreamBytesFromString(AText));
end;

function Base64Value(ACh: Char): Integer;
begin
  case ACh of
    'A'..'Z': Result := Ord(ACh) - Ord('A');
    'a'..'z': Result := Ord(ACh) - Ord('a') + 26;
    '0'..'9': Result := Ord(ACh) - Ord('0') + 52;
    '+': Result := 62;
    '/': Result := 63;
  else
    Result := -1;
  end;
end;

function StreamBase64Decode(const AText: string; out AData: TBytes): Boolean;
var
  i, acc, bits, v, outLen: Integer;
  s: string;
begin
  AData := nil;
  s := '';
  for i := 1 to Length(AText) do
    if not (AText[i] in [' ', #9, #10, #13]) then
      s := s + AText[i];
  SetLength(AData, (Length(s) + 3) div 4 * 3);
  acc := 0;
  bits := 0;
  outLen := 0;
  Result := True;
  for i := 1 to Length(s) do
    begin
      if s[i] = '=' then
        Break;
      v := Base64Value(s[i]);
      if v < 0 then
        begin
          Result := False;
          AData := nil;
          Exit;
        end;
      acc := (acc shl 6) or v;
      Inc(bits, 6);
      if bits >= 8 then
        begin
          Dec(bits, 8);
          AData[outLen] := Byte((acc shr bits) and $FF);
          Inc(outLen);
        end;
    end;
  SetLength(AData, outLen);
end;

function StreamHexEncode(const AData: TBytes): string;
const
  cHex = '0123456789ABCDEF';
var
  i: Integer;
begin
  Result := '';
  SetLength(Result, Length(AData) * 2);
  for i := 0 to High(AData) do
    begin
      Result[i * 2 + 1] := cHex[(AData[i] shr 4) + 1];
      Result[i * 2 + 2] := cHex[(AData[i] and 15) + 1];
    end;
end;

function HexNibble(ACh: Char): Integer;
begin
  case ACh of
    '0'..'9': Result := Ord(ACh) - Ord('0');
    'A'..'F': Result := Ord(ACh) - Ord('A') + 10;
    'a'..'f': Result := Ord(ACh) - Ord('a') + 10;
  else
    Result := -1;
  end;
end;

function StreamHexDecode(const AText: string; out AData: TBytes): Boolean;
var
  i, hi, lo, n: Integer;
begin
  AData := nil;
  n := Length(AText);
  if (n mod 2) <> 0 then
    Exit(False);
  SetLength(AData, n div 2);
  i := 1;
  while i <= n do
    begin
      hi := HexNibble(AText[i]);
      lo := HexNibble(AText[i + 1]);
      if (hi < 0) or (lo < 0) then
        begin
          AData := nil;
          Exit(False);
        end;
      AData[(i - 1) div 2] := Byte((hi shl 4) or lo);
      Inc(i, 2);
    end;
  Result := True;
end;

{ -------------------------------------------------------------------------- }
{ NAL helpers                                                                }
{ -------------------------------------------------------------------------- }

function StreamNALLengthSizeOf(ACodec: TCodecKind;
  const ACodecPrivate: TBytes): Integer;
var
  nals: TAnnexBNalArray;
begin
  Result := 4;
  if Length(ACodecPrivate) = 0 then
    Exit;
  if GetCodecPrivateParamNals(ACodec, ACodecPrivate, nals, Result) then
    begin
      if (Result < 1) or (Result > 4) then
        Result := 4;
    end
  else
    Result := 4;
end;

function StreamSplitLengthPrefixed(const AData: TBytes;
  ANalLengthSize: Integer; out ANals: TBytesArray): Boolean;
var
  p, n, sz, i: Integer;
begin
  Result := True;
  ANals := nil;
  if (ANalLengthSize < 1) or (ANalLengthSize > 4) then
    begin
      Result := False;
      Exit;
    end;
  p := 0;
  n := Length(AData);
  while p + ANalLengthSize <= n do
    begin
      sz := 0;
      for i := 0 to ANalLengthSize - 1 do
        sz := (sz shl 8) or AData[p + i];
      Inc(p, ANalLengthSize);
      if (sz < 0) or (p + sz > n) then
        Exit(False);
      if sz > 0 then
        begin
          SetLength(ANals, Length(ANals) + 1);
          ANals[High(ANals)] := BytesCopy(AData, p, sz);
        end;
      Inc(p, sz);
    end;
  Result := p = n;
end;

function StreamPackLengthPrefixed(const ANals: TBytesArray;
  ANalLengthSize: Integer): TBytes;
var
  total, i, j, p, sz: Integer;
begin
  if (ANalLengthSize < 1) or (ANalLengthSize > 4) then
    ANalLengthSize := 4;
  total := 0;
  for i := 0 to High(ANals) do
    Inc(total, ANalLengthSize + Length(ANals[i]));
  SetLength(Result, total);
  p := 0;
  for i := 0 to High(ANals) do
    begin
      sz := Length(ANals[i]);
      for j := ANalLengthSize - 1 downto 0 do
        begin
          Result[p + j] := Byte(sz and $FF);
          sz := sz shr 8;
        end;
      Inc(p, ANalLengthSize);
      if Length(ANals[i]) > 0 then
        begin
          CopyPtr(@ANals[i][0], @Result[p], Length(ANals[i]));
          Inc(p, Length(ANals[i]));
        end;
    end;
end;

function StreamNalType(ACodec: TCodecKind; const ANal: TBytes): Integer;
begin
  if Length(ANal) = 0 then
    Result := -1
  else if ACodec = ckH265 then
    Result := (ANal[0] shr 1) and $3F
  else
    Result := ANal[0] and $1F;
end;

function StreamIsKeyNal(ACodec: TCodecKind; const ANal: TBytes): Boolean;
var
  t: Integer;
begin
  t := StreamNalType(ACodec, ANal);
  if ACodec = ckH265 then
    Result := (t >= 16) and (t <= 21)
  else
    Result := t = 5;
end;

function StreamExtractH264Params(const AData: TBytes;
  out ASpsList, APpsList: TBytesArray): Boolean;
var
  nals: TBytesArray;
  t, i: Integer;
begin
  ASpsList := nil;
  APpsList := nil;
  if not StreamSplitLengthPrefixed(AData, 4, nals) then
    Exit(False);
  for i := 0 to High(nals) do
    begin
      t := StreamNalType(ckH264, nals[i]);
      if t = 7 then
        begin
          SetLength(ASpsList, Length(ASpsList) + 1);
          ASpsList[High(ASpsList)] := nals[i];
        end
      else if t = 8 then
        begin
          SetLength(APpsList, Length(APpsList) + 1);
          APpsList[High(APpsList)] := nals[i];
        end;
    end;
  Result := (Length(ASpsList) > 0) and (Length(APpsList) > 0);
end;

function StreamExtractH265Params(const AData: TBytes;
  out AVps, ASps, APps: TBytes): Boolean;
var
  nals: TBytesArray;
  t, i: Integer;
begin
  AVps := nil;
  ASps := nil;
  APps := nil;
  if not StreamSplitLengthPrefixed(AData, 4, nals) then
    Exit(False);
  for i := 0 to High(nals) do
    begin
      t := StreamNalType(ckH265, nals[i]);
      case t of
        32: if Length(AVps) = 0 then AVps := nals[i];
        33: if Length(ASps) = 0 then ASps := nals[i];
        34: if Length(APps) = 0 then APps := nals[i];
      end;
    end;
  Result := (Length(AVps) > 0) and (Length(ASps) > 0) and (Length(APps) > 0);
end;

function StreamFirstNalOfType(const ANals: TBytesArray; AType: Integer): TBytes;
var
  i: Integer;
begin
  Result := nil;
  for i := 0 to High(ANals) do
    begin
      if Length(ANals[i]) = 0 then
        Continue;
      if (ANals[i][0] and $1F) = AType then
        begin
          Result := ANals[i];
          Exit;
        end;
    end;
end;

function StreamFilterNals(const ANals: TBytesArray;
  ATypeLow, ATypeHigh: Integer): TBytesArray;
var
  i: Integer;
begin
  Result := nil;
  for i := 0 to High(ANals) do
    if (Length(ANals[i]) > 0) then
      begin
        if ((ANals[i][0] and $1F) >= ATypeLow) and
          ((ANals[i][0] and $1F) <= ATypeHigh) then
          begin
            SetLength(Result, Length(Result) + 1);
            Result[High(Result)] := ANals[i];
          end;
      end;
end;

{ -------------------------------------------------------------------------- }
{ Codec-private helpers                                                      }
{ -------------------------------------------------------------------------- }

function StreamFLACPrivateFromStreamInfo(const AStreamInfo34: TBytes): TBytes;
begin
  Result := nil;
  if Length(AStreamInfo34) <> 34 then
    Exit;
  SetLength(Result, 42);
  Result[0] := Ord('f');
  Result[1] := Ord('L');
  Result[2] := Ord('a');
  Result[3] := Ord('C');
  Result[4] := $80;
  Result[5] := 0;
  Result[6] := 0;
  Result[7] := 34;
  CopyPtr(@AStreamInfo34[0], @Result[8], 34);
end;

function StreamStreamInfoFromFLACPrivate(const APrivate: TBytes): TBytes;
begin
  Result := nil;
  if Length(APrivate) >= 42 then
    begin
      if (APrivate[0] = Ord('f')) and (APrivate[1] = Ord('L')) and
        (APrivate[2] = Ord('a')) and (APrivate[3] = Ord('C')) then
        Result := BytesCopy(APrivate, 8, 34);
    end
  else if Length(APrivate) = 34 then
    Result := BytesCopy(APrivate, 0, 34);
end;

function StreamCodecName(ACodec: TCodecKind): string;
begin
  case ACodec of
    ckH264: Result := 'H264';
    ckH265: Result := 'H265';
    ckMP3: Result := 'MP3';
    ckAAC: Result := 'AAC';
    ckFLAC: Result := 'FLAC';
    ckOpus: Result := 'Opus';
  else
    Result := 'unknown';
  end;
end;

function IntGCD(A, B: Integer): Integer;
var
  t: Integer;
begin
  while B <> 0 do
    begin
      t := A mod B;
      A := B;
      B := t;
    end;
  Result := Abs(A);
end;

function StreamInfoFromVideoPrivate(ACodec: TCodecKind;
  const APrivate: TBytes; out AWidth, AHeight: Integer): Boolean;
var
  nals: TAnnexBNalArray;
  lenSize: Integer;
  i: Integer;
  sps: TBytes;
  p1, p2, p3, p4: Integer;
  pb: Byte;
  pflags: LongWord;
  pconstraint: TBytes;
  plevel: Byte;
begin
  Result := False;
  AWidth := 0;
  AHeight := 0;
  sps := nil;
  pb := 0;
  pflags := 0;
  pconstraint := nil;
  plevel := 0;
  if not GetCodecPrivateParamNals(ACodec, APrivate, nals, lenSize) then
    Exit;
  for i := 0 to High(nals) do
    begin
      if ACodec = ckH265 then
        begin
          if ((Length(nals[i].Data) > 0) and (((nals[i].Data[0] shr 1) and $3F) = 33)) then
            begin
              sps := nals[i].Data;
              Break;
            end;
        end
      else
        begin
          if ((Length(nals[i].Data) > 0) and ((nals[i].Data[0] and $1F) = 7)) then
            begin
              sps := nals[i].Data;
              Break;
            end;
        end;
    end;
  if Length(sps) = 0 then
    Exit;
  if ACodec = ckH265 then
    Result := ParseH265SPS(sps, AWidth, AHeight, p1, p2, p3,
      pb, pflags, pconstraint, plevel)
  else
    Result := ParseH264SPS(sps, AWidth, AHeight, p1, p2, p3);
end;

function StreamDefaultAudioDurationUs(const AInfo: TStreamMediaInfo): Int64;
var
  cls: TContainerAudioCodecClass;
  ticks: Int64;
begin
  Result := 0;
  if not AInfo.HasAudio then
    Exit;
  cls := FindAudioCodec(AInfo.AudioCodec);
  ticks := 1024;
  if cls <> nil then
    ticks := cls.AudioFrameDurationTicksForPrivate(AInfo.SampleRate,
      AInfo.AudioPrivate);
  if ticks <= 0 then
    ticks := 1024;
  if AInfo.SampleRate > 0 then
    Result := ticks * 1000000 div AInfo.SampleRate;
end;

function StreamDescribeMediaInfo(const AInfo: TStreamMediaInfo): string;
begin
  Result := '';
  if AInfo.HasVideo then
    Result := Format('video=%s %dx%d fps=%d/%d', [StreamCodecName(AInfo.VideoCodec),
      AInfo.Width, AInfo.Height, AInfo.FPSNum, AInfo.FPSDen]);
  if AInfo.HasAudio then
    begin
      if Result <> '' then
        Result := Result + ' ';
      Result := Result + Format('audio=%s %dHz %dch', [
        StreamCodecName(AInfo.AudioCodec), AInfo.SampleRate, AInfo.Channels]);
    end;
  if Result = '' then
    Result := 'empty';
end;

{ -------------------------------------------------------------------------- }
{ TContainerFileSource                                                       }
{ -------------------------------------------------------------------------- }

constructor TContainerFileSource.Create;
begin
  inherited Create;
  FReader := TContainerReader.Create;
  FVideoTrack := -1;
  FAudioTrack := -1;
end;

destructor TContainerFileSource.Destroy;
begin
  Close;
  FReader.Free;
  inherited Destroy;
end;

procedure TContainerFileSource.Close;
begin
  FReader.Close;
  FVideoTrack := -1;
  FAudioTrack := -1;
  FVideoCount := 0;
  FAudioCount := 0;
  FNextVideo := 0;
  FNextAudio := 0;
  FBaseUs := 0;
  FillChar(FInfo, SizeOf(FInfo), 0);
end;

function TContainerFileSource.TrackTimeUs(ATrack: Integer; ATicks: Int64): Int64;
var
  ts: Int64;
begin
  if ATrack = FVideoTrack then
    ts := FVideoInfo.Timescale
  else
    ts := FAudioInfo.Timescale;
  if ts <= 0 then
    ts := 1000;
  Result := ATicks * 1000000 div ts;
end;

function TContainerFileSource.PeekVideoUs: Int64;
var
  si: TContainerSample;
begin
  si := FReader.SampleInfo(FVideoTrack, FNextVideo);
  Result := TrackTimeUs(FVideoTrack, si.PTS);
end;

function TContainerFileSource.PeekAudioUs: Int64;
var
  si: TContainerSample;
begin
  si := FReader.SampleInfo(FAudioTrack, FNextAudio);
  Result := TrackTimeUs(FAudioTrack, si.PTS);
end;

function DetectFPSRational(ATimescale, ADuration: Int64;
  out ANum, ADen: Integer): Boolean;
const
  cCommonNum: array[0..8] of Integer = (24000, 24, 25, 30000, 30, 48, 50, 60, 60000);
  cCommonDen: array[0..8] of Integer = (1001, 1, 1, 1001, 1, 1, 1, 1, 1001);
var
  realFPS, bestDiff, diff: Double;
  i: Integer;
begin
  ANum := 30;
  ADen := 1;
  Result := False;
  if (ATimescale <= 0) or (ADuration <= 0) then
    Exit;
  realFPS := ATimescale / ADuration;
  bestDiff := MaxDouble;
  for i := 0 to High(cCommonNum) do
    begin
      diff := Abs(realFPS - cCommonNum[i] / cCommonDen[i]);
      if diff < bestDiff then
        begin
          bestDiff := diff;
          ANum := cCommonNum[i];
          ADen := cCommonDen[i];
        end;
    end;
  if bestDiff <= 0.02 then
    Exit(True);
  { Fallback: approximate to milli-fps and reduce. }
  ANum := Round(realFPS * 1000);
  ADen := 1000;
  i := IntGCD(ANum, ADen);
  if i > 0 then
    begin
      ANum := ANum div i;
      ADen := ADen div i;
    end;
  Result := ANum > 0;
end;

function TContainerFileSource.Open(const AFileName: string;
  out AError: string): Boolean;
var
  fs: TCore_FileStream;
begin
  Result := False;
  AError := '';
  Close;
  if not FileExists(AFileName) then
    begin
      AError := 'file not found: ' + AFileName;
      Exit;
    end;
  try
    fs := TCore_FileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  except
    on E: Core_Exception do
      begin
        AError := 'open container failed: ' + E.Message;
        Exit;
      end;
  end;
  { OpenStream takes ownership of fs and frees it on failure. }
  Result := OpenStream(fs, True, AError);
end;

function TContainerFileSource.OpenStream(AStream: TCore_Stream;
  AOwnStream: Boolean; out AError: string): Boolean;
var
  i, j, n: Integer;
  ti: TContainerTrackInfo;
  si: TContainerSample;
  firstUs: Int64;
begin
  Result := False;
  AError := '';
  Close;
  if AStream = nil then
    begin
      AError := 'stream is nil';
      Exit;
    end;
  if not FReader.OpenStream(AStream, AOwnStream) then
    begin
      AError := 'open container failed: ' + FReader.LastError;
      Exit;
    end;
  FVideoTrack := -1;
  FAudioTrack := -1;
  for i := 0 to FReader.TrackCount - 1 do
    begin
      ti := FReader.TrackInfo(i);
      if (ti.Kind = tkVideo) and (FVideoTrack < 0) and
        (ti.Codec in [ckH264, ckH265]) then
        begin
          FVideoTrack := i;
          FVideoInfo := ti;
        end
      else if (ti.Kind = tkAudio) and (FAudioTrack < 0) and
        (ti.Codec in [ckMP3, ckAAC, ckFLAC, ckOpus]) then
        begin
          FAudioTrack := i;
          FAudioInfo := ti;
        end;
    end;
  if (FVideoTrack < 0) and (FAudioTrack < 0) then
    begin
      AError := 'container has no supported video/audio track';
      Close;
      Exit;
    end;
  FillChar(FInfo, SizeOf(FInfo), 0);
  FVideoCount := 0;
  FAudioCount := 0;
  if FVideoTrack >= 0 then
    begin
      FVideoCount := FReader.SampleCount(FVideoTrack);
      FInfo.HasVideo := FVideoCount > 0;
      FInfo.VideoCodec := FVideoInfo.Codec;
      FInfo.Width := FVideoInfo.Width;
      FInfo.Height := FVideoInfo.Height;
      FInfo.VideoPrivate := FVideoInfo.CodecPrivate;
      FInfo.FPSNum := 30;
      FInfo.FPSDen := 1;
      if FVideoCount > 0 then
        begin
          si := FReader.SampleInfo(FVideoTrack, 0);
          DetectFPSRational(FVideoInfo.Timescale, si.Duration,
            FInfo.FPSNum, FInfo.FPSDen);
        end;
    end;
  if FAudioTrack >= 0 then
    begin
      FAudioCount := FReader.SampleCount(FAudioTrack);
      FInfo.HasAudio := FAudioCount > 0;
      FInfo.AudioCodec := FAudioInfo.Codec;
      FInfo.SampleRate := FAudioInfo.SampleRate;
      FInfo.Channels := FAudioInfo.Channels;
      FInfo.BitrateKbps := FAudioInfo.Bitrate;
      FInfo.AudioPrivate := FAudioInfo.CodecPrivate;
    end;
  { Normalize the timeline so the earliest sample starts at zero. }
  FBaseUs := High(Int64);
  if FVideoCount > 0 then
    begin
      si := FReader.SampleInfo(FVideoTrack, 0);
      firstUs := TrackTimeUs(FVideoTrack, si.PTS);
      if firstUs < FBaseUs then FBaseUs := firstUs;
    end;
  if FAudioCount > 0 then
    begin
      si := FReader.SampleInfo(FAudioTrack, 0);
      firstUs := TrackTimeUs(FAudioTrack, si.PTS);
      if firstUs < FBaseUs then FBaseUs := firstUs;
    end;
  if FBaseUs = High(Int64) then
    FBaseUs := 0;
  FNextVideo := 0;
  FNextAudio := 0;
  Result := True;
end;

function TContainerFileSource.Rewind: Boolean;
begin
  if not FReader.Opened then
    Exit(False);
  FNextVideo := 0;
  FNextAudio := 0;
  Result := True;
end;

function TContainerFileSource.NextSample(out ASample: TStreamSample): Boolean;
var
  useVideo: Boolean;
  si: TContainerSample;
  trackIdx: Integer;
  sampleIdx: Int64;
  ptr: PByte;
  size: Int64;
  ptsUs, durUs, vUs, aUs: Int64;
begin
  Result := False;
  FillChar(ASample, SizeOf(ASample), 0);
  if (FNextVideo >= FVideoCount) and (FNextAudio >= FAudioCount) then
    Exit;
  if FNextVideo < FVideoCount then
    vUs := PeekVideoUs
  else
    vUs := High(Int64);
  if FNextAudio < FAudioCount then
    aUs := PeekAudioUs
  else
    aUs := High(Int64);
  useVideo := vUs <= aUs;
  if useVideo then
    begin
      trackIdx := FVideoTrack;
      sampleIdx := FNextVideo;
      si := FReader.SampleInfo(FVideoTrack, sampleIdx);
      Inc(FNextVideo);
    end
  else
    begin
      trackIdx := FAudioTrack;
      sampleIdx := FNextAudio;
      si := FReader.SampleInfo(FAudioTrack, sampleIdx);
      Inc(FNextAudio);
    end;
  if not FReader.ReadSample(trackIdx, sampleIdx, ptr, size) then
    Exit;
  if (size < 0) or (size > High(Integer)) then
    Exit;
  SetLength(ASample.Data, size);
  if size > 0 then
    CopyPtr(ptr, @ASample.Data[0], size);
  ptsUs := TrackTimeUs(trackIdx, si.PTS) - FBaseUs;
  if ptsUs < 0 then
    ptsUs := 0;
  durUs := TrackTimeUs(trackIdx, si.Duration);
  if durUs <= 0 then
    durUs := StreamDefaultAudioDurationUs(FInfo);
  if trackIdx = FVideoTrack then
    begin
      ASample.Kind := tkVideo;
      ASample.Key := si.IsKey;
      ASample.Duration := durUs;
    end
  else
    begin
      ASample.Kind := tkAudio;
      ASample.Key := True;
      ASample.Duration := durUs;
    end;
  ASample.PTS := ptsUs;
  Result := True;
end;

{ -------------------------------------------------------------------------- }
{ TContainerStreamSink                                                       }
{ -------------------------------------------------------------------------- }

constructor TContainerStreamSink.Create(AFormat: TContainerFormat;
  const AFileName: string);
begin
  inherited Create;
  FFormat := AFormat;
  FFileName := AFileName;
  FStream := nil;
  FStreamOwn := False;
  FUseStream := False;
end;

constructor TContainerStreamSink.CreateStream(AFormat: TContainerFormat;
  AStream: TCore_Stream; AOwnStream: Boolean);
begin
  inherited Create;
  FFormat := AFormat;
  FFileName := '';
  FStream := AStream;
  FStreamOwn := AOwnStream;
  FUseStream := True;
end;

destructor TContainerStreamSink.Destroy;
begin
  if (FWriter = nil) and FUseStream and FStreamOwn and (FStream <> nil) then
    FStream.Free;
  FWriter.Free;
  inherited Destroy;
end;

function TContainerStreamSink.Open(const AInfo: TStreamMediaInfo): Boolean;
var
  cls: TContainerAudioCodecClass;
  vcls: TContainerVideoCodecClass;
begin
  Result := False;
  FLastError := '';
  if FOpened then
    begin
      Result := True;
      Exit;
    end;
  FInfo := AInfo;
  if FUseStream then
    begin
      FWriter := TContainerWriter.CreateStream(FFormat, FStream, FStreamOwn);
      FUseStream := False;
    end
  else
    FWriter := TContainerWriter.Create(FFormat, FFileName);
  if FInfo.HasVideo then
    begin
      vcls := FindVideoCodec(FInfo.VideoCodec);
      if vcls = nil then
        begin
          FLastError := 'unsupported video codec for sink';
          Exit;
        end;
      if not FWriter.SetVideoTrack(vcls, FInfo.Width, FInfo.Height,
        FInfo.FPSNum, FInfo.FPSDen, FInfo.VideoPrivate) then
        begin
          FLastError := 'SetVideoTrack failed: ' + FWriter.LastError;
          Exit;
        end;
      FVideoDefaultDur := FInfo.FPSDen;
      if FVideoDefaultDur <= 0 then
        FVideoDefaultDur := 1;
    end;
  if FInfo.HasAudio then
    begin
      cls := FindAudioCodec(FInfo.AudioCodec);
      if cls = nil then
        begin
          FLastError := 'unsupported audio codec for sink';
          Exit;
        end;
      if not FWriter.SetAudioTrack(cls, FInfo.SampleRate, FInfo.Channels,
        FInfo.BitrateKbps, FInfo.AudioPrivate) then
        begin
          FLastError := 'SetAudioTrack failed: ' + FWriter.LastError;
          Exit;
        end;
      FAudioDefaultDur := cls.AudioFrameDurationTicksForPrivate(
        FInfo.SampleRate, FInfo.AudioPrivate);
      if FAudioDefaultDur <= 0 then
        FAudioDefaultDur := 1024;
    end;
  FOpened := True;
  Result := True;
end;

function TContainerStreamSink.AddSample(const ASample: TStreamSample): Boolean;
var
  ticks, dur: Int64;
begin
  Result := False;
  if not FOpened then
    Exit;
  if ASample.Kind = tkVideo then
    begin
      if Length(ASample.Data) = 0 then
        Exit(True);
      ticks := Round(ASample.PTS * FInfo.FPSNum / 1000000.0);
      dur := Round(ASample.Duration * FInfo.FPSNum / 1000000.0);
      if dur <= 0 then
        dur := FVideoDefaultDur;
      if ticks < FVideoTicks then
        ticks := FVideoTicks;
      if not FWriter.AddVideoSample(@ASample.Data[0], Length(ASample.Data),
        ticks, dur, ASample.Key) then
        begin
          FLastError := 'AddVideoSample failed: ' + FWriter.LastError;
          Exit;
        end;
      FVideoTicks := ticks + dur;
      Inc(FVideoSamples);
    end
  else
    begin
      if Length(ASample.Data) = 0 then
        Exit(True);
      ticks := Round(ASample.PTS * FInfo.SampleRate / 1000000.0);
      dur := Round(ASample.Duration * FInfo.SampleRate / 1000000.0);
      if dur <= 0 then
        dur := FAudioDefaultDur;
      if ticks < FAudioTicks then
        ticks := FAudioTicks;
      if not FWriter.AddAudioSample(@ASample.Data[0], Length(ASample.Data),
        ticks, dur) then
        begin
          FLastError := 'AddAudioSample failed: ' + FWriter.LastError;
          Exit;
        end;
      FAudioTicks := ticks + dur;
      Inc(FAudioSamples);
    end;
  Result := True;
end;

function TContainerStreamSink.Finish: Boolean;
begin
  Result := False;
  if FFinished then
    Exit(True);
  if not FOpened then
    Exit;
  FFinished := True;
  Result := FWriter.Finish;
  if not Result then
    FLastError := 'Finish failed: ' + FWriter.LastError;
end;

end.
