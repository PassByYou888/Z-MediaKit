unit MediaKit.Container.MKV;

{ Matroska (MKV / EBML) muxer and demuxer for Z.Container.

  Writer produces: EBML header, Segment with fixed 8-byte size placeholder,
  Info (TimestampScale=1 ms, Duration patched at finish), Tracks (video and/or
  audio), streamed Clusters with SimpleBlocks (no lacing), and optional Cues.
  Supported CodecIDs:
    H.264 -> V_MPEG4/ISO/AVC with CodecPrivate = avcC
    H.265 -> V_MPEGH/ISO/HEVC with CodecPrivate = hvcC
    MP3   -> A_MPEG/L3 (no CodecPrivate)
  Block payloads are length-prefixed NAL samples for video and raw MP3 frames
  for audio. Timestamps are milliseconds (TimestampScale = 1,000,000 ns).

  Reader scans EBML elements in memory and exposes samples with a common
  nanosecond track timescale (1,000,000,000) so callers get exact timing.
  SimpleBlock/Block lacing other than "no lacing" is rejected explicitly. }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Math, Z.Core,
  MediaKit.Container.Types, MediaKit.Container.Codec, MediaKit.Container.Base;

type
  TMKVWriter = class(TContainerWriterBase)
  private
    type
      TCueRec = record
        TimeMs: Int64;
        TrackNumber: Integer;
        ClusterPos: Int64;
      end;
  private
    FSegmentStart: Int64;
    FSegmentDataStart: Int64;
    FInfoDurationPos: Int64;
    FClusterOpen: Boolean;
    FClusterStartPos: Int64;
    FClusterPayloadStart: Int64;
    FClusterTsMs: Int64;
    FClusterBlocks: Integer;
    FCues: array of TCueRec;
    procedure ClearState;
    function OpenCluster(APtsMs: Int64): Boolean;
    function FlushCluster: Boolean;
    function EnsureCluster(ATrack: Integer; APtsMs: Int64; AKey: Boolean): Boolean;
  protected
    function DoBeginFile: Boolean; override;
    function DoAddSample(ATrack: Integer; AData: PByte; ASize: Int64;
      APTS, ADuration: Int64; AKey: Boolean): Boolean; override;
    function DoFinish: Boolean; override;
  public
    constructor Create(const AFileName: string); overload;
    constructor Create(AStream: TCore_Stream; AOwnStream: Boolean = False); overload;
    destructor Destroy; override;
  end;

  TMKVReader = class(TContainerReaderBase)
  private
    type
      TReadTrack = record
        Info: TContainerTrackInfo;
        Samples: TContainerSampleArray;
        TrackNumber: Integer;
        DefaultDurationNs: Int64;
      end;
  private
    FData: TBytes;
    FSourceStream: TCore_Stream;
    FOwnsSourceStream: Boolean;
    FTracks: array of TReadTrack;
    FTimestampScale: Int64;
    FDurationNs: Int64;
    function ParseFileData: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function OpenFile(const AFileName: string): Boolean; override;
    function OpenStream(AStream: TCore_Stream;
      AOwnStream: Boolean = False): Boolean; override;
    procedure Close; override;
    function GetTrackCount: Integer; override;
    function TrackInfo(AIndex: Integer): TContainerTrackInfo; override;
    function SampleCount(ATrackIndex: Integer): Int64; override;
    function SampleInfo(ATrackIndex: Integer;
      ASampleIndex: Int64): TContainerSample; override;
    function ReadSample(ATrackIndex: Integer; ASampleIndex: Int64;
      out AData: PByte; out ASize: Int64): Boolean; override;
  end;

implementation

{ -------------------------------------------------------------------------- }
{ EBML helpers                                                                }
{ -------------------------------------------------------------------------- }

procedure AppendEbmlId(ADst: TByteBuffer; AId: LongWord);
var
  n, i: Integer;
begin
  if AId > $FFFFFF then
    n := 4
  else if AId > $FFFF then
    n := 3
  else if AId > $FF then
    n := 2
  else
    n := 1;
  for i := n - 1 downto 0 do
    ADst.AddByte(Byte((AId shr (8 * i)) and $FF));
end;

function EbmlVintWidth(AValue: UInt64): Integer;
var
  n: Integer;
  maxv: UInt64;
begin
  for n := 1 to 7 do
    begin
      maxv := (UInt64(1) shl (7 * n)) - 2;
      if AValue <= maxv then
        Exit(n);
    end;
  Result := 8;
end;

procedure AppendEbmlSize(ADst: TByteBuffer; AValue: UInt64);
var
  n, i: Integer;
  v: UInt64;
  bytes: array[0..7] of Byte;
begin
  n := EbmlVintWidth(AValue);
  v := AValue;
  for i := n - 1 downto 1 do
    begin
      bytes[i] := Byte(v and $FF);
      v := v shr 8;
    end;
  bytes[0] := Byte(v) or Byte(1 shl (8 - n));
  for i := 0 to n - 1 do
    ADst.AddByte(bytes[i]);
end;

procedure AppendFixedVint8(var ABytes: TBytes; AValue: UInt64);
var
  i: Integer;
begin
  SetLength(ABytes, 8);
  ABytes[0] := 1;
  for i := 1 to 7 do
    ABytes[i] := Byte((AValue shr (8 * (7 - i))) and $FF);
end;

procedure AppendEbmlElement(ADst: TByteBuffer; AId: LongWord; APayload: TByteBuffer);
begin
  AppendEbmlId(ADst, AId);
  if APayload = nil then
    AppendEbmlSize(ADst, 0)
  else
    AppendEbmlSize(ADst, UInt64(APayload.Size));
  if (APayload <> nil) and (APayload.Size > 0) then
    ADst.AddBuffer(APayload);
end;

