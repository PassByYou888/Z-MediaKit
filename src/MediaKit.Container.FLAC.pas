unit MediaKit.Container.FLAC;

{ Native FLAC (.flac) container reader and writer for Z.Container.

  FLAC can be carried as an audio codec inside MP4/MKV, and it is also a
  standalone public file format: "fLaC" marker, one or more metadata blocks
  (the first one must be STREAMINFO) and a sequence of FLAC audio frames.
  This unit implements that standalone file format as a TContainerFormat
  backend so TContainerReader / TContainerWriter / TContainerPlayer /
  TContainerEncoder can open or create .flac files without special-casing
  the format at every call site. }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Math, Z.Core,
  MediaKit.Container.Types, MediaKit.Container.Base, MediaKit.Container.Codec,
  Z.FLAC.Types, Z.FLAC.Decoder, Z.FLAC.Metadata;

type
  { Writes a standalone FLAC stream. Only the audio track is supported: the
    caller supplies a canonical "fLaC" + STREAMINFO codec private and then
    appends complete FLAC frames through AddAudioSample. STREAMINFO is
    patched at Finish so total samples and frame sizes match what was written,
    while the MD5 digest supplied through the codec private is preserved. }
  TFLACContainerWriter = class(TContainerWriterBase)
  private
    FHeaderLength: Int64;
    FInfo: TFLACStreamInfo;
    FFrameCount: Int64;
    FFirstBlockSize: Integer;
    FMinFrameSize: Integer;
    FMaxFrameSize: Integer;
    FTotalSamples: Int64;
    procedure ResetStats;
  protected
    function DoBeginFile: Boolean; override;
    function DoAddSample(ATrack: Integer; AData: PByte; ASize: Int64;
      APTS, ADuration: Int64; AKey: Boolean): Boolean; override;
    function DoFinish: Boolean; override;
  public
    constructor Create(const AFileName: string); overload;
    constructor Create(AStream: TCore_Stream; AOwnStream: Boolean = False); overload;
  end;

  { Reads a standalone FLAC stream. The file is held in memory (like the MKV
    reader) so ReadSample can return stable non-owning frame views. Frame
    boundaries and durations come from the native FLAC decoder, which also
    verifies CRCs, continuity, totals and the STREAMINFO MD5 while opening. }
  TFLACContainerReader = class(TContainerReaderBase)
  private
    FData: TBytes;
    FSourceStream: TCore_Stream;
    FOwnsSourceStream: Boolean;
    FCodecPrivate: TBytes;
    FFrameOffsets: array of Int64;
    FFrameSizes: array of Int64;
    FFramePTS: array of Int64;
    FFrameDurations: array of Integer;
    FFrameCount: Integer;
    FTrack: TContainerTrackInfo;
    procedure ResetState;
    function ParseFileData: Boolean;
  public
    constructor Create;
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

type
  TFLACFrameScan = record
    Decoder: TFLACDecoder;
    SrcLen: Integer;
    Offsets: array of Int64;
    Sizes: array of Int64;
    Durations: array of Integer;
    Count: Integer;
    Failed: Boolean;
  end;
  PFLACFrameScan = ^TFLACFrameScan;

{ Decoder callback used while opening a file: collect frame byte ranges and
  sample durations without copying the frame payloads. }
function FLACFrameScanCallback(AUserData: Pointer; APCM: PInt32;
  AFrames, AChannels: Integer): Boolean;
var
  scan: PFLACFrameScan;
  off, sz: Int64;
  i, cap: Integer;
begin
  Result := True;
  scan := PFLACFrameScan(AUserData);
  if scan = nil then
    begin
      Result := False;
      Exit;
    end;
  off := scan^.Decoder.LastFrameOffset;
  sz := scan^.Decoder.LastFrameSize;
  if (off < 0) or (sz <= 0) or (AFrames <= 0) or
    (off + sz > scan^.SrcLen) then
    begin
      scan^.Failed := True;
      Result := False;
      Exit;
    end;
  i := scan^.Count;
  if i >= Length(scan^.Offsets) then
    begin
      cap := i * 2 + 64;
      SetLength(scan^.Offsets, cap);
      SetLength(scan^.Sizes, cap);
      SetLength(scan^.Durations, cap);
    end;
  scan^.Offsets[i] := off;
  scan^.Sizes[i] := sz;
  scan^.Durations[i] := AFrames;
  scan^.Count := i + 1;
end;

{ Builds the canonical 42-byte codec private representation used by MP4/MKV:
  "fLaC" + last STREAMINFO block header + 34-byte STREAMINFO body. }