function WriteEbmlElementStream(AStream: TCore_Stream; AId: LongWord;
  APayload: TByteBuffer): Int64;
var
  hdr: TByteBuffer;
begin
  hdr := TByteBuffer.Create;
  try
    AppendEbmlId(hdr, AId);
    if APayload = nil then
      AppendEbmlSize(hdr, 0)
    else
      AppendEbmlSize(hdr, UInt64(APayload.Size));
    if not StreamWriteBytes(AStream, hdr.ToBytes) then
      Exit(-1);
    Result := AStream.Position;
    if (APayload <> nil) and (APayload.Size > 0) then
      if not StreamWriteBytes(AStream, APayload.ToBytes) then
        Exit(-1);
  finally
    hdr.Free;
  end;
end;

procedure AppendEbmlUInt(ADst: TByteBuffer; AId: LongWord; AValue: UInt64);
var
  payload: TByteBuffer;
  n, i: Integer;
  v: UInt64;
begin
  payload := TByteBuffer.Create;
  try
    if AValue = 0 then
      payload.AddByte(0)
    else
      begin
        n := 0;
        v := AValue;
        while v > 0 do
          begin
            Inc(n);
            v := v shr 8;
          end;
        for i := n - 1 downto 0 do
          payload.AddByte(Byte((AValue shr (8 * i)) and $FF));
      end;
    AppendEbmlElement(ADst, AId, payload);
  finally
    payload.Free;
  end;
end;

procedure AppendEbmlString(ADst: TByteBuffer; AId: LongWord; const AValue: string);
var
  payload: TByteBuffer;
begin
  payload := TByteBuffer.Create;
  try
    payload.AddAnsiString(AValue);
    AppendEbmlElement(ADst, AId, payload);
  finally
    payload.Free;
  end;
end;

procedure AppendEbmlBinary(ADst: TByteBuffer; AId: LongWord; const AValue: TBytes);
var
  payload: TByteBuffer;
begin
  payload := TByteBuffer.Create;
  try
    payload.AddBytes(AValue);
    AppendEbmlElement(ADst, AId, payload);
  finally
    payload.Free;
  end;
end;

procedure AppendEbmlFloat64(ADst: TByteBuffer; AId: LongWord; AValue: Double);
var
  payload: TByteBuffer;
begin
  payload := TByteBuffer.Create;
  try
    payload.AddDouble(AValue);
    AppendEbmlElement(ADst, AId, payload);
  finally
    payload.Free;
  end;
end;

procedure AppendTrackVint(ADst: TByteBuffer; ATrackNumber: Integer);
var
  n, i: Integer;
  v: LongWord;
  bytes: array[0..7] of Byte;
begin
  if ATrackNumber <= 126 then
    begin
      ADst.AddByte(Byte($80 or ATrackNumber));
      Exit;
    end;
  if ATrackNumber <= 16382 then
    n := 2
  else if ATrackNumber <= 2097150 then
    n := 3
  else
    n := 4;
  v := LongWord(ATrackNumber);
  for i := n - 1 downto 1 do
    begin
      bytes[i] := Byte(v and $FF);
      v := v shr 8;
    end;
  bytes[0] := Byte(v) or Byte(1 shl (8 - n));
  for i := 0 to n - 1 do
    ADst.AddByte(bytes[i]);
end;

function RoundDiv(ANumerator, ADenominator: Int64): Int64;
begin
  if ADenominator <= 0 then
    Result := 0
  else
    Result := (ANumerator + ADenominator div 2) div ADenominator;
end;

{ -------------------------------------------------------------------------- }
{ Reading helpers                                                             }
{ -------------------------------------------------------------------------- }

function ReadEbmlIdWidth(AFirst: Byte): Integer;
begin
  if (AFirst and $80) <> 0 then
    Result := 1
  else if (AFirst and $40) <> 0 then
    Result := 2
  else if (AFirst and $20) <> 0 then
    Result := 3
  else if (AFirst and $10) <> 0 then
    Result := 4
  else
    Result := 0;
end;

function ReadEbmlSizeWidth(AFirst: Byte): Integer;
begin
  if (AFirst and $80) <> 0 then
    Result := 1
  else if (AFirst and $40) <> 0 then
    Result := 2
  else if (AFirst and $20) <> 0 then
    Result := 3
  else if (AFirst and $10) <> 0 then
    Result := 4
  else if (AFirst and $08) <> 0 then
    Result := 5
  else if (AFirst and $04) <> 0 then
    Result := 6
  else if (AFirst and $02) <> 0 then
    Result := 7
  else if (AFirst and $01) <> 0 then
    Result := 8
  else
    Result := 0;
end;

function ReadEbmlHeader(const D: TBytes; APos, AEnd: Integer;
  out AId: LongWord; out APayloadStart, APayloadEnd: Integer;
  out AUnknown: Boolean): Boolean;
var
  idLen, szLen, i: Integer;
  b: Byte;
  val: UInt64;
  allOnes: UInt64;
  p: Integer;
begin
  Result := False;
  AId := 0;
  APayloadStart := APos;
  APayloadEnd := APos;
  AUnknown := False;
  if (APos < 0) or (APos + 2 > AEnd) then
    Exit;
  idLen := ReadEbmlIdWidth(D[APos]);
  if (idLen < 1) or (idLen > 4) then
    Exit;
  if APos + idLen >= AEnd then
    Exit;
  for i := 0 to idLen - 1 do
    AId := (AId shl 8) or LongWord(D[APos + i]);
  szLen := ReadEbmlSizeWidth(D[APos + idLen]);
  if (szLen < 1) or (szLen > 8) then
    Exit;
  p := APos + idLen;
  if p + szLen > AEnd then
    Exit;
  b := D[p];
  val := UInt64(b) and ((UInt64(1) shl (8 - szLen)) - 1);
  for i := 1 to szLen - 1 do
    val := (val shl 8) or UInt64(D[p + i]);
  if szLen = 8 then
    allOnes := (UInt64(1) shl 56) - 1
  else
    allOnes := (UInt64(1) shl (7 * szLen)) - 1;
  AUnknown := val = allOnes;
  APayloadStart := p + szLen;
  if AUnknown then
    APayloadEnd := AEnd
  else
    begin
      if val > UInt64(AEnd - APayloadStart) then
        Exit;
      APayloadEnd := APayloadStart + Integer(val);
    end;
  Result := True;
end;

function ReadEbmlUInt(const D: TBytes; AStart, AEnd: Integer): UInt64;
var
  i, n: Integer;
begin
  Result := 0;
  n := AEnd - AStart;
  if (n <= 0) or (n > 8) then
    Exit;
  for i := AStart to AEnd - 1 do
    Result := (Result shl 8) or UInt64(D[i]);
end;

function ReadEbmlFloat(const D: TBytes; AStart, AEnd: Integer;
  out AValue: Double): Boolean;
var
  n: Integer;
begin
  Result := False;
  AValue := 0;
  n := AEnd - AStart;
  if n = 8 then
    begin
      AValue := ReadF64BE(D, AStart);
      Result := True;
    end
  else if n = 4 then
    begin
      AValue := ReadF32BE(D, AStart);
      Result := True;
    end;
end;

function ReadEbmlString(const D: TBytes; AStart, AEnd: Integer): string;
var
  i: Integer;
begin
  Result := '';
  for i := AStart to AEnd - 1 do
    if D[i] <> 0 then
      Result := Result + Chr(D[i]);
end;

function SplitBytes(const D: TBytes; AStart, AEnd: Integer): TBytes;
begin
  Result := nil;
  if AEnd > AStart then
    Result := BytesCopy(D, AStart, AEnd - AStart);
end;

{ -------------------------------------------------------------------------- }
{ TMKVWriter                                                                  }
{ -------------------------------------------------------------------------- }

constructor TMKVWriter.Create(const AFileName: string);
begin
  inherited Create(AFileName);
  ClearState;
end;

constructor TMKVWriter.Create(AStream: TCore_Stream; AOwnStream: Boolean);
begin
  inherited Create(AStream, AOwnStream);
  ClearState;
end;

destructor TMKVWriter.Destroy;
begin
  inherited Destroy;
end;

procedure TMKVWriter.ClearState;
begin
  FLastError := '';
  FSegmentStart := 0;
  FSegmentDataStart := 0;
  FInfoDurationPos := 0;
  FClusterOpen := False;
  FClusterStartPos := 0;
  FClusterPayloadStart := 0;
  FClusterTsMs := 0;
  FClusterBlocks := 0;
  FCues := nil;
end;

function TMKVWriter.DoBeginFile: Boolean;
var
  ebml, payload, tracksPayload, te, vbuf, abuf, info: TByteBuffer;
  hdrBytes: TBytes;
  durOff: Integer;
  infoPayloadStart: Int64;
  i: Integer;
  codecID: string;
  defDur: Int64;
  hdr: TBytes;