function BuildCanonicalFLACPrivate(const AInfo: TFLACStreamInfo): TBytes;
var
  body: TBytes;
begin
  Result := nil;
  SetLength(Result, 42);
  Result[0] := Ord('f');
  Result[1] := Ord('L');
  Result[2] := Ord('a');
  Result[3] := Ord('C');
  Result[4] := $80; { last metadata block flag + block type 0 (STREAMINFO) }
  Result[5] := 0;
  Result[6] := 0;
  Result[7] := 34;
  SetLength(body, 34);
  FLACBuildStreamInfo(AInfo, @body[0]);
  CopyPtr(@body[0], @Result[8], 34);
end;

{ Validates that AData is a complete sequence of FLAC metadata blocks starting
  with a 34-byte STREAMINFO block. Returns the metadata byte length and parsed
  STREAMINFO. Rejects trailing bytes so frames cannot be mistaken for metadata. }
function ValidateFLACMetadata(const AData: TBytes; out AHeaderLen: Int64;
  out AInfo: TFLACStreamInfo; out AError: string): Boolean;
var
  pos: Int64;
  blockLen, blockType: Int64;
  body: TBytes;
  first, isLast: Boolean;
  p: Integer;
begin
  Result := False;
  AHeaderLen := 0;
  FillChar(AInfo, SizeOf(AInfo), 0);
  AError := '';
  if Length(AData) < 42 then
    begin
      AError := 'FLAC codec private must start with fLaC + STREAMINFO';
      Exit;
    end;
  if (AData[0] <> Ord('f')) or (AData[1] <> Ord('L')) or
    (AData[2] <> Ord('a')) or (AData[3] <> Ord('C')) then
    begin
      AError := 'FLAC codec private is missing the fLaC marker';
      Exit;
    end;
  pos := 4;
  first := True;
  while True do
    begin
      if pos + 4 > Length(AData) then
        begin
          AError := 'FLAC metadata block header is truncated';
          Exit;
        end;
      p := Integer(pos);
      isLast := (AData[p] and $80) <> 0;
      blockType := AData[p] and $7F;
      blockLen := (Int64(AData[p + 1]) shl 16) or
        (Int64(AData[p + 2]) shl 8) or Int64(AData[p + 3]);
      if blockType = 127 then
        begin
          AError := 'FLAC metadata block type is invalid';
          Exit;
        end;
      if first and ((blockType <> 0) or (blockLen <> 34)) then
        begin
          AError := 'FLAC metadata must begin with a 34-byte STREAMINFO block';
          Exit;
        end;
      Inc(pos, 4 + blockLen);
      if pos > Length(AData) then
        begin
          AError := 'FLAC metadata block body is truncated';
          Exit;
        end;
      if isLast then
        Break;
      first := False;
    end;
  if pos <> Length(AData) then
    begin
      AError := 'FLAC metadata has trailing bytes after the last block';
      Exit;
    end;
  SetLength(body, 34);
  CopyPtr(@AData[8], @body[0], 34);
  if not FLACParseStreamInfo(@body[0], AInfo) then
    begin
      AError := 'FLAC STREAMINFO block is invalid';
      Exit;
    end;
  AHeaderLen := pos;
  Result := True;
end;

{ -------------------------------------------------------------------------- }
{ TFLACContainerWriter                                                       }
{ -------------------------------------------------------------------------- }

constructor TFLACContainerWriter.Create(const AFileName: string);
begin
  inherited Create(AFileName);
  ResetStats;
end;

constructor TFLACContainerWriter.Create(AStream: TCore_Stream;
  AOwnStream: Boolean);
begin
  inherited Create(AStream, AOwnStream);
  ResetStats;
end;

procedure TFLACContainerWriter.ResetStats;
begin
  FHeaderLength := 0;
  FillChar(FInfo, SizeOf(FInfo), 0);
  FFrameCount := 0;
  FFirstBlockSize := 0;
  FMinFrameSize := 0;
  FMaxFrameSize := 0;
  FTotalSamples := 0;
end;

function TFLACContainerWriter.DoBeginFile: Boolean;
var
  headerLen: Int64;
  info: TFLACStreamInfo;
  err: string;