begin
  Result := False;
  if FBegun then
    begin
      Result := True;
      Exit;
    end;
  if FStream = nil then
    begin
      FLastError := 'output stream is nil';
      Exit;
    end;
  try
    FStream.Position := 0;
    ebml := TByteBuffer.Create;
    payload := TByteBuffer.Create;
    try
      AppendEbmlUInt(payload, $4286, 1); { EBMLVersion }
      AppendEbmlUInt(payload, $42F7, 1); { EBMLReadVersion }
      AppendEbmlUInt(payload, $42F2, 4); { EBMLMaxIDLength }
      AppendEbmlUInt(payload, $42F3, 8); { EBMLMaxSizeLength }
      AppendEbmlString(payload, $4282, 'matroska'); { DocType }
      AppendEbmlUInt(payload, $4287, 4); { DocTypeVersion }
      AppendEbmlUInt(payload, $4285, 2); { DocTypeReadVersion }
      AppendEbmlElement(ebml, $1A45DFA3, payload);
      if not StreamWriteBytes(FStream, ebml.ToBytes) then
        begin
          FLastError := 'failed to write EBML header';
          Exit;
        end;
    finally
      ebml.Free;
      payload.Free;
    end;

    { Segment: ID + fixed 8-byte size placeholder so Finish can patch it. }
    FSegmentStart := FStream.Position;
    SetLength(hdr, 4);
    hdr[0] := $18; hdr[1] := $53; hdr[2] := $80; hdr[3] := $67;
    if not StreamWriteBytes(FStream, hdr) then
      begin
        FLastError := 'failed to write Segment id';
        Exit;
      end;
    AppendFixedVint8(hdrBytes, 0);
    if not StreamWriteBytes(FStream, hdrBytes) then
      begin
        FLastError := 'failed to write Segment size placeholder';
        Exit;
      end;
    FSegmentDataStart := FStream.Position;

    { Info with a fixed 8-byte Duration placeholder patched at Finish. }
    info := TByteBuffer.Create;
    try
      AppendEbmlUInt(info, $2AD7B1, 1000000); { TimestampScale = 1 ms }
      AppendEbmlId(info, $4489); { Duration }
      AppendEbmlSize(info, 8);
      durOff := info.Size;
      info.AddDouble(0);
      AppendEbmlString(info, $4D80, 'Z.Container'); { MuxingApp }
      AppendEbmlString(info, $5741, 'Z.Container'); { WritingApp }
      infoPayloadStart := WriteEbmlElementStream(FStream, $1549A966, info);
      if infoPayloadStart < 0 then
        begin
          FLastError := 'failed to write Info element';
          Exit;
        end;
      FInfoDurationPos := infoPayloadStart + durOff;
    finally
      info.Free;
    end;

    { Tracks }
    tracksPayload := TByteBuffer.Create;
    try
      for i := 0 to 1 do
        if FTracks[i].Present then
          begin
            te := TByteBuffer.Create;
            try
              AppendEbmlUInt(te, $D7, FTracks[i].TrackID); { TrackNumber }
              AppendEbmlUInt(te, $73C5, FTracks[i].TrackID); { TrackUID }
              if FTracks[i].Kind = tkVideo then
                AppendEbmlUInt(te, $83, 1)
              else
                AppendEbmlUInt(te, $83, 2); { TrackType }
              AppendEbmlUInt(te, $9C, 0); { FlagLacing }
              AppendEbmlString(te, $22B59C, 'und'); { Language }
              codecID := FTracks[i].CodecClass.MkvCodecID;
              AppendEbmlString(te, $86, codecID);
              if Length(FTracks[i].CodecPrivate) > 0 then
                AppendEbmlBinary(te, $63A2, FTracks[i].CodecPrivate);
              if (FTracks[i].CodecClass <> nil) and
                (FTracks[i].CodecClass.MkvCodecDelayNs(FTracks[i].CodecPrivate) > 0) then
                AppendEbmlUInt(te, $56AA,
                  FTracks[i].CodecClass.MkvCodecDelayNs(FTracks[i].CodecPrivate));
              if (FTracks[i].CodecClass <> nil) and
                (FTracks[i].CodecClass.MkvSeekPreRollNs(FTracks[i].CodecPrivate) > 0) then
                AppendEbmlUInt(te, $56BB,
                  FTracks[i].CodecClass.MkvSeekPreRollNs(FTracks[i].CodecPrivate));
              if FTracks[i].Kind = tkVideo then
                begin
                  defDur := RoundDiv(Int64(1000000000) * FTracks[i].FPSDen,
                    FTracks[i].FPSNum);
                  AppendEbmlUInt(te, $23E383, UInt64(defDur));
                  vbuf := TByteBuffer.Create;
                  try
                    AppendEbmlUInt(vbuf, $B0, FTracks[i].Width);
                    AppendEbmlUInt(vbuf, $BA, FTracks[i].Height);
                    AppendEbmlElement(te, $E0, vbuf);
                  finally
                    vbuf.Free;
                  end;
                end
              else
                begin
                  defDur := RoundDiv(Int64(1000000000) *
                    FTracks[i].DefaultDuration, FTracks[i].SampleRate);
                  AppendEbmlUInt(te, $23E383, UInt64(defDur));
                  abuf := TByteBuffer.Create;
                  try
                    AppendEbmlFloat64(abuf, $B5, FTracks[i].SampleRate);
                    AppendEbmlUInt(abuf, $9F, FTracks[i].Channels);
                    AppendEbmlUInt(abuf, $6264, 16); { BitDepth }
                    AppendEbmlElement(te, $E1, abuf);
                  finally
                    abuf.Free;
                  end;
                end;
              AppendEbmlElement(tracksPayload, $AE, te);
            finally
              te.Free;
            end;
          end;
      if WriteEbmlElementStream(FStream, $1654AE6B, tracksPayload) < 0 then
        begin
          FLastError := 'failed to write Tracks element';
          Exit;
        end;
    finally
      tracksPayload.Free;
    end;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'MKV write error: ' + E.Message;
        Result := False;
      end;
  end;
end;

function TMKVWriter.OpenCluster(APtsMs: Int64): Boolean;
var
  hdr: TBytes;
  tsPayload: TByteBuffer;
begin
  Result := False;
  FClusterStartPos := FStream.Position;
  SetLength(hdr, 4);
  hdr[0] := $1F; hdr[1] := $43; hdr[2] := $B6; hdr[3] := $75;
  if not StreamWriteBytes(FStream, hdr) then
    begin
      FLastError := 'failed to write Cluster id';
      Exit;
    end;
  AppendFixedVint8(hdr, 0);
  if not StreamWriteBytes(FStream, hdr) then
    begin
      FLastError := 'failed to write Cluster size placeholder';
      Exit;
    end;
  FClusterPayloadStart := FStream.Position;
  tsPayload := TByteBuffer.Create;
  try
    AppendEbmlUInt(tsPayload, $E7, UInt64(APtsMs));
    if not StreamWriteBytes(FStream, tsPayload.ToBytes) then
      begin
        FLastError := 'failed to write Cluster Timestamp';
        Exit;
      end;
  finally
    tsPayload.Free;
  end;
  FClusterTsMs := APtsMs;
  FClusterBlocks := 0;
  FClusterOpen := True;
  Result := True;
end;

function TMKVWriter.FlushCluster: Boolean;
var
  curPos, clusterSize: Int64;
  sizeBytes: TBytes;
begin
  Result := False;
  if not FClusterOpen then
    begin
      Result := True;
      Exit;
    end;
  try
    curPos := FStream.Position;
    clusterSize := curPos - FClusterPayloadStart;
    FStream.Position := FClusterStartPos + 4;
    AppendFixedVint8(sizeBytes, UInt64(clusterSize));
    if not StreamWriteBytes(FStream, sizeBytes) then
      begin
        FLastError := 'failed to patch Cluster size';
        Exit;
      end;
    FStream.Position := curPos;
    FClusterOpen := False;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'MKV cluster flush error: ' + E.Message;
        Result := False;
      end;
  end;
end;

function TMKVWriter.EnsureCluster(ATrack: Integer; APtsMs: Int64;
  AKey: Boolean): Boolean;
var
  rel: Int64;
  idx: Integer;
begin
  Result := False;
  if FClusterOpen then
    begin
      rel := APtsMs - FClusterTsMs;
      if (rel < -32768) or (rel > 32767) or (FClusterBlocks >= 1000) or
        ((ATrack = 0) and AKey and (rel >= 1000)) then
        if not FlushCluster then
          Exit;
    end;
  if not FClusterOpen then
    begin
      if not OpenCluster(APtsMs) then
        Exit;
    end;
  if (ATrack = 0) and AKey then
    begin
      SetLength(FCues, Length(FCues) + 1);
      idx := Length(FCues) - 1;
      FCues[idx].TimeMs := APtsMs;
      FCues[idx].TrackNumber := FTracks[0].TrackID;
      FCues[idx].ClusterPos := FClusterStartPos - FSegmentDataStart;
    end;
  Result := True;
end;

function TMKVWriter.DoAddSample(ATrack: Integer; AData: PByte; ASize: Int64;
  APTS, ADuration: Int64; AKey: Boolean): Boolean;
var
  tr: ^TContainerWriteTrack;
  ptsMs, durMs, rel: Int64;
  payload: TByteBuffer;
begin
  Result := False;
  try
    tr := @FTracks[ATrack];
    ptsMs := RoundDiv(APTS * 1000, tr.Timescale);
    durMs := RoundDiv(ADuration * 1000, tr.Timescale);
    if durMs < 1 then
      durMs := 1;
    if not EnsureCluster(ATrack, ptsMs, AKey) then
      Exit;
    rel := ptsMs - FClusterTsMs;
    if (rel < -32768) or (rel > 32767) then
      begin
        FLastError := 'block timestamp does not fit signed 16-bit relative value';
        Exit;
      end;
    payload := TByteBuffer.Create;
    try
      AppendTrackVint(payload, tr.TrackID);
      payload.AddByte(Byte((rel shr 8) and $FF));
      payload.AddByte(Byte(rel and $FF));
      if AKey then
        payload.AddByte($80)
      else
        payload.AddByte(0);
      payload.AddMemory(AData, ASize);
      if WriteEbmlElementStream(FStream, $A3, payload) < 0 then
        begin
          FLastError := 'failed to write SimpleBlock';
          Exit;
        end;
    finally
      payload.Free;
    end;
    Inc(FClusterBlocks);
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'MKV write error: ' + E.Message;
        Result := False;
      end;
  end;
end;

function TMKVWriter.DoFinish: Boolean;
var
  i: Integer;
  cuesPayload, cuePoint, cuePos: TByteBuffer;
  sizeBytes, durBytes: TBytes;
  segmentSize, curPos: Int64;
  durationMs, trackEndMs: Int64;
  durationValue: Double;
begin
  Result := False;
  if not FBegun then
    begin
      FLastError := 'no samples were written';
      Exit;
    end;
  try
    if not FlushCluster then
      Exit;
    if Length(FCues) > 0 then
      begin
        cuesPayload := TByteBuffer.Create;
        try
          for i := 0 to Length(FCues) - 1 do
            begin
              cuePoint := TByteBuffer.Create;
              cuePos := TByteBuffer.Create;
              try
                AppendEbmlUInt(cuePoint, $B3, UInt64(FCues[i].TimeMs));
                AppendEbmlUInt(cuePos, $F7, UInt64(FCues[i].TrackNumber));
                AppendEbmlUInt(cuePos, $F1, UInt64(FCues[i].ClusterPos));
                AppendEbmlElement(cuePoint, $B7, cuePos);
                AppendEbmlElement(cuesPayload, $BB, cuePoint);
              finally
                cuePoint.Free;
                cuePos.Free;
              end;
            end;
          if WriteEbmlElementStream(FStream, $1C53BB6B, cuesPayload) < 0 then
            begin
              FLastError := 'failed to write Cues element';
              Exit;
            end;
        finally
          cuesPayload.Free;
        end;
      end;
    curPos := FStream.Position;
    segmentSize := curPos - FSegmentDataStart;
    if segmentSize < 0 then
      begin
        FLastError := 'invalid Segment size';
        Exit;
      end;
    FStream.Position := FSegmentStart + 4;
    AppendFixedVint8(sizeBytes, UInt64(segmentSize));
    if not StreamWriteBytes(FStream, sizeBytes) then
      begin
        FLastError := 'failed to patch Segment size';
        Exit;
      end;
    durationMs := 0;
    for i := 0 to 1 do
      if FTracks[i].Present and (FTracks[i].EndPTS > 0) then
        begin
          trackEndMs := RoundDiv(FTracks[i].EndPTS * 1000,
            FTracks[i].Timescale);
          if trackEndMs > durationMs then
            durationMs := trackEndMs;
        end;
    SetLength(durBytes, 8);
    { Use a Double variable: Double(integer) is a bit-cast in Pascal, not a
      numeric conversion, and would write an invalid IEEE-754 payload. }
    durationValue := durationMs;
    WriteF64BE(durBytes, 0, durationValue);
    FStream.Position := FInfoDurationPos;
    if not StreamWriteBytes(FStream, durBytes) then
      begin
        FLastError := 'failed to patch Info Duration';
        Exit;
      end;
    FStream.Position := curPos;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'MKV finalize error: ' + E.Message;
        Result := False;
      end;
  end;
end;
{ -------------------------------------------------------------------------- }

constructor TMKVReader.Create;
begin
  inherited Create;
  FData := nil;
  FSourceStream := nil;
  FOwnsSourceStream := False;
  FOpened := False;
  FLastError := '';
  FTracks := nil;
  FTimestampScale := 1000000;
  FDurationNs := 0;
end;

destructor TMKVReader.Destroy;
begin
  Close;
  inherited Destroy;
end;

procedure TMKVReader.Close;
begin
  if FOwnsSourceStream and (FSourceStream <> nil) then
    FSourceStream.Free;
  FSourceStream := nil;
  FOwnsSourceStream := False;
  FData := nil;
  FTracks := nil;
  FOpened := False;
  FTimestampScale := 1000000;
  FDurationNs := 0;