begin
  Result := False;
  if FTracks[0].Present then
    begin
      FLastError := 'FLAC container is audio-only: video tracks are not supported';
      Exit;
    end;
  if not FTracks[1].Present then
    begin
      FLastError := 'FLAC container has no audio track configured';
      Exit;
    end;
  if FTracks[1].Codec <> ckFLAC then
    begin
      FLastError := 'FLAC container requires the FLAC audio codec';
      Exit;
    end;
  if not ValidateFLACMetadata(FTracks[1].CodecPrivate, headerLen, info, err) then
    begin
      FLastError := err;
      Exit;
    end;
  if (info.MinBlockSize < 16) or (info.MaxBlockSize < info.MinBlockSize) then
    begin
      FLastError := 'FLAC STREAMINFO has an invalid block size range';
      Exit;
    end;
  if (info.SampleRate <> FTracks[1].SampleRate) or
    (info.Channels <> FTracks[1].Channels) then
    begin
      FLastError := 'FLAC STREAMINFO format does not match audio track parameters';
      Exit;
    end;
  if (info.BitsPerSample < 4) or (info.BitsPerSample > 32) then
    begin
      FLastError := 'FLAC STREAMINFO has invalid bits per sample';
      Exit;
    end;
  try
    FStream.Position := 0;
    if not StreamWriteBytes(FStream, FTracks[1].CodecPrivate) then
      begin
        FLastError := 'failed to write FLAC header';
        Exit;
      end;
  except
    on E: Core_Exception do
      begin
        FLastError := 'failed to write FLAC header: ' + E.Message;
        Exit;
      end;
  end;
  ResetStats;
  FInfo := info;
  FHeaderLength := FStream.Position;
  Result := True;
end;

function TFLACContainerWriter.DoAddSample(ATrack: Integer; AData: PByte;
  ASize: Int64; APTS, ADuration: Int64; AKey: Boolean): Boolean;
var
  dur, sz: Integer;
begin
  Result := False;
  if ATrack <> 1 then
    begin
      FLastError := 'FLAC container is audio-only: video samples are not supported';
      Exit;
    end;
  if FTracks[1].Codec <> ckFLAC then
    begin
      FLastError := 'FLAC container requires the FLAC audio codec';
      Exit;
    end;
  if APTS <> FTotalSamples then
    begin
      FLastError := Format(
        'FLAC audio samples must be contiguous (PTS %d, expected %d)',
        [APTS, FTotalSamples]);
      Exit;
    end;
  if (AData = nil) or (ASize <= 0) or (ASize > High(Integer)) then
    begin
      FLastError := 'FLAC frame payload is empty or too large';
      Exit;
    end;
  if (ADuration <= 0) or (ADuration > High(Integer)) then
    begin
      FLastError := 'FLAC frame duration is out of range';
      Exit;
    end;
  try
    if not StreamWriteData(FStream, AData^, ASize) then
      begin
        FLastError := 'failed to write FLAC frame';
        Exit;
      end;
  except
    on E: Core_Exception do
      begin
        FLastError := 'failed to write FLAC frame: ' + E.Message;
        Exit;
      end;
  end;
  dur := Integer(ADuration);
  sz := Integer(ASize);
  if FFrameCount = 0 then
    FFirstBlockSize := dur;
  if (FFrameCount = 0) or (sz < FMinFrameSize) then
    FMinFrameSize := sz;
  if sz > FMaxFrameSize then
    FMaxFrameSize := sz;
  Inc(FTotalSamples, ADuration);
  Inc(FFrameCount);
  Result := True;
end;

function TFLACContainerWriter.DoFinish: Boolean;
var
  headerLen: Int64;
  info, outInfo: TFLACStreamInfo;
  err: string;
  body: TBytes;
  savedPos: Int64;
begin
  Result := False;
  if not EnsureBegun then
    Exit;
  if not ValidateFLACMetadata(FTracks[1].CodecPrivate, headerLen, info, err) then
    begin
      FLastError := err;
      Exit;
    end;
  if headerLen <> FHeaderLength then
    begin
      FLastError := 'FLAC metadata size changed after frames were written';
      Exit;
    end;
  outInfo := info;
  if FFrameCount > 0 then
    begin
      outInfo.TotalSamples := FTotalSamples;
      outInfo.MinFrameSize := FMinFrameSize;
      outInfo.MaxFrameSize := FMaxFrameSize;
      if (outInfo.MinBlockSize < 16) or
        (outInfo.MaxBlockSize < outInfo.MinBlockSize) then
        begin
          outInfo.MinBlockSize := FFirstBlockSize;
          outInfo.MaxBlockSize := FFirstBlockSize;
        end;
    end;
  try
    savedPos := FStream.Position;
    FStream.Position := 0;
    { Rewrite the complete metadata header first so an updated STREAMINFO
      (for example the final MD5 from a streaming encoder) replaces the
      provisional one written at DoBeginFile. }
    if not StreamWriteBytes(FStream, FTracks[1].CodecPrivate) then
      begin
        FLastError := 'failed to rewrite FLAC header';
        Exit;
      end;
    SetLength(body, 34);
    FLACBuildStreamInfo(outInfo, @body[0]);
    FStream.Position := 8;
    if not StreamWriteBytes(FStream, body) then
      begin
        FLastError := 'failed to patch FLAC STREAMINFO';
        Exit;
      end;
    FStream.Position := savedPos;
  except
    on E: Core_Exception do
      begin
        FLastError := 'failed to finalize FLAC header: ' + E.Message;
        Exit;
      end;
  end;
  FInfo := outInfo;
  Result := True;