end;

function TMKVReader.GetTrackCount: Integer;
begin
  Result := Length(FTracks);
end;

function TMKVReader.TrackInfo(AIndex: Integer): TContainerTrackInfo;
begin
  if (AIndex >= 0) and (AIndex < Length(FTracks)) then
    Result := FTracks[AIndex].Info
  else
    FillChar(Result, SizeOf(Result), 0);
end;

function TMKVReader.SampleCount(ATrackIndex: Integer): Int64;
begin
  if (ATrackIndex >= 0) and (ATrackIndex < Length(FTracks)) then
    Result := Length(FTracks[ATrackIndex].Samples)
  else
    Result := 0;
end;

function TMKVReader.SampleInfo(ATrackIndex: Integer;
  ASampleIndex: Int64): TContainerSample;
begin
  if (ATrackIndex >= 0) and (ATrackIndex < Length(FTracks)) and
    (ASampleIndex >= 0) and (ASampleIndex < Length(FTracks[ATrackIndex].Samples)) then
    Result := FTracks[ATrackIndex].Samples[ASampleIndex]
  else
    FillChar(Result, SizeOf(Result), 0);
end;

function TMKVReader.ReadSample(ATrackIndex: Integer; ASampleIndex: Int64;
  out AData: PByte; out ASize: Int64): Boolean;
var
  s: TContainerSample;
begin
  Result := False;
  AData := nil;
  ASize := 0;
  if not FOpened then
    begin
      FLastError := 'MKV reader is not open';
      Exit;
    end;
  if (ATrackIndex < 0) or (ATrackIndex >= Length(FTracks)) or
    (ASampleIndex < 0) or (ASampleIndex >= Length(FTracks[ATrackIndex].Samples)) then
    begin
      FLastError := 'MKV sample index out of range';
      Exit;
    end;
  s := FTracks[ATrackIndex].Samples[ASampleIndex];
  if (s.Offset < 0) or (s.Size < 0) or (s.Offset + s.Size > Length(FData)) then
    begin
      FLastError := 'MKV sample points outside file data';
      Exit;
    end;
  if s.Size > 0 then
    AData := @FData[Integer(s.Offset)];
  ASize := s.Size;
  Result := True;
end;

function TMKVReader.OpenFile(const AFileName: string): Boolean;
var
  fs: TCore_FileStream;
begin
  Result := False;
  Close;
  FLastError := '';
  if not FileExists(AFileName) then
    begin
      FLastError := 'MKV file not found: ' + AFileName;
      Exit;
    end;
  try
    fs := TCore_FileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  except
    on E: Core_Exception do
      begin
        FLastError := 'MKV open error: ' + E.Message;
        Exit;
      end;
  end;
  { OpenStream takes ownership of fs and frees it on failure. }
  Result := OpenStream(fs, True);
end;

function TMKVReader.OpenStream(AStream: TCore_Stream;
  AOwnStream: Boolean): Boolean;
var
  size: Int64;
begin
  Result := False;
  Close;
  FLastError := '';
  if AStream = nil then
    begin
      FLastError := 'MKV stream is nil';
      Exit;
    end;
  FSourceStream := AStream;
  FOwnsSourceStream := AOwnStream;
  try
    size := AStream.Size;
    if (size <= 0) or (size > High(Integer)) then
      begin
        FLastError := 'MKV file is empty or too large for in-memory reader';
        Close;
        Exit;
      end;
    AStream.Position := 0;
    if not StreamReadBytes(AStream, size, FData) then
      begin
        FLastError := 'failed to read MKV file';
        Close;
        Exit;
      end;
    if not ParseFileData then
      begin
        Close;
        Exit;
      end;
    FOpened := True;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'MKV open error: ' + E.Message;
        Close;
        Result := False;
      end;
  end;
end;

function TMKVReader.ParseFileData: Boolean;
var
  p, endPos, payloadStart, payloadEnd: Integer;
  id: LongWord;
  unknown: Boolean;
  childPos, childStart, childEnd: Integer;
  childId: LongWord;
  childUnknown: Boolean;
  docType: string;
  segmentFound: Boolean;
  infoScale: Int64;
  infoDurationRaw: Double;
  scaleValue: Double;
  hasDuration: Boolean;

  function FindTrackByNumber(ANum: Integer): Integer;
  var
    i: Integer;
  begin
    for i := 0 to Length(FTracks) - 1 do
      if FTracks[i].TrackNumber = ANum then
        Exit(i);
    Result := -1;
  end;

  procedure ParseInfo(AStart, AEnd: Integer);
  var
    q: Integer;
    qid: LongWord;
    qps, qpe: Integer;
    qunk: Boolean;
    v: UInt64;
    dv: Double;
  begin
    infoScale := 1000000;
    infoDurationRaw := 0;
    hasDuration := False;
    q := AStart;
    while q + 1 <= AEnd do
      begin
        if not ReadEbmlHeader(FData, q, AEnd, qid, qps, qpe, qunk) then
          Break;
        if qid = $2AD7B1 then
          begin
            v := ReadEbmlUInt(FData, qps, qpe);
            if v > 0 then
              infoScale := Int64(v);
          end
        else if qid = $4489 then
          begin
            if ReadEbmlFloat(FData, qps, qpe, dv) then
              begin
                infoDurationRaw := dv;
                hasDuration := True;
              end;
          end;
        if qpe <= q then
          Break;
        q := qpe;
      end;
    if infoScale > 0 then
      FTimestampScale := infoScale;
    if hasDuration then
      begin
        scaleValue := FTimestampScale;
        FDurationNs := Round(infoDurationRaw * scaleValue);
      end;
  end;

  procedure ParseTracks(AStart, AEnd: Integer);
  var
    q, r, subPos: Integer;
    qid, rId, sId: LongWord;
    qps, qpe, rps, rpe, sps, spe: Integer;
    qunk, runk, sunk: Boolean;
    trackNum, trackType, channels: Integer;
    codecID, lang: string;
    codecPrivate: TBytes;
    width, height, defDurNs: Integer;
    sr, fv: Double;
    codec: TCodecKind;
    codecClass: TContainerCodecClass;
    kind: TTrackKind;
    rec: TReadTrack;
  begin
    q := AStart;
    while q + 1 <= AEnd do
      begin
        if not ReadEbmlHeader(FData, q, AEnd, qid, qps, qpe, qunk) then
          Break;
        if qid = $AE then
          begin
            trackNum := 0;
            trackType := 0;
            codecID := '';
            lang := 'und';
            codecPrivate := nil;
            width := 0;
            height := 0;
            channels := 0;
            sr := 0;
            defDurNs := 0;
            r := qps;
            while r + 1 <= qpe do
              begin
                if not ReadEbmlHeader(FData, r, qpe, rId, rps, rpe, runk) then
                  Break;
                case rId of
                  $D7: trackNum := Integer(ReadEbmlUInt(FData, rps, rpe));
                  $83: trackType := Integer(ReadEbmlUInt(FData, rps, rpe));
                  $86: codecID := ReadEbmlString(FData, rps, rpe);
                  $63A2: codecPrivate := SplitBytes(FData, rps, rpe);
                  $23E383: defDurNs := Integer(ReadEbmlUInt(FData, rps, rpe));
                  $22B59C: lang := ReadEbmlString(FData, rps, rpe);
                  $E0:
                    begin
                      subPos := rps;
                      while subPos + 1 <= rpe do
                        begin
                          if not ReadEbmlHeader(FData, subPos, rpe, sId, sps, spe, sunk) then
                            Break;
                          if sId = $B0 then
                            width := Integer(ReadEbmlUInt(FData, sps, spe))
                          else if sId = $BA then
                            height := Integer(ReadEbmlUInt(FData, sps, spe));
                          if spe <= subPos then
                            Break;
                          subPos := spe;
                        end;
                    end;
                  $E1:
                    begin
                      subPos := rps;
                      while subPos + 1 <= rpe do
                        begin
                          if not ReadEbmlHeader(FData, subPos, rpe, sId, sps, spe, sunk) then
                            Break;
                          if sId = $9F then
                            channels := Integer(ReadEbmlUInt(FData, sps, spe))
                          else if sId = $B5 then
                            begin
                              if ReadEbmlFloat(FData, sps, spe, fv) then
                                sr := fv;
                            end;
                          if spe <= subPos then
                            Break;
                          subPos := spe;
                        end;
                    end;
                end;
                if rpe <= r then
                  Break;
                r := rpe;
              end;
            if trackNum > 0 then
              begin
                codec := ckUnknown;
                codecClass := FindCodecByMkvID(codecID);
                if codecClass <> nil then
                  codec := codecClass.Kind;
                if trackType = 1 then
                  kind := tkVideo
                else
                  kind := tkAudio;
                FillChar(rec, SizeOf(rec), 0);
                rec.TrackNumber := trackNum;
                rec.DefaultDurationNs := defDurNs;
                rec.Info.Index := Length(FTracks);
                rec.Info.TrackID := trackNum;
                rec.Info.Kind := kind;
                rec.Info.Codec := codec;
                rec.Info.CodecName := CodecKindName(codec);
                rec.Info.Width := width;
                rec.Info.Height := height;
                rec.Info.Channels := channels;
                rec.Info.SampleRate := Round(sr);
                rec.Info.Timescale := 1000000000;
                rec.Info.CodecPrivate := codecPrivate;
                rec.Info.Language := lang;
                SetLength(FTracks, Length(FTracks) + 1);
                FTracks[Length(FTracks) - 1] := rec;
              end;
          end;
        if qpe <= q then
          Break;
        q := qpe;
      end;
  end;

  procedure ParseBlockPayload(ADataStart, AEnd: Integer;
    AClusterTicks: Int64; ASimpleBlock: Boolean; AHasBlockDuration: Boolean;
    ABlockDurationTicks: Int64; AHasReferenceBlock: Boolean);
  var
    bp, width, trackNum, i, trackIdx: Integer;
    first: Byte;
    rel16: SmallInt;
    flags, lacing: Integer;
    key: Boolean;
    ptsTicks, ptsNs, durNs: Int64;
    s: TContainerSample;
  begin
    bp := ADataStart;
    if bp >= AEnd then
      Exit;
    first := FData[bp];
    width := ReadEbmlSizeWidth(first);
    if (width < 1) or (width > 4) or (bp + width + 3 > AEnd) then
      Exit;
    trackNum := Integer(first and Byte((1 shl (8 - width)) - 1));
    for i := 1 to width - 1 do
      trackNum := (trackNum shl 8) or Integer(FData[bp + i]);
    Inc(bp, width);
    rel16 := ReadI16BE(FData, bp);
    Inc(bp, 2);
    flags := FData[bp];
    Inc(bp);
    lacing := (flags shr 1) and 3;
    if lacing <> 0 then
      begin
        FLastError := 'MKV block lacing is not supported by this reader';
        Exit;
      end;
    if ASimpleBlock then
      key := (flags and $80) <> 0
    else
      key := not AHasReferenceBlock;
    trackIdx := FindTrackByNumber(trackNum);
    if trackIdx < 0 then
      Exit;
    ptsTicks := AClusterTicks + rel16;
    ptsNs := ptsTicks * FTimestampScale;
    if AHasBlockDuration then
      durNs := ABlockDurationTicks * FTimestampScale
    else
      durNs := FTracks[trackIdx].DefaultDurationNs;
    s.TrackIndex := trackIdx;
    s.Offset := bp;
    s.Size := AEnd - bp;
    s.PTS := ptsNs;
    s.DTS := ptsNs;
    s.Duration := durNs;
    s.IsKey := key;
    if s.Size > 0 then
      begin
        SetLength(FTracks[trackIdx].Samples,
          Length(FTracks[trackIdx].Samples) + 1);
        FTracks[trackIdx].Samples[Length(FTracks[trackIdx].Samples) - 1] := s;
      end;
  end;

  procedure ParseCluster(AStart, AEnd: Integer);
  var
    q, qps, qpe, r, rps, rpe: Integer;
    qid: LongWord;
    qunk: Boolean;
    clusterTs: Int64;
    blockStart, blockEnd: Integer;
    hasBlock, hasDur, hasRef: Boolean;
    durTicks: Int64;
    rId: LongWord;
    rUnk: Boolean;
  begin
    clusterTs := 0;
    q := AStart;
    while q + 1 <= AEnd do
      begin
        if not ReadEbmlHeader(FData, q, AEnd, qid, qps, qpe, qunk) then
          Break;
        if qid = $E7 then
          clusterTs := Int64(ReadEbmlUInt(FData, qps, qpe))
        else if qid = $A3 then
          ParseBlockPayload(qps, qpe, clusterTs, True, False, 0, False)
        else if qid = $A0 then
          begin
            hasBlock := False;
            hasDur := False;
            hasRef := False;
            durTicks := 0;
            blockStart := 0;
            blockEnd := 0;
            r := qps;
            while r + 1 <= qpe do
              begin
                if not ReadEbmlHeader(FData, r, qpe, rId, rps, rpe, rUnk) then
                  Break;
                if rId = $A1 then
                  begin
                    hasBlock := True;
                    blockStart := rps;
                    blockEnd := rpe;
                  end
                else if rId = $9B then
                  begin
                    hasDur := True;
                    durTicks := Int64(ReadEbmlUInt(FData, rps, rpe));
                  end
                else if rId = $FB then
                  hasRef := True;
                if rpe <= r then
                  Break;
                r := rpe;
              end;
            if hasBlock then
              ParseBlockPayload(blockStart, blockEnd, clusterTs, False,
                hasDur, durTicks, hasRef);
          end;
        if qpe <= q then
          Break;
        q := qpe;
      end;
  end;

  procedure ParseSegment(AStart, AEnd: Integer);
  var
    q, qps, qpe: Integer;
    qid: LongWord;
    qunk: Boolean;
  begin
    q := AStart;
    while q + 1 <= AEnd do
      begin
        if not ReadEbmlHeader(FData, q, AEnd, qid, qps, qpe, qunk) then
          Break;
        if qid = $1549A966 then
          ParseInfo(qps, qpe)
        else if qid = $1654AE6B then
          ParseTracks(qps, qpe)
        else if qid = $1F43B675 then
          ParseCluster(qps, qpe);
        if qpe <= q then
          Break;
        q := qpe;
      end;
  end;