end;

{ -------------------------------------------------------------------------- }
{ TFLACContainerReader                                                       }
{ -------------------------------------------------------------------------- }

constructor TFLACContainerReader.Create;
begin
  inherited Create;
  FSourceStream := nil;
  FOwnsSourceStream := False;
  ResetState;
end;

procedure TFLACContainerReader.ResetState;
begin
  if FOwnsSourceStream and (FSourceStream <> nil) then
    FSourceStream.Free;
  FSourceStream := nil;
  FOwnsSourceStream := False;
  FData := nil;
  FCodecPrivate := nil;
  FFrameOffsets := nil;
  FFrameSizes := nil;
  FFramePTS := nil;
  FFrameDurations := nil;
  FFrameCount := 0;
  FillChar(FTrack, SizeOf(FTrack), 0);
end;

procedure TFLACContainerReader.Close;
begin
  ResetState;
  FOpened := False;
end;

function TFLACContainerReader.OpenFile(const AFileName: string): Boolean;
var
  fs: TCore_FileStream;
begin
  Result := False;
  Close;
  FLastError := '';
  if not FileExists(AFileName) then
    begin
      FLastError := 'FLAC file not found: ' + AFileName;
      Exit;
    end;
  try
    fs := TCore_FileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  except
    on E: Core_Exception do
      begin
        FLastError := 'FLAC open error: ' + E.Message;
        Exit;
      end;
  end;
  { OpenStream takes ownership of fs and frees it on failure. }
  Result := OpenStream(fs, True);
end;

function TFLACContainerReader.OpenStream(AStream: TCore_Stream;
  AOwnStream: Boolean): Boolean;
var
  size: Int64;
begin
  Result := False;
  Close;
  FLastError := '';
  if AStream = nil then
    begin
      FLastError := 'FLAC stream is nil';
      Exit;
    end;
  FSourceStream := AStream;
  FOwnsSourceStream := AOwnStream;
  try
    size := AStream.Size;
    if (size <= 0) or (size > High(Integer)) then
      begin
        FLastError := 'FLAC file is empty or too large for in-memory reader';
        Close;
        Exit;
      end;
    AStream.Position := 0;
    if not StreamReadBytes(AStream, size, FData) then
      begin
        FLastError := 'failed to read FLAC file';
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
        FLastError := 'FLAC open error: ' + E.Message;
        Close;
        Result := False;
      end;
  end;
end;

function TFLACContainerReader.ParseFileData: Boolean;
var
  ms: TCore_MemoryStream;
  dec: TFLACDecoder;
  scan: TFLACFrameScan;
  finfo: TFLACStreamInfo;
  i: Integer;
  totalSamples, totalBytes, br: Int64;