var
  i, j: Integer;
  tr: ^TReadTrack;
  endNs: Int64;
begin
  Result := False;
  FTimestampScale := 1000000;
  FDurationNs := 0;
  FTracks := nil;
  if Length(FData) < 8 then
    begin
      FLastError := 'MKV file is too small';
      Exit;
    end;
  p := 0;
  endPos := Length(FData);
  docType := '';
  segmentFound := False;
  if not ReadEbmlHeader(FData, p, endPos, id, payloadStart, payloadEnd, unknown) then
    begin
      FLastError := 'failed to read EBML header element';
      Exit;
    end;
  if id <> $1A45DFA3 then
    begin
      FLastError := 'file does not start with an EBML header';
      Exit;
    end;
  childPos := payloadStart;
  while childPos + 1 <= payloadEnd do
    begin
      if not ReadEbmlHeader(FData, childPos, payloadEnd, childId, childStart,
        childEnd, childUnknown) then
        Break;
      if childId = $4282 then
        docType := ReadEbmlString(FData, childStart, childEnd);
      if childEnd <= childPos then
        Break;
      childPos := childEnd;
    end;
  if docType <> 'matroska' then
    begin
      FLastError := 'not a Matroska file (DocType=' + docType + ')';
      Exit;
    end;
  p := payloadEnd;
  while p + 1 < endPos do
    begin
      if not ReadEbmlHeader(FData, p, endPos, id, payloadStart, payloadEnd, unknown) then
        Break;
      if id = $18538067 then
        begin
          segmentFound := True;
          ParseSegment(payloadStart, payloadEnd);
          Break;
        end;
      if payloadEnd <= p then
        Break;
      p := payloadEnd;
    end;
  if not segmentFound then
    begin
      FLastError := 'Matroska Segment element not found';
      Exit;
    end;
  if Length(FTracks) = 0 then
    begin
      FLastError := 'Matroska file has no tracks';
      Exit;
    end;
  if FLastError <> '' then
    Exit;
  { Finalize track info: sample counts, durations and key-frame counts. }
  for i := 0 to Length(FTracks) - 1 do
    begin
      tr := @FTracks[i];
      tr.Info.SampleCount := Length(tr.Samples);
      tr.Info.KeyFrameCount := 0;
      endNs := 0;
      for j := 0 to Length(tr.Samples) - 1 do
        begin
          if tr.Samples[j].IsKey then
            Inc(tr.Info.KeyFrameCount);
          if tr.Samples[j].PTS + tr.Samples[j].Duration > endNs then
            endNs := tr.Samples[j].PTS + tr.Samples[j].Duration;
        end;
      if endNs > 0 then
        tr.Info.Duration := endNs
      else
        tr.Info.Duration := FDurationNs;
    end;
  Result := True;
end;

end.