begin
  Result := False;
  FillChar(finfo, SizeOf(finfo), 0);
  FillChar(scan, SizeOf(scan), 0);
  if Length(FData) < 42 then
    begin
      FLastError := 'FLAC file is too short to contain fLaC + STREAMINFO';
      Exit;
    end;
  if (FData[0] <> Ord('f')) or (FData[1] <> Ord('L')) or
    (FData[2] <> Ord('a')) or (FData[3] <> Ord('C')) then
    begin
      FLastError := 'FLAC file is missing the fLaC marker';
      Exit;
    end;
  ms := TCore_MemoryStream.Create;
  dec := TFLACDecoder.Create;
  try
    ms.WriteBuffer(FData[0], Length(FData));
    ms.Position := 0;
    dec.VerifyCRC := True;
    dec.VerifyMD5 := True;
    dec.CheckTotals := True;
    dec.CheckContinuity := True;
    dec.StrictPadding := True;
    scan.Decoder := dec;
    scan.SrcLen := Length(FData);
    if not dec.DecodeStream(ms, @FLACFrameScanCallback, @scan, finfo) then
      begin
        if scan.Failed then
          FLastError := 'FLAC frame scan failed: invalid frame offset or size'
        else
          FLastError := 'FLAC parse failed: ' + dec.LastErrorMessage;
        Exit;
      end;
  finally
    dec.Free;
    ms.Free;
  end;
  if scan.Failed then
    begin
      FLastError := 'FLAC frame scan failed: invalid frame offset or size';
      Exit;
    end;
  FFrameCount := scan.Count;
  SetLength(FFrameOffsets, FFrameCount);
  SetLength(FFrameSizes, FFrameCount);
  SetLength(FFramePTS, FFrameCount);
  SetLength(FFrameDurations, FFrameCount);
  totalSamples := 0;
  totalBytes := 0;
  for i := 0 to FFrameCount - 1 do
    begin
      FFrameOffsets[i] := scan.Offsets[i];
      FFrameSizes[i] := scan.Sizes[i];
      FFramePTS[i] := totalSamples;
      FFrameDurations[i] := scan.Durations[i];
      Inc(totalSamples, scan.Durations[i]);
      Inc(totalBytes, scan.Sizes[i]);
    end;
  if finfo.TotalSamples <= 0 then
    finfo.TotalSamples := totalSamples;
  FCodecPrivate := BuildCanonicalFLACPrivate(finfo);
  FillChar(FTrack, SizeOf(FTrack), 0);
  FTrack.Index := 0;
  FTrack.TrackID := 1;
  FTrack.Kind := tkAudio;
  FTrack.Codec := ckFLAC;
  FTrack.CodecName := CodecKindName(ckFLAC);
  FTrack.SampleRate := finfo.SampleRate;
  FTrack.Channels := finfo.Channels;
  if (finfo.TotalSamples > 0) and (finfo.SampleRate > 0) then
    begin
      br := Round(totalBytes * 8.0 * finfo.SampleRate /
        finfo.TotalSamples / 1000.0);
      if br > High(Integer) then
        br := High(Integer);
      FTrack.Bitrate := Integer(br);
    end
  else
    FTrack.Bitrate := 0;
  FTrack.Timescale := finfo.SampleRate;
  FTrack.Duration := finfo.TotalSamples;
  FTrack.SampleCount := FFrameCount;
  FTrack.KeyFrameCount := FFrameCount;
  FTrack.CodecPrivate := FCodecPrivate;
  FTrack.Language := 'und';
  Result := True;
end;

function TFLACContainerReader.GetTrackCount: Integer;
begin
  if FOpened then
    Result := 1
  else
    Result := 0;
end;

function TFLACContainerReader.TrackInfo(AIndex: Integer): TContainerTrackInfo;
begin
  if FOpened and (AIndex = 0) then
    Result := FTrack
  else
    FillChar(Result, SizeOf(Result), 0);
end;

function TFLACContainerReader.SampleCount(ATrackIndex: Integer): Int64;
begin
  if FOpened and (ATrackIndex = 0) then
    Result := FFrameCount
  else
    Result := 0;
end;

function TFLACContainerReader.SampleInfo(ATrackIndex: Integer;
  ASampleIndex: Int64): TContainerSample;
begin
  FillChar(Result, SizeOf(Result), 0);
  if (not FOpened) or (ATrackIndex <> 0) or (ASampleIndex < 0) or
    (ASampleIndex >= FFrameCount) then
    Exit;
  Result.TrackIndex := 0;
  Result.Offset := FFrameOffsets[Integer(ASampleIndex)];
  Result.Size := FFrameSizes[Integer(ASampleIndex)];
  Result.PTS := FFramePTS[Integer(ASampleIndex)];
  Result.DTS := Result.PTS;
  Result.Duration := FFrameDurations[Integer(ASampleIndex)];
  Result.IsKey := True;
end;

function TFLACContainerReader.ReadSample(ATrackIndex: Integer;
  ASampleIndex: Int64; out AData: PByte; out ASize: Int64): Boolean;
var
  idx: Integer;
begin
  Result := False;
  AData := nil;
  ASize := 0;
  if not FOpened then
    begin
      FLastError := 'FLAC reader is not open';
      Exit;
    end;
  if ATrackIndex <> 0 then
    begin
      FLastError := 'FLAC reader has only track 0 (audio)';
      Exit;
    end;
  if (ASampleIndex < 0) or (ASampleIndex >= FFrameCount) then
    begin
      FLastError := 'FLAC sample index out of range';
      Exit;
    end;
  idx := Integer(ASampleIndex);
  AData := @FData[Integer(FFrameOffsets[idx])];
  ASize := FFrameSizes[idx];
  Result := True;
end;

end.
